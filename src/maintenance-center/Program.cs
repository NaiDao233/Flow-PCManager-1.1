// 华为电脑管家流光版 1.1 · 原生瞬启 Fluent WPF 维护中心
// Zero external dependencies (.NET Framework 4.8 built into Windows 10/11), ~60 KB native exe.
// Instant launch, embedded requireAdministrator UAC manifest & icon, async non-blocking operations.

using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Management;
using System.Net.NetworkInformation;
using System.Reflection;
using System.Runtime.InteropServices;
using System.ServiceProcess;
using System.Text;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Markup;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Media.Imaging;
using Microsoft.Win32;

[assembly: AssemblyTitle("华为电脑管家流光版 1.1 维护中心")]
[assembly: AssemblyDescription("华为电脑管家流光版 1.1 本地维护、通道管理、流畅度优化与诊断工具")]
[assembly: AssemblyProduct("华为电脑管家流光版 1.1")]
[assembly: AssemblyVersion("1.1.10.0")]
[assembly: AssemblyFileVersion("1.1.10.0")]

namespace HwPcModMaintenance
{
    internal sealed class HealthData
    {
        public bool PcmInstalled;
        public int SvcRunning;
        public int SvcTotal = 3;
        public string NicText = "未检测到无线网卡（有线）";
        public string BtText = "未检测到蓝牙";
        public string MaskedSn = "未读取";
        public string ShareConfigured = "auto";
        public string ShareEffective = "native";
        public string ShareLabel = "原生模式";
        public string ShareReason = "原生通道运行正常";
        public int FirewallCount;
        public string VddText = "无第三方虚拟屏冲突";
        public bool HasVddConflict;
        public string BleMode = "auto";
        public string P2pMode = "auto";
        public bool NoLanIp;
        public bool GpuBypassOn = true;
        public bool CursorFixOn = true;
        public bool ContDiagOn;
        public bool PerfOptOn;
        public string LogSizeText = "0 MB";
    }

    public static class Program
    {
        private const string PcManagerDir = @"C:\Program Files\Huawei\PCManager";
        private static string _appDir = AppDomain.CurrentDomain.BaseDirectory.TrimEnd('\\');
        private static Window _win;
        private static bool _suppressEvents;
        private static bool _busy;

        // Controls
        private static TextBlock _txtBannerSub, _txtPcm, _txtNic, _txtSn, _txtShareCh, _txtShareRsn, _txtFw, _txtVdd, _txtFooter, _txtLogSize;
        private static RadioButton _rbAuto, _rbNative, _rbCompat;
        private static CheckBox _chkNoLanIp, _chkGpuBypass, _chkCursorFix, _chkContDiag, _chkPerfOpt;
        private static ComboBox _cmbBle, _cmbP2p;
        private static TextBox _txtLog;
        private static ProgressBar _progBar;
        private static Border[] _pages;
        private static Button[] _navBtns;

        [DllImport("dwmapi.dll")]
        private static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int val, int size);

        [STAThread]
        public static void Main(string[] args)
        {
            for (int i = 0; i < args.Length; i++)
            {
                if ((args[i].Equals("--appdir", StringComparison.OrdinalIgnoreCase) || args[i].Equals("-AppDir", StringComparison.OrdinalIgnoreCase))
                    && i + 1 < args.Length && Directory.Exists(args[i + 1]))
                {
                    _appDir = Path.GetFullPath(args[i + 1]).TrimEnd('\\');
                }
            }

            var app = new Application();
            _win = (Window)XamlReader.Parse(GetMainXaml());
            _win.Width = Math.Min(980, SystemParameters.WorkArea.Width - 24);
            _win.Height = Math.Min(680, SystemParameters.WorkArea.Height - 24);
            try
            {
                using (var bs = Assembly.GetExecutingAssembly().GetManifestResourceStream("Brand.png"))
                {
                    if (bs != null)
                    {
                        var bi = new BitmapImage();
                        bi.BeginInit();
                        bi.CacheOption = BitmapCacheOption.OnLoad;
                        bi.StreamSource = bs;
                        bi.EndInit();
                        bi.Freeze();
                        var img = Find<Image>("BrandIcon");
                        if (img != null) img.Source = bi;
                        _win.Icon = bi;
                    }
                }
            }
            catch { }

            BindControls();
            WireEvents();
            SelectPage(0);
            _ = RefreshHealthAsync();
            app.Run(_win);
        }

        private static T Find<T>(string name) where T : FrameworkElement => (T)_win.FindName(name);

        private static void BindControls()
        {
            _txtBannerSub = Find<TextBlock>("TxtBannerSub");
            _txtPcm       = Find<TextBlock>("TxtPcmStatus");
            _txtNic       = Find<TextBlock>("TxtNicStatus");
            _txtSn        = Find<TextBlock>("TxtSnStatus");
            _txtShareCh   = Find<TextBlock>("TxtShareChannel");
            _txtShareRsn  = Find<TextBlock>("TxtShareReason");
            _txtFw        = Find<TextBlock>("TxtFirewallStatus");
            _txtVdd       = Find<TextBlock>("TxtVddStatus");
            _txtFooter    = Find<TextBlock>("TxtFooterStatus");
            _txtLogSize   = Find<TextBlock>("TxtLogSize");

            _rbAuto       = Find<RadioButton>("RbShareAuto");
            _rbNative     = Find<RadioButton>("RbShareNative");
            _rbCompat     = Find<RadioButton>("RbShareCompat");

            _chkNoLanIp   = Find<CheckBox>("ChkNoLanIp");
            _chkGpuBypass = Find<CheckBox>("ChkGpuBypass");
            _chkCursorFix = Find<CheckBox>("ChkCursorFix");
            _chkContDiag  = Find<CheckBox>("ChkContDiag");
            _chkPerfOpt   = Find<CheckBox>("ChkPerfOpt");

            _cmbBle       = Find<ComboBox>("CmbBleMode");
            _cmbP2p       = Find<ComboBox>("CmbP2pMode");
            _txtLog       = Find<TextBox>("TxtLog");
            _progBar      = Find<ProgressBar>("ProgBar");

            _pages = new[]
            {
                Find<Border>("PageOverview"),
                Find<Border>("PageShare"),
                Find<Border>("PagePerf"),
                Find<Border>("PageDiag"),
                Find<Border>("PageAdv")
            };
            _navBtns = new[]
            {
                Find<Button>("NavOverview"),
                Find<Button>("NavShare"),
                Find<Button>("NavPerf"),
                Find<Button>("NavDiag"),
                Find<Button>("NavAdv")
            };

            var txtAbout = Find<TextBlock>("TxtAboutInfo");
            txtAbout.Text =
                "产品名称：华为电脑管家 · 流光版 1.1（版本 1.1.10）\r\n" +
                "维护目录：" + _appDir + "\r\n\r\n" +
                "免责声明：\r\n" +
                "本软件为独立开发者制作的非官方个人学习研究与兼容性测试工具，与华为无隶属、授权或背书关系；按“现状”提供，不作任何明示或默示担保，使用过程产生的风险与数据损失由使用者自行承担。\r\n\r\n" +
                "使用须知：\r\n" +
                "1. 请自行评估设备环境，下载即视为知晓并接受可能存在的风险；不提供一对一答疑与强制适配。\r\n" +
                "2. 反馈请附带设备型号、系统版本、复现步骤、报错截图及桌面诊断包。\r\n" +
                "3. 软件仅供个人学习研究，禁止二次打包与商用传播。\r\n\r\n" +
                "开源致谢：华为分享兼容通道（星河互联）参考 SoulLinkIly/HiShare（Copyright (c) 2026 LCH，PolyForm Noncommercial 1.0.0）。";
        }

        private static void SelectPage(int idx)
        {
            for (int i = 0; i < _pages.Length; i++)
            {
                bool active = (i == idx);
                _pages[i].Visibility = active ? Visibility.Visible : Visibility.Collapsed;
                if (active)
                    _pages[i].BeginAnimation(UIElement.OpacityProperty, new DoubleAnimation(0.25, 1.0, TimeSpan.FromMilliseconds(180)));
                _navBtns[i].Background = active
                    ? new SolidColorBrush((Color)ColorConverter.ConvertFromString("#ECF3FF"))
                    : Brushes.Transparent;
                _navBtns[i].Foreground = active
                    ? new SolidColorBrush((Color)ColorConverter.ConvertFromString("#2D5EE6"))
                    : new SolidColorBrush((Color)ColorConverter.ConvertFromString("#4F5D75"));
                _navBtns[i].FontWeight = active ? FontWeights.SemiBold : FontWeights.Normal;
            }
        }

