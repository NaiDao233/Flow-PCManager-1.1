// 1:1 Pixel-Perfect Official Huawei Share Send Window (800x488, matches ShareRightSendMainPage.xml)
// Loads official icons at runtime from user's installed C:\Program Files\Huawei\PCManager\res\
// Auto-detects PCManager light/dark theme from ShareRightSendMainPage.xml.
// Pure Win32 + GDI+ (zero WPF overhead, instant startup, ZERO "星河互联" / "StarRiver" text in UI).

using System.Diagnostics;
using System.IO.Pipes;
using System.Runtime.InteropServices;
using System.Text;
using Microsoft.Win32;

namespace HwStarRiverWorker;

internal static class SendWindow
{
    private const string UiMutexName = @"Global\HwPcMod.ShareSendUI";
    private const string PipeName = "HwPcMod_StarRiver_IPC";
    private const string WndClassName = "HwPcModHuaweiShareSendWnd";
    private const string ResRoot = @"C:\Program Files\Huawei\PCManager\res";

    private sealed class PeerItem
    {
        public string Name = "";
        public string Host = "";
        public int Port;
        public string Kind = "phone";
        public bool Accepts = true;
    }

    private sealed class UiSnapshot
    {
        public string Ip = "";
        public string PcName = Environment.MachineName;
        public string RecvDir = "";
        public string QueueNames = "";
        public string QueueFirstPath = "";
        public string QueueFirstName = "";
        public int QueueCount;
        public string QueueSize = "";
        public bool XferActive;
        public string XferState = "idle";
        public string XferPeerIp = "";
        public int XferPct;
        public double XferMbps;
        public string XferText = "";
        public string LastEvent = "";
        public List<PeerItem> Peers = [];
    }

    private sealed class AssetCache : IDisposable
    {
        private readonly Dictionary<string, IntPtr> _images = new(StringComparer.OrdinalIgnoreCase);
        public IntPtr CachedThumb = IntPtr.Zero;
        public string CachedThumbPath = "";

        public IntPtr Get(string relPath)
        {
            if (_images.TryGetValue(relPath, out IntPtr existing)) return existing;
            string full = Path.Combine(ResRoot, relPath);
            IntPtr img = IntPtr.Zero;
            if (File.Exists(full))
            {
                if (GdipLoadImageFromFile(full, out IntPtr loaded) == 0) img = loaded;
            }
            _images[relPath] = img;
            return img;
        }

        public IntPtr GetFilePreview(string firstPath, int count)
        {
            if (string.IsNullOrWhiteSpace(firstPath)) return IntPtr.Zero;
            if (count > 1)
            {
                bool isPic = NativeToast.IsImageFile(firstPath);
                return Get(isPic
                    ? @"drawable\hwshare\fileicon\ic_pic_more_share_192@1.5x.png"
                    : @"drawable\hwshare\fileicon\ic_file_more_share_192@1.5x.png");
            }
            if (Directory.Exists(firstPath))
            {
                return Get(@"drawable\hishare\pic_hishare_folders.png");
            }

            if (NativeToast.IsImageFile(firstPath))
            {
                if (!string.Equals(CachedThumbPath, firstPath, StringComparison.OrdinalIgnoreCase))
                {
                    if (CachedThumb != IntPtr.Zero) { GdipDisposeImage(CachedThumb); CachedThumb = IntPtr.Zero; }
                    CachedThumbPath = firstPath;
                    if (GdipLoadImageFromFile(firstPath, out IntPtr loaded) == 0 && loaded != IntPtr.Zero)
                    {
                        CachedThumb = loaded;
                    }
                    else
                    {
                        IntPtr hbm = NativeToast.TryShellThumbnail(firstPath, 240);
                        if (hbm != IntPtr.Zero)
                        {
                            if (GdipCreateBitmapFromHBITMAP(hbm, IntPtr.Zero, out IntPtr bmp) == 0) CachedThumb = bmp;
                            DeleteObject(hbm);
                        }
                    }
                }
                if (CachedThumb != IntPtr.Zero) return CachedThumb;
                return Get(@"drawable\hwshare\fileicon\ic_pic_share_192@1.5x.png");
            }

            string ext = Path.GetExtension(firstPath).ToLowerInvariant();
            string iconRel = ext switch
            {
                ".mp4" or ".mkv" or ".avi" or ".mov" or ".wmv" or ".flv" or ".webm" => @"drawable\hwshare\fileicon\ic_video_share_192@1.5x.png",
                ".mp3" or ".flac" or ".wav" or ".aac" or ".m4a" or ".ogg" => @"drawable\hwshare\fileicon\ic_music_share_192@1.5x.png",
                ".pdf" => @"drawable\hwshare\fileicon\ic_pdf_share_192@1.5x.png",
                ".doc" or ".docx" => @"drawable\hwshare\fileicon\ic_word_share_192@1.5x.png",
                ".xls" or ".xlsx" or ".csv" => @"drawable\hwshare\fileicon\ic_excel_share_192@1.5x.png",
                ".ppt" or ".pptx" => @"drawable\hwshare\fileicon\ic_ppt_share_192@1.5x.png",
                ".zip" or ".rar" or ".7z" or ".tar" or ".gz" or ".apk" or ".hap" => @"drawable\hwshare\fileicon\ic_package_share_192@1.5x.png",
                ".txt" or ".md" => @"drawable\hwshare\fileicon\ic_txt_share_192@1.5x.png",
                ".log" => @"drawable\hwshare\fileicon\ic_log_share_192@1.5x.png",
                ".html" or ".htm" => @"drawable\hwshare\fileicon\ic_html_share_192@1.5x.png",
                ".xml" or ".json" => @"drawable\hwshare\fileicon\ic_xml_share_192@1.5x.png",
                _ => @"drawable\hwshare\fileicon\ic_unknown_share_192@1.5x.png"
            };
            return Get(iconRel);
        }

        public void Dispose()
        {
            foreach (var kv in _images)
            {
                if (kv.Value != IntPtr.Zero) GdipDisposeImage(kv.Value);
            }
            _images.Clear();
            if (CachedThumb != IntPtr.Zero) { GdipDisposeImage(CachedThumb); CachedThumb = IntPtr.Zero; }
        }
    }

