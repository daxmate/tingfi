using System;
using System.Collections.Generic;
using System.Globalization;

namespace TingFi.Spike.Services;

/// <summary>
/// 最小文本日志：只在内存里留一份，打包报告时写进 zip 的 app.log。
/// 没走 Serilog/文件日志——spike 只需要「启动/枚举/打包」三类事实。
/// </summary>
internal static class SpikeLog
{
    private static readonly object Gate = new();
    private static readonly List<string> Lines = new();

    public static void Write(string message)
    {
        var line = DateTimeOffset.Now.ToString("yyyy-MM-dd HH:mm:ss.fff zzz", CultureInfo.InvariantCulture)
                   + "  " + message;
        lock (Gate)
        {
            Lines.Add(line);
        }
    }

    public static string Snapshot()
    {
        lock (Gate)
        {
            return string.Join(Environment.NewLine, Lines) + Environment.NewLine;
        }
    }
}