        private static void WireEvents()
        {
            var hdr = Find<Grid>("HeaderBar");
            if (hdr != null)
            {
                hdr.MouseLeftButtonDown += (s, e) =>
                {
                    if (e.OriginalSource is TextBlock || e.OriginalSource == hdr || e.OriginalSource is Image || e.OriginalSource is Border)
                    {
                        try { _win.DragMove(); } catch { }
                    }
                };
            }
            var btnMin = Find<Button>("BtnWinMin");
            if (btnMin != null) btnMin.Click += (s, e) => _win.WindowState = WindowState.Minimized;
            var btnClose = Find<Button>("BtnWinClose");
            if (btnClose != null) btnClose.Click += (s, e) => _win.Close();
            var btnOpenPcm = Find<Button>("BtnOpenPcManager");
            if (btnOpenPcm != null)
            {
                btnOpenPcm.Click += (s, e) =>
                {
                    string exe = Path.Combine(PcManagerDir, "PCManager.exe");
                    if (File.Exists(exe))
                        Process.Start(new ProcessStartInfo(exe) { WorkingDirectory = PcManagerDir, UseShellExecute = true });
                };
            }

            for (int i = 0; i < _navBtns.Length; i++)
            {
                int pageIdx = i;
                _navBtns[i].Click += (s, e) => SelectPage(pageIdx);
            }

            Find<Button>("BtnRefresh").Click += async (s, e) => { await RefreshHealthAsync(); AppendLog("系统状态已刷新。"); };
            Find<Button>("BtnHeroRepair").Click += async (s, e) => await RunOneClickRepairAsync();
            Find<Button>("BtnHeroDiag").Click += async (s, e) => await RunCollectDiagAsync();
            Find<Button>("BtnCollectZip").Click += async (s, e) => await RunCollectDiagAsync();

            Find<Button>("BtnLocateZip").Click += (s, e) => LocateDesktopZip();
            Find<Button>("BtnOpenLogDir").Click += (s, e) =>
            {
                Directory.CreateDirectory(@"C:\ProgramData\HwPcMod");
                Process.Start(new ProcessStartInfo("explorer.exe", @"C:\ProgramData\HwPcMod") { UseShellExecute = true });
            };
            Find<Button>("BtnP2pSnap").Click += async (s, e) => await RunScriptAsync("P2P 状态快照", @"extras\p2p\Collect-P2pState.ps1");

            Find<Button>("BtnApplyShareMode").Click += async (s, e) =>
            {
                string mode = _rbNative.IsChecked == true ? "native" : (_rbCompat.IsChecked == true ? "compat" : "auto");
                Directory.CreateDirectory(@"C:\ProgramData\HwPcMod\share-channel");
                File.WriteAllText(@"C:\ProgramData\HwPcMod\share-channel\mode.cfg", mode, new UTF8Encoding(false));
                string sc = ResolveTool(@"extras\share-compat\Install-ShareCompatChannel.ps1");
                if (File.Exists(sc))
                    await RunScriptAsync("切换华为分享通道 (" + mode + ")", @"extras\share-compat\Install-ShareCompatChannel.ps1", "-PCManagerDir", PcManagerDir, "-Mode", mode);
                else
                {
                    AppendLog("已保存华为分享通道模式：" + mode);
                    await RefreshHealthAsync();
                }
            };

            Find<Button>("BtnOpenShareUi").Click += (s, e) => OpenShareWindow();
            Find<Button>("BtnRepairAll").Click += async (s, e) => await RunOneClickRepairAsync();
            Find<Button>("BtnRepairTablet").Click += async (s, e) =>
            {
                await RunScriptAsync("修复平板运行时", @"extras\tablet\Repair-TabletRuntime.ps1", "-PcManagerDir", PcManagerDir);
                await RunScriptAsync("部署协同网络与独显代理", @"extras\tablet-gpu-bypass\Install-TabletGpuBypass.ps1", "-Mode", "Install", "-NoPause");
            };
            Find<Button>("BtnApplyFirewall").Click += async (s, e) =>
                await RunScriptAsync("补齐 Windows 防火墙全网络放行规则", @"extras\p2p\Ensure-FirewallRules.ps1", "-PCManagerDir", PcManagerDir);
            Find<Button>("BtnMurocCompat").Click += async (s, e) =>
                await RunScriptAsync("Intel MurocApi 兼容修复", @"extras\murocapi-compat\Install-MurocApiCompat.ps1");

            Find<Button>("BtnApplyPerf").Click += async (s, e) =>
                await RunScriptAsync("应用流光版流畅度与内存占用优化", @"extras\diag\Optimize-PCManagerPerf.ps1", "-Apply");
            Find<Button>("BtnCleanPcmLogs").Click += async (s, e) =>
                await RunScriptAsync("清理电脑管家与增强版冗余历史日志", @"extras\diag\Optimize-PCManagerPerf.ps1", "-CleanLogsOnly");
            Find<Button>("BtnRestorePerf").Click += async (s, e) =>
                await RunScriptAsync("恢复官方默认服务策略", @"extras\diag\Optimize-PCManagerPerf.ps1", "-Restore");

            _chkNoLanIp.Click += (s, e) =>
            {
                if (_suppressEvents) return;
                ToggleFlag(@"C:\ProgramData\HwPcMod\net-guard\no-lan-ip.flag", _chkNoLanIp.IsChecked == true,
                    "已开启校园网防首连超时模式（跳过局域网 IP 探测）", "已关闭校园网防首连超时模式");
                _ = Task.Run(() => RestartServiceSafe("HwDistributedMainService"));
            };
            _chkGpuBypass.Click += (s, e) =>
            {
                if (_suppressEvents) return;
                ToggleFlag(@"C:\ProgramData\HwPcMod\tablet-gpu\disabled.flag", _chkGpuBypass.IsChecked != true,
                    "已暂停平板独显绕过代理", "已开启平板独显绕过代理");
            };
            _chkCursorFix.Click += (s, e) =>
            {
                if (_suppressEvents) return;
                ToggleFlag(@"C:\ProgramData\HwPcMod\tablet-gpu\no-cursor-fix.flag", _chkCursorFix.IsChecked != true,
                    "已关闭防光标跳动保护", "已开启防光标跳动保护");
            };
            _chkContDiag.Click += async (s, e) =>
            {
                if (_suppressEvents) return;
                bool enable = _chkContDiag.IsChecked == true;
                ToggleFlag(@"C:\ProgramData\HwPcMod\live-diag\continuous-desktop-diag.flag", enable,
                    "已开启排障持续自动记录模式", "已关闭排障持续自动记录模式（释放后台监听进程内存）");
                await Task.Run(() =>
                {
                    try
                    {
                        if (enable)
                        {
                            RunHidden("schtasks.exe", "/Change /TN \"HwPcMod-LiveDiagWatcher\" /Enable");
                            RunHidden("schtasks.exe", "/Run /TN \"HwPcMod-LiveDiagWatcher\"");
                        }
                        else
                        {
                            RunHidden("schtasks.exe", "/End /TN \"HwPcMod-LiveDiagWatcher\"");
                            RunHidden("schtasks.exe", "/Change /TN \"HwPcMod-LiveDiagWatcher\" /Disable");
                        }
                    }
                    catch { }
                });
            };
            _chkPerfOpt.Click += async (s, e) =>
            {
                if (_suppressEvents) return;
                bool enable = _chkPerfOpt.IsChecked == true;
                await RunScriptAsync(enable ? "开启流光流畅优化" : "恢复官方默认策略", @"extras\diag\Optimize-PCManagerPerf.ps1", enable ? "-Apply" : "-Restore");
            };

            Find<Button>("BtnApplyBleMode").Click += async (s, e) =>
            {
                string tag = ((ComboBoxItem)_cmbBle.SelectedItem)?.Tag?.ToString() ?? "auto";
                await RunScriptAsync("设置 BLE 模式 (" + tag + ")", @"extras\ble-mode\Set-BleMode.ps1", "-Mode", tag, "-UserExplicit");
            };
            Find<Button>("BtnApplyP2pMode").Click += async (s, e) =>
            {
                string tag = ((ComboBoxItem)_cmbP2p.SelectedItem)?.Tag?.ToString() ?? "auto";
                await RunScriptAsync("设置 P2P 模式 (" + tag + ")", @"extras\p2p\Set-P2pMode.ps1", "-Mode", tag, "-UserExplicit");
            };
            Find<Button>("BtnRepairFiles").Click += async (s, e) =>
                await RunScriptAsync("修复安装文件", @"extras\cleanup\Repair-HwPcModFiles.ps1", "-AppDir", _appDir);
            Find<Button>("BtnVerifyFiles").Click += async (s, e) =>
                await RunScriptAsync("文件完整性校验", @"extras\cleanup\Verify-HwPcModFiles.ps1", "-AppDir", _appDir, "-SourceDir", _appDir);
            Find<Button>("BtnPatchHwHal").Click += async (s, e) =>
                await RunScriptAsync("HwMirror SMBIOS 崩溃修复", @"extras\hwmirror-fix\Patch-HwMirrorHardwareHal.ps1");
            Find<Button>("BtnCleanupLegacy").Click += async (s, e) =>
                await RunScriptAsync("旧版残留清理", @"extras\cleanup\Cleanup-Legacy.ps1", "-AppDir", _appDir);

            Find<Button>("BtnUninstallMod").Click += (s, e) =>
            {
                if (MessageBox.Show("确定卸载增强组件并保留官方华为电脑管家？", "卸载确认", MessageBoxButton.YesNo, MessageBoxImage.Question) != MessageBoxResult.Yes) return;
                string u = Path.Combine(_appDir, "Uninstall-Maintenance.ps1");
                if (File.Exists(u))
                    Process.Start("powershell.exe", $"-NoLogo -NoProfile -ExecutionPolicy Bypass -File \"{u}\" -AppDir \"{_appDir}\" -PcManagerDir \"{PcManagerDir}\" -Interactive");
                else
                    MessageBox.Show("未找到卸载脚本 Uninstall-Maintenance.ps1。", "提示", MessageBoxButton.OK, MessageBoxImage.Warning);
            };
            Find<Button>("BtnUninstallAll").Click += (s, e) =>
            {
                if (MessageBox.Show("确定执行完整卸载（移除华为电脑管家流光版与华为电脑管家）？", "完整卸载确认", MessageBoxButton.YesNo, MessageBoxImage.Warning) != MessageBoxResult.Yes) return;
                string tool = ResolveTool(@"extras\uninstaller\HuaweiUninstaller.exe");
                if (File.Exists(tool))
                {
                    string tmp = Path.Combine(Path.GetTempPath(), "HuaweiCleanupTool-" + Guid.NewGuid().ToString("N") + ".exe");
                    File.Copy(tool, tmp, true);
                    Process.Start(new ProcessStartInfo(tmp) { WorkingDirectory = Path.GetTempPath(), UseShellExecute = true });
                }
                else
                {
                    MessageBox.Show("未找到官方卸载工具 HuaweiUninstaller.exe。", "提示", MessageBoxButton.OK, MessageBoxImage.Warning);
                }
            };
        }

