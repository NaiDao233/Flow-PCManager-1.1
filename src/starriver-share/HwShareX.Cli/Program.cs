using System.Text;
using HwShareX.Core;

namespace HwShareX.Cli;

internal static class Program
{
    private static Task<int> Main(string[] args)
    {
        Console.OutputEncoding = Encoding.UTF8;
        return CliCommands.ExecuteAsync(args, Console.Out, Console.Error);
    }
}
