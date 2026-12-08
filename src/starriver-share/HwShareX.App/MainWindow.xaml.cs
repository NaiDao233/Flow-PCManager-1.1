using System.Collections.ObjectModel;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using HwShareX.Core;
using WpfBrushes = System.Windows.Media.Brushes;
using WpfColor = System.Windows.Media.Color;
using WpfOrientation = System.Windows.Controls.Orientation;

namespace HwShareX.App;

public sealed class MainWindow : Window
{
    private readonly TrustStore _store;
    private readonly CoapDiscoveryService _discovery;
    private readonly MultiChannelTransferEngine _engine;
    private readonly LanWebDropServer _webDrop;
    private readonly System.Windows.Forms.NotifyIcon _tray;

    private readonly ObservableCollection<DiscoveredPeer> _peers = [];
    private readonly List<string> _queuedSendPaths;

    private TextBlock _netBanner = null!;
    private System.Windows.Controls.Image _qrImage = null!;
    private TextBlock _qrUrlText = null!;
    private TextBlock _qrPinText = null!;
    private StackPanel _webSharedPanel = null!;
    private StackPanel _peerListPanel = null!;
    private TextBlock _statusText = null!;
    private System.Windows.Controls.ProgressBar _progressBar = null!;
    private System.Windows.Controls.ComboBox _channelsBox = null!;
    private StackPanel _historyPanel = null!;
    private Border _previewCard = null!;
    private System.Windows.Controls.Image _previewImage = null!;
    private TextBlock _previewLabel = null!;
    private string? _lastImagePath;
    private bool _reallyExit;

    public MainWindow(List<string> initialSendPaths)
    {
        _queuedSendPaths = initialSendPaths;
        _store = new TrustStore();
        _discovery = new CoapDiscoveryService(_store, _store.Config.Port);
        _engine = new MultiChannelTransferEngine(_store, _store.Config.Port);
        _webDrop = new LanWebDropServer(_store, _store.Config.Port);
        _engine.WebDropHandler = _webDrop;

        Title = "HwPcMod 极速星河互联 (HwShareX · 5684 多通道 + 手机扫码快传)";
        Width = 860;
        Height = 680;
        MinWidth = 760;
        MinHeight = 600;
        WindowStartupLocation = WindowStartupLocation.CenterScreen;
        Background = new SolidColorBrush(WpfColor.FromRgb(0xF4, 0xF6, 0xFB));
        FontFamily = new System.Windows.Media.FontFamily("Microsoft YaHei UI");
        AllowDrop = true;
        Drop += OnWindowDrop;
        DragOver += (_, e) =>
        {
            e.Effects = e.Data.GetDataPresent(System.Windows.DataFormats.FileDrop)
                ? System.Windows.DragDropEffects.Copy : System.Windows.DragDropEffects.None;
            e.Handled = true;
        };

        BuildUi();

        _tray = new System.Windows.Forms.NotifyIcon
        {
            Icon = SystemIcons.Application,
            Text = "HwPcMod 极速星河互联 (5684 多通道 + 手机扫码快传)",
            Visible = true
        };
        var menu = new System.Windows.Forms.ContextMenuStrip();
        menu.Items.Add("打开主界面", null, (_, _) => Dispatcher.Invoke(ShowAndActivate));
        menu.Items.Add("📱 复制手机扫码快传链接", null, (_, _) => Dispatcher.Invoke(CopyWebDropUrl));
        menu.Items.Add("⚡ 发送剪贴板内容", null, (_, _) => Dispatcher.Invoke(SendClipboardNow));
        menu.Items.Add("打开接收目录", null, (_, _) => OpenReceiveFolder());
        menu.Items.Add(new System.Windows.Forms.ToolStripSeparator());
        menu.Items.Add("退出 HwShareX", null, (_, _) => Dispatcher.Invoke(ExitCompletely));
        _tray.ContextMenuStrip = menu;
        _tray.DoubleClick += (_, _) => Dispatcher.Invoke(ShowAndActivate);

        _discovery.PeersChanged += peers => Dispatcher.Invoke(() => RefreshPeers(peers));
        _engine.ProgressChanged += prog => Dispatcher.Invoke(() => OnProgress(prog));
        _engine.ConfirmIncomingAsync = ConfirmIncomingOnUiAsync;

        _webDrop.ProgressChanged += prog => Dispatcher.Invoke(() => OnProgress(prog));
        _webDrop.SharedFilesChanged += () => Dispatcher.Invoke(RefreshWebSharedPanel);
        _webDrop.GetPcClipboardText = () => Dispatcher.Invoke(() =>
            System.Windows.Clipboard.ContainsText() ? System.Windows.Clipboard.GetText() : "");
        _webDrop.OnClipboardFromPhone = (txt, ip) => Dispatcher.Invoke(() =>
        {
            if (!string.IsNullOrEmpty(txt))
            {
                try { System.Windows.Clipboard.SetText(txt); } catch { }
                string preview = txt.Length > 36 ? txt[..36] + "..." : txt;
                _statusText.Text = $"已收到手机 ({ip}) 发来的剪贴板并自动复制: {preview.Replace("\r", " ").Replace("\n", " ")}";
                RefreshHistoryPanel();
            }
        });

        Closing += (_, e) =>
        {
            if (!_reallyExit)
            {
                e.Cancel = true;
                Hide();
                _tray.ShowBalloonTip(2000, "HwShareX 已最小化到托盘", "继续在后台监听 5684 多通道与手机扫码快传", System.Windows.Forms.ToolTipIcon.Info);
            }
        };

        StartServices();
        RefreshNetworkBanner();
        RefreshQrCard();
        RefreshWebSharedPanel();
        RefreshHistoryPanel();

        if (_queuedSendPaths.Count > 0)
        {
            _webDrop.AddSharedPaths(_queuedSendPaths);
            _statusText.Text = $"已载入 {_queuedSendPaths.Count} 项待发文件：可勾选左侧 5684 设备直传，或手机扫码立即下载";
        }
    }

