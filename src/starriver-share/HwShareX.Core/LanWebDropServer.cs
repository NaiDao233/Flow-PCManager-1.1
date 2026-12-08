using System.Buffers;
using System.Collections.Concurrent;
using System.Diagnostics;
using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace HwShareX.Core;

public sealed class SharedWebFile
{
    public string Id { get; init; } = "";
    public string FullPath { get; init; } = "";
    public string Name { get; init; } = "";
    public long Size { get; init; }
    public DateTimeOffset AddedAt { get; init; } = DateTimeOffset.Now;
}

/// <summary>
/// Clean-room, zero-admin, streaming HTTP/1.1 LAN QR/Web Fast Transfer server multiplexed on TCP 5684.
/// Works on HarmonyOS 5/6/7 (Mate 80 Pro Max), Android, iOS, iPadOS, macOS, and Windows browsers
/// with ZERO Wi-Fi card / P2P / Bluetooth restrictions and ZERO HttpListener urlacl admin requirements.
/// </summary>
public sealed class LanWebDropServer
{
    private static readonly HashSet<string> ReservedWinNames = new(StringComparer.OrdinalIgnoreCase)
    {
        "CON", "PRN", "AUX", "NUL",
        "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
        "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9"
    };

    private static readonly HashSet<string> DangerousExtensions = new(StringComparer.OrdinalIgnoreCase)
    {
        ".exe", ".com", ".bat", ".cmd", ".ps1", ".vbs", ".vbe", ".js", ".jse",
        ".msi", ".msp", ".scr", ".pif", ".cpl", ".reg", ".hta", ".lnk", ".dll", ".sys"
    };

    private readonly TrustStore _store;
    private readonly int _port;
    private readonly object _credLock = new();
    private string _token = "";
    private string _pin = "";
    private readonly ConcurrentDictionary<string, SharedWebFile> _sharedFiles = new(StringComparer.OrdinalIgnoreCase);
    private readonly ConcurrentDictionary<string, (int Fails, DateTimeOffset LockedUntil)> _pinThrottle = new();
    private string _latestMobileClipboard = "";

    public Func<string>? GetPcClipboardText { get; set; }
    public Action<string, string>? OnClipboardFromPhone { get; set; }
    public event Action<TransferProgress>? ProgressChanged;
    public event Action? SharedFilesChanged;

    public string Token { get { lock (_credLock) return _token; } }
    public string Pin { get { lock (_credLock) return _pin; } }

    public LanWebDropServer(TrustStore store, int port = CoapDiscoveryService.DefaultPort)
    {
        _store = store;
        _port = port;
        RotateCredentials();
    }

    public void RotateCredentials()
    {
        lock (_credLock)
        {
            _token = Convert.ToHexString(RandomNumberGenerator.GetBytes(8)); // 16 hex chars (64-bit)
            _pin = RandomNumberGenerator.GetInt32(100000, 1000000).ToString();
        }
        _pinThrottle.Clear();
    }

    public string GetQrUrl(string? overrideIp = null)
    {
        string ip = overrideIp ?? NetworkFilter.GetActivePhysicalSubnets().FirstOrDefault()?.LocalIp.ToString() ?? "127.0.0.1";
        return $"http://{ip}:{_port}/?t={Token}";
    }

    public string GetBaseUrl(string? overrideIp = null)
    {
        string ip = overrideIp ?? NetworkFilter.GetActivePhysicalSubnets().FirstOrDefault()?.LocalIp.ToString() ?? "127.0.0.1";
        return $"http://{ip}:{_port}/";
    }

    public IReadOnlyList<SharedWebFile> GetSharedFiles()
    {
        // Prune removed files lazily
        foreach (var kv in _sharedFiles)
        {
            if (!File.Exists(kv.Value.FullPath))
                _sharedFiles.TryRemove(kv.Key, out _);
        }
        return _sharedFiles.Values.OrderByDescending(f => f.AddedAt).ToList();
    }

    public int AddSharedPaths(IEnumerable<string> paths)
    {
        int added = 0;
        var expanded = MultiChannelTransferEngine.ExpandInputPaths(paths.ToList());
        foreach (var (full, rel, size) in expanded)
        {
            if (_sharedFiles.Values.Any(x => x.FullPath.Equals(full, StringComparison.OrdinalIgnoreCase)))
                continue;
            string id = Convert.ToHexString(RandomNumberGenerator.GetBytes(6)).ToLowerInvariant();
            _sharedFiles[id] = new SharedWebFile
            {
                Id = id,
                FullPath = full,
                Name = Path.GetFileName(rel),
                Size = size,
                AddedAt = DateTimeOffset.Now
            };
            added++;
        }
        if (added > 0) SharedFilesChanged?.Invoke();
        return added;
    }

    public void RemoveSharedFile(string id)
    {
        if (_sharedFiles.TryRemove(id, out _))
            SharedFilesChanged?.Invoke();
    }

