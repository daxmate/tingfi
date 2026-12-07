# TingFi Windows Spike（M0 前置闭环）

> **这不是产品，是 spike。** 它只证明一件事：GitHub Actions 能构建 WinUI 3 非打包应用、
> 打出可运行的 EXE，并封装成 Inno Setup 安装包。没有播放、没有解码、没有数据库。
> 正式的 M0 音频实验见 `docs/windows-m0-spike.md`。

## 它做什么

- 起一个 WinUI 3 窗口，显示 OS 版本 / 架构 / .NET 运行时版本 / 进程是否 64 位
- 用 NAudio（WASAPI）枚举 render 设备：名称、是否默认、MixFormat 的采样率/位深/声道
- 「生成报告」→ 把 `report.json` + `app.log` 打成
  `%USERPROFILE%\Desktop\tingfi-spike-<yyyyMMdd-HHmmss>.zip`
  （桌面不可写时自动回落到 `%TEMP%`，界面显示真实路径）

## 本地构建（在 Windows 上）

前置：Windows 10 22H2 / Windows 11 x64，.NET SDK 10.0.x，Inno Setup 6（只要安装包才需要）。

```powershell
# 直接跑（self-contained，不需要机器预装 .NET 或 Windows App Runtime）
dotnet run --project windows/TingFi.Spike/TingFi.Spike.csproj

# 发布 + 打安装包
dotnet publish windows/TingFi.Spike/TingFi.Spike.csproj -c Release -r win-x64 `
  --self-contained true -p:Platform=x64 -p:WindowsAppSDKSelfContained=true -o windows/publish

iscc windows/installer/tingfi-spike.iss    # 产物：windows/installer/Output/TingFi-Spike-Setup.exe
```

macOS / Linux 上编译不了（WinUI 3 只能在 Windows 上构建）；那台机器上 CI 是唯一的构建验证。

## CI

- workflow：`.github/workflows/windows-spike.yml`（name: Windows spike）
- 触发：push 到 `main` 且改动命中 `windows/**` 或该 workflow 文件；或手动
  `gh workflow run windows-spike.yml`
- 产物：artifact `tingfi-spike-win-x64`，内含 `TingFi-Spike-Setup.exe` + `checksums.txt`
  （SHA256）

## 拿到 EXE 之后（SmartScreen）

未签名的安装包会被 SmartScreen 拦（「Windows 已保护你的电脑」）：

1. 右键 `TingFi-Spike-Setup.exe` → 属性 → 常规 → 勾选「解除锁定」→ 确定
2. 或在 PowerShell 里：`Unblock-File .\TingFi-Spike-Setup.exe`
3. 再双击安装；安装是 per-user（`%LOCALAPPDATA%\Programs\TingFiSpike`），不需要管理员权限

正式发版会做代码签名，spike 阶段不做。

## 目录

```
windows/
├── TingFi.Spike/          # WinUI 3 应用（非打包、self-contained）
│   ├── Services/          # EnvReport（环境采集）/ ReportPackager（zip）/ SpikeLog
│   ├── App.xaml(.cs)
│   └── MainWindow.xaml(.cs)
├── installer/tingfi-spike.iss   # Inno Setup 6（per-user）
└── .gitignore
```
