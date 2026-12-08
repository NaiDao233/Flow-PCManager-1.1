// Native HarmonyOS-style lightweight bottom-right notification toast + image/file clipboard helper
// Pure Win32 + GDI+ + Shell (zero WinForms/WPF dependencies, zero taskbar button, never steals focus).
// Auto-detects PCManager dark/light theme from sharerightsendmainpage.xml and uses official Huawei PNG icons.

using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;

namespace HwStarRiverWorker;

internal static class NativeToast
{
    private sealed record ToastRequest(
        bool IsClipboard,
        string Title,
        string Subtitle,
        string FilePath,
        bool IsImage,
        int DurationMs);

    private static readonly object _lock = new();
    private static IntPtr _activeHwnd = IntPtr.Zero;

    private static readonly string[] ImageExts = [".jpg", ".jpeg", ".png", ".bmp", ".gif", ".webp", ".heic", ".heif"];

    public static bool IsImageFile(string path)
    {
        if (string.IsNullOrWhiteSpace(path)) return false;
        string ext = Path.GetExtension(path).ToLowerInvariant();
        return ImageExts.Contains(ext);
    }

    public static void ShowFileReceived(string peerName, IReadOnlyList<string> savedFiles, string sizeText)
    {
        if (savedFiles == null || savedFiles.Count == 0) return;
        string first = savedFiles[0];
        string name = Path.GetFileName(first);
        string title = savedFiles.Count == 1
            ? $"已接收文件 · {peerName}"
            : $"已接收 {savedFiles.Count} 个文件 · {peerName}";
        string sub = savedFiles.Count == 1
            ? $"{name}  ·  {sizeText}"
            : $"{name} 等 {savedFiles.Count} 项  ·  {sizeText}";
        LaunchToast(new ToastRequest(false, title, sub, first, IsImageFile(first), 7500));
    }

    public static void ShowClipboardReceived(string peerName, string text)
    {
        if (string.IsNullOrWhiteSpace(text)) return;
        string clean = text.Replace('\r', ' ').Replace('\n', ' ').Trim();
        if (clean.Length > 36) clean = clean[..36] + "...";
        LaunchToast(new ToastRequest(true, $"已同步剪贴板 · {peerName}", clean, "", false, 4200));
    }

    private static void LaunchToast(ToastRequest req)
    {
        lock (_lock)
        {
            if (_activeHwnd != IntPtr.Zero)
            {
                PostMessageW(_activeHwnd, WM_CLOSE, IntPtr.Zero, IntPtr.Zero);
                _activeHwnd = IntPtr.Zero;
            }
        }

        var th = new Thread(() => RunToastThread(req))
        {
            IsBackground = true,
            Name = "StarRiverToast"
        };
        th.SetApartmentState(ApartmentState.STA);
        th.Start();
    }

    private static bool DetectDarkTheme(out uint bgRgb)
    {
        bgRgb = 0x272D37;
        try
        {
            string xmlPath = @"C:\Program Files\Huawei\PCManager\res\layout\simpleshare\hwsharesendui\sharerightsendmainpage.xml";
            if (!File.Exists(xmlPath)) return true;
            string txt = File.ReadAllText(xmlPath);
            int idx = txt.IndexOf("height=\"488\" bkcolor=\"", StringComparison.OrdinalIgnoreCase);
            if (idx < 0) idx = txt.IndexOf("bkcolor=\"", StringComparison.OrdinalIgnoreCase);
            if (idx >= 0)
            {
                int q1 = txt.IndexOf('"', idx + 12);
                if (q1 >= 0)
                {
                    int s = q1 + 1;
                    if (s < txt.Length && txt[s] == '#') s++;
                    if (s + 8 <= txt.Length && uint.TryParse(txt.Substring(s, 8), System.Globalization.NumberStyles.HexNumber, null, out uint argb))
                    {
                        uint r = (argb >> 16) & 0xFF;
                        uint g = (argb >> 8) & 0xFF;
                        uint b = argb & 0xFF;
                        bgRgb = (r << 16) | (g << 8) | b;
                        uint luma = (r * 299 + g * 587 + b * 114) / 1000;
                        return luma < 140;
                    }
                }
            }
        }
        catch { }
        return true;
    }