        private static string ResolveTool(string rel)
        {
            string p1 = Path.Combine(_appDir, rel);
            if (File.Exists(p1)) return p1;
            if (rel.StartsWith(@"extras\", StringComparison.OrdinalIgnoreCase))
            {
                string p2 = Path.Combine(_appDir, rel.Substring(7));
                if (File.Exists(p2)) return p2;
            }
            return p1;
        }

        private static void ToggleFlag(string path, bool create, string onMsg, string offMsg)
        {
            try
            {
                Directory.CreateDirectory(Path.GetDirectoryName(path));
                if (create) File.WriteAllText(path, "1", new UTF8Encoding(false));
                else if (File.Exists(path)) File.Delete(path);
                AppendLog(create ? onMsg : offMsg);
            }
            catch (Exception ex) { AppendLog("切换失败：" + ex.Message); }
        }

        private static void AppendLog(string msg)
        {
            _win.Dispatcher.Invoke(() =>
            {
                _txtLog.AppendText($"[{DateTime.Now:HH:mm:ss}] {msg}\r\n");
                _txtLog.ScrollToEnd();
                _txtFooter.Text = msg;
            });
        }

        private static void SetBusy(bool busy, string status = null)
        {
            _busy = busy;
            _win.Dispatcher.Invoke(() =>
            {
                _progBar.Visibility = busy ? Visibility.Visible : Visibility.Collapsed;
                if (status != null) _txtFooter.Text = status;
            });
        }

        private static async Task RunOneClickRepairAsync()
        {
            await RunScriptAsync("补齐 Windows 防火墙全网络放行规则", @"extras\p2p\Ensure-FirewallRules.ps1", "-PCManagerDir", PcManagerDir);
            await RunScriptAsync("修复 Wi-Fi Direct / P2P 传输", @"extras\p2p\Repair-WifiP2P.ps1", "-NoPause");
            await Task.Run(() =>
            {
                RestartServiceSafe("HiConnectivityService");
                RestartServiceSafe("HwDistributedMainService");
                RestartServiceSafe("HwPCCoreService");
            });
            await RefreshHealthAsync();
            AppendLog("一键连接与防火墙修复已完成。");
            MessageBox.Show("连接、防火墙与核心服务已全部刷新修复，现在可以重新尝试多屏协同或华为分享。", "修复完成", MessageBoxButton.OK, MessageBoxImage.Information);
        }

        private static async Task RunCollectDiagAsync()
        {
            SelectPage(3);
            bool ok = await RunScriptAsync("收集桌面完整诊断日志包", @"extras\diag\Collect-DesktopBundle.ps1", "-AppDir", _appDir, "-Reason", "maintenance-center");
            string zip = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Desktop), "HwPcMod诊断日志.zip");
            if (File.Exists(zip))
            {
                Process.Start("explorer.exe", $"/select,\"{zip}\"");
                MessageBox.Show($"桌面诊断包已生成：\r\n{zip}\r\n\r\n已在资源管理器中为您选中，反馈问题时直接上传该文件即可。", "收集完成", MessageBoxButton.OK, MessageBoxImage.Information);
            }
            else if (!ok)
            {
                MessageBox.Show("诊断日志收集未完成，请查看输出记录。", "提示", MessageBoxButton.OK, MessageBoxImage.Warning);
            }
        }

        private static void LocateDesktopZip()
        {
            string desk = Environment.GetFolderPath(Environment.SpecialFolder.Desktop);
            string zip = Path.Combine(desk, "HwPcMod诊断日志.zip");
            if (File.Exists(zip))
                Process.Start("explorer.exe", $"/select,\"{zip}\"");
            else
                MessageBox.Show("桌面上暂无诊断日志 zip，请先点击“立即生成桌面诊断包”。", "提示", MessageBoxButton.OK, MessageBoxImage.Information);
        }

        private static void OpenShareWindow()
        {
            var h = CollectHealthSync();
            string worker = Path.Combine(PcManagerDir, @"HwPcMod\HwStarRiverWorker.exe");
            if (h.ShareEffective == "compat" && File.Exists(worker))
            {
                Process.Start(new ProcessStartInfo(worker, "--send-ui") { UseShellExecute = false });
                AppendLog("已打开华为分享发送窗口（兼容模式）。");
                return;
            }
            string ui = Path.Combine(PcManagerDir, "HwShareUI.exe");
            if (File.Exists(ui))
            {
                Process.Start(new ProcessStartInfo(ui) { WorkingDirectory = PcManagerDir, UseShellExecute = true });
                AppendLog("已打开原生华为分享窗口。");
            }
            else
            {
                MessageBox.Show("未找到华为分享程序。", "提示", MessageBoxButton.OK, MessageBoxImage.Warning);
            }
        }

        private static async Task<bool> RunScriptAsync(string title, string relPath, params string[] extraArgs)
        {
            if (_busy)
            {
                AppendLog("已有任务在执行，请稍候...");
                return false;
            }
            string full = ResolveTool(relPath);
            if (!File.Exists(full))
            {
                AppendLog("缺少组件：" + relPath);
                MessageBox.Show("未找到维护组件：" + relPath, "维护中心", MessageBoxButton.OK, MessageBoxImage.Warning);
                return false;
            }

            SetBusy(true, "正在执行：" + title + " ...");
            AppendLog("开始执行：" + title);
            try
            {
                int rc = await Task.Run(() =>
                {
                    var argSb = new StringBuilder();
                    argSb.Append("-NoLogo -NoProfile -ExecutionPolicy Bypass -File \"").Append(full).Append("\"");
                    foreach (var a in extraArgs)
                    {
                        argSb.Append(' ');
                        if (a.Contains(" ")) argSb.Append('"').Append(a).Append('"');
                        else argSb.Append(a);
                    }
                    var psi = new ProcessStartInfo("powershell.exe", argSb.ToString())
                    {
                        UseShellExecute = false,
                        CreateNoWindow = true,
                        RedirectStandardOutput = true,
                        RedirectStandardError = true,
                        StandardOutputEncoding = Encoding.UTF8,
                        StandardErrorEncoding = Encoding.UTF8
                    };
                    using (var p = Process.Start(psi))
                    {
                        p.OutputDataReceived += (s, ev) => { if (!string.IsNullOrWhiteSpace(ev.Data)) AppendLog("  " + ev.Data); };
                        p.ErrorDataReceived += (s, ev) => { if (!string.IsNullOrWhiteSpace(ev.Data)) AppendLog("  [!] " + ev.Data); };
                        p.BeginOutputReadLine();
                        p.BeginErrorReadLine();
                        p.WaitForExit();
                        return p.ExitCode;
                    }
                });
                AppendLog($"{title} 完成（exit={rc}）");
                await RefreshHealthAsync();
                return rc == 0;
            }
            catch (Exception ex)
            {
                AppendLog($"{title} 异常：{ex.Message}");
                return false;
            }
            finally
            {
                SetBusy(false);
            }
        }

        private static void RunHidden(string exe, string args)
        {
            using (var p = Process.Start(new ProcessStartInfo(exe, args) { UseShellExecute = false, CreateNoWindow = true }))
            {
                p?.WaitForExit(8000);
            }
        }

        private static void RestartServiceSafe(string name)
        {
            try
            {
                using (var sc = new ServiceController(name))
                {
                    if (sc.Status == ServiceControllerStatus.Running)
                    {
                        sc.Stop();
                        sc.WaitForStatus(ServiceControllerStatus.Stopped, TimeSpan.FromSeconds(10));
                    }
                    sc.Start();
                    sc.WaitForStatus(ServiceControllerStatus.Running, TimeSpan.FromSeconds(10));
                }
            }
            catch { }
        }