    public void ClearSharedFiles()
    {
        if (!_sharedFiles.IsEmpty)
        {
            _sharedFiles.Clear();
            SharedFilesChanged?.Invoke();
        }
    }

    public static bool LooksLikeHttpPrefix(ReadOnlySpan<byte> first4)
    {
        if (first4.Length < 4) return false;
        return first4.SequenceEqual("GET "u8)
            || first4.SequenceEqual("POST"u8)
            || first4.SequenceEqual("HEAD"u8)
            || first4.SequenceEqual("PUT "u8)
            || first4.SequenceEqual("OPTI"u8)
            || first4.SequenceEqual("DELE"u8);
    }

    public async Task HandleHttpConnectionAsync(TcpClient client, NetworkStream stream, byte[] first4, CancellationToken ct)
    {
        var remoteIp = (client.Client.RemoteEndPoint as IPEndPoint)?.Address ?? IPAddress.None;
        if (remoteIp.IsIPv4MappedToIPv6) remoteIp = remoteIp.MapToIPv4();
        var physSubnets = NetworkFilter.GetActivePhysicalSubnets();
        bool allowed = IPAddress.IsLoopback(remoteIp)
            || physSubnets.Any(s => remoteIp.Equals(s.LocalIp) || NetworkFilter.IsSameSubnet(remoteIp, s.LocalIp, s.SubnetMask));
        if (!allowed)
        {
            await SendTextAsync(stream, 403, "Forbidden", "text/plain; charset=utf-8", "LAN access only.", ct);
            return;
        }

        // Read HTTP headers (up to 64 KB) while preserving any extra body bytes already read
        var req = await ReadHttpHeaderAsync(stream, first4, ct);
        if (req == null) return;

        string method = req.Method;
        string rawTarget = req.Target;
        int qIdx = rawTarget.IndexOf('?');
        string path = qIdx >= 0 ? rawTarget[..qIdx] : rawTarget;
        var query = ParseQuery(qIdx >= 0 ? rawTarget[(qIdx + 1)..] : "");

        // Extract auth token from query, header, or cookie
        string suppliedToken = "";
        if (query.TryGetValue("t", out var qt)) suppliedToken = qt;
        else if (req.Headers.TryGetValue("x-hwsharex-token", out var ht)) suppliedToken = ht;
        else if (req.Headers.TryGetValue("cookie", out var ck)) suppliedToken = ExtractCookie(ck, "hwx_token");

        bool authed = ConstantTimeEquals(suppliedToken, Token);

        // Public endpoints: "/" (renders PIN login or full portal if token valid), "/api/auth" (PIN exchange)
        if (method == "GET" && (path == "/" || path == "/index.html"))
        {
            string? setCookie = authed ? $"hwx_token={Token}; Path=/; HttpOnly; SameSite=Strict" : null;
            string html = BuildPortalHtml(_store.Config.DeviceName, authed);
            await SendTextAsync(stream, 200, "OK", "text/html; charset=utf-8", html, ct, setCookie);
            return;
        }

        if (method == "POST" && path == "/api/auth")
        {
            await HandlePinAuthAsync(stream, remoteIp.ToString(), req, ct);
            return;
        }

        if (!authed)
        {
            await SendJsonAsync(stream, 401, "Unauthorized", new { ok = false, error = "未授权：请扫描电脑端二维码或输入 6 位口令" }, ct);
            return;
        }

        if (method == "GET" && path == "/api/info")
        {
            var shared = GetSharedFiles().Select(f => new { id = f.Id, name = f.Name, size = f.Size }).ToList();
            var recent = _store.History.Take(10).Select(h => new
            {
                time = h.Time.ToString("HH:mm:ss"),
                direction = h.Direction,
                peer = h.PeerName,
                summary = h.Summary
            }).ToList();
            await SendJsonAsync(stream, 200, "OK", new
            {
                ok = true,
                deviceName = _store.Config.DeviceName,
                receiveDir = _store.Config.ReceiveDirectory,
                sharedFiles = shared,
                recentHistory = recent
            }, ct);
            return;
        }

        if (method == "POST" && path == "/api/upload")
        {
            await HandleUploadAsync(stream, remoteIp.ToString(), query, req, ct);
            return;
        }

        if (method is "GET" or "HEAD" && path.StartsWith("/api/download/", StringComparison.Ordinal))
        {
            string id = path["/api/download/".Length..];
            await HandleDownloadAsync(stream, id, method == "HEAD", req.Headers, ct);
            return;
        }

        if (method == "GET" && path == "/api/clipboard")
        {
            string pcText = "";
            try { pcText = GetPcClipboardText?.Invoke() ?? _latestMobileClipboard; } catch { pcText = _latestMobileClipboard; }
            await SendJsonAsync(stream, 200, "OK", new { ok = true, text = pcText }, ct);
            return;
        }

        if (method == "POST" && path == "/api/clipboard")
        {
            byte[] body = await ReadBoundedBodyAsync(stream, req, 1024 * 1024, ct);
            using var doc = JsonDocument.Parse(body.Length == 0 ? "{}"u8.ToArray() : body);
            string text = doc.RootElement.TryGetProperty("text", out var tEl) ? (tEl.GetString() ?? "") : "";
            _latestMobileClipboard = text;
            try { OnClipboardFromPhone?.Invoke(text, remoteIp.ToString()); } catch { }
            _store.AddHistory(new TransferHistoryItem
            {
                Direction = "recv",
                PeerName = $"手机快传 ({remoteIp})",
                PeerUdid = "web-drop",
                FileCount = 1,
                TotalBytes = Encoding.UTF8.GetByteCount(text),
                ChannelsUsed = 1,
                Success = true,
                Summary = $"收到剪贴板文本 ({text.Length} 字)",
                SavedPath = _store.Config.ReceiveDirectory
            });
            await SendJsonAsync(stream, 200, "OK", new { ok = true, length = text.Length }, ct);
            return;
        }

        await SendJsonAsync(stream, 404, "Not Found", new { ok = false, error = "Not Found" }, ct);
    }

