using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Runtime.InteropServices;
using System.Security.Principal;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Windows.Forms;
using Microsoft.Win32;

[assembly: System.Reflection.AssemblyTitle("HwPcMod PopupGuard")]
[assembly: System.Reflection.AssemblyVersion("2.0.0.0")]
[assembly: System.Reflection.AssemblyFileVersion("2.0.0.0")]

namespace HwPcMod.PopupGuard
{
    static class Program
    {
        [STAThread]
        static void Main(string[] args)
        {
            Application.SetUnhandledExceptionMode(UnhandledExceptionMode.CatchException);
            Application.ThreadException += delegate(object sender, ThreadExceptionEventArgs e)
            {
                Log.Info("ui-thread-exception: " + (e.Exception != null ? e.Exception.GetType().Name + ": " + e.Exception.Message : "unknown"));
            };
            AppDomain.CurrentDomain.UnhandledException += delegate(object sender, UnhandledExceptionEventArgs e)
            {
                var ex = e.ExceptionObject as Exception;
                Log.Info("domain-exception: " + (ex != null ? ex.GetType().Name + ": " + ex.Message : "unknown"));
            };

            string mutexName = "HwPcModPopupGuard";
            int forceMode = -1;
            for (int i = 0; i < args.Length; i++)
            {
                if (string.Equals(args[i], "--mutex", StringComparison.OrdinalIgnoreCase) && i + 1 < args.Length)
                    mutexName = args[++i];
                else if (string.Equals(args[i], "--data-dir", StringComparison.OrdinalIgnoreCase) && i + 1 < args.Length)
                    Log.OverrideDir(args[++i]);
                else if (string.Equals(args[i], "--mode", StringComparison.OrdinalIgnoreCase) && i + 1 < args.Length)
                    int.TryParse(args[++i], out forceMode);
            }

            try
            {
                bool createdNew;
                using (var mutex = new Mutex(true, mutexName, out createdNew))
                {
                    if (!createdNew) return;
                    try { Native.SetProcessDPIAware(); } catch { }
                    Application.EnableVisualStyles();
                    Application.SetCompatibleTextRenderingDefault(false);
                    Application.Run(new GuardContext(forceMode));
                }
            }
            catch (Exception ex)
            {
                Log.Info("fatal-main: " + ex.GetType().Name + ": " + ex.Message);
            }
        }
    }

    static class Native
    {
        public const uint EVENT_OBJECT_SHOW = 0x8002;
        public const uint WINEVENT_OUTOFCONTEXT = 0x0000;
        public const uint WINEVENT_SKIPOWNPROCESS = 0x0002;
        public const uint GA_ROOT = 2;
        public const uint GW_OWNER = 4;
        public const int GWL_EXSTYLE = -20;
        public const int WS_EX_TOPMOST = 0x00000008;
        public const int WS_EX_TOOLWINDOW = 0x00000080;
        public const int WS_EX_NOACTIVATE = 0x08000000;
        public const uint WM_GETTEXT = 0x000D;
        public const uint WM_CLOSE = 0x0010;
        public const uint SMTO_ABORTIFHUNG = 0x0002;
        public const uint SMTO_NOTIMEOUTIFNOTHUNG = 0x0008;
        public const int SW_HIDE = 0;
        public const uint PROCESS_QUERY_LIMITED_INFORMATION = 0x1000;

        public delegate void WinEventDelegate(IntPtr hWinEventHook, uint eventType, IntPtr hwnd, int idObject, int idChild, uint dwEventThread, uint dwmsEventTime);

