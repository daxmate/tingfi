using System;
using System.IO;
using System.IO.Compression;
using System.Text;

namespace TingFi.Spike.Services;

public static class ReportPackager
{
    private const string ReportEntryName = "report.json";
    private const string LogEntryName = "app.log";

    public static string Package(string reportJson, string logText)
    {
        var fileName = "tingfi-spike-" + DateTime.Now.ToString("yyyyMMdd-HHmmss") + ".zip";
        var desktop = Environment.GetFolderPath(Environment.SpecialFolder.DesktopDirectory);

        var path = TryWriteZip(desktop, fileName, reportJson, logText);
        if (path is not null)
        {
            SpikeLog.Write("report written to desktop: " + path);
            return path;
        }

        var temp = Path.GetTempPath();
        path = TryWriteZip(temp, fileName, reportJson, logText);
        if (path is not null)
        {
            SpikeLog.Write("desktop not writable, report written to temp: " + path);
            return path;
        }

        throw new IOException("无法写入桌面或临时目录：" + desktop + " / " + temp);
    }

    private static string? TryWriteZip(string directory, string fileName, string reportJson, string logText)
    {
        if (string.IsNullOrWhiteSpace(directory))
        {
            return null;
        }

        var target = Path.Combine(directory, fileName);
        try
        {
            Directory.CreateDirectory(directory);
            using var archive = ZipFile.Open(target, ZipArchiveMode.Create);
            WriteEntry(archive, ReportEntryName, reportJson);
            WriteEntry(archive, LogEntryName, logText);
            return target;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or NotSupportedException)
        {
            SpikeLog.Write("cannot write " + target + ": " + ex.Message);
            return null;
        }
    }

    private static void WriteEntry(ZipArchive archive, string name, string content)
    {
        var entry = archive.CreateEntry(name, CompressionLevel.Optimal);
        using var stream = entry.Open();
        using var writer = new StreamWriter(stream, new UTF8Encoding(encoderShouldEmitUTF8Identifier: false));
        writer.Write(content);
    }
}
