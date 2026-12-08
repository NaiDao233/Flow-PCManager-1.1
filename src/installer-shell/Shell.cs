using System;
using System.IO;
using System.Text;
using System.Reflection;
using System.Diagnostics;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Markup;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using System.Security.AccessControl;
using System.Security.Principal;

class ModernSetup
{
    [STAThread]
    static int Main(string[] args)
    {
        SecurePackage.VerifiedSession package = null;
        try
        {
#if !PREVIEW
            if (BuildInfo.Distribution)
            {
                try
                {
                    package = SecurePackage.OpenVerified(Assembly.GetExecutingAssembly().Location);
                }
                catch
                {
                    MessageBox.Show(
                        "安装包完整性校验失败。文件可能已被修改或损坏，请使用发布者提供的原始安装包。",
                        "华为电脑管家流光版 1.1 · 文件校验失败",
                        MessageBoxButton.OK, MessageBoxImage.Error);
                    return 13;
                }
            }
#endif
            bool created;
            using (var mutex = new Mutex(true, @"Local\HwPcMod.ModernSetup.V2", out created))
            {
                if (!created)
                {
                    MessageBox.Show("安装窗口已经打开，请切换到现有窗口。", "华为电脑管家流光版 1.1");
                    return 2;
                }
                try
                {
                    var app = new Application();
                    app.ShutdownMode = ShutdownMode.OnMainWindowClose;
                    var shell = new SetupShell(package);
                    app.Run(shell.Window);
                    return shell.ExitCode;
                }
                catch (Exception e)
                {
                    MessageBox.Show("无法打开安装界面：" + e.Message, "华为电脑管家流光版 1.1");
                    return 1;
                }
            }
        }
        finally
        {
            if (package != null) package.Dispose();
        }
    }
}

