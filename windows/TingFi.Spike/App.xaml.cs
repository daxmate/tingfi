using Microsoft.UI.Xaml;
using TingFi.Spike.Services;

namespace TingFi.Spike;

public partial class App : Application
{
    private Window? _window;

    public App()
    {
        InitializeComponent();
        UnhandledException += OnUnhandledException;
        SpikeLog.Write("app ctor: InitializeComponent done");
    }

    protected override void OnLaunched(LaunchActivatedEventArgs args)
    {
        SpikeLog.Write("app OnLaunched");
        _window = new MainWindow();
        _window.Activate();
    }

    private void OnUnhandledException(object sender, Microsoft.UI.Xaml.UnhandledExceptionEventArgs e)
    {
        // 这是要在别人机器上跑的 spike：宁可把异常记下来也别让窗口直接消失。
        SpikeLog.Write("unhandled exception: " + e.Message);
        SpikeLog.Write(e.Exception?.ToString() ?? "(no exception object)");
        e.Handled = true;
    }
}