        [StructLayout(LayoutKind.Sequential)]
        public struct RECT { public int Left; public int Top; public int Right; public int Bottom; }

        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        public struct PROCESSENTRY32W
        {
            public uint dwSize;
            public uint cntUsage;
            public uint th32ProcessID;
            public IntPtr th32DefaultHeapID;
            public uint th32ModuleID;
            public uint cntThreads;
            public uint th32ParentProcessID;
            public int pcPriClassBase;
            public uint dwFlags;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)]
            public string szExeFile;
        }

        [DllImport("user32.dll", SetLastError = true)]
        public static extern IntPtr SetWinEventHook(uint eventMin, uint eventMax, IntPtr hmodWinEventProc, WinEventDelegate lpfnWinEventProc, uint idProcess, uint idThread, uint dwFlags);
        [DllImport("user32.dll", SetLastError = true)]
        public static extern bool UnhookWinEvent(IntPtr hWinEventHook);
        [DllImport("user32.dll")]
        public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);
        [DllImport("user32.dll")]
        public static extern bool IsWindow(IntPtr hWnd);
        [DllImport("user32.dll")]
        public static extern bool IsWindowVisible(IntPtr hWnd);
        [DllImport("user32.dll")]
        public static extern bool IsWindowEnabled(IntPtr hWnd);
        [DllImport("user32.dll")]
        public static extern bool ShowWindowAsync(IntPtr hWnd, int nCmdShow);
        [DllImport("user32.dll")]
        public static extern IntPtr GetAncestor(IntPtr hWnd, uint gaFlags);
        [DllImport("user32.dll")]
        public static extern IntPtr GetWindow(IntPtr hWnd, uint uCmd);
        [DllImport("user32.dll")]
        public static extern IntPtr GetForegroundWindow();
        [DllImport("user32.dll")]
        public static extern int GetWindowLong(IntPtr hWnd, int nIndex);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        public static extern int GetClassName(IntPtr hWnd, StringBuilder lpClassName, int nMaxCount);
        [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        public static extern IntPtr SendMessageTimeout(IntPtr hWnd, uint Msg, IntPtr wParam, StringBuilder lParam, uint fuFlags, uint uTimeout, out IntPtr lpdwResult);
        [DllImport("user32.dll", SetLastError = true)]
        public static extern bool PostMessage(IntPtr hWnd, uint Msg, IntPtr wParam, IntPtr lParam);
        [DllImport("user32.dll")]
        public static extern bool SetProcessDPIAware();
        [DllImport("user32.dll")]
        public static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);

        [DllImport("kernel32.dll", SetLastError = true)]
        public static extern IntPtr OpenProcess(uint dwDesiredAccess, bool bInheritHandle, uint dwProcessId);
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        public static extern bool QueryFullProcessImageName(IntPtr hProcess, int dwFlags, StringBuilder lpExeName, ref int lpdwSize);
        [DllImport("kernel32.dll", SetLastError = true)]
        public static extern bool CloseHandle(IntPtr hObject);
        [DllImport("kernel32.dll")]
        public static extern bool ProcessIdToSessionId(uint dwProcessId, out uint pSessionId);
        [DllImport("kernel32.dll")]
        public static extern uint GetCurrentProcessId();
        [DllImport("kernel32.dll", SetLastError = true)]
        public static extern IntPtr CreateToolhelp32Snapshot(uint dwFlags, uint th32ProcessID);
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        public static extern bool Process32FirstW(IntPtr hSnapshot, ref PROCESSENTRY32W lppe);
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        public static extern bool Process32NextW(IntPtr hSnapshot, ref PROCESSENTRY32W lppe);
        [DllImport("kernel32.dll")]
        public static extern uint GetACP();

        private static readonly uint _ownSession = ResolveOwnSession();
        private static uint ResolveOwnSession()
        {
            uint s;
            return ProcessIdToSessionId(GetCurrentProcessId(), out s) ? s : 0;
        }

        public static bool IsSameSession(uint pid)
        {
            uint s;
            return ProcessIdToSessionId(pid, out s) && s == _ownSession;
        }

        public sealed class ProcInfo
        {
            public string Name;
            public string Path;
            public bool HardAllowed;
            public DateTime CachedUtc;
        }

        private static readonly object _cacheLock = new object();
        private static readonly Dictionary<uint, ProcInfo> _procCache = new Dictionary<uint, ProcInfo>();
        private static Dictionary<uint, uint> _parentMap = new Dictionary<uint, uint>();
        private static Dictionary<uint, string> _nameMap = new Dictionary<uint, string>();
        private static DateTime _snapStamp = DateTime.MinValue;
        private static readonly object _snapLock = new object();

        public static ProcInfo GetProcessInfo(uint pid)
        {
            DateTime now = DateTime.UtcNow;
            lock (_cacheLock)
            {
                ProcInfo cached;
                if (_procCache.TryGetValue(pid, out cached) && (now - cached.CachedUtc).TotalSeconds < 15.0)
                    return cached;
                if (_procCache.Count > 256)
                    _procCache.Clear();
            }

            string name;
            string path = QueryProcessPath(pid, out name);
            bool hardAllowed = SafetyShield.IsHardAllowedProcess(name, path);
            if (!hardAllowed && string.Equals(name, "msedgewebview2.exe", StringComparison.OrdinalIgnoreCase))
            {
                string chain = GetProcessChain(pid, 4);
                if (SafetyShield.ChainHasProtectedHost(chain))
                    hardAllowed = true;
            }

            var info = new ProcInfo
            {
                Name = string.IsNullOrEmpty(name) ? ("pid-" + pid) : name,
                Path = path ?? string.Empty,
                HardAllowed = hardAllowed,
                CachedUtc = now
            };
            lock (_cacheLock) { _procCache[pid] = info; }
            return info;
        }

        private static string QueryProcessPath(uint pid, out string name)
        {
            name = string.Empty;
            IntPtr h = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, pid);
            if (h == IntPtr.Zero) return string.Empty;
            try
            {
                var sb = new StringBuilder(1024);
                int size = sb.Capacity;
                if (!QueryFullProcessImageName(h, 0, sb, ref size)) return string.Empty;
                string path = sb.ToString();
                try { name = Path.GetFileName(path); } catch { name = path; }
                return path;
            }
            catch { return string.Empty; }
            finally { CloseHandle(h); }
        }

        private static void RefreshProcessMap(bool force)
        {
            lock (_snapLock)
            {
                if (!force && (DateTime.UtcNow - _snapStamp).TotalSeconds < 5.0 && _parentMap.Count > 0)
                    return;
                var parents = new Dictionary<uint, uint>();
                var names = new Dictionary<uint, string>();
                IntPtr snap = CreateToolhelp32Snapshot(0x2, 0);
                if (snap == new IntPtr(-1)) return;
                try
                {
                    var pe = new PROCESSENTRY32W();
                    pe.dwSize = (uint)Marshal.SizeOf(typeof(PROCESSENTRY32W));
                    if (Process32FirstW(snap, ref pe))
                    {
                        do
                        {
                            parents[pe.th32ProcessID] = pe.th32ParentProcessID;
                            names[pe.th32ProcessID] = pe.szExeFile;
                        } while (Process32NextW(snap, ref pe));
                    }
                }
                finally { CloseHandle(snap); }
                _parentMap = parents;
                _nameMap = names;
                _snapStamp = DateTime.UtcNow;
            }
        }

        public static string GetProcessChain(uint pid, int depth)
        {
            try
            {
                RefreshProcessMap(false);
                Dictionary<uint, uint> parents;
                Dictionary<uint, string> names;
                lock (_snapLock) { parents = _parentMap; names = _nameMap; }
                if (!names.ContainsKey(pid))
                {
                    RefreshProcessMap(true);
                    lock (_snapLock) { parents = _parentMap; names = _nameMap; }
                }
                var sb = new StringBuilder();
                uint cur = pid;
                for (int i = 0; i < depth && cur != 0; i++)
                {
                    string n;
                    if (!names.TryGetValue(cur, out n) || string.IsNullOrEmpty(n)) break;
                    if (sb.Length > 0) sb.Append('|');
                    sb.Append(n);
                    uint parent;
                    if (!parents.TryGetValue(cur, out parent) || parent == cur) break;
                    cur = parent;
                }
                return sb.ToString();
            }
            catch { return string.Empty; }
        }

        public static string GetTitle(IntPtr hwnd)
        {
            try
            {
                var sb = new StringBuilder(512);
                IntPtr result;
                IntPtr ok = SendMessageTimeout(hwnd, WM_GETTEXT, (IntPtr)sb.Capacity, sb, SMTO_ABORTIFHUNG | SMTO_NOTIMEOUTIFNOTHUNG, 80, out result);
                if (ok == IntPtr.Zero) return string.Empty;
                return sb.ToString();
            }
            catch { return string.Empty; }
        }

        public static string GetClass(IntPtr hwnd)
        {
            try
            {
                var sb = new StringBuilder(256);
                GetClassName(hwnd, sb, sb.Capacity);
                return sb.ToString();
            }
            catch { return string.Empty; }
        }
    }

    // Hard-coded, unbypassable allowlist protecting Huawei PCManager, Multi-Screen Collaboration,
    // Huawei Share, Control Center, Windows Shell, terminals, browsers, and productivity apps.
    static class SafetyShield
    {
        private static readonly HashSet<string> ProtectedExes = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
        {
            // Huawei PCManager / Collaboration / Control Center / Audio / Display / Remote / HMS
            "pcmanager.exe", "pcmanagertray.exe",
            "hwmdcui.exe", "hwmdcuiview.exe", "hwmdcuihelper.exe",
            "hwmdccenter.exe", "hwmdccenterhelper.exe", "hwmdctool.exe",
            "hwmirror.exe", "hwmirrordragdropwnd.exe",
            "hwshareui.exe", "hwtransferstation.exe", "hicenter.exe",
            "hiconnectivityservice.exe", "hwdistributedmainservice.exe",
            "hwpccoreservice.exe", "matebookservice.exe",
            "mbamessagecenter.exe", "messagecenterui.exe",
            "hwsettings.exe", "hwsoundui.exe", "hwsounddsp.exe", "hwsmartaudio.exe",
            "hwtraywnd.exe", "hwtraywndhelper.exe",
            "pcoptimizationcenter.exe", "welook.exe", "welookui.exe",
            "hwrecsettings.exe", "hwrecsettings2-wpf.exe",
            "lcdassistant.exe", "monitormanage.exe", "monitormanagestart.exe",
            "smartcameraui.exe", "freetouchui.exe",
            "remotepc.exe", "remotepc_service.exe", "remotepc_poweron.exe",
            "hmscore.exe", "mobileappengine.exe", "qemu-system-x86_64.exe",
            "popupguard.exe", "popupguardrecords.exe", "popupguarduserlauncher.exe", "hwpcmodsilentrun.exe",

            // Windows Shell / Security / Input / System
            "explorer.exe", "searchhost.exe", "searchapp.exe",
            "startmenuexperiencehost.exe", "shellexperiencehost.exe", "shellhost.exe",
            "applicationframehost.exe", "textinputhost.exe", "ctfmon.exe",
            "dwm.exe", "csrss.exe", "winlogon.exe", "logonui.exe", "lockapp.exe",
            "consent.exe", "credentialuibroker.exe", "taskmgr.exe", "mmc.exe",
            "msiexec.exe", "rundll32.exe", "svchost.exe", "sihost.exe",
            "systemsettings.exe", "windowsterminal.exe", "conhost.exe", "cmd.exe",
            "powershell.exe", "pwsh.exe", "wt.exe", "snippingtool.exe",
            "screenclippinghost.exe", "mstsc.exe", "regedit.exe", "notepad.exe",
            "calc.exe", "calculatorapp.exe", "openconsole.exe",

            // Browsers / IM / Core productivity (never blindly closed)
            "chrome.exe", "msedge.exe", "firefox.exe", "brave.exe", "opera.exe", "vivaldi.exe", "arc.exe",
            "wechat.exe", "weixin.exe", "qq.exe", "tim.exe", "dingtalk.exe", "feishu.exe", "lark.exe",
            "code.exe", "devenv.exe", "idea64.exe", "obsidian.exe", "notion.exe",
            "wps.exe", "et.exe", "wpp.exe", "winword.exe", "excel.exe", "powerpnt.exe",
            "outlook.exe", "olk.exe", "teams.exe", "ms-teams.exe", "slack.exe", "discord.exe", "telegram.exe",
            "steam.exe", "steamwebhelper.exe"
        };

        private static readonly string[] ProtectedPathMarkers = new string[]
        {
            "\\huawei\\",
            "\\hwpcmod\\",
            "\\windows\\system32\\",
            "\\windows\\syswow64\\",
            "\\windows\\systemapps\\",
            "\\windows\\immersivecontrolpanel\\"
        };

        public static bool IsHardAllowedProcess(string exeName, string fullPath)
        {
            if (string.IsNullOrEmpty(exeName)) return true; // unreadable/elevated/system process
            if (ProtectedExes.Contains(exeName)) return true;
            if (exeName.StartsWith("hwmdc", StringComparison.OrdinalIgnoreCase) ||
                exeName.StartsWith("hwmirror", StringComparison.OrdinalIgnoreCase) ||
                exeName.StartsWith("pcmanager", StringComparison.OrdinalIgnoreCase) ||
                exeName.StartsWith("remotepc", StringComparison.OrdinalIgnoreCase))
                return true;

            if (!string.IsNullOrEmpty(fullPath))
            {
                string low = fullPath.ToLowerInvariant();
                for (int i = 0; i < ProtectedPathMarkers.Length; i++)
                {
                    if (low.IndexOf(ProtectedPathMarkers[i], StringComparison.Ordinal) >= 0)
                        return true;
                }
            }
            return false;
        }

        public static bool ChainHasProtectedHost(string chain)
        {
            if (string.IsNullOrEmpty(chain)) return false;
            string[] parts = chain.Split('|');
            for (int i = 0; i < parts.Length; i++)
            {
                string p = parts[i].Trim();
                if (p.Length == 0 || string.Equals(p, "msedgewebview2.exe", StringComparison.OrdinalIgnoreCase))
                    continue;
                if (ProtectedExes.Contains(p) ||
                    p.StartsWith("hw", StringComparison.OrdinalIgnoreCase) ||
                    p.StartsWith("pcmanager", StringComparison.OrdinalIgnoreCase) ||
                    p.StartsWith("mba", StringComparison.OrdinalIgnoreCase) ||
                    p.StartsWith("matebook", StringComparison.OrdinalIgnoreCase) ||
                    p.StartsWith("welook", StringComparison.OrdinalIgnoreCase) ||
                    p.StartsWith("hms", StringComparison.OrdinalIgnoreCase))
                    return true;
            }
            return false;
        }

        public static bool IsSafePopupGeometry(IntPtr hwnd, Native.RECT rect)
        {
            int w = rect.Right - rect.Left;
            int h = rect.Bottom - rect.Top;
            if (w <= 0 || h <= 0) return false;
            if (w < 60 || h < 40) return false; // tiny tooltips/status pills

            // Never close modal dialogs whose owner is disabled
            IntPtr owner = Native.GetWindow(hwnd, Native.GW_OWNER);
            if (owner != IntPtr.Zero && Native.IsWindow(owner) && !Native.IsWindowEnabled(owner))
                return false;

            // Never close fullscreen or large primary application windows
            Rectangle work = SystemInformation.WorkingArea;
            if (work.Width > 0 && work.Height > 0)
            {
                if (w >= work.Width * 0.65 && h >= work.Height * 0.65)
                    return false;
                long area = (long)w * h;
                long workArea = (long)work.Width * work.Height;
                if (area >= workArea * 0.55)
                    return false;
            }
            return true;
        }
    }

    sealed class Rule
    {
        public readonly string Proc;
        public readonly string Cls;
        public readonly string Title;
        private readonly Regex _proc;
        private readonly Regex _cls;
        private readonly Regex _title;

        public Rule(string proc, string cls, string title)
        {
            Proc = string.IsNullOrEmpty(proc) ? "*" : proc;
            Cls = string.IsNullOrEmpty(cls) ? "*" : cls;
            Title = string.IsNullOrEmpty(title) ? "*" : title;
            _proc = Wild(Proc);
            _cls = Wild(Cls);
            _title = Wild(Title);
        }

        private static Regex Wild(string pattern)
        {
            if (string.IsNullOrEmpty(pattern) || pattern == "*") return null;
            string s = Regex.Escape(pattern).Replace("\\*", ".*").Replace("\\?", ".");
            return new Regex("^" + s + "$", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);
        }

        public bool Matches(string proc, string cls, string title)
        {
            if (_proc != null && !_proc.IsMatch(proc ?? string.Empty)) return false;
            if (_cls != null && !_cls.IsMatch(cls ?? string.Empty)) return false;
            if (_title != null && !_title.IsMatch(title ?? string.Empty)) return false;
            return true;
        }
    }

    // Immutable rule snapshot swapped atomically so Worker() is 100% lock-free & race-free.
    sealed class RuleSnapshot
    {
        public readonly Rule[] Blacklist;
        public readonly Rule[] Aggressive;
        public readonly Rule[] Allowlist;
        public readonly string[] Keywords;

        public RuleSnapshot(List<Rule> blacklist, List<Rule> aggressive, List<Rule> allowlist, List<string> keywords)
        {
            Blacklist = blacklist.ToArray();
            Aggressive = aggressive.ToArray();
            Allowlist = allowlist.ToArray();
            Keywords = keywords.ToArray();
        }

        public bool IsAllowed(string proc, string cls, string title)
        {
            for (int i = 0; i < Allowlist.Length; i++)
                if (Allowlist[i].Matches(proc, cls, title)) return true;
            return false;
        }

        public bool MatchBlacklist(string proc, string cls, string title)
        {
            for (int i = 0; i < Blacklist.Length; i++)
                if (Blacklist[i].Matches(proc, cls, title)) return true;
            return false;
        }

        public bool MatchAggressive(string proc, string cls, string title)
        {
            for (int i = 0; i < Aggressive.Length; i++)
                if (Aggressive[i].Matches(proc, cls, title)) return true;
            return false;
        }

        public bool TitleHasKeyword(string title)
        {
            if (string.IsNullOrEmpty(title)) return false;
            for (int i = 0; i < Keywords.Length; i++)
            {
                string k = Keywords[i];
                if (k.Length > 0 && title.IndexOf(k, StringComparison.OrdinalIgnoreCase) >= 0)
                    return true;
            }
            return false;
        }
    }

    sealed class RuleSet
    {
        public readonly string Path;
        private RuleSnapshot _snapshot = new RuleSnapshot(new List<Rule>(), new List<Rule>(), new List<Rule>(), new List<string> { "广告" });

        public RuleSet(string path) { Path = path; }

        public RuleSnapshot Current { get { return Volatile.Read(ref _snapshot); } }

        public void Load()
        {
            try
            {
                if (!File.Exists(Path) || IsEmptyStubRulesFile(Path))
                    WriteDefault();

                var bl = new List<Rule>();
                var ag = new List<Rule>();
                var al = new List<Rule>();
                var kw = new List<string>();

                string section = "";
                string[] lines = ReadAllLinesShared(Path);
                for (int i = 0; i < lines.Length; i++)
                {
                    string line = lines[i].Trim();
                    if (line.Length == 0 || line.StartsWith("#")) continue;
                    if (line.StartsWith("[") && line.EndsWith("]"))
                    {
                        section = line.Substring(1, line.Length - 2).Trim().ToLowerInvariant();
                        continue;
                    }
                    if (section == "keywords")
                    {
                        string[] ks = line.Split(new char[] { ',', '，' }, StringSplitOptions.RemoveEmptyEntries);
                        for (int j = 0; j < ks.Length; j++)
                        {
                            string kk = ks[j].Trim();
                            if (kk.Length > 0) kw.Add(kk);
                        }
                        continue;
                    }
                    string[] parts = line.Split('|');
                    string proc = parts.Length > 0 ? parts[0].Trim() : "*";
                    string cls = parts.Length > 1 ? parts[1].Trim() : "*";
                    string title = parts.Length > 2 ? parts[2].Trim() : "*";
                    // Reject overly broad "*|*|*" blacklist/aggressive rules
                    if ((section == "blacklist" || section == "aggressive") && proc == "*" && cls == "*" && title == "*")
                        continue;
                    Rule r = new Rule(proc, cls, title);
                    if (section == "blacklist") bl.Add(r);
                    else if (section == "aggressive") ag.Add(r);
                    else if (section == "allowlist") al.Add(r);
                }
                if (kw.Count == 0) kw.Add("广告");

                Volatile.Write(ref _snapshot, new RuleSnapshot(bl, ag, al, kw));
                Log.Info("rules loaded bl=" + bl.Count + " ag=" + ag.Count + " al=" + al.Count + " kw=" + kw.Count);
            }
            catch (Exception ex)
            {
                Log.Info("rules load error: " + ex.GetType().Name + ": " + ex.Message);
            }
        }

        public static bool IsEmptyStubRulesFile(string filePath)
        {
            try
            {
                var fi = new FileInfo(filePath);
                if (!fi.Exists || fi.Length == 0) return true;
                if (fi.Length > 512) return false;
                string[] lines = ReadAllLinesShared(filePath);
                for (int i = 0; i < lines.Length; i++)
                {
                    string t = lines[i].Trim();
                    if (t.Length == 0 || t.StartsWith("#")) continue;
                    if (t.StartsWith("[") && t.EndsWith("]")) continue;
                    return false; // has at least one actual rule/keyword line
                }
                return true; // only empty headers/comments (legacy beta5/beta6 broken stub)
            }
            catch { return false; }
        }

        public static string[] ReadAllLinesShared(string filePath)
        {
            var list = new List<string>();
            using (var fs = new FileStream(filePath, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
            using (var sr = new StreamReader(fs, Encoding.UTF8, true))
            {
                string line;
                while ((line = sr.ReadLine()) != null) list.Add(line);
            }
            return list.ToArray();
        }

        public void WriteDefault()
        {
            try
            {
                string dir = System.IO.Path.GetDirectoryName(Path);
                if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
                File.WriteAllText(Path, BuildDefaultRulesText(), new UTF8Encoding(false));
                Log.Info("default rules written -> " + Path);
            }
            catch (Exception ex)
            {
                Log.Info("write default rules failed: " + ex.Message);
            }
        }

        public static string BuildDefaultRulesText()
        {
            var sb = new StringBuilder();
            sb.AppendLine("# HwPcMod PopupGuard v2 rules");
            sb.AppendLine("# format: process|window-class|title  (wildcards * and ? supported)");
            sb.AppendLine("# Note: Huawei PCManager / Collaboration / Windows Shell are permanently protected.");
            sb.AppendLine("[blacklist]");
            sb.AppendLine("Bandizip.exe|BandizipAdWnd|*");
            sb.AppendLine("wpsnotify.exe|*|*");
            sb.AppendLine("wpscenter.exe|*|*热点*");
            sb.AppendLine("wpscenter.exe|*|*推荐*");
            sb.AppendLine("wpscenter.exe|*|*广告*");
            sb.AppendLine("wpscenter.exe|*|*会员*");
            sb.AppendLine("SohuNews.exe|*|*");
            sb.AppendLine("SGPicFaceTp.exe|*|*");
            sb.AppendLine("SGTool.exe|*|*推荐*");
            sb.AppendLine("SogouCloud.exe|*|*推荐*");
            sb.AppendLine("SogouComMgr.exe|*|*推荐*");
            sb.AppendLine("2345PicViewer.exe|*|*资讯*");
            sb.AppendLine("2345Explorer.exe|*|*热点*");
            sb.AppendLine("2345MPCSafe.exe|*|*推荐*");
            sb.AppendLine("2345MiniPage.exe|*|*");
            sb.AppendLine("MiniNews.exe|*|*");
            sb.AppendLine("FlashHelperService.exe|*|*");
            sb.AppendLine("FFNews.exe|*|*");
            sb.AppendLine("Thunder.exe|XLUEModalHostWnd|*推荐*");
            sb.AppendLine("Thunder.exe|*|*精选*");
            sb.AppendLine("Xmp.exe|*|*推荐*");
            sb.AppendLine("Xmp.exe|*|*资讯*");
            sb.AppendLine("QiyiService.exe|*|*");
            sb.AppendLine("QyFragment.exe|*|*");
            sb.AppendLine("QQLive.exe|*|*精选*");
            sb.AppendLine("QQLive.exe|*|*推荐*");
            sb.AppendLine("QQMicroUpdate.exe|*|*推荐*");
            sb.AppendLine("YoukuMediaCenter.exe|*|*");
            sb.AppendLine("iku.exe|*|*推荐*");
            sb.AppendLine("KuGou.exe|*|*精选*");
            sb.AppendLine("KuGou.exe|*|*推荐*");
            sb.AppendLine("KGService.exe|*|*");
            sb.AppendLine("kwmusic.exe|*|*推荐*");
            sb.AppendLine("CloudMusic.exe|*|*推广*");
            sb.AppendLine("BaiduNetdisk.exe|*|*会员*");
            sb.AppendLine("BaiduNetdisk.exe|*|*活动*");
            sb.AppendLine("BaiduNetdisk.exe|*|*推广*");
            sb.AppendLine("yundetectservice.exe|*|*");
            sb.AppendLine("QuarkCloudDrive.exe|*|*弹窗*");
            sb.AppendLine("QuarkCloudDrive.exe|*|*推广*");
            sb.AppendLine("QuarkCloudDrive.exe|*|*会员*");
            sb.AppendLine("360News.exe|*|*");
            sb.AppendLine("360Mini.exe|*|*");
            sb.AppendLine("360DayPop.exe|*|*");
            sb.AppendLine("360tray.exe|*|*热点*");
            sb.AppendLine("360tray.exe|*|*资讯*");
            sb.AppendLine("ludashi*.exe|*|*热点*");
            sb.AppendLine("ludashi*.exe|*|*资讯*");
            sb.AppendLine("ComputerZ_CN.exe|*|*资讯*");
            sb.AppendLine("ComputerZService.exe|*|*");
            sb.AppendLine("DriverTalent*.exe|*|*推荐*");
            sb.AppendLine("DriverLife*.exe|*|*推荐*");
            sb.AppendLine("360DrvMgr.exe|*|*推荐*");
            sb.AppendLine("WorkBuddy.exe|*|*广告*");
            sb.AppendLine("WorkBuddy.exe|*|*推广*");
            sb.AppendLine("msedgewebview2.exe|*|*广告*");
            sb.AppendLine("msedgewebview2.exe|*|*推广*");
            sb.AppendLine("*|*AdPopup*|*");
            sb.AppendLine("*|*NewsPop*|*");
            sb.AppendLine("*|*MiniNews*|*");
            sb.AppendLine("*|*ToastAd*|*");
            sb.AppendLine("[aggressive]");
            sb.AppendLine("QuarkCloudDrive.exe|*|*推荐*");
            sb.AppendLine("Bilibili.exe|*|*推广*");
            sb.AppendLine("WorkBuddy.exe|*|*弹窗*");
            sb.AppendLine("[allowlist]");
            sb.AppendLine("explorer.exe|*|*");
            sb.AppendLine("PCManager.exe|*|*");
            sb.AppendLine("HwMdcUI.exe|*|*");
            sb.AppendLine("HwMdcCenter.exe|*|*");
            sb.AppendLine("HwMirror.exe|*|*");
            sb.AppendLine("HwMirrorDragDropWnd.exe|*|*");
            sb.AppendLine("MBAMessageCenter.exe|*|*");
            sb.AppendLine("MessageCenterUI.exe|*|*");
            sb.AppendLine("HwShareUI.exe|*|*");
            sb.AppendLine("HwTransferStation.exe|*|*");
            sb.AppendLine("HiConnectivityService.exe|*|*");
            sb.AppendLine("HwDistributedMainService.exe|*|*");
            sb.AppendLine("PcOptimizationCenter.exe|*|*");
            sb.AppendLine("HwSettings.exe|*|*");
            sb.AppendLine("HwSoundUI.exe|*|*");
            sb.AppendLine("PopupGuardRecords.exe|*|*");
            sb.AppendLine("chrome.exe|*|*");
            sb.AppendLine("msedge.exe|*|*");
            sb.AppendLine("firefox.exe|*|*");
            sb.AppendLine("WeChat.exe|*|*");
            sb.AppendLine("Weixin.exe|*|*");
            sb.AppendLine("QQ.exe|*|*");
            sb.AppendLine("[keywords]");
            sb.AppendLine("广告,推广,优惠,红包,抽奖,福利,限时,免费领取,弹窗,赞助,商务合作,惊喜礼包,今日热点,每日资讯,精品推荐");
            return sb.ToString();
        }
    }

    // Read-only consumer of Huawei PCManager's native manual popup list (PopWndHand.ini).
    // NEVER writes back to PopWndHand.ini or pop.log (avoids locking/corrupting PcOptimizationCenter.exe).
    sealed class CustomRule
    {
        public string Exe;
        public string Cls;
        public int Width;
        public int Height;

        public bool Matches(string cls, int w, int h)
        {
            if (string.IsNullOrEmpty(Exe)) return false;
            if (!string.IsNullOrEmpty(Cls) && !string.Equals(Cls, cls, StringComparison.OrdinalIgnoreCase))
                return false;
            if (Width <= 0 || Height <= 0 || w <= 0 || h <= 0) return false;
            int tolW = Math.Max(20, Width / 8);
            int tolH = Math.Max(20, Height / 8);
            return Math.Abs(Width - w) <= tolW && Math.Abs(Height - h) <= tolH;
        }
    }

    sealed class CustomRuleSet
    {
        private const string ConfigDir = @"C:\ProgramData\Comms\PCManager\pcoptimization\PopUpBlockingConfig\PopWndTrackerLog";
        private const string HandPath = @"C:\ProgramData\Comms\PCManager\pcoptimization\PopUpBlockingConfig\PopWndHand.ini";

        private CustomRule[] _rules = new CustomRule[0];
        private DateTime _stamp = DateTime.MinValue;
        private int _lastCount = -1;

        public void LoadIfChanged()
        {
            DateTime s = ComputeStamp();
            if (s == _stamp) return;
            _stamp = s;
            Load();
        }

        private static DateTime ComputeStamp()
        {
            DateTime max = DateTime.MinValue;
            try
            {
                if (File.Exists(HandPath))
                {
                    DateTime t = File.GetLastWriteTimeUtc(HandPath);
                    if (t > max) max = t;
                }
                if (Directory.Exists(ConfigDir))
                {
                    string[] files = Directory.GetFiles(ConfigDir, "pop*.log");
                    for (int i = 0; i < files.Length && i < 64; i++)
                    {
                        DateTime t = File.GetLastWriteTimeUtc(files[i]);
                        if (t > max) max = t;
                    }
                }
            }
            catch { }
            return max;
        }

        public void Load()
        {
            var next = new List<CustomRule>();
            try
            {
                if (!File.Exists(HandPath))
                {
                    Volatile.Write(ref _rules, new CustomRule[0]);
                    return;
                }

                var tracker = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
                if (Directory.Exists(ConfigDir))
                {
                    string[] files = Directory.GetFiles(ConfigDir, "pop*.log");
                    for (int i = 0; i < files.Length && i < 64; i++)
                    {
                        string text = ReadTextShared(files[i]);
                        if (text.Length == 0) continue;
                        foreach (Match m in Regex.Matches(text, @"(?ms)^\[([^\]]+)\]\s*(.*?)(?=^\[|\z)"))
                        {
                            string key = m.Groups[1].Value.Trim();
                            if (!key.Equals("PWTracker", StringComparison.OrdinalIgnoreCase))
                                tracker[key] = m.Groups[2].Value;
                        }
                    }
                }

                var dedup = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
                string handText = ReadTextShared(HandPath);
                foreach (Match m in Regex.Matches(handText, @"(?ms)^\[([^\]]+)\]\s*(.*?)(?=^\[|\z)"))
                {
                    string key = m.Groups[1].Value.Trim();
                    string body = m.Groups[2].Value;
                    // Only honor explicit active manual blocks (userwhite=0 and auto=1)
                    if (Value(body, "userwhite") != "0" || Value(body, "auto") != "1") continue;

                    Match km = Regex.Match(key, @"^[0-9a-fA-F]{32}_(.+)_[^_]+_Hand$");
                    if (!km.Success) continue;

                    string tbody;
                    tracker.TryGetValue(key, out tbody);
                    if (tbody == null) tbody = string.Empty;

                    string path = Value(tbody, "path").Trim().Trim('"');
                    string cls = Value(tbody, "winclass");
                    int w = IntValue(tbody, "winWidth");
                    int h = IntValue(tbody, "winHeight");
                    Match sz = Regex.Match(Value(body, "info"), @"(\d+)_(\d+)");
                    if (w <= 0 && sz.Success) int.TryParse(sz.Groups[1].Value, out w);
                    if (h <= 0 && sz.Success) int.TryParse(sz.Groups[2].Value, out h);
                    if (w <= 0 || h <= 0) continue;

                    string exe = ResolveExe(km.Groups[1].Value, path, Value(tbody, "CmdParam"));
                    if (string.IsNullOrEmpty(exe) || SafetyShield.IsHardAllowedProcess(exe, path)) continue;
                    // Require window class if exe is generic host like msedgewebview2
                    if (string.Equals(exe, "msedgewebview2.exe", StringComparison.OrdinalIgnoreCase) && string.IsNullOrEmpty(cls)) continue;

                    string sig = exe + "|" + cls + "|" + w + "x" + h;
                    if (dedup.Add(sig))
                    {
                        next.Add(new CustomRule { Exe = exe, Cls = cls, Width = w, Height = h });
                        if (next.Count >= 100) break;
                    }
                }
            }
            catch (Exception ex)
            {
                Log.Info("custom rules load error: " + ex.Message);
            }

            Volatile.Write(ref _rules, next.ToArray());
            if (next.Count != _lastCount)
            {
                _lastCount = next.Count;
                Log.Info("native manual rules loaded=" + next.Count);
            }
        }

        public bool Match(string proc, string cls, int w, int h)
        {
            CustomRule[] snap = Volatile.Read(ref _rules);
            if (snap == null || snap.Length == 0) return false;
            for (int i = 0; i < snap.Length; i++)
            {
                if (string.Equals(snap[i].Exe, proc, StringComparison.OrdinalIgnoreCase) &&
                    snap[i].Matches(cls, w, h))
                    return true;
            }
            return false;
        }

        private static string ReadTextShared(string file)
        {
            try
            {
                byte[] bytes;
                using (var fs = new FileStream(file, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
                {
                    if (fs.Length <= 0 || fs.Length > 2 * 1024 * 1024) return string.Empty;
                    bytes = new byte[(int)fs.Length];
                    int read = 0;
                    while (read < bytes.Length)
                    {
                        int n = fs.Read(bytes, read, bytes.Length - read);
                        if (n <= 0) break;
                        read += n;
                    }
                }
                if (bytes.Length >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF)
                    return Encoding.UTF8.GetString(bytes, 3, bytes.Length - 3);
                if (bytes.Length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE)
                    return Encoding.Unicode.GetString(bytes, 2, bytes.Length - 2);
                int nulls = 0;
                for (int i = 0; i < bytes.Length && i < 64; i++) if (bytes[i] == 0) nulls++;
                if (nulls > 16) return Encoding.Unicode.GetString(bytes);
                try { return new UTF8Encoding(false, true).GetString(bytes); }
                catch
                {
                    int cp = (int)Native.GetACP();
                    return Encoding.GetEncoding(cp > 0 ? cp : 936).GetString(bytes);
                }
            }
            catch { return string.Empty; }
        }

        private static string Value(string body, string key)
        {
            Match m = Regex.Match(body, "(?mi)^" + Regex.Escape(key) + @"\s*=\s*(.*)$");
            return m.Success ? m.Groups[1].Value.Trim() : string.Empty;
        }

        private static int IntValue(string body, string key)
        {
            int n;
            return int.TryParse(Value(body, key), out n) ? n : 0;
        }

        private static string ResolveExe(string fallbackName, string path, string cmd)
        {
            Match wv = Regex.Match(cmd ?? string.Empty, @"--webview-exe-name=([^\s""]+)", RegexOptions.IgnoreCase);
            if (wv.Success) return NormalizeExe(wv.Groups[1].Value);
            if (!string.IsNullOrEmpty(path))
            {
                try
                {
                    string f = Path.GetFileName(path);
                    if (!string.IsNullOrEmpty(f)) return NormalizeExe(f);
                }
                catch { }
            }
            return NormalizeExe(fallbackName);
        }

        private static string NormalizeExe(string name)
        {
            name = (name ?? string.Empty).Trim().Trim('"').ToLowerInvariant();
            if (name.Length == 0) return string.Empty;
            if (name.IndexOf('.') < 0) name += ".exe";
            return name;
        }
    }

    static class Store
    {
        public const string KeyPath = @"Software\Huawei\PCManager\PCOptimization";

        public static int ReadMode()
        {
            try
            {
                using (RegistryKey k = Registry.CurrentUser.OpenSubKey(KeyPath, false))
                {
                    if (k == null) return -1;
                    object normal = k.GetValue("PopUpBlockingStatus");
                    object power = k.GetValue("PowerfulModeStatus");
                    if (normal == null && power == null) return -1;
                    if (power != null && Convert.ToInt32(power) == 1) return 2;
                    if (normal != null && Convert.ToInt32(normal) == 1) return 1;
                    return 0;
                }
            }
            catch { return -1; }
        }

        public static void WriteMode(int mode)
        {
            try
            {
                using (RegistryKey k = Registry.CurrentUser.CreateSubKey(KeyPath))
                {
                    if (k == null) return;
                    if (mode == 0)
                    {
                        k.SetValue("PopUpBlockingStatus", 0, RegistryValueKind.DWord);
                        k.SetValue("PowerfulModeStatus", 0, RegistryValueKind.DWord);
                    }
                    else if (mode == 1)
                    {
                        k.SetValue("PopUpBlockingStatus", 1, RegistryValueKind.DWord);
                        k.SetValue("PowerfulModeStatus", 0, RegistryValueKind.DWord);
                    }
                    else
                    {
                        k.SetValue("PopUpBlockingStatus", 1, RegistryValueKind.DWord);
                        k.SetValue("PowerfulModeStatus", 1, RegistryValueKind.DWord);
                    }
                }
            }
            catch { }
        }

        public static int ReadBlockedTimes()
        {
            try
            {
                using (RegistryKey k = Registry.CurrentUser.OpenSubKey(KeyPath, false))
                {
                    if (k == null) return 0;
                    object v = k.GetValue("BlockedTimes");
                    return v != null ? Convert.ToInt32(v) : 0;
                }
            }
            catch { return 0; }
        }

        public static void IncrementBlocked()
        {
            try
            {
                using (RegistryKey k = Registry.CurrentUser.CreateSubKey(KeyPath))
                {
                    if (k == null) return;
                    object v = k.GetValue("BlockedTimes");
                    int cur = v != null ? Convert.ToInt32(v) : 0;
                    k.SetValue("BlockedTimes", cur + 1, RegistryValueKind.DWord);
                    k.SetValue("LastBlockedTime", DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss"), RegistryValueKind.String);
                }
            }
            catch { }
        }
    }

    static class Config
    {
        private static Dictionary<string, string> _values;

        public static bool Silent { get { return GetBool("silent", true); } }

        public static string Get(string key, string def)
        {
            Ensure();
            string v;
            return _values.TryGetValue(key, out v) ? v : def;
        }

        public static bool GetBool(string key, bool def)
        {
            string s = Get(key, null);
            if (s == null) return def;
            s = s.Trim();
            if (s == "1" || s.Equals("true", StringComparison.OrdinalIgnoreCase) || s.Equals("yes", StringComparison.OrdinalIgnoreCase)) return true;
            if (s == "0" || s.Equals("false", StringComparison.OrdinalIgnoreCase) || s.Equals("no", StringComparison.OrdinalIgnoreCase)) return false;
            return def;
        }

        private static void Ensure()
        {
            if (_values != null) return;
            _values = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            try
            {
                string path = Path.Combine(Log.Dir, "config.ini");
                if (!File.Exists(path))
                {
                    File.WriteAllText(path, "silent=true\r\nmigrated_v2=1\r\n", new UTF8Encoding(false));
                    _values["silent"] = "true";
                    _values["migrated_v2"] = "1";
                    return;
                }
                string[] lines = RuleSet.ReadAllLinesShared(path);
                for (int i = 0; i < lines.Length; i++)
                {
                    string t = lines[i].Trim();
                    if (t.Length == 0 || t.StartsWith("#") || t.StartsWith(";")) continue;
                    int eq = t.IndexOf('=');
                    if (eq > 0) _values[t.Substring(0, eq).Trim()] = t.Substring(eq + 1).Trim();
                }
                // One-time upgrade from legacy beta5/beta6 default ("silent=false" without migrated_v2) -> silent=true
                if (!_values.ContainsKey("migrated_v2"))
                {
                    _values["silent"] = "true";
                    _values["migrated_v2"] = "1";
                    try { File.WriteAllText(path, "silent=true\r\nmigrated_v2=1\r\n", new UTF8Encoding(false)); } catch { }
                }
            }
            catch { }
        }
    }

    sealed class GuardEngine
    {
        private readonly RuleSet _rules;
        private readonly CustomRuleSet _custom;
        private readonly object _queueLock = new object();
        private readonly Queue<IntPtr> _queue = new Queue<IntPtr>();
        private readonly HashSet<IntPtr> _queued = new HashSet<IntPtr>();
        private readonly Dictionary<IntPtr, DateTime> _recentHandled = new Dictionary<IntPtr, DateTime>();
        private readonly AutoResetEvent _signal = new AutoResetEvent(false);
        private Thread _worker;
        private Native.WinEventDelegate _delegate;
        private IntPtr _hook;
        private volatile bool _running;
        private volatile int _mode;
        private static readonly uint _ownPid = Native.GetCurrentProcessId();

        // Specific ad-only class/process tokens (never ambiguous substrings like "ad" that match "Pad"/"Audio")
        private static readonly string[] AdTokens = new string[]
        {
            "adpopup", "adwnd", "advert", "mininews", "newspop", "daypop", "toastad", "popad", "promownd", "adbanner"
        };

        public int Mode
        {
            get { return _mode; }
            set { _mode = value; }
        }

        public GuardEngine(RuleSet rules, CustomRuleSet custom, int mode)
        {
            _rules = rules;
            _custom = custom;
            _mode = mode;
        }

        public void Start()
        {
            _running = true;
            _delegate = OnWinEvent;
            _hook = Native.SetWinEventHook(
                Native.EVENT_OBJECT_SHOW,
                Native.EVENT_OBJECT_SHOW,
                IntPtr.Zero,
                _delegate,
                0,
                0,
                Native.WINEVENT_OUTOFCONTEXT | Native.WINEVENT_SKIPOWNPROCESS);
            _worker = new Thread(Worker) { IsBackground = true, Name = "PopupGuardWorker" };
            _worker.Start();
            Log.Info("engine v2 started mode=" + _mode + " hook=" + _hook.ToString("X"));
        }

        public void Stop()
        {
            _running = false;
            if (_hook != IntPtr.Zero)
            {
                try { Native.UnhookWinEvent(_hook); } catch { }
                _hook = IntPtr.Zero;
            }
            try { _signal.Set(); } catch { }
            if (_worker != null)
            {
                try { _worker.Join(1000); } catch { }
                _worker = null;
            }
            Log.Info("engine v2 stopped");
        }

        private void OnWinEvent(IntPtr hWinEventHook, uint eventType, IntPtr hwnd, int idObject, int idChild, uint dwEventThread, uint dwmsEventTime)
        {
            // Strict top-level window filter: drop 99%+ of child control/caret/tooltip/menu noise immediately!
            if (!_running || hwnd == IntPtr.Zero || idObject != 0 || idChild != 0) return;
            if (_mode == 0) return;
            lock (_queueLock)
            {
                if (!_queued.Add(hwnd)) return;
                if (_queue.Count >= 256)
                {
                    IntPtr dropped = _queue.Dequeue();
                    _queued.Remove(dropped);
                }
                _queue.Enqueue(hwnd);
            }
            try { _signal.Set(); } catch { }
        }

        private void Worker()
        {
            while (_running)
            {
                IntPtr hwnd = IntPtr.Zero;
                bool has = false;
                lock (_queueLock)
                {
                    if (_queue.Count > 0)
                    {
                        hwnd = _queue.Dequeue();
                        _queued.Remove(hwnd);
                        has = true;
                    }
                }
                if (!has)
                {
                    try { _signal.WaitOne(500); } catch { }
                    continue;
                }
                try { Evaluate(hwnd); }
                catch (Exception ex) { Log.Info("evaluate error: " + ex.GetType().Name + ": " + ex.Message); }
            }
        }

        private bool IsRecentlyHandled(IntPtr hwnd)
        {
            DateTime now = DateTime.UtcNow;
            DateTime prev;
            if (_recentHandled.TryGetValue(hwnd, out prev) && (now - prev).TotalSeconds < 5.0)
                return true;
            if (_recentHandled.Count > 256)
            {
                var expired = new List<IntPtr>();
                foreach (var kv in _recentHandled)
                    if ((now - kv.Value).TotalSeconds >= 10.0) expired.Add(kv.Key);
                for (int i = 0; i < expired.Count; i++) _recentHandled.Remove(expired[i]);
            }
            return false;
        }

        private void Evaluate(IntPtr hwnd)
        {
            int mode = _mode;
            if (mode == 0) return;
            if (!Native.IsWindow(hwnd) || !Native.IsWindowVisible(hwnd)) return;
            if (Native.GetAncestor(hwnd, Native.GA_ROOT) != hwnd) return;
            if (IsRecentlyHandled(hwnd)) return;

            uint pid;
            Native.GetWindowThreadProcessId(hwnd, out pid);
            if (pid == 0 || pid == _ownPid) return;
            if (!Native.IsSameSession(pid)) return;

            // Fast cached process check BEFORE ever sending WM_GETTEXT!
            Native.ProcInfo proc = Native.GetProcessInfo(pid);
            if (proc.HardAllowed) return;

            Native.RECT rect;
            if (!Native.GetWindowRect(hwnd, out rect)) return;
            if (!SafetyShield.IsSafePopupGeometry(hwnd, rect)) return;

            string cls = Native.GetClass(hwnd);
            string title = Native.GetTitle(hwnd);
            if (string.IsNullOrEmpty(cls) && string.IsNullOrEmpty(title)) return;

            RuleSnapshot snap = _rules.Current;
            if (snap.IsAllowed(proc.Name, cls, title)) return;

            int w = rect.Right - rect.Left;
            int h = rect.Bottom - rect.Top;
            string reason = null;

            if (_custom.Match(proc.Name, cls, w, h))
                reason = "pcmanager-manual";
            else if (snap.MatchBlacklist(proc.Name, cls, title))
                reason = "blacklist";
            else if (mode == 2 && snap.MatchAggressive(proc.Name, cls, title))
                reason = "aggressive-rule";
            else if (mode == 2)
            {
                string detail;
                int score = SafeHeuristicScore(snap, hwnd, proc.Name, proc.Path, cls, title, rect, out detail);
                if (score >= 7) reason = "heuristic(" + score + ":" + detail + ")";
            }

            if (reason == null) return;

            _recentHandled[hwnd] = DateTime.UtcNow;
            string msg = string.Format("mode={0} pid={1} proc={2} class={3} title={4} rect={5},{6},{7},{8} reason={9}",
                mode, pid, proc.Name, cls, title, rect.Left, rect.Top, w, h, reason);
            Log.Block(msg);
            Store.IncrementBlocked();
            DismissWindow(hwnd, pid, cls);
        }

        private static int SafeHeuristicScore(RuleSnapshot snap, IntPtr hwnd, string name, string path, string cls, string title, Native.RECT rect, out string detail)
        {
            int score = 0;
            var tags = new List<string>();
            bool hasAdSignal = false;

            if (snap.TitleHasKeyword(title))
            {
                score += 4;
                hasAdSignal = true;
                tags.Add("keyword");
            }

            string lowName = (name ?? string.Empty).ToLowerInvariant();
            string lowCls = (cls ?? string.Empty).ToLowerInvariant();
            for (int i = 0; i < AdTokens.Length; i++)
            {
                if (lowName.IndexOf(AdTokens[i], StringComparison.Ordinal) >= 0 ||
                    lowCls.IndexOf(AdTokens[i], StringComparison.Ordinal) >= 0)
                {
                    score += 3;
                    hasAdSignal = true;
                    tags.Add("adtoken");
                    break;
                }
            }

            // Require at least one explicit ad signal (keyword or ad-specific token) before heuristic can ever trigger
            if (!hasAdSignal)
            {
                detail = string.Empty;
                return 0;
            }

            int ex = Native.GetWindowLong(hwnd, Native.GWL_EXSTYLE);
            if ((ex & Native.WS_EX_TOPMOST) != 0) { score++; tags.Add("topmost"); }
            if ((ex & Native.WS_EX_TOOLWINDOW) != 0) { score++; tags.Add("toolwindow"); }
            if ((ex & Native.WS_EX_NOACTIVATE) != 0) { score++; tags.Add("noactivate"); }
            if (Native.GetWindow(hwnd, Native.GW_OWNER) == IntPtr.Zero) { score++; tags.Add("noowner"); }

            Rectangle work = SystemInformation.WorkingArea;
            int w = rect.Right - rect.Left;
            int h = rect.Bottom - rect.Top;
            if (work.Width > 0 && work.Height > 0 && w <= work.Width * 0.45 && h <= work.Height * 0.45)
            {
                score++;
                tags.Add("small");
                // Bottom-right corner toast bonus
                if (rect.Right >= work.Right - 40 && rect.Bottom >= work.Bottom - 40)
                {
                    score++;
                    tags.Add("corner");
                }
            }

            string lowPath = (path ?? string.Empty).ToLowerInvariant();
            if (lowPath.IndexOf("\\temp\\", StringComparison.Ordinal) >= 0)
            {
                score++;
                tags.Add("temp");
            }

            detail = string.Join(",", tags.ToArray());
            return score;
        }

        private static void DismissWindow(IntPtr hwnd, uint expectedPid, string expectedCls)
        {
            try { Native.PostMessage(hwnd, Native.WM_CLOSE, IntPtr.Zero, IntPtr.Zero); } catch { }
            for (int i = 0; i < 6; i++)
            {
                Thread.Sleep(20);
                if (!Native.IsWindow(hwnd) || !Native.IsWindowVisible(hwnd)) return;
            }
            // Stubborn borderless ad windows that ignore WM_CLOSE: re-verify identity, then hide asynchronously
            try
            {
                uint pid;
                Native.GetWindowThreadProcessId(hwnd, out pid);
                if (pid == expectedPid && Native.IsWindow(hwnd) && Native.IsWindowVisible(hwnd) &&
                    string.Equals(Native.GetClass(hwnd), expectedCls, StringComparison.Ordinal))
                {
                    Native.ShowWindowAsync(hwnd, Native.SW_HIDE);
                }
            }
            catch { }
        }
    }

    static class Log
    {
        private static readonly object _lock = new object();
        private static string _dir;
        private static string _blockPath;

        public static void OverrideDir(string customDir)
        {
            if (string.IsNullOrWhiteSpace(customDir)) return;
            Directory.CreateDirectory(customDir);
            _dir = customDir;
            _blockPath = Path.Combine(customDir, "blocked.log");
        }

        public static string Dir
        {
            get
            {
                if (_dir != null) return _dir;
                string d = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), @"HwPcMod\popupguard");
                try { Directory.CreateDirectory(d); } catch { }
                _dir = d;
                _blockPath = Path.Combine(d, "blocked.log");
                return _dir;
            }
        }

        public static string BlockPath { get { string unused = Dir; return _blockPath; } }
        public static string RulesPath { get { return Path.Combine(Dir, "rules.txt"); } }
        public static string InfoPath { get { return Path.Combine(Dir, "guard.log"); } }

        public static void Info(string msg) { Append(InfoPath, msg); }
        public static void Block(string msg)
        {
            Append(BlockPath, msg);
            Append(InfoPath, "BLOCK " + msg);
        }

        private static void Append(string path, string msg)
        {
            try
            {
                lock (_lock)
                {
                    try
                    {
                        if (File.Exists(path) && new FileInfo(path).Length > 524288)
                        {
                            string prev = path + ".1";
                            if (File.Exists(prev)) File.Delete(prev);
                            File.Move(path, prev);
                        }
                    }
                    catch { }
                    string line = DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss.fff") + " " + msg + Environment.NewLine;
                    byte[] bytes = new UTF8Encoding(false).GetBytes(line);
                    using (var fs = new FileStream(path, FileMode.Append, FileAccess.Write, FileShare.ReadWrite))
                    {
                        fs.Write(bytes, 0, bytes.Length);
                    }
                }
            }
            catch { }
        }
    }

    sealed class GuardContext : ApplicationContext
    {
        private readonly NotifyIcon _tray;
        private readonly GuardEngine _engine;
        private readonly RuleSet _rules;
        private readonly CustomRuleSet _custom;
        private readonly System.Windows.Forms.Timer _timer;
        private readonly bool _silent;
        private readonly bool _modeFixed;
        private int _mode;
        private DateTime _rulesStamp;

        public GuardContext(int forceMode)
        {
            _silent = Config.Silent;
            _modeFixed = (forceMode >= 0 && forceMode <= 2);
            _rules = new RuleSet(Log.RulesPath);
            _rules.Load();
            _rulesStamp = RulesStamp();
            _custom = new CustomRuleSet();
            _custom.LoadIfChanged();

            int mode = _modeFixed ? forceMode : Store.ReadMode();
            if (mode < 0)
            {
                mode = 1;
                Store.WriteMode(1);
            }
            _mode = mode;

            _engine = new GuardEngine(_rules, _custom, _mode);
            _engine.Start();

            if (!_silent)
            {
                try
                {
                    var menu = new ContextMenuStrip();
                    var mNormal = new ToolStripMenuItem("普通模式");
                    var mPower = new ToolStripMenuItem("强力模式");
                    var mOff = new ToolStripMenuItem("关闭拦截");
                    mNormal.Click += delegate { SetMode(1); };
                    mPower.Click += delegate { SetMode(2); };
                    mOff.Click += delegate { SetMode(0); };
                    menu.Items.Add(mNormal);
                    menu.Items.Add(mPower);
                    menu.Items.Add(mOff);
                    menu.Items.Add(new ToolStripSeparator());
                    var mRec = new ToolStripMenuItem("拦截记录 / 规则管理");
                    mRec.Click += delegate { LaunchRecords(); };
                    menu.Items.Add(mRec);
                    menu.Items.Add(new ToolStripSeparator());
                    var mExit = new ToolStripMenuItem("退出");
                    mExit.Click += delegate { ExitGuard(); };
                    menu.Items.Add(mExit);

                    _tray = new NotifyIcon
                    {
                        Icon = SystemIcons.Shield,
                        Text = "HwPcMod 弹窗拦截",
                        ContextMenuStrip = menu,
                        Visible = true
                    };
                    _tray.DoubleClick += delegate { LaunchRecords(); };
                    UpdateMenu();
                }
                catch (Exception ex)
                {
                    Log.Info("tray init skipped: " + ex.Message);
                }
            }

            _timer = new System.Windows.Forms.Timer { Interval = 2500 };
            _timer.Tick += delegate { Poll(); };
            _timer.Start();

            SystemEvents.SessionEnding += OnSessionEnding;
            Log.Info("guard v2 context ready mode=" + _mode + " silent=" + _silent);
        }

        private void OnSessionEnding(object sender, SessionEndingEventArgs e)
        {
            ExitGuard();
        }

        private void SetMode(int mode)
        {
            _mode = mode;
            if (!_modeFixed) Store.WriteMode(mode);
            _engine.Mode = mode;
            UpdateMenu();
            Log.Info("mode set to " + mode);
        }

        private void UpdateMenu()
        {
            try
            {
                if (_tray == null || _tray.ContextMenuStrip == null) return;
                var items = _tray.ContextMenuStrip.Items;
                ((ToolStripMenuItem)items[0]).Checked = (_mode == 1);
                ((ToolStripMenuItem)items[1]).Checked = (_mode == 2);
                ((ToolStripMenuItem)items[2]).Checked = (_mode == 0);
                string t = "HwPcMod 弹窗拦截 (已拦截 " + Store.ReadBlockedTimes() + ")";
                if (t.Length > 63) t = t.Substring(0, 63);
                _tray.Text = t;
            }
            catch { }
        }

        private void Poll()
        {
            try
            {
                _custom.LoadIfChanged();
                DateTime stamp = RulesStamp();
                if (stamp != _rulesStamp)
                {
                    _rulesStamp = stamp;
                    _rules.Load();
                }
                if (!_modeFixed)
                {
                    int regMode = Store.ReadMode();
                    if (regMode >= 0 && regMode != _mode)
                    {
                        _mode = regMode;
                        _engine.Mode = regMode;
                        Log.Info("external mode change to " + regMode);
                    }
                }
                if (_tray != null) UpdateMenu();
            }
            catch (Exception ex)
            {
                Log.Info("poll error: " + ex.Message);
            }
        }

        private static DateTime RulesStamp()
        {
            try { return File.Exists(Log.RulesPath) ? File.GetLastWriteTimeUtc(Log.RulesPath) : DateTime.MinValue; }
            catch { return DateTime.MinValue; }
        }

        private static void LaunchRecords()
        {
            try
            {
                string recExe = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "PopupGuardRecords.exe");
                if (File.Exists(recExe))
                    Process.Start(new ProcessStartInfo(recExe) { UseShellExecute = true });
            }
            catch { }
        }

        private void ExitGuard()
        {
            try { SystemEvents.SessionEnding -= OnSessionEnding; } catch { }
            try { if (_timer != null) _timer.Stop(); } catch { }
            try { if (_engine != null) _engine.Stop(); } catch { }
            try
            {
                if (_tray != null)
                {
                    _tray.Visible = false;
                    _tray.Dispose();
                }
            }
            catch { }
            ExitThread();
        }
    }
}