        private static async Task RefreshHealthAsync()
        {
            var h = await Task.Run(() => CollectHealthSync());
            _win.Dispatcher.Invoke(() =>
            {
                _suppressEvents = true;
                try
                {
                    _txtPcm.Text = h.PcmInstalled ? $"已安装 · 服务 {h.SvcRunning}/{h.SvcTotal} 运行中" : "未安装电脑管家";
                    _txtPcm.Foreground = BrushHex(h.PcmInstalled && h.SvcRunning >= 2 ? "#16A34A" : "#D97706");

                    _txtNic.Text = h.NicText + " | " + h.BtText;
                    _txtSn.Text = h.MaskedSn;

                    _txtShareCh.Text = h.ShareLabel;
                    _txtShareRsn.Text = h.ShareReason;
                    _txtShareCh.Foreground = BrushHex(h.ShareEffective == "compat" ? "#0A59F7" : "#16A34A");

                    _txtFw.Text = h.FirewallCount >= 6 ? $"已放行 {h.FirewallCount} 条规则（全网络）" : $"规则不足（{h.FirewallCount} 条，建议一键修复）";
                    _txtFw.Foreground = BrushHex(h.FirewallCount >= 6 ? "#16A34A" : "#D97706");

                    _txtVdd.Text = h.VddText;
                    _txtVdd.Foreground = BrushHex(h.HasVddConflict ? "#D97706" : "#16A34A");

                    _txtBannerSub.Text = h.PcmInstalled
                        ? $"核心服务 {h.SvcRunning}/{h.SvcTotal} 在线 · 华为分享当前通道：{h.ShareLabel} · 防火墙已放行 {h.FirewallCount} 项"
                        : "未检测到华为电脑管家主程序，请运行安装程序恢复。";

                    _rbAuto.IsChecked = h.ShareConfigured == "auto";
                    _rbNative.IsChecked = h.ShareConfigured == "native";
                    _rbCompat.IsChecked = h.ShareConfigured == "compat";

                    _chkNoLanIp.IsChecked = h.NoLanIp;
                    _chkGpuBypass.IsChecked = h.GpuBypassOn;
                    _chkCursorFix.IsChecked = h.CursorFixOn;
                    _chkContDiag.IsChecked = h.ContDiagOn;
                    _chkPerfOpt.IsChecked = h.PerfOptOn;
                    _txtLogSize.Text = "当前电脑管家与增强版日志占用：" + h.LogSizeText;

                    SelectComboTag(_cmbBle, h.BleMode);
                    SelectComboTag(_cmbP2p, h.P2pMode);
                }
                finally { _suppressEvents = false; }
            });
        }

        private static Brush BrushHex(string hex) => new SolidColorBrush((Color)ColorConverter.ConvertFromString(hex));

        private static void SelectComboTag(ComboBox cmb, string tag)
        {
            foreach (ComboBoxItem it in cmb.Items)
            {
                if (string.Equals(it.Tag?.ToString(), tag, StringComparison.OrdinalIgnoreCase))
                {
                    cmb.SelectedItem = it;
                    return;
                }
            }
            if (cmb.Items.Count > 0) cmb.SelectedIndex = 0;
        }

        private static HealthData CollectHealthSync()
        {
            var h = new HealthData();
            h.PcmInstalled = File.Exists(Path.Combine(PcManagerDir, "PCManager.exe"));
            foreach (var sn in new[] { "HiConnectivityService", "HwDistributedMainService", "HwPCCoreService" })
            {
                try
                {
                    using (var sc = new ServiceController(sn))
                    {
                        if (sc.Status == ServiceControllerStatus.Running) h.SvcRunning++;
                    }
                }
                catch { }
            }

            try
            {
                var wifi = NetworkInterface.GetAllNetworkInterfaces()
                    .Where(n => n.NetworkInterfaceType == NetworkInterfaceType.Wireless80211 &&
                                !n.Description.ToLowerInvariant().Contains("virtual") &&
                                !n.Description.ToLowerInvariant().Contains("direct"))
                    .OrderByDescending(n => n.OperationalStatus == OperationalStatus.Up)
                    .FirstOrDefault();
                if (wifi != null) h.NicText = wifi.Description;
            }
            catch { }

            try
            {
                using (var searcher = new ManagementObjectSearcher("SELECT Name, PNPDeviceID, Status FROM Win32_PnPEntity WHERE PNPClass='Bluetooth'"))
                {
                    foreach (ManagementObject obj in searcher.Get())
                    {
                        string st = obj["Status"]?.ToString() ?? "";
                        string id = obj["PNPDeviceID"]?.ToString() ?? "";
                        if (st == "OK" && (id.StartsWith("USB\\", StringComparison.OrdinalIgnoreCase) || id.StartsWith("PCI\\", StringComparison.OrdinalIgnoreCase)))
                        {
                            h.BtText = obj["Name"]?.ToString() ?? "蓝牙正常";
                            break;
                        }
                    }
                }
            }
            catch { }

            // Masked SN
            try
            {
                string sn = "";
                foreach (var rp in new[] { @"SOFTWARE\Huawei\PCManager", @"SOFTWARE\WOW6432Node\Huawei\PCManager" })
                {
                    using (var k = Registry.LocalMachine.OpenSubKey(rp))
                    {
                        if (k == null) continue;
                        foreach (var vn in new[] { "DeviceSN", "SN", "SerialNumber" })
                        {
                            var v = k.GetValue(vn)?.ToString();
                            if (!string.IsNullOrWhiteSpace(v)) { sn = v.Trim(); break; }
                        }
                    }
                    if (!string.IsNullOrEmpty(sn)) break;
                }
                if (string.IsNullOrEmpty(sn))
                {
                    string idPath = @"C:\ProgramData\HwPcMod\identity-v3\machine-identity.json";
                    if (File.Exists(idPath))
                    {
                        string j = File.ReadAllText(idPath, Encoding.UTF8);
                        var m = System.Text.RegularExpressions.Regex.Match(j, "\"sn\"\\s*:\\s*\"([^\"]+)\"");
                        if (m.Success) sn = m.Groups[1].Value;
                    }
                }
                if (!string.IsNullOrEmpty(sn))
                    h.MaskedSn = sn.Length > 8 ? sn.Substring(0, 4) + "****" + sn.Substring(sn.Length - 4) : sn;
            }
            catch { }

            // Share channel status
            try
            {
                string cfgPath = @"C:\ProgramData\HwPcMod\share-channel\mode.cfg";
                if (File.Exists(cfgPath))
                {
                    string raw = File.ReadAllText(cfgPath, Encoding.UTF8).Trim().ToLowerInvariant();
                    if (raw == "auto" || raw == "native" || raw == "compat") h.ShareConfigured = raw;
                }
                var ini = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
                string iniPath = @"C:\ProgramData\HwPcMod\share-channel\active-status.ini";
                if (File.Exists(iniPath))
                {
                    foreach (var line in File.ReadAllLines(iniPath, Encoding.UTF8))
                    {
                        int eq = line.IndexOf('=');
                        if (eq > 0) ini[line.Substring(0, eq).Trim()] = line.Substring(eq + 1).Trim();
                    }
                }
                string eff = ini.ContainsKey("effective_mode") ? ini["effective_mode"] : "";
                string rsn = ini.ContainsKey("reason") ? ini["reason"] : "";
                if (string.IsNullOrEmpty(eff))
                {
                    if (h.ShareConfigured == "native") { eff = "native"; rsn = "user_forced_native"; }
                    else if (h.ShareConfigured == "compat") { eff = "compat"; rsn = "user_forced_compat"; }
                    else if (File.Exists(@"C:\ProgramData\HwPcMod\share-channel\runtime-ble-fallback.flag")) { eff = "compat"; rsn = "runtime_ble_hci_fallback"; }
                    else if (File.Exists(@"C:\ProgramData\HwPcMod\share-channel\no-native-radio.flag")) { eff = "compat"; rsn = "no_wifi_or_bt_radio"; }
                    else { eff = "native"; rsn = "native_hci_ok"; }
                }
                h.ShareEffective = eff;
                h.ShareLabel = eff == "compat" ? "兼容模式（星河互联）" : "原生模式";
                switch (rsn)
                {
                    case "runtime_ble_hci_fallback": h.ShareReason = "自动检测原生蓝牙多广播不可用"; break;
                    case "no_wifi_and_bt_radio":     h.ShareReason = "未检测到无线与蓝牙网卡"; break;
                    case "no_wifi_radio":            h.ShareReason = "未检测到无线网卡"; break;
                    case "no_bt_radio":              h.ShareReason = "未检测到蓝牙适配器"; break;
                    case "no_wifi_or_bt_radio":      h.ShareReason = "缺少无线或蓝牙网卡"; break;
                    case "user_forced_compat":       h.ShareReason = "已手动指定兼容模式"; break;
                    case "user_forced_native":       h.ShareReason = "已手动指定原生模式"; break;
                    default:                         h.ShareReason = "原生通道运行正常"; break;
                }
            }
            catch { }

            // Firewall count via netsh (fast, zero COM dependency)
            try
            {
                using (var p = Process.Start(new ProcessStartInfo("netsh.exe", "advfirewall firewall show rule name=all dir=in")
                {
                    UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true
                }))
                {
                    string txt = p.StandardOutput.ReadToEnd();
                    p.WaitForExit(4000);
                    h.FirewallCount = System.Text.RegularExpressions.Regex.Matches(txt, "HwPcMod-").Count;
                }
            }
            catch { }

            // Virtual display conflict check
            try
            {
                var bad = new List<string>();
                using (var searcher = new ManagementObjectSearcher("SELECT Name FROM Win32_PnPEntity WHERE PNPClass='Display'"))
                {
                    foreach (ManagementObject obj in searcher.Get())
                    {
                        string name = obj["Name"]?.ToString() ?? "";
                        if (System.Text.RegularExpressions.Regex.IsMatch(name, "(?i)Parsec|IddSample|Virtual Display|spacedesk|SuperDisplay|Deskreen|Indirect Display|Duet Display|LuminonCore|Amyuni") &&
                            !System.Text.RegularExpressions.Regex.IsMatch(name, "(?i)Huawei|HwExScreen"))
                        {
                            bad.Add(name);
                        }
                    }
                }
                if (bad.Count > 0) { h.HasVddConflict = true; h.VddText = "冲突：" + string.Join(", ", bad); }
            }
            catch { }

            // Modes & flags
            try
            {
                string bleCfg = @"C:\ProgramData\HwPcMod\ble-mode.json";
                if (File.Exists(bleCfg))
                {
                    string j = File.ReadAllText(bleCfg, Encoding.UTF8);
                    var m1 = System.Text.RegularExpressions.Regex.Match(j, "\"mode\"\\s*:\\s*\"([^\"]+)\"");
                    var m2 = System.Text.RegularExpressions.Regex.Match(j, "\"p2p\"\\s*:\\s*\"([^\"]+)\"");
                    if (m1.Success) h.BleMode = m1.Groups[1].Value;
                    if (m2.Success) h.P2pMode = m2.Groups[1].Value;
                }
            }
            catch { }

            h.NoLanIp = File.Exists(@"C:\ProgramData\HwPcMod\net-guard\no-lan-ip.flag");
            h.GpuBypassOn = !File.Exists(@"C:\ProgramData\HwPcMod\tablet-gpu\disabled.flag");
            h.CursorFixOn = !File.Exists(@"C:\ProgramData\HwPcMod\tablet-gpu\no-cursor-fix.flag");
            h.ContDiagOn = File.Exists(@"C:\ProgramData\HwPcMod\live-diag\continuous-desktop-diag.flag");
            h.PerfOptOn = File.Exists(@"C:\ProgramData\HwPcMod\perf-optimized.flag");

            // Log folder size
            try
            {
                long total = 0;
                foreach (var dir in new[] { @"C:\ProgramData\Comms\PCManager\log", @"C:\ProgramData\HwPcMod\logs" })
                {
                    if (!Directory.Exists(dir)) continue;
                    foreach (var f in Directory.EnumerateFiles(dir, "*", SearchOption.AllDirectories))
                    {
                        try { total += new FileInfo(f).Length; } catch { }
                    }
                }
                h.LogSizeText = $"{total / (1024.0 * 1024.0):F1} MB";
            }
            catch { }

            return h;
        }

