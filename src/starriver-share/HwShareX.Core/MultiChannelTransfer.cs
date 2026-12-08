using System.Buffers;
using System.Buffers.Binary;
using System.Collections.Concurrent;
using System.Diagnostics;
using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Microsoft.Win32.SafeHandles;

namespace HwShareX.Core;

/// <summary>
/// High-throughput Multi-Channel Parallel Transfer Engine (TCP 5684).
/// - Control lane negotiates RSA-2048 OAEP-SHA256 -> AES-256-GCM session key, verifies UDID trust whitelist,
///   and exchanges file manifest.
/// - Up to N parallel TCP data lanes (default 4) stream 256 KB encrypted chunks concurrently across files
///   and across byte ranges of large files (parallel range striping!), using RandomAccess pre-allocated I/O.
/// - Atomic .part -> final rename after per-file SHA-256 verification.
/// </summary>
public sealed class MultiChannelTransferEngine : IDisposable
{
    private readonly TrustStore _store;
    private readonly int _port;
    private TcpListener? _listener;
    private CancellationTokenSource? _cts;
    private Task? _acceptTask;

    private readonly ConcurrentDictionary<string, ReceiveSessionState> _activeRecvSessions = new();

    public Func<IncomingOffer, CancellationToken, Task<bool>>? ConfirmIncomingAsync { get; set; }
    public LanWebDropServer? WebDropHandler { get; set; }
    public event Action<TransferProgress>? ProgressChanged;

    private sealed class ReceiveSessionState : IDisposable
    {
        public string SessionId { get; init; } = "";
        public byte[] SessionKey { get; init; } = [];
        public string PeerUdid { get; init; } = "";
        public string PeerName { get; init; } = "";
        public int RequestedChannels { get; init; } = 1;
        public Dictionary<int, ReceiveFileState> Files { get; } = [];
        public long TotalBytes;
        public long ReceivedBytes;
        public int CompletedFiles;
        public int BoundDataLanes;
        public Stopwatch Clock { get; } = Stopwatch.StartNew();
        public TaskCompletionSource<bool> DoneTcs { get; } = new(TaskCreationOptions.RunContinuationsAsynchronously);

        public void Dispose()
        {
            foreach (var f in Files.Values) f.Dispose();
        }
    }

    private sealed class ReceiveFileState : IDisposable
    {
        public int FileId { get; init; }
        public string RelativePath { get; init; } = "";
        public string PartPath { get; init; } = "";
        public string FinalPath { get; init; } = "";
        public long ExpectedSize { get; init; }
        public string ExpectedSha256 { get; init; } = "";
        public SafeFileHandle? Handle { get; set; }
        public long BytesWritten;
        public int Finalized; // 0 -> 1 Interlocked

        public void Dispose()
        {
            try { Handle?.Dispose(); } catch { }
            Handle = null;
        }
    }

    public MultiChannelTransferEngine(TrustStore store, int port = CoapDiscoveryService.DefaultPort)
    {
        _store = store;
        _port = port;
    }

    public void Start()
    {
        if (_cts != null) return;
        _cts = new CancellationTokenSource();
        _listener = new TcpListener(IPAddress.Any, _port);
        _listener.Server.SetSocketOption(SocketOptionLevel.Socket, SocketOptionName.ReuseAddress, true);
        _listener.Start(32);
        _acceptTask = Task.Run(() => AcceptLoopAsync(_cts.Token));
        _store.Log($"Transfer engine listening on 0.0.0.0:{_port} (maxChannels={_store.Config.MaxParallelChannels})");
    }

    public void Stop()
    {
        _cts?.Cancel();
        try { _listener?.Stop(); } catch { }
        _listener = null;
        _cts?.Dispose();
        _cts = null;
        foreach (var kv in _activeRecvSessions) kv.Value.Dispose();
        _activeRecvSessions.Clear();
    }

    public void Dispose() => Stop();

    private static void ConfigureHighSpeedSocket(Socket s)
    {
        s.NoDelay = true;
        s.SendBufferSize = 1024 * 1024;
        s.ReceiveBufferSize = 1024 * 1024;
    }

    private async Task AcceptLoopAsync(CancellationToken ct)
    {
        while (!ct.IsCancellationRequested)
        {
            TcpClient client;
            try { client = await _listener!.AcceptTcpClientAsync(ct); }
            catch (OperationCanceledException) { break; }
            catch (ObjectDisposedException) { break; }
            catch { continue; }

            ConfigureHighSpeedSocket(client.Client);
            _ = Task.Run(() => HandleIncomingConnectionAsync(client, ct), ct);
        }
    }

