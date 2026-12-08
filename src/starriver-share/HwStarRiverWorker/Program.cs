// HwPcMod Embedded Native HarmonyOS 5/6/7 & iPad StarRiver (5684) Headless Worker
// Protocol reference: SoulLinkIly/HiShare (PolyForm Noncommercial License 1.0.0)
// Required Notice: Copyright (c) 2026 LCH (https://github.com/SoulLinkIly/HiShare)

using System.Collections.Concurrent;
using System.IO.Pipes;
using System.Net;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using HwShareX.Core;
using Microsoft.Win32;

namespace HwStarRiverWorker;

internal static class Program
{
    private const string MutexName = @"Global\HwPcMod.StarRiverWorker";
    private const string PipeName = "HwPcMod_StarRiver_IPC";
    private const int DefaultPort = 5684;

    private static string StateDir => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData),
        "HwPcMod", "starriver");
    private static string ShareChannelDir => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData),
        "HwPcMod", "share-channel");
    private static string ChannelModeCfgPath => Path.Combine(ShareChannelDir, "mode.cfg");
    private static string RuntimeBleFallbackFlag => Path.Combine(ShareChannelDir, "runtime-ble-fallback.flag");
    private static string NoNativeRadioFlag => Path.Combine(ShareChannelDir, "no-native-radio.flag");
    private static string ActiveStatusIniPath => Path.Combine(ShareChannelDir, "active-status.ini");
    private static string StateIniPath => Path.Combine(StateDir, "state.ini");
    private static string WorkerLogPath => Path.Combine(StateDir, "worker.log");
    private static string IdentityPemPath => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
        "HwPcMod", "StarRiver", "identity.pem");

    private static readonly object _logLock = new();
    private static readonly object _stateLock = new();

    [StructLayout(LayoutKind.Sequential)]
    private struct BthFindRadioParams { public uint dwSize; }

    [DllImport("BluetoothApis.dll", SetLastError = true)]
    private static extern IntPtr BluetoothFindFirstRadio(ref BthFindRadioParams pbtfrp, out IntPtr phRadio);

    [DllImport("BluetoothApis.dll", SetLastError = true)]
    private static extern bool BluetoothFindRadioClose(IntPtr hFind);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool CloseHandle(IntPtr hObject);

    [DllImport("kernel32.dll")]
    private static extern bool SetProcessWorkingSetSize(IntPtr hProcess, IntPtr dwMinimumWorkingSetSize, IntPtr dwMaximumWorkingSetSize);

    private static void TrimStandbyMemory()
    {
        try
        {
            GC.Collect(GC.MaxGeneration, GCCollectionMode.Optimized, false);
            SetProcessWorkingSetSize(System.Diagnostics.Process.GetCurrentProcess().Handle, (IntPtr)(-1), (IntPtr)(-1));
        }
        catch { }
    }

    private static bool HasPhysicalWifiAdapter()
    {
        try
        {
            foreach (var nic in System.Net.NetworkInformation.NetworkInterface.GetAllNetworkInterfaces())
            {
                if (nic.NetworkInterfaceType != System.Net.NetworkInformation.NetworkInterfaceType.Wireless80211)
                    continue;
                if (NetworkFilter.IsVpnOrVirtualName(nic.Name) || NetworkFilter.IsVpnOrVirtualName(nic.Description))
                    continue;
                return true;
            }
        }
        catch { }
        return false;
    }

    private static bool HasPhysicalBluetoothRadio()
    {
        try
        {
            var p = new BthFindRadioParams { dwSize = (uint)Marshal.SizeOf<BthFindRadioParams>() };
            IntPtr hFind = BluetoothFindFirstRadio(ref p, out IntPtr hRadio);
            if (hFind != IntPtr.Zero)
            {
                BluetoothFindRadioClose(hFind);
                if (hRadio != IntPtr.Zero) CloseHandle(hRadio);
                return true;
            }
        }
        catch { }
        return false;
    }

    private static (string ConfiguredMode, string EffectiveMode, string Reason) ResolveChannelPolicy()
    {
        string configured = "auto";
        try
        {
            if (File.Exists(ChannelModeCfgPath))
            {
                string raw = File.ReadAllText(ChannelModeCfgPath, Encoding.UTF8).Trim().ToLowerInvariant();
                if (raw is "native" or "default") configured = "native";
                else if (raw is "compat" or "starriver") configured = "compat";
                else configured = "auto";
            }
            else
            {
                // Back-compat with legacy share-mode.cfg if present
                foreach (string legacy in new[] { Path.Combine(StateDir, "share-mode.cfg"), @"C:\ProgramData\HwPcMod\share-mode.cfg" })
                {
                    if (!File.Exists(legacy)) continue;
                    string txt = File.ReadAllText(legacy).Trim();
                    if (txt.Contains("starriver", StringComparison.OrdinalIgnoreCase)) { configured = "compat"; break; }
                    if (txt.Contains("default", StringComparison.OrdinalIgnoreCase)) { configured = "native"; break; }
                }
            }
        }
        catch { }

        // Maintain no-native-radio.flag so C++ wtsapi32.dll can decide in <0.1ms without heavy probes
        bool hasWifi = HasPhysicalWifiAdapter();
        bool hasBt = HasPhysicalBluetoothRadio();
        try
        {
            Directory.CreateDirectory(ShareChannelDir);
            if (!hasWifi || !hasBt)
            {
                if (!File.Exists(NoNativeRadioFlag))
                    File.WriteAllText(NoNativeRadioFlag, $"wifi={(hasWifi ? 1 : 0)}\r\nbt={(hasBt ? 1 : 0)}\r\n", Encoding.UTF8);
            }
            else if (File.Exists(NoNativeRadioFlag))
            {
                File.Delete(NoNativeRadioFlag);
            }
        }
        catch { }

        if (configured == "native") return ("native", "native", "user_forced_native");
        if (configured == "compat") return ("compat", "compat", "user_forced_compat");

        // Zero-whitelist auto policy: native-first; switch to compat ONLY when runtime BLE HCI empirically failed
        // or physical Wi-Fi/BT radio is missing (e.g. wired desktop).
        if (File.Exists(RuntimeBleFallbackFlag))
            return ("auto", "compat", "runtime_ble_hci_fallback");
        if (!hasWifi && !hasBt)
            return ("auto", "compat", "no_wifi_and_bt_radio");
        if (!hasWifi)
            return ("auto", "compat", "no_wifi_radio");
        if (!hasBt)
            return ("auto", "compat", "no_bt_radio");

        return ("auto", "native", "native_hci_ok");
    }

    private static void WriteActiveStatusIni(string configured, string effective, string reason, bool hwShareOn, bool engineRunning, int peerCount, string ip)
    {
        try
        {
            Directory.CreateDirectory(ShareChannelDir);
            var sb = new StringBuilder();
            sb.AppendLine($"configured_mode={configured}");
            sb.AppendLine($"effective_mode={effective}");
            sb.AppendLine($"reason={reason}");
            sb.AppendLine($"hwshare_switch={(hwShareOn ? 1 : 0)}");
            sb.AppendLine($"engine_running={(engineRunning ? 1 : 0)}");
            sb.AppendLine($"peer_count={peerCount}");
            sb.AppendLine($"ip={ip}");
            sb.AppendLine($"pid={Environment.ProcessId}");
            sb.AppendLine($"updated_at={DateTime.Now:yyyy-MM-dd HH:mm:ss}");
            string tmp = ActiveStatusIniPath + ".tmp";
            File.WriteAllText(tmp, sb.ToString(), new UTF8Encoding(false));
            File.Move(tmp, ActiveStatusIniPath, overwrite: true);
        }
        catch { }
    }

    /// <summary>
    /// Reads official Huawei PC Manager's configured Huawei Share receive folder
    /// (HKCU\Software\Huawei\PCManager\setting\hishare) so both Default & StarRiver
    /// modes save received files into the EXACT SAME folder.
    /// </summary>
    private static bool IsOfficialHwShareEnabled()
    {
        static bool? ReadHive(RegistryKey? key)
        {
            if (key == null) return null;
            // Control Center (HwMdcCenter.exe) updates CurrentHwshareSwitchValue and HwshareSwitchValue.
            // Prefer CurrentHwshareSwitchValue as the authoritative live quick-toggle state when present.
            foreach (string name in new[] { "CurrentHwshareSwitchValue", "HwshareSwitchValue" })
            {
                object? val = key.GetValue(name);
                if (val is int iv) return iv != 0;
                if (val is string sv && int.TryParse(sv, out int pv)) return pv != 0;
            }
            return null;
        }
        try
        {
            using var key = Registry.CurrentUser.OpenSubKey(@"Software\Huawei\PCManager\setting", writable: false);
            bool? r = ReadHive(key);
            if (r.HasValue) return r.Value;
        }
        catch { }
        // Fallback when launched elevated/under service context: inspect real logged-in user hive under HKEY_USERS
        try
        {
            foreach (string sid in Registry.Users.GetSubKeyNames())
            {
                if (!sid.StartsWith("S-1-5-21-", StringComparison.OrdinalIgnoreCase) || sid.EndsWith("_Classes", StringComparison.OrdinalIgnoreCase))
                    continue;
                using var key = Registry.Users.OpenSubKey(sid + @"\Software\Huawei\PCManager\setting", writable: false);
                bool? r = ReadHive(key);
                if (r.HasValue) return r.Value;
            }
        }
        catch { }
        return false;
    }

    private static bool IsStarRiverModeSelected()
    {
        var (_, effective, _) = ResolveChannelPolicy();
        return effective == "compat";
    }

    private static string ResolveOfficialHwShareDir(string fallback)
    {
        try
        {
            using var key = Registry.CurrentUser.OpenSubKey(@"Software\Huawei\PCManager\setting", writable: false);
            string? regDir = key?.GetValue("hishare") as string;
            if (!string.IsNullOrWhiteSpace(regDir))
            {
                string trimmed = regDir.Trim();
                Directory.CreateDirectory(trimmed);
                return trimmed;
            }
        }
        catch { }

        try
        {
            string docsHwShare = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.MyDocuments), "HwShare");
            Directory.CreateDirectory(docsHwShare);
            return docsHwShare;
        }
        catch { }

        return fallback;
    }

    private static async Task<int> Main(string[] args)
    {
        if (args.Length > 0 && args[0].Equals("--selftest", StringComparison.OrdinalIgnoreCase))
            return await RunSelfTestAsync();

        if (args.Length > 0 && args[0].Equals("--stop", StringComparison.OrdinalIgnoreCase))
        {
            await SendPipeCommandAsync("STOP");
            return 0;
        }

        if (args.Length > 0 && args[0].Equals("--send-ui", StringComparison.OrdinalIgnoreCase))
        {
            var uiFiles = args.Skip(1).Where(a => !a.StartsWith("--") && (File.Exists(a) || Directory.Exists(a))).ToList();
            return SendWindow.Run(uiFiles);
        }

        if (args.Length > 0 && args[0].Equals("--status", StringComparison.OrdinalIgnoreCase))
        {
            var (cfg, eff, rsn) = ResolveChannelPolicy();
            bool sw = IsOfficialHwShareEnabled();
            Console.WriteLine($"configured={cfg} effective={eff} reason={rsn} hwshare_switch={(sw ? 1 : 0)}");
            return 0;
        }

        if (args.Length >= 3 && args[0].Equals("--live-send", StringComparison.OrdinalIgnoreCase))
            return await RunLiveSendCliAsync(args[1], args.Skip(2).ToArray());

        bool daemonMode = args.Length == 0 || args.Any(a => a.Equals("--daemon", StringComparison.OrdinalIgnoreCase));
        var initialFiles = args.Where(a => !a.StartsWith("--") && (File.Exists(a) || Directory.Exists(a))).ToList();

        using var mutex = new Mutex(true, MutexName, out bool createdNew);
        if (!createdNew)
        {
            if (initialFiles.Count > 0)
                await SendPipeCommandAsync("SET|" + string.Join('|', initialFiles));
            else
                await SendPipeCommandAsync("SCAN");
            return 0;
        }

        Directory.CreateDirectory(StateDir);
        Directory.CreateDirectory(ShareChannelDir);
        Log($"=== HwStarRiverWorker v1.1.6-r22 (Seamless Compat Daemon) started PID={Environment.ProcessId} daemon={daemonMode} ===");

        // Outer standby/active lifecycle loop:
        // - In native mode or when Huawei Share switch is OFF: 0 sockets, 0 mDNS traffic, quiet 2s poll.
        // - The moment runtime-ble-fallback.flag appears (or user switches to compat) AND Huawei Share is ON:
        //   starts StarRiver TCP/UDP 5684 + mDNS immediately without reboot!
        bool trimmedStandby = false;
        while (true)
        {
            var (cfg0, eff0, rsn0) = ResolveChannelPolicy();
            bool sw0 = IsOfficialHwShareEnabled();
            if (!sw0 || eff0 != "compat")
            {
                string standIp = NetworkFilter.GetActivePhysicalSubnets().FirstOrDefault()?.LocalIp.ToString() ?? "";
                WriteActiveStatusIni(cfg0, eff0, rsn0, sw0, false, 0, standIp);
                if (!daemonMode) return 0;
                if (!trimmedStandby) { TrimStandbyMemory(); trimmedStandby = true; }
                await Task.Delay(700);
                continue;
            }
            trimmedStandby = false;

            int rc = await RunActiveEngineSessionAsync(initialFiles);
            initialFiles.Clear();
            if (rc == 99 || !daemonMode) return 0; // 99 = explicit --stop
            await Task.Delay(1500);
        }
    }

    private static async Task<int> RunActiveEngineSessionAsync(List<string> initialFiles)
    {
        var (cfgStart, effStart, rsnStart) = ResolveChannelPolicy();
        Log($"Activating compat channel engine: configured={cfgStart} effective={effStart} reason={rsnStart}");

        var store = new TrustStore();
        string pcName = string.IsNullOrWhiteSpace(store.Config.DeviceName)
            ? Environment.MachineName
            : store.Config.DeviceName.Trim();
        using var identity = StarRiverIdentity.LoadOrCreate(IdentityPemPath);
        string recvDir = ResolveOfficialHwShareDir(store.Config.ReceiveDirectory);
        Log($"Identity={identity.IdentityV2} DeviceHash={identity.DeviceHashHex} Name={pcName} RecvDir={recvDir}");

        var queue = new List<string>();
        foreach (var f in initialFiles) AddToQueue(queue, f);

        bool autoAccept = true;
        var pendingOffers = new ConcurrentDictionary<string, (StarRiverIncomingOffer Offer, TaskCompletionSource<bool> Tcs)>();

        bool xferActive = false;
        string xferState = "idle"; // idle | waiting | sending | receiving | done | error
        string xferPeerIp = "";
        string xferDir = "";
        int xferPct = 0;
        double xferMbps = 0;
        string xferText = "";
        string lastEvent = "";
        CancellationTokenSource? activeSendCts = null;

        StarRiverDiscovery? discovery = null;
        var engine = new StarRiverEngine(
            identity,
            pcName,
            () => ResolveOfficialHwShareDir(store.Config.ReceiveDirectory),
            host => discovery?.GetPeerNameByHost(host),
            clipText =>
            {
                Win32Clipboard.SetText(clipText);
                string pv = clipText.Length > 26 ? clipText[..26] + "..." : clipText;
                lastEvent = $"已收剪贴板: {pv.Replace('\r', ' ').Replace('\n', ' ')}";
                Log($"Clipboard updated ({clipText.Length} chars)");
            });

        int tcpPort = engine.StartServer(DefaultPort);
        discovery = new StarRiverDiscovery(identity, pcName, tcpPort);

        void PublishState()
        {
            lock (_stateLock)
            {
                try
                {
                    Directory.CreateDirectory(StateDir);
                    string ip = NetworkFilter.GetActivePhysicalSubnets().FirstOrDefault()?.LocalIp.ToString() ?? "127.0.0.1";
                    var peers = discovery.GetOnlinePeers();
                    string liveRecvDir = ResolveOfficialHwShareDir(store.Config.ReceiveDirectory);

                    long qTotalBytes = 0;
                    int qFileCount = 0;
                    foreach (var p in queue)
                    {
                        try
                        {
                            if (File.Exists(p)) { qTotalBytes += new FileInfo(p).Length; qFileCount++; }
                            else if (Directory.Exists(p))
                            {
                                foreach (var f in Directory.EnumerateFiles(p, "*", SearchOption.AllDirectories))
                                { qTotalBytes += new FileInfo(f).Length; qFileCount++; }
                            }
                        }
                        catch { }
                    }

                    string firstPath = queue.FirstOrDefault() ?? "";
                    string firstName = string.IsNullOrEmpty(firstPath) ? "" : Path.GetFileName(firstPath.TrimEnd('\\', '/'));
                    string qNames = queue.Count <= 1 ? firstName : $"{firstName} 等 {queue.Count} 项";

                    string pendingLine = "";
                    var firstPending = pendingOffers.Values.FirstOrDefault();
                    if (firstPending.Offer != null)
                    {
                        var o = firstPending.Offer;
                        pendingLine = $"{o.SessionId}|{San(o.PeerName)}|{o.PeerIp}|{o.FileCount}|{StarRiverEngine.FormatBytes(o.TotalBytes)}";
                    }

                    var sb = new StringBuilder();
                    sb.AppendLine($"ip={ip}");
                    sb.AppendLine($"port={tcpPort}");
                    sb.AppendLine($"pc_name={San(pcName)}");
                    sb.AppendLine($"recv_dir={liveRecvDir}");
                    sb.AppendLine($"auto_accept={(autoAccept ? 1 : 0)}");
                    sb.AppendLine($"peer_count={Math.Min(peers.Count, 8)}");
                    for (int i = 0; i < Math.Min(peers.Count, 8); i++)
                    {
                        var p = peers[i];
                        sb.AppendLine($"peer_{i}={San(p.Name)}|{p.Host}|{p.Port}|{p.Kind}|{(p.Accepts ? 1 : 0)}");
                    }
                    sb.AppendLine($"queue_count={qFileCount}");
                    sb.AppendLine($"queue_names={San(qNames)}");
                    sb.AppendLine($"queue_first_name={San(firstName)}");
                    sb.AppendLine($"queue_first_path={firstPath}");
                    sb.AppendLine($"queue_size_text={StarRiverEngine.FormatBytes(qTotalBytes)}");
                    sb.AppendLine($"pending_offer={pendingLine}");
                    sb.AppendLine($"xfer_active={(xferActive ? 1 : 0)}");
                    sb.AppendLine($"xfer_state={xferState}");
                    sb.AppendLine($"xfer_peer_ip={xferPeerIp}");
                    sb.AppendLine($"xfer_dir={xferDir}");
                    sb.AppendLine($"xfer_pct={xferPct}");
                    sb.AppendLine($"xfer_mbps={xferMbps:F1}");
                    sb.AppendLine($"xfer_text={San(xferText)}");
                    sb.AppendLine($"last_event={San(lastEvent)}");
                    sb.AppendLine($"pid={Environment.ProcessId}");
                    sb.AppendLine($"ts={DateTimeOffset.UtcNow.ToUnixTimeSeconds()}");

                    string tmp = StateIniPath + ".tmp";
                    File.WriteAllText(tmp, sb.ToString(), new UTF8Encoding(false));
                    File.Move(tmp, StateIniPath, overwrite: true);
                }
                catch { }
            }
        }

        engine.LogMessage += msg => Log(msg);
        discovery.LogMessage += msg => Log(msg);
        discovery.PeersChanged += () => PublishState();
        engine.ReceiveCompleted += (peerName, _, result) =>
        {
            if (result.SavedFiles.Count > 0)
            {
                NativeToast.ShowFileReceived(peerName, result.SavedFiles, StarRiverEngine.FormatBytes(result.TotalBytes));
            }
            else if (!string.IsNullOrWhiteSpace(result.ClipboardText))
            {
                NativeToast.ShowClipboardReceived(peerName, result.ClipboardText);
            }
        };

        engine.OnIncomingOfferAsync = async (offer, ct) =>
        {
            if (autoAccept)
            {
                xferActive = true;
                xferState = "receiving";
                xferPeerIp = offer.PeerIp;
                xferDir = "recv";
                xferPct = 0;
                xferText = $"正在接收 {offer.FileCount} 个文件...";
                lastEvent = $"正在接收来自 {offer.PeerName} 的 {offer.FileCount} 个文件 ({StarRiverEngine.FormatBytes(offer.TotalBytes)})";
                PublishState();
                return true;
            }
            var tcs = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
            pendingOffers[offer.SessionId] = (offer, tcs);
            lastEvent = $"{offer.PeerName} 请求发送 {offer.FileCount} 个文件 ({StarRiverEngine.FormatBytes(offer.TotalBytes)})";
            PublishState();
            try
            {
                using var reg = ct.Register(() => tcs.TrySetResult(false));
                var timeout = Task.Delay(30_000, ct);
                var winner = await Task.WhenAny(tcs.Task, timeout);
                return winner == tcs.Task && tcs.Task.Result;
            }
            finally
            {
                pendingOffers.TryRemove(offer.SessionId, out _);
                PublishState();
            }
        };

        engine.ProgressChanged += prog =>
        {
            xferPeerIp = prog.PeerIp;
            xferDir = prog.Direction;
            if (prog.Completed)
            {
                xferActive = false;
                xferState = prog.Success ? "done" : "error";
                xferPct = prog.Success ? 100 : 0;
                xferMbps = prog.SpeedMBps;
                xferText = prog.Success
                    ? (prog.Direction == "send" ? "发送成功" : "接收完成")
                    : prog.StatusMessage;
                lastEvent = prog.StatusMessage;
            }
            else
            {
                xferActive = true;
                xferPct = prog.TotalBytes > 0 ? (int)Math.Clamp(prog.BytesTransferred * 100 / prog.TotalBytes, 0, 100) : 0;
                xferMbps = prog.SpeedMBps;
                bool waiting = prog.StatusMessage.Contains("等待");
                xferState = waiting ? "waiting" : (prog.Direction == "send" ? "sending" : "receiving");
                xferText = waiting
                    ? "等待对方接收..."
                    : (prog.Direction == "send" ? $"正在发送 {xferPct}%" : $"正在接收 {xferPct}%");
            }
            PublishState();
        };

        discovery.Start();
        PublishState();

        using var cts = new CancellationTokenSource();

        void StartSendJob(string targetIp, int targetPort, string targetName, List<string> filesToSend)
        {
            if (xferActive && xferDir == "send")
            {
                Log($"Ignored duplicate send to {targetName} while active send in progress");
                return;
            }
            activeSendCts?.Dispose();
            activeSendCts = CancellationTokenSource.CreateLinkedTokenSource(cts.Token);
            var jobToken = activeSendCts.Token;

            xferActive = true;
            xferState = "waiting";
            xferPeerIp = targetIp;
            xferDir = "send";
            xferPct = 0;
            xferText = "正在连接...";
            lastEvent = "";
            PublishState();

            _ = Task.Run(async () =>
            {
                try
                {
                    await engine.SendFilesAsync(targetIp, targetPort, targetName, filesToSend, jobToken);
                }
                catch (OperationCanceledException ex)
                {
                    Log($"Send cancelled -> {targetName}: {ex.Message}");
                    xferActive = false;
                    xferState = "error";
                    xferText = ex.Message.Contains("拒绝") ? "对方已拒绝" : "已取消发送";
                    lastEvent = xferText;
                    PublishState();
                }
                catch (Exception ex)
                {
                    Log($"Send failed -> {targetName}: {ex.Message}");
                    xferActive = false;
                    xferState = "error";
                    xferText = $"发送失败: {ex.Message}";
                    lastEvent = xferText;
                    PublishState();
                }
            });
        }

        bool explicitStop = false;
        var hbTask = Task.Run(async () =>
        {
            while (!cts.Token.IsCancellationRequested)
            {
                try { await Task.Delay(700, cts.Token); } catch { break; }
                var (cfgNow, effNow, rsnNow) = ResolveChannelPolicy();
                bool swNow = IsOfficialHwShareEnabled();
                string ipNow = NetworkFilter.GetActivePhysicalSubnets().FirstOrDefault()?.LocalIp.ToString() ?? "";
                if (!swNow || effNow != "compat")
                {
                    Log($"Channel inactive (switch={swNow}, effective={effNow}, reason={rsnNow}) -> pausing compat engine to standby");
                    WriteActiveStatusIni(cfgNow, effNow, rsnNow, swNow, false, 0, ipNow);
                    cts.Cancel();
                    break;
                }
                WriteActiveStatusIni(cfgNow, effNow, rsnNow, swNow, true, discovery.GetOnlinePeers().Count, ipNow);
                PublishState();
            }
        });

        var pipeTask = Task.Run(async () =>
        {
            while (!cts.Token.IsCancellationRequested)
            {
                try
                {
                    using var server = new NamedPipeServerStream(PipeName, PipeDirection.In, 4, PipeTransmissionMode.Byte, PipeOptions.Asynchronous);
                    await server.WaitForConnectionAsync(cts.Token);
                    using var reader = new StreamReader(server, Encoding.UTF8);
                    string? cmd = await reader.ReadLineAsync(cts.Token);
                    if (string.IsNullOrWhiteSpace(cmd)) continue;
                    Log($"IPC CMD: {cmd}");

                    if (cmd == "STOP")
                    {
                        explicitStop = true;
                        cts.Cancel();
                        break;
                    }
                    else if (cmd == "SCAN" || cmd == "REFRESH")
                    {
                        discovery.TriggerScan();
                        PublishState();
                    }
                    else if (cmd == "CANCEL_SEND")
                    {
                        try { activeSendCts?.Cancel(); } catch { }
                    }
                    else if (cmd == "CLEAR")
                    {
                        lock (_stateLock) queue.Clear();
                        if (!xferActive) { xferState = "idle"; xferText = ""; }
                        PublishState();
                    }
                    else if (cmd.StartsWith("SET|", StringComparison.Ordinal))
                    {
                        var paths = cmd[4..].Split('|', StringSplitOptions.RemoveEmptyEntries);
                        lock (_stateLock)
                        {
                            queue.Clear();
                            foreach (var p in paths) AddToQueue(queue, p);
                        }
                        if (!xferActive) { xferState = "idle"; xferText = ""; }
                        PublishState();
                    }
                    else if (cmd.StartsWith("ADD|", StringComparison.Ordinal))
                    {
                        var paths = cmd[4..].Split('|', StringSplitOptions.RemoveEmptyEntries);
                        lock (_stateLock)
                        {
                            foreach (var p in paths) AddToQueue(queue, p);
                        }
                        if (!xferActive) { xferState = "idle"; xferText = ""; }
                        PublishState();
                    }
                    else if (cmd.StartsWith("AUTO_ACCEPT|", StringComparison.Ordinal))
                    {
                        autoAccept = cmd.EndsWith("|1", StringComparison.Ordinal);
                        PublishState();
                    }
                    else if (cmd.StartsWith("ACCEPT|", StringComparison.Ordinal))
                    {
                        string sid = cmd[7..].Trim();
                        if (pendingOffers.TryGetValue(sid, out var p)) p.Tcs.TrySetResult(true);
                        else foreach (var kv in pendingOffers) kv.Value.Tcs.TrySetResult(true);
                    }
                    else if (cmd.StartsWith("REJECT|", StringComparison.Ordinal))
                    {
                        string sid = cmd[7..].Trim();
                        if (pendingOffers.TryGetValue(sid, out var p)) p.Tcs.TrySetResult(false);
                        else foreach (var kv in pendingOffers) kv.Value.Tcs.TrySetResult(false);
                    }
                    else if (cmd.StartsWith("SEND_CLIP|", StringComparison.Ordinal))
                    {
                        var parts = cmd.Split('|');
                        if (parts.Length >= 3 && int.TryParse(parts[2], out int pport) && pport > 0)
                        {
                            string targetIp = parts[1];
                            string targetName = discovery.GetPeerNameByHost(targetIp) ?? targetIp;
                            string clip = Win32Clipboard.GetText();
                            if (!string.IsNullOrWhiteSpace(clip))
                            {
                                string tmpClipDir = Path.Combine(Path.GetTempPath(), "HwPcModClip_" + Guid.NewGuid().ToString("N")[..8]);
                                Directory.CreateDirectory(tmpClipDir);
                                string clipPath = Path.Combine(tmpClipDir, "Huawei Share.txt");
                                File.WriteAllText(clipPath, clip, new UTF8Encoding(false));
                                StartSendJob(targetIp, pport, targetName, [clipPath]);
                                _ = Task.Run(async () =>
                                {
                                    await Task.Delay(60_000);
                                    try { Directory.Delete(tmpClipDir, true); } catch { }
                                });
                            }
                        }
                    }
                    else if (cmd.StartsWith("SEND_DIRECT|", StringComparison.Ordinal))
                    {
                        var parts = cmd.Split('|');
                        if (parts.Length >= 4 && int.TryParse(parts[2], out int pport) && pport > 0)
                        {
                            string targetIp = parts[1];
                            string targetName = discovery.GetPeerNameByHost(targetIp) ?? targetIp;
                            var directFiles = new List<string>();
                            lock (_stateLock)
                            {
                                queue.Clear();
                                for (int i = 3; i < parts.Length; i++)
                                {
                                    if (AddToQueue(queue, parts[i])) directFiles.Add(Path.GetFullPath(parts[i]));
                                }
                            }
                            if (directFiles.Count > 0)
                                StartSendJob(targetIp, pport, targetName, directFiles);
                        }
                    }
                    else if (cmd.StartsWith("SEND|", StringComparison.Ordinal))
                    {
                        var parts = cmd.Split('|');
                        string targetIp = "";
                        int targetPort = 0;
                        string targetName = "";
                        var peers = discovery.GetOnlinePeers();
                        if (parts.Length == 2 && int.TryParse(parts[1], out int idx) && idx >= 0 && idx < peers.Count)
                        {
                            targetIp = peers[idx].Host;
                            targetPort = peers[idx].Port;
                            targetName = peers[idx].Name;
                        }
                        else if (parts.Length >= 3 && int.TryParse(parts[2], out int pport))
                        {
                            targetIp = parts[1];
                            targetPort = pport;
                            targetName = discovery.GetPeerNameByHost(targetIp) ?? targetIp;
                        }

                        List<string> toSend;
                        lock (_stateLock) toSend = [.. queue];

                        if (!string.IsNullOrEmpty(targetIp) && targetPort > 0 && toSend.Count > 0)
                            StartSendJob(targetIp, targetPort, targetName, toSend);
                    }
                }
                catch (OperationCanceledException) { break; }
                catch (Exception ex) { Log($"IPC err: {ex.Message}"); await Task.Delay(200); }
            }
        });

        try { await Task.Delay(Timeout.Infinite, cts.Token); } catch (OperationCanceledException) { }
        try { activeSendCts?.Cancel(); } catch { }
        discovery.Stop();
        engine.StopServer();
        engine.Dispose();
        await Task.WhenAll(hbTask, pipeTask);
        Log($"=== HwStarRiverWorker active session ended (explicitStop={explicitStop}) ===");
        return explicitStop ? 99 : 0;
    }

    private static bool AddToQueue(List<string> queue, string path)
    {
        if (!File.Exists(path) && !Directory.Exists(path)) return false;
        string full = Path.GetFullPath(path);
        if (queue.Any(x => x.Equals(full, StringComparison.OrdinalIgnoreCase))) return false;
        queue.Add(full);
        return true;
    }

    private static string San(string s) => s.Replace('\r', ' ').Replace('\n', ' ').Replace('|', '/');

    private static void Log(string msg)
    {
        lock (_logLock)
        {
            try
            {
                Directory.CreateDirectory(StateDir);
                if (File.Exists(WorkerLogPath) && new FileInfo(WorkerLogPath).Length > 256 * 1024)
                    File.WriteAllText(WorkerLogPath, "", Encoding.UTF8);
                File.AppendAllText(WorkerLogPath, $"[{DateTime.Now:HH:mm:ss.fff}] {msg}\r\n", Encoding.UTF8);
            }
            catch { }
        }
    }

    private static async Task SendPipeCommandAsync(string cmd)
    {
        try
        {
            using var cli = new NamedPipeClientStream(".", PipeName, PipeDirection.Out);
            await cli.ConnectAsync(1500);
            using var sw = new StreamWriter(cli, Encoding.UTF8) { AutoFlush = true };
            await sw.WriteLineAsync(cmd);
        }
        catch { }
    }

    private static async Task<int> RunLiveSendCliAsync(string target, string[] files)
    {
        var parts = target.Split(':');
        if (parts.Length != 2 || !int.TryParse(parts[1], out int port)) return 2;
        using var id = StarRiverIdentity.LoadOrCreate(IdentityPemPath);
        using var eng = new StarRiverEngine(id, Environment.MachineName, () => Path.GetTempPath(), _ => target, _ => { });
        eng.LogMessage += m => Console.WriteLine(m);
        eng.ProgressChanged += p => Console.WriteLine($"[PROG] {p.StatusMessage} {p.BytesTransferred}/{p.TotalBytes} {p.SpeedMBps:F1} MB/s");
        try
        {
            var res = await eng.SendFilesAsync(parts[0], port, target, files, default);
            Console.WriteLine($"LIVE_SEND_OK files={res.SentFiles.Count} bytes={res.TotalBytes}");
            return 0;
        }
        catch (Exception ex)
        {
            Console.WriteLine($"LIVE_SEND_ERR: {ex}");
            return 1;
        }
    }

    private static async Task<int> RunSelfTestAsync()
    {
        if (!StarRiverCrypto.RunCryptoSelfTest())
        {
            Console.Error.WriteLine("FAIL: StarRiverCrypto self-test");
            return 10;
        }

        // Verify legacy HarmonyOS 100-byte settings (encrypt_headers=1, tail=1) negotiates AES-128-GCM, NOT Clear!
        byte[] legacyHarmonySettings = new byte[100];
        legacyHarmonySettings[91] = 1;
        legacyHarmonySettings[99] = 1;
        var (legacyCipher, _) = StarRiverCrypto.NegotiateCipher(1u, StarRiverPeerKind.Harmony, legacyHarmonySettings);
        if (legacyCipher != DFileCipher.Aes128Gcm)
        {
            Console.Error.WriteLine($"FAIL: legacy Harmony 100B settings chose {legacyCipher}, expected Aes128Gcm");
            return 15;
        }

        string tmp = Path.Combine(Path.GetTempPath(), "starriver-5684-test-" + Guid.NewGuid().ToString("N")[..8]);
        Directory.CreateDirectory(tmp);
        try
        {
            string recvDir = Path.Combine(tmp, "recv");
            Directory.CreateDirectory(recvDir);

            string testBin = Path.Combine(tmp, "测试视频_5684.mp4");
            byte[] payload = RandomNumberGenerator.GetBytes(2 * 1024 * 1024);
            await File.WriteAllBytesAsync(testBin, payload);
            string expectedSha = Convert.ToHexString(SHA256.HashData(payload));

            string clipFile = Path.Combine(tmp, "Huawei Share.txt");
            await File.WriteAllTextAsync(clipFile, "星河互联剪贴板测试_5684", Encoding.UTF8);

            using var idA = StarRiverIdentity.LoadOrCreate(Path.Combine(tmp, "idA.pem"));
            using var idB = StarRiverIdentity.LoadOrCreate(Path.Combine(tmp, "idB.pem"));
            var fakeSubnet = new List<PhysicalSubnet>
            {
                new("LAN", "Test", System.Net.NetworkInformation.NetworkInterfaceType.Ethernet,
                    IPAddress.Parse("192.168.8.3"), IPAddress.Parse("255.255.255.0"), IPAddress.Parse("192.168.8.255"))
            };
            byte[] beacon = StarRiverDiscovery.BuildDiscoveryBeacon("192.168.8.2", 37833, idA.IdentityV2, "Mate 80 Pro Max", false);
            if (!StarRiverDiscovery.TryParseDiscoveryBeacon(beacon, "192.168.8.2", fakeSubnet, out var peer, out bool conf, out _) ||
                peer.Port != 37833 || !peer.Accepts || !conf || peer.Name != "Mate 80 Pro Max")
            {
                Console.Error.WriteLine("FAIL: CoAP 5684 discovery parse");
                return 11;
            }

            string gotClip = "";
            var recvDone = new TaskCompletionSource<bool>();
            using var receiver = new StarRiverEngine(idB, "ReceiverPC", () => recvDir, _ => "SenderPC", txt => gotClip = txt);
            receiver.LogMessage += m => Console.WriteLine("[RX] " + m);
            receiver.ProgressChanged += p => { if (p.Completed) { Console.WriteLine($"[RX-DONE] ok={p.Success} msg={p.StatusMessage}"); recvDone.TrySetResult(p.Success); } };
            int port = receiver.StartServer(0);

            using var sender = new StarRiverEngine(idA, "SenderPC", () => tmp, _ => "ReceiverPC", _ => { });
            sender.LogMessage += m => Console.WriteLine("[TX] " + m);
            using var cts = new CancellationTokenSource(20_000);
            var sendRes = await sender.SendFilesAsync("127.0.0.1", port, "ReceiverPC", [testBin, clipFile], cts.Token);
            bool rxOk = await recvDone.Task.WaitAsync(TimeSpan.FromSeconds(10));

            string savedPath = Path.Combine(recvDir, "测试视频_5684.mp4");
            if (!rxOk || !File.Exists(savedPath)) return 12;
            string actualSha = Convert.ToHexString(SHA256.HashData(await File.ReadAllBytesAsync(savedPath)));
            if (!actualSha.Equals(expectedSha, StringComparison.OrdinalIgnoreCase)) return 13;
            if (gotClip != "星河互联剪贴板测试_5684") return 14;
            Console.WriteLine($"SELFTEST_PASS: crypto + legacyHarmonyAes + coap5684 + e2e_2MB={actualSha[..16]} + clip=OK (sent={sendRes.TotalBytes}B)");
            return 0;
        }
        finally
        {
            try { Directory.Delete(tmp, true); } catch { }
        }
    }
}