        private static string GetMainXaml() => @"
<Window xmlns='http://schemas.microsoft.com/winfx/2006/xaml/presentation'
        xmlns:x='http://schemas.microsoft.com/winfx/2006/xaml'
        Title='华为电脑管家流光版 1.1 · 维护中心'
        Width='980' Height='680'
        WindowStartupLocation='CenterScreen'
        WindowStyle='None' AllowsTransparency='True' Background='Transparent' ResizeMode='NoResize'
        FontFamily='Microsoft YaHei UI' Foreground='#172033' UseLayoutRounding='True'>
  <Window.Resources>
    <Style TargetType='ScrollBar'>
      <Setter Property='Width' Value='7'/>
      <Setter Property='Background' Value='Transparent'/>
      <Setter Property='Template'>
        <Setter.Value>
          <ControlTemplate TargetType='ScrollBar'>
            <Track x:Name='PART_Track' IsDirectionReversed='True' Margin='0,4'>
              <Track.Thumb>
                <Thumb>
                  <Thumb.Template>
                    <ControlTemplate TargetType='Thumb'>
                      <Border x:Name='thumb' Background='#CBD6E8' CornerRadius='3.5'/>
                      <ControlTemplate.Triggers>
                        <Trigger Property='IsMouseOver' Value='True'><Setter TargetName='thumb' Property='Background' Value='#9BB0D2'/></Trigger>
                      </ControlTemplate.Triggers>
                    </ControlTemplate>
                  </Thumb.Template>
                </Thumb>
              </Track.Thumb>
            </Track>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key='WinBtn' TargetType='Button'>
      <Setter Property='Cursor' Value='Hand'/>
      <Setter Property='Background' Value='Transparent'/>
      <Setter Property='Foreground' Value='#647087'/>
      <Setter Property='BorderThickness' Value='0'/>
      <Setter Property='Width' Value='34'/>
      <Setter Property='Height' Value='32'/>
      <Setter Property='Template'>
        <Setter.Value>
          <ControlTemplate TargetType='Button'>
            <Border x:Name='b' Background='{TemplateBinding Background}' CornerRadius='10'>
              <ContentPresenter HorizontalAlignment='Center' VerticalAlignment='Center'/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property='IsMouseOver' Value='True'><Setter TargetName='b' Property='Background' Value='#F0F4FA'/></Trigger>
              <Trigger Property='IsPressed' Value='True'><Setter TargetName='b' Property='Opacity' Value='0.6'/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key='Card' TargetType='Border'>
      <Setter Property='Background' Value='#FFFFFF'/>
      <Setter Property='BorderBrush' Value='#E8EEF6'/>
      <Setter Property='BorderThickness' Value='1'/>
      <Setter Property='CornerRadius' Value='16'/>
      <Setter Property='Padding' Value='18,16'/>
    </Style>
    <Style x:Key='NavBtn' TargetType='Button'>
      <Setter Property='Background' Value='Transparent'/>
      <Setter Property='Foreground' Value='#4F5D75'/>
      <Setter Property='BorderThickness' Value='0'/>
      <Setter Property='Height' Value='42'/>
      <Setter Property='Margin' Value='0,2'/>
      <Setter Property='Padding' Value='14,0'/>
      <Setter Property='HorizontalContentAlignment' Value='Left'/>
      <Setter Property='FontSize' Value='13'/>
      <Setter Property='Cursor' Value='Hand'/>
      <Setter Property='Template'>
        <Setter.Value>
          <ControlTemplate TargetType='Button'>
            <Border x:Name='bd' Background='{TemplateBinding Background}' CornerRadius='12' Padding='{TemplateBinding Padding}'>
              <ContentPresenter VerticalAlignment='Center' HorizontalAlignment='{TemplateBinding HorizontalContentAlignment}'/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property='IsMouseOver' Value='True'>
                <Setter TargetName='bd' Property='Background' Value='#F0F5FD'/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key='PrimaryBtn' TargetType='Button'>
      <Setter Property='Foreground' Value='#FFFFFF'/>
      <Setter Property='BorderThickness' Value='0'/>
      <Setter Property='Padding' Value='18,9'/>
      <Setter Property='FontSize' Value='12.5'/>
      <Setter Property='FontWeight' Value='SemiBold'/>
      <Setter Property='Cursor' Value='Hand'/>
      <Setter Property='Template'>
        <Setter.Value>
          <ControlTemplate TargetType='Button'>
            <Border x:Name='bd' CornerRadius='19' Padding='{TemplateBinding Padding}'>
              <Border.Background>
                <LinearGradientBrush StartPoint='0,0' EndPoint='1,1'>
                  <GradientStop Color='#347DFF'/>
                  <GradientStop Color='#315DE6' Offset='1'/>
                </LinearGradientBrush>
              </Border.Background>
              <Border.Effect><DropShadowEffect Color='#4269E0' Opacity='0.18' BlurRadius='14' ShadowDepth='4'/></Border.Effect>
              <ContentPresenter HorizontalAlignment='Center' VerticalAlignment='Center'/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property='IsMouseOver' Value='True'><Setter TargetName='bd' Property='Opacity' Value='0.90'/></Trigger>
              <Trigger Property='IsPressed' Value='True'><Setter TargetName='bd' Property='Opacity' Value='0.72'/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key='SoftBtn' TargetType='Button'>
      <Setter Property='Background' Value='#F3F6FB'/>
      <Setter Property='Foreground' Value='#2C3B55'/>
      <Setter Property='BorderBrush' Value='#E0E7F3'/>
      <Setter Property='BorderThickness' Value='1'/>
      <Setter Property='Padding' Value='15,8'/>
      <Setter Property='FontSize' Value='12.5'/>
      <Setter Property='Cursor' Value='Hand'/>
      <Setter Property='Template'>
        <Setter.Value>
          <ControlTemplate TargetType='Button'>
            <Border x:Name='bd' Background='{TemplateBinding Background}' BorderBrush='{TemplateBinding BorderBrush}' BorderThickness='1' CornerRadius='18' Padding='{TemplateBinding Padding}'>
              <ContentPresenter HorizontalAlignment='Center' VerticalAlignment='Center'/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property='IsMouseOver' Value='True'><Setter TargetName='bd' Property='Background' Value='#E8EFFA'/></Trigger>
              <Trigger Property='IsPressed' Value='True'><Setter TargetName='bd' Property='Opacity' Value='0.76'/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key='DangerBtn' TargetType='Button' BasedOn='{StaticResource SoftBtn}'>
      <Setter Property='Background' Value='#FFF3F3'/>
      <Setter Property='Foreground' Value='#D13438'/>
      <Setter Property='BorderBrush' Value='#FAD4D4'/>
    </Style>
    <Style TargetType='CheckBox'>
      <Setter Property='Cursor' Value='Hand'/>
      <Setter Property='Foreground' Value='#2C3B55'/>
      <Setter Property='Template'>
        <Setter.Value>
          <ControlTemplate TargetType='CheckBox'>
            <StackPanel Orientation='Horizontal' VerticalAlignment='Center'>
              <Grid Width='17' Height='17' VerticalAlignment='Center'>
                <Border x:Name='box' BorderBrush='#BFC8D7' BorderThickness='1.2' CornerRadius='5' Background='White'/>
                <Path x:Name='tick' Visibility='Collapsed' Data='M4,8.5 L7,11.5 L13,5.5' Stroke='White' StrokeThickness='1.8' StrokeStartLineCap='Round' StrokeEndLineCap='Round'/>
              </Grid>
              <ContentPresenter Margin='9,0,0,0' VerticalAlignment='Center'/>
            </StackPanel>
            <ControlTemplate.Triggers>
              <Trigger Property='IsChecked' Value='True'>
                <Setter TargetName='box' Property='Background' Value='#346CF0'/>
                <Setter TargetName='box' Property='BorderBrush' Value='#346CF0'/>
                <Setter TargetName='tick' Property='Visibility' Value='Visible'/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key='PillRadio' TargetType='RadioButton'>
      <Setter Property='Cursor' Value='Hand'/>
      <Setter Property='Foreground' Value='#394862'/>
      <Setter Property='FontSize' Value='12.5'/>
      <Setter Property='Template'>
        <Setter.Value>
          <ControlTemplate TargetType='RadioButton'>
            <Border x:Name='bd' Background='#F6F8FC' BorderBrush='#E0E7F3' BorderThickness='1.2' CornerRadius='12' Padding='14,10'>
              <StackPanel Orientation='Horizontal' VerticalAlignment='Center'>
                <Grid Width='16' Height='16' VerticalAlignment='Center'>
                  <Ellipse x:Name='ring' Stroke='#B8C4D8' StrokeThickness='1.5' Fill='White'/>
                  <Ellipse x:Name='dot' Width='8' Height='8' Fill='#346CF0' Visibility='Collapsed'/>
                </Grid>
                <ContentPresenter Margin='9,0,0,0' VerticalAlignment='Center'/>
              </StackPanel>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property='IsChecked' Value='True'>
                <Setter TargetName='bd' Property='Background' Value='#EEF4FF'/>
                <Setter TargetName='bd' Property='BorderBrush' Value='#4A7DF7'/>
                <Setter TargetName='ring' Property='Stroke' Value='#346CF0'/>
                <Setter TargetName='dot' Property='Visibility' Value='Visible'/>
                <Setter Property='Foreground' Value='#1D4ED8'/>
                <Setter Property='FontWeight' Value='SemiBold'/>
              </Trigger>
              <Trigger Property='IsMouseOver' Value='True'>
                <Setter TargetName='bd' Property='BorderBrush' Value='#93B4FA'/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
  </Window.Resources>