    private async Task HandleIncomingConnectionAsync(TcpClient client, CancellationToken ct)
    {
        using (client)
        await using (var stream = client.GetStream())
        {
            try
            {
                // Peek first 4 bytes to cleanly multiplex HwShareX TDC binary frames (0xBABEFACE)
                // and HTTP/1.1 LAN QR/Web Drop requests on the exact same TCP 5684 port!
                byte[] prefix4 = new byte[4];
                int pRead = 0;
                while (pRead < 4)
                {
                    int n = await stream.ReadAsync(prefix4.AsMemory(pRead, 4 - pRead), ct);
                    if (n == 0) return;
                    pRead += n;
                }

                if (WebDropHandler != null && LanWebDropServer.LooksLikeHttpPrefix(prefix4))
                {
                    await WebDropHandler.HandleHttpConnectionAsync(client, stream, prefix4, ct);
                    return;
                }

                var first = await WireProtocol.ReadFrameWithPrefixAsync(stream, prefix4, 2 * 1024 * 1024, ct);
                if (first == null) return;

                if (first.Value.Module == WireProtocol.ModDataChannelBind)
                {
                    await HandleIncomingDataLaneAsync(stream, first.Value.Payload, ct);
                    return;
                }

                if (first.Value.Module == WireProtocol.ModControlOpen)
                {
                    await HandleIncomingControlSessionAsync(client, stream, first.Value.Payload, ct);
                    return;
                }

                string preview = _store.Config.EnableTraceHex
                    ? $" hex={Convert.ToHexString(first.Value.Payload.AsSpan(0, Math.Min(64, first.Value.Payload.Length)))}"
                    : "";
                _store.Log($"Unknown initial module {first.Value.Module} seq={first.Value.Seq} flags={first.Value.Flags} len={first.Value.Payload.Length} from {client.Client.RemoteEndPoint}{preview}");
            }
            catch (Exception ex)
            {
                if (!ct.IsCancellationRequested)
                    _store.Log($"Incoming connection error ({client.Client.RemoteEndPoint}): {ex.Message}");
            }
        }
    }

