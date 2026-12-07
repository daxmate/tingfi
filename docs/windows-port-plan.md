# TingFi Windows 原生移植方案

> **版本**：v1.1（D-1 ~ D-5 已拍板，2026-12-07）
> **日期**：2026-12-07
> **基线**：`tingfi` main @ `9273fcf`（2026-12-07，工作区干净）
> **目标平台**：Windows 10 1809+ / Windows 11，x64 + arm64
> **性质**：方案文档，不含实现；所有数字来自仓库实测与 NuGet 元数据

---

## 0. 决策摘要

### 0.1 已拍板（用户）

| # | 决策项 | 结论 |
| --- | --- | --- |
| 1 | UI 框架 | **WinUI 3**（Windows App SDK） |
| 2 | 复用策略 | **B：双实现 + 契约测试**（不抽共享核心库） |
| 3 | 格式支持 | **APE 等无损格式必须支持** |
| 4 | 功能范围 | **与 macOS 版对等** |
| 5 | 安装方式 | **传统 EXE 安装**（非 MSIX） |
| 6 | 服务层 | **全部用 C# 重写**，不保留 Python sidecar |
| 7 | 数据互通 | **与 macOS 共用 schema 与同步协议** |

### 0.2 由决策推出的三条硬结论

**① BASS 出局。** 仓库 `LICENSE` 为 **GPLv3**；BASS 是专有许可，与 GPLv3 分发不兼容。同时 FFmpeg 的 APE / WavPack / TTA / ALAC / DSD 解码器都在**默认 LGPL 构建**内，不需要 `--enable-gpl`，合规成本最低。

**② MSIX 出局。** 音乐库应用要扫任意目录、常驻托盘、被文件关联与拖放调起。MSIX 的包身份与文件系统虚拟化会在这三件事上持续制造摩擦。改用 Inno Setup（或 WiX）+ 自建更新器。

**③ APE 是「新增能力」，不是「移植」。** 实测：macOS 播放链支持的格式是 mp3 / flac / m4a / wav / ogg / aac / opus / dsf / dff **共 9 种**；`ape` 只出现在 `QuarkLogic.swift` 的**下载后缀白名单**里，播放引擎不认。因此「要 APE」意味着**两端都要新增**，Windows 先做会成为事实上的功能领先 —— 见 §14 待决 D-1。

### 0.3 一句话架构

> **WinUI 3 壳 + 纯 C# 核心层 + 自建音频管线（FFmpeg 解码 / WASAPI 输出）+ 与 macOS 逐字节兼容的同步协议。**

### 0.4 补充拍板（2026-12-07，用户逐条确认）

| # | 事项 | 终选 | 执行含义 |
| --- | --- | --- | --- |
| D-1 | APE 与 macOS 不对称 | **两端补** | Windows 先行实现；随后开 macOS 任务补 APE，契约测试里先标为「Windows-only，待对齐」 |
| D-2 | DSD 输出 | **v1 只转 PCM** | DoP 不进 v1 范围，列入 v2 候选；`dsf/dff` 走 FFmpeg → PCM |
| D-3 | 双桌面同步角色 | **Windows 仅数据面** | 收藏/历史/歌单/续播双向；音频文件只拉不推；内容面对等留待 M5 之后评估 |
| D-4 | 工程位置 | **同仓 `windows/`** | 与 Swift 工程并列；契约向量同仓演进 |
| D-5 | 先 spike 再定稿 | **先 M0 spike** | 五项实验全过才进入 M1；不过则回方案层重估 |

---

## 1. 目标与边界

### 1.1 产品目标

Windows 版在**用户可感知的能力**上与 macOS 版对等，包括：

- 本地曲库（扫描、索引、封面、元数据、重复检测）
- 播放（9 种格式 + APE、gapless、crossfade、EQ、ReplayGain、倍速）
- 歌词（网络获取、逐行同步、对齐产物、桌面歌词窗）
- 歌单（普通 / 智能 / M3U 导入导出）
- 检索（在线搜歌、批量刮削、标签写回）
- 局域网同步（与 macOS / iOS 互通）
- 双窗口形态（主窗 + 迷你窗 / 歌词窗）
- 8 语言本地化
- 自动更新

### 1.2 明确非目标

| 项 | 理由 |
| --- | --- |
| Siri / AppIntents | 无对应平台能力 |
| CarPlay | Windows 无 |
| Widget（桌面小组件） | Windows 无对等物（不模拟） |
| iCloud | 已退役；同步走局域网 P2P |
| App Sandbox / security-scoped bookmark | Windows 无此模型，改普通绝对路径 |
| Mac App Store | 不分发到 Store |

### 1.3 与 macOS 版的关系

- **同仓 monorepo**（见 §13.1），共享 `docs/` 契约、CI 契约阶段
- **同 schema、同同步协议**（wire 级兼容）
- 各自的 UI 与音频实现独立演进，用契约测试锁行为
- 版本号统一（同一 `CHANGELOG`，标注平台）