  <Border Margin='18' CornerRadius='22' Background='#FEFEFF' BorderBrush='#DDE3ED' BorderThickness='1'>
    <Border.Effect><DropShadowEffect BlurRadius='28' ShadowDepth='5' Opacity='0.14' Color='#233354'/></Border.Effect>
    <Grid ClipToBounds='True'>
      <Grid.RowDefinitions>
        <RowDefinition Height='64'/>
        <RowDefinition Height='*'/>
        <RowDefinition Height='44'/>
      </Grid.RowDefinitions>

      <!-- Unified Flow Top Header -->
      <Grid x:Name='HeaderBar' Grid.Row='0' Background='Transparent'>
        <Border BorderBrush='#EEF1F6' BorderThickness='0,0,0,1'/>
        <StackPanel Orientation='Horizontal' Margin='24,0,0,0' VerticalAlignment='Center'>
          <Image x:Name='BrandIcon' Width='30' Height='30' RenderOptions.BitmapScalingMode='HighQuality'/>
          <TextBlock Text='华为电脑管家' FontSize='16' FontWeight='SemiBold' Margin='11,0,0,0' VerticalAlignment='Center' Foreground='#111827'/>
          <Border CornerRadius='10' Margin='10,1,0,0' Height='22' Padding='10,0' BorderBrush='#D6E4FF' BorderThickness='1' VerticalAlignment='Center'>
            <Border.Background>
              <LinearGradientBrush StartPoint='0,0' EndPoint='1,1'>
                <GradientStop Color='#EFF5FF' Offset='0'/>
                <GradientStop Color='#E6F7FA' Offset='1'/>
              </LinearGradientBrush>
            </Border.Background>
            <TextBlock Text='流光版 1.1 · 维护中心' FontSize='10.5' FontWeight='SemiBold' Foreground='#2959D9' VerticalAlignment='Center'/>
          </Border>
        </StackPanel>
        <StackPanel Orientation='Horizontal' HorizontalAlignment='Right' VerticalAlignment='Center' Margin='0,0,16,0'>
          <Button x:Name='BtnRefresh' Style='{StaticResource SoftBtn}' Padding='13,6' FontSize='12' Margin='0,0,10,0' Content='刷新本机状态'/>
          <Button x:Name='BtnWinMin' Style='{StaticResource WinBtn}' ToolTip='最小化' Content='&#x2212;' FontSize='20'/>
          <Button x:Name='BtnWinClose' Style='{StaticResource WinBtn}' ToolTip='关闭' Content='&#x00D7;' FontSize='22'/>
        </StackPanel>
      </Grid>

      <!-- Main Body: Airy Sidebar + Content -->
      <Grid Grid.Row='1'>
        <Grid.ColumnDefinitions>
          <ColumnDefinition Width='206'/>
          <ColumnDefinition Width='*'/>
        </Grid.ColumnDefinitions>

        <Border Grid.Column='0' Background='#FAFBFD' BorderBrush='#EEF1F6' BorderThickness='0,0,1,0' Padding='14,16,14,14'>
          <DockPanel>
            <StackPanel DockPanel.Dock='Top'>
              <Button x:Name='NavOverview' Style='{StaticResource NavBtn}'>
                <StackPanel Orientation='Horizontal'>
                  <Path Data='M3,10 L10,3 L17,10 M5,8.5 L5,16.5 L15,16.5 L15,8.5' Stroke='{Binding Foreground, RelativeSource={RelativeSource AncestorType=Button}}' StrokeThickness='1.6' StrokeLineJoin='Round' Width='18' Height='18' Stretch='Uniform' Margin='0,0,10,0'/>
                  <TextBlock Text='状态总览' VerticalAlignment='Center'/>
                </StackPanel>
              </Button>
              <Button x:Name='NavShare' Style='{StaticResource NavBtn}'>
                <StackPanel Orientation='Horizontal'>
                  <Path Data='M3,7 L15,7 M12,4 L15,7 L12,10 M15,13 L3,13 M6,10 L3,13 L6,16' Stroke='{Binding Foreground, RelativeSource={RelativeSource AncestorType=Button}}' StrokeThickness='1.6' StrokeStartLineCap='Round' StrokeEndLineCap='Round' Width='18' Height='18' Stretch='Uniform' Margin='0,0,10,0'/>
                  <TextBlock Text='协同与华为分享' VerticalAlignment='Center'/>
                </StackPanel>
              </Button>
              <Button x:Name='NavPerf' Style='{StaticResource NavBtn}'>
                <StackPanel Orientation='Horizontal'>
                  <Path Data='M10,2 A8,8 0 1,1 2,10 M10,10 L14,6' Stroke='{Binding Foreground, RelativeSource={RelativeSource AncestorType=Button}}' StrokeThickness='1.6' StrokeStartLineCap='Round' Width='18' Height='18' Stretch='Uniform' Margin='0,0,10,0'/>
                  <TextBlock Text='流畅度与低占用' VerticalAlignment='Center'/>
                </StackPanel>
              </Button>
              <Button x:Name='NavDiag' Style='{StaticResource NavBtn}'>
                <StackPanel Orientation='Horizontal'>
                  <Path Data='M4,3 L12,3 L16,7 L16,17 L4,17 Z M7,10 L13,10 M7,13 L11,13' Stroke='{Binding Foreground, RelativeSource={RelativeSource AncestorType=Button}}' StrokeThickness='1.5' StrokeLineJoin='Round' Width='18' Height='18' Stretch='Uniform' Margin='0,0,10,0'/>
                  <TextBlock Text='诊断与日志' VerticalAlignment='Center'/>
                </StackPanel>
              </Button>
              <Button x:Name='NavAdv' Style='{StaticResource NavBtn}'>
                <StackPanel Orientation='Horizontal'>
                  <Path Data='M10,2 L17,5 L17,10 C17,14.2 13.8,17 10,18 C6.2,17 3,14.2 3,10 L3,5 Z' Stroke='{Binding Foreground, RelativeSource={RelativeSource AncestorType=Button}}' StrokeThickness='1.5' StrokeLineJoin='Round' Width='18' Height='18' Stretch='Uniform' Margin='0,0,10,0'/>
                  <TextBlock Text='维护、卸载与关于' VerticalAlignment='Center'/>
                </StackPanel>
              </Button>
            </StackPanel>

            <Border DockPanel.Dock='Bottom' VerticalAlignment='Bottom' CornerRadius='12' Background='#F2F6FC' BorderBrush='#E4ECF7' BorderThickness='1' Padding='12,10'>
              <StackPanel>
                <TextBlock Text='零改官方签名' FontSize='11.5' FontWeight='SemiBold' Foreground='#3B68D8'/>
                <TextBlock Text='纯内存守护 · 全部本地运行' FontSize='10.5' Foreground='#7A879D' Margin='0,2,0,0'/>
              </StackPanel>
            </Border>
          </DockPanel>
        </Border>