    private async Task HandleIncomingControlSessionAsync(
        TcpClient client, NetworkStream stream, byte[] openPayload, CancellationToken ct)
    {
        var remoteIp = (client.Client.RemoteEndPoint as IPEndPoint)?.Address.ToString() ?? "unknown";
        using var doc = JsonDocument.Parse(openPayload);
        var root = doc.RootElement;
        string peerUdid = root.TryGetProperty("DEVICE_ID", out var dEl) ? (dEl.GetString() ?? "") : "";
        string peerName = root.TryGetProperty("DEVICE_NAME", out var nEl) ? (nEl.GetString() ?? remoteIp) : remoteIp;
        int wantChannels = root.TryGetProperty("CHANNELS", out var cEl) && cEl.TryGetInt32(out var cv) ? cv : 1;
        int grantedChannels = Math.Clamp(wantChannels, 1, _store.Config.MaxParallelChannels);

        // 1. Ephemeral RSA-2048 keypair -> send SPKI public key to sender
        using var rsa = RSA.Create(2048);
        byte[] pubSpki = rsa.ExportSubjectPublicKeyInfo();
        string sessionId = Guid.NewGuid().ToString("N")[..16];

        var pubReply = JsonSerializer.SerializeToUtf8Bytes(new
        {
            SESSION_ID = sessionId,
            DEVICE_ID = _store.Config.LocalUdid,
            DEVICE_NAME = _store.Config.DeviceName,
            CHANNELS = grantedChannels,
            RSA_PUB = Convert.ToBase64String(pubSpki)
        });
        await WireProtocol.WriteFrameAsync(stream, WireProtocol.ModAuthEnvelope, 1, WireProtocol.FlagReply, pubReply, ct);

        // 2. Receive RSA-OAEP-SHA256 wrapped AES-256 session key + encrypted manifest
        var keyFrame = await WireProtocol.ReadFrameAsync(stream, 4096, ct)
            ?? throw new EndOfStreamException("Missing key exchange frame");
        if (keyFrame.Module != WireProtocol.ModAuthEnvelope)
            throw new InvalidDataException("Expected ModAuthEnvelope key frame");

        byte[] sessionKey = rsa.Decrypt(keyFrame.Payload, RSAEncryptionPadding.OaepSHA256);
        if (sessionKey.Length != 32) throw new CryptographicException("Invalid AES-256 session key length");

        var manifestFrame = await WireProtocol.ReadFrameAsync(stream, 8 * 1024 * 1024, ct)
            ?? throw new EndOfStreamException("Missing manifest frame");
        byte[] manifestPlain = WireProtocol.DecryptGcm(sessionKey, 0, 0, manifestFrame.Seq, manifestFrame.Payload);
        var files = JsonSerializer.Deserialize<List<FileManifestEntry>>(manifestPlain)
            ?? throw new InvalidDataException("Empty file manifest");

        // Validate all relative paths immediately against traversal
        foreach (var f in files)
        {
            f.RelativePath = WireProtocol.SanitizeRelativePath(f.RelativePath);
            if (f.Size < 0) throw new InvalidDataException($"Negative file size: {f.RelativePath}");
        }

        // 3. Evaluate UDID trusted whitelist & safety guardrails
        long totalBytes = files.Sum(f => f.Size);
        var (autoOk, reason) = _store.EvaluateAutoAccept(peerUdid, files.Select(f => f.RelativePath).ToList(), totalBytes);
        bool accepted = autoOk;
        if (!autoOk)
        {
            var offer = new IncomingOffer
            {
                SessionId = sessionId,
                PeerUdid = peerUdid,
                PeerName = peerName,
                PeerIp = remoteIp,
                Files = files,
                AutoAcceptRejectReason = reason
            };
            accepted = ConfirmIncomingAsync != null && await ConfirmIncomingAsync(offer, ct);
        }

        if (!accepted)
        {
            var rej = WireProtocol.EncryptGcm(sessionKey, 1, 0, 2,
                JsonSerializer.SerializeToUtf8Bytes(new { ACCEPTED = false, REASON = "User rejected" }));
            await WireProtocol.WriteFrameAsync(stream, WireProtocol.ModSessionControl, 2, WireProtocol.FlagReply, rej, ct);
            _store.Log($"Rejected incoming transfer from {peerName} ({peerUdid}) reason={reason}");
            return;
        }

        // 4. Prepare pre-allocated .part files
        var state = new ReceiveSessionState
        {
            SessionId = sessionId,
            SessionKey = sessionKey,
            PeerUdid = peerUdid,
            PeerName = peerName,
            RequestedChannels = grantedChannels,
            TotalBytes = totalBytes
        };

        Directory.CreateDirectory(_store.Config.ReceiveDirectory);
        foreach (var f in files)
        {
            string finalPath = AllocateUniqueTargetPath(_store.Config.ReceiveDirectory, f.RelativePath);
            Directory.CreateDirectory(Path.GetDirectoryName(finalPath)!);
            string partPath = finalPath + $".{sessionId}.part";
            var handle = File.OpenHandle(partPath, FileMode.Create, FileAccess.ReadWrite, FileShare.ReadWrite,
                FileOptions.Asynchronous, preallocationSize: f.Size);
            if (f.Size > 0) RandomAccess.SetLength(handle, f.Size);

            state.Files[f.FileId] = new ReceiveFileState
            {
                FileId = f.FileId,
                RelativePath = f.RelativePath,
                PartPath = partPath,
                FinalPath = finalPath,
                ExpectedSize = f.Size,
                ExpectedSha256 = f.Sha256,
                Handle = handle
            };
        }

        _activeRecvSessions[sessionId] = state;
        try
        {
            // Send ACCEPT
            var acc = WireProtocol.EncryptGcm(sessionKey, 1, 0, 2,
                JsonSerializer.SerializeToUtf8Bytes(new { ACCEPTED = true, CHANNELS = grantedChannels }));
            await WireProtocol.WriteFrameAsync(stream, WireProtocol.ModSessionControl, 2, WireProtocol.FlagReply, acc, ct);

            // Handle zero-byte files immediately + wait for ModDFileDone on control channel
            while (!ct.IsCancellationRequested)
            {
                var frame = await WireProtocol.ReadFrameAsync(stream, 2 * 1024 * 1024, ct);
                if (frame == null) break;

                if (frame.Value.Module == WireProtocol.ModDFileChunk)
                {
                    await ProcessChunkFrameAsync(state, 0, frame.Value.Seq, frame.Value.Payload, ct);
                }
                else if (frame.Value.Module == WireProtocol.ModDFileDone)
                {
                    var okAll = await FinalizeAllReceivedFilesAsync(state, ct);
                    var ackPlain = JsonSerializer.SerializeToUtf8Bytes(new { OK = okAll, FILES = state.CompletedFiles });
                    var ackEnc = WireProtocol.EncryptGcm(sessionKey, 1, 0, frame.Value.Seq, ackPlain);
                    await WireProtocol.WriteFrameAsync(stream, WireProtocol.ModDFileDone, frame.Value.Seq, WireProtocol.FlagReply, ackEnc, ct);
                    state.DoneTcs.TrySetResult(okAll);

                    double elapsed = Math.Max(0.001, state.Clock.Elapsed.TotalSeconds);
                    double mbps = (state.ReceivedBytes / (1024.0 * 1024.0)) / elapsed;
                    int lanesUsed = Math.Max(1, state.BoundDataLanes);
                    var savedList = state.Files.Values.Select(x => x.FinalPath).ToList();

                    _store.AddHistory(new TransferHistoryItem
                    {
                        Direction = "recv",
                        PeerName = peerName,
                        PeerUdid = peerUdid,
                        FileCount = state.Files.Count,
                        TotalBytes = state.TotalBytes,
                        AvgMBps = Math.Round(mbps, 2),
                        ChannelsUsed = lanesUsed,
                        Success = okAll,
                        Summary = okAll ? $"接收 {state.Files.Count} 个文件 ({mbps:F1} MB/s, {lanesUsed}通道)" : "部分文件校验失败",
                        SavedPath = savedList.FirstOrDefault() ?? _store.Config.ReceiveDirectory
                    });
                    ProgressChanged?.Invoke(new TransferProgress
                    {
                        SessionId = sessionId,
                        Direction = "recv",
                        PeerName = peerName,
                        CompletedFiles = state.CompletedFiles,
                        TotalFiles = state.Files.Count,
                        TransferredBytes = state.ReceivedBytes,
                        TotalBytes = state.TotalBytes,
                        SpeedMBps = mbps,
                        ActiveChannels = lanesUsed,
                        Completed = true,
                        Success = okAll,
                        StatusMessage = okAll ? $"接收完成 ({mbps:F1} MB/s)" : "校验失败",
                        SavedFiles = savedList
                    });
                    break;
                }
            }
        }
        finally
        {
            _activeRecvSessions.TryRemove(sessionId, out _);
            // Clean up any uncommitted .part files on failure
            foreach (var f in state.Files.Values)
            {
                f.Dispose();
                if (f.Finalized == 0 && File.Exists(f.PartPath))
                {
                    try { File.Delete(f.PartPath); } catch { }
                }
            }
            state.Dispose();
        }
    }