class SetupShell
{
    readonly SecurePackage.VerifiedSession package;
    public Window Window;
    public int ExitCode = 2;
    bool busy;
    string logPath = "", stageDir = "";
    DateTime started, childStart;
    Process child;
    readonly string root = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData), "HwPcMod");
    readonly DispatcherTimer timer = new DispatcherTimer();

    public SetupShell(SecurePackage.VerifiedSession package)
    {
        this.package = package;
        using (var s = Assembly.GetExecutingAssembly().GetManifestResourceStream("Shell.xaml"))
            Window = (Window)XamlReader.Load(s);
        Window.Width = Math.Min(920, SystemParameters.WorkArea.Width - 24);
        Window.Height = Math.Min(680, SystemParameters.WorkArea.Height - 24);
        using (var s = Assembly.GetExecutingAssembly().GetManifestResourceStream("Brand.png"))
        {
            var b = new BitmapImage();
            b.BeginInit();
            b.CacheOption = BitmapCacheOption.OnLoad;
            b.StreamSource = s;
            b.EndInit();
            b.Freeze();
            N<Image>("BrandIcon").Source = b;
            Window.Icon = b;
        }
        using (var s = Assembly.GetExecutingAssembly().GetManifestResourceStream("Hero.png"))
        {
            if (s != null)
            {
                var hb = new BitmapImage();
                hb.BeginInit();
                hb.CacheOption = BitmapCacheOption.OnLoad;
                hb.StreamSource = s;
                hb.EndInit();
                hb.Freeze();
                N<Image>("HeroImage").Source = hb;
            }
        }
        using (var s = Assembly.GetExecutingAssembly().GetManifestResourceStream("Notice.txt"))
        using (var r = new StreamReader(s, Encoding.UTF8))
            N<TextBlock>("NoticeText").Text = r.ReadToEnd();

        N<Grid>("Header").MouseLeftButtonDown += delegate(object s, MouseButtonEventArgs e)
        {
            if (e.OriginalSource is TextBlock || e.OriginalSource == N<Grid>("Header") || e.OriginalSource is Image || e.OriginalSource is Border)
                Window.DragMove();
        };
        N<Button>("Minimize").Click += delegate { Window.WindowState = WindowState.Minimized; };
        N<Button>("Close").Click += delegate { Window.Close(); };
        N<Button>("NoticeLink").Click += delegate { ShowNotice(); };
        N<Button>("NoticeCancel").Click += delegate
        {
            N<Grid>("NoticeLayer").Visibility = Visibility.Collapsed;
            N<CheckBox>("Consent").Focus();
        };
        N<Button>("NoticeAgree").Click += delegate
        {
            N<CheckBox>("Consent").IsChecked = true;
            N<TextBlock>("ConsentHint").Visibility = Visibility.Hidden;
            N<Grid>("NoticeLayer").Visibility = Visibility.Collapsed;
            N<Button>("Install").Focus();
        };
        N<Button>("Install").Click += async delegate
        {
            if (N<CheckBox>("Consent").IsChecked != true)
            {
                N<TextBlock>("ConsentHint").Visibility = Visibility.Visible;
                ShowNotice();
                return;
            }
            await BeginInstall();
        };
        N<CheckBox>("Consent").Checked += delegate { N<TextBlock>("ConsentHint").Visibility = Visibility.Hidden; };
        N<Button>("Done").Click += delegate { Window.Close(); };
        N<Button>("OpenMaint").Click += delegate
        {
            string maint = Path.Combine(root, @"installer-v3\HwPcModMaintenance.exe");
            try
            {
                if (File.Exists(maint))
                {
                    Process.Start(new ProcessStartInfo(maint, "--appdir \"" + Path.GetDirectoryName(maint) + "\"")
                    {
                        WorkingDirectory = Path.GetDirectoryName(maint),
                        UseShellExecute = true
                    });
                }
            }
            catch { }
        };
        N<Button>("LogLink").Click += delegate { OpenLog(); };
        N<Button>("FinishLog").Click += delegate { OpenLog(); };
        Window.Closing += delegate(object s, System.ComponentModel.CancelEventArgs e)
        {
            if (busy)
            {
                e.Cancel = true;
                N<TextBlock>("Subtitle").Text = "安装正在进行，可以最小化窗口，请保持电脑开启。";
            }
        };
        Window.PreviewKeyDown += delegate(object s, KeyEventArgs e)
        {
            if (e.Key == Key.Escape && N<Grid>("NoticeLayer").Visibility == Visibility.Visible)
            {
                N<Grid>("NoticeLayer").Visibility = Visibility.Collapsed;
                e.Handled = true;
            }
        };
        Window.Loaded += async delegate
        {
            Animate();
#if PREVIEW
            await RunAutoCaptureIfRequested();
#endif
        };
        timer.Interval = TimeSpan.FromMilliseconds(450);
        timer.Tick += delegate { UpdateProgress(); };
        Window.Closed += delegate { timer.Stop(); };

#if PREVIEW
        Window.Title = "华为电脑管家流光版 1.1 · 界面预览";
        N<TextBlock>("VersionTag").Text = "流光版 1.1";
#else
        N<TextBlock>("VersionTag").Text = "流光版 1.1";
#endif
    }

    T N<T>(string name) where T : class { return Window.FindName(name) as T; }

    void ShowNotice()
    {
        N<Grid>("NoticeLayer").Visibility = Visibility.Visible;
        Fade(N<Grid>("NoticeLayer"));
        N<Button>("NoticeAgree").Focus();
    }

    void Fade(UIElement target)
    {
        target.BeginAnimation(UIElement.OpacityProperty, new DoubleAnimation(0, 1, TimeSpan.FromMilliseconds(260)));
    }

    void Animate()
    {
        if (!SystemParameters.ClientAreaAnimation) return;
        var heroAnim = new DoubleAnimation(-3.5, 4.5, TimeSpan.FromSeconds(4.2))
        {
            AutoReverse = true,
            RepeatBehavior = RepeatBehavior.Forever,
            EasingFunction = new SineEase { EasingMode = EasingMode.EaseInOut }
        };
        N<TranslateTransform>("HeroFloat").BeginAnimation(TranslateTransform.YProperty, heroAnim);
        Fade(N<Grid>("Hero"));
        Fade(N<StackPanel>("Heading"));
    }

    void Progress(double? value, string stage)
    {
        N<TextBlock>("Stage").Text = stage;
        if (value.HasValue)
        {
            N<Border>("Indeterminate").Visibility = Visibility.Collapsed;
            double percent = Math.Max(0, Math.Min(99, value.Value));
            N<TextBlock>("Percent").Text = ((int)percent) + "%";
            N<Border>("Fill").BeginAnimation(
                FrameworkElement.WidthProperty,
                new DoubleAnimation(440 * percent / 100, TimeSpan.FromMilliseconds(380)) { EasingFunction = new SineEase { EasingMode = EasingMode.EaseOut } });
        }
        else
        {
            N<TextBlock>("Percent").Text = "";
            N<Border>("Fill").Width = 0;
            N<Border>("Indeterminate").Visibility = Visibility.Visible;
            N<TranslateTransform>("Sweep").BeginAnimation(
                TranslateTransform.XProperty,
                new DoubleAnimation(-90, 440, TimeSpan.FromSeconds(1.6)) { RepeatBehavior = RepeatBehavior.Forever });
        }
    }

    async Task BeginInstall()
    {
        busy = true;
        started = DateTime.UtcNow;
        N<StackPanel>("Welcome").Visibility = Visibility.Collapsed;
        N<StackPanel>("Working").Visibility = Visibility.Visible;
        Fade(N<StackPanel>("Working"));
        N<TextBlock>("Headline").Text = "好体验，即将就绪";
        N<TextBlock>("Subtitle").Text = "正在为你的电脑配置流光版多屏协同与无缝华为分享。";
        Progress(null, "正在准备安装文件");
        timer.Start();
#if PREVIEW
        for (int i = 0; i <= 98; i += 2)
        {
            await Task.Delay(80);
            Progress(i, i < 20 ? "正在展开安装文件" : i < 75 ? "正在配置协同组件与流畅度优化" : "正在完成安装检查");
        }
        Complete(new InstallOutcome { Success = true });
        return;
#else
        try
        {
            string run = Guid.NewGuid().ToString("N");
            stageDir = CreatePrivateStage();
            logPath = Path.Combine(root, "logs", "modern-setup-" + DateTime.Now.ToString("yyyyMMdd-HHmmss") + "-" + run + ".log");
            Directory.CreateDirectory(Path.GetDirectoryName(logPath));
            string inner = Path.Combine(stageDir, "HwPcMod-Core.exe");
            await Task.Run(() =>
            {
                Action<double> update = delegate(double p)
                {
                    Window.Dispatcher.BeginInvoke(new Action(() => Progress(p * 8, "正在校验安装文件")));
                };
                if (BuildInfo.Distribution)
                {
                    if (package == null) throw new InvalidDataException("安装包尚未通过验证。");
                    package.Extract(inner, update);
                }
                else
                {
                    InstallerEngine.ExtractBundle(Assembly.GetExecutingAssembly().Location, inner, update);
                }
            });
            using (var verified = await Task.Run(() => InstallerEngine.HoldCore(inner)))
            {
                Progress(null, "正在展开安装文件");
                childStart = DateTime.UtcNow;
                child = InstallerEngine.StartCore(verified.Name, logPath, stageDir, run);
                if (child == null) throw new IOException("无法启动安装流程。");
                await Task.Run(() => child.WaitForExit());
            }
            var outcome = await Task.Run(() => InstallerEngine.ReadRunOutcome(child.ExitCode, logPath, run));
            Complete(outcome);
        }
        catch (Exception e)
        {
            try { if (logPath.Length > 0) File.AppendAllText(logPath, Environment.NewLine + e.ToString(), Encoding.UTF8); } catch { }
            Complete(new InstallOutcome { Error = e.Message });
        }
        finally
        {
            if (child != null) { child.Dispose(); child = null; }
            CleanupStage();
        }
#endif
    }

    void UpdateProgress()
    {
        TimeSpan span = DateTime.UtcNow - started;
        N<TextBlock>("Elapsed").Text = "已用时 " + ((int)span.TotalMinutes).ToString("00") + ":" + span.Seconds.ToString("00") + "  ·  请保持电脑开启";
        if (child == null) return;
        string path = Path.Combine(root, "install-progress.txt");
        try
        {
            if (!File.Exists(path) || File.GetLastWriteTimeUtc(path) < childStart) return;
            var v = InstallerEngine.ReadValues(path);
            int pc;
            string raw = InstallerEngine.Value(v, "Percent");
            if (!int.TryParse(raw, out pc) || pc < 0 || pc > 100) return;
            string phase = InstallerEngine.Value(v, "Phase"), message = InstallerEngine.Value(v, "Message");
            if (phase == "engine") message = "正在配置录制引擎";
            else if (phase == "finalize") message = "正在完成安装检查与流畅度优化";
            if (message.Length == 0) message = "正在配置协同组件";
            N<TextBlock>("Stage").TextTrimming = TextTrimming.CharacterEllipsis;
            N<TextBlock>("Stage").MaxWidth = 370;
            N<TextBlock>("Stage").HorizontalAlignment = HorizontalAlignment.Left;
            N<TextBlock>("Stage").ToolTip = message;
            Progress(8 + pc * .90, message);
        }
        catch (IOException) { }
        catch (UnauthorizedAccessException) { }
    }

    void Complete(InstallOutcome result)
    {
        busy = false;
        timer.Stop();
        ExitCode = result.Success ? 0 : 4;
        N<StackPanel>("Working").Visibility = Visibility.Collapsed;
        N<StackPanel>("Finished").Visibility = Visibility.Visible;
        Fade(N<StackPanel>("Finished"));
        N<TextBlock>("Headline").Text = result.Success ? "已就绪，开启协同体验" : "安装暂未完成";
        string summary = String.IsNullOrEmpty(result.Warning)
            ? "华为电脑管家流光版 1.1 已安装完成并自动启动，随时可在开始菜单打开维护中心。"
            : result.Warning;
        if (result.Reboot) summary += " 请在方便时重启电脑，以完成剩余配置。";
        N<TextBlock>("Subtitle").Text = result.Success ? summary : (result.Error ?? "请查看安装日志了解原因。");
        N<TextBlock>("Subtitle").MaxWidth = 680;
        N<TextBlock>("Subtitle").TextWrapping = TextWrapping.Wrap;
        N<TextBlock>("Subtitle").MaxHeight = 50;
        N<TextBlock>("Subtitle").TextTrimming = TextTrimming.CharacterEllipsis;
        N<TextBlock>("Subtitle").ToolTip = N<TextBlock>("Subtitle").Text;
        N<Button>("OpenMaint").Visibility = (result.Success && File.Exists(Path.Combine(root, @"installer-v3\HwPcModMaintenance.exe"))) ? Visibility.Visible : Visibility.Collapsed;
        N<Button>("Done").Content = result.Success ? "完成" : "关闭";
    }