    private void BuildUi()
    {
        var root = new Grid { Margin = new Thickness(18) };
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

        // Top Header Card
        var headerCard = CreateCard(new Thickness(0, 0, 0, 12));
        var headerStack = new StackPanel();
        var titleRow = new DockPanel();
        var title = new TextBlock
        {
            Text = "HwPcMod 极速星河互联 · HwShareX",
            FontSize = 18,
            FontWeight = FontWeights.SemiBold,
            Foreground = new SolidColorBrush(WpfColor.FromRgb(0x14, 0x1E, 0x33))
        };
        var badge = new Border
        {
            Background = new SolidColorBrush(WpfColor.FromRgb(0xE8, 0xF1, 0xFF)),
            CornerRadius = new CornerRadius(10),
            Padding = new Thickness(10, 4, 10, 4),
            Child = new TextBlock
            {
                Text = "5684 多通道并发 · 手机扫码快传 · VPN 隔离",
                FontSize = 11,
                Foreground = new SolidColorBrush(WpfColor.FromRgb(0x0A, 0x59, 0xF7)),
                FontWeight = FontWeights.SemiBold
            }
        };
        DockPanel.SetDock(badge, Dock.Right);
        titleRow.Children.Add(badge);
        titleRow.Children.Add(title);
        headerStack.Children.Add(titleRow);

        _netBanner = new TextBlock
        {
            Margin = new Thickness(0, 6, 0, 0),
            FontSize = 12,
            Foreground = new SolidColorBrush(WpfColor.FromRgb(0x52, 0x60, 0x7A)),
            TextWrapping = TextWrapping.Wrap
        };
        headerStack.Children.Add(_netBanner);
        headerCard.Child = headerStack;
        Grid.SetRow(headerCard, 0);
        root.Children.Add(headerCard);

        // Middle 2-Column Workspace
        var mid = new Grid();
        mid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1.08, GridUnitType.Star) });
        mid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(12) });
        mid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1.12, GridUnitType.Star) });

        // Left Column: Top = Phone QR Fast Drop Card, Bottom = Online 5684 Devices
        var leftStack = new Grid();
        leftStack.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        leftStack.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });

        // Phone QR Fast Drop Card
        var qrCard = CreateCard(new Thickness(0, 0, 0, 10));
        var qrOuter = new StackPanel();
        var qrHead = new DockPanel { Margin = new Thickness(0, 0, 0, 8) };
        var rotBtn = CreateSecondaryButton("刷新码", (_, _) =>
        {
            _webDrop.RotateCredentials();
            RefreshQrCard();
            _statusText.Text = "已刷新手机扫码快传二维码与 6 位口令（旧链接已失效）";
        });
        rotBtn.Padding = new Thickness(9, 3, 9, 3);
        DockPanel.SetDock(rotBtn, Dock.Right);
        qrHead.Children.Add(rotBtn);
        qrHead.Children.Add(new TextBlock
        {
            Text = "📱 手机扫码快传（免装 App · 零网卡限制）",
            FontSize = 13,
            FontWeight = FontWeights.SemiBold,
            VerticalAlignment = VerticalAlignment.Center
        });
        qrOuter.Children.Add(qrHead);

        var qrBody = new DockPanel();
        var qrFrame = new Border
        {
            Background = WpfBrushes.White,
            BorderBrush = new SolidColorBrush(WpfColor.FromRgb(0xE3, 0xE8, 0xF2)),
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(8),
            Padding = new Thickness(4),
            Margin = new Thickness(0, 0, 12, 0),
            VerticalAlignment = VerticalAlignment.Top
        };
        _qrImage = new System.Windows.Controls.Image
        {
            Width = 124,
            Height = 124,
            Stretch = Stretch.Uniform
        };
        RenderOptions.SetBitmapScalingMode(_qrImage, BitmapScalingMode.NearestNeighbor);
        qrFrame.Child = _qrImage;
        DockPanel.SetDock(qrFrame, Dock.Left);
        qrBody.Children.Add(qrFrame);

        var qrInfo = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
        qrInfo.Children.Add(new TextBlock
        {
            Text = "鸿蒙/安卓/iPhone 扫一扫即刻满速互传文件与剪贴板",
            FontSize = 11.5,
            Foreground = new SolidColorBrush(WpfColor.FromRgb(0x3B, 0x4E, 0x70)),
            TextWrapping = TextWrapping.Wrap,
            Margin = new Thickness(0, 0, 0, 6)
        });
        _qrUrlText = new TextBlock
        {
            FontSize = 12,
            FontWeight = FontWeights.SemiBold,
            Foreground = new SolidColorBrush(WpfColor.FromRgb(0x0A, 0x59, 0xF7)),
            TextWrapping = TextWrapping.Wrap
        };
        qrInfo.Children.Add(_qrUrlText);
        _qrPinText = new TextBlock
        {
            FontSize = 12,
            FontWeight = FontWeights.SemiBold,
            Foreground = new SolidColorBrush(WpfColor.FromRgb(0x14, 0x1E, 0x33)),
            Margin = new Thickness(0, 3, 0, 8)
        };
        qrInfo.Children.Add(_qrPinText);

        var qrBtnRow = new WrapPanel();
        var copyUrlBtn = CreateSecondaryButton("复制链接", (_, _) => CopyWebDropUrl());
        copyUrlBtn.Padding = new Thickness(9, 4, 9, 4);
        copyUrlBtn.Margin = new Thickness(0, 0, 6, 4);
        var addShareBtn = CreatePrimaryButton("共享给手机", (_, _) => PickAndShareToPhone());
        addShareBtn.Padding = new Thickness(10, 4, 10, 4);
        addShareBtn.Margin = new Thickness(0, 0, 0, 4);
        qrBtnRow.Children.Add(copyUrlBtn);
        qrBtnRow.Children.Add(addShareBtn);
        qrInfo.Children.Add(qrBtnRow);
        qrBody.Children.Add(qrInfo);
        qrOuter.Children.Add(qrBody);

        _webSharedPanel = new StackPanel { Margin = new Thickness(0, 8, 0, 0) };
        qrOuter.Children.Add(_webSharedPanel);

        qrCard.Child = qrOuter;
        Grid.SetRow(qrCard, 0);
        leftStack.Children.Add(qrCard);

        // Online Devices & Trust Whitelist Card
        var devCard = CreateCard(new Thickness(0));
        var devGrid = new Grid();
        devGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        devGrid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        var devHead = new DockPanel { Margin = new Thickness(0, 0, 0, 8) };
        var scanBtn = CreateSecondaryButton("刷新扫描", (_, _) => { _discovery.TriggerImmediateScan(); RefreshNetworkBanner(); RefreshQrCard(); });
        DockPanel.SetDock(scanBtn, Dock.Right);
        devHead.Children.Add(scanBtn);
        devHead.Children.Add(new TextBlock
        {
            Text = "局域网在线设备（5684 星河互联）",
            FontSize = 13,
            FontWeight = FontWeights.SemiBold,
            VerticalAlignment = VerticalAlignment.Center
        });
        Grid.SetRow(devHead, 0);
        devGrid.Children.Add(devHead);

        _peerListPanel = new StackPanel();
        var devScroll = new ScrollViewer { Content = _peerListPanel, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
        Grid.SetRow(devScroll, 1);
        devGrid.Children.Add(devScroll);
        devCard.Child = devGrid;
        Grid.SetRow(devCard, 1);
        leftStack.Children.Add(devCard);

        Grid.SetColumn(leftStack, 0);
        mid.Children.Add(leftStack);

        // Right Column: Drop Zone + Clipboard + Image Preview + History
        var rightStack = new Grid();
        rightStack.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        rightStack.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        rightStack.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });

        // Drop & Action Card
        var actionCard = CreateCard(new Thickness(0, 0, 0, 10));
        var actionStack = new StackPanel();
        var dropHint = new Border
        {
            Background = new SolidColorBrush(WpfColor.FromRgb(0xF7, 0xFA, 0xFF)),
            BorderBrush = new SolidColorBrush(WpfColor.FromRgb(0xB8, 0xD2, 0xFF)),
            BorderThickness = new Thickness(1.5),
            CornerRadius = new CornerRadius(10),
            Padding = new Thickness(14),
            Margin = new Thickness(0, 0, 0, 10),
            Child = new TextBlock
            {
                Text = "将文件或文件夹拖放到此窗口即可极速发送\n勾选左侧 PC 对端走 5684 多通道直传；未勾选时自动加入手机扫码下载列表",
                TextAlignment = TextAlignment.Center,
                FontSize = 12,
                Foreground = new SolidColorBrush(WpfColor.FromRgb(0x3B, 0x4E, 0x70))
            }
        };
        actionStack.Children.Add(dropHint);

        var btnRow = new WrapPanel { Margin = new Thickness(0, 0, 0, 8) };
        var pickBtn = CreatePrimaryButton("选择文件发送", (_, _) => PickAndSendFiles());
        var clipBtn = CreateSecondaryButton("⚡ 发送剪贴板", (_, _) => SendClipboardNow());
        var folderBtn = CreateSecondaryButton("打开接收目录", (_, _) => OpenReceiveFolder());
        pickBtn.Margin = new Thickness(0, 0, 8, 6);
        clipBtn.Margin = new Thickness(0, 0, 8, 6);
        folderBtn.Margin = new Thickness(0, 0, 0, 6);
        btnRow.Children.Add(pickBtn);
        btnRow.Children.Add(clipBtn);
        btnRow.Children.Add(folderBtn);
        actionStack.Children.Add(btnRow);

        var optRow = new StackPanel { Orientation = WpfOrientation.Horizontal };
        optRow.Children.Add(new TextBlock { Text = "并发通道：", VerticalAlignment = VerticalAlignment.Center, FontSize = 12 });
        _channelsBox = new System.Windows.Controls.ComboBox { Width = 76, Margin = new Thickness(4, 0, 14, 0) };
        foreach (int ch in new[] { 1, 2, 4, 8 }) _channelsBox.Items.Add($"{ch} 通道");
        _channelsBox.SelectedIndex = _store.Config.MaxParallelChannels switch { 1 => 0, 2 => 1, 8 => 3, _ => 2 };
        _channelsBox.SelectionChanged += (_, _) =>
        {
            int[] map = [1, 2, 4, 8];
            if (_channelsBox.SelectedIndex >= 0)
            {
                _store.Config.MaxParallelChannels = map[_channelsBox.SelectedIndex];
                _store.Save();
            }
        };
        optRow.Children.Add(_channelsBox);

        var trustAutoChk = new System.Windows.Controls.CheckBox
        {
            Content = "信任设备免确认（拦截 .exe/.ps1）",
            IsChecked = _store.Config.AllowTrustedAutoAccept,
            VerticalAlignment = VerticalAlignment.Center,
            FontSize = 12
        };
        trustAutoChk.Checked += (_, _) => { _store.Config.AllowTrustedAutoAccept = true; _store.Save(); };
        trustAutoChk.Unchecked += (_, _) => { _store.Config.AllowTrustedAutoAccept = false; _store.Save(); };
        optRow.Children.Add(trustAutoChk);
        actionStack.Children.Add(optRow);
        actionCard.Child = actionStack;
        Grid.SetRow(actionCard, 0);
        rightStack.Children.Add(actionCard);

        // Received Image Quick Preview Card (collapsed until image received)
        _previewCard = CreateCard(new Thickness(0, 0, 0, 10));
        _previewCard.Visibility = Visibility.Collapsed;
        var prevDock = new DockPanel();
        var copyImgBtn = CreateSecondaryButton("复制图片", (_, _) => CopyLastImageToClipboard());
        DockPanel.SetDock(copyImgBtn, Dock.Right);
        prevDock.Children.Add(copyImgBtn);
        _previewImage = new System.Windows.Controls.Image { Width = 54, Height = 54, Margin = new Thickness(0, 0, 10, 0), Stretch = Stretch.UniformToFill };
        DockPanel.SetDock(_previewImage, Dock.Left);
        prevDock.Children.Add(_previewImage);
        _previewLabel = new TextBlock { VerticalAlignment = VerticalAlignment.Center, FontSize = 12, TextWrapping = TextWrapping.Wrap };
        prevDock.Children.Add(_previewLabel);
        _previewCard.Child = prevDock;
        Grid.SetRow(_previewCard, 1);
        rightStack.Children.Add(_previewCard);

        // History Card
        var histCard = CreateCard(new Thickness(0));
        var histGrid = new Grid();
        histGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        histGrid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        histGrid.Children.Add(new TextBlock { Text = "最近传输记录", FontSize = 13, FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 0, 0, 6) });
        _historyPanel = new StackPanel();
        var histScroll = new ScrollViewer { Content = _historyPanel, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
        Grid.SetRow(histScroll, 1);
        histGrid.Children.Add(histScroll);
        histCard.Child = histGrid;
        Grid.SetRow(histCard, 2);
        rightStack.Children.Add(histCard);

        Grid.SetColumn(rightStack, 2);
        mid.Children.Add(rightStack);
        Grid.SetRow(mid, 1);
        root.Children.Add(mid);

        // Bottom Progress Footer
        var footCard = CreateCard(new Thickness(0, 12, 0, 0));
        var footStack = new StackPanel();
        _statusText = new TextBlock { Text = "就绪 · 正在监听局域网 5684（多通道 + 手机扫码快传）", FontSize = 12, Foreground = new SolidColorBrush(WpfColor.FromRgb(0x2D, 0x3A, 0x52)) };
        _progressBar = new System.Windows.Controls.ProgressBar { Height = 6, Margin = new Thickness(0, 6, 0, 0), Minimum = 0, Maximum = 100, Value = 0 };
        footStack.Children.Add(_statusText);
        footStack.Children.Add(_progressBar);
        footCard.Child = footStack;
        Grid.SetRow(footCard, 2);
        root.Children.Add(footCard);

        Content = root;
        RefreshPeers([]);
    }

    private static Border CreateCard(Thickness margin) => new()
    {
        Background = WpfBrushes.White,
        CornerRadius = new CornerRadius(12),
        Padding = new Thickness(14),
        Margin = margin,
        BorderBrush = new SolidColorBrush(WpfColor.FromRgb(0xE3, 0xE8, 0xF2)),
        BorderThickness = new Thickness(1)
    };

    private static System.Windows.Controls.Button CreatePrimaryButton(string text, RoutedEventHandler onClick)
    {
        var b = new System.Windows.Controls.Button
        {
            Content = text,
            Padding = new Thickness(14, 6, 14, 6),
            Background = new SolidColorBrush(WpfColor.FromRgb(0x0A, 0x59, 0xF7)),
            Foreground = WpfBrushes.White,
            BorderThickness = new Thickness(0),
            FontSize = 12,
            Cursor = System.Windows.Input.Cursors.Hand
        };
        b.Click += onClick;
        return b;
    }

    private static System.Windows.Controls.Button CreateSecondaryButton(string text, RoutedEventHandler onClick)
    {
        var b = new System.Windows.Controls.Button
        {
            Content = text,
            Padding = new Thickness(11, 5, 11, 5),
            Background = new SolidColorBrush(WpfColor.FromRgb(0xEE, 0xF2, 0xFA)),
            Foreground = new SolidColorBrush(WpfColor.FromRgb(0x1E, 0x2A, 0x42)),
            BorderThickness = new Thickness(0),
            FontSize = 12,
            Cursor = System.Windows.Input.Cursors.Hand
        };
        b.Click += onClick;
        return b;
    }

    private void StartServices()
    {
        try
        {
            _discovery.Start();
            _engine.Start();
        }
        catch (Exception ex)
        {
            _statusText.Text = $"启动监听失败（请检查 5684 端口占用或防火墙）: {ex.Message}";
        }
    }

    private void RefreshNetworkBanner()
    {
        var subs = NetworkFilter.GetActivePhysicalSubnets();
        string ipText = subs.Count > 0
            ? string.Join(" · ", subs.Select(s => $"{s.AdapterName}: {s.LocalIp}"))
            : "未检测到物理局域网 IP";
        _netBanner.Text = $"本机名: {_store.Config.DeviceName}  |  物理子网: {ipText}  |  接收目录: {_store.Config.ReceiveDirectory}";
    }

    private void RefreshQrCard()
    {
        try
        {
            string qrUrl = _webDrop.GetQrUrl();
            string baseUrl = _webDrop.GetBaseUrl();
            _qrUrlText.Text = baseUrl;
            _qrPinText.Text = $"6 位口令: {_webDrop.Pin}";
            _qrImage.Source = RenderQrBitmap(qrUrl, 4);
        }
        catch (Exception ex)
        {
            _qrUrlText.Text = $"二维码生成失败: {ex.Message}";
        }
    }

    private static BitmapSource RenderQrBitmap(string content, int quietModules)
    {
        bool[,] matrix = QrCodeGenerator.Encode(content);
        int n = matrix.GetLength(0);
        int total = n + quietModules * 2;
        int stride = total * 4;
        byte[] pixels = new byte[total * stride];
        Array.Fill(pixels, (byte)0xFF); // pure white background (BGRA)

        for (int y = 0; y < n; y++)
        {
            for (int x = 0; x < n; x++)
            {
                if (!matrix[y, x]) continue;
                int off = ((y + quietModules) * total + (x + quietModules)) * 4;
                pixels[off + 0] = 0x33; // B (#141E33 deep ink)
                pixels[off + 1] = 0x1E; // G
                pixels[off + 2] = 0x14; // R
                pixels[off + 3] = 0xFF; // A
            }
        }

        var bmp = BitmapSource.Create(total, total, 96, 96, PixelFormats.Bgra32, null, pixels, stride);
        bmp.Freeze();
        return bmp;
    }

    private void RefreshWebSharedPanel()
    {
        _webSharedPanel.Children.Clear();
        var list = _webDrop.GetSharedFiles();
        if (list.Count == 0) return;

        var head = new DockPanel { Margin = new Thickness(0, 0, 0, 4) };
        var clrBtn = CreateSecondaryButton("清空", (_, _) => _webDrop.ClearSharedFiles());
        clrBtn.Padding = new Thickness(7, 1, 7, 1);
        clrBtn.FontSize = 11;
        DockPanel.SetDock(clrBtn, Dock.Right);
        head.Children.Add(clrBtn);
        head.Children.Add(new TextBlock
        {
            Text = $"当前共享给手机 ({list.Count} 个文件，手机点刷新即可下载):",
            FontSize = 11.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = new SolidColorBrush(WpfColor.FromRgb(0x0A, 0x59, 0xF7)),
            VerticalAlignment = VerticalAlignment.Center
        });
        _webSharedPanel.Children.Add(head);

        foreach (var f in list.Take(4))
        {
            var row = new DockPanel { Margin = new Thickness(0, 1, 0, 1) };
            var rm = CreateSecondaryButton("移除", (_, _) => _webDrop.RemoveSharedFile(f.Id));
            rm.Padding = new Thickness(6, 1, 6, 1);
            rm.FontSize = 10.5;
            DockPanel.SetDock(rm, Dock.Right);
            row.Children.Add(rm);
            row.Children.Add(new TextBlock
            {
                Text = $"• {f.Name} ({f.Size / (1024.0 * 1024.0):F2} MB)",
                FontSize = 11,
                Foreground = new SolidColorBrush(WpfColor.FromRgb(0x33, 0x41, 0x55)),
                VerticalAlignment = VerticalAlignment.Center,
                TextTrimming = TextTrimming.CharacterEllipsis
            });
            _webSharedPanel.Children.Add(row);
        }
        if (list.Count > 4)
        {
            _webSharedPanel.Children.Add(new TextBlock
            {
                Text = $"  ... 另有 {list.Count - 4} 个文件",
                FontSize = 11,
                Foreground = new SolidColorBrush(WpfColor.FromRgb(0x64, 0x74, 0x8B))
            });
        }
    }

    private void CopyWebDropUrl()
    {
        try
        {
            string url = _webDrop.GetQrUrl();
            System.Windows.Clipboard.SetText(url);
            _statusText.Text = $"已复制扫码快传免密链接: {url}";
        }
        catch { }
    }

    private void PickAndShareToPhone()
    {
        var dlg = new Microsoft.Win32.OpenFileDialog { Multiselect = true, Title = "选择要共享给手机下载的文件" };
        if (dlg.ShowDialog() == true && dlg.FileNames.Length > 0)
        {
            int added = _webDrop.AddSharedPaths(dlg.FileNames);
            _statusText.Text = $"已添加 {added} 个文件到手机扫码快传列表，手机端点击「刷新列表」即可满速下载";
        }
    }

    private void RefreshPeers(IReadOnlyList<DiscoveredPeer> peers)
    {
        _peers.Clear();
        _peerListPanel.Children.Clear();
        if (peers.Count == 0)
        {
            _peerListPanel.Children.Add(new TextBlock
            {
                Text = "暂未发现 5684 对端设备。\n• 与另一台电脑互传：双方均打开 HwShareX。\n• 与手机/平板互传：直接扫上方二维码即可满速双向传文件。",
                FontSize = 11.5,
                Foreground = new SolidColorBrush(WpfColor.FromRgb(0x7A, 0x86, 0x9F)),
                TextWrapping = TextWrapping.Wrap,
                Margin = new Thickness(4, 10, 4, 0)
            });
            return;
        }

        foreach (var p in peers)
        {
            _peers.Add(p);
            bool selected = _store.Config.SelectedPeerUdids.Contains(p.Udid, StringComparer.OrdinalIgnoreCase);
            bool trusted = _store.IsTrusted(p.Udid);

            var card = new Border
            {
                Background = selected
                    ? new SolidColorBrush(WpfColor.FromRgb(0xEE, 0xF4, 0xFF))
                    : new SolidColorBrush(WpfColor.FromRgb(0xF8, 0xFA, 0xFD)),
                BorderBrush = selected
                    ? new SolidColorBrush(WpfColor.FromRgb(0x0A, 0x59, 0xF7))
                    : new SolidColorBrush(WpfColor.FromRgb(0xE3, 0xE8, 0xF2)),
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(8),
                Padding = new Thickness(10, 8, 10, 8),
                Margin = new Thickness(0, 0, 0, 8)
            };

            var dock = new DockPanel();
            var trustBtn = CreateSecondaryButton(trusted ? "★ 已信任" : "☆ 设为信任", (_, _) =>
            {
                _store.SetTrusted(p.Udid, p.Name, p.DeviceKind, !trusted);
                RefreshPeers(_discovery.GetOnlinePeers());
            });
            trustBtn.Margin = new Thickness(6, 0, 0, 0);
            DockPanel.SetDock(trustBtn, Dock.Right);
            dock.Children.Add(trustBtn);

            var chk = new System.Windows.Controls.CheckBox
            {
                IsChecked = selected,
                VerticalAlignment = VerticalAlignment.Center,
                Margin = new Thickness(0, 0, 8, 0)
            };
            chk.Checked += (_, _) => TogglePeerSelect(p.Udid, true);
            chk.Unchecked += (_, _) => TogglePeerSelect(p.Udid, false);
            DockPanel.SetDock(chk, Dock.Left);
            dock.Children.Add(chk);

            var info = new StackPanel();
            info.Children.Add(new TextBlock { Text = $"{p.Name} ({p.DeviceKind})", FontWeight = FontWeights.SemiBold, FontSize = 13 });
            info.Children.Add(new TextBlock
            {
                Text = p.SupportsMultiChannel
                    ? $"{p.Host}:{p.Port} · HwShareX {p.MaxChannels} 通道并发"
                    : $"{p.Host}:{p.Port} · 局域网发现（手机互传请扫上方二维码）",
                FontSize = 11,
                Foreground = new SolidColorBrush(WpfColor.FromRgb(0x64, 0x74, 0x8B))
            });
            dock.Children.Add(info);
            card.Child = dock;
            _peerListPanel.Children.Add(card);
        }

        if (_queuedSendPaths.Count > 0 && _peers.Count == 1 && _peers[0].SupportsMultiChannel)
        {
            var pathsCopy = _queuedSendPaths.ToList();
            _queuedSendPaths.Clear();
            _ = SendToPeerAsync(_peers[0], pathsCopy);
        }
    }

    private void TogglePeerSelect(string udid, bool isSelected)
    {
        _store.Config.SelectedPeerUdids.RemoveAll(x => x.Equals(udid, StringComparison.OrdinalIgnoreCase));
        if (isSelected) _store.Config.SelectedPeerUdids.Add(udid);
        _store.Save();
        RefreshPeers(_discovery.GetOnlinePeers());
    }

    private List<DiscoveredPeer> ResolveTargetPeers()
    {
        var online = _discovery.GetOnlinePeers().Where(p => p.SupportsMultiChannel).ToList();
        var selected = online.Where(p => _store.Config.SelectedPeerUdids.Contains(p.Udid, StringComparer.OrdinalIgnoreCase)).ToList();
        if (selected.Count > 0) return selected;
        if (online.Count == 1) return [online[0]];
        return [];
    }

    private void PickAndSendFiles()
    {
        var dlg = new Microsoft.Win32.OpenFileDialog { Multiselect = true, Title = "选择要极速发送的文件" };
        if (dlg.ShowDialog() == true && dlg.FileNames.Length > 0)
        {
            _ = SendFilesToSelectedAsync(dlg.FileNames);
        }
    }

    private void OnWindowDrop(object sender, System.Windows.DragEventArgs e)
    {
        if (e.Data.GetData(System.Windows.DataFormats.FileDrop) is string[] files && files.Length > 0)
        {
            _ = SendFilesToSelectedAsync(files);
        }
    }

    private void SendClipboardNow()
    {
        try
        {
            string clipDir = Path.Combine(_store.DataDir, "clipboard-out");
            Directory.CreateDirectory(clipDir);
            if (System.Windows.Clipboard.ContainsFileDropList())
            {
                var list = System.Windows.Clipboard.GetFileDropList().Cast<string>().ToList();
                if (list.Count > 0) { _ = SendFilesToSelectedAsync(list); return; }
            }
            if (System.Windows.Clipboard.ContainsImage())
            {
                var img = System.Windows.Clipboard.GetImage();
                if (img != null)
                {
                    string png = Path.Combine(clipDir, $"Clipboard_{DateTime.Now:yyyyMMdd_HHmmss}.png");
                    var enc = new PngBitmapEncoder();
                    enc.Frames.Add(BitmapFrame.Create(img));
                    using (var fs = File.Create(png)) enc.Save(fs);
                    _ = SendFilesToSelectedAsync([png]);
                    return;
                }
            }
            if (System.Windows.Clipboard.ContainsText())
            {
                string txt = System.Windows.Clipboard.GetText();
                if (!string.IsNullOrEmpty(txt))
                {
                    string f = Path.Combine(clipDir, $"Clipboard_{DateTime.Now:yyyyMMdd_HHmmss}.txt");
                    File.WriteAllText(f, txt, System.Text.Encoding.UTF8);
                    _ = SendFilesToSelectedAsync([f]);
                    return;
                }
            }
            _statusText.Text = "剪贴板为空（无截图、文本或文件）";
        }
        catch (Exception ex)
        {
            _statusText.Text = $"读取剪贴板失败: {ex.Message}";
        }
    }

    private async Task SendFilesToSelectedAsync(IReadOnlyList<string> paths)
    {
        var targets = ResolveTargetPeers();
        if (targets.Count == 0)
        {
            // Smart fallback: share to Phone QR Drop portal so user can download on Mate 80 Pro Max immediately!
            int added = _webDrop.AddSharedPaths(paths);
            _statusText.Text = $"未检测到 HwShareX 电脑对端，已将 {added} 个文件加入「📱 手机扫码快传」列表，手机扫码刷新即可满速下载";
            return;
        }
        foreach (var peer in targets)
        {
            await SendToPeerAsync(peer, paths);
        }
    }

    private async Task SendToPeerAsync(DiscoveredPeer peer, IReadOnlyList<string> paths)
    {
        try
        {
            _statusText.Text = $"正在连接 {peer.Name} ({peer.Host}:{peer.Port})...";
            _progressBar.Value = 5;
            await _engine.SendPathsAsync(peer.Host, peer.Port, peer.Name, peer.Udid, paths);
        }
        catch (Exception ex)
        {
            _statusText.Text = $"发送到 {peer.Name} 失败: {ex.Message}";
            _progressBar.Value = 0;
        }
        RefreshHistoryPanel();
    }

    private Task<bool> ConfirmIncomingOnUiAsync(IncomingOffer offer, CancellationToken ct)
    {
        var tcs = new TaskCompletionSource<bool>();
        Dispatcher.Invoke(() =>
        {
            double mb = offer.TotalBytes / (1024.0 * 1024.0);
            var msg = $"设备 {offer.PeerName} ({offer.PeerIp}) 请求发送 {offer.Files.Count} 个文件（共 {mb:F2} MB）。\n" +
                      $"说明: {offer.AutoAcceptRejectReason}\n\n" +
                      "点击「是」接收文件，点击「否」拒绝。";
            var r = System.Windows.MessageBox.Show(msg, "HwShareX 接收确认", MessageBoxButton.YesNo, MessageBoxImage.Question);
            tcs.TrySetResult(r == MessageBoxResult.Yes);
        });
        return tcs.Task;
    }

    private void OnProgress(TransferProgress prog)
    {
        double pct = prog.TotalBytes > 0 ? Math.Min(100.0, prog.TransferredBytes * 100.0 / prog.TotalBytes) : (prog.Completed ? 100.0 : 0);
        _progressBar.Value = pct;
        _statusText.Text = $"{(prog.Direction == "send" ? "发送" : "接收")} · {prog.PeerName} · {prog.StatusMessage} ({pct:F0}%)";

        if (prog.Completed)
        {
            RefreshHistoryPanel();
            if (prog.Direction == "recv" && prog.Success && prog.SavedFiles.Count > 0)
            {
                var img = prog.SavedFiles.FirstOrDefault(f =>
                    Path.GetExtension(f).ToLowerInvariant() is ".png" or ".jpg" or ".jpeg" or ".bmp" or ".webp");
                if (img != null && File.Exists(img)) ShowImagePreview(img, prog.PeerName);
            }
        }
    }

    private void ShowImagePreview(string path, string peerName)
    {
        try
        {
            var bmp = new BitmapImage();
            bmp.BeginInit();
            bmp.CacheOption = BitmapCacheOption.OnLoad;
            bmp.DecodePixelWidth = 128;
            bmp.UriSource = new Uri(path);
            bmp.EndInit();
            _previewImage.Source = bmp;
            _previewLabel.Text = $"刚收到来自 {peerName} 的图片:\n{Path.GetFileName(path)}";
            _lastImagePath = path;
            _previewCard.Visibility = Visibility.Visible;
        }
        catch { }
    }

    private void CopyLastImageToClipboard()
    {
        if (string.IsNullOrEmpty(_lastImagePath) || !File.Exists(_lastImagePath)) return;
        try
        {
            var bmp = new BitmapImage(new Uri(_lastImagePath));
            System.Windows.Clipboard.SetImage(bmp);
            _statusText.Text = $"已将 {Path.GetFileName(_lastImagePath)} 复制到剪贴板";
        }
        catch { }
    }

    private void RefreshHistoryPanel()
    {
        _historyPanel.Children.Clear();
        foreach (var h in _store.History.Take(12))
        {
            var row = new DockPanel { Margin = new Thickness(0, 0, 0, 6) };
            var openBtn = CreateSecondaryButton("打开", (_, _) =>
            {
                if (File.Exists(h.SavedPath))
                    Process.Start("explorer.exe", $"/select,\"{h.SavedPath}\"");
                else
                    OpenReceiveFolder();
            });
            openBtn.Padding = new Thickness(8, 2, 8, 2);
            DockPanel.SetDock(openBtn, Dock.Right);
            row.Children.Add(openBtn);

            row.Children.Add(new TextBlock
            {
                Text = $"[{h.Time:HH:mm}] {(h.Direction == "send" ? "发→" : "收←")} {h.PeerName}: {h.Summary}",
                FontSize = 11.5,
                VerticalAlignment = VerticalAlignment.Center,
                TextTrimming = TextTrimming.CharacterEllipsis
            });
            _historyPanel.Children.Add(row);
        }
        if (_store.History.Count == 0)
        {
            _historyPanel.Children.Add(new TextBlock
            {
                Text = "暂无传输记录",
                FontSize = 12,
                Foreground = new SolidColorBrush(WpfColor.FromRgb(0x94, 0xA3, 0xB8))
            });
        }
    }

    private void OpenReceiveFolder()
    {
        Directory.CreateDirectory(_store.Config.ReceiveDirectory);
        Process.Start("explorer.exe", _store.Config.ReceiveDirectory);
    }

    public void BringToFront() => ShowAndActivate();

    public void EnqueueExternalSendPaths(IReadOnlyList<string> paths)
    {
        if (paths.Count > 0)
        {
            _queuedSendPaths.Clear();
            _queuedSendPaths.AddRange(paths);
            _webDrop.AddSharedPaths(paths);
            _statusText.Text = $"已从右键菜单载入 {_queuedSendPaths.Count} 项文件：可点左侧设备直传，或手机扫码直接下载";
        }
        ShowAndActivate();
    }

    private void ShowAndActivate()
    {
        Show();
        WindowState = WindowState.Normal;
        Activate();
    }

    private void ExitCompletely()
    {
        _reallyExit = true;
        _tray.Visible = false;
        _tray.Dispose();
        _discovery.Dispose();
        _engine.Dispose();
        System.Windows.Application.Current.Shutdown();
    }
}