    private async Task HandleIncomingDataLaneAsync(NetworkStream stream, byte[] bindPayload, CancellationToken ct)
    {
        using var doc = JsonDocument.Parse(bindPayload);
        string sid = doc.RootElement.GetProperty("SESSION_ID").GetString() ?? "";
        byte laneId = (byte)doc.RootElement.GetProperty("LANE_ID").GetInt32();

        if (!_activeRecvSessions.TryGetValue(sid, out var state))
            throw new InvalidOperationException($"Unknown session {sid}");

        // Authenticate data lane via HMAC-SHA256(sessionKey, sid + ":" + laneId)
        string macHex = doc.RootElement.GetProperty("MAC").GetString() ?? "";
        byte[] expectedMac = HMACSHA256.HashData(state.SessionKey, Encoding.UTF8.GetBytes($"{sid}:{laneId}"));
        if (!CryptographicOperations.FixedTimeEquals(Convert.FromHexString(macHex), expectedMac))
            throw new CryptographicException("Invalid data lane MAC");

        Interlocked.Increment(ref state.BoundDataLanes);
        await WireProtocol.WriteFrameAsync(stream, WireProtocol.ModDataChannelBind, laneId, WireProtocol.FlagReply,
            Encoding.UTF8.GetBytes("{\"OK\":true}"), ct);

        while (!ct.IsCancellationRequested)
        {
            var frame = await WireProtocol.ReadFrameAsync(stream, 2 * 1024 * 1024, ct);
            if (frame == null) break;
            if (frame.Value.Module == WireProtocol.ModDFileChunk)
            {
                await ProcessChunkFrameAsync(state, laneId, frame.Value.Seq, frame.Value.Payload, ct);
            }
            else if (frame.Value.Module == WireProtocol.ModDFileDone)
            {
                // Lane finished sending its assigned chunks
                await WireProtocol.WriteFrameAsync(stream, WireProtocol.ModDFileDone, frame.Value.Seq,
                    WireProtocol.FlagReply, Encoding.UTF8.GetBytes("{\"LANE_OK\":true}"), ct);
                break;
            }
        }
    }