### 1.4 成功判据（可验证）

1. 同一份 1 万首曲库，两端扫描产出的 `track` 行数、`content_hash`、`stable_id` 一致率 100%
2. 同一批测试音频，两端解析出的元数据字段逐字段一致（容差表见 §8.4）
3. 两端互相同步后，收藏 / 历史 / 歌单 / 续播点一致（按 `sync-contract.md` 逐条验收）
4. FLAC 整轨 gapless 连续播放无爆音、无静音间隙
5. APE（含 `high` / `extra high` 档）可播、可拖、可 seek
6. 10 段 EQ 与 macOS 预设曲线一致（频响差 < 0.1 dB）
7. 歌词滚动稳定 60 fps（1080p 窗口，长歌词 200 行）
8. 冷启动到可交互 < 2 s（NVMe，库 1 万首）
9. 单实例、文件关联、拖放、媒体键、托盘全部可用
10. 安装包无管理员权限也可完成（per-user 安装）

---

## 2. 现状盘点

### 2.1 规模（实测）

| 项 | 数值 |
| --- | --- |
| Swift 文件总数 | 6,405 |
| 总行数 | ~350,766 |
| SwiftUI import | 1,327 处 |
| AppKit / UIKit import | 402 / 149 |
| AVFoundation / AVKit | 242 / 30 |
| SFBAudioEngine import | 94 |
| GRDB import | 432 |
| 平台无关文件（不 import Apple UI/音频框架） | 423 个 / 80,064 行 |
| UI 文件（Views 103 + Mac 157） | 260 个 / ~270k 行 |
| 本地化 | 8 语言 × 1,431 键 |
| 数据库表 | 19 张（12 业务 + 7 同步） |

### 2.2 依赖与替代映射

| macOS 依赖 | 作用 | Windows 替代 | 风险 |
| --- | --- | --- | --- |
| SwiftUI + AppKit | UI / 窗口 | WinUI 3 + Win32 互操作 | 高（全量重写） |
| GRDB | SQLite ORM | Microsoft.Data.Sqlite（或 Dapper） | 低（同一份 DDL） |
| SFBAudioEngine（10 个 binary xcframework） | 解码 + 输出 | FFmpeg（解码）+ NAudio/WASAPI（输出） | **最高** |
| AVFoundation / AVKit | 播放、封面、视频 | Media Foundation + FFmpeg | 中 |
| CryptoKit | Ed25519 / X25519 / ChaChaPoly / SHA256 | BCL + BouncyCastle（待 spike 确认 BCL 覆盖） | 中 |
| Network.framework | TCP 传输 | System.Net.Sockets | 低 |
| DNSServiceBrowse（DNS-SD C API） | 局域网发现 | Windows DNS-SD API / Makaretu.Dns | 中 |
| Sparkle | 自动更新 | 自建更新器（复用 UpdateFeed 设计） | 中 |
| WidgetKit / CarPlay / AppIntents | — | 不做 | — |

### 2.3 可直接继承的资产

| 资产 | 位置 | 用法 |
| --- | --- | --- |
| 数据库 DDL | `DatabaseManager+Schema.swift` | 逐字复用（同一份 SQLite 文本） |
| 同步契约 | `docs/sync-contract.md`（148 行） | Windows 侧实现规范 |
| 同步不变量 | `docs/sync-invariants.md`（493 行） | 验收清单 |
| 存储契约 | `docs/library-storage-contract.md`（234 行） | 路径与扫描语义 |
| 歌词对齐 | `docs/lyrics-alignment.md`（77 行） | 算法与产物格式 |
| UI 令牌 | `docs/ui-design-tokens.md`（345 行） | 几何/排版令牌（色值按端独立） |
| 覆盖率门禁 | `docs/coverage-gate.md`（138 行） | CI 门禁口径 |
| 日志规范 | `docs/logging.md`（204 行） | subsystem 分类 |
| 8 语言文案 | `TingFi/Resources/*.lproj` | 转换脚本生成 .resw |

### 2.4 对 Windows 无价值的部分

- 全部 `Views/`（103 个 SwiftUI 视图）
- `Mac/` 下的窗口管理、菜单、玻璃效果、快捷键绑定（157 个）
- Widget / CarPlay / AppIntents / Siri 相关（约 150 个文件）
- 所有基于 `@Environment`、`@Observable`、`ViewBuilder` 的组合逻辑

---

## 3. 总体架构

### 3.1 分层

~~~
┌──────────────────────────────────────────────────────────┐
│  TingFi.App（WinUI 3，XAML）                              │
│  Views / ViewModels / Windows / Interop(SMTC, 托盘, 缩略图) │
└───────────────────────┬──────────────────────────────────┘
                        │ 只依赖 Core / Audio 的公开接口
