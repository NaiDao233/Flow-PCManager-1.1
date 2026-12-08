using System.Net;
using System.Net.NetworkInformation;
using System.Security.Cryptography;
using System.Text;

namespace HwShareX.Core;

public static class CliCommands
{
    public static async Task<int> ExecuteAsync(string[] args, TextWriter stdout, TextWriter stderr)
    {
        if (args.Length == 0 || args[0] is "-h" or "--help" or "help")
        {
            PrintUsage(stdout);
            return 0;
        }

        string cmd = args[0].TrimStart('-').ToLowerInvariant();
        string[] rest = args[1..];
        var store = new TrustStore();

        return cmd switch
        {
            "diagnose" => RunDiagnose(store, stdout),
            "discover" => await RunDiscoverAsync(store, rest, stdout),
            "trust" => RunTrust(store, rest, stdout, stderr),
            "serve" => await RunServeAsync(store, rest, stdout),
            "send" or "send-cli" => await RunSendAsync(store, rest, stdout, stderr),
            "selftest" => await RunSelfTestAsync(stdout),
            _ => Unknown(cmd, stdout, stderr)
        };
    }

    private static int Unknown(string cmd, TextWriter stdout, TextWriter stderr)
    {
        stderr.WriteLine($"未知命令: {cmd}");
        PrintUsage(stdout);
        return 2;
    }

    private static void PrintUsage(TextWriter stdout)
    {
        stdout.WriteLine("""
HwShareX 1.0.0 — HwPcMod 自研多通道星河互联高速传输引擎 (UDP/TCP 5684)

用法:
  HwShareX --diagnose                              检测物理子网、已隔离的 VPN/虚拟网卡与 5684 端口状态
  HwShareX --discover [--seconds 5] [--trace]      扫描局域网内开启华为分享/星河互联的设备
  HwShareX --serve [--port 5684] [--dest <目录>] [--trace] 常驻监听接收
  HwShareX --send-cli --to <IP[:端口]> [--channels 4] <文件/目录...>
  HwShareX --trust list | add <UDID> <名称> | remove <UDID>
  HwShareX --selftest                              运行全套单元测试 + 4 通道并发加密回环压测
""");
    }

    public static int RunDiagnose(TrustStore store, TextWriter stdout)
    {
        stdout.WriteLine($"=== HwShareX 网络诊断 (本机 UDID: {store.Config.LocalUdid[..16]}...) ===");
        var physical = NetworkFilter.GetActivePhysicalSubnets();
        stdout.WriteLine($"有效物理局域网子网 ({physical.Count}):");
        foreach (var s in physical)
        {
            stdout.WriteLine($"  [OK] {s.AdapterName} | {s.Description} | IP={s.LocalIp} Mask={s.SubnetMask} Broadcast={s.BroadcastIp}");
        }

        stdout.WriteLine("\n已自动隔离的 VPN / 虚拟网卡:");
        int blocked = 0;
        foreach (var nic in NetworkInterface.GetAllNetworkInterfaces())
        {
            if (nic.OperationalStatus != OperationalStatus.Up) continue;
            if (nic.NetworkInterfaceType == NetworkInterfaceType.Loopback) continue;
            if (NetworkFilter.IsVpnOrVirtualName(nic.Name) || NetworkFilter.IsVpnOrVirtualName(nic.Description) ||
                nic.NetworkInterfaceType == NetworkInterfaceType.Tunnel)
            {
                var ips = nic.GetIPProperties().UnicastAddresses
                    .Where(u => u.Address.AddressFamily == System.Net.Sockets.AddressFamily.InterNetwork)
                    .Select(u => u.Address.ToString());
                stdout.WriteLine($"  [ISOLATED] {nic.Name} | {nic.Description} | Type={nic.NetworkInterfaceType} | IP={string.Join(",", ips)}");
                blocked++;
            }
        }
        if (blocked == 0) stdout.WriteLine("  (无活跃 VPN/虚拟网卡)");

        stdout.WriteLine($"\n配置目录: {store.DataDir}");
        stdout.WriteLine($"接收目录: {store.Config.ReceiveDirectory}");
        stdout.WriteLine($"并行通道数: {store.Config.MaxParallelChannels} | 已信任设备数: {store.Config.TrustedDevices.Count}");
        return 0;
    }

