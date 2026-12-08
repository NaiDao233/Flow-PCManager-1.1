using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Windows.Forms;
using Microsoft.Win32;

[assembly: System.Reflection.AssemblyTitle("HwPcMod PopupGuard Records")]
[assembly: System.Reflection.AssemblyVersion("2.0.0.0")]
[assembly: System.Reflection.AssemblyFileVersion("2.0.0.0")]

internal static class Program
{
    [STAThread]
    private static void Main()
    {
        Application.SetUnhandledExceptionMode(UnhandledExceptionMode.CatchException);
        Application.ThreadException += delegate(object s, ThreadExceptionEventArgs e)
        {
            LogUi("ui-error: " + (e.Exception != null ? e.Exception.Message : "unknown"));
        };
        try
        {
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            // Pass the form to Application.Run so closing it cleanly exits the process (no zombie leak)
            Application.Run(new RecordsForm());
        }
        catch (Exception ex)
        {
            LogUi("fatal: " + ex);
        }
    }

    private static void LogUi(string msg)
    {
        try
        {
            string dir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), @"HwPcMod\popupguard");
            Directory.CreateDirectory(dir);
            File.AppendAllText(Path.Combine(dir, "records-ui.log"), DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss") + " " + msg + Environment.NewLine, new UTF8Encoding(false));
        }
        catch { }
    }
}

internal sealed class BlockEntry
{
    public string Proc;
    public string Cls;
    public string Title;
    public string Reason;
    public string Last;
    public int Count;
}

