using System.IO;
using System.IO.Pipes;
using System.Runtime.InteropServices;
using System.Text;
using System.Windows;
using HwShareX.Core;

namespace HwShareX.App;

public partial class App : System.Windows.Application
{
    private const string MutexName = "Local\\HwPcMod_HwShareX_SingleInstance_v1";
    private const string PipeName = "HwPcMod_HwShareX_IPC_v1";

    private MainWindow? _window;
    private Mutex? _singleMutex;
    private CancellationTokenSource? _ipcCts;

    [DllImport("kernel32.dll")]
    private static extern bool AttachConsole(int dwProcessId);

    private static bool IsCliCommand(string[] args)
    {
        if (args.Length == 0) return false;
        string first = args[0].TrimStart('-').ToLowerInvariant();
        return first is "diagnose" or "discover" or "serve" or "send-cli" or "trust" or "selftest" or "help" or "h";
    }

    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);

        // Built-in CLI mode: allows HwShareX.exe --diagnose / --selftest / --discover / --serve without shipping a duplicate .NET 8 runtime
        if (IsCliCommand(e.Args))
        {
            if (!Console.IsOutputRedirected)
            {
                AttachConsole(-1);
                try { Console.OutputEncoding = Encoding.UTF8; } catch { }
            }
            // Run on ThreadPool so awaits inside CliCommands never deadlock on WPF DispatcherSynchronizationContext
            int rc = Task.Run(() => CliCommands.ExecuteAsync(e.Args, Console.Out, Console.Error)).GetAwaiter().GetResult();
            Console.Out.Flush();
            Console.Error.Flush();
            Shutdown(rc);
            return;
        }

        ShutdownMode = ShutdownMode.OnExplicitShutdown;

        var sendPaths = new List<string>();
        bool startMinimized = false;
        for (int i = 0; i < e.Args.Length; i++)
        {
            if (e.Args[i].Equals("--minimized", StringComparison.OrdinalIgnoreCase))
            {
                startMinimized = true;
            }
            else if (e.Args[i].Equals("--send", StringComparison.OrdinalIgnoreCase))
            {
                for (int j = i + 1; j < e.Args.Length; j++)
                {
                    if (!string.IsNullOrWhiteSpace(e.Args[j])) sendPaths.Add(e.Args[j]);
                }
                break;
            }
        }

        // Single-instance check: forward Explorer right-click --send or activate existing tray window
        _singleMutex = new Mutex(true, MutexName, out bool isFirst);
        if (!isFirst)
        {
            TryNotifyExistingInstance(sendPaths);
            _singleMutex.Dispose();
            _singleMutex = null;
            Shutdown(0);
            return;
        }

        _window = new MainWindow(sendPaths);
        StartIpcServer();
        if (!startMinimized || sendPaths.Count > 0)
        {
            _window.Show();
        }
    }

    protected override void OnExit(ExitEventArgs e)
    {
        try { _ipcCts?.Cancel(); } catch { }
        try { _ipcCts?.Dispose(); } catch { }
        try { _singleMutex?.ReleaseMutex(); } catch { }
        try { _singleMutex?.Dispose(); } catch { }
        base.OnExit(e);
    }

    private static void TryNotifyExistingInstance(List<string> sendPaths)
    {
        try
        {
            using var pipe = new NamedPipeClientStream(".", PipeName, PipeDirection.Out);
            pipe.Connect(1500);
            using var sw = new StreamWriter(pipe, Encoding.UTF8) { AutoFlush = true };
            if (sendPaths.Count > 0)
            {
                sw.WriteLine("SEND");
                foreach (var p in sendPaths) sw.WriteLine(p);
            }
            else
            {
                sw.WriteLine("SHOW");
            }
        }
        catch { }
    }

    private void StartIpcServer()
    {
        _ipcCts = new CancellationTokenSource();
        var ct = _ipcCts.Token;
        _ = Task.Run(async () =>
        {
            while (!ct.IsCancellationRequested)
            {
                try
                {
                    using var server = new NamedPipeServerStream(PipeName, PipeDirection.In, 1, PipeTransmissionMode.Byte, PipeOptions.Asynchronous);
                    await server.WaitForConnectionAsync(ct);
                    using var sr = new StreamReader(server, Encoding.UTF8);
                    string? cmd = await sr.ReadLineAsync(ct);
                    if (cmd == "SEND")
                    {
                        var paths = new List<string>();
                        string? line;
                        while ((line = await sr.ReadLineAsync(ct)) != null)
                        {
                            if (!string.IsNullOrWhiteSpace(line)) paths.Add(line);
                        }
                        Dispatcher.Invoke(() => _window?.EnqueueExternalSendPaths(paths));
                    }
                    else if (cmd == "SHOW")
                    {
                        Dispatcher.Invoke(() => _window?.BringToFront());
                    }
                }
                catch (OperationCanceledException) { break; }
                catch { await Task.Delay(200, ct); }
            }
        }, ct);
    }
}
