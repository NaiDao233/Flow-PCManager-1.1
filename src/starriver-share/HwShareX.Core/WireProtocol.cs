using System.Buffers;
using System.Buffers.Binary;
using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace HwShareX.Core;

/// <summary>
/// Clean-room OpenHarmony Apache-2.0 TDC (0xBABEFACE) + NStackX DFile framing & AES-256-GCM
/// multi-channel parallel transfer engine.
///
/// Key advantages over single-stream implementations:
///   1. True Multi-Channel Parallel Data Streams (up to 4-8 concurrent TCP data lanes per session)
///      sharing one RSA-OAEP + AES-256-GCM negotiated session key (unique per-channel nonce prefix).
///   2. 256 KB zero-allocation ArrayPool streaming + file pre-allocation (SetLength) + .part atomic commit.
///   3. UDID trusted-device whitelist + dangerous-extension guardrail before writing any bytes.
///   4. Preserves full folder hierarchy and rejects path-traversal attempts (.. / absolute paths).
/// </summary>
public static class WireProtocol
{
    // OpenHarmony Apache-2.0 TdcPacketHead magic (trans_tcp_direct_manager.h)
    public const uint TdcMagic = 0xBABEFACE;
    public const int TdcHeaderSize = 24;

    // Frame modules
    public const uint ModControlOpen     = 8;
    public const uint ModAuthEnvelope    = 9;
    public const uint ModSessionControl  = 16; // HwShareX multi-channel manifest / accept / done
    public const uint ModDataChannelBind = 17; // Parallel data lane binding (sessionId + laneIdx)
    public const uint ModDFileChunk      = 18; // Encrypted DFile file chunk (fileId, offset, flags, payload)
    public const uint ModDFileDone       = 19; // File / session completion & SHA-256 commit

    public const uint FlagRequest = 0;
    public const uint FlagReply   = 1;

    public const int DefaultChunkSize = 256 * 1024; // 256 KB per encrypted frame -> saturates 1Gbps/2.5Gbps LAN

    public static async Task WriteFrameAsync(
        NetworkStream stream, uint module, ulong seq, uint flags, ReadOnlyMemory<byte> payload, CancellationToken ct)
    {
        byte[] hdr = ArrayPool<byte>.Shared.Rent(TdcHeaderSize);
        try
        {
            BinaryPrimitives.WriteUInt32LittleEndian(hdr.AsSpan(0, 4), TdcMagic);
            BinaryPrimitives.WriteUInt32LittleEndian(hdr.AsSpan(4, 4), module);
            BinaryPrimitives.WriteUInt64LittleEndian(hdr.AsSpan(8, 8), seq);
            BinaryPrimitives.WriteUInt32LittleEndian(hdr.AsSpan(16, 4), flags);
            BinaryPrimitives.WriteUInt32LittleEndian(hdr.AsSpan(20, 4), (uint)payload.Length);
            await stream.WriteAsync(hdr.AsMemory(0, TdcHeaderSize), ct);
            if (!payload.IsEmpty)
            {
                await stream.WriteAsync(payload, ct);
            }
        }
        finally
        {
            ArrayPool<byte>.Shared.Return(hdr);
        }
    }

    public static async Task<(uint Module, ulong Seq, uint Flags, byte[] Payload)?> ReadFrameAsync(
        NetworkStream stream, int maxPayloadBytes, CancellationToken ct)
    {
        byte[] hdr = new byte[TdcHeaderSize];
        if (!await ReadExactAsync(stream, hdr, ct)) return null;
        return await ReadFrameAfterHeaderAsync(stream, hdr, maxPayloadBytes, ct);
    }

    public static async Task<(uint Module, ulong Seq, uint Flags, byte[] Payload)?> ReadFrameWithPrefixAsync(
        NetworkStream stream, byte[] prefix4, int maxPayloadBytes, CancellationToken ct)
    {
        byte[] hdr = new byte[TdcHeaderSize];
        Buffer.BlockCopy(prefix4, 0, hdr, 0, 4);
        if (!await ReadExactRangeAsync(stream, hdr, 4, TdcHeaderSize - 4, ct))
            throw new EndOfStreamException("Truncated TDC frame header");
        return await ReadFrameAfterHeaderAsync(stream, hdr, maxPayloadBytes, ct);
    }

    private static async Task<(uint Module, ulong Seq, uint Flags, byte[] Payload)?> ReadFrameAfterHeaderAsync(
        NetworkStream stream, byte[] hdr, int maxPayloadBytes, CancellationToken ct)
    {
        uint magic = BinaryPrimitives.ReadUInt32LittleEndian(hdr.AsSpan(0, 4));
        if (magic != TdcMagic) throw new InvalidDataException($"Invalid TDC magic: 0x{magic:X8}");

        uint module = BinaryPrimitives.ReadUInt32LittleEndian(hdr.AsSpan(4, 4));
        ulong seq = BinaryPrimitives.ReadUInt64LittleEndian(hdr.AsSpan(8, 8));
        uint flags = BinaryPrimitives.ReadUInt32LittleEndian(hdr.AsSpan(16, 4));
        uint dataLen = BinaryPrimitives.ReadUInt32LittleEndian(hdr.AsSpan(20, 4));
        if (dataLen > (uint)maxPayloadBytes)
            throw new InvalidDataException($"Frame payload too large: {dataLen} > {maxPayloadBytes}");

        byte[] payload = dataLen == 0 ? [] : new byte[dataLen];
        if (dataLen > 0 && !await ReadExactAsync(stream, payload, ct))
            throw new EndOfStreamException("Truncated TDC frame payload");

        return (module, seq, flags, payload);
    }