internal sealed class RecordsForm : Form
{
    private const string KeyPath = @"Software\Huawei\PCManager\PCOptimization";
    private static readonly string Dir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), @"HwPcMod\popupguard");
    private static readonly string BlockPath = Path.Combine(Dir, "blocked.log");
    private static readonly string RulesPath = Path.Combine(Dir, "rules.txt");

    private readonly ListView _list;
    private readonly Label _summary;
    private readonly RadioButton _rbNormal;
    private readonly RadioButton _rbPower;
    private readonly RadioButton _rbOff;
    private readonly List<BlockEntry> _entries = new List<BlockEntry>();
    private bool _loadingMode;

    public RecordsForm()
    {
        Text = "HwPcMod 弹窗拦截记录与规则";
        StartPosition = FormStartPosition.CenterScreen;
        ClientSize = new Size(980, 560);
        MinimumSize = new Size(820, 460);
        Font = new Font("Microsoft YaHei UI", 9f);

        var topPanel = new Panel { Dock = DockStyle.Top, Height = 84 };
        Controls.Add(topPanel);

        var gb = new GroupBox { Text = "拦截挡位（与华为电脑管家同步）", Location = new Point(12, 8), Size = new Size(360, 66) };
        _rbNormal = new RadioButton { Text = "普通模式", Location = new Point(12, 26), AutoSize = true };
        _rbPower = new RadioButton { Text = "强力模式", Location = new Point(110, 26), AutoSize = true };
        _rbOff = new RadioButton { Text = "关闭拦截", Location = new Point(208, 26), AutoSize = true };
        gb.Controls.Add(_rbNormal);
        gb.Controls.Add(_rbPower);
        gb.Controls.Add(_rbOff);
        topPanel.Controls.Add(gb);

        _summary = new Label { Location = new Point(390, 20), Size = new Size(570, 48), Text = "" };
        topPanel.Controls.Add(_summary);

        _list = new ListView
        {
            View = View.Details,
            FullRowSelect = true,
            GridLines = false,
            Dock = DockStyle.Fill
        };
        _list.Columns.Add("弹窗来源", 170);
        _list.Columns.Add("窗口类", 200);
        _list.Columns.Add("标题", 260);
        _list.Columns.Add("次数", 60);
        _list.Columns.Add("最近时间", 150);
        _list.Columns.Add("原因", 180);
        Controls.Add(_list);

        var bottomPanel = new Panel { Dock = DockStyle.Bottom, Height = 54 };
        Controls.Add(bottomPanel);

        var btnRefresh = new Button { Text = "刷新", Location = new Point(12, 12), Size = new Size(80, 30) };
        var btnAllow = new Button { Text = "允许选中程序", Location = new Point(100, 12), Size = new Size(120, 30) };
        var btnBlock = new Button { Text = "拦截选中程序", Location = new Point(228, 12), Size = new Size(120, 30) };
        var btnClear = new Button { Text = "清空记录/统计", Location = new Point(356, 12), Size = new Size(120, 30) };
        var btnOpenRules = new Button { Text = "打开规则文件", Location = new Point(484, 12), Size = new Size(110, 30) };
        var btnClose = new Button { Text = "关闭", Location = new Point(870, 12), Size = new Size(90, 30), Anchor = AnchorStyles.Top | AnchorStyles.Right };

        bottomPanel.Controls.AddRange(new Control[] { btnRefresh, btnAllow, btnBlock, btnClear, btnOpenRules, btnClose });

        btnRefresh.Click += delegate { LoadMode(); LoadEntries(); };
        btnAllow.Click += delegate { AddRule("allowlist"); };
        btnBlock.Click += delegate { AddRule("blacklist"); };
        btnClear.Click += delegate { ClearRecords(); };
        btnOpenRules.Click += delegate
        {
            try
            {
                Directory.CreateDirectory(Dir);
                Process.Start("notepad.exe", RulesPath);
            }
            catch (Exception ex) { MessageBox.Show(ex.Message, Text); }
        };
        btnClose.Click += delegate { Close(); };

        _rbNormal.CheckedChanged += delegate { if (!_loadingMode && _rbNormal.Checked) WriteMode(1); };
        _rbPower.CheckedChanged += delegate { if (!_loadingMode && _rbPower.Checked) WriteMode(2); };
        _rbOff.CheckedChanged += delegate { if (!_loadingMode && _rbOff.Checked) WriteMode(0); };

        LoadMode();
        LoadEntries();
    }

    private void LoadMode()
    {
        _loadingMode = true;
        try
        {
            int m = ReadMode();
            _rbNormal.Checked = (m == 1);
            _rbPower.Checked = (m == 2);
            _rbOff.Checked = (m == 0);
        }
        finally { _loadingMode = false; }
    }

    private static int ReadMode()
    {
        try
        {
            using (RegistryKey k = Registry.CurrentUser.OpenSubKey(KeyPath, false))
            {
                if (k == null) return 1;
                object power = k.GetValue("PowerfulModeStatus");
                if (power != null && Convert.ToInt32(power) == 1) return 2;
                object normal = k.GetValue("PopUpBlockingStatus");
                return (normal != null && Convert.ToInt32(normal) == 1) ? 1 : 0;
            }
        }
        catch { return 1; }
    }

    private static void WriteMode(int mode)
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

    private static int ReadBlockedTimes()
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

    private static void ResetBlockedTimes()
    {
        try
        {
            using (RegistryKey k = Registry.CurrentUser.CreateSubKey(KeyPath))
            {
                if (k == null) return;
                k.SetValue("BlockedTimes", 0, RegistryValueKind.DWord);
                try { k.DeleteValue("LastBlockedTime", false); } catch { }
            }
        }
        catch { }
    }

    private static string[] ReadLinesShared(string path)
    {
        var list = new List<string>();
        if (!File.Exists(path)) return list.ToArray();
        using (var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
        using (var sr = new StreamReader(fs, Encoding.UTF8, true))
        {
            string line;
            while ((line = sr.ReadLine()) != null) list.Add(line);
        }
        return list.ToArray();
    }

    private void LoadEntries()
    {
        _entries.Clear();
        _list.Items.Clear();
        var map = new Dictionary<string, BlockEntry>(StringComparer.OrdinalIgnoreCase);
        string[] lines = new string[0];
        try { lines = ReadLinesShared(BlockPath); } catch { }

        var rx = new Regex(@"^(?<time>\S+ \S+) mode=(?<mode>\d+) pid=\d+ proc=(?<proc>.*?) class=(?<cls>.*?) title=(?<title>.*?) rect=(?<rect>[-\d,]+) reason=(?<reason>.*)$", RegexOptions.Compiled);
        for (int i = 0; i < lines.Length; i++)
        {
            Match m = rx.Match(lines[i]);
            if (!m.Success) continue;
            string proc = m.Groups["proc"].Value.Trim();
            string cls = m.Groups["cls"].Value.Trim();
            string title = m.Groups["title"].Value.Trim();
            string reason = m.Groups["reason"].Value.Trim();
            string key = proc + "|" + cls + "|" + title;
            BlockEntry entry;
            if (!map.TryGetValue(key, out entry))
            {
                entry = new BlockEntry { Proc = proc, Cls = cls, Title = title, Reason = reason };
                map[key] = entry;
            }
            entry.Count++;
            entry.Last = m.Groups["time"].Value;
            entry.Reason = reason;
        }

        _entries.AddRange(map.Values);
        _entries.Sort(delegate(BlockEntry a, BlockEntry b) { return string.Compare(b.Last, a.Last, StringComparison.Ordinal); });
        foreach (BlockEntry e in _entries)
        {
            var item = new ListViewItem(e.Proc);
            item.SubItems.Add(e.Cls);
            item.SubItems.Add(e.Title);
            item.SubItems.Add(e.Count.ToString());
            item.SubItems.Add(e.Last);
            item.SubItems.Add(e.Reason);
            item.Tag = e;
            _list.Items.Add(item);
        }
        _summary.Text = "累计拦截 " + ReadBlockedTimes() + " 次；当前记录 " + _entries.Count + " 类。\r\n华为电脑管家 / 多屏协同 / 控制中心与系统组件已内置永久白名单。";
    }

    private void AddRule(string section)
    {
        if (_list.SelectedItems.Count == 0)
        {
            MessageBox.Show("请先选中一条记录。", Text);
            return;
        }
        var entry = _list.SelectedItems[0].Tag as BlockEntry;
        if (entry == null) return;

        string rule = (section == "allowlist")
            ? (entry.Proc + "|*|*")
            : (entry.Proc + "|" + (string.IsNullOrEmpty(entry.Cls) ? "*" : entry.Cls) + "|*");
        try
        {
            Directory.CreateDirectory(Dir);
            var lines = new List<string>(ReadLinesShared(RulesPath));
            for (int i = 0; i < lines.Count; i++)
            {
                if (string.Equals(lines[i].Trim(), rule, StringComparison.OrdinalIgnoreCase))
                {
                    MessageBox.Show("规则已存在：\r\n" + rule, Text, MessageBoxButtons.OK, MessageBoxIcon.Information);
                    return;
                }
            }
            string header = "[" + section + "]";
            int secIdx = -1;
            for (int i = 0; i < lines.Count; i++)
            {
                if (string.Equals(lines[i].Trim(), header, StringComparison.OrdinalIgnoreCase)) { secIdx = i; break; }
            }
            if (secIdx >= 0)
            {
                // Insert immediately under the matching [section] header (never accidentally under [keywords]!)
                lines.Insert(secIdx + 1, rule);
            }
            else
            {
                lines.Add(header);
                lines.Add(rule);
            }
            File.WriteAllLines(RulesPath, lines.ToArray(), new UTF8Encoding(false));
            MessageBox.Show("已写入" + (section == "allowlist" ? "允许" : "拦截") + "规则（约 3 秒内自动生效）：\r\n" + rule, Text, MessageBoxButtons.OK, MessageBoxIcon.Information);
        }
        catch (Exception ex)
        {
            MessageBox.Show("写入失败: " + ex.Message, Text, MessageBoxButtons.OK, MessageBoxIcon.Error);
        }
    }

    private void ClearRecords()
    {
        if (MessageBox.Show("清空 PopupGuard 的拦截日志和统计次数？规则文件不会删除。", Text, MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes)
            return;
        try
        {
            if (File.Exists(BlockPath)) File.WriteAllText(BlockPath, "", new UTF8Encoding(false));
        }
        catch { }
        ResetBlockedTimes();
        LoadEntries();
    }
}