internal static class Win32Clipboard
{
    private const uint CF_DIB = 8;
    private const uint CF_UNICODETEXT = 13;
    private const uint CF_HDROP = 15;
    private const uint GMEM_MOVEABLE = 0x0002;
    private const uint GMEM_ZEROINIT = 0x0040;

    [StructLayout(LayoutKind.Sequential)]
    private struct BITMAP { public int bmType, bmWidth, bmHeight, bmWidthBytes; public ushort bmPlanes, bmBitsPixel; public IntPtr bmBits; }

    [StructLayout(LayoutKind.Sequential)]
    private struct BITMAPINFOHEADER
    {
        public uint biSize;
        public int biWidth, biHeight;
        public ushort biPlanes, biBitCount;
        public uint biCompression, biSizeImage;
        public int biXPelsPerMeter, biYPelsPerMeter;
        public uint biClrUsed, biClrImportant;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct DROPFILES { public uint pFiles; public int ptX, ptY; public int fNC, fWide; }

    [StructLayout(LayoutKind.Sequential)]
    private struct GdiplusStartupInput { public uint GdiplusVersion; public IntPtr DebugEventCallback; public int SuppressBackgroundThread; public int SuppressExternalCodecs; }

    [DllImport("user32.dll", SetLastError = true)] private static extern bool OpenClipboard(IntPtr hWndNewOwner);
    [DllImport("user32.dll", SetLastError = true)] private static extern bool CloseClipboard();
    [DllImport("user32.dll", SetLastError = true)] private static extern bool EmptyClipboard();
    [DllImport("user32.dll", SetLastError = true)] private static extern IntPtr SetClipboardData(uint uFormat, IntPtr hMem);
    [DllImport("user32.dll", SetLastError = true)] private static extern IntPtr GetClipboardData(uint uFormat);
    [DllImport("user32.dll")] private static extern bool IsClipboardFormatAvailable(uint uFormat);
    [DllImport("user32.dll")] private static extern IntPtr GetDC(IntPtr hwnd);
    [DllImport("user32.dll")] private static extern int ReleaseDC(IntPtr hwnd, IntPtr dc);
    [DllImport("kernel32.dll", SetLastError = true)] private static extern IntPtr GlobalAlloc(uint uFlags, UIntPtr dwBytes);
    [DllImport("kernel32.dll", SetLastError = true)] private static extern IntPtr GlobalLock(IntPtr hMem);
    [DllImport("kernel32.dll", SetLastError = true)] private static extern bool GlobalUnlock(IntPtr hMem);
    [DllImport("kernel32.dll")] private static extern IntPtr GlobalFree(IntPtr hMem);
    [DllImport("gdi32.dll")] private static extern int GetObjectW(IntPtr hgdiobj, int cbBuffer, out BITMAP lpvObject);
    [DllImport("gdi32.dll")] private static extern int GetDIBits(IntPtr hdc, IntPtr hbm, uint start, uint cLines, IntPtr lpvBits, ref BITMAPINFOHEADER lpbmi, uint usage);
    [DllImport("gdi32.dll")] private static extern bool DeleteObject(IntPtr hObj);
    [DllImport("gdiplus.dll")] private static extern int GdiplusStartup(out IntPtr token, ref GdiplusStartupInput input, IntPtr output);
    [DllImport("gdiplus.dll")] private static extern void GdiplusShutdown(IntPtr token);
    [DllImport("gdiplus.dll", CharSet = CharSet.Unicode)] private static extern int GdipCreateBitmapFromFile(string filename, out IntPtr bmp);
    [DllImport("gdiplus.dll")] private static extern int GdipCreateHBITMAPFromBitmap(IntPtr bmp, out IntPtr hbm, uint colorBackground);
    [DllImport("gdiplus.dll")] private static extern int GdipDisposeImage(IntPtr img);

