using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace HwShareX.Core;

public sealed class TrustedDeviceEntry
{
    public string Udid { get; set; } = "";
    public string DisplayName { get; set; } = "";
    public string DeviceKind { get; set; } = "";
    public bool AutoAccept { get; set; } = true;
    public DateTimeOffset AddedAt { get; set; } = DateTimeOffset.Now;
    public DateTimeOffset LastSeenAt { get; set; } = DateTimeOffset.Now;
}

public sealed class TransferHistoryItem
{
    public string Id { get; set; } = Guid.NewGuid().ToString("N")[..8];
    public DateTimeOffset Time { get; set; } = DateTimeOffset.Now;
    public string Direction { get; set; } = "recv"; // "send" | "recv"
    public string PeerName { get; set; } = "";
    public string PeerUdid { get; set; } = "";
    public int FileCount { get; set; }
    public long TotalBytes { get; set; }
    public double AvgMBps { get; set; }
    public int ChannelsUsed { get; set; }
    public bool Success { get; set; }
    public string Summary { get; set; } = "";
    public string SavedPath { get; set; } = "";
}

public sealed class ShareConfig
{
    public string LocalUdid { get; set; } = "";
    public string DeviceName { get; set; } = Environment.MachineName;
    public int Port { get; set; } = 5684;
    public int MaxParallelChannels { get; set; } = 4;
    public string ReceiveDirectory { get; set; } =
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Downloads", "Huawei Share");
    public bool AllowTrustedAutoAccept { get; set; } = true;
    public long MaxAutoAcceptMB { get; set; } = 4096;
    public bool BlockDangerousAutoAcceptExtensions { get; set; } = true;
    public bool EnableTraceHex { get; set; } = false;
    public List<TrustedDeviceEntry> TrustedDevices { get; set; } = [];
    public List<string> SelectedPeerUdids { get; set; } = [];
}

/// <summary>
/// Manages persistent config, UDID trusted-device whitelist (prevents stranger auto-write on public Wi-Fi),
/// dangerous-extension safety guardrails, and transfer history.
/// </summary>
public sealed class TrustStore
{
    private static readonly JsonSerializerOptions JsonOpts = new()
    {
        WriteIndented = true,
        DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull
    };

    private static readonly HashSet<string> DangerousExtensions = new(StringComparer.OrdinalIgnoreCase)
    {
        ".exe", ".com", ".bat", ".cmd", ".ps1", ".vbs", ".vbe", ".js", ".jse",
        ".msi", ".msp", ".scr", ".pif", ".cpl", ".reg", ".hta", ".lnk", ".dll", ".sys"
    };

    private readonly object _lock = new();
    public string DataDir { get; }
    public string ConfigPath => Path.Combine(DataDir, "config.json");
    public string HistoryPath => Path.Combine(DataDir, "history.json");
    public string LogPath => Path.Combine(DataDir, "hwsharex.log");
    public ShareConfig Config { get; private set; }
    public List<TransferHistoryItem> History { get; private set; } = [];