        <!-- Right Page Container -->
        <Grid Grid.Column='1' Margin='24,20,24,14'>
          <!-- Page 0: Overview -->
          <Border x:Name='PageOverview'>
            <ScrollViewer VerticalScrollBarVisibility='Auto'>
              <StackPanel>
                <!-- Airy Flow Hero Card (matches 1.0/2.0 Shell.xaml palette) -->
                <Border CornerRadius='18' BorderBrush='#DCE7F8' BorderThickness='1' Padding='22,18' Margin='0,0,0,16' ClipToBounds='True'>
                  <Border.Background>
                    <LinearGradientBrush StartPoint='0,0' EndPoint='1,1'>
                      <GradientStop Color='#F5F9FF' Offset='0'/>
                      <GradientStop Color='#EEF5FF' Offset='0.55'/>
                      <GradientStop Color='#EBF9FA' Offset='1'/>
                    </LinearGradientBrush>
                  </Border.Background>
                  <DockPanel>
                    <StackPanel DockPanel.Dock='Left' VerticalAlignment='Center'>
                      <StackPanel Orientation='Horizontal' VerticalAlignment='Center'>
                        <TextBlock Text='设备之间，自在协同' FontSize='20' FontWeight='SemiBold' Foreground='#172033'/>
                        <Border CornerRadius='5' Background='#DDEAFF' Margin='10,2,0,0' Padding='7,2' VerticalAlignment='Center'>
                          <TextBlock Text='FLOW 1.1' FontSize='10' FontWeight='SemiBold' Foreground='#315DE6'/>
                        </Border>
                      </StackPanel>
                      <TextBlock x:Name='TxtBannerSub' Text='正在检测本机协同环境与服务状态...' FontSize='12.5' Foreground='#667287' Margin='0,6,0,0'/>
                    </StackPanel>
                    <StackPanel Orientation='Horizontal' HorizontalAlignment='Right' VerticalAlignment='Center'>
                      <Button x:Name='BtnHeroRepair' Content='一键体检修复' Style='{StaticResource PrimaryBtn}' Margin='0,0,10,0'/>
                      <Button x:Name='BtnHeroDiag' Content='收集诊断日志' Style='{StaticResource SoftBtn}' Background='White'/>
                    </StackPanel>
                  </DockPanel>
                </Border>

                <!-- 6 Clean Health Cards -->
                <UniformGrid Columns='2' Margin='-6,0,-6,0'>
                  <Border Style='{StaticResource Card}' Margin='6'>
                    <StackPanel>
                      <TextBlock Text='电脑管家与核心服务' FontSize='11.5' Foreground='#7A879D'/>
                      <TextBlock x:Name='TxtPcmStatus' Text='检测中...' FontSize='14.5' FontWeight='SemiBold' Margin='0,6,0,0'/>
                    </StackPanel>
                  </Border>
                  <Border Style='{StaticResource Card}' Margin='6'>
                    <StackPanel>
                      <TextBlock Text='华为分享当前通道' FontSize='11.5' Foreground='#7A879D'/>
                      <TextBlock x:Name='TxtShareChannel' Text='检测中...' FontSize='14.5' FontWeight='SemiBold' Foreground='#315DE6' Margin='0,6,0,0'/>
                      <TextBlock x:Name='TxtShareReason' Text='' FontSize='11' Foreground='#7A879D' Margin='0,3,0,0'/>
                    </StackPanel>
                  </Border>
                  <Border Style='{StaticResource Card}' Margin='6'>
                    <StackPanel>
                      <TextBlock Text='无线网卡与蓝牙' FontSize='11.5' Foreground='#7A879D'/>
                      <TextBlock x:Name='TxtNicStatus' Text='检测中...' FontSize='12.5' FontWeight='SemiBold' Foreground='#1E293B' TextWrapping='Wrap' Margin='0,6,0,0'/>
                    </StackPanel>
                  </Border>
                  <Border Style='{StaticResource Card}' Margin='6'>
                    <StackPanel>
                      <TextBlock Text='Windows 防火墙全网络放行' FontSize='11.5' Foreground='#7A879D'/>
                      <TextBlock x:Name='TxtFirewallStatus' Text='检测中...' FontSize='14' FontWeight='SemiBold' Margin='0,6,0,0'/>
                    </StackPanel>
                  </Border>
                  <Border Style='{StaticResource Card}' Margin='6'>
                    <StackPanel>
                      <TextBlock Text='本机统一身份 SN' FontSize='11.5' Foreground='#7A879D'/>
                      <TextBlock x:Name='TxtSnStatus' Text='检测中...' FontSize='13.5' FontWeight='SemiBold' Foreground='#1E293B' Margin='0,6,0,0'/>
                    </StackPanel>
                  </Border>
                  <Border Style='{StaticResource Card}' Margin='6'>
                    <StackPanel>
                      <TextBlock Text='第三方虚拟显示器冲突检测' FontSize='11.5' Foreground='#7A879D'/>
                      <TextBlock x:Name='TxtVddStatus' Text='检测中...' FontSize='13.5' FontWeight='SemiBold' TextWrapping='Wrap' Margin='0,6,0,0'/>
                    </StackPanel>
                  </Border>
                </UniformGrid>
              </StackPanel>
            </ScrollViewer>
          </Border>

          <!-- Page 1: Collab & Share -->
          <Border x:Name='PageShare' Visibility='Collapsed'>
            <ScrollViewer VerticalScrollBarVisibility='Auto'>
              <StackPanel>
                <Border Style='{StaticResource Card}' Margin='0,0,0,14'>
                  <StackPanel>
                    <TextBlock Text='华为分享传输通道' FontSize='15.5' FontWeight='SemiBold' Foreground='#172033'/>
                    <TextBlock Text='零白名单实测机制：默认优先原厂原生华为分享（已原生解锁 Intel BE211 PCIe 蓝牙与通用 0xFD54 探测）；仅当运行期实测不支持或缺少无线/蓝牙时，自动无缝切换至 1:1 官方风格兼容通道。'
                               FontSize='12' Foreground='#667287' TextWrapping='Wrap' LineHeight='20' Margin='0,5,0,14'/>
                    <UniformGrid Columns='3' Margin='-5,0,-5,14'>
                      <RadioButton x:Name='RbShareAuto' Style='{StaticResource PillRadio}' Content='自动（推荐）' GroupName='ShareCh' Margin='5,0'/>
                      <RadioButton x:Name='RbShareNative' Style='{StaticResource PillRadio}' Content='强制原生模式' GroupName='ShareCh' Margin='5,0'/>
                      <RadioButton x:Name='RbShareCompat' Style='{StaticResource PillRadio}' Content='兼容（星河互联）' GroupName='ShareCh' Margin='5,0'/>
                    </UniformGrid>
                    <StackPanel Orientation='Horizontal'>
                      <Button x:Name='BtnApplyShareMode' Content='应用通道设置' Style='{StaticResource PrimaryBtn}' Margin='0,0,10,0'/>
                      <Button x:Name='BtnOpenShareUi' Content='打开华为分享发送窗口' Style='{StaticResource SoftBtn}'/>
                    </StackPanel>
                  </StackPanel>
                </Border>

                <Border Style='{StaticResource Card}'>
                  <StackPanel>
                    <TextBlock Text='多屏协同与连接稳连工具' FontSize='15.5' FontWeight='SemiBold' Foreground='#172033' Margin='0,0,0,12'/>
                    <WrapPanel Margin='0,0,0,14'>
                      <Button x:Name='BtnRepairAll' Content='一键修复连接与防火墙' Style='{StaticResource PrimaryBtn}' Margin='0,0,10,8'/>
                      <Button x:Name='BtnRepairTablet' Content='修复平板扩展屏运行时' Style='{StaticResource SoftBtn}' Margin='0,0,10,8'/>
                      <Button x:Name='BtnApplyFirewall' Content='补齐防火墙规则' Style='{StaticResource SoftBtn}' Margin='0,0,10,8'/>
                      <Button x:Name='BtnMurocCompat' Content='Intel MurocApi 修复' Style='{StaticResource SoftBtn}' Margin='0,0,0,8'/>
                    </WrapPanel>
                    <CheckBox x:Name='ChkNoLanIp' Content='校园网 / 公用网络防首连超时模式（跳过局域网 IP 直连，强制走 Wi-Fi Direct）' FontSize='12.5' Margin='0,2,0,10'/>
                    <CheckBox x:Name='ChkGpuBypass' Content='开启平板扩展屏独显绕过代理（双显卡笔记本推荐保持开启）' FontSize='12.5' Margin='0,2,0,10'/>
                    <CheckBox x:Name='ChkCursorFix' Content='开启防光标跳动保护（屏蔽非华为机型的触控注入回弹）' FontSize='12.5'/>
                  </StackPanel>
                </Border>
              </StackPanel>
            </ScrollViewer>
          </Border>