    private static void RunToastThread(ToastRequest req)
    {
        IntPtr gdipToken = IntPtr.Zero;
        var startup = new GdiplusStartupInput { GdiplusVersion = 1 };
        if (GdiplusStartup(out gdipToken, ref startup, IntPtr.Zero) != 0) return;

        IntPtr thumbImg = IntPtr.Zero;
        bool isDark = DetectDarkTheme(out uint bgRgb);
        try
        {
            thumbImg = LoadToastIconOrThumb(req);

            int dpi = GetSystemDpi();
            float scale = Math.Clamp(dpi / 96.0f, 1.0f, 2.5f);
            int w = (int)Math.Round((req.IsClipboard ? 328 : 362) * scale);
            int h = (int)Math.Round((req.IsClipboard ? 72 : 108) * scale);

            RECT wa = default;
            SystemParametersInfoW(SPI_GETWORKAREA, 0, ref wa, 0);
            int margin = (int)Math.Round(16 * scale);
            int x = wa.Right - w - margin;
            int y = wa.Bottom - h - margin;

            string clsName = "HwPcModStarRiverToast_" + Environment.TickCount64;
            int hoverId = 0; // 0=none, 1=close, 2=btn1, 3=btn2, 4=btn3
            bool mouseInside = false;
            bool copiedFeedback = false;
            long deadlineMs = Environment.TickCount64 + req.DurationMs;

            RECT rcClose = default, rcBtn1 = default, rcBtn2 = default, rcBtn3 = default;

            WndProcDelegate proc = (hwnd, msg, wp, lp) =>
            {
                switch (msg)
                {
                    case WM_PAINT:
                    {
                        IntPtr dc = BeginPaint(hwnd, out PAINTSTRUCT ps);
                        IntPtr memDc = CreateCompatibleDC(dc);
                        IntPtr hBmp = CreateCompatibleBitmap(dc, w, h);
                        IntPtr oldBmp = SelectObject(memDc, hBmp);

                        if (GdipCreateFromHDC(memDc, out IntPtr g) == 0)
                        {
                            GdipSetSmoothingMode(g, 4); // AntiAlias
                            GdipSetTextRenderingHint(g, 5); // ClearTypeGridFit
                            GdipSetInterpolationMode(g, 7); // HighQualityBicubic

                            uint colBg = 0xFF000000u | bgRgb;
                            uint colBorder = isDark ? 0xFF3E485A : 0xFFDCE2EC;
                            uint colText1 = isDark ? 0xFFEAEEF4 : 0xFF191919;
                            uint colText2 = isDark ? 0xFFA8B3C4 : 0xFF666666;
                            uint colMuted = isDark ? 0xFF8C97AA : 0xFF8C939E;
                            uint colSecBtn = isDark ? 0xFF333B4B : 0xFFF0F3F8;
                            uint colSecHov = isDark ? 0xFF3E485B : 0xFFE4E9F2;
                            uint colBlue = 0xFF0A59F7;
                            uint colBlueHov = 0xFF256BF9;
                            uint colThumbBg = isDark ? 0xFF313948 : 0xFFF2F5FA;

                            GdipGraphicsClear(g, colBg);
                            DrawRoundRect(g, 0.5f, 0.5f, w - 1f, h - 1f, 14f * scale, colBg, colBorder, 1.0f);

                            float pad = 14f * scale;
                            float iconSz = (req.IsClipboard ? 36f : 48f) * scale;
                            float iconX = pad;
                            float iconY = req.IsClipboard ? (h - iconSz) * 0.5f : 16f * scale;

                            DrawRoundRect(g, iconX, iconY, iconSz, iconSz, 10f * scale, colThumbBg, 0, 0f);
                            if (thumbImg != IntPtr.Zero)
                            {
                                float inset = req.IsClipboard ? 4f * scale : 2f * scale;
                                GdipDrawImageRect(g, thumbImg, iconX + inset, iconY + inset, iconSz - inset * 2, iconSz - inset * 2);
                            }

                            // Close X button (top right)
                            float closeSz = 22f * scale;
                            float closeX = w - closeSz - 10f * scale;
                            float closeY = 9f * scale;
                            rcClose = new RECT { Left = (int)closeX, Top = (int)closeY, Right = (int)(closeX + closeSz), Bottom = (int)(closeY + closeSz) };
                            if (hoverId == 1)
                                DrawRoundRect(g, closeX, closeY, closeSz, closeSz, closeSz * 0.5f, colSecHov, 0, 0f);
                            DrawString(g, "×", 14f * scale, false, hoverId == 1 ? colText1 : colMuted, closeX, closeY - 1f * scale, closeSz, closeSz, 1);

                            // Title + Subtitle
                            float tx = iconX + iconSz + 12f * scale;
                            float tw = closeX - tx - 6f * scale;
                            float ty = req.IsClipboard ? 15f * scale : 16f * scale;
                            DrawString(g, req.Title, 13f * scale, true, colText1, tx, ty, tw, 20f * scale, 0);
                            DrawString(g, req.Subtitle, 11.5f * scale, false, colText2, tx, ty + 22f * scale, tw, 18f * scale, 0);

                            // Action pills (for received files)
                            rcBtn1 = rcBtn2 = rcBtn3 = default;
                            if (!req.IsClipboard)
                            {
                                float btnH = 26f * scale;
                                float btnY = h - btnH - 12f * scale;
                                float gap = 8f * scale;
                                float curX = tx;

                                if (req.IsImage)
                                {
                                    float b1W = 72f * scale;
                                    rcBtn1 = new RECT { Left = (int)curX, Top = (int)btnY, Right = (int)(curX + b1W), Bottom = (int)(btnY + btnH) };
                                    uint b1Fill = copiedFeedback ? 0xFF1E9E5A : (hoverId == 2 ? colBlueHov : colBlue);
                                    DrawRoundRect(g, curX, btnY, b1W, btnH, btnH * 0.5f, b1Fill, 0, 0f);
                                    DrawString(g, copiedFeedback ? "已复制 ✓" : "复制图片", 11.5f * scale, false, 0xFFFFFFFF, curX, btnY, b1W, btnH, 1);
                                    curX += b1W + gap;

                                    float b2W = 54f * scale;
                                    rcBtn2 = new RECT { Left = (int)curX, Top = (int)btnY, Right = (int)(curX + b2W), Bottom = (int)(btnY + btnH) };
                                    DrawRoundRect(g, curX, btnY, b2W, btnH, btnH * 0.5f, hoverId == 3 ? colSecHov : colSecBtn, 0, 0f);
                                    DrawString(g, "打开", 11.5f * scale, false, colText1, curX, btnY, b2W, btnH, 1);
                                    curX += b2W + gap;

                                    float b3W = 68f * scale;
                                    rcBtn3 = new RECT { Left = (int)curX, Top = (int)btnY, Right = (int)(curX + b3W), Bottom = (int)(btnY + btnH) };
                                    DrawRoundRect(g, curX, btnY, b3W, btnH, btnH * 0.5f, hoverId == 4 ? colSecHov : colSecBtn, 0, 0f);
                                    DrawString(g, "查看位置", 11.5f * scale, false, colText1, curX, btnY, b3W, btnH, 1);
                                }
                                else
                                {
                                    float b1W = 64f * scale;
                                    rcBtn2 = new RECT { Left = (int)curX, Top = (int)btnY, Right = (int)(curX + b1W), Bottom = (int)(btnY + btnH) };
                                    DrawRoundRect(g, curX, btnY, b1W, btnH, btnH * 0.5f, hoverId == 3 ? colBlueHov : colBlue, 0, 0f);
                                    DrawString(g, "打开", 11.5f * scale, false, 0xFFFFFFFF, curX, btnY, b1W, btnH, 1);
                                    curX += b1W + gap;

                                    float b2W = 72f * scale;
                                    rcBtn3 = new RECT { Left = (int)curX, Top = (int)btnY, Right = (int)(curX + b2W), Bottom = (int)(btnY + btnH) };
                                    DrawRoundRect(g, curX, btnY, b2W, btnH, btnH * 0.5f, hoverId == 4 ? colSecHov : colSecBtn, 0, 0f);
                                    DrawString(g, "查看位置", 11.5f * scale, false, colText1, curX, btnY, b2W, btnH, 1);
                                }
                            }

                            GdipDeleteGraphics(g);
                        }

                        BitBlt(dc, 0, 0, w, h, memDc, 0, 0, 0x00CC0020);
                        SelectObject(memDc, oldBmp);
                        DeleteObject(hBmp);
                        DeleteDC(memDc);
                        EndPaint(hwnd, ref ps);
                        return IntPtr.Zero;
                    }
                    case WM_MOUSEMOVE:
                    {
                        int mx = (short)(lp.ToInt64() & 0xFFFF);
                        int my = (short)((lp.ToInt64() >> 16) & 0xFFFF);
                        if (!mouseInside)
                        {
                            mouseInside = true;
                            var tme = new TRACKMOUSEEVENT { cbSize = (uint)Marshal.SizeOf<TRACKMOUSEEVENT>(), dwFlags = 2, hwndTrack = hwnd };
                            TrackMouseEvent(ref tme);
                        }
                        int nh = PtIn(rcClose, mx, my) ? 1
                               : PtIn(rcBtn1, mx, my) ? 2
                               : PtIn(rcBtn2, mx, my) ? 3
                               : PtIn(rcBtn3, mx, my) ? 4 : 0;
                        if (nh != hoverId)
                        {
                            hoverId = nh;
                            InvalidateRect(hwnd, IntPtr.Zero, false);
                        }
                        return IntPtr.Zero;
                    }
                    case WM_MOUSELEAVE:
                        mouseInside = false;
                        hoverId = 0;
                        deadlineMs = Math.Max(deadlineMs, Environment.TickCount64 + 2200);
                        InvalidateRect(hwnd, IntPtr.Zero, false);
                        return IntPtr.Zero;
                    case WM_SETCURSOR:
                        SetCursor(LoadCursorW(IntPtr.Zero, (IntPtr)(hoverId != 0 ? 32649 : 32512)));
                        return (IntPtr)1;
                    case WM_LBUTTONUP:
                    {
                        int mx = (short)(lp.ToInt64() & 0xFFFF);
                        int my = (short)((lp.ToInt64() >> 16) & 0xFFFF);
                        if (PtIn(rcClose, mx, my))
                        {
                            DestroyWindow(hwnd);
                        }
                        else if (PtIn(rcBtn1, mx, my) && !string.IsNullOrEmpty(req.FilePath))
                        {
                            if (Win32Clipboard.CopyImageOrFile(req.FilePath))
                            {
                                copiedFeedback = true;
                                deadlineMs = Environment.TickCount64 + 1300;
                                InvalidateRect(hwnd, IntPtr.Zero, false);
                            }
                        }
                        else if (PtIn(rcBtn2, mx, my) && !string.IsNullOrEmpty(req.FilePath))
                        {
                            try { Process.Start(new ProcessStartInfo(req.FilePath) { UseShellExecute = true }); } catch { }
                            DestroyWindow(hwnd);
                        }
                        else if (PtIn(rcBtn3, mx, my) && !string.IsNullOrEmpty(req.FilePath))
                        {
                            try { Process.Start(new ProcessStartInfo("explorer.exe", $"/select,\"{req.FilePath}\"") { UseShellExecute = true }); } catch { }
                            DestroyWindow(hwnd);
                        }
                        else if (req.IsClipboard)
                        {
                            DestroyWindow(hwnd);
                        }
                        return IntPtr.Zero;
                    }
                    case WM_TIMER:
                        if (!mouseInside && Environment.TickCount64 >= deadlineMs)
                            DestroyWindow(hwnd);
                        return IntPtr.Zero;
                    case WM_DESTROY:
                        KillTimer(hwnd, (IntPtr)1);
                        PostQuitMessage(0);
                        return IntPtr.Zero;
                }
                return DefWindowProcW(hwnd, msg, wp, lp);
            };

            IntPtr hInst = GetModuleHandleW(null);
            var wc = new WNDCLASSEXW
            {
                cbSize = (uint)Marshal.SizeOf<WNDCLASSEXW>(),
                lpfnWndProc = Marshal.GetFunctionPointerForDelegate(proc),
                hInstance = hInst,
                lpszClassName = clsName
            };
            RegisterClassExW(ref wc);

            IntPtr hwnd = CreateWindowExW(
                WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE,
                clsName, "", WS_POPUP,
                x, y, w, h, IntPtr.Zero, IntPtr.Zero, hInst, IntPtr.Zero);
            if (hwnd == IntPtr.Zero) return;

            // Round window region cleanly (also enable Windows 11 DWM rounded corner shadow if supported)
            IntPtr rgn = CreateRoundRectRgn(0, 0, w + 1, h + 1, (int)(28 * scale), (int)(28 * scale));
            SetWindowRgn(hwnd, rgn, true);
            int pref = 2; // DWMWCP_ROUND
            try { DwmSetWindowAttribute(hwnd, 33, ref pref, sizeof(int)); } catch { }

            lock (_lock) _activeHwnd = hwnd;
            ShowWindow(hwnd, SW_SHOWNOACTIVATE);
            SetTimer(hwnd, (IntPtr)1, 200, IntPtr.Zero);

            while (GetMessageW(out MSG m, IntPtr.Zero, 0, 0) > 0)
            {
                TranslateMessage(ref m);
                DispatchMessageW(ref m);
            }

            lock (_lock) { if (_activeHwnd == hwnd) _activeHwnd = IntPtr.Zero; }
            UnregisterClassW(clsName, hInst);
            GC.KeepAlive(proc);
        }
        catch { }
        finally
        {
            if (thumbImg != IntPtr.Zero) GdipDisposeImage(thumbImg);
            if (gdipToken != IntPtr.Zero) GdiplusShutdown(gdipToken);
        }
    }