    private async Task HandlePinAuthAsync(NetworkStream stream, string remoteIp, HttpRequestHead req, CancellationToken ct)
    {
        if (_pinThrottle.TryGetValue(remoteIp, out var st) && st.LockedUntil > DateTimeOffset.UtcNow)
        {
            await SendJsonAsync(stream, 429, "Too Many Requests", new { ok = false, error = "口令错误次数过多，请 30 秒后再试" }, ct);
            return;
        }

        byte[] body = await ReadBoundedBodyAsync(stream, req, 4096, ct);
        string pin = "";
        try
        {
            using var doc = JsonDocument.Parse(body);
            if (doc.RootElement.TryGetProperty("pin", out var pEl)) pin = (pEl.GetString() ?? "").Trim();
        }
        catch { }

        if (ConstantTimeEquals(pin, Pin))
        {
            _pinThrottle.TryRemove(remoteIp, out _);
            string cookie = $"hwx_token={Token}; Path=/; HttpOnly; SameSite=Strict";
            await SendJsonAsync(stream, 200, "OK", new { ok = true, token = Token }, ct, cookie);
        }
        else
        {
            var next = _pinThrottle.AddOrUpdate(remoteIp,
                _ => (1, DateTimeOffset.MinValue),
                (_, old) =>
                {
                    int f = old.Fails + 1;
                    return (f, f >= 5 ? DateTimeOffset.UtcNow.AddSeconds(30) : DateTimeOffset.MinValue);
                });
            await SendJsonAsync(stream, 401, "Unauthorized", new { ok = false, error = $"口令错误（剩余 {Math.Max(0, 5 - next.Fails)} 次机会）" }, ct);
        }
    }