┌───────────────────────▼──────────────────────────────────┐
│  TingFi.Core（纯 C#，零 UI 引用，可单测）                  │
│  Models  Library  Metadata  Lyrics  Playlist  Sync        │
│  Recommendation  Settings  Logging  Providers(在线搜索)    │
└───────────────────────┬──────────────────────────────────┘
┌───────────────────────▼──────────────────────────────────┐
│  TingFi.Audio（解码 / DSP / 输出，无 UI 依赖）             │
│  Decoding(FFmpeg/MF)  Dsp(EQ/RG/Crossfade)  Output(WASAPI) │
└──────────────────────────────────────────────────────────┘
~~~

**依赖规则（CI 强制）**：

- `TingFi.Core` **不得**引用 WinUI / WinRT / NAudio
- `TingFi.Audio` 只引用 `TingFi.Core` 的模型，不引用 UI
- `TingFi.App` 不得直接调 FFmpeg / WASAPI（只经 Audio 门面）

### 3.2 解决方案布局

~~~
windows/
├── TingFi.Windows.sln
├── Directory.Build.props          # 统一 TFM / 警告级别 / 版本
├── Directory.Packages.props       # 中央包版本管理
├── src/
│   ├── TingFi.Core/
│   ├── TingFi.Audio/
│   └── TingFi.App/
├── tests/
│   ├── TingFi.Core.Tests/
│   ├── TingFi.Audio.Tests/
│   ├── TingFi.Contract.Tests/     # 黄金向量（核心）
│   └── TingFi.App.Tests/
├── tools/
│   ├── LocalizationGen/           # .strings → .resw
│   └── GoldenVectorGen/           # 调用 macOS 侧导出 JSON
└── installer/
    └── tingfi.iss                 # Inno Setup
~~~

### 3.3 进程模型

- **单进程**：UI + Core + Audio 同进程；解码线程与输出线程独立
- **无 sidecar**：不设本地 HTTP 服务、不拉子进程
- **后台任务**：扫描、同步、下载走 `Task` + 有界并发，不阻塞 UI
- 崩溃：顶层 `DispatcherUnhandledException` + `AppDomain.UnhandledException` 兜底

### 3.4 线程与并发模型

| 域 | 线程 | 规则 |
| --- | --- | --- |
| UI | UI 线程 | 只做渲染与轻量状态；重活一律异步 |
| 解码 | 专用线程（每路一条） | 输出 float32 交织块 |
| DSP | 解码线程内联 | 不分配、不加锁 |
| 输出 | WASAPI 回调 / 专用线程 | 只拷贝环形缓冲 |
| 数据库 | 单写者队列 | 与 GRDB 的 DatabaseWriter 语义对齐 |
| 扫描 | 有界并发（CPU 核数） | 每文件独立，结果批量提交 |

**硬规则**：音频路径上**零分配、零锁、零日志**（只在状态切换打点）。

---

## 4. 技术栈定稿

| 层 | 选型 | 版本（实测） | 理由 | 备选 |
| --- | --- | --- | --- | --- |
| 运行时 | .NET LTS | **10.0.15** | LTS，支持到 2028-11 | .NET 11（STS，2026-11 发布） |
| UI | Windows App SDK / WinUI 3 | **2.7.0** | 原生控件、Composition、Mica | WPF（旧）、Avalonia（非系统原生） |
| MVVM | CommunityToolkit.Mvvm | **8.4.2** | 源生成器，样板最少 | 手写 INotifyPropertyChanged |
| 音频输出 | NAudio（WASAPI） | **3.3.0** | WASAPI 事件驱动/独占成熟 | 裸 COM 互操作 |
| 解码 | FFmpeg.AutoGen + 自建 LGPL FFmpeg | **9.0.1.1** | APE/WavPack/TTA/DSD 全覆盖 | Sdcb.FFmpeg 7.0（绑定更薄） |
| 数据库 | Microsoft.Data.Sqlite | 随 .NET | 官方、AOT 友好 | Dapper + 原生 |
| 测试 | xUnit v3 | 最新稳定 | 参数化与 Theory 成熟 | NUnit |
| 安装 | Inno Setup 6 | 最新稳定 | per-user 安装、无 MSIX 限制 | WiX 4 |
| 更新 | 自建（复用 UpdateFeed 模型） | — | 已有 feed 契约 | WinSparkle |
| 日志 | Serilog + 滚动文件 | 最新稳定 | 结构化、异步 sink | Microsoft.Extensions.Logging |

**包体积**：FFmpeg 需裁剪（只留 demuxer/decoder/filter 必需组件），目标 < 60 MB 解压后。

---

## 5. 音频子系统（本方案的核心）

### 5.1 管线