    private static IntPtr LoadToastIconOrThumb(ToastRequest req)
    {
        if (!req.IsClipboard && !string.IsNullOrEmpty(req.FilePath) && File.Exists(req.FilePath))
        {
            string ext = Path.GetExtension(req.FilePath).ToLowerInvariant();
            if (ext is ".jpg" or ".jpeg" or ".png" or ".bmp" or ".gif")
            {
                if (GdipLoadImageFromFile(req.FilePath, out IntPtr img) == 0 && img != IntPtr.Zero)
                    return img;
            }
            IntPtr hbmp = TryShellThumbnail(req.FilePath, 128);
            if (hbmp != IntPtr.Zero)
            {
                int rc = GdipCreateBitmapFromHBITMAP(hbmp, IntPtr.Zero, out IntPtr bmp);
                DeleteObject(hbmp);
                if (rc == 0 && bmp != IntPtr.Zero) return bmp;
            }
        }

        string iconRel = req.IsClipboard ? "ic_hwshare_on_notice_40_hover@1.5x.png"
                       : req.IsImage ? "ic_pic_share_192@1.5x.png"
                       : "ic_file_more_share_192@1.5x.png";
        string full = Path.Combine(@"C:\Program Files\Huawei\PCManager\res\drawable\hwshare", iconRel);
        if (File.Exists(full) && GdipLoadImageFromFile(full, out IntPtr fallback) == 0)
            return fallback;
        return IntPtr.Zero;
    }