    private async Task HandleUploadAsync(
        NetworkStream stream, string remoteIp, Dictionary<string, string> query, HttpRequestHead req, CancellationToken ct)
    {
        if (!req.Headers.TryGetValue("content-length", out var clStr) || !long.TryParse(clStr, out long contentLength) || contentLength < 0)
        {
            await SendJsonAsync(stream, 411, "Length Required", new { ok = false, error = "缺少有效 Content-Length" }, ct);
            return;
        }

        string rawName = query.TryGetValue("name", out var qn) ? qn : "";
        if (string.IsNullOrWhiteSpace(rawName) && req.Headers.TryGetValue("x-file-name", out var hn))
            rawName = Uri.UnescapeDataString(hn);
        if (string.IsNullOrWhiteSpace(rawName))
            rawName = $"PhoneFile_{DateTime.Now:yyyyMMdd_HHmmss}.bin";

        string safeFileName = SanitizeSingleFileName(rawName);
        bool dangerousExt = _store.Config.BlockDangerousAutoAcceptExtensions &&
                            DangerousExtensions.Contains(Path.GetExtension(safeFileName));
        if (dangerousExt)
        {
            // Keep safe by neutralizing executable extension into .download so phone uploads never auto-arm scripts/exes
            safeFileName += ".download";
        }

        Directory.CreateDirectory(_store.Config.ReceiveDirectory);
        string finalPath = AllocateUniqueFilePath(_store.Config.ReceiveDirectory, safeFileName);
        string partPath = finalPath + $".web-{Guid.NewGuid():N}.part";
        var clock = Stopwatch.StartNew();
        long received = 0;

        try
        {
            using var sha = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
            await using (var fs = new FileStream(partPath, FileMode.Create, FileAccess.Write, FileShare.None,
                256 * 1024, FileOptions.Asynchronous | FileOptions.SequentialScan))
            {
                if (contentLength > 0 && req.BodyPrefix.Length > 0)
                {
                    int take = (int)Math.Min(contentLength, req.BodyPrefix.Length);
                    await fs.WriteAsync(req.BodyPrefix.AsMemory(0, take), ct);
                    sha.AppendData(req.BodyPrefix, 0, take);
                    received += take;
                }

                byte[] buf = ArrayPool<byte>.Shared.Rent(256 * 1024);
                try
                {
                    int notifyCounter = 0;
                    while (received < contentLength)
                    {
                        int want = (int)Math.Min(buf.Length, contentLength - received);
                        int n = await stream.ReadAsync(buf.AsMemory(0, want), ct);
                        if (n <= 0) throw new EndOfStreamException("上传连接意外中断");
                        await fs.WriteAsync(buf.AsMemory(0, n), ct);
                        sha.AppendData(buf, 0, n);
                        received += n;

                        if ((++notifyCounter & 0x07) == 0)
                        {
                            double sec = Math.Max(0.05, clock.Elapsed.TotalSeconds);
                            ProgressChanged?.Invoke(new TransferProgress
                            {
                                SessionId = "web-drop",
                                Direction = "recv",
                                PeerName = $"手机扫码快传 ({remoteIp})",
                                TotalFiles = 1,
                                TransferredBytes = received,
                                TotalBytes = contentLength,
                                SpeedMBps = (received / (1024.0 * 1024.0)) / sec,
                                ActiveChannels = 1,
                                CurrentFile = safeFileName,
                                StatusMessage = $"扫码接收 {safeFileName} ({(received / (1024.0 * 1024.0)) / sec:F1} MB/s)..."
                            });
                        }
                    }
                }
                finally
                {
                    ArrayPool<byte>.Shared.Return(buf);
                }
                await fs.FlushAsync(ct);
            }

            File.Move(partPath, finalPath, overwrite: true);
            string shaHex = Convert.ToHexString(sha.GetHashAndReset());
            double elapsed = Math.Max(0.001, clock.Elapsed.TotalSeconds);
            double mbps = (received / (1024.0 * 1024.0)) / elapsed;

            _store.AddHistory(new TransferHistoryItem
            {
                Direction = "recv",
                PeerName = $"手机快传 ({remoteIp})",
                PeerUdid = "web-drop",
                FileCount = 1,
                TotalBytes = received,
                AvgMBps = Math.Round(mbps, 2),
                ChannelsUsed = 1,
                Success = true,
                Summary = $"{Path.GetFileName(finalPath)} ({mbps:F1} MB/s)",
                SavedPath = finalPath
            });
            ProgressChanged?.Invoke(new TransferProgress
            {
                SessionId = "web-drop",
                Direction = "recv",
                PeerName = $"手机扫码快传 ({remoteIp})",
                CompletedFiles = 1,
                TotalFiles = 1,
                TransferredBytes = received,
                TotalBytes = contentLength,
                SpeedMBps = mbps,
                ActiveChannels = 1,
                CurrentFile = Path.GetFileName(finalPath),
                Completed = true,
                Success = true,
                StatusMessage = $"扫码接收完成: {Path.GetFileName(finalPath)} ({mbps:F1} MB/s)",
                SavedFiles = [finalPath]
            });

            await SendJsonAsync(stream, 200, "OK", new
            {
                ok = true,
                savedName = Path.GetFileName(finalPath),
                size = received,
                mbps = Math.Round(mbps, 2),
                sha256 = shaHex,
                renamedForSafety = dangerousExt
            }, ct);
        }
        catch (Exception ex)
        {
            if (File.Exists(partPath)) { try { File.Delete(partPath); } catch { } }
            _store.Log($"WebDrop upload failed ({remoteIp}): {ex.Message}");
            try { await SendJsonAsync(stream, 500, "Internal Server Error", new { ok = false, error = ex.Message }, ct); } catch { }
        }
    }