    public TrustStore(string? customDataDir = null)
    {
        DataDir = customDataDir ?? Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "HwPcMod", "HwShareX");
        Directory.CreateDirectory(DataDir);
        Config = LoadConfig();
        History = LoadHistory();
    }

    private ShareConfig LoadConfig()
    {
        ShareConfig? cfg = null;
        if (File.Exists(ConfigPath))
        {
            try { cfg = JsonSerializer.Deserialize<ShareConfig>(File.ReadAllText(ConfigPath, Encoding.UTF8)); }
            catch { cfg = null; }
        }
        cfg ??= new ShareConfig();
        if (string.IsNullOrWhiteSpace(cfg.LocalUdid) || cfg.LocalUdid.Length != 64)
        {
            cfg.LocalUdid = Convert.ToHexString(RandomNumberGenerator.GetBytes(32));
            SaveConfigInternal(cfg);
        }
        if (cfg.MaxParallelChannels < 1) cfg.MaxParallelChannels = 1;
        if (cfg.MaxParallelChannels > 8) cfg.MaxParallelChannels = 8;
        return cfg;
    }

    private List<TransferHistoryItem> LoadHistory()
    {
        if (!File.Exists(HistoryPath)) return [];
        try { return JsonSerializer.Deserialize<List<TransferHistoryItem>>(File.ReadAllText(HistoryPath, Encoding.UTF8)) ?? []; }
        catch { return []; }
    }

    private void SaveConfigInternal(ShareConfig cfg)
    {
        Directory.CreateDirectory(DataDir);
        var tmp = ConfigPath + ".tmp";
        File.WriteAllText(tmp, JsonSerializer.Serialize(cfg, JsonOpts), Encoding.UTF8);
        File.Move(tmp, ConfigPath, overwrite: true);
    }

    public void Save()
    {
        lock (_lock)
        {
            SaveConfigInternal(Config);
        }
    }

    public void AddHistory(TransferHistoryItem item)
    {
        lock (_lock)
        {
            History.Insert(0, item);
            if (History.Count > 200) History.RemoveRange(200, History.Count - 200);
            try
            {
                var tmp = HistoryPath + ".tmp";
                File.WriteAllText(tmp, JsonSerializer.Serialize(History, JsonOpts), Encoding.UTF8);
                File.Move(tmp, HistoryPath, overwrite: true);
            }
            catch { }
        }
    }

    public bool IsTrusted(string udid)
    {
        if (string.IsNullOrWhiteSpace(udid)) return false;
        lock (_lock)
        {
            return Config.TrustedDevices.Any(d =>
                d.AutoAccept && d.Udid.Equals(udid, StringComparison.OrdinalIgnoreCase));
        }
    }

    public void SetTrusted(string udid, string displayName, string deviceKind, bool trusted)
    {
        if (string.IsNullOrWhiteSpace(udid)) return;
        lock (_lock)
        {
            var existing = Config.TrustedDevices.FirstOrDefault(d =>
                d.Udid.Equals(udid, StringComparison.OrdinalIgnoreCase));
            if (trusted)
            {
                if (existing == null)
                {
                    Config.TrustedDevices.Add(new TrustedDeviceEntry
                    {
                        Udid = udid,
                        DisplayName = displayName,
                        DeviceKind = deviceKind,
                        AutoAccept = true,
                        AddedAt = DateTimeOffset.Now,
                        LastSeenAt = DateTimeOffset.Now
                    });
                }
                else
                {
                    existing.DisplayName = displayName;
                    existing.AutoAccept = true;
                    existing.LastSeenAt = DateTimeOffset.Now;
                }
            }
            else if (existing != null)
            {
                Config.TrustedDevices.Remove(existing);
            }
            SaveConfigInternal(Config);
        }
    }

    /// <summary>
    /// Evaluates whether an incoming transfer can be auto-accepted safely without user prompt.
    /// Rejects auto-accept for unknown UDIDs, oversize payloads, or executable/script extensions.
    /// </summary>
    public (bool AutoAccept, string Reason) EvaluateAutoAccept(
        string peerUdid, IReadOnlyList<string> relativePaths, long totalBytes)
    {
        lock (_lock)
        {
            if (!Config.AllowTrustedAutoAccept)
                return (false, "全局自动接收已关闭");
            if (!IsTrusted(peerUdid))
                return (false, "非信任设备，需要人工确认");
            if (totalBytes > Config.MaxAutoAcceptMB * 1024L * 1024L)
                return (false, $"总大小超过自动接收限额 ({Config.MaxAutoAcceptMB} MB)");
            if (Config.BlockDangerousAutoAcceptExtensions)
            {
                foreach (var rel in relativePaths)
                {
                    var ext = Path.GetExtension(rel);
                    if (!string.IsNullOrEmpty(ext) && DangerousExtensions.Contains(ext))
                        return (false, $"包含可执行/脚本文件 ({ext})，强制弹窗确认");
                }
            }
            return (true, "已信任设备白名单放行");
        }
    }

    public void Log(string message)
    {
        try
        {
            lock (_lock)
            {
                if (File.Exists(LogPath) && new FileInfo(LogPath).Length > 2 * 1024 * 1024)
                {
                    var bak = LogPath + ".1";
                    if (File.Exists(bak)) File.Delete(bak);
                    File.Move(LogPath, bak);
                }
                File.AppendAllText(LogPath,
                    $"[{DateTime.Now:yyyy-MM-dd HH:mm:ss.fff}] {message}{Environment.NewLine}",
                    Encoding.UTF8);
            }
        }
        catch { }
    }
}