    internal static IntPtr TryShellThumbnail(string path, int size)
    {
        try
        {
            Guid iid = new("bcc18b79-ba16-442f-80c4-8a59c30c463b"); // IShellItemImageFactory
            if (SHCreateItemFromParsingName(path, IntPtr.Zero, ref iid, out IShellItemImageFactory factory) != 0 || factory == null)
                return IntPtr.Zero;
            try
            {
                int hr = factory.GetImage(new SIZE { cx = size, cy = size }, 0x00000004 | 0x00000001, out IntPtr hbmp);
                return hr == 0 ? hbmp : IntPtr.Zero;
            }
            finally { Marshal.ReleaseComObject(factory); }
        }
        catch { return IntPtr.Zero; }
    }

    private static bool PtIn(RECT r, int x, int y) => r.Right > r.Left && x >= r.Left && x <= r.Right && y >= r.Top && y <= r.Bottom;

    private static int GetSystemDpi()
    {
        IntPtr dc = GetDC(IntPtr.Zero);
        if (dc == IntPtr.Zero) return 96;
        try { return GetDeviceCaps(dc, 88); }
        finally { ReleaseDC(IntPtr.Zero, dc); }
    }

    private static void DrawRoundRect(IntPtr g, float x, float y, float w, float h, float r, uint fillArgb, uint borderArgb, float borderW)
    {
        if (GdipCreatePath(0, out IntPtr path) != 0) return;
        try
        {
            float d = Math.Min(r * 2f, Math.Min(w, h));
            GdipAddPathArc(path, x, y, d, d, 180f, 90f);
            GdipAddPathArc(path, x + w - d, y, d, d, 270f, 90f);
            GdipAddPathArc(path, x + w - d, y + h - d, d, d, 0f, 90f);
            GdipAddPathArc(path, x, y + h - d, d, d, 90f, 90f);
            GdipClosePathFigure(path);

            if (fillArgb != 0 && GdipCreateSolidFill(fillArgb, out IntPtr br) == 0)
            {
                GdipFillPath(g, br, path);
                GdipDeleteBrush(br);
            }
            if (borderW > 0f && borderArgb != 0 && GdipCreatePen1(borderArgb, borderW, 2, out IntPtr pen) == 0)
            {
                GdipDrawPath(g, pen, path);
                GdipDeletePen(pen);
            }
        }
        finally { GdipDeletePath(path); }
    }