    private async Task HandleDownloadAsync(
        NetworkStream stream, string id, bool headOnly, Dictionary<string, string> headers, CancellationToken ct)
    {
        if (!_sharedFiles.TryGetValue(id, out var sf) || !File.Exists(sf.FullPath))
        {
            await SendJsonAsync(stream, 404, "Not Found", new { ok = false, error = "文件已不存在或已取消共享" }, ct);
            return;
        }

        var fi = new FileInfo(sf.FullPath);
        long totalLen = fi.Length;
        long start = 0;
        long end = totalLen > 0 ? totalLen - 1 : 0;
        bool isPartial = false;

        if (totalLen > 0 && headers.TryGetValue("range", out var rangeVal) &&
            rangeVal.StartsWith("bytes=", StringComparison.OrdinalIgnoreCase))
        {
            var spec = rangeVal[6..].Split(',')[0].Trim();
            var parts = spec.Split('-');
            if (parts.Length == 2)
            {
                if (long.TryParse(parts[0], out var s)) start = Math.Clamp(s, 0, totalLen - 1);
                if (!string.IsNullOrEmpty(parts[1]) && long.TryParse(parts[1], out var e)) end = Math.Clamp(e, start, totalLen - 1);
                isPartial = true;
            }
        }

        long sendLen = totalLen == 0 ? 0 : (end - start + 1);
        string asciiFallback = new string(sf.Name.Select(c => c >= 32 && c < 127 && c != '"' && c != '\\' ? c : '_').ToArray());
        string utf8Encoded = Uri.EscapeDataString(sf.Name);

        var sb = new StringBuilder();
        sb.Append(isPartial ? "HTTP/1.1 206 Partial Content\r\n" : "HTTP/1.1 200 OK\r\n");
        sb.Append("Content-Type: application/octet-stream\r\n");
        sb.Append($"Content-Disposition: attachment; filename=\"{asciiFallback}\"; filename*=UTF-8''{utf8Encoded}\r\n");
        sb.Append("Accept-Ranges: bytes\r\n");
        if (isPartial) sb.Append($"Content-Range: bytes {start}-{end}/{totalLen}\r\n");
        sb.Append($"Content-Length: {sendLen}\r\n");
        sb.Append("Cache-Control: no-store\r\n");
        sb.Append("Connection: close\r\n\r\n");

        byte[] hdrBytes = Encoding.ASCII.GetBytes(sb.ToString());
        await stream.WriteAsync(hdrBytes, ct);
        if (headOnly || sendLen == 0) { await stream.FlushAsync(ct); return; }

        await using var fs = new FileStream(sf.FullPath, FileMode.Open, FileAccess.Read, FileShare.Read,
            256 * 1024, FileOptions.Asynchronous | FileOptions.SequentialScan);
        if (start > 0) fs.Seek(start, SeekOrigin.Begin);

        byte[] buf = ArrayPool<byte>.Shared.Rent(256 * 1024);
        long remain = sendLen;
        try
        {
            while (remain > 0)
            {
                int n = await fs.ReadAsync(buf.AsMemory(0, (int)Math.Min(buf.Length, remain)), ct);
                if (n <= 0) break;
                await stream.WriteAsync(buf.AsMemory(0, n), ct);
                remain -= n;
            }
            await stream.FlushAsync(ct);
        }
        finally
        {
            ArrayPool<byte>.Shared.Return(buf);
        }
    }

    private sealed class HttpRequestHead
    {
        public string Method { get; init; } = "";
        public string Target { get; init; } = "/";
        public Dictionary<string, string> Headers { get; } = new(StringComparer.OrdinalIgnoreCase);
        public byte[] BodyPrefix { get; init; } = [];
    }

    private static int FindHeaderEnd(MemoryStream ms) =>
        ms.GetBuffer().AsSpan(0, (int)ms.Length).IndexOf("\r\n\r\n"u8);

    private static async Task<HttpRequestHead?> ReadHttpHeaderAsync(NetworkStream stream, byte[] first4, CancellationToken ct)
    {
        using var ms = new MemoryStream(4096);
        ms.Write(first4);
        byte[] tmp = new byte[4096];
        int headerEnd = -1;

        while (ms.Length < 65536)
        {
            headerEnd = FindHeaderEnd(ms);
            if (headerEnd >= 0) break;
            int n = await stream.ReadAsync(tmp, ct);
            if (n <= 0) return null;
            ms.Write(tmp, 0, n);
        }
        if (headerEnd < 0) return null;

        byte[] all = ms.ToArray();
        string headerText = Encoding.ASCII.GetString(all, 0, headerEnd);
        string[] lines = headerText.Split("\r\n");
        if (lines.Length == 0) return null;

        string[] reqLine = lines[0].Split(' ', 3, StringSplitOptions.RemoveEmptyEntries);
        if (reqLine.Length < 2) return null;

        int bodyStart = headerEnd + 4;
        byte[] prefix = bodyStart < all.Length ? all[bodyStart..] : [];
        var head = new HttpRequestHead { Method = reqLine[0].ToUpperInvariant(), Target = reqLine[1], BodyPrefix = prefix };
        for (int i = 1; i < lines.Length; i++)
        {
            int colon = lines[i].IndexOf(':');
            if (colon > 0)
                head.Headers[lines[i][..colon].Trim()] = lines[i][(colon + 1)..].Trim();
        }
        return head;
    }

    private static async Task<byte[]> ReadBoundedBodyAsync(NetworkStream stream, HttpRequestHead req, int maxBytes, CancellationToken ct)
    {
        int len = 0;
        if (req.Headers.TryGetValue("content-length", out var cl) && int.TryParse(cl, out var v))
            len = Math.Clamp(v, 0, maxBytes);
        if (len == 0) return [];
        byte[] buf = new byte[len];
        int got = Math.Min(len, req.BodyPrefix.Length);
        if (got > 0) Buffer.BlockCopy(req.BodyPrefix, 0, buf, 0, got);
        while (got < len)
        {
            int n = await stream.ReadAsync(buf.AsMemory(got, len - got), ct);
            if (n <= 0) break;
            got += n;
        }
        return got == len ? buf : buf[..got];
    }

    private static Dictionary<string, string> ParseQuery(string qs)
    {
        var dict = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        if (string.IsNullOrEmpty(qs)) return dict;
        foreach (var pair in qs.Split('&', StringSplitOptions.RemoveEmptyEntries))
        {
            int eq = pair.IndexOf('=');
            if (eq > 0)
                dict[Uri.UnescapeDataString(pair[..eq].Replace('+', ' '))] =
                    Uri.UnescapeDataString(pair[(eq + 1)..].Replace('+', ' '));
        }
        return dict;
    }

