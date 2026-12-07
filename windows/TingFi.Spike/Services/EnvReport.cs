using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text.Json;
using NAudio.CoreAudioApi;

namespace TingFi.Spike.Services;

public sealed class MixFormatInfo
{
    public int SampleRate { get; init; }
    public int BitsPerSample { get; init; }
    public int Channels { get; init; }
}

public sealed class AudioDeviceInfo
{
    public string FriendlyName { get; init; } = string.Empty;
    public bool IsDefault { get; init; }
    public string DeviceId { get; init; } = string.Empty;
    public MixFormatInfo? MixFormat { get; init; }
}

public sealed class EnvReportData
{
    public string CollectedAt { get; init; } = string.Empty;
    public string MachineName { get; init; } = string.Empty;
    public string OsDescription { get; init; } = string.Empty;
    public string OsArchitecture { get; init; } = string.Empty;
    public string ProcessArchitecture { get; init; } = string.Empty;
    public string DotNetVersion { get; init; } = string.Empty;
    public List<AudioDeviceInfo> Devices { get; init; } = new();
    public string? Error { get; init; }
}

public static class EnvReport
{
    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        WriteIndented = true,
    };

    public static EnvReportData Collect(Action<string> log)
    {
        var devices = new List<AudioDeviceInfo>();
        string? error = null;

        try
        {
            devices.AddRange(CollectDevices(log));
        }
        catch (Exception ex)
        {
            // 枚举失败不能把报告本身弄没：错误进 JSON，界面照常可用。
            error = ex.ToString();
            log("device enumeration failed: " + ex.Message);
        }

        return new EnvReportData
        {
            CollectedAt = DateTimeOffset.Now.ToString("o"),
            MachineName = Environment.MachineName,
            OsDescription = RuntimeInformation.OSDescription,
            OsArchitecture = RuntimeInformation.OSArchitecture.ToString(),
            ProcessArchitecture = RuntimeInformation.ProcessArchitecture.ToString(),
            DotNetVersion = Environment.Version.ToString(),
            Devices = devices,
            Error = error,
        };
    }

    public static string ToJson(EnvReportData report) => JsonSerializer.Serialize(report, JsonOptions);

    private static List<AudioDeviceInfo> CollectDevices(Action<string> log)
    {
        var result = new List<AudioDeviceInfo>();
        using var enumerator = new MMDeviceEnumerator();

        var defaultId = string.Empty;
        try
        {
            using var defaultDevice = enumerator.GetDefaultAudioEndpoint(DataFlow.Render, Role.Multimedia);
            defaultId = defaultDevice.ID;
            log("default render device: " + defaultDevice.FriendlyName);
        }
        catch (Exception ex)
        {
            log("no default render device: " + ex.Message);
        }

        foreach (var device in enumerator.EnumerateAudioEndPoints(DataFlow.Render, DeviceState.Active))
        {
            var friendlyName = device.FriendlyName;
            var isDefault = string.Equals(device.ID, defaultId, StringComparison.OrdinalIgnoreCase);
            var deviceId = device.ID;

            MixFormatInfo? mixFormat = null;
            try
            {
                // NAudio 3.x：AudioClient 属性每次访问都会新建实例（已标 obsolete），改用工厂方法。
                using var client = device.CreateAudioClient();
                var format = client.MixFormat;
                mixFormat = new MixFormatInfo
                {
                    SampleRate = format.SampleRate,
                    BitsPerSample = format.BitsPerSample,
                    Channels = format.Channels,
                };
            }
            catch (Exception ex)
            {
                log("mix format unavailable for " + friendlyName + ": " + ex.Message);
            }

            result.Add(new AudioDeviceInfo
            {
                FriendlyName = friendlyName,
                IsDefault = isDefault,
                DeviceId = deviceId,
                MixFormat = mixFormat,
            });

            log("render device: " + friendlyName + (isDefault ? " (default)" : string.Empty));
            device.Dispose();
        }

        return result;
    }
}