    public static async Task<int> RunDiscoverAsync(TrustStore store, string[] args, TextWriter stdout)
    {
        int seconds = 5;
        for (int i = 0; i < args.Length; i++)
        {
            if (args[i] == "--seconds" && i + 1 < args.Length && int.TryParse(args[i + 1], out var s)) seconds = Math.Clamp(s, 1, 60);
            if (args[i] == "--trace") store.Config.EnableTraceHex = true;
        }
        using var disc = new CoapDiscoveryService(store, store.Config.Port);
        disc.PeersChanged += peers =>
        {
            foreach (var p in peers)
            {
                string tag = store.IsTrusted(p.Udid) ? "[信任]" : "[未信任]";
                stdout.WriteLine($"  发现设备: {tag} {p.Name} ({p.DeviceKind}) @ {p.Host}:{p.Port} UDID={p.Udid[..Math.Min(16, p.Udid.Length)]}... multiCh={p.MaxChannels}");
            }
        };
        disc.Start();
        stdout.WriteLine($"正在所有物理子网扫描 UDP {store.Config.Port} ({seconds} 秒)...");
        await Task.Delay(seconds * 1000);
        var finalPeers = disc.GetOnlinePeers();
        stdout.WriteLine($"扫描结束，共发现 {finalPeers.Count} 台可接收设备。");
        return 0;
    }

    public static int RunTrust(TrustStore store, string[] args, TextWriter stdout, TextWriter stderr)
    {
        if (args.Length == 0 || args[0] == "list")
        {
            stdout.WriteLine($"已信任设备 ({store.Config.TrustedDevices.Count}):");
            foreach (var d in store.Config.TrustedDevices)
                stdout.WriteLine($"  {d.Udid} | {d.DisplayName} | autoAccept={d.AutoAccept}");
            return 0;
        }
        if (args[0] == "add" && args.Length >= 3)
        {
            store.SetTrusted(args[1], args[2], "Device", true);
            stdout.WriteLine($"已加入信任白名单: {args[2]} ({args[1]})");
            return 0;
        }
        if (args[0] == "remove" && args.Length >= 2)
        {
            store.SetTrusted(args[1], "", "", false);
            stdout.WriteLine($"已从信任白名单移除: {args[1]}");
            return 0;
        }
        stderr.WriteLine("用法: trust list | add <UDID> <名称> | remove <UDID>");
        return 2;
    }

    public static async Task<int> RunServeAsync(TrustStore store, string[] args, TextWriter stdout)
    {
        int port = store.Config.Port;
        bool autoAll = false;
        for (int i = 0; i < args.Length; i++)
        {
            if (args[i] == "--port" && i + 1 < args.Length && int.TryParse(args[i + 1], out var p)) port = p;
            if (args[i] == "--dest" && i + 1 < args.Length) store.Config.ReceiveDirectory = args[++i];
            if (args[i] == "--yes") autoAll = true;
            if (args[i] == "--trace") store.Config.EnableTraceHex = true;
        }

        using var cts = new CancellationTokenSource();
        Console.CancelKeyPress += (_, e) => { e.Cancel = true; cts.Cancel(); };

        using var disc = new CoapDiscoveryService(store, port);
        using var engine = new MultiChannelTransferEngine(store, port);
        var webDrop = new LanWebDropServer(store, port);
        engine.WebDropHandler = webDrop;
        engine.ConfirmIncomingAsync = async (offer, _) =>
        {
            if (autoAll) return true;
            stdout.WriteLine($"\n[收到传输请求] 来自 {offer.PeerName} ({offer.PeerIp})");
            stdout.WriteLine($"  原因: {offer.AutoAcceptRejectReason}");
            stdout.WriteLine($"  文件数: {offer.Files.Count}，总大小: {offer.TotalBytes / (1024.0 * 1024.0):F2} MB");
            stdout.Write("  是否接收? [y/N]: ");
            var ans = await Task.Run(() => Console.ReadLine());
            return ans?.Trim().Equals("y", StringComparison.OrdinalIgnoreCase) == true;
        };
        engine.ProgressChanged += prog =>
        {
            if (prog.Completed) stdout.WriteLine($"[{prog.Direction}] {prog.StatusMessage}");
        };
        webDrop.ProgressChanged += prog =>
        {
            if (prog.Completed) stdout.WriteLine($"[web-drop] {prog.StatusMessage}");
        };

        disc.Start();
        engine.Start();
        stdout.WriteLine($"HwShareX 正在监听 UDP/TCP {port}，接收目录: {store.Config.ReceiveDirectory} (Ctrl+C 退出)");
        stdout.WriteLine($"手机扫码/网页快传直达链接: {webDrop.GetQrUrl()}  (6 位口令: {webDrop.Pin})");
        if (store.Config.EnableTraceHex)
            stdout.WriteLine($"Trace 日志目录: {store.DataDir}");
        try { await Task.Delay(Timeout.Infinite, cts.Token); } catch (OperationCanceledException) { }
        return 0;
    }