    private static string ExtractCookie(string cookieHeader, string name)
    {
        foreach (var part in cookieHeader.Split(';'))
        {
            int eq = part.IndexOf('=');
            if (eq > 0 && part[..eq].Trim().Equals(name, StringComparison.OrdinalIgnoreCase))
                return part[(eq + 1)..].Trim();
        }
        return "";
    }

    private static bool ConstantTimeEquals(string a, string b)
    {
        if (string.IsNullOrEmpty(a) || string.IsNullOrEmpty(b)) return false;
        byte[] ba = Encoding.UTF8.GetBytes(a);
        byte[] bb = Encoding.UTF8.GetBytes(b);
        return ba.Length == bb.Length && CryptographicOperations.FixedTimeEquals(ba, bb);
    }

    public static string SanitizeSingleFileName(string raw)
    {
        string leaf = raw.Replace('\\', '/');
        int slash = leaf.LastIndexOf('/');
        if (slash >= 0) leaf = leaf[(slash + 1)..];
        leaf = leaf.Trim().Trim('.');
        foreach (char bad in Path.GetInvalidFileNameChars()) leaf = leaf.Replace(bad, '_');
        leaf = leaf.Replace(':', '_');
        if (string.IsNullOrWhiteSpace(leaf) || leaf is "." or "..")
            leaf = $"File_{DateTime.Now:yyyyMMdd_HHmmss}.bin";
        string stem = Path.GetFileNameWithoutExtension(leaf);
        if (ReservedWinNames.Contains(stem))
            leaf = "_" + leaf;
        return leaf;
    }

    private static string AllocateUniqueFilePath(string baseDir, string fileName)
    {
        string baseFull = Path.GetFullPath(baseDir).TrimEnd(Path.DirectorySeparatorChar) + Path.DirectorySeparatorChar;
        string candidate = Path.GetFullPath(Path.Combine(baseDir, fileName));
        if (!candidate.StartsWith(baseFull, StringComparison.OrdinalIgnoreCase))
            throw new InvalidDataException($"Path escaped receive directory: {fileName}");
        if (!File.Exists(candidate)) return candidate;

        string stem = Path.GetFileNameWithoutExtension(fileName);
        string ext = Path.GetExtension(fileName);
        for (int i = 1; i < 10000; i++)
        {
            string next = Path.Combine(baseDir, $"{stem} ({i}){ext}");
            if (!File.Exists(next)) return next;
        }
        return Path.Combine(baseDir, $"{stem}-{Guid.NewGuid():N}{ext}");
    }

    private static Task SendJsonAsync(NetworkStream stream, int code, string reason, object payload, CancellationToken ct, string? setCookie = null) =>
        SendTextAsync(stream, code, reason, "application/json; charset=utf-8", JsonSerializer.Serialize(payload), ct, setCookie);

    private static async Task SendTextAsync(
        NetworkStream stream, int code, string reason, string contentType, string body, CancellationToken ct, string? setCookie = null)
    {
        byte[] bodyBytes = Encoding.UTF8.GetBytes(body);
        var sb = new StringBuilder();
        sb.Append($"HTTP/1.1 {code} {reason}\r\n");
        sb.Append($"Content-Type: {contentType}\r\n");
        sb.Append($"Content-Length: {bodyBytes.Length}\r\n");
        sb.Append("Cache-Control: no-store\r\n");
        sb.Append("X-Content-Type-Options: nosniff\r\n");
        if (!string.IsNullOrEmpty(setCookie)) sb.Append($"Set-Cookie: {setCookie}\r\n");
        sb.Append("Connection: close\r\n\r\n");
        byte[] hdr = Encoding.ASCII.GetBytes(sb.ToString());
        await stream.WriteAsync(hdr, ct);
        await stream.WriteAsync(bodyBytes, ct);
        await stream.FlushAsync(ct);
    }

