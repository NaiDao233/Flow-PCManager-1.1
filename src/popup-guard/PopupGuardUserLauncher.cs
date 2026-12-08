using System;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Security.Principal;
using System.Text;

[assembly: System.Reflection.AssemblyTitle("HwPcMod PopupGuard User Launcher")]
[assembly: System.Reflection.AssemblyVersion("2.0.0.0")]
[assembly: System.Reflection.AssemblyFileVersion("2.0.0.0")]

internal static class PopupGuardUserLauncher
{
    private static void CreateConfigIfMissing(string path)
    {
        if (File.Exists(path)) return;
        string tmp = path + "." + Guid.NewGuid().ToString("N") + ".tmp";
        try
        {
            File.WriteAllText(tmp, "silent=true\r\nmigrated_v2=1\r\n", new UTF8Encoding(false));
            try { File.Move(tmp, path); }
            catch (IOException) { if (!File.Exists(path)) throw; }
        }
        finally
        {
            try { if (File.Exists(tmp)) File.Delete(tmp); } catch { }
        }
    }

    public static int Main(string[] args)
    {
        try
        {
            if (args.Length != 1 || !Environment.UserInteractive) return 2;
            using (WindowsIdentity id = WindowsIdentity.GetCurrent())
            using (Process self = Process.GetCurrentProcess())
            {
                if (self.SessionId == 0 || id.User == null || id.IsSystem ||
                    !string.Equals(id.User.Value, args[0], StringComparison.OrdinalIgnoreCase) ||
                    id.User.IsWellKnown(WellKnownSidType.LocalServiceSid) ||
                    id.User.IsWellKnown(WellKnownSidType.NetworkServiceSid))
                {
                    return 2;
                }
            }

            string localAppData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
            if (string.IsNullOrEmpty(localAppData)) return 3;

            string dataDir = Directory.CreateDirectory(Path.Combine(localAppData, "HwPcMod", "popupguard")).FullName;
            // Create silent default config only; NEVER create an empty stub rules.txt
            // (let PopupGuard.exe populate/upgrade the full curated default ruleset).
            CreateConfigIfMissing(Path.Combine(dataDir, "config.ini"));

            string baseDir = AppDomain.CurrentDomain.BaseDirectory;
            string guardExe = Path.Combine(baseDir, "PopupGuard.exe");
            if (!File.Exists(guardExe)) return 2;

            var psi = new ProcessStartInfo(guardExe)
            {
                WorkingDirectory = baseDir,
                UseShellExecute = false,
                CreateNoWindow = true,
                WindowStyle = ProcessWindowStyle.Hidden
            };
            using (Process p = Process.Start(psi))
            {
                if (p == null) return 3;
                p.WaitForExit();
                return p.ExitCode;
            }
        }
        catch (UnauthorizedAccessException) { return 5; }
        catch (IOException) { return 3; }
        catch (Win32Exception ex) { return ex.NativeErrorCode; }
        catch { return 1; }
    }
}