#if PREVIEW
    async Task RunAutoCaptureIfRequested()
    {
        string[] args = Environment.GetCommandLineArgs();
        int i = Array.IndexOf(args, "--capture");
        if (i < 0 || i + 1 >= args.Length) return;
        string dir = args[i + 1];
        Directory.CreateDirectory(dir);
        await Task.Delay(500);
        SaveVisual(Path.Combine(dir, "setup_home.png"));

        N<Grid>("NoticeLayer").Visibility = Visibility.Visible;
        N<Grid>("NoticeLayer").Opacity = 1;
        await Task.Delay(250);
        SaveVisual(Path.Combine(dir, "setup_notice.png"));

        N<Grid>("NoticeLayer").Visibility = Visibility.Collapsed;
        N<CheckBox>("Consent").IsChecked = true;
        N<StackPanel>("Welcome").Visibility = Visibility.Collapsed;
        N<StackPanel>("Working").Visibility = Visibility.Visible;
        N<StackPanel>("Working").Opacity = 1;
        N<TextBlock>("Headline").Text = "好体验，即将就绪";
        N<TextBlock>("Subtitle").Text = "正在为你的电脑配置流光版多屏协同与无缝华为分享。";
        N<TextBlock>("Elapsed").Text = "已用时 00:24  ·  请保持电脑开启";
        N<Border>("Indeterminate").Visibility = Visibility.Collapsed;
        N<TextBlock>("Stage").Text = "正在配置协同组件与流畅度优化";
        N<TextBlock>("Percent").Text = "64%";
        N<Border>("Fill").Width = 440 * 0.64;
        await Task.Delay(250);
        SaveVisual(Path.Combine(dir, "setup_working.png"));

        Window.Close();
    }

    void SaveVisual(string file)
    {
        Window.UpdateLayout();
        var visual = (FrameworkElement)Window.Content;
        var bmp = new RenderTargetBitmap((int)Window.ActualWidth, (int)Window.ActualHeight, 96, 96, PixelFormats.Pbgra32);
        bmp.Render(visual);
        var enc = new PngBitmapEncoder();
        enc.Frames.Add(BitmapFrame.Create(bmp));
        using (var f = File.Create(file)) enc.Save(f);
    }