    public static void SetText(string text)
    {
        if (!OpenClipboard(IntPtr.Zero)) return;
        try
        {
            EmptyClipboard();
            byte[] bytes = Encoding.Unicode.GetBytes(text + "\0");
            IntPtr h = GlobalAlloc(GMEM_MOVEABLE, (UIntPtr)bytes.Length);
            if (h == IntPtr.Zero) return;
            IntPtr p = GlobalLock(h);
            if (p == IntPtr.Zero) { GlobalFree(h); return; }
            try { Marshal.Copy(bytes, 0, p, bytes.Length); }
            finally { GlobalUnlock(h); }
            if (SetClipboardData(CF_UNICODETEXT, h) == IntPtr.Zero) GlobalFree(h);
        }
        finally { CloseClipboard(); }
    }

    public static string GetText()
    {
        if (!IsClipboardFormatAvailable(CF_UNICODETEXT)) return "";
        if (!OpenClipboard(IntPtr.Zero)) return "";
        try
        {
            IntPtr h = GetClipboardData(CF_UNICODETEXT);
            if (h == IntPtr.Zero) return "";
            IntPtr p = GlobalLock(h);
            if (p == IntPtr.Zero) return "";
            try { return Marshal.PtrToStringUni(p) ?? ""; }
            finally { GlobalUnlock(h); }
        }
        finally { CloseClipboard(); }
    }