          <!-- Page 2: Perf & Fluency -->
          <Border x:Name='PagePerf' Visibility='Collapsed'>
            <ScrollViewer VerticalScrollBarVisibility='Auto'>
              <StackPanel>
                <Border Style='{StaticResource Card}' Margin='0,0,0,14'>
                  <StackPanel>
                    <TextBlock Text='电脑管家流畅度与低占用优化' FontSize='15.5' FontWeight='SemiBold' Foreground='#172033'/>
                    <TextBlock Text='在不影响多屏协同、华为分享、平板扩展与华为账号的前提下，为投屏解码进程优化高响应调度、休眠闲置后台诊断监听进程（节省约 50MB 内存），并自动修剪管家超大历史日志。'
                               FontSize='12' Foreground='#667287' TextWrapping='Wrap' LineHeight='20' Margin='0,5,0,14'/>
                    <CheckBox x:Name='ChkPerfOpt' Content='启用流光版流畅度与低占用优化策略（安装默认已开启）' FontSize='12.5' Margin='0,0,0,14'/>
                    <Border Background='#F6F8FC' BorderBrush='#E6ECF5' BorderThickness='1' CornerRadius='12' Padding='14,10' Margin='0,0,0,14'>
                      <TextBlock x:Name='TxtLogSize' Text='当前日志目录占用：检测中...' FontSize='12.5' Foreground='#3B4C68'/>
                    </Border>
                    <WrapPanel>
                      <Button x:Name='BtnApplyPerf' Content='立即执行全面流畅优化' Style='{StaticResource PrimaryBtn}' Margin='0,0,10,6'/>
                      <Button x:Name='BtnCleanPcmLogs' Content='一键清理管家历史日志' Style='{StaticResource SoftBtn}' Margin='0,0,10,6'/>
                      <Button x:Name='BtnRestorePerf' Content='恢复默认服务配置' Style='{StaticResource SoftBtn}' Margin='0,0,0,6'/>
                    </WrapPanel>
                  </StackPanel>
                </Border>
              </StackPanel>
            </ScrollViewer>
          </Border>

          <!-- Page 3: Diagnostics -->
          <Border x:Name='PageDiag' Visibility='Collapsed'>
            <Grid>
              <Grid.RowDefinitions>
                <RowDefinition Height='Auto'/>
                <RowDefinition Height='*'/>
              </Grid.RowDefinitions>
              <Border Grid.Row='0' Style='{StaticResource Card}' Margin='0,0,0,14'>
                <StackPanel>
                  <TextBlock Text='按需诊断日志收集' FontSize='15.5' FontWeight='SemiBold' Foreground='#172033'/>
                  <TextBlock Text='正式版默认不在桌面常驻日志包（保持桌面整洁与零后台占用）。需要反馈问题时点击下方按钮一键生成并定位，绝不自动上传。'
                             FontSize='12' Foreground='#667287' TextWrapping='Wrap' LineHeight='20' Margin='0,5,0,12'/>
                  <WrapPanel Margin='0,0,0,12'>
                    <Button x:Name='BtnCollectZip' Content='立即生成桌面诊断包' Style='{StaticResource PrimaryBtn}' Margin='0,0,10,6'/>
                    <Button x:Name='BtnLocateZip' Content='定位最新桌面诊断包' Style='{StaticResource SoftBtn}' Margin='0,0,10,6'/>
                    <Button x:Name='BtnOpenLogDir' Content='打开日志目录' Style='{StaticResource SoftBtn}' Margin='0,0,10,6'/>
                    <Button x:Name='BtnP2pSnap' Content='P2P 网卡快照' Style='{StaticResource SoftBtn}' Margin='0,0,0,6'/>
                  </WrapPanel>
                  <CheckBox x:Name='ChkContDiag' Content='排障持续自动记录模式（仅在配合排查偶发断连时临时开启）' FontSize='12'/>
                </StackPanel>
              </Border>
              <Border Grid.Row='1' Style='{StaticResource Card}' Padding='14,12'>
                <DockPanel>
                  <TextBlock DockPanel.Dock='Top' Text='实时操作输出' FontSize='12' FontWeight='SemiBold' Foreground='#667287' Margin='0,0,0,8'/>
                  <TextBox x:Name='TxtLog' IsReadOnly='True' VerticalScrollBarVisibility='Auto' HorizontalScrollBarVisibility='Auto'
                           FontFamily='Consolas, Microsoft YaHei UI' FontSize='11.5' Background='#F7F9FD' BorderBrush='#E6ECF5'
                           Padding='10' TextWrapping='Wrap'/>
                </DockPanel>
              </Border>
            </Grid>
          </Border>

          <!-- Page 4: Advanced & Uninstall -->
          <Border x:Name='PageAdv' Visibility='Collapsed'>
            <ScrollViewer VerticalScrollBarVisibility='Auto'>
              <StackPanel>
                <Border Style='{StaticResource Card}' Margin='0,0,0,14'>
                  <StackPanel>
                    <TextBlock Text='底层驱动代理与文件校验' FontSize='15' FontWeight='SemiBold' Foreground='#172033' Margin='0,0,0,12'/>
                    <StackPanel Orientation='Horizontal' Margin='0,0,0,12'>
                      <TextBlock Text='BLE 代理：' VerticalAlignment='Center' FontSize='12.5' Foreground='#4F5D75'/>
                      <ComboBox x:Name='CmbBleMode' Width='125' Margin='4,0,8,0'>
                        <ComboBoxItem Content='自动 (auto)' Tag='auto'/>
                        <ComboBoxItem Content='原生 (native)' Tag='native'/>
                        <ComboBoxItem Content='兼容 (compat)' Tag='compat'/>
                      </ComboBox>
                      <Button x:Name='BtnApplyBleMode' Content='应用' Style='{StaticResource SoftBtn}' Padding='12,5' Margin='0,0,20,0'/>
                      <TextBlock Text='P2P 承载：' VerticalAlignment='Center' FontSize='12.5' Foreground='#4F5D75'/>
                      <ComboBox x:Name='CmbP2pMode' Width='125' Margin='4,0,8,0'>
                        <ComboBoxItem Content='自动 (auto)' Tag='auto'/>
                        <ComboBoxItem Content='原生 (native)' Tag='native'/>
                        <ComboBoxItem Content='兼容 (compat)' Tag='compat'/>
                      </ComboBox>
                      <Button x:Name='BtnApplyP2pMode' Content='应用' Style='{StaticResource SoftBtn}' Padding='12,5'/>
                    </StackPanel>
                    <WrapPanel>
                      <Button x:Name='BtnRepairFiles' Content='修复安装文件' Style='{StaticResource SoftBtn}' Margin='0,0,8,6'/>
                      <Button x:Name='BtnVerifyFiles' Content='文件完整性校验' Style='{StaticResource SoftBtn}' Margin='0,0,8,6'/>
                      <Button x:Name='BtnPatchHwHal' Content='HwMirror SMBIOS 修复' Style='{StaticResource SoftBtn}' Margin='0,0,8,6'/>
                      <Button x:Name='BtnCleanupLegacy' Content='清理旧版残留' Style='{StaticResource SoftBtn}' Margin='0,0,0,6'/>
                    </WrapPanel>
                  </StackPanel>
                </Border>

                <Border Style='{StaticResource Card}' BorderBrush='#F7D6D6' Background='#FFFCFC' Margin='0,0,0,14'>
                  <StackPanel>
                    <TextBlock Text='卸载管理' FontSize='15' FontWeight='SemiBold' Foreground='#C42B2F' Margin='0,0,0,4'/>
                    <TextBlock Text='可仅卸载增强组件并恢复官方原版状态，或完整卸载华为电脑管家流光版与电脑管家。' FontSize='12' Foreground='#667287' Margin='0,0,0,12'/>
                    <WrapPanel>
                      <Button x:Name='BtnUninstallMod' Content='卸载增强组件（保留电脑管家）' Style='{StaticResource DangerBtn}' Margin='0,0,10,4'/>
                      <Button x:Name='BtnUninstallAll' Content='完整卸载（流光版 + 电脑管家）' Style='{StaticResource DangerBtn}' Margin='0,0,0,4'/>
                    </WrapPanel>
                  </StackPanel>
                </Border>

                <Border Style='{StaticResource Card}'>
                  <StackPanel>
                    <TextBlock Text='关于、免责声明与开源致谢' FontSize='14.5' FontWeight='SemiBold' Foreground='#172033' Margin='0,0,0,6'/>
                    <TextBlock x:Name='TxtAboutInfo' FontSize='11.5' Foreground='#5A687E' LineHeight='20' TextWrapping='Wrap'/>
                  </StackPanel>
                </Border>
              </StackPanel>
            </ScrollViewer>
          </Border>
        </Grid>
      </Grid>

      <!-- Bottom Status Strip -->
      <Grid Grid.Row='2' Background='#FAFBFD'>
        <Border BorderBrush='#EEF1F6' BorderThickness='0,1,0,0'/>
        <DockPanel Margin='24,0'>
          <StackPanel DockPanel.Dock='Right' Orientation='Horizontal' VerticalAlignment='Center'>
            <ProgressBar x:Name='ProgBar' Width='130' Height='5' IsIndeterminate='True' Visibility='Collapsed' VerticalAlignment='Center' Foreground='#347DFF' Margin='0,0,12,0'/>
            <Button x:Name='BtnOpenPcManager' Content='打开华为电脑管家 >' Foreground='#3B68D8' Background='Transparent' BorderThickness='0' Cursor='Hand' FontSize='11.5' FontWeight='SemiBold'/>
          </StackPanel>
          <StackPanel Orientation='Horizontal' VerticalAlignment='Center'>
            <Ellipse Width='7' Height='7' Fill='#34C759' Margin='0,0,8,0' VerticalAlignment='Center'/>
            <TextBlock x:Name='TxtFooterStatus' Text='就绪' FontSize='11.5' Foreground='#667287' VerticalAlignment='Center'/>
          </StackPanel>
        </DockPanel>
      </Grid>
    </Grid>
  </Border>
</Window>";
    }
}