    private static Task<bool> ReadExactAsync(NetworkStream stream, byte[] buffer, CancellationToken ct) =>
        ReadExactRangeAsync(stream, buffer, 0, buffer.Length, ct);

    private static async Task<bool> ReadExactRangeAsync(NetworkStream stream, byte[] buffer, int offset, int count, CancellationToken ct)
    {
        int read = 0;
        while (read < count)
        {
            int n = await stream.ReadAsync(buffer.AsMemory(offset + read, count - read), ct);
            if (n == 0) return read == 0 ? false : throw new EndOfStreamException();
            read += n;
        }
        return true;
    }

    /// <summary>
    /// AES-256-GCM encryption with deterministic unique 12-byte nonce:
    ///   [direction:1][channelId:1][reserved:2][seq:8] -> guarantees zero nonce reuse across all parallel lanes.
    /// Wire format: [ciphertext (N bytes)][tag (16 bytes)].
    /// </summary>
    public static byte[] EncryptGcm(byte[] sessionKey, byte direction, byte channelId, ulong seq, ReadOnlySpan<byte> plaintext)
    {
        Span<byte> nonce = stackalloc byte[12];
        nonce[0] = direction;
        nonce[1] = channelId;
        nonce[2] = 0;
        nonce[3] = 0;
        BinaryPrimitives.WriteUInt64LittleEndian(nonce[4..12], seq);

        byte[] output = new byte[plaintext.Length + 16];
        using var gcm = new AesGcm(sessionKey, 16);
        gcm.Encrypt(nonce, plaintext, output.AsSpan(0, plaintext.Length), output.AsSpan(plaintext.Length, 16));
        return output;
    }

    public static byte[] DecryptGcm(byte[] sessionKey, byte direction, byte channelId, ulong seq, ReadOnlySpan<byte> cipherWithTag)
    {
        if (cipherWithTag.Length < 16) throw new CryptographicException("Ciphertext shorter than GCM tag");
        Span<byte> nonce = stackalloc byte[12];
        nonce[0] = direction;
        nonce[1] = channelId;
        nonce[2] = 0;
        nonce[3] = 0;
        BinaryPrimitives.WriteUInt64LittleEndian(nonce[4..12], seq);

        int plainLen = cipherWithTag.Length - 16;
        byte[] plain = new byte[plainLen];
        using var gcm = new AesGcm(sessionKey, 16);
        gcm.Decrypt(nonce, cipherWithTag[..plainLen], cipherWithTag[plainLen..], plain);
        return plain;
    }

    public static string SanitizeRelativePath(string raw)
    {
        var norm = raw.Replace('\\', '/').TrimStart('/');
        var parts = norm.Split('/', StringSplitOptions.RemoveEmptyEntries);
        var clean = new List<string>(parts.Length);
        foreach (var part in parts)
        {
            if (part == "." || part == "..") throw new InvalidDataException($"Path traversal blocked: {raw}");
            var safe = part;
            foreach (var bad in Path.GetInvalidFileNameChars()) safe = safe.Replace(bad, '_');
            if (!string.IsNullOrWhiteSpace(safe)) clean.Add(safe);
        }
        if (clean.Count == 0) throw new InvalidDataException("Empty relative path");
        return Path.Combine(clean.ToArray());
    }
}

public sealed class FileManifestEntry
{
    public int FileId { get; set; }
    public string RelativePath { get; set; } = "";
    public long Size { get; set; }
    public string Sha256 { get; set; } = "";
}

public sealed class TransferProgress
{
    public string SessionId { get; set; } = "";
    public string Direction { get; set; } = "send";
    public string PeerName { get; set; } = "";
    public int CompletedFiles { get; set; }
    public int TotalFiles { get; set; }
    public long TransferredBytes { get; set; }
    public long TotalBytes { get; set; }
    public double SpeedMBps { get; set; }
    public int ActiveChannels { get; set; }
    public string CurrentFile { get; set; } = "";
    public bool Completed { get; set; }
    public bool Success { get; set; }
    public string StatusMessage { get; set; } = "";
    public List<string> SavedFiles { get; set; } = [];
}

public sealed class IncomingOffer
{
    public string SessionId { get; set; } = "";
    public string PeerUdid { get; set; } = "";
    public string PeerName { get; set; } = "";
    public string PeerIp { get; set; } = "";
    public IReadOnlyList<FileManifestEntry> Files { get; set; } = [];
    public long TotalBytes => Files.Sum(f => f.Size);
    public string AutoAcceptRejectReason { get; set; } = "";
}