    private static IntPtr DecodeImageToHBitmap(string path)
    {
        string ext = Path.GetExtension(path).ToLowerInvariant();
        if (ext is ".jpg" or ".jpeg" or ".png" or ".bmp" or ".gif")
        {
            var si = new GdiplusStartupInput { GdiplusVersion = 1 };
            if (GdiplusStartup(out IntPtr tok, ref si, IntPtr.Zero) == 0)
            {
                try
                {
                    if (GdipCreateBitmapFromFile(path, out IntPtr bmp) == 0 && bmp != IntPtr.Zero)
                    {
                        try
                        {
                            if (GdipCreateHBITMAPFromBitmap(bmp, out IntPtr hbm, 0xFFFFFFFF) == 0 && hbm != IntPtr.Zero)
                                return hbm;
                        }
                        finally { GdipDisposeImage(bmp); }
                    }
                }
                finally { GdiplusShutdown(tok); }
            }
        }
        // Fallback for .heic / .webp / .heif via Windows Shell IShellItemImageFactory
        return NativeToast.TryShellThumbnail(path, 1600);
    }

    private static IntPtr BuildDibFromHBitmap(IntPtr hbm)
    {
        if (GetObjectW(hbm, Marshal.SizeOf<BITMAP>(), out BITMAP bm) == 0 || bm.bmWidth <= 0 || bm.bmHeight <= 0)
            return IntPtr.Zero;
        int stride = ((bm.bmWidth * 32 + 31) / 32) * 4;
        uint imgBytes = (uint)(stride * bm.bmHeight);
        int hdrSize = Marshal.SizeOf<BITMAPINFOHEADER>();
        var bmi = new BITMAPINFOHEADER
        {
            biSize = (uint)hdrSize,
            biWidth = bm.bmWidth,
            biHeight = bm.bmHeight,
            biPlanes = 1,
            biBitCount = 32,
            biCompression = 0,
            biSizeImage = imgBytes
        };

        IntPtr hMem = GlobalAlloc(GMEM_MOVEABLE | GMEM_ZEROINIT, (UIntPtr)(hdrSize + imgBytes));
        if (hMem == IntPtr.Zero) return IntPtr.Zero;
        IntPtr p = GlobalLock(hMem);
        if (p == IntPtr.Zero) { GlobalFree(hMem); return IntPtr.Zero; }

        IntPtr dc = GetDC(IntPtr.Zero);
        try
        {
            Marshal.StructureToPtr(bmi, p, false);
            int lines = GetDIBits(dc, hbm, 0, (uint)bm.bmHeight, IntPtr.Add(p, hdrSize), ref bmi, 0);
            if (lines == 0)
            {
                GlobalUnlock(hMem);
                GlobalFree(hMem);
                return IntPtr.Zero;
            }
            GlobalUnlock(hMem);
            return hMem;
        }
        finally
        {
            if (dc != IntPtr.Zero) ReleaseDC(IntPtr.Zero, dc);
        }
    }