    private static string BuildPortalHtml(string deviceName, bool authed)
    {
        string safeTitle = WebUtility.HtmlEncode(deviceName);
        string initAuth = authed ? "true" : "false";
        return $$"""
<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no">
<title>HwShareX 局域网极速快传 · {{safeTitle}}</title>
<style>
  :root { --bg:#f4f6fb; --card:#fff; --pri:#0a59f7; --pri2:#e8f1ff; --txt:#141e33; --sub:#64748b; --ok:#16a34a; --err:#dc2626; }
  * { box-sizing:border-box; font-family:-apple-system,BlinkMacSystemFont,"HarmonyOS Sans SC","PingFang SC","Microsoft YaHei",sans-serif; }
  body { margin:0; background:var(--bg); color:var(--txt); padding:16px; max-width:560px; margin:0 auto; }
  .head { display:flex; align-items:center; justify-content:space-between; margin-bottom:14px; }
  .head h1 { margin:0; font-size:19px; }
  .pill { background:var(--pri2); color:var(--pri); font-size:11px; font-weight:600; padding:4px 10px; border-radius:99px; }
  .card { background:var(--card); border-radius:16px; padding:16px; margin-bottom:14px; box-shadow:0 2px 10px rgba(15,23,42,.05); }
  .card h2 { margin:0 0 10px; font-size:15px; display:flex; justify-content:space-between; align-items:center; }
  .btn { border:none; border-radius:12px; padding:12px 16px; font-size:14px; font-weight:600; cursor:pointer; display:inline-flex; align-items:center; justify-content:center; gap:6px; }
  .btn-pri { background:var(--pri); color:#fff; width:100%; }
  .btn-sec { background:#eef2fa; color:var(--txt); padding:8px 12px; font-size:13px; }
  .btn:disabled { opacity:.55; }
  .drop { border:2px dashed #b8d2ff; background:#f7faff; border-radius:14px; padding:22px 12px; text-align:center; color:#3b4e70; margin-bottom:10px; }
  .prog-wrap { background:#e2e8f0; border-radius:99px; height:8px; overflow:hidden; margin:10px 0 6px; }
  .prog { height:100%; width:0%; background:var(--pri); transition:width .12s; }
  .muted { font-size:12px; color:var(--sub); }
  .item { display:flex; align-items:center; justify-content:space-between; padding:10px 0; border-bottom:1px solid #f1f5f9; gap:10px; }
  .item:last-child { border-bottom:none; }
  .fname { font-size:13.5px; font-weight:500; word-break:break-all; }
  textarea, input { width:100%; border:1.5px solid #dbe2ef; border-radius:12px; padding:10px 12px; font-size:14px; outline:none; }
  textarea:focus, input:focus { border-color:var(--pri); }
  .row { display:flex; gap:8px; margin-top:8px; }
  .hide { display:none !important; }
  .ok { color:var(--ok); } .err { color:var(--err); }
</style>
</head>
<body>
  <div class="head">
    <h1>⚡ HwShareX 极速快传</h1>
    <span class="pill">{{safeTitle}}</span>
  </div>

  <div id="authCard" class="card">
    <h2>🔒 输入电脑端 6 位连接口令</h2>
    <p class="muted" style="margin:0 0 10px">或直接用手机扫描 HwShareX 窗口上的二维码免密直连。</p>
    <input id="pinInput" type="tel" maxlength="6" placeholder="请输入 6 位数字口令">
    <div style="height:10px"></div>
    <button class="btn btn-pri" onclick="submitPin()">确认连接</button>
    <div id="authMsg" class="muted err" style="margin-top:8px"></div>
  </div>

  <div id="mainApp" class="hide">
    <div class="card">
      <h2>📤 手机发文件给电脑 <span class="muted">不限大小 · 局域网满速</span></h2>
      <div class="drop" onclick="document.getElementById('fileIn').click()">
        <div style="font-size:26px;margin-bottom:4px">📁</div>
        <div style="font-weight:600">点击选择照片、视频或任意文件（支持多选）</div>
        <div class="muted" style="margin-top:4px">直接流式写入电脑接收目录，无需安装任何 App</div>
      </div>
      <input id="fileIn" type="file" multiple class="hide" onchange="uploadSelected(this.files)">
      <div id="upBox" class="hide">
        <div class="prog-wrap"><div id="upBar" class="prog"></div></div>
        <div id="upStat" class="muted">准备上传...</div>
      </div>
      <div id="upLog" style="margin-top:8px"></div>
    </div>

    <div class="card">
      <h2>📥 电脑共享给手机 <button class="btn btn-sec" onclick="refreshInfo()">刷新列表</button></h2>
      <div id="sharedList" class="muted">正在加载...</div>
    </div>

    <div class="card">
      <h2>📋 双向剪贴板秒传</h2>
      <textarea id="clipTxt" rows="3" placeholder="在这里粘贴文字/链接发给电脑，或点下方读取电脑剪贴板"></textarea>
      <div class="row">
        <button class="btn btn-pri" style="flex:1" onclick="sendClip()">发送到电脑</button>
        <button class="btn btn-sec" style="flex:1" onclick="pullClip()">获取电脑剪贴板</button>
      </div>
      <div id="clipMsg" class="muted" style="margin-top:6px"></div>
    </div>
  </div>

<script>
let authed = {{initAuth}};
const qp = new URLSearchParams(location.search);
let token = qp.get('t') || '';

function apiHeaders(extra) {
  const h = Object.assign({}, extra || {});
  if (token) h['X-HwShareX-Token'] = token;
  return h;
}
function fmtSize(b) {
  if (b < 1024) return b + ' B';
  if (b < 1048576) return (b/1024).toFixed(1) + ' KB';
  if (b < 1073741824) return (b/1048576).toFixed(2) + ' MB';
  return (b/1073741824).toFixed(2) + ' GB';
}
function showApp() {
  document.getElementById('authCard').classList.add('hide');
  document.getElementById('mainApp').classList.remove('hide');
  refreshInfo();
}
async function submitPin() {
  const pin = document.getElementById('pinInput').value.trim();
  const res = await fetch('/api/auth', { method:'POST', headers:{'Content-Type':'application/json'}, body:JSON.stringify({pin}) });
  const j = await res.json();
  if (j.ok) { token = j.token; authed = true; showApp(); }
  else document.getElementById('authMsg').textContent = j.error || '验证失败';
}
async function refreshInfo() {
  try {
    const res = await fetch('/api/info', { headers: apiHeaders() });
    if (res.status === 401) { document.getElementById('authCard').classList.remove('hide'); document.getElementById('mainApp').classList.add('hide'); return; }
    const j = await res.json();
    const box = document.getElementById('sharedList');
    if (!j.sharedFiles || j.sharedFiles.length === 0) {
      box.innerHTML = '<div class="muted">电脑端暂未添加共享文件。在电脑端将文件拖入 HwShareX 或点击「共享给手机」即可在此下载。</div>';
      return;
    }
    box.innerHTML = j.sharedFiles.map(f => {
      const q = token ? ('?t=' + encodeURIComponent(token)) : '';
      return `<div class="item"><div><div class="fname">${esc(f.name)}</div><div class="muted">${fmtSize(f.size)}</div></div><a class="btn btn-sec" href="/api/download/${f.id}${q}" download>下载</a></div>`;
    }).join('');
  } catch (e) { document.getElementById('sharedList').textContent = '刷新失败: ' + e; }
}
function esc(s) { return s.replace(/[&<>"']/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c])); }
async function uploadSelected(files) {
  if (!files || !files.length) return;
  const upBox = document.getElementById('upBox'), bar = document.getElementById('upBar'), stat = document.getElementById('upStat'), log = document.getElementById('upLog');
  upBox.classList.remove('hide');
  for (let i = 0; i < files.length; i++) {
    const f = files[i];
    bar.style.width = '0%';
    stat.textContent = `(${i+1}/${files.length}) 正在上传 ${f.name} (${fmtSize(f.size)})...`;
    try {
      const r = await uploadOne(f, (loaded, total, mbps) => {
        const pct = total > 0 ? Math.min(100, (loaded * 100 / total)).toFixed(1) : 100;
        bar.style.width = pct + '%';
        stat.textContent = `(${i+1}/${files.length}) ${f.name} · ${pct}% · ${mbps.toFixed(1)} MB/s`;
      });
      const div = document.createElement('div');
      div.className = 'muted ok';
      div.textContent = `✔ 已保存: ${r.savedName} (${fmtSize(r.size)}, ${r.mbps} MB/s)`;
      log.prepend(div);
    } catch (err) {
      const div = document.createElement('div');
      div.className = 'muted err';
      div.textContent = `✖ ${f.name} 上传失败: ${err}`;
      log.prepend(div);
    }
  }
  stat.textContent = `全部 ${files.length} 个文件上传完成！`;
  document.getElementById('fileIn').value = '';
}
function uploadOne(file, onProg) {
  return new Promise((resolve, reject) => {
    const xhr = new XMLHttpRequest();
    const t0 = performance.now();
    const url = '/api/upload?name=' + encodeURIComponent(file.name) + (token ? ('&t=' + encodeURIComponent(token)) : '');
    xhr.open('POST', url, true);
    if (token) xhr.setRequestHeader('X-HwShareX-Token', token);
    xhr.upload.onprogress = e => {
      if (e.lengthComputable) {
        const dt = Math.max(0.05, (performance.now() - t0) / 1000);
        onProg(e.loaded, e.total, (e.loaded / 1048576) / dt);
      }
    };
    xhr.onload = () => {
      try {
        const j = JSON.parse(xhr.responseText);
        if (xhr.status === 200 && j.ok) resolve(j);
        else reject(j.error || ('HTTP ' + xhr.status));
      } catch { reject('HTTP ' + xhr.status); }
    };
    xhr.onerror = () => reject('网络连接中断');
    xhr.send(file);
  });
}
async function sendClip() {
  const txt = document.getElementById('clipTxt').value;
  if (!txt) return;
  const res = await fetch('/api/clipboard', { method:'POST', headers: apiHeaders({'Content-Type':'application/json'}), body:JSON.stringify({text:txt}) });
  const j = await res.json();
  document.getElementById('clipMsg').textContent = j.ok ? `✔ 已发送到电脑剪贴板 (${j.length} 字)` : (j.error || '发送失败');
}
async function pullClip() {
  const res = await fetch('/api/clipboard', { headers: apiHeaders() });
  const j = await res.json();
  if (j.ok) {
    document.getElementById('clipTxt').value = j.text || '';
    if (navigator.clipboard && j.text) { try { await navigator.clipboard.writeText(j.text); } catch {} }
    document.getElementById('clipMsg').textContent = j.text ? `✔ 已获取电脑剪贴板 (${j.text.length} 字)` : '电脑剪贴板当前为空';
  }
}
if (authed) showApp();
</script>
</body>
</html>
""";
    }
}