~~~
文件
 └─ Probe       容器/编码/采样率/位深/声道/时长
 └─ Decoder     FFmpeg（APE/WavPack/TTA/DSD/…）或 MF（MP3/AAC/FLAC/ALAC）
 └─ Convert     统一为 float32、目标采样率、目标声道布局
 └─ DSP 链      ReplayGain → EQ(10 band biquad) → 主音量
 └─ Mixer       （可选）crossfade 双路等功率混合
 └─ Sink        WASAPI 共享 / 独占
~~~

### 5.2 解码分工

| 格式 | 路径 | 说明 |
| --- | --- | --- |
| MP3 / AAC / M4A / WAV | Media Foundation | 系统解码器，零额外体积 |
| FLAC / ALAC | Media Foundation（Win10+）或 FFmpeg | 以一致性为准，二选一后固定 |
| OGG / Opus | FFmpeg | MF 不内置 |
| APE / WavPack / TTA | FFmpeg | **Windows 新增能力** |
| DSF / DFF | FFmpeg（dsd_lsbf / dsd_msbf） | 转 PCM 或 DoP |

**判据**：同一文件在两条路径下解码出的 PCM **必须逐样本一致**（否则固定走 FFmpeg）。M0 用 20 个样本跑对拍。

### 5.3 输出（WASAPI）

| 模式 | 行为 | 用途 |
| --- | --- | --- |
| 共享 | 系统混音器重采样到混音格式（float32） | 默认，兼容性最好 |
| 独占 | 直接以源格式打开设备，比特完美 | 设置项开启；格式变化需重建 client |

- 事件驱动模式（`AUDCLNT_STREAMFLAGS_EVENTCALLBACK`），缓冲 200–500 ms 可调
- 设备热插拔：`IMMNotificationClient` 监听 → 默认设备变更 → 平滑迁移（不停播则重建 sink）
- 会话中断（远程桌面、睡眠唤醒）：检测 `AUDCLNT_E_DEVICE_INVALIDATED` → 重建
- **独占模式下的格式切换**：切歌若采样率/位深变化，必须重建 `IAudioClient`；这会产生可闻间隙 —— 与 macOS 行为一致，不额外优化

### 5.4 Gapless

照抄 macOS 的约束条件（`PlayerEngine+AudioScheduling.swift`）：

- 预解码下一首到独立缓冲
- 可无缝的条件：**采样率、声道数、样本格式、交织方式全部一致**
- 不满足 → 重建输出，允许间隙（**这是既有行为，不是缺陷**，契约测试需固化）
- 边界：精确到样本；不允许插入静音填充

**验收**：FLAC 整轨 20 首连续播放，样本级拼接无断点（录回环，波形比对）。

### 5.5 Crossfade

| 参数 | 值（来自代码） |
| --- | --- |
| 曲线 | equalPower（等功率） |
| 时长选项 | 1, 2, 3, 4, 5, 6, 8, 10, 12 秒 |
| 最小/最大 | 见 `CrossfadeModels.clamp` |
| 与 gapless | 互斥（开 crossfade 则不走预排无缝） |

实现：双解码器并行 → 等功率增益包络 → 相加；需要保证两路在同一采样率（不同则先重采样到较高者）。

### 5.6 EQ

| 项 | 值 |
| --- | --- |
| 频段 | 10 band：31 / 62 / 125 / 250 / 500 / 1k / 2k / 4k / 8k / 16k Hz |
| 滤波器 | peaking biquad，bandwidth 0.5 octave |
| 增益范围 | 与 macOS 一致（`globalGain` + 每段 `gain`） |
| 预设存储 | `eq_preset` / `eq_band` / `eq_settings` 三表（直接复用 DDL） |
| 状态 | 每声道独立滤波状态，切歌不复位（避免爆音） |

**验收**：用 10 个单频正弦扫频，与 macOS 导出曲线对比，误差 < 0.1 dB。

### 5.7 ReplayGain

- 解析：`replaygain_track_gain` / `album_gain` / `track_peak` / `album_peak`（schema 已有）
- 应用：作为 `EQManager.replayGainOffset` 的等价量，**在 EQ 之前**叠加
- 模式：关 / 单曲 / 专辑（与 macOS 设置项对齐）
- **注意**：macOS 早期版本只入库未应用（feature-completeness A1），现已接到 EQManager；Windows 直接按「已生效」实现，并用差分测试验证

### 5.8 DSD

| 方案 | 做法 | 取舍 |
| --- | --- | --- |
| 转 PCM（**默认**） | FFmpeg 解 DSD → 低通（约 30 kHz）→ PCM | 兼容所有设备，实现简单 |
| DoP | 打包为 24-bit PCM 帧，176.4/352.8 kHz，独占模式 | 需要 DAC 支持；作为 v2 可选 |

**已定（D-2）**：v1 只做转 PCM；DoP 列入 v2 候选，不进 v1 范围。

### 5.9 性能预算

