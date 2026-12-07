using System;
using System.Collections.Generic;
using System.Threading.Tasks;
using Microsoft.UI.Xaml;
using TingFi.Spike.Services;

namespace TingFi.Spike;

public sealed partial class MainWindow : Window
{
    private EnvReportData? _lastReport;

    public MainWindow()
    {
        InitializeComponent();
        SpikeLog.Write("main window created");
        RefreshEnvironment();
    }

    private void RefreshEnvironment()
    {
        try
        {
            SetStatus("正在枚举音频设备…");
            var report = EnvReport.Collect(SpikeLog.Write);
            _lastReport = report;
            RenderReport(report);
        }
        catch (Exception ex)
        {
            SetStatus("刷新失败：" + ex);
            SpikeLog.Write("refresh failed: " + ex);
        }
    }

    private void RenderReport(EnvReportData report)
    {
        OsText.Text = "OS：" + report.OsDescription;
        ArchText.Text = "架构：OS " + report.OsArchitecture + " / 进程 " + report.ProcessArchitecture;
        DotNetText.Text = ".NET 运行时：" + report.DotNetVersion;
        ProcessText.Text = "进程 64 位：" + (Environment.Is64BitProcess ? "是" : "否");

        var lines = new List<string>();
        foreach (var device in report.Devices)
        {
            var format = device.MixFormat is null
                ? "格式未知"
                : device.MixFormat.SampleRate + " Hz / " + device.MixFormat.BitsPerSample + " bit / " + device.MixFormat.Channels + " ch";
            lines.Add((device.IsDefault ? "[默认] " : "") + device.FriendlyName + " — " + format);
        }

        if (lines.Count == 0)
        {
            lines.Add("未发现可用的音频输出设备");
        }

        DeviceList.ItemsSource = lines;

        if (report.Error is null)
        {
            SetStatus("设备枚举完成：" + report.Devices.Count + " 个 render 设备");
        }
        else
        {
            SetStatus("设备枚举失败（报告仍可生成）：" + FirstLine(report.Error));
        }
    }

    private void OnRefreshClick(object sender, RoutedEventArgs e)
    {
        RefreshEnvironment();
    }

    private async void OnGenerateReportClick(object sender, RoutedEventArgs e)
    {
        ReportButton.IsEnabled = false;
        try
        {
            SetStatus("正在生成报告…");
            var report = _lastReport ?? EnvReport.Collect(SpikeLog.Write);
            var json = EnvReport.ToJson(report);
            var log = SpikeLog.Snapshot();
            var path = await Task.Run(() => ReportPackager.Package(json, log));
            SetStatus("报告已生成：" + path);
        }
        catch (Exception ex)
        {
            SetStatus("生成报告失败：" + ex);
            SpikeLog.Write("report failed: " + ex);
        }
        finally
        {
            ReportButton.IsEnabled = true;
        }
    }

    private void SetStatus(string text)
    {
        StatusText.Text = text;
        SpikeLog.Write(text);
    }

    private static string FirstLine(string text)
    {
        var index = text.IndexOfAny(new[] { '\r', '\n' });
        return index < 0 ? text : text[..index];
    }
}