    private async Task ProcessChunkFrameAsync(
        ReceiveSessionState state, byte laneId, ulong seq, byte[] encryptedPayload, CancellationToken ct)
    {
        byte[] plain = WireProtocol.DecryptGcm(state.SessionKey, 0, laneId, seq, encryptedPayload);
        if (plain.Length < 12) throw new InvalidDataException("Short DFile chunk");

        int fileId = BinaryPrimitives.ReadInt32LittleEndian(plain.AsSpan(0, 4));
        long offset = BinaryPrimitives.ReadInt64LittleEndian(plain.AsSpan(4, 8));
        var data = plain.AsMemory(12);

        if (!state.Files.TryGetValue(fileId, out var f) || f.Handle == null)
            throw new InvalidDataException($"Unknown fileId {fileId}");
        if (offset < 0 || offset + data.Length > f.ExpectedSize)
            throw new InvalidDataException($"Chunk out of bounds for fileId {fileId}");

        if (data.Length > 0)
        {
            await RandomAccess.WriteAsync(f.Handle, data, offset, ct);
            Interlocked.Add(ref f.BytesWritten, data.Length);
            long rx = Interlocked.Add(ref state.ReceivedBytes, data.Length);
            double sec = Math.Max(0.05, state.Clock.Elapsed.TotalSeconds);
            if ((seq & 0x0F) == 0)
            {
                ProgressChanged?.Invoke(new TransferProgress
                {
                    SessionId = state.SessionId,
                    Direction = "recv",
                    PeerName = state.PeerName,
                    CompletedFiles = state.CompletedFiles,
                    TotalFiles = state.Files.Count,
                    TransferredBytes = rx,
                    TotalBytes = state.TotalBytes,
                    SpeedMBps = (rx / (1024.0 * 1024.0)) / sec,
                    ActiveChannels = Math.Max(1, state.BoundDataLanes),
                    CurrentFile = f.RelativePath,
                    StatusMessage = $"接收中 ({Math.Max(1, state.BoundDataLanes)}通道并发)..."
                });
            }
        }
    }

    private async Task<bool> FinalizeAllReceivedFilesAsync(ReceiveSessionState state, CancellationToken ct)
    {
        bool allOk = true;
        foreach (var f in state.Files.Values)
        {
            if (Interlocked.Exchange(ref f.Finalized, 1) != 0) continue;
            f.Dispose(); // flush & close SafeFileHandle before hash/move

            if (f.BytesWritten != f.ExpectedSize)
            {
                _store.Log($"Size mismatch for {f.RelativePath}: got {f.BytesWritten} expected {f.ExpectedSize}");
                allOk = false;
                continue;
            }
            if (!string.IsNullOrEmpty(f.ExpectedSha256))
            {
                var actualHash = await ComputeFileSha256Async(f.PartPath, ct);
                if (!actualHash.Equals(f.ExpectedSha256, StringComparison.OrdinalIgnoreCase))
                {
                    _store.Log($"SHA-256 mismatch for {f.RelativePath}: got {actualHash} expected {f.ExpectedSha256}");
                    allOk = false;
                    continue;
                }
            }
            File.Move(f.PartPath, f.FinalPath, overwrite: true);
            Interlocked.Increment(ref state.CompletedFiles);
        }
        return allOk;
    }