    private static void DrawString(IntPtr g, string text, float sizePx, bool bold, uint argb, float x, float y, float w, float h, int align)
    {
        if (GdipCreateFontFamilyFromName("Microsoft YaHei UI", IntPtr.Zero, out IntPtr ff) != 0) return;
        IntPtr font = IntPtr.Zero, fmt = IntPtr.Zero, br = IntPtr.Zero;
        try
        {
            if (GdipCreateFont(ff, sizePx, bold ? 1 : 0, 2, out font) != 0) return;
            if (GdipCreateStringFormat(0x00001000, 0, out fmt) != 0) return; // NoWrap
            GdipSetStringFormatAlign(fmt, align); // 0=Near, 1=Center
            GdipSetStringFormatLineAlign(fmt, 1); // Center
            GdipSetStringFormatTrimming(fmt, 3);  // EllipsisCharacter
            if (GdipCreateSolidFill(argb, out br) != 0) return;
            var rect = new RectF { X = x, Y = y, Width = w, Height = h };
            GdipDrawString(g, text, -1, font, ref rect, fmt, br);
        }
        finally
        {
            if (br != IntPtr.Zero) GdipDeleteBrush(br);
            if (fmt != IntPtr.Zero) GdipDeleteStringFormat(fmt);
            if (font != IntPtr.Zero) GdipDeleteFont(font);
            GdipDeleteFontFamily(ff);
        }
    }