| 指标 | 目标 |
| --- | --- |
| 解码 CPU（FLAC 44.1k） | < 2% 单核 |
| 内存（播放态） | < 150 MB（不含封面缓存） |
| 输出延迟 | 共享 200 ms / 独占 100 ms |
| 切歌响应 | < 80 ms 到首样本 |
| 音频线程抖动 | 无 underrun（1 小时连续播放零日志告警） |

---

## 6. 数据层

### 6.1 Schema（19 张表，逐字复用）

**业务（12）**：`artist`、`album`、`track`、`track_artist`、`album_artist_link`、`favorite`、`play_history`、`playlist`、`playlist_item`、`eq_preset`、`eq_band`、`eq_settings`

**同步（7）**：`sync_device`、`sync_outbox`、`sync_cursor`、`sync_push_cursor`、`sync_playback_carry_state`、`sync_pending_change`、`sync_peer_file_state`

**做法**：把 `DatabaseManager+Schema.swift` 里的 DDL 抽成一份 `schema.sql`，两端**同一份文件**构建。Swift 侧改成读资源文件，或保留内联但由测试保证与 `schema.sql` 一致。

**类型映射**：时间戳一律 INTEGER 毫秒；布尔用 INTEGER 0/1；文本列保持 `COLLATE NOCASE`（SQLite 层，不依赖 .NET 比较器）。

### 6.2 迁移策略

- 迁移脚本 `migrations/001_*.sql …`，版本号记在 `PRAGMA user_version`
- **只增不改**：与现有「老库补列」风格一致
- 打开库前先做**完整性检查** + **降级拒绝**：Windows 版若遇到更高 `user_version`，只读打开并提示升级，绝不写入

### 6.3 路径语义

| 概念 | macOS | Windows |
| --- | --- | --- |
| 曲库根 | `~/Music` 或用户选择 | `%USERPROFILE%\Music` 或用户选择 |
| 库内文件 | 相对路径（首字符非 /） | **同语义**，相对曲库根 |
| 库外文件 | 绝对路径 + security-scoped bookmark | 绝对路径（无书签概念） |
| 端内身份 | `stable_id`（路径派生） | 同算法 |
| 跨端身份 | `content_hash` 优先，相对路径兜底 | **完全一致** |

**关键**：`content_hash` 必须与 macOS 算法逐字节一致（否则同步全部判「未定位」）。M1 第一批就实现并用黄金向量锁死。

### 6.4 扫描与索引

| 项 | 方案 |
| --- | --- |
| 并发 | 有界并发，默认 CPU 核数，IO 密集时降为 4 |
| 增量 | `mtime + file_size` 先筛，变化才算 hash |
| 大库 | 1 万首分页提交，每 200 条一个事务 |
| Defender | 文档建议用户把曲库目录加入排除项（不自动改系统设置） |
| 中断恢复 | 扫描任务可取消；已入库的回滚到上一个事务边界 |

**预算**：1 万首首次全扫 < 5 分钟（NVMe，含 hash），增量 < 30 秒。

---

## 7. 局域网同步（第三端接入）

### 7.1 现有协议事实（读代码确认）

| 项 | 事实 |
| --- | --- |
| 服务类型 | `_tingfi-sync._tcp` |
| 发现 | DNS-SD（`DNSServiceBrowse`，**不用 NWBrowser**——已知其零结果） |
| TXT | `protoVer=1` + 设备名 |
| 传输 | TCP，长度前缀帧 |
| 握手 | X25519 临时密钥 + Ed25519 长期签名 |
| 加密 | ChaCha20-Poly1305 |
| 信任 | TOFU + 配对记录 pinning（无证书） |
| 角色 | 桌面端发起，移动端被动；文件内容权威在 Mac |

### 7.2 Windows 侧实现映射

| 组件 | 方案 | 风险 |
| --- | --- | --- |
| DNS-SD 注册/浏览 | Windows 自带 DNS-SD API（Win10 1809+），备选 Makaretu.Dns | 中：需与 macOS 的 mDNSResponder 实测互通 |
| TCP | `TcpListener` / `TcpClient`，Nagle 关闭 | 低 |
| 帧编解码 | 按 `lan-sync-design.md` 逐帧实现，未知帧忽略 | 低 |
| Ed25519 | BCL 若未覆盖 → BouncyCastle | 中：M0 先验 |
| X25519 | 同上 | 中 |
| ChaCha20-Poly1305 | BCL 原生 | 低 |
| 配对 | 显示二维码（生成）+ 输入配对码（手动兜底）；摄像头扫码列为可选 | 低 |

### 7.3 双桌面角色（协议需加法扩展）

现有契约假设「一个桌面 + 多个移动端」。加入 Windows 后变成**两个桌面**：