    /// <summary>
    /// Sends files and/or folders to a target host:port using up to MaxParallelChannels concurrent TCP lanes.
    /// Splits large files into parallel 256 KB striped work units AND pipelines small files concurrently!
    /// </summary>
    public async Task<TransferProgress> SendPathsAsync(
        string host, int port, string peerName, string peerUdid, IReadOnlyList<string> inputPaths,
        int? overrideChannels = null, CancellationToken ct = default)
    {
        var expanded = ExpandInputPaths(inputPaths);
        if (expanded.Count == 0) throw new InvalidOperationException("没有可发送的文件");

        int wantChannels = Math.Clamp(overrideChannels ?? _store.Config.MaxParallelChannels, 1, 8);
        var clock = Stopwatch.StartNew();

        // Pre-compute SHA-256 for end-to-end integrity verification
        var manifest = new List<FileManifestEntry>(expanded.Count);
        for (int i = 0; i < expanded.Count; i++)
        {
            var (full, rel, size) = expanded[i];
            manifest.Add(new FileManifestEntry
            {
                FileId = i + 1,
                RelativePath = rel,
                Size = size,
                Sha256 = await ComputeFileSha256Async(full, ct)
            });
        }
        long totalBytes = manifest.Sum(m => m.Size);

        using var ctrlClient = new TcpClient();
        await ctrlClient.ConnectAsync(host, port, ct);
        ConfigureHighSpeedSocket(ctrlClient.Client);
        await using var ctrlStream = ctrlClient.GetStream();

        // 1. Open control session
        var openBytes = JsonSerializer.SerializeToUtf8Bytes(new
        {
            CODE = 4,
            DEVICE_ID = _store.Config.LocalUdid,
            DEVICE_NAME = _store.Config.DeviceName,
            PKG_NAME = "ohos.InterConnection.iShare",
            SRC_BUS_NAME = "IShareEcologyAuthSession",
            CHANNELS = wantChannels
        });
        await WireProtocol.WriteFrameAsync(ctrlStream, WireProtocol.ModControlOpen, 1, WireProtocol.FlagRequest, openBytes, ct);

        // 2. Receive peer RSA public key & granted channel count
        var pubFrame = await WireProtocol.ReadFrameAsync(ctrlStream, 16384, ct)
            ?? throw new EndOfStreamException("Peer closed during handshake");
        using var pubDoc = JsonDocument.Parse(pubFrame.Payload);
        string sessionId = pubDoc.RootElement.GetProperty("SESSION_ID").GetString()!;
        int grantedChannels = Math.Clamp(pubDoc.RootElement.GetProperty("CHANNELS").GetInt32(), 1, wantChannels);
        byte[] peerSpki = Convert.FromBase64String(pubDoc.RootElement.GetProperty("RSA_PUB").GetString()!);

        // 3. Generate AES-256 session key, wrap with peer RSA-OAEP-SHA256, send encrypted manifest
        byte[] sessionKey = RandomNumberGenerator.GetBytes(32);
        byte[] wrappedKey;
        using (var peerRsa = RSA.Create())
        {
            peerRsa.ImportSubjectPublicKeyInfo(peerSpki, out _);
            wrappedKey = peerRsa.Encrypt(sessionKey, RSAEncryptionPadding.OaepSHA256);
        }
        await WireProtocol.WriteFrameAsync(ctrlStream, WireProtocol.ModAuthEnvelope, 1, WireProtocol.FlagRequest, wrappedKey, ct);

        byte[] manifestEnc = WireProtocol.EncryptGcm(sessionKey, 0, 0, 2, JsonSerializer.SerializeToUtf8Bytes(manifest));
        await WireProtocol.WriteFrameAsync(ctrlStream, WireProtocol.ModSessionControl, 2, WireProtocol.FlagRequest, manifestEnc, ct);

        // 4. Wait for ACCEPT
        var accFrame = await WireProtocol.ReadFrameAsync(ctrlStream, 8192, ct)
            ?? throw new EndOfStreamException("Peer closed waiting for accept");
        byte[] accPlain = WireProtocol.DecryptGcm(sessionKey, 1, 0, accFrame.Seq, accFrame.Payload);
        using var accDoc = JsonDocument.Parse(accPlain);
        if (!accDoc.RootElement.GetProperty("ACCEPTED").GetBoolean())
        {
            throw new InvalidOperationException("对方拒绝接收文件");
        }

        // 5. Build chunk work queue across all files (256 KB parallel striped ranges!)
        var workQueue = new ConcurrentQueue<(int FileId, string FullPath, string RelPath, long Offset, int Length)>();
        for (int i = 0; i < expanded.Count; i++)
        {
            var (full, rel, size) = expanded[i];
            int fid = i + 1;
            for (long off = 0; off < size; off += WireProtocol.DefaultChunkSize)
            {
                int len = (int)Math.Min(WireProtocol.DefaultChunkSize, size - off);
                workQueue.Enqueue((fid, full, rel, off, len));
            }
        }

        int actualLanes = workQueue.IsEmpty ? 1 : Math.Min(grantedChannels, Math.Max(1, workQueue.Count));
        long sentBytes = 0;
        var openHandles = new ConcurrentDictionary<int, SafeFileHandle>();
        try
        {
            for (int i = 0; i < expanded.Count; i++)
            {
                if (expanded[i].Size > 0)
                {
                    openHandles[i + 1] = File.OpenHandle(expanded[i].FullPath, FileMode.Open, FileAccess.Read,
                        FileShare.Read, FileOptions.Asynchronous | FileOptions.RandomAccess);
                }
            }

            // Spawn parallel TCP data lanes (laneId = 1..actualLanes)
            var laneTasks = new Task[actualLanes];
            for (int lane = 1; lane <= actualLanes; lane++)
            {
                byte laneId = (byte)lane;
                laneTasks[lane - 1] = Task.Run(async () =>
                {
                    using var laneClient = new TcpClient();
                    await laneClient.ConnectAsync(host, port, ct);
                    ConfigureHighSpeedSocket(laneClient.Client);
                    await using var laneStream = laneClient.GetStream();

                    // Bind & authenticate data lane
                    string macHex = Convert.ToHexString(HMACSHA256.HashData(sessionKey, Encoding.UTF8.GetBytes($"{sessionId}:{laneId}")));
                    var bindBytes = JsonSerializer.SerializeToUtf8Bytes(new { SESSION_ID = sessionId, LANE_ID = (int)laneId, MAC = macHex });
                    await WireProtocol.WriteFrameAsync(laneStream, WireProtocol.ModDataChannelBind, laneId, WireProtocol.FlagRequest, bindBytes, ct);
                    var bindAck = await WireProtocol.ReadFrameAsync(laneStream, 4096, ct)
                        ?? throw new EndOfStreamException("Data lane bind failed");
                    if (bindAck.Module != WireProtocol.ModDataChannelBind)
                        throw new InvalidDataException("Unexpected data lane bind reply");

                    ulong seq = 1;
                    byte[] plainBuf = ArrayPool<byte>.Shared.Rent(12 + WireProtocol.DefaultChunkSize);
                    try
                    {
                        while (workQueue.TryDequeue(out var job))
                        {
                            var h = openHandles[job.FileId];
                            BinaryPrimitives.WriteInt32LittleEndian(plainBuf.AsSpan(0, 4), job.FileId);
                            BinaryPrimitives.WriteInt64LittleEndian(plainBuf.AsSpan(4, 8), job.Offset);
                            int got = await RandomAccess.ReadAsync(h, plainBuf.AsMemory(12, job.Length), job.Offset, ct);
                            if (got != job.Length) throw new IOException($"Short read on {job.RelPath}");

                            byte[] enc = WireProtocol.EncryptGcm(sessionKey, 0, laneId, seq, plainBuf.AsSpan(0, 12 + job.Length));
                            await WireProtocol.WriteFrameAsync(laneStream, WireProtocol.ModDFileChunk, seq, WireProtocol.FlagRequest, enc, ct);
                            seq++;

                            long totalSent = Interlocked.Add(ref sentBytes, job.Length);
                            if ((seq & 0x0F) == 0)
                            {
                                double sec = Math.Max(0.05, clock.Elapsed.TotalSeconds);
                                ProgressChanged?.Invoke(new TransferProgress
                                {
                                    SessionId = sessionId,
                                    Direction = "send",
                                    PeerName = peerName,
                                    TotalFiles = manifest.Count,
                                    TransferredBytes = totalSent,
                                    TotalBytes = totalBytes,
                                    SpeedMBps = (totalSent / (1024.0 * 1024.0)) / sec,
                                    ActiveChannels = actualLanes,
                                    CurrentFile = job.RelPath,
                                    StatusMessage = $"发送中 ({actualLanes}通道并发)..."
                                });
                            }
                        }

                        await WireProtocol.WriteFrameAsync(laneStream, WireProtocol.ModDFileDone, seq, WireProtocol.FlagRequest, ReadOnlyMemory<byte>.Empty, ct);
                        _ = await WireProtocol.ReadFrameAsync(laneStream, 4096, ct);
                    }
                    finally
                    {
                        ArrayPool<byte>.Shared.Return(plainBuf);
                    }
                }, ct);
            }

            await Task.WhenAll(laneTasks);
        }
        finally
        {
            foreach (var h in openHandles.Values)
            {
                try { h.Dispose(); } catch { }
            }
        }

        // 6. Send session DONE on control lane and wait for SHA-256 commit ACK
        await WireProtocol.WriteFrameAsync(ctrlStream, WireProtocol.ModDFileDone, 99, WireProtocol.FlagRequest, ReadOnlyMemory<byte>.Empty, ct);
        var doneAck = await WireProtocol.ReadFrameAsync(ctrlStream, 8192, ct)
            ?? throw new EndOfStreamException("Missing final commit ACK");
        byte[] donePlain = WireProtocol.DecryptGcm(sessionKey, 1, 0, doneAck.Seq, doneAck.Payload);
        using var doneDoc = JsonDocument.Parse(donePlain);
        bool ok = doneDoc.RootElement.GetProperty("OK").GetBoolean();

        double elapsedSec = Math.Max(0.001, clock.Elapsed.TotalSeconds);
        double avgMBps = (totalBytes / (1024.0 * 1024.0)) / elapsedSec;

        var finalProg = new TransferProgress
        {
            SessionId = sessionId,
            Direction = "send",
            PeerName = peerName,
            CompletedFiles = ok ? manifest.Count : 0,
            TotalFiles = manifest.Count,
            TransferredBytes = totalBytes,
            TotalBytes = totalBytes,
            SpeedMBps = avgMBps,
            ActiveChannels = actualLanes,
            Completed = true,
            Success = ok,
            StatusMessage = ok ? $"发送完成 ({avgMBps:F1} MB/s, {actualLanes}通道)" : "对方校验失败"
        };
        _store.AddHistory(new TransferHistoryItem
        {
            Direction = "send",
            PeerName = peerName,
            PeerUdid = peerUdid,
            FileCount = manifest.Count,
            TotalBytes = totalBytes,
            AvgMBps = Math.Round(avgMBps, 2),
            ChannelsUsed = actualLanes,
            Success = ok,
            Summary = finalProg.StatusMessage,
            SavedPath = inputPaths.FirstOrDefault() ?? ""
        });
        ProgressChanged?.Invoke(finalProg);
        return finalProg;
    }