    private static string StateIniPath => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData),
        "HwPcMod", "starriver", "state.ini");

    public static int Run(List<string> initialFiles)
    {
        EnsureWorkerDaemonRunning();

        using var uiMutex = new Mutex(true, UiMutexName, out bool isNew);
        if (!isNew)
        {
            if (initialFiles.Count > 0)
                SendPipeSync("SET|" + string.Join('|', initialFiles));
            else
                SendPipeSync("SCAN");

            IntPtr existing = FindWindowW(WndClassName, null);
            if (existing != IntPtr.Zero)
            {
                ShowWindow(existing, SW_RESTORE);
                SetForegroundWindow(existing);
            }
            return 0;
        }

        if (initialFiles.Count > 0)
            SendPipeSync("SET|" + string.Join('|', initialFiles));
        else
            SendPipeSync("SCAN");

        int rc = 0;
        var th = new Thread(() => rc = RunStaLoop())
        {
            Name = "HwShareSendUI"
        };
        th.SetApartmentState(ApartmentState.STA);
        th.Start();
        th.Join();
        return rc;
    }

    private static void EnsureWorkerDaemonRunning()
    {
        try
        {
            if (Mutex.TryOpenExisting(@"Global\HwPcMod.StarRiverWorker", out var m))
            {
                m.Dispose();
                return;
            }
            string? exe = Environment.ProcessPath;
            if (!string.IsNullOrEmpty(exe) && File.Exists(exe))
            {
                Process.Start(new ProcessStartInfo
                {
                    FileName = exe,
                    Arguments = "--daemon",
                    UseShellExecute = false,
                    CreateNoWindow = true
                });
                Thread.Sleep(250);
            }
        }
        catch { }
    }

    private static void SendPipeSync(string cmd)
    {
        try
        {
            using var cli = new NamedPipeClientStream(".", PipeName, PipeDirection.Out);
            cli.Connect(900);
            using var sw = new StreamWriter(cli, Encoding.UTF8) { AutoFlush = true };
            sw.WriteLine(cmd);
        }
        catch { }
    }

    private static bool ReadOfficialSwitch()
    {
        try
        {
            using var key = Registry.CurrentUser.OpenSubKey(@"Software\Huawei\PCManager\setting", writable: false);
            if (key != null)
            {
                foreach (string name in new[] { "CurrentHwshareSwitchValue", "HwshareSwitchValue" })
                {
                    object? val = key.GetValue(name);
                    if (val is int iv) return iv != 0;
                    if (val is string sv && int.TryParse(sv, out int pv)) return pv != 0;
                }
            }
        }
        catch { }
        return false;
    }

    private static void WriteOfficialSwitch(bool enabled)
    {
        int v = enabled ? 1 : 0;
        try
        {
            using var key = Registry.CurrentUser.CreateSubKey(@"Software\Huawei\PCManager\setting", writable: true);
            key?.SetValue("HwshareSwitchValue", v, RegistryValueKind.DWord);
            key?.SetValue("CurrentHwshareSwitchValue", v, RegistryValueKind.DWord);
        }
        catch { }
        try
        {
            using var k2 = Registry.CurrentUser.CreateSubKey(@"Software\Huawei\PCManager\HiShare", writable: true);
            k2?.SetValue("AutoDiscovery", v, RegistryValueKind.DWord);
        }
        catch { }
        try { SendNotifyMessageW((IntPtr)0xFFFF, 0x001A, IntPtr.Zero, "HuaweiPCManagerSetting"); } catch { }
    }

    private static UiSnapshot ReadSnapshot()
    {
        var snap = new UiSnapshot();
        try
        {
            if (!File.Exists(StateIniPath)) return snap;
            var dict = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            foreach (string raw in File.ReadAllLines(StateIniPath, Encoding.UTF8))
            {
                int eq = raw.IndexOf('=');
                if (eq <= 0) continue;
                dict[raw[..eq].Trim()] = raw[(eq + 1)..].Trim();
            }
            snap.Ip = dict.GetValueOrDefault("ip", "");
            snap.PcName = dict.GetValueOrDefault("pc_name", Environment.MachineName);
            snap.RecvDir = dict.GetValueOrDefault("recv_dir", "");
            snap.QueueNames = dict.GetValueOrDefault("queue_names", "");
            snap.QueueFirstPath = dict.GetValueOrDefault("queue_first_path", "");
            snap.QueueFirstName = dict.GetValueOrDefault("queue_first_name", "");
            int.TryParse(dict.GetValueOrDefault("queue_count", "0"), out snap.QueueCount);
            snap.QueueSize = dict.GetValueOrDefault("queue_size_text", "");
            snap.XferActive = dict.GetValueOrDefault("xfer_active", "0") == "1";
            snap.XferState = dict.GetValueOrDefault("xfer_state", "idle");
            snap.XferPeerIp = dict.GetValueOrDefault("xfer_peer_ip", "");
            int.TryParse(dict.GetValueOrDefault("xfer_pct", "0"), out snap.XferPct);
            double.TryParse(dict.GetValueOrDefault("xfer_mbps", "0"), System.Globalization.NumberStyles.Any,
                System.Globalization.CultureInfo.InvariantCulture, out snap.XferMbps);
            snap.XferText = dict.GetValueOrDefault("xfer_text", "");
            snap.LastEvent = dict.GetValueOrDefault("last_event", "");

            int.TryParse(dict.GetValueOrDefault("peer_count", "0"), out int pc);
            for (int i = 0; i < Math.Min(pc, 6); i++)
            {
                string line = dict.GetValueOrDefault($"peer_{i}", "");
                var parts = line.Split('|');
                if (parts.Length >= 4 && int.TryParse(parts[2], out int port))
                {
                    snap.Peers.Add(new PeerItem
                    {
                        Name = parts[0],
                        Host = parts[1],
                        Port = port,
                        Kind = parts[3],
                        Accepts = parts.Length < 5 || parts[4] == "1"
                    });
                }
            }
        }
        catch { }
        return snap;
    }

    private static bool DetectDarkTheme(out uint bgRgb)
    {
        bgRgb = 0xFFFFFF;
        try
        {
            string xmlPath = Path.Combine(ResRoot, @"layout\simpleshare\hwsharesendui\ShareRightSendMainPage.xml");
            if (File.Exists(xmlPath))
            {
                string txt = File.ReadAllText(xmlPath);
                int idx = txt.IndexOf("height=\"488\" bkcolor=\"", StringComparison.OrdinalIgnoreCase);
                if (idx < 0) idx = txt.IndexOf("bkcolor=\"", StringComparison.OrdinalIgnoreCase);
                if (idx >= 0)
                {
                    int q1 = txt.IndexOf('"', idx + 10);
                    if (q1 >= 0)
                    {
                        int s = q1 + 1;
                        if (s < txt.Length && txt[s] == '#') s++;
                        if (s + 8 <= txt.Length && uint.TryParse(txt.Substring(s, 8), System.Globalization.NumberStyles.HexNumber, null, out uint argb))
                        {
                            uint r = (argb >> 16) & 0xFF, g = (argb >> 8) & 0xFF, b = argb & 0xFF;
                            bgRgb = (r << 16) | (g << 8) | b;
                            return ((r * 299 + g * 587 + b * 114) / 1000) < 140;
                        }
                    }
                }
            }
            using var k = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize");
            if (k?.GetValue("AppsUseLightTheme") is int lv && lv == 0)
            {
                bgRgb = 0x272D37;
                return true;
            }
        }
        catch { }
        return false;
    }

    private static int RunStaLoop()
    {
        var si = new GdiplusStartupInput { GdiplusVersion = 1 };
        if (GdiplusStartup(out IntPtr gdipToken, ref si, IntPtr.Zero) != 0) return 1;

        using var assets = new AssetCache();
        bool isDark = DetectDarkTheme(out uint bgRgb);
        UiSnapshot snap = ReadSnapshot();
        bool switchOn = ReadOfficialSwitch();
        int animFrame = 0;
        int hoverHit = 0; // 1=close, 2=min, 3=startFeature, 4=guide, 5=recvDir, 6=pickFile, 100+i=peer, 200+i=cancelBtn
        bool showGuideTip = false;
        long guideTipUntil = 0;
        string bannerMsg = "";
        long bannerUntil = 0;

        RECT rcClose = default, rcMin = default, rcStartBtn = default, rcGuide = default, rcRecvDir = default, rcRightZone = default;
        RECT[] rcPeers = new RECT[6];
        RECT[] rcCancels = new RECT[6];

        int dpi = GetSystemDpi();
        float sc = Math.Clamp(dpi / 96.0f, 1.0f, 2.25f);
        // Official ShareRightSendMainPage.xml inner card dimensions: 800 x 488
        int W = (int)Math.Round(800 * sc);
        int H = (int)Math.Round(488 * sc);

        try
        {
            WndProcDelegate proc = (hwnd, msg, wp, lp) =>
            {
                switch (msg)
                {
                    case WM_CREATE:
                    {
                        DragAcceptFiles(hwnd, true);
                        int cornerPref = 2; // DWMWCP_ROUND (Windows 11 native 16px rounded shadow window)
                        DwmSetWindowAttribute(hwnd, 33, ref cornerPref, sizeof(int));
                        if (isDark)
                        {
                            int darkAttr = 1;
                            DwmSetWindowAttribute(hwnd, 20, ref darkAttr, sizeof(int));
                        }
                        SetTimer(hwnd, (IntPtr)1, 240, IntPtr.Zero);
                        return IntPtr.Zero;
                    }
                    case WM_TIMER:
                    {
                        animFrame = (animFrame + 1) % 3;
                        snap = ReadSnapshot();
                        switchOn = ReadOfficialSwitch();
                        if (guideTipUntil > 0 && Environment.TickCount64 > guideTipUntil) { showGuideTip = false; guideTipUntil = 0; }
                        if (bannerUntil > 0 && Environment.TickCount64 > bannerUntil) { bannerMsg = ""; bannerUntil = 0; }
                        InvalidateRect(hwnd, IntPtr.Zero, false);
                        return IntPtr.Zero;
                    }
                    case WM_DROPFILES:
                    {
                        uint cnt = DragQueryFileW(wp, 0xFFFFFFFFu, null, 0);
                        var dropped = new List<string>();
                        var sb = new StringBuilder(1024);
                        for (uint i = 0; i < cnt; i++)
                        {
                            sb.Clear();
                            if (DragQueryFileW(wp, i, sb, sb.Capacity) > 0)
                            {
                                string p = sb.ToString();
                                if (File.Exists(p) || Directory.Exists(p)) dropped.Add(p);
                            }
                        }
                        DragFinish(wp);
                        if (dropped.Count > 0)
                        {
                            Task.Run(() => SendPipeSync("SET|" + string.Join('|', dropped)));
                            bannerMsg = $"已准备发送 {dropped.Count} 项文件";
                            bannerUntil = Environment.TickCount64 + 2800;
                            InvalidateRect(hwnd, IntPtr.Zero, false);
                        }
                        return IntPtr.Zero;
                    }
                    case WM_NCHITTEST:
                    {
                        int sx = (short)(lp.ToInt64() & 0xFFFF);
                        int sy = (short)((lp.ToInt64() >> 16) & 0xFFFF);
                        var pt = new POINT { X = sx, Y = sy };
                        ScreenToClient(hwnd, ref pt);
                        if (pt.Y >= 0 && pt.Y <= (int)(44 * sc) &&
                            !PtInRect(rcClose, pt.X, pt.Y) && !PtInRect(rcMin, pt.X, pt.Y))
                        {
                            return (IntPtr)HTCAPTION;
                        }
                        return DefWindowProcW(hwnd, msg, wp, lp);
                    }
                    case WM_MOUSEMOVE:
                    {
                        int x = (short)(lp.ToInt64() & 0xFFFF);
                        int y = (short)((lp.ToInt64() >> 16) & 0xFFFF);
                        int hit = HitTest(x, y, rcClose, rcMin, rcStartBtn, rcGuide, rcRecvDir, rcRightZone, rcPeers, rcCancels, snap.Peers.Count);
                        if (hit != hoverHit)
                        {
                            hoverHit = hit;
                            InvalidateRect(hwnd, IntPtr.Zero, false);
                        }
                        return IntPtr.Zero;
                    }
                    case WM_LBUTTONUP:
                    {
                        int x = (short)(lp.ToInt64() & 0xFFFF);
                        int y = (short)((lp.ToInt64() >> 16) & 0xFFFF);
                        int hit = HitTest(x, y, rcClose, rcMin, rcStartBtn, rcGuide, rcRecvDir, rcRightZone, rcPeers, rcCancels, snap.Peers.Count);
                        if (hit == 1)
                        {
                            PostMessageW(hwnd, WM_CLOSE, IntPtr.Zero, IntPtr.Zero);
                        }
                        else if (hit == 2)
                        {
                            ShowWindow(hwnd, 6); // SW_MINIMIZE
                        }
                        else if (hit == 3)
                        {
                            switchOn = true;
                            WriteOfficialSwitch(true);
                            EnsureWorkerDaemonRunning();
                            Task.Run(() => SendPipeSync("SCAN"));
                            InvalidateRect(hwnd, IntPtr.Zero, false);
                        }
                        else if (hit == 4)
                        {
                            Task.Run(() => SendPipeSync("SCAN"));
                            showGuideTip = true;
                            guideTipUntil = Environment.TickCount64 + 6000;
                            InvalidateRect(hwnd, IntPtr.Zero, false);
                        }
                        else if (hit == 5)
                        {
                            string dir = !string.IsNullOrWhiteSpace(snap.RecvDir)
                                ? snap.RecvDir
                                : Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.MyDocuments), "HwShare");
                            try
                            {
                                Directory.CreateDirectory(dir);
                                Process.Start(new ProcessStartInfo { FileName = dir, UseShellExecute = true });
                            }
                            catch { }
                        }
                        else if (hit == 6)
                        {
                            var picked = PickFilesDialog(hwnd);
                            if (picked.Count > 0)
                            {
                                Task.Run(() => SendPipeSync("SET|" + string.Join('|', picked)));
                                InvalidateRect(hwnd, IntPtr.Zero, false);
                            }
                        }
                        else if (hit >= 200 && hit < 200 + snap.Peers.Count)
                        {
                            Task.Run(() => SendPipeSync("CANCEL_SEND"));
                        }
                        else if (hit >= 100 && hit < 100 + snap.Peers.Count)
                        {
                            var peer = snap.Peers[hit - 100];
                            if (snap.QueueCount <= 0)
                            {
                                var picked = PickFilesDialog(hwnd);
                                if (picked.Count > 0)
                                {
                                    string cmd = $"SEND_DIRECT|{peer.Host}|{peer.Port}|" + string.Join('|', picked);
                                    Task.Run(() => SendPipeSync(cmd));
                                }
                            }
                            else
                            {
                                Task.Run(() => SendPipeSync($"SEND|{peer.Host}|{peer.Port}"));
                            }
                        }
                        return IntPtr.Zero;
                    }
                    case WM_PAINT:
                    {
                        PaintOfficialLayout(hwnd, W, H, sc, isDark, bgRgb, assets, snap, switchOn, animFrame, hoverHit,
                            showGuideTip, bannerMsg,
                            ref rcClose, ref rcMin, ref rcStartBtn, ref rcGuide, ref rcRecvDir, ref rcRightZone, rcPeers, rcCancels);
                        return IntPtr.Zero;
                    }
                    case WM_KEYDOWN:
                    {
                        if (wp.ToInt32() == 0x1B) PostMessageW(hwnd, WM_CLOSE, IntPtr.Zero, IntPtr.Zero);
                        return IntPtr.Zero;
                    }
                    case WM_DESTROY:
                    {
                        KillTimer(hwnd, (IntPtr)1);
                        PostQuitMessage(0);
                        return IntPtr.Zero;
                    }
                }
                return DefWindowProcW(hwnd, msg, wp, lp);
            };

            var wc = new WNDCLASSEXW
            {
                cbSize = (uint)Marshal.SizeOf<WNDCLASSEXW>(),
                style = 0x0003,
                lpfnWndProc = Marshal.GetFunctionPointerForDelegate(proc),
                hInstance = GetModuleHandleW(null),
                hCursor = LoadCursorW(IntPtr.Zero, (IntPtr)32512),
                lpszClassName = WndClassName
            };
            RegisterClassExW(ref wc);

            RECT wa = default;
            SystemParametersInfoW(0x0030, 0, ref wa, 0);
            int x0 = wa.Left + (wa.Right - wa.Left - W) / 2;
            int y0 = wa.Top + (wa.Bottom - wa.Top - H) / 2;

            IntPtr hwnd = CreateWindowExW(
                0x00000010, // WS_EX_ACCEPTFILES
                WndClassName,
                "华为分享",
                0x80000000u | 0x10000000u,
                x0, y0, W, H,
                IntPtr.Zero, IntPtr.Zero, wc.hInstance, IntPtr.Zero);

            if (hwnd == IntPtr.Zero) return 1;
            ShowWindow(hwnd, 5);
            SetForegroundWindow(hwnd);

            while (GetMessageW(out MSG m, IntPtr.Zero, 0, 0) > 0)
            {
                TranslateMessage(ref m);
                DispatchMessageW(ref m);
            }
            GC.KeepAlive(proc);
            return 0;
        }
        finally
        {
            UnregisterClassW(WndClassName, GetModuleHandleW(null));
            GdiplusShutdown(gdipToken);
        }
    }

    private static int HitTest(int x, int y, RECT rcClose, RECT rcMin, RECT rcStartBtn, RECT rcGuide,
        RECT rcRecvDir, RECT rcRightZone, RECT[] rcPeers, RECT[] rcCancels, int peerCount)
    {
        if (PtInRect(rcClose, x, y)) return 1;
        if (PtInRect(rcMin, x, y)) return 2;
        if (PtInRect(rcStartBtn, x, y)) return 3;
        if (PtInRect(rcGuide, x, y)) return 4;
        if (PtInRect(rcRecvDir, x, y)) return 5;
        for (int i = 0; i < Math.Min(peerCount, rcCancels.Length); i++)
        {
            if (PtInRect(rcCancels[i], x, y)) return 200 + i;
        }
        for (int i = 0; i < Math.Min(peerCount, rcPeers.Length); i++)
        {
            if (PtInRect(rcPeers[i], x, y)) return 100 + i;
        }
        if (PtInRect(rcRightZone, x, y)) return 6;
        return 0;
    }

    private static bool PtInRect(RECT r, int x, int y) =>
        r.Right > r.Left && r.Bottom > r.Top && x >= r.Left && x <= r.Right && y >= r.Top && y <= r.Bottom;

    private static void PaintOfficialLayout(
        IntPtr hwnd, int W, int H, float sc, bool isDark, uint bgRgb, AssetCache assets,
        UiSnapshot snap, bool switchOn, int animFrame, int hoverHit, bool showGuideTip, string bannerMsg,
        ref RECT rcClose, ref RECT rcMin, ref RECT rcStartBtn, ref RECT rcGuide, ref RECT rcRecvDir, ref RECT rcRightZone,
        RECT[] rcPeers, RECT[] rcCancels)
    {
        IntPtr hdc = BeginPaint(hwnd, out PAINTSTRUCT ps);
        IntPtr memDc = CreateCompatibleDC(hdc);
        IntPtr bmp = CreateCompatibleBitmap(hdc, W, H);
        IntPtr oldBmp = SelectObject(memDc, bmp);

        // Collect crisp native Win32 GDI ClearType text commands to render after GDI+ finishes
        var textCmds = new List<(string Text, string Family, float Px, bool Bold, uint Argb, float X, float Y, float W, float H, uint Flags)>();
        void QueueText(string text, string family, float px, bool bold, uint argb, float x, float y, float w, float h, bool center, bool vcenter = false)
        {
            if (string.IsNullOrEmpty(text)) return;
            uint fl = 0x00000010u | 0x00008000u; // DT_WORDBREAK | DT_END_ELLIPSIS
            if (center) fl |= 0x00000001u; // DT_CENTER
            if (vcenter) fl |= 0x00000004u | 0x00000020u; // DT_VCENTER | DT_SINGLELINE
            textCmds.Add((text, family, px, bold, argb, x, y, w, h, fl));
        }

        try
        {
            if (GdipCreateFromHDC(memDc, out IntPtr g) == 0 && g != IntPtr.Zero)
            {
                try
                {
                    GdipSetSmoothingMode(g, 4);
                    GdipSetTextRenderingHint(g, 5);
                    GdipSetInterpolationMode(g, 7); // HighQualityBicubic

                    // Exact official palette from sharerightsendmainpage.xml / sharerightstart.xml
                    uint cBg        = isDark ? (0xFF000000u | bgRgb) : 0xFFFFFFFFu;
                    uint cBorder    = isDark ? 0xFF434C5Bu : 0xFFE5E7EBu;
                    uint cTitleText = isDark ? 0xFFB4BDCAu : 0xFF666666u;
                    uint cText      = isDark ? 0xFFEAEEF4u : 0xFF191919u;
                    uint cSub       = isDark ? 0xFFB4BDCAu : 0xFF666666u;
                    uint cLink      = isDark ? 0xFF9BC3FFu : 0xFF0A59F7u;
                    uint cLinkHv    = isDark ? 0xFFC1DCFFu : 0xFF256EF9u;
                    uint cAccent    = 0xFF0A59F7u;
                    uint cAccentHv  = 0xFF256EF9u;
                    uint cCardHover = isDark ? 0xFF333B48u : 0xFFF2F5FAu;
                    uint cCardSel   = isDark ? 0x280A59F7u : 0x140A59F7u;
                    uint cDivider   = isDark ? 0x26FFFFFFu : 0x19000000u;

                    FillRectColor(g, cBg, 0, 0, W, H);
                    DrawBorder(g, cBorder, 0, 0, W - 1, H - 1);

                    // ---- 1. Title bar (height=40, exact sharerightsendmainpage.xml: x=12, logo=32x32, font=9=12px) ----
                    IntPtr titleLogo = isDark
                        ? assets.Get(@"drawable\HwPcModAppearance\Expanded\7AC9B9025CF5B6C1-glyph.png")
                        : IntPtr.Zero;
                    bool logoAlreadyDarkReady = titleLogo != IntPtr.Zero;
                    if (titleLogo == IntPtr.Zero) titleLogo = assets.Get(@"drawable\simpleshare\rightsend\ic_hwshare_title_32@1.5x.png");
                    if (titleLogo == IntPtr.Zero) titleLogo = assets.Get(@"drawable\simpleshare\icon_huaweishare.png");
                    if (titleLogo != IntPtr.Zero)
                    {
                        if (isDark && !logoAlreadyDarkReady)
                            DrawTintedImage(g, titleLogo, 12 * sc, 4 * sc, 32 * sc, 32 * sc, 0.90f, 0.93f, 0.97f);
                        else
                            GdipDrawImageRect(g, titleLogo, 12 * sc, 4 * sc, 32 * sc, 32 * sc);
                    }
                    QueueText("华为分享", "Microsoft YaHei", 12f * sc, false, cTitleText, 46 * sc, 0, 160 * sc, 40 * sc, false, true);

                    // Minimize (48x32) & Close (48x32) top-right using official glyphs
                    int btnW = (int)(48 * sc), btnH = (int)(32 * sc);
                    rcClose = new RECT { Left = W - btnW, Top = 0, Right = W, Bottom = btnH };
                    rcMin   = new RECT { Left = W - btnW * 2, Top = 0, Right = W - btnW, Bottom = btnH };

                    IntPtr minImg = isDark
                        ? assets.Get(hoverHit == 2 ? @"drawable\HwPcModAppearance\Expanded\480B366393B33177-glyph-hot.png" : @"drawable\HwPcModAppearance\Expanded\7EFAB21227633852-glyph.png")
                        : assets.Get(hoverHit == 2 ? @"drawable\simpleshare\rightsend\ic_min_hover.png" : @"drawable\simpleshare\rightsend\ic_min_normal.png");
                    if (minImg != IntPtr.Zero)
                    {
                        GdipDrawImageRect(g, minImg, rcMin.Left, rcMin.Top, btnW, btnH);
                    }
                    else
                    {
                        if (hoverHit == 2) FillRectColor(g, isDark ? 0xFF3A4250u : 0xFFECEFF4u, rcMin.Left, rcMin.Top, btnW, btnH);
                        QueueText("—", "Microsoft YaHei", 11f * sc, false, cTitleText, rcMin.Left, 0, btnW, btnH, true, true);
                    }

                    IntPtr closeImg = hoverHit == 1
                        ? assets.Get(@"drawable\simpleshare\rightsend\ic_close_round_16_blank1_hover.png")
                        : (isDark ? assets.Get(@"drawable\HwPcModAppearance\Expanded\6293F3DE1223B7C6-glyph.png") : assets.Get(@"drawable\simpleshare\rightsend\ic_close_round_16_blank1_normal.png"));
                    if (closeImg != IntPtr.Zero)
                    {
                        GdipDrawImageRect(g, closeImg, rcClose.Left, rcClose.Top, btnW, btnH);
                    }
                    else
                    {
                        if (hoverHit == 1) FillRectColor(g, 0xFFE81123u, rcClose.Left, rcClose.Top, btnW, btnH);
                        QueueText("×", "Microsoft YaHei", 15f * sc, false, hoverHit == 1 ? 0xFFFFFFFFu : cTitleText, rcClose.Left, 0, btnW, btnH, true, true);
                    }

                    // Reset dynamic hit rects
                    rcStartBtn = default;
                    rcRightZone = default;
                    for (int i = 0; i < rcPeers.Length; i++) { rcPeers[i] = default; rcCancels[i] = default; }

                    // ---- 2. Main Content Area (y=40..409, height=369) ----
                    if (!switchOn)
                    {
                        // State 0: exact sharerightstart.xml (Switch OFF)
                        float cy = 114 * sc;
                        IntPtr offImg = assets.Get(@"drawable\hwshare\img_hwshare_off_64@1.5x.png");
                        if (offImg != IntPtr.Zero)
                            GdipDrawImageRect(g, offImg, (W - 64 * sc) / 2f, cy, 64 * sc, 64 * sc);
                        else
                            FillRoundRect(g, isDark ? 0xFF3E4654u : 0xFFE2E8F0u, (W - 64 * sc) / 2f, cy, 64 * sc, 64 * sc, 32 * sc);

                        // font="1" (Microsoft YaHei 14px Bold)
                        QueueText(snap.PcName, "Microsoft YaHei", 14f * sc, true, cText, 0, cy + 76 * sc, W, 22 * sc, true, true);
                        // font="106" (Microsoft YaHei 14px Regular)
                        QueueText("开启华为分享后，附近开启了华为分享的设备可发现本机并发送文件。", "Microsoft YaHei", 14f * sc, false, cSub,
                            68 * sc, cy + 108 * sc, W - 136 * sc, 44 * sc, true, false);

                        // Official 200x40 blue button PNG (drawable\phonebrief\button_blue_200_normal.png)
                        int sW = (int)(200 * sc), sH = (int)(40 * sc);
                        int sX = (W - sW) / 2, sY = (int)(cy + 164 * sc);
                        rcStartBtn = new RECT { Left = sX, Top = sY, Right = sX + sW, Bottom = sY + sH };
                        IntPtr btnImg = assets.Get(hoverHit == 3
                            ? @"drawable\phonebrief\button_blue_200_hover.png"
                            : @"drawable\phonebrief\button_blue_200_normal.png");
                        if (btnImg != IntPtr.Zero)
                            GdipDrawImageRect(g, btnImg, sX, sY, sW, sH);
                        else
                            FillRoundRect(g, hoverHit == 3 ? cAccentHv : cAccent, sX, sY, sW, sH, 20 * sc);
                        // font="4" (Microsoft YaHei 16px Regular)
                        QueueText("开启华为分享", "Microsoft YaHei", 16f * sc, false, 0xFFFFFFFFu, sX, sY, sW, sH, true, true);
                    }
                    else if (snap.Peers.Count == 0)
                    {
                        // State 1: exact sharerightloading.xml (Searching nearby devices with official 3-frame radar animation)
                        float cy = 114 * sc;
                        float pulseR = (38 + animFrame * 12) * sc;
                        DrawCircleOutline(g, isDark ? 0x339BC3FFu : 0x280A59F7u, W / 2f, cy + 32 * sc, pulseR, 1.5f * sc);
                        IntPtr findImg = assets.Get($@"drawable\hwshare\finding\img_hwshare_on_64_{animFrame}.png");
                        if (findImg == IntPtr.Zero) findImg = assets.Get(@"drawable\hwshare\ic_hwshare_on_notice_40_hover@1.5x.png");
                        if (findImg != IntPtr.Zero)
                            GdipDrawImageRect(g, findImg, (W - 64 * sc) / 2f, cy, 64 * sc, 64 * sc);

                        QueueText("正在搜索附近设备...", "Microsoft YaHei", 14f * sc, true, cText, 0, cy + 76 * sc, W, 22 * sc, true, true);
                        string desc = snap.QueueCount > 0
                            ? $"已选择：{snap.QueueNames}（{snap.QueueSize}）\n请确保手机/平板已开启华为分享，且与本机连接同一网络"
                            : $"本机名称：{snap.PcName}（可拖放或点击下方选择文件发送）\n请确保手机/平板已开启华为分享，且与本机连接同一网络";
                        QueueText(desc, "Microsoft YaHei", 14f * sc, false, cSub, 68 * sc, cy + 108 * sc, W - 136 * sc, 48 * sc, true, false);

                        int pW = (int)(146 * sc), pH = (int)(34 * sc);
                        int pX = (W - pW) / 2, pY = (int)(cy + 174 * sc);
                        rcRightZone = new RECT { Left = pX, Top = pY, Right = pX + pW, Bottom = pY + pH };
                        FillRoundRect(g, hoverHit == 6 ? cCardHover : (isDark ? 0xFF323946u : 0xFFF1F5F9u), pX, pY, pW, pH, 17 * sc);
                        QueueText(snap.QueueCount > 0 ? "更换待发文件" : "选择要发送的文件", "Microsoft YaHei", 13f * sc, false, cLink, pX, pY, pW, pH, true, true);
                    }
                    else
                    {
                        // State 2: exact sharerightdevicefind.xml (2-column official layout)
                        int listX = (int)(48 * sc), listY = (int)(76 * sc);
                        int itemW = (int)(432 * sc), itemH = (int)(72 * sc), itemGap = (int)(8 * sc);

                        for (int i = 0; i < Math.Min(snap.Peers.Count, 4); i++)
                        {
                            var peer = snap.Peers[i];
                            int iy = listY + i * (itemH + itemGap);
                            rcPeers[i] = new RECT { Left = listX, Top = iy, Right = listX + itemW, Bottom = iy + itemH };

                            bool isHv = (hoverHit == 100 + i || hoverHit == 200 + i);
                            bool isThisPeerBusy = snap.XferActive && peer.Host == snap.XferPeerIp;
                            bool isThisPeerDone = !snap.XferActive && snap.XferState == "done" && peer.Host == snap.XferPeerIp;

                            if (isThisPeerBusy)
                            {
                                FillRoundRect(g, cCardSel, listX, iy, itemW, itemH, 16 * sc);
                                DrawRoundBorder(g, cAccent, listX, iy, itemW, itemH, 16 * sc);
                            }
                            else if (isHv)
                            {
                                FillRoundRect(g, cCardHover, listX, iy, itemW, itemH, 16 * sc);
                                DrawRoundBorder(g, cBorder, listX, iy, itemW, itemH, 16 * sc);
                            }
                            else
                            {
                                DrawRoundBorder(g, isDark ? 0xFF39414Fu : 0xFFEBEFF5u, listX, iy, itemW, itemH, 16 * sc);
                            }

                            float avX = listX + 16 * sc, avY = iy + 12 * sc, avSz = 48 * sc;
                            string devIconRel = peer.Kind.Contains("pad", StringComparison.OrdinalIgnoreCase)
                                ? @"drawable\hwshare\ic_device_pad_48_color@1.5x.png"
                                : (peer.Kind.Contains("pc", StringComparison.OrdinalIgnoreCase)
                                    ? @"drawable\hwshare\ic_device_pc_48_color@1.5x.png"
                                    : @"drawable\hwshare\ic_device_phone_48_color@1.5x.png");
                            IntPtr avImg = assets.Get(devIconRel);
                            if (avImg != IntPtr.Zero)
                                GdipDrawImageRect(g, avImg, avX, avY, avSz, avSz);
                            else
                                FillRoundRect(g, isDark ? 0xFF1F3A68u : 0xFFE6F0FFu, avX, avY, avSz, avSz, avSz / 2f);

                            if (isThisPeerBusy)
                            {
                                float ringX = listX + 12 * sc, ringY = iy + 8 * sc, ringSz = 56 * sc;
                                DrawProgressArc(g, isDark ? 0xFF3A4454u : 0xFFE2E8F0u, ringX, ringY, ringSz, 3.5f * sc, 0f, 360f);
                                float sweep = Math.Max(18f, 360f * Math.Clamp(snap.XferPct, 0, 100) / 100f);
                                DrawProgressArc(g, cAccent, ringX, ringY, ringSz, 3.5f * sc, -90f, sweep);
                            }
                            else if (isThisPeerDone)
                            {
                                IntPtr okImg = assets.Get(@"drawable\hwshare\ic_succeed_48@1.5x.png");
                                if (okImg != IntPtr.Zero)
                                    GdipDrawImageRect(g, okImg, listX + 12 * sc, iy + 8 * sc, 56 * sc, 56 * sc);
                            }

                            float textX = listX + 88 * sc;
                            if (isThisPeerBusy || isThisPeerDone)
                            {
                                QueueText(peer.Name, "Microsoft YaHei", 14f * sc, true, cText, textX, iy + 14 * sc, 240 * sc, 22 * sc, false, true);
                                string stLine = isThisPeerBusy
                                    ? (snap.XferMbps > 0.05 ? $"{snap.XferText}  {snap.XferMbps:F1} MB/s" : snap.XferText)
                                    : "发送成功";
                                QueueText(stLine, "Microsoft YaHei", 13f * sc, false, isThisPeerDone ? 0xFF16A34Au : cLink, textX, iy + 39 * sc, 232 * sc, 20 * sc, false, true);

                                if (isThisPeerBusy)
                                {
                                    int cSz = (int)(24 * sc);
                                    int cX = listX + (int)(336 * sc), cY = iy + (int)(38 * sc);
                                    rcCancels[i] = new RECT { Left = cX, Top = cY, Right = cX + cSz, Bottom = cY + cSz };
                                    IntPtr cImg = assets.Get(hoverHit == 200 + i
                                        ? @"drawable\hwshare\ic_cancel_pressed@1.5x.png"
                                        : @"drawable\hwshare\ic_cancel_normal@1.5x.png");
                                    if (cImg != IntPtr.Zero) GdipDrawImageRect(g, cImg, cX, cY, cSz, cSz);
                                    else QueueText("×", "Microsoft YaHei", 14f * sc, false, cSub, cX, cY, cSz, cSz, true, true);
                                }
                            }
                            else
                            {
                                QueueText(peer.Name, "Microsoft YaHei", 14f * sc, true, cText, textX, iy, 250 * sc, itemH, false, true);
                            }

                            // Hover 48x48 right-side file thumbnail preview
                            if (isHv && snap.QueueCount > 0)
                            {
                                IntPtr thumb = assets.GetFilePreview(snap.QueueFirstPath, snap.QueueCount);
                                if (thumb != IntPtr.Zero)
                                    GdipDrawImageRect(g, thumb, listX + 368 * sc, iy + 12 * sc, 48 * sc, 48 * sc);
                            }
                        }

                        FillRectColor(g, cDivider, 504 * sc, 136 * sc, 1f, 192 * sc);

                        int rx = (int)(529 * sc), ry = (int)(76 * sc), rw = (int)(223 * sc), rh = (int)(312 * sc);
                        rcRightZone = new RECT { Left = rx, Top = ry, Right = rx + rw, Bottom = ry + rh };

                        if (snap.QueueCount > 0)
                        {
                            IntPtr preview = assets.GetFilePreview(snap.QueueFirstPath, snap.QueueCount);
                            float px = rx + (rw - 160 * sc) / 2f;
                            float py = ry + 38 * sc;
                            if (hoverHit == 6)
                                FillRoundRect(g, cCardHover, px - 8 * sc, py - 8 * sc, 176 * sc, 176 * sc, 16 * sc);
                            if (preview != IntPtr.Zero)
                                GdipDrawImageRect(g, preview, px, py, 160 * sc, 160 * sc);
                            else
                                FillRoundRect(g, isDark ? 0xFF363E4Cu : 0xFFEEF2F6u, px, py, 160 * sc, 160 * sc, 14 * sc);

                            QueueText(snap.QueueNames, "Microsoft YaHei", 14f * sc, false, cText, rx, py + 172 * sc, rw, 22 * sc, true, true);
                            QueueText($"{snap.QueueCount} 个文件   {snap.QueueSize}", "Microsoft YaHei", 13f * sc, false, cSub, rx, py + 198 * sc, rw, 20 * sc, true, true);
                            QueueText("点击更换或拖入新文件", "Microsoft YaHei", 12f * sc, false, hoverHit == 6 ? cLinkHv : cLink, rx, py + 224 * sc, rw, 18 * sc, true, true);
                        }
                        else
                        {
                            float ix = rx + (rw - 64 * sc) / 2f;
                            float iy = ry + 96 * sc;
                            IntPtr onImg = assets.Get(@"drawable\hwshare\ic_hwshare_on_notice_40_hover@1.5x.png");
                            if (onImg != IntPtr.Zero)
                                GdipDrawImageRect(g, onImg, ix, iy, 64 * sc, 64 * sc);
                            QueueText(snap.PcName, "Microsoft YaHei", 14f * sc, true, cText, rx, iy + 78 * sc, rw, 24 * sc, true, true);
                            QueueText("拖入文件或点击此处选择", "Microsoft YaHei", 13f * sc, false, hoverHit == 6 ? cLinkHv : cLink, rx, iy + 108 * sc, rw, 20 * sc, true, true);
                        }
                    }

                    string tipText = !string.IsNullOrEmpty(bannerMsg)
                        ? bannerMsg
                        : (showGuideTip ? "提示：请确认手机/平板已开启华为分享，且与本机连在同一 Wi-Fi 或路由器（校园网若开启 AP 隔离建议改用手机热点）" : "");
                    if (!string.IsNullOrEmpty(tipText))
                    {
                        FillRoundRect(g, isDark ? 0xFF323946u : 0xFFF0F5FFu, 48 * sc, 386 * sc, W - 96 * sc, 26 * sc, 8 * sc);
                        QueueText(tipText, "Microsoft YaHei", 12f * sc, false, cLink, 58 * sc, 386 * sc, W - 116 * sc, 26 * sc, true, true);
                    }

                    // ---- 3. Bottom Bar (exact sharerightsendmainpage.xml: y=419, height=21, font="11"=14px + official arrow PNG) ----
                    int ftY = (int)(419 * sc), ftH = (int)(22 * sc);
                    rcGuide = new RECT { Left = (int)(48 * sc), Top = ftY, Right = (int)(168 * sc), Bottom = ftY + ftH };
                    QueueText("找不到接收方？", "Microsoft YaHei", 14f * sc, false,
                        hoverHit == 4 ? cLinkHv : cLink, 48 * sc, ftY, 120 * sc, ftH, false, true);

                    rcRecvDir = new RECT { Left = W - (int)(170 * sc), Top = ftY, Right = W - (int)(48 * sc), Bottom = ftY + ftH };
                    QueueText("查看接收的文件", "Microsoft YaHei", 14f * sc, false,
                        hoverHit == 5 ? cLinkHv : cLink, W - 168 * sc, ftY, 102 * sc, ftH, false, true);
                    IntPtr arrowImg = assets.Get(@"drawable\phonebrief\ic_blue_next@2x.png");
                    if (arrowImg != IntPtr.Zero)
                        GdipDrawImageRect(g, arrowImg, W - 66 * sc, ftY + 2 * sc, 18 * sc, 18 * sc);
                    else
                        QueueText(">", "Microsoft YaHei", 14f * sc, false, hoverHit == 5 ? cLinkHv : cLink, W - 64 * sc, ftY, 16 * sc, ftH, true, true);
                }
                finally { GdipDeleteGraphics(g); }
            }

            // Pass 2: Render all text via native Win32 GDI ClearType (100% identical to official DuiLib HwShareUI!)
            SetBkMode(memDc, 1); // TRANSPARENT
            foreach (var tc in textCmds)
            {
                DrawTextGdi(memDc, tc.Text, tc.Family, tc.Px, tc.Bold, tc.Argb, tc.X, tc.Y, tc.W, tc.H, tc.Flags);
            }

            BitBlt(hdc, 0, 0, W, H, memDc, 0, 0, 0x00CC0020u);
        }
        finally
        {
            SelectObject(memDc, oldBmp);
            DeleteObject(bmp);
            DeleteDC(memDc);
            EndPaint(hwnd, ref ps);
        }
    }

    private static List<string> PickFilesDialog(IntPtr owner)
    {
        var list = new List<string>();
        const int maxChars = 65536;
        IntPtr fileBuf = Marshal.AllocHGlobal(maxChars * 2);
        try
        {
            Marshal.WriteInt16(fileBuf, 0);
            var ofn = new OPENFILENAMEW
            {
                lStructSize = Marshal.SizeOf<OPENFILENAMEW>(),
                hwndOwner = owner,
                lpstrFilter = "所有文件 (*.*)\0*.*\0\0",
                lpstrFile = fileBuf,
                nMaxFile = maxChars,
                lpstrTitle = "选择要发送的文件",
                Flags = 0x00080000 | 0x00000200 | 0x00001000 | 0x00000008
            };
            if (GetOpenFileNameW(ref ofn))
            {
                var parts = new List<string>();
                int off = 0;
                while (off < maxChars)
                {
                    string s = Marshal.PtrToStringUni(IntPtr.Add(fileBuf, off * 2)) ?? "";
                    if (s.Length == 0) break;
                    parts.Add(s);
                    off += s.Length + 1;
                }
                if (parts.Count == 1) list.Add(parts[0]);
                else if (parts.Count > 1)
                {
                    for (int i = 1; i < parts.Count; i++) list.Add(Path.Combine(parts[0], parts[i]));
                }
            }
        }
        catch { }
        finally { Marshal.FreeHGlobal(fileBuf); }
        return list;
    }

    // ---- GDI+ & Win32 helpers ----
    private static void FillRectColor(IntPtr g, uint argb, float x, float y, float w, float h)
    {
        if (GdipCreateSolidFill(argb, out IntPtr b) == 0 && b != IntPtr.Zero)
        {
            GdipFillRectangle(g, b, x, y, w, h);
            GdipDeleteBrush(b);
        }
    }

    private static void DrawBorder(IntPtr g, uint argb, float x, float y, float w, float h)
    {
        if (GdipCreatePen1(argb, 1f, 2, out IntPtr p) == 0 && p != IntPtr.Zero)
        {
            GdipDrawRectangle(g, p, x, y, w, h);
            GdipDeletePen(p);
        }
    }

    private static void DrawCircleOutline(IntPtr g, uint argb, float cx, float cy, float r, float width)
    {
        if (GdipCreatePen1(argb, width, 2, out IntPtr p) == 0 && p != IntPtr.Zero)
        {
            GdipDrawEllipse(g, p, cx - r, cy - r, r * 2f, r * 2f);
            GdipDeletePen(p);
        }
    }

    private static void DrawProgressArc(IntPtr g, uint argb, float x, float y, float size, float strokeW, float startAngle, float sweepAngle)
    {
        if (GdipCreatePen1(argb, strokeW, 2, out IntPtr p) == 0 && p != IntPtr.Zero)
        {
            GdipDrawArc(g, p, x, y, size, size, startAngle, sweepAngle);
            GdipDeletePen(p);
        }
    }

    private static IntPtr CreateRoundPath(float x, float y, float w, float h, float r)
    {
        if (GdipCreatePath(0, out IntPtr path) != 0 || path == IntPtr.Zero) return IntPtr.Zero;
        float d = Math.Min(r * 2f, Math.Min(w, h));
        if (d < 1f) d = 1f;
        GdipAddPathArc(path, x, y, d, d, 180f, 90f);
        GdipAddPathArc(path, x + w - d, y, d, d, 270f, 90f);
        GdipAddPathArc(path, x + w - d, y + h - d, d, d, 0f, 90f);
        GdipAddPathArc(path, x, y + h - d, d, d, 90f, 90f);
        GdipClosePathFigure(path);
        return path;
    }

    private static void FillRoundRect(IntPtr g, uint argb, float x, float y, float w, float h, float r)
    {
        IntPtr path = CreateRoundPath(x, y, w, h, r);
        if (path == IntPtr.Zero) return;
        try
        {
            if (GdipCreateSolidFill(argb, out IntPtr b) == 0 && b != IntPtr.Zero)
            {
                GdipFillPath(g, b, path);
                GdipDeleteBrush(b);
            }
        }
        finally { GdipDeletePath(path); }
    }

    private static void DrawRoundBorder(IntPtr g, uint argb, float x, float y, float w, float h, float r)
    {
        IntPtr path = CreateRoundPath(x, y, w, h, r);
        if (path == IntPtr.Zero) return;
        try
        {
            if (GdipCreatePen1(argb, 1f, 2, out IntPtr p) == 0 && p != IntPtr.Zero)
            {
                GdipDrawPath(g, p, path);
                GdipDeletePen(p);
            }
        }
        finally { GdipDeletePath(path); }
    }

    private static void DrawTextGdi(IntPtr hdc, string text, string family, float sizePx, bool bold, uint argb,
        float x, float y, float w, float h, uint flags)
    {
        if (string.IsNullOrEmpty(text)) return;
        int height = -(int)Math.Round(sizePx);
        IntPtr hFont = CreateFontW(height, 0, 0, 0, bold ? 700 : 400, 0, 0, 0, 1, 0, 0, 5, 0, family);
        if (hFont == IntPtr.Zero) return;
        IntPtr oldFont = SelectObject(hdc, hFont);
        try
        {
            uint r = (argb >> 16) & 0xFFu;
            uint gr = (argb >> 8) & 0xFFu;
            uint b = argb & 0xFFu;
            SetTextColor(hdc, (b << 16) | (gr << 8) | r);
            var rc = new RECT { Left = (int)Math.Round(x), Top = (int)Math.Round(y), Right = (int)Math.Round(x + w), Bottom = (int)Math.Round(y + h) };
            DrawTextW(hdc, text, -1, ref rc, flags);
        }
        finally
        {
            SelectObject(hdc, oldFont);
            DeleteObject(hFont);
        }
    }

    [DllImport("gdi32.dll", CharSet = CharSet.Unicode)]
    private static extern IntPtr CreateFontW(int cHeight, int cWidth, int cEscapement, int cOrientation, int cWeight,
        uint bItalic, uint bUnderline, uint bStrikeOut, uint iCharSet, uint iOutPrecision, uint iClipPrecision,
        uint iQuality, uint iPitchAndFamily, string pszFaceName);
    [DllImport("gdi32.dll")] private static extern int SetBkMode(IntPtr hdc, int mode);
    [DllImport("gdi32.dll")] private static extern uint SetTextColor(IntPtr hdc, uint color);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int DrawTextW(IntPtr hdc, string text, int count, ref RECT rect, uint format);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern bool SendNotifyMessageW(IntPtr hWnd, uint msg, IntPtr wp, string lp);

    private static void DrawText(IntPtr g, string text, string family, float sizePx, bool bold, uint argb,
        float x, float y, float w, float h, bool center)
    {
        if (string.IsNullOrEmpty(text)) return;
        if (GdipCreateFontFamilyFromName(family, IntPtr.Zero, out IntPtr fam) != 0 || fam == IntPtr.Zero) return;
        try
        {
            if (GdipCreateFont(fam, sizePx, bold ? 1 : 0, 2, out IntPtr font) != 0 || font == IntPtr.Zero) return;
            try
            {
                if (GdipCreateSolidFill(argb, out IntPtr brush) != 0 || brush == IntPtr.Zero) return;
                try
                {
                    GdipCreateStringFormat(0, 0, out IntPtr fmt);
                    try
                    {
                        if (fmt != IntPtr.Zero)
                        {
                            GdipSetStringFormatAlign(fmt, center ? 1 : 0);
                            GdipSetStringFormatTrimming(fmt, 3);
                        }
                        var rect = new RectF { X = x, Y = y, Width = w, Height = h };
                        GdipDrawString(g, text, text.Length, font, ref rect, fmt, brush);
                    }
                    finally { if (fmt != IntPtr.Zero) GdipDeleteStringFormat(fmt); }
                }
                finally { GdipDeleteBrush(brush); }
            }
            finally { GdipDeleteFont(font); }
        }
        finally { GdipDeleteFontFamily(fam); }
    }

    private static int GetSystemDpi()
    {
        try { return (int)GetDpiForSystem(); }
        catch { return 96; }
    }

    private const uint WM_CREATE = 0x0001;
    private const uint WM_DESTROY = 0x0002;
    private const uint WM_PAINT = 0x000F;
    private const uint WM_CLOSE = 0x0010;
    private const uint WM_NCHITTEST = 0x0084;
    private const uint WM_KEYDOWN = 0x0100;
    private const uint WM_TIMER = 0x0113;
    private const uint WM_MOUSEMOVE = 0x0200;
    private const uint WM_LBUTTONUP = 0x0202;
    private const uint WM_DROPFILES = 0x0233;
    private const int HTCAPTION = 2;
    private const int SW_RESTORE = 9;

    private delegate IntPtr WndProcDelegate(IntPtr hwnd, uint msg, IntPtr wParam, IntPtr lParam);

    [StructLayout(LayoutKind.Sequential)] private struct POINT { public int X, Y; }
    [StructLayout(LayoutKind.Sequential)] private struct RECT { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)] private struct RectF { public float X, Y, Width, Height; }
    [StructLayout(LayoutKind.Sequential)] private struct MSG { public IntPtr hwnd; public uint message; public IntPtr wParam, lParam; public uint time; public POINT pt; }
    [StructLayout(LayoutKind.Sequential)] private struct PAINTSTRUCT { public IntPtr hdc; public bool fErase; public RECT rcPaint; public bool fRestore, fIncUpdate; [MarshalAs(UnmanagedType.ByValArray, SizeConst = 32)] public byte[] rgbReserved; }
    [StructLayout(LayoutKind.Sequential)] private struct GdiplusStartupInput { public uint GdiplusVersion; public IntPtr DebugEventCallback; public int SuppressBackgroundThread; public int SuppressExternalCodecs; }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct WNDCLASSEXW
    {
        public uint cbSize, style;
        public IntPtr lpfnWndProc;
        public int cbClsExtra, cbWndExtra;
        public IntPtr hInstance, hIcon, hCursor, hbrBackground;
        public string? lpszMenuName;
        public string lpszClassName;
        public IntPtr hIconSm;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct OPENFILENAMEW
    {
        public int lStructSize;
        public IntPtr hwndOwner, hInstance;
        public string? lpstrFilter;
        public IntPtr lpstrCustomFilter;
        public int nMaxCustFilter, nFilterIndex;
        public IntPtr lpstrFile;
        public int nMaxFile;
        public IntPtr lpstrFileTitle;
        public int nMaxFileTitle;
        public string? lpstrInitialDir, lpstrTitle;
        public int Flags;
        public short nFileOffset, nFileExtension;
        public string? lpstrDefExt;
        public IntPtr lCustData, lpfnHook;
        public string? lpTemplateName;
        public IntPtr pvReserved;
        public int dwReserved, FlagsEx;
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] private static extern IntPtr GetModuleHandleW(string? lpModuleName);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern ushort RegisterClassExW(ref WNDCLASSEXW lpwcx);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern bool UnregisterClassW(string lpClassName, IntPtr hInstance);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern IntPtr CreateWindowExW(uint exStyle, string cls, string title, uint style, int x, int y, int w, int h, IntPtr parent, IntPtr menu, IntPtr inst, IntPtr param);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern IntPtr FindWindowW(string? cls, string? title);
    [DllImport("user32.dll")] private static extern bool ShowWindow(IntPtr hwnd, int nCmdShow);
    [DllImport("user32.dll")] private static extern bool SetForegroundWindow(IntPtr hwnd);
    [DllImport("user32.dll")] private static extern IntPtr DefWindowProcW(IntPtr hwnd, uint msg, IntPtr wp, IntPtr lp);
    [DllImport("user32.dll")] private static extern int GetMessageW(out MSG msg, IntPtr hwnd, uint min, uint max);
    [DllImport("user32.dll")] private static extern bool TranslateMessage(ref MSG msg);
    [DllImport("user32.dll")] private static extern IntPtr DispatchMessageW(ref MSG msg);
    [DllImport("user32.dll")] private static extern void PostQuitMessage(int code);
    [DllImport("user32.dll")] private static extern bool PostMessageW(IntPtr hwnd, uint msg, IntPtr wp, IntPtr lp);
    [DllImport("user32.dll")] private static extern IntPtr SetTimer(IntPtr hwnd, IntPtr id, uint ms, IntPtr fn);
    [DllImport("user32.dll")] private static extern bool KillTimer(IntPtr hwnd, IntPtr id);
    [DllImport("user32.dll")] private static extern bool InvalidateRect(IntPtr hwnd, IntPtr rect, bool erase);
    [DllImport("user32.dll")] private static extern IntPtr BeginPaint(IntPtr hwnd, out PAINTSTRUCT ps);
    [DllImport("user32.dll")] private static extern bool EndPaint(IntPtr hwnd, ref PAINTSTRUCT ps);
    [DllImport("user32.dll")] private static extern bool ScreenToClient(IntPtr hwnd, ref POINT pt);
    [DllImport("user32.dll")] private static extern IntPtr LoadCursorW(IntPtr hInst, IntPtr name);
    [DllImport("user32.dll")] private static extern bool SystemParametersInfoW(uint action, uint param, ref RECT rect, uint winIni);
    [DllImport("user32.dll")] private static extern uint GetDpiForSystem();
    [DllImport("gdi32.dll")] private static extern IntPtr CreateCompatibleDC(IntPtr hdc);
    [DllImport("gdi32.dll")] private static extern bool DeleteDC(IntPtr hdc);
    [DllImport("gdi32.dll")] private static extern IntPtr CreateCompatibleBitmap(IntPtr hdc, int w, int h);
    [DllImport("gdi32.dll")] private static extern IntPtr SelectObject(IntPtr hdc, IntPtr obj);
    [DllImport("gdi32.dll")] private static extern bool DeleteObject(IntPtr obj);
    [DllImport("gdi32.dll")] private static extern bool BitBlt(IntPtr dst, int x, int y, int w, int h, IntPtr src, int sx, int sy, uint rop);
    [DllImport("shell32.dll")] private static extern void DragAcceptFiles(IntPtr hwnd, bool accept);
    [DllImport("shell32.dll", CharSet = CharSet.Unicode)] private static extern uint DragQueryFileW(IntPtr hDrop, uint iFile, StringBuilder? lpszFile, int cch);
    [DllImport("shell32.dll")] private static extern void DragFinish(IntPtr hDrop);
    [DllImport("dwmapi.dll")] private static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int val, int size);
    [DllImport("comdlg32.dll", CharSet = CharSet.Unicode)] private static extern bool GetOpenFileNameW(ref OPENFILENAMEW ofn);
    [DllImport("gdiplus.dll")] private static extern int GdiplusStartup(out IntPtr token, ref GdiplusStartupInput input, IntPtr output);
    [DllImport("gdiplus.dll")] private static extern void GdiplusShutdown(IntPtr token);
    [DllImport("gdiplus.dll")] private static extern int GdipCreateFromHDC(IntPtr hdc, out IntPtr graphics);
    [DllImport("gdiplus.dll")] private static extern int GdipDeleteGraphics(IntPtr graphics);
    [DllImport("gdiplus.dll")] private static extern int GdipSetSmoothingMode(IntPtr g, int mode);
    [DllImport("gdiplus.dll")] private static extern int GdipSetTextRenderingHint(IntPtr g, int mode);
    [DllImport("gdiplus.dll")] private static extern int GdipSetInterpolationMode(IntPtr g, int mode);
    [DllImport("gdiplus.dll", CharSet = CharSet.Unicode)] private static extern int GdipLoadImageFromFile(string filename, out IntPtr image);
    [DllImport("gdiplus.dll")] private static extern int GdipCreateBitmapFromHBITMAP(IntPtr hbm, IntPtr hpal, out IntPtr bitmap);
    [DllImport("gdiplus.dll")] private static extern int GdipDrawImageRect(IntPtr g, IntPtr image, float x, float y, float w, float h);
    [DllImport("gdiplus.dll")] private static extern int GdipDisposeImage(IntPtr image);
    [DllImport("gdiplus.dll")] private static extern int GdipCreateSolidFill(uint color, out IntPtr brush);
    [DllImport("gdiplus.dll")] private static extern int GdipDeleteBrush(IntPtr brush);
    [DllImport("gdiplus.dll")] private static extern int GdipFillRectangle(IntPtr g, IntPtr brush, float x, float y, float w, float h);
    [DllImport("gdiplus.dll")] private static extern int GdipCreatePen1(uint color, float width, int unit, out IntPtr pen);
    [DllImport("gdiplus.dll")] private static extern int GdipDeletePen(IntPtr pen);
    [DllImport("gdiplus.dll")] private static extern int GdipDrawRectangle(IntPtr g, IntPtr pen, float x, float y, float w, float h);
    [DllImport("gdiplus.dll")] private static extern int GdipDrawEllipse(IntPtr g, IntPtr pen, float x, float y, float w, float h);
    [DllImport("gdiplus.dll")] private static extern int GdipDrawArc(IntPtr g, IntPtr pen, float x, float y, float w, float h, float startAngle, float sweepAngle);
    [DllImport("gdiplus.dll")] private static extern int GdipCreatePath(int fillMode, out IntPtr path);
    [DllImport("gdiplus.dll")] private static extern int GdipDeletePath(IntPtr path);
    [DllImport("gdiplus.dll")] private static extern int GdipAddPathArc(IntPtr path, float x, float y, float w, float h, float startAngle, float sweepAngle);
    [DllImport("gdiplus.dll")] private static extern int GdipClosePathFigure(IntPtr path);
    [DllImport("gdiplus.dll")] private static extern int GdipFillPath(IntPtr g, IntPtr brush, IntPtr path);
    [DllImport("gdiplus.dll")] private static extern int GdipDrawPath(IntPtr g, IntPtr pen, IntPtr path);
    [DllImport("gdiplus.dll", CharSet = CharSet.Unicode)] private static extern int GdipCreateFontFamilyFromName(string name, IntPtr collection, out IntPtr family);
    [DllImport("gdiplus.dll")] private static extern int GdipDeleteFontFamily(IntPtr family);
    [DllImport("gdiplus.dll")] private static extern int GdipCreateFont(IntPtr family, float size, int style, int unit, out IntPtr font);
    [DllImport("gdiplus.dll")] private static extern int GdipDeleteFont(IntPtr font);
    [DllImport("gdiplus.dll")] private static extern int GdipCreateStringFormat(int attr, int lang, out IntPtr fmt);
    [DllImport("gdiplus.dll")] private static extern int GdipDeleteStringFormat(IntPtr fmt);
    [DllImport("gdiplus.dll")] private static extern int GdipSetStringFormatAlign(IntPtr fmt, int align);
    [DllImport("gdiplus.dll")] private static extern int GdipSetStringFormatTrimming(IntPtr fmt, int trimming);
    private static void DrawTintedImage(IntPtr g, IntPtr img, float x, float y, float w, float h, float r, float gr, float b)
    {
        if (GdipGetImageWidth(img, out uint iw) != 0 || GdipGetImageHeight(img, out uint ih) != 0 || iw == 0 || ih == 0)
        {
            GdipDrawImageRect(g, img, x, y, w, h);
            return;
        }
        if (GdipCreateImageAttributes(out IntPtr attrs) != 0)
        {
            GdipDrawImageRect(g, img, x, y, w, h);
            return;
        }
        try
        {
            float[] cm =
            {
                0f, 0f, 0f, 0f, 0f,
                0f, 0f, 0f, 0f, 0f,
                0f, 0f, 0f, 0f, 0f,
                0f, 0f, 0f, 1f, 0f,
                r,  gr, b,  0f, 1f
            };
            GdipSetImageAttributesColorMatrix(attrs, 0, true, cm, null, 0);
            GdipDrawImageRectRect(g, img, x, y, w, h, 0, 0, iw, ih, 2, attrs, IntPtr.Zero, IntPtr.Zero);
        }
        finally
        {
            GdipDisposeImageAttributes(attrs);
        }
    }

    [DllImport("gdiplus.dll")] private static extern int GdipGetImageWidth(IntPtr image, out uint width);
    [DllImport("gdiplus.dll")] private static extern int GdipGetImageHeight(IntPtr image, out uint height);
    [DllImport("gdiplus.dll")] private static extern int GdipCreateImageAttributes(out IntPtr attrs);
    [DllImport("gdiplus.dll")] private static extern int GdipDisposeImageAttributes(IntPtr attrs);
    [DllImport("gdiplus.dll")] private static extern int GdipSetImageAttributesColorMatrix(IntPtr attrs, int type, bool enableFlag, float[] colorMatrix, float[]? grayMatrix, int flags);
    [DllImport("gdiplus.dll")] private static extern int GdipDrawImageRectRect(IntPtr g, IntPtr image, float dstx, float dsty, float dstw, float dsth, float srcx, float srcy, float srcw, float srch, int srcUnit, IntPtr attrs, IntPtr callback, IntPtr callbackData);
    [DllImport("gdiplus.dll", CharSet = CharSet.Unicode)] private static extern int GdipDrawString(IntPtr g, string str, int len, IntPtr font, ref RectF rect, IntPtr fmt, IntPtr brush);
}
