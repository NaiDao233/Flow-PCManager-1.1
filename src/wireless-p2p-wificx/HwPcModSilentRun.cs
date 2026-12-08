using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Text;

[assembly: AssemblyTitle("HwPcMod Silent Script Launcher")]
[assembly: AssemblyProduct("HwPcMod")]
[assembly: AssemblyVersion("1.1.6.0")]
[assembly: AssemblyFileVersion("1.1.6.0")]

static class Program {
    static string QuoteArg(string s) {
        if (s == null) return "\"\"";
        if (s.Length > 0 && s.IndexOfAny(new[] { ' ', '\t', '\n', '\v', '"' }) < 0) return s;
        var sb = new StringBuilder();
        sb.Append('"');
        int bs = 0;
        foreach (char c in s) {
            if (c == '\\') { bs++; continue; }
            if (c == '"') { sb.Append('\\', bs * 2 + 1).Append('"'); bs = 0; continue; }
            if (bs > 0) { sb.Append('\\', bs); bs = 0; }
            sb.Append(c);
        }
        if (bs > 0) sb.Append('\\', bs * 2);
        sb.Append('"');
        return sb.ToString();
    }

    [STAThread]
    static int Main(string[] args) {
        if (args == null || args.Length == 0) return 2;
        bool wait = false;
        int idx = 0;
        if (args[0].Equals("--wait", StringComparison.OrdinalIgnoreCase)) {
            wait = true;
            idx = 1;
        }
        if (idx >= args.Length) return 2;
        string script = args[idx];
        if (!File.Exists(script)) return 3;

        string ps = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.System),
            @"WindowsPowerShell\v1.0\powershell.exe");
        var sb = new StringBuilder();
        sb.Append("-NoLogo -NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File ");
        sb.Append(QuoteArg(script));
        for (int i = idx + 1; i < args.Length; i++) {
            sb.Append(' ').Append(QuoteArg(args[i]));
        }

        var psi = new ProcessStartInfo {
            FileName = ps,
            Arguments = sb.ToString(),
            UseShellExecute = false,
            CreateNoWindow = true,
            WindowStyle = ProcessWindowStyle.Hidden,
            WorkingDirectory = Path.GetDirectoryName(script) ?? Environment.SystemDirectory
        };
        try {
            using (var p = Process.Start(psi)) {
                if (p == null) return 4;
                if (wait) {
                    p.WaitForExit();
                    return p.ExitCode;
                }
            }
            return 0;
        } catch {
            return 5;
        }
    }
}