    private static IntPtr BuildDropFiles(string path)
    {
        byte[] pathBytes = Encoding.Unicode.GetBytes(path + "\0\0");
        int hdrSize = Marshal.SizeOf<DROPFILES>();
        IntPtr hMem = GlobalAlloc(GMEM_MOVEABLE | GMEM_ZEROINIT, (UIntPtr)(hdrSize + pathBytes.Length));
        if (hMem == IntPtr.Zero) return IntPtr.Zero;
        IntPtr p = GlobalLock(hMem);
        if (p == IntPtr.Zero) { GlobalFree(hMem); return IntPtr.Zero; }
        try
        {
            var df = new DROPFILES { pFiles = (uint)hdrSize, fWide = 1 };
            Marshal.StructureToPtr(df, p, false);
            Marshal.Copy(pathBytes, 0, IntPtr.Add(p, hdrSize), pathBytes.Length);
        }
        finally { GlobalUnlock(hMem); }
        return hMem;
    }

    public static bool CopyImageOrFile(string path)
    {
        if (string.IsNullOrWhiteSpace(path) || !File.Exists(path)) return false;
        IntPtr hDib = IntPtr.Zero;
        IntPtr hbm = DecodeImageToHBitmap(path);
        if (hbm != IntPtr.Zero)
        {
            try { hDib = BuildDibFromHBitmap(hbm); }
            finally { DeleteObject(hbm); }
        }
        IntPtr hDrop = BuildDropFiles(path);

        if (!OpenClipboard(IntPtr.Zero))
        {
            if (hDib != IntPtr.Zero) GlobalFree(hDib);
            if (hDrop != IntPtr.Zero) GlobalFree(hDrop);
            return false;
        }
        try
        {
            EmptyClipboard();
            bool any = false;
            if (hDib != IntPtr.Zero)
            {
                if (SetClipboardData(CF_DIB, hDib) != IntPtr.Zero) any = true;
                else GlobalFree(hDib);
            }
            if (hDrop != IntPtr.Zero)
            {
                if (SetClipboardData(CF_HDROP, hDrop) != IntPtr.Zero) any = true;
                else GlobalFree(hDrop);
            }
            return any;
        }
        finally { CloseClipboard(); }
    }
}