- 文件内容权威：两边都可能是权威 → 需明确「谁推到谁」
- **已定（D-3）**：Windows 作为对等数据端，内容面**只拉不推**（避免两端同时写文件）；数据面（收藏/历史/歌单/续播）双向 LWW
- 协议改动必须**加性**：新增 role 值、新增可选字段；不新增必选帧、不改既有帧语义
- 判据：旧版本 peer 收到新 role 时应降级为「只读数据面」而不是崩溃
- 内容面对等（Windows 也推文件）留待 M5 之后单独评估，不在 v1 范围

### 7.4 分阶段

| 阶段 | 范围 |
| --- | --- |
| M5a | 发现 + 配对 + 数据面（收藏/历史/歌单/续播） |
| M5b | 歌词对齐产物单向接收 |
| M5c | 内容面（音频文件）—— 仅在 D-3 定案后 |

### 7.5 兼容性判据

- `protoVer` 协商失败 → 明确提示，不静默降级
- 收到未知实体 → 忽略并计数（不报错）
- 时间戳超前 5 分钟 → 不应用 + 计数上屏（`sync-contract` B1）
- 续播游标单调不回退（B2）

---

## 8. 契约与测试（B 方案的命门）

### 8.1 契约来源

| 文档 | 覆盖 | 状态 |
| --- | --- | --- |
| `docs/sync-contract.md` | 逐实体承诺 | 已冻结（2026-09-15） |
| `docs/sync-invariants.md` | 493 行不变量 | 可用 |
| `docs/library-storage-contract.md` | 路径/扫描/删除 | 可用 |
| `docs/lyrics-alignment.md` | 对齐算法与产物 | 可用 |
| `docs/coverage-gate.md` | 覆盖率门禁 | 可用 |
| `docs/logging.md` | 日志落点 | 可用 |
| `docs/ui-design-tokens.md` | 几何/排版令牌 | 可用（色值按端独立） |

### 8.2 黄金向量的生成

新增 macOS 侧 CLI target `TingFiContractDump`：

- 输入：fixtures 目录（测试音频 + 边界数据）
- 输出：`contract/fixtures/*.json`
- 覆盖 20 类：元数据解析、replaygain、歌词解析、对齐时间轴、排序、名称归一、歌单规则、重复检测、content_hash、路径归一、同步应用（LWW/B1/B2）、EQ 预设、crossfade 包络、时间格式、语言回退…

**这批 JSON 入库**，Windows 侧测试直接读；macOS 侧改行为必须先改向量。

### 8.3 CI 安排

| 阶段 | 内容 |
| --- | --- |
| macOS CI | 跑 Swift 测试 + 重新生成向量并 diff（向量变了必须显式提交） |
| Windows CI | 跑 C# 测试 + 契约测试（读同一批向量） |
| 差分 | 同一 fixture 两端输出 JSON 字段级比对（容差表见 8.4） |

### 8.4 允许差异（显式登记）

| 项 | 容差 | 理由 |
| --- | --- | --- |
| 浮点增益 | ±1e-6 | 运算顺序不同 |
| EQ 频响 | < 0.1 dB | biquad 实现细节 |
| 字体度量 | 不比对 | 平台字体不同 |
| 排序稳定性 | 相同键次序不保证 | 允许 |
| 本地化文案 | 键集合必须一致 | 文案内容按端可微调 |

**除此表外，任何差异都算 bug。**

---

## 9. UI 重写

### 9.1 映射表

| SwiftUI | WinUI 3 |
| --- | --- |
| `View` / `ViewBuilder` | `UserControl` + `DataTemplate` |
| `@Observable` / `ObservableObject` | `ObservableObject` + `[ObservableProperty]` |
| `@Environment` | DI 容器（`IServiceProvider`） |
| `NavigationStack` | `Frame` + `NavigationView` |
| `List` | `ListView`（或 `ItemsRepeater`） |
| `LazyVGrid` | `ItemsRepeater` + `UniformGridLayout` |
| `.sheet` / `.popover` | `ContentDialog` / `Flyout` |
| `MenuBarExtra` | 托盘图标 + 上下文菜单 |
| `NSWindow` | `Microsoft.UI.Xaml.Window` + Win32 互操作 |
| 玻璃/毛玻璃 | Mica（`MicaBackdrop`）/ Acrylic |
| `withAnimation` | Composition `ImplicitAnimations` |

### 9.2 窗口形态

| 窗口 | macOS 对应 | Windows 实现 |
| --- | --- | --- |
| 主窗 | 主 WindowGroup | 标准 Window + 自定义标题栏 |
| 迷你窗 | MacDesktopWindowsManager | 无边框 Window，置顶，可拖拽 |
| 桌面歌词 | MacLyricsOverlay | 透明分层窗口（`WS_EX_LAYERED`） |
| 设置 | Settings scene | 独立 Window（单例） |
| 更新 | MacUpdateWindowController | 独立 Window |

**要点**：多窗共享 ViewModel；主窗与迷你窗互斥显示（照抄 macOS 的守卫逻辑）。