    public static async Task<int> RunSendAsync(TrustStore store, string[] args, TextWriter stdout, TextWriter stderr)
    {
        string target = "";
        int channels = store.Config.MaxParallelChannels;
        var paths = new List<string>();
        for (int i = 0; i < args.Length; i++)
        {
            if (args[i] == "--to" && i + 1 < args.Length) target = args[++i];
            else if (args[i] == "--channels" && i + 1 < args.Length && int.TryParse(args[i + 1], out var c)) channels = c;
            else paths.Add(args[i]);
        }
        if (string.IsNullOrWhiteSpace(target) || paths.Count == 0)
        {
            stderr.WriteLine("用法: send --to <IP[:端口]> [--channels 4] <文件/目录...>");
            return 2;
        }
        string host = target;
        int port = store.Config.Port;
        int colon = target.LastIndexOf(':');
        if (colon > 0 && int.TryParse(target[(colon + 1)..], out var p))
        {
            host = target[..colon];
            port = p;
        }

        using var engine = new MultiChannelTransferEngine(store, 0);
        var res = await engine.SendPathsAsync(host, port, host, "", paths, channels);
        stdout.WriteLine($"结果: Success={res.Success} | {res.StatusMessage}");
        return res.Success ? 0 : 1;
    }

    public static async Task<int> RunSelfTestAsync(TextWriter stdout)
    {
        int passed = 0;
        int failed = 0;
        void Assert(bool cond, string label)
        {
            if (cond) { passed++; stdout.WriteLine($"  [PASS] {label}"); }
            else { failed++; stdout.WriteLine($"  [FAIL] {label}"); }
        }

        stdout.WriteLine("=== HwShareX Clean-Room SelfTest Suite ===");

        Assert(NetworkFilter.IsVpnOrVirtualName("singbox_tun"), "Blocks singbox_tun");
        Assert(NetworkFilter.IsVpnOrVirtualName("Clash Meta Tunnel"), "Blocks Clash Meta");
        Assert(NetworkFilter.IsVpnOrVirtualName("EasyTier Virtual Adapter"), "Blocks EasyTier");
        Assert(NetworkFilter.IsVpnOrVirtualName("Sangfor aTrust VPN"), "Blocks aTrust");
        Assert(NetworkFilter.IsVpnOrVirtualName("VMware Network Adapter VMnet8"), "Blocks VMware VMnet");
        Assert(!NetworkFilter.IsVpnOrVirtualName("Realtek Gaming 2.5GbE Family Controller #2"), "Allows physical Ethernet");
        Assert(!NetworkFilter.IsVpnOrVirtualName("Intel(R) Wi-Fi 7 BE200 320MHz"), "Allows physical Wi-Fi 7");
        Assert(NetworkFilter.IsFakeIp(IPAddress.Parse("198.18.0.1")), "Blocks Clash Fake-IP 198.18.0.1");
        Assert(!NetworkFilter.IsUsableLanIpv4(IPAddress.Parse("192.168.137.1")), "Excludes SoftAP 192.168.137.1 from LAN broadcast");
        var liveSubnets = NetworkFilter.GetActivePhysicalSubnets();
        Assert(liveSubnets.Count >= 1 && liveSubnets.All(s => !NetworkFilter.IsVpnOrVirtualName(s.AdapterName)),
            $"Live PC physical subnet detection clean (count={liveSubnets.Count}, first={liveSubnets.FirstOrDefault()?.LocalIp})");

        var testUdid = Convert.ToHexString(RandomNumberGenerator.GetBytes(32));
        var coapPkt = CoapDiscoveryService.BuildCoapDiscoverPacket("192.168.8.3", 5684, testUdid, "Test-PC", 4, true);
        var parsedPeer = CoapDiscoveryService.TryParseDiscoverPacket(coapPkt, IPAddress.Parse("192.168.8.3"));
        Assert(parsedPeer != null && parsedPeer.Udid == testUdid && parsedPeer.Port == 5684 &&
               parsedPeer.AcceptsShare && parsedPeer.SupportsMultiChannel && parsedPeer.MaxChannels == 4,
            "CoAP UDP 5684 encode/decode round-trip + multi-channel capability");

        using (var mergeDisc = new CoapDiscoveryService(new TrustStore(Path.Combine(Path.GetTempPath(), "hwsharex-merge-" + Guid.NewGuid().ToString("N")[..6])), 0))
        {
            mergeDisc.UpsertPeer(new DiscoveredPeer { Udid = "MATE80PRO", Name = "Mate 80 Pro Max", Host = "192.168.8.2", Port = 37833, DeviceType = 14, CapabilityBits = 448 });
            mergeDisc.UpsertPeer(new DiscoveredPeer { Udid = "MATE80PRO", Name = "Mate 80 Pro Max", Host = "192.168.8.2", Port = 5684, DeviceType = 14, CapabilityBits = 192 });
            var merged = mergeDisc.GetOnlinePeers().FirstOrDefault(p => p.Udid == "MATE80PRO");
            Assert(merged != null && merged.AcceptsShare && merged.Port == 37833,
                "CoAP HarmonyOS cap:[448]+cap:[192] OR-merge preserves phone online state & port");
        }

        bool traversalBlocked = false;
        try { WireProtocol.SanitizeRelativePath("../../Windows/System32/evil.dll"); }
        catch (InvalidDataException) { traversalBlocked = true; }
        Assert(traversalBlocked, "Path traversal (../) rejected");

        string tmpRoot = Path.Combine(Path.GetTempPath(), "hwsharex-selftest-" + Guid.NewGuid().ToString("N")[..8]);
        Directory.CreateDirectory(tmpRoot);
        try
        {
            var srvStore = new TrustStore(Path.Combine(tmpRoot, "srv-cfg"));
            var cliStore = new TrustStore(Path.Combine(tmpRoot, "cli-cfg"));
            srvStore.Config.ReceiveDirectory = Path.Combine(tmpRoot, "recv");
            srvStore.Config.MaxParallelChannels = 4;
            cliStore.Config.MaxParallelChannels = 4;

            var (okStranger, _) = srvStore.EvaluateAutoAccept(cliStore.Config.LocalUdid, ["photo.jpg"], 1024);
            Assert(!okStranger, "Stranger UDID denied auto-accept");

            srvStore.SetTrusted(cliStore.Config.LocalUdid, "My-Mate70", "Phone", true);
            var (okTrusted, _) = srvStore.EvaluateAutoAccept(cliStore.Config.LocalUdid, ["photo.jpg"], 1024);
            Assert(okTrusted, "Trusted UDID auto-accepted for safe image");

            var (okExe, _) = srvStore.EvaluateAutoAccept(cliStore.Config.LocalUdid, ["payload.exe"], 1024);
            Assert(!okExe, "Trusted UDID forced to manual confirm for .exe dangerous extension");

            var (okHuge, _) = srvStore.EvaluateAutoAccept(cliStore.Config.LocalUdid, ["big.bin"], 5000L * 1024 * 1024);
            Assert(!okHuge, "Trusted UDID forced to manual confirm when exceeding MaxAutoAcceptMB");

            int testPort = 15684 + RandomNumberGenerator.GetInt32(0, 10000);
            string srcDir = Path.Combine(tmpRoot, "src");
            string nestedDir = Path.Combine(srcDir, "Album2026", "SubFolder");
            Directory.CreateDirectory(nestedDir);

            string bigFile = Path.Combine(srcDir, "video_32mb.bin");
            byte[] bigData = RandomNumberGenerator.GetBytes(32 * 1024 * 1024);
            await File.WriteAllBytesAsync(bigFile, bigData);
            string emptyFile = Path.Combine(srcDir, "empty.txt");
            await File.WriteAllBytesAsync(emptyFile, []);
            for (int i = 0; i < 20; i++)
            {
                await File.WriteAllBytesAsync(Path.Combine(nestedDir, $"img_{i:D2}.dat"),
                    RandomNumberGenerator.GetBytes(16384 + i * 777));
            }

            using var server = new MultiChannelTransferEngine(srvStore, testPort);
            using var client = new MultiChannelTransferEngine(cliStore, 0);
            server.Start();

            srvStore.SetTrusted(cliStore.Config.LocalUdid, "", "", false);
            server.ConfirmIncomingAsync = (_, _) => Task.FromResult(false);
            bool rejected = false;
            try { await client.SendPathsAsync("127.0.0.1", testPort, "Loopback", srvStore.Config.LocalUdid, [emptyFile], 2); }
            catch (InvalidOperationException) { rejected = true; }
            Assert(rejected, "Untrusted sender cleanly rejected on confirmation decline");

            srvStore.SetTrusted(cliStore.Config.LocalUdid, "Loopback-Phone", "Phone", true);
            var sendRes = await client.SendPathsAsync(
                "127.0.0.1", testPort, "Loopback-Server", srvStore.Config.LocalUdid,
                [bigFile, emptyFile, Path.Combine(srcDir, "Album2026")], 4);

            Assert(sendRes.Success && sendRes.ActiveChannels == 4 && sendRes.TotalFiles == 22,
                $"4-channel parallel encrypted transfer PASS (22 files, 32+ MB, speed={sendRes.SpeedMBps:F1} MB/s, channels={sendRes.ActiveChannels})");

            string recvBig = Path.Combine(srvStore.Config.ReceiveDirectory, "video_32mb.bin");
            string recvEmpty = Path.Combine(srvStore.Config.ReceiveDirectory, "empty.txt");
            string recvNested = Path.Combine(srvStore.Config.ReceiveDirectory, "Album2026", "SubFolder", "img_19.dat");
            Assert(File.Exists(recvBig) &&
                   await MultiChannelTransferEngine.ComputeFileSha256Async(recvBig, default) ==
                   await MultiChannelTransferEngine.ComputeFileSha256Async(bigFile, default),
                "32 MB 4-channel striped file SHA-256 bit-for-bit match");
            Assert(File.Exists(recvEmpty) && new FileInfo(recvEmpty).Length == 0,
                "0-byte empty file preserved");
            Assert(File.Exists(recvNested) &&
                   await MultiChannelTransferEngine.ComputeFileSha256Async(recvNested, default) ==
                   await MultiChannelTransferEngine.ComputeFileSha256Async(Path.Combine(nestedDir, "img_19.dat"), default),
                "Nested folder hierarchy + SHA-256 preserved");

            // === QR Code & Multiplexed HTTP LAN Web Drop Self-Tests ===
            var qr3 = QrCodeGenerator.Encode("http://192.168.8.3:5684/?t=A1B2C3D4"); // 35 bytes -> Ver 3 (29x29)
            var qr4 = QrCodeGenerator.Encode("http://192.168.8.3:5684/?t=A1B2C3D4E5F60708"); // 43 bytes -> Ver 4 (33x33)
            int qn3 = qr3.GetLength(0), qn4 = qr4.GetLength(0);
            Assert(qn3 == 29 && qn4 == 33 && qr4[0, 0] && qr4[3, 3] && qr4[0, qn4 - 1] && qr4[qn4 - 1, 0] &&
                   qr4[6, 8] && qr4[8, 6] && qr4[qn4 - 8, 8],
                $"ISO/IEC 18004 QR Code matrix valid (Ver 3={qn3}x{qn3}, Ver 4={qn4}x{qn4}, finders + timing + dark module intact)");

            Assert(LanWebDropServer.SanitizeSingleFileName("../../Windows/CON.txt") == "_CON.txt" &&
                   LanWebDropServer.SanitizeSingleFileName("a\\b\\测试照片.jpg") == "测试照片.jpg",
                "WebDrop filename sanitization blocks traversal & Windows reserved names");

            var webDrop = new LanWebDropServer(srvStore, testPort);
            string capturedPhoneClip = "";
            webDrop.GetPcClipboardText = () => "PC-Clipboard-Hello-2026";
            webDrop.OnClipboardFromPhone = (txt, _) => capturedPhoneClip = txt;
            server.WebDropHandler = webDrop;

            using var http = new HttpClient { BaseAddress = new Uri($"http://127.0.0.1:{testPort}") };

            // 1. Unauthenticated API must return 401
            var rUnauth = await http.GetAsync("/api/info");
            Assert(rUnauth.StatusCode == HttpStatusCode.Unauthorized, "WebDrop rejects unauthenticated /api/info with 401");

            // 2. Wrong PIN rejected, valid 6-digit PIN accepted
            var rBadPin = await http.PostAsync("/api/auth", new StringContent("{\"pin\":\"000000\"}", Encoding.UTF8, "application/json"));
            Assert(rBadPin.StatusCode == HttpStatusCode.Unauthorized, "WebDrop rejects wrong 6-digit PIN");

            var rGoodPin = await http.PostAsync("/api/auth", new StringContent($"{{\"pin\":\"{webDrop.Pin}\"}}", Encoding.UTF8, "application/json"));
            Assert(rGoodPin.IsSuccessStatusCode, "WebDrop accepts valid 6-digit PIN and issues token");

            // 3. Streaming 4 MB upload with Chinese filename + SHA-256 verification
            byte[] webUpData = RandomNumberGenerator.GetBytes(4 * 1024 * 1024);
            string webUpSha = Convert.ToHexString(SHA256.HashData(webUpData));
            using (var upReq = new HttpRequestMessage(HttpMethod.Post, $"/api/upload?name={Uri.EscapeDataString("手机照片_4MB.bin")}&t={webDrop.Token}"))
            {
                upReq.Content = new ByteArrayContent(webUpData);
                var rUp = await http.SendAsync(upReq);
                string upJson = await rUp.Content.ReadAsStringAsync();
                string savedWebPath = Path.Combine(srvStore.Config.ReceiveDirectory, "手机照片_4MB.bin");
                Assert(rUp.IsSuccessStatusCode && upJson.Contains(webUpSha, StringComparison.OrdinalIgnoreCase) &&
                       File.Exists(savedWebPath) &&
                       await MultiChannelTransferEngine.ComputeFileSha256Async(savedWebPath, default) == webUpSha,
                    "WebDrop streaming 4 MB upload (UTF-8 filename) SHA-256 bit-for-bit match on multiplexed port");
            }

            // 4. Dangerous extension (.exe) neutralized into .download on upload
            using (var exeReq = new HttpRequestMessage(HttpMethod.Post, $"/api/upload?name=evil.exe&t={webDrop.Token}"))
            {
                exeReq.Content = new ByteArrayContent("MZtest"u8.ToArray());
                var rExe = await http.SendAsync(exeReq);
                string safeExePath = Path.Combine(srvStore.Config.ReceiveDirectory, "evil.exe.download");
                Assert(rExe.IsSuccessStatusCode && File.Exists(safeExePath) &&
                       !File.Exists(Path.Combine(srvStore.Config.ReceiveDirectory, "evil.exe")),
                    "WebDrop neutralizes dangerous .exe upload into .exe.download");
            }

            // 5. PC -> Phone shared download (full + HTTP Range 206 Partial Content)
            webDrop.AddSharedPaths([bigFile]);
            var sharedId = webDrop.GetSharedFiles().First().Id;
            using (var rangeReq = new HttpRequestMessage(HttpMethod.Get, $"/api/download/{sharedId}?t={webDrop.Token}"))
            {
                rangeReq.Headers.Range = new System.Net.Http.Headers.RangeHeaderValue(0, 4095);
                var rRange = await http.SendAsync(rangeReq);
                byte[] chunk = await rRange.Content.ReadAsByteArrayAsync();
                Assert(rRange.StatusCode == HttpStatusCode.PartialContent && chunk.Length == 4096 &&
                       chunk.SequenceEqual(bigData.AsSpan(0, 4096).ToArray()),
                    "WebDrop PC->Phone download supports HTTP 206 Range streaming cleanly");
            }

            // 6. Bidirectional clipboard sync
            using (var cGet = new HttpRequestMessage(HttpMethod.Get, $"/api/clipboard?t={webDrop.Token}"))
            {
                var rClipGet = await http.SendAsync(cGet);
                string body = await rClipGet.Content.ReadAsStringAsync();
                Assert(rClipGet.IsSuccessStatusCode && body.Contains("PC-Clipboard-Hello-2026"),
                    "WebDrop PC->Phone clipboard pull works");
            }
            using (var cPost = new HttpRequestMessage(HttpMethod.Post, $"/api/clipboard?t={webDrop.Token}"))
            {
                cPost.Content = new StringContent("{\"text\":\"Mate80-ProMax-Clip\"}", Encoding.UTF8, "application/json");
                var rClipPost = await http.SendAsync(cPost);
                Assert(rClipPost.IsSuccessStatusCode && capturedPhoneClip == "Mate80-ProMax-Clip",
                    "WebDrop Phone->PC clipboard push works");
            }

            // 7. Token rotation immediately revokes old token
            string oldToken = webDrop.Token;
            webDrop.RotateCredentials();
            var rRevoked = await http.GetAsync($"/api/info?t={oldToken}");
            Assert(rRevoked.StatusCode == HttpStatusCode.Unauthorized, "WebDrop RotateCredentials immediately revokes old token");
        }
        finally
        {
            try { Directory.Delete(tmpRoot, recursive: true); } catch { }
        }

        stdout.WriteLine($"\nSelfTest Summary: {passed} PASS, {failed} FAIL");
        return failed == 0 ? 0 : 1;
    }
}