    public static List<(string FullPath, string RelPath, long Size)> ExpandInputPaths(IReadOnlyList<string> paths)
    {
        var list = new List<(string, string, long)>();
        foreach (var raw in paths)
        {
            var full = Path.GetFullPath(raw);
            if (File.Exists(full))
            {
                var fi = new FileInfo(full);
                list.Add((full, fi.Name, fi.Length));
            }
            else if (Directory.Exists(full))
            {
                string rootName = new DirectoryInfo(full).Name;
                foreach (var f in Directory.EnumerateFiles(full, "*", SearchOption.AllDirectories))
                {
                    var fi = new FileInfo(f);
                    string rel = Path.Combine(rootName, Path.GetRelativePath(full, f)).Replace('\\', '/');
                    list.Add((f, rel, fi.Length));
                }
            }
        }
        return list;
    }

    private static string AllocateUniqueTargetPath(string baseDir, string relPath)
    {
        string candidate = Path.GetFullPath(Path.Combine(baseDir, relPath));
        string baseFull = Path.GetFullPath(baseDir).TrimEnd(Path.DirectorySeparatorChar) + Path.DirectorySeparatorChar;
        if (!candidate.StartsWith(baseFull, StringComparison.OrdinalIgnoreCase))
            throw new InvalidDataException($"Escaped receive directory: {relPath}");
        if (!File.Exists(candidate)) return candidate;

        string dir = Path.GetDirectoryName(candidate)!;
        string stem = Path.GetFileNameWithoutExtension(candidate);
        string ext = Path.GetExtension(candidate);
        for (int n = 1; n < 10000; n++)
        {
            string next = Path.Combine(dir, $"{stem} ({n}){ext}");
            if (!File.Exists(next)) return next;
        }
        return Path.Combine(dir, $"{stem}-{Guid.NewGuid():N}{ext}");
    }

    public static async Task<string> ComputeFileSha256Async(string path, CancellationToken ct)
    {
        await using var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read, 128 * 1024, FileOptions.Asynchronous | FileOptions.SequentialScan);
        byte[] hash = await SHA256.HashDataAsync(fs, ct);
        return Convert.ToHexString(hash);
    }
}