### 9.3 歌词渲染 60 fps

- 文本布局：DirectWrite（`CanvasTextLayout`）
- 逐行变换：Composition `Visual` + `Offset` / `Opacity` 动画
- **禁止**逐帧改 XAML 属性
- 长歌词（200+ 行）做虚拟化：只渲染可视区 ±20 行

**验收**：ETW/帧率面板连续 30 秒 ≥ 58 fps。

### 9.4 视觉

- 令牌：几何/排版直接复用 `ui-design-tokens.md`；色值按 Windows 独立一套（文档已明确允许）
- 系统语义色：用 WinUI 主题资源（`SystemFillColorCriticalBrush` 等），不硬编码
- 强调色：跟随系统（`UISettings.GetColorValue`）
- 深色/浅色/高对比度：三态都要过一遍

### 9.5 高 DPI 与多屏

- Per-monitor DPI v2
- 跨屏拖动时字号/图标重算
- 测试矩阵：100% / 125% / 150% / 200%，双屏不同缩放

### 9.6 快捷键

照抄 `MacKeyboardShortcuts` 的语义，键位按 Windows 习惯重排（Ctrl 替代 Cmd）；提供设置页可改。

### 9.7 本地化

- 8 语言 × 1,431 键 → 脚本生成 `.resw`
- 语言回退链与 macOS 一致（zh-Hant → zh-Hans → en）
- CI 校验：键集合两端一致，缺键即失败

---

## 10. 系统集成

| 能力 | 方案 | 备注 |
| --- | --- | --- |
| 媒体键 / SMTC | `SystemMediaTransportControls`（需 HWND 互操作） | 不要依赖 WebView 桥接 |
| 缩略图工具栏 | `ITaskbarList3.ThumbnailToolbar` | 播放/上一首/下一首 |
| 托盘 | `Shell_NotifyIcon` 或 H.NotifyIcon | 关闭到托盘可配置 |
| 单实例 | `AppInstance.FindOrRegisterForKey` + 激活重定向 | 双击文件只起一个实例 |
| 文件关联 | Inno 写入 per-user 注册表 | Win11 需用户在「默认应用」确认 |
| 拖放 | `AllowDrop` + `DataPackage` | 支持多文件、文件夹 |
| 通知 | `AppNotificationBuilder`（Win App SDK） | 扫描完成/同步完成/睡眠定时 |
| 自动更新 | 自建：检查 feed → 下载 → 校验 SHA256 → 静默安装 | 复用 `UpdateFeedModels` 契约 |
| 崩溃上报 | 本地 dump（WER）默认；可选接入远端 | 默认不上传，隐私优先 |
| 日志 | Serilog，按 subsystem 分文件 | 对齐 `docs/logging.md` 分类 |

**SMTC 注意**：桌面应用直接用 WinRT API 需要 `ISystemMediaTransportControlsInterop` 拿 HWND；不能用 UWP 的静态入口。

---

## 11. 里程碑与验收

| 阶段 | 交付 | 验收判据（唯一） | 退出条件 |
| --- | --- | --- | --- |
| **M0 音频 spike** | 5 个可执行实验 | ① FLAC 整轨 gapless 波形无缝 ② 独占模式比特完美 ③ APE 可播可 seek ④ 设备热插拔不停播 ⑤ 1 万首扫描 < 5 min | 五项全过才继续；任一项不过 → 回到方案层重估 |
| **M1 核心层** | Core + 契约测试骨架 | 黄金向量通过率 100%（除 §8.4 登记项） | — |
| **M2 UI 骨架** | 主窗 + 列表 + 播放条 + 设置 | 能浏览、能播、能切歌 | — |
| **M3 完整播放与 DSP** | gapless / crossfade / EQ / ReplayGain / 倍速 | 与 macOS 曲线/行为逐项对齐 | — |
| **M4 曲库** | 扫描、元数据、封面、歌单、搜索 | 与 macOS 同库产出 100% 一致 | — |
| **M5 同步** | 发现、配对、数据面、歌词接收 | 与 macOS 互同步逐条通过 `sync-contract` | — |
| **M6 集成与发布** | SMTC、托盘、更新、安装包、签名 | 十大成功判据全过 | — |

**M0 是唯一允许失败的阶段**——它失败说明路线要换，比写完 UI 再发现便宜得多。

---

## 12. 风险清单