#endif

    void OpenLog()
    {
        try
        {
            if (File.Exists(logPath))
                Process.Start(new ProcessStartInfo("notepad.exe", "\"" + logPath + "\"") { UseShellExecute = false });
            else
                N<TextBlock>("Subtitle").Text = "安装开始后，可在这里查看日志。";
        }
        catch (Exception e) { N<TextBlock>("Subtitle").Text = e.Message; }
    }

    string CreatePrivateStage()
    {
        var security = new DirectorySecurity();
        security.SetAccessRuleProtection(true, false);
        security.AddAccessRule(new FileSystemAccessRule(new SecurityIdentifier(WellKnownSidType.BuiltinAdministratorsSid, null), FileSystemRights.FullControl, InheritanceFlags.ContainerInherit | InheritanceFlags.ObjectInherit, PropagationFlags.None, AccessControlType.Allow));
        security.AddAccessRule(new FileSystemAccessRule(new SecurityIdentifier(WellKnownSidType.LocalSystemSid, null), FileSystemRights.FullControl, InheritanceFlags.ContainerInherit | InheritanceFlags.ObjectInherit, PropagationFlags.None, AccessControlType.Allow));
        var path = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData), "HwPcMod-Setup-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(path, security);
        return path;
    }

    void CleanupStage()
    {
        try
        {
            string parent = Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData);
            if (stageDir.Length == 0 || Path.GetDirectoryName(stageDir) != parent || !Path.GetFileName(stageDir).StartsWith("HwPcMod-Setup-", StringComparison.Ordinal)) return;
            string f = Path.Combine(stageDir, "HwPcMod-Core.exe");
            if (File.Exists(f)) File.Delete(f);
            Directory.Delete(stageDir, false);
        }
        catch { }
    }
}