    private const uint WM_DESTROY = 0x0002;
    private const uint WM_PAINT = 0x000F;
    private const uint WM_CLOSE = 0x0010;
    private const uint WM_SETCURSOR = 0x0020;
    private const uint WM_TIMER = 0x0113;
    private const uint WM_MOUSEMOVE = 0x0200;
    private const uint WM_LBUTTONUP = 0x0202;
    private const uint WM_MOUSELEAVE = 0x02A3;
    private const uint WS_POPUP = 0x80000000;
    private const uint WS_EX_TOPMOST = 0x00000008;
    private const uint WS_EX_TOOLWINDOW = 0x00000080;
    private const uint WS_EX_NOACTIVATE = 0x08000000;
    private const int SW_SHOWNOACTIVATE = 4;
    private const uint SPI_GETWORKAREA = 0x0030;

    private delegate IntPtr WndProcDelegate(IntPtr hwnd, uint msg, IntPtr wp, IntPtr lp);

    [StructLayout(LayoutKind.Sequential)] private struct RECT { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)] private struct SIZE { public int cx, cy; }
    [StructLayout(LayoutKind.Sequential)] private struct RectF { public float X, Y, Width, Height; }
    [StructLayout(LayoutKind.Sequential)] private struct POINT { public int x, y; }
    [StructLayout(LayoutKind.Sequential)] private struct MSG { public IntPtr hwnd; public uint message; public IntPtr wParam; public IntPtr lParam; public uint time; public POINT pt; }
    [StructLayout(LayoutKind.Sequential)] private struct PAINTSTRUCT { public IntPtr hdc; public bool fErase; public RECT rcPaint; public bool fRestore; public bool fIncUpdate; [MarshalAs(UnmanagedType.ByValArray, SizeConst = 32)] public byte[] rgbReserved; }
    [StructLayout(LayoutKind.Sequential)] private struct TRACKMOUSEEVENT { public uint cbSize; public uint dwFlags; public IntPtr hwndTrack; public uint dwHoverTime; }
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct WNDCLASSEXW
    {
        public uint cbSize, style;
        public IntPtr lpfnWndProc;
        public int cbClsExtra, cbWndExtra;
        public IntPtr hInstance, hIcon, hCursor, hbrBackground;
        public string? lpszMenuName, lpszClassName;
        public IntPtr hIconSm;
    }
    [StructLayout(LayoutKind.Sequential)]
    private struct GdiplusStartupInput { public uint GdiplusVersion; public IntPtr DebugEventCallback; public int SuppressBackgroundThread; public int SuppressExternalCodecs; }

    [ComImport, InterfaceType(ComInterfaceType.InterfaceIsIUnknown), Guid("bcc18b79-ba16-442f-80c4-8a59c30c463b")]
    private interface IShellItemImageFactory
    {
        [PreserveSig] int GetImage(SIZE size, int flags, out IntPtr phbm);
    }

    [DllImport("shell32.dll", CharSet = CharSet.Unicode)] private static extern int SHCreateItemFromParsingName(string pszPath, IntPtr pbc, ref Guid riid, out IShellItemImageFactory ppv);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] private static extern IntPtr GetModuleHandleW(string? lpModuleName);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern ushort RegisterClassExW(ref WNDCLASSEXW lpwcx);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern bool UnregisterClassW(string lpClassName, IntPtr hInstance);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern IntPtr CreateWindowExW(uint exStyle, string cls, string title, uint style, int x, int y, int w, int h, IntPtr parent, IntPtr menu, IntPtr inst, IntPtr param);
    [DllImport("user32.dll")] private static extern bool ShowWindow(IntPtr hwnd, int cmd);
    [DllImport("user32.dll")] private static extern bool DestroyWindow(IntPtr hwnd);
    [DllImport("user32.dll")] private static extern bool PostMessageW(IntPtr hwnd, uint msg, IntPtr wp, IntPtr lp);
    [DllImport("user32.dll")] private static extern void PostQuitMessage(int code);
    [DllImport("user32.dll")] private static extern int GetMessageW(out MSG msg, IntPtr hwnd, uint min, uint max);
    [DllImport("user32.dll")] private static extern bool TranslateMessage(ref MSG msg);
    [DllImport("user32.dll")] private static extern IntPtr DispatchMessageW(ref MSG msg);
    [DllImport("user32.dll")] private static extern IntPtr DefWindowProcW(IntPtr hwnd, uint msg, IntPtr wp, IntPtr lp);
    [DllImport("user32.dll")] private static extern IntPtr BeginPaint(IntPtr hwnd, out PAINTSTRUCT ps);
    [DllImport("user32.dll")] private static extern bool EndPaint(IntPtr hwnd, ref PAINTSTRUCT ps);
    [DllImport("user32.dll")] private static extern bool InvalidateRect(IntPtr hwnd, IntPtr rect, bool erase);
    [DllImport("user32.dll")] private static extern IntPtr SetTimer(IntPtr hwnd, IntPtr id, uint elapse, IntPtr proc);
    [DllImport("user32.dll")] private static extern bool KillTimer(IntPtr hwnd, IntPtr id);
    [DllImport("user32.dll")] private static extern bool TrackMouseEvent(ref TRACKMOUSEEVENT tme);
    [DllImport("user32.dll")] private static extern IntPtr LoadCursorW(IntPtr inst, IntPtr name);
    [DllImport("user32.dll")] private static extern IntPtr SetCursor(IntPtr hCur);
    [DllImport("user32.dll")] private static extern bool SystemParametersInfoW(uint action, uint param, ref RECT pvParam, uint winIni);
    [DllImport("user32.dll")] private static extern int SetWindowRgn(IntPtr hwnd, IntPtr hrgn, bool redraw);
    [DllImport("user32.dll")] private static extern IntPtr GetDC(IntPtr hwnd);
    [DllImport("user32.dll")] private static extern int ReleaseDC(IntPtr hwnd, IntPtr dc);
    [DllImport("gdi32.dll")] private static extern int GetDeviceCaps(IntPtr dc, int index);
    [DllImport("gdi32.dll")] private static extern IntPtr CreateCompatibleDC(IntPtr dc);
    [DllImport("gdi32.dll")] private static extern bool DeleteDC(IntPtr dc);
    [DllImport("gdi32.dll")] private static extern IntPtr CreateCompatibleBitmap(IntPtr dc, int w, int h);
    [DllImport("gdi32.dll")] private static extern IntPtr SelectObject(IntPtr dc, IntPtr obj);
    [DllImport("gdi32.dll")] private static extern bool DeleteObject(IntPtr obj);
    [DllImport("gdi32.dll")] private static extern bool BitBlt(IntPtr dst, int dx, int dy, int w, int h, IntPtr src, int sx, int sy, uint rop);
    [DllImport("gdi32.dll")] private static extern IntPtr CreateRoundRectRgn(int x1, int y1, int x2, int y2, int cx, int cy);
    [DllImport("dwmapi.dll")] private static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int val, int size);

    [DllImport("gdiplus.dll")] private static extern int GdiplusStartup(out IntPtr token, ref GdiplusStartupInput input, IntPtr output);
    [DllImport("gdiplus.dll")] private static extern void GdiplusShutdown(IntPtr token);
    [DllImport("gdiplus.dll")] private static extern int GdipCreateFromHDC(IntPtr hdc, out IntPtr g);
    [DllImport("gdiplus.dll")] private static extern int GdipDeleteGraphics(IntPtr g);
    [DllImport("gdiplus.dll")] private static extern int GdipSetSmoothingMode(IntPtr g, int mode);
    [DllImport("gdiplus.dll")] private static extern int GdipSetTextRenderingHint(IntPtr g, int mode);
    [DllImport("gdiplus.dll")] private static extern int GdipSetInterpolationMode(IntPtr g, int mode);
    [DllImport("gdiplus.dll")] private static extern int GdipGraphicsClear(IntPtr g, uint argb);
    [DllImport("gdiplus.dll")] private static extern int GdipCreatePath(int fillMode, out IntPtr path);
    [DllImport("gdiplus.dll")] private static extern int GdipDeletePath(IntPtr path);
    [DllImport("gdiplus.dll")] private static extern int GdipAddPathArc(IntPtr path, float x, float y, float w, float h, float start, float sweep);
    [DllImport("gdiplus.dll")] private static extern int GdipClosePathFigure(IntPtr path);
    [DllImport("gdiplus.dll")] private static extern int GdipCreateSolidFill(uint argb, out IntPtr brush);
    [DllImport("gdiplus.dll")] private static extern int GdipDeleteBrush(IntPtr brush);
    [DllImport("gdiplus.dll")] private static extern int GdipFillPath(IntPtr g, IntPtr brush, IntPtr path);
    [DllImport("gdiplus.dll")] private static extern int GdipCreatePen1(uint argb, float width, int unit, out IntPtr pen);
    [DllImport("gdiplus.dll")] private static extern int GdipDeletePen(IntPtr pen);
    [DllImport("gdiplus.dll")] private static extern int GdipDrawPath(IntPtr g, IntPtr pen, IntPtr path);
    [DllImport("gdiplus.dll", CharSet = CharSet.Unicode)] private static extern int GdipLoadImageFromFile(string file, out IntPtr img);
    [DllImport("gdiplus.dll")] private static extern int GdipCreateBitmapFromHBITMAP(IntPtr hbm, IntPtr hpal, out IntPtr bmp);
    [DllImport("gdiplus.dll")] private static extern int GdipDisposeImage(IntPtr img);
    [DllImport("gdiplus.dll")] private static extern int GdipDrawImageRect(IntPtr g, IntPtr img, float x, float y, float w, float h);
    [DllImport("gdiplus.dll", CharSet = CharSet.Unicode)] private static extern int GdipCreateFontFamilyFromName(string name, IntPtr collection, out IntPtr ff);
    [DllImport("gdiplus.dll")] private static extern int GdipDeleteFontFamily(IntPtr ff);
    [DllImport("gdiplus.dll")] private static extern int GdipCreateFont(IntPtr ff, float size, int style, int unit, out IntPtr font);
    [DllImport("gdiplus.dll")] private static extern int GdipDeleteFont(IntPtr font);
    [DllImport("gdiplus.dll")] private static extern int GdipCreateStringFormat(int flags, int lang, out IntPtr fmt);
    [DllImport("gdiplus.dll")] private static extern int GdipDeleteStringFormat(IntPtr fmt);
    [DllImport("gdiplus.dll")] private static extern int GdipSetStringFormatAlign(IntPtr fmt, int align);
    [DllImport("gdiplus.dll")] private static extern int GdipSetStringFormatLineAlign(IntPtr fmt, int align);
    [DllImport("gdiplus.dll")] private static extern int GdipSetStringFormatTrimming(IntPtr fmt, int trim);
    [DllImport("gdiplus.dll", CharSet = CharSet.Unicode)] private static extern int GdipDrawString(IntPtr g, string text, int len, IntPtr font, ref RectF rect, IntPtr fmt, IntPtr brush);
}