| # | 风险 | 概率 | 影响 | 应对 |
| --- | --- | --- | --- | --- |
| R1 | 音频管线从零搭，gapless/独占不达标 | 中 | 高 | M0 前置验证；不达标就降级功能并明说 |
| R2 | APE 是新增能力，macOS 无参照 | 高 | 中 | 先做 Windows，另开 macOS 补课任务，避免长期不对称 |
| R3 | Ed25519/X25519 在 BCL 覆盖不足 | 中 | 中 | M0 验证；BouncyCastle 兜底 |
| R4 | DNS-SD 与 macOS mDNSResponder 互操作 | 中 | 高 | M5 前单独 spike，不通则改用直连 IP + 手动配对 |
| R5 | 双桌面同步语义与现有契约冲突 | 高 | 高 | §7.3 加法扩展，先只做数据面 |
| R6 | 双实现分叉 | **高** | 高 | 契约测试进 CI，向量变更需显式提交 |
| R7 | WinUI 3 成熟度坑（窗口/托盘/DPI） | 中 | 中 | 先用最小壳验证，再堆 UI |
| R8 | FFmpeg 体积与 LGPL 合规 | 中 | 中 | 裁剪 + 动态链接 + NOTICE 更新 |
| R9 | 28 万行 UI 重写导致工期失控 | 高 | 高 | 按窗口/页面切片，先做「能听」闭环 |
| R10 | 仓库同时有 macOS 与 Windows 构建 | 低 | 中 | 路径隔离（`windows/`），CI 分流水线 |

---

## 13. 工程规范

### 13.1 仓库

- **同仓 monorepo**：`windows/` 与 Swift 工程并列
- 理由：契约测试与向量必须同仓演进；分仓会让「改 schema 不知道另一端」
- `docs/` 已默认不跟踪（`.gitignore`），规格文件需 `git add -f`

### 13.2 分支与 CI

- 与现有规则一致：功能分支 → 自验 → 合 main
- Windows CI：`dotnet build` + `dotnet test` + 警告零容忍（`TreatWarningsAsErrors`）
- 契约阶段：两端 CI 都跑，任一红则不许合
- 产物：MSI/EXE + 符号包（PDB）存档

### 13.3 版本与发布

- 版本号与 macOS 共用一个（`CHANGELOG` 标注平台）
- tag 打在最终发布提交上（`vX.Y.Z`）
- 发布物：`TingFi-Setup-X.Y.Z.exe` + SHA256 + 更新 feed JSON

### 13.4 质量门禁

- 编译警告零容忍（含 nullable、AOT 分析器）
- 单测覆盖率：Core ≥ 80%，Audio ≥ 70%，UI ≥ 40%
- 契约测试必须 100%（除登记差异）

---

## 14. 待决事项

> 状态：**全部已拍板（2026-12-07）**，终选见 §0.4。本节保留为决策记录。

| # | 事项 | 终选 | 备注 |
| --- | --- | --- | --- |
| **D-1** | APE 与 macOS 不对称 | **两端补** | Windows 先落地，macOS 另开任务；期间契约测试标记为已知不对称 |
| **D-2** | DSD 输出 | **v1 只转 PCM** | DoP 留 v2 |
| **D-3** | 双桌面同步角色 | **Windows 仅数据面** | 内容面（音频文件）v1 只拉不推 |
| **D-4** | Windows 工程位置 | **同仓 `windows/`** | 契约向量同仓演进 |
| **D-5** | 是否先做 M0 spike | **先 spike** | 唯一能证伪路线的动作 |

---

## 附录 A：格式支持矩阵

| 格式 | macOS 现状 | Windows 目标 | 解码路径 |
| --- | --- | --- | --- |
| MP3 | ✅ | ✅ | MF / FFmpeg |
| FLAC | ✅ | ✅ | MF / FFmpeg |
| M4A / AAC | ✅ | ✅ | MF |
| WAV | ✅ | ✅ | MF |
| OGG / Opus | ✅ | ✅ | FFmpeg |
| DSF / DFF | ✅ | ✅ | FFmpeg → PCM |
| **APE** | ❌（仅下载白名单） | ✅（新增） | FFmpeg |
| WavPack / TTA | ❌ | 可选 | FFmpeg |

## 附录 B：数据库表清单

业务 12：`artist` `album` `track` `track_artist` `album_artist_link` `favorite` `play_history` `playlist` `playlist_item` `eq_preset` `eq_band` `eq_settings`

同步 7：`sync_device` `sync_outbox` `sync_cursor` `sync_push_cursor` `sync_playback_carry_state` `sync_pending_change` `sync_peer_file_state`

## 附录 C：参考文档

- `docs/sync-contract.md` — 同步逐实体承诺（需求真相）
- `docs/sync-invariants.md` — 不变量清单
- `docs/sync-matrix.md` — 实体 × 能力矩阵
- `docs/lan-sync-design.md` — 协议与帧设计
- `docs/library-storage-contract.md` — 存储与扫描契约
- `docs/lyrics-alignment.md` — 歌词对齐
- `docs/ui-design-tokens.md` — UI 令牌
- `docs/coverage-gate.md` — 覆盖率门禁
- `docs/logging.md` — 日志规范
- 功能完整度基线（本地文档 feature-completeness-2026-11-23.md，未入库）
