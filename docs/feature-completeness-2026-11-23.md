# QQPlayer 功能完整度评估（2026-11-23）

> 2026-12-03 注：项目已更名 **TingFi**；决策与最新进展以 §7 / §7.1 为准。

> **性质**：分析存档，不是承诺清单。逐条去留见 §7 决策表（决策列留空，逐条拍板后填）。
> **基线**：`main` @ `5db8038`，`MARKETING_VERSION = 2.0.0`（build 88），CHANGELOG 顶条 `[2.0.0] - 2026-11-23`。
> **范围**：只评估「产品功能完整度」，不含性能优化、测试体系、重构等技术债议题。

---

## 1. 结论摘要

1. **护城河很硬**：跟唱练习、中文双源歌词（网易云 eapi + LRCLIB）、Mac↔iPhone 局域网配对同步（E2E 加密 + 分块校验）、MusicBrainz/Discogs 刮削 + 在线搜歌下载闭环 —— 16 款对标产品里**没有一家同时具备**。
2. **短板不在「功能少」，而在三处**：
   - **A 类：宣称有 / 代码在，但没闭环**（ReplayGain 已修、跨端续播默认关；倍速上限 1.0x 于 2026-11-25 判定为设计，不做）→ 口碑风险最大；
   - **B 类：主流及格线缺项**（网络协议、CUE、M3U、评星、scrobble、备份导出、通知）；
   - **C 类：双端不对等**（macOS 有标签编辑/刮削/下载/可视化，iOS 全无 —— 而上架 App Store 的恰恰是 iOS）。
3. **性价比排序**：修 A 类 < 补 B 类 P0 < 结构性升级（网络协议）。

---

## 2. 现状基线

| 项 | 值 |
|---|---|
| 平台 | iOS 18.5+ / macOS，Swift 6 严格并发，SwiftUI |
| 规模 | `QQPlayer/` 下 566 个 Swift 文件、约 12.5 万行 |
| 依赖 | 仅 GRDB + SFBAudioEngine 两个 SPM |
| 音频格式 | mp3 / flac / m4a / wav / ogg / aac / opus / dsf / dff（9 种，可逐项关闭） |
| 双引擎 | native AVAudioEngine（wav/flac/mp3/m4a/aac）+ SFBAudioEngine 回退（ogg/opus/dsf/dff） |
| 本地化 | 8 种：en / es / fr / ja / ko / ru / zh-Hans / zh-Hant |
| 存储 | 本地沙盒，无 iCloud 曲库（已退役） |
| 同步 | 局域网 P2P（Bonjour + 扫码配对 + Ed25519 TOFU），非云同步 |

---

## 3. A 类：宣称有 / 代码在，但没闭环

| 编号 | 问题 | 事实与证据 | 对外表述 | 成本 |
|---|---|---|---|---|
| **A1** | ReplayGain 完全没生效 | 只解析入库：`Services/AudioMetadataParser+FLAC.swift:155,243`、`Services/LibraryIndexer+Parsing.swift:291`、`Models/DatabaseModels.swift:65-68`；播放链 grep `replaygain` = **0**（PlayerEngine / EQManager / SFBAudioEngineManager 全无应用点） | README 4 处宣称「自动音量归一化，听感一致」 | 小-中 |
| **A2**（**不做**） | 倍速上限不是 2.0x，且只在跟唱内 | `Services/KaraokeController.swift:57`：`speedLevels = [0.5…1.0]`；退出跟唱复位 1.0（`:108,122`）；SFB 路径（ogg/opus/dsd）不支持，代码显式复位（`PlayerEngine+PlaybackControl.swift:26-30`） | README「倍速 0.5x–2.0x」 | 小 · **不做**（2026-11-25 拍板） |
| **A3** | gapless 覆盖不全 | 仅 native 路径：`Services/PlayerEngine+AudioScheduling.swift:81-89`；要求前后曲 commonFormat/采样率/声道/交织一致（`Models/PlaybackModels.swift:230-238`）；ogg/opus/dsd 走 SFB 无预排 | README 未提限制 | 中 |
| **A4** | 跨端续播默认关闭（iOS 开关已于 2026-09-15 补齐 `4963e3b`） | `Models/SettingsModels.swift:287`（`= false`）、`Sync/SyncChangeLogApplier.swift:39,62,87-90`；UI：Mac `SyncDataPane.swift:68` + iOS `Views/Utility/SyncSettingsView.swift:110-150`；仅剩默认值待拍板 | README「播放数据随歌同步」 | 小 |
| **A5** | 睡眠定时是内存态 | `Views/Player/PlayerView+PlaybackSupport.swift:22-44`：会话级 Task，重启即丢；无淡出、无「播完当前曲停」 | 未提 | 小 |
| **A6** | 重复检测只有内部去重 | `Services/DatabaseManager+Tracks.swift:112-134`（标题归一 + 元数据可信判定 + 清理陈旧重复）、`DatabaseManager+PlaylistMaintenance.swift:13`；无用户可见的「查找重复」入口 | 未提 | 小-中 |

> A1–A5 的共同点：**用户按宣传语验，会发现「这功能好像没用」**。建议优先处理，或至少把 README 改成如实描述。
>
> **A2 结论（2026-11-25 拍板）**：**不做**。没有人会用快速来听音乐；慢速只是为了学唱歌。倍速上限 1.0x 是跟唱场景的设计，不是缺陷。待办只剩一件事：把 README 的「0.5x–2.0x」改成 0.5x–1.0x。

---

## 4. B 类：功能缺口

难度：小 = 1–3 天；中 = 1–2 周；大 = 2 周以上。市场列 = 对标 16 款产品中的覆盖数。

### P0 — 结构性缺口

| 编号 | 缺口 | 现状 | 市场 | 难度 | 说明 |
|---|---|---|---|---|---|
| **B1** | SMB / WebDAV / DLNA-UPnP / NAS 接入 | 全仓 0 命中；唯一网络通道是自家局域网同步 | 移动 4–5/10、桌面 3/6 | 中-大 | 本地播放器与流媒体 App 的分水岭；建议先做一个协议（SMB 或 WebDAV 覆盖 NAS 绝大多数场景） |
| **B2** | CUE 分轨 / 整轨 | `cue` / `Cuesheet` 源码 0 命中 | 桌面 3/6、移动 2/10 | 中 | 发烧圈整轨 FLAC 硬需求 |
| **B3** | M3U / M3U8 导入导出 | `m3u` 0 命中 | 9/16 | 小 | 歌单模型已成熟，纯打通 |
| **B4** | 用户可见的重复检测工具 | 见 A6，内部逻辑已有 | 桌面 4/6、**移动 0** | 小-中 | 做成工具页即可；移动端蓝海 |
| **B5** | iOS 端标签写回 | `Services/TagWriterService.swift:82` 已存在，UI 只在 `Mac/MacTagEditorView.swift:20-25` | Doppler 有；桌面 4/6 | 中 | 与刮削天然配套 |

### P1 — 完整度补课

| 编号 | 缺口 | 现状 | 市场 | 难度 | 说明 |
|---|---|---|---|---|---|
| **B6** | 智能歌单规则化 | `Services/SmartPlaylistStore.swift:22`：仅 `recentAdded / recentPlayed / topPlayed / decades` 4 类固定 | 桌面 5/6 | 中 | 缺规则表达式与条件编辑器（按标签/年份/BPM/评星） |
| **B7** | ~~评星（rating）~~ **❌ 已否决** | 全仓无 rating 字段，只有收藏表 `Models/DatabaseModels.swift:97-101` | 桌面 6/6 | 小-中 | **不做**（2026-12-01 拍板、2026-12-02 复核维持）：单机版无众包评分场景，个人标记无使用习惯；影响排序/智能歌单/统计，但不再排期 |
| **B8** | 播放统计页 / 历史时间线 | `play_history` 表存在（`DatabaseModels.swift:135-146`），但只有聚合式「最近播放 / 常听排行」 | 5/10、5/6 | 小-中 | 无独立历史页、无统计图表、无 Track.playCount 字段 |
| **B9** | Last.fm scrobbling | `Services/LastFMClient.swift:92,119` 只有 `artist.gettoptracks` / `artist.getsimil`（推荐用），无 auth / `track.scrobble` | 11/16 | 小 | 生态位标配，接一次就完事 |
| **B10** | 备份 / 整库导出 | 无用户级导出；`backup` 仅指迁移安全副本 | Flacbox / Evermusic / Swinsian 等有 | 小-中 | 买断制用户对「数据带得走」极敏感 |
| **B11** | 本地通知 | `UserNotifications` 0 命中 | 普遍 | 小 | 睡眠定时结束、扫描完成、同步完成、歌词对齐完成目前全静默 |

> 2026-12-03 交付状态：B6 / B8 / B9 / B10 / B11 已交付（2.5.0–2.7.0）；B7 不做。

### P2 — 加分项（可选）

| 编号 | 缺口 | 现状 | 市场 | 难度 | 备注 |
|---|---|---|---|---|---|
| **B12** | Crossfade 交叉淡化 | 全仓 0 命中 | 3/10、4/6 | 中 | 与 gapless 二选一即可，不必都做 |
| **B13** | 网络电台 / 播客 | `Radio` / `Podcast` / `RSS` 0 命中 | 电台 10/16、播客 1/16 | 中 | Icecast/Shoutcast 接入成本不高 |
| **B14** | 空间音频 / Atmos | `spatial` / `Atmos` 0 命中 | 3/16 | 中 | **不做**（2026-12-08 大象拍板：无 Atmos 源，收益低） |
| **B15** | 文件夹视图 | `folderView` 0 命中 | 多数桌面端有 | 中 | **不做**（2026-12-08 大象拍板：不需要按文件夹找歌，专辑/艺人/歌单足够） |
| **B16** | 多库 / 多根目录 | 已退役为单根（`SettingsModels.swift:193,216`） | 桌面 2/6 | 中 | **不做**（2026-12-08 大象拍板：维持单根，不再恢复多库） |
| **B17** | 排序 / 过滤维度 | 排序 9 种（缺专辑、年份、时长、播放次数）；过滤仅格式 | — | 小 | 低垂果实 |
| **B18** | 自定义排序保存 | 无 | 桌面普遍 | 小-中 | 与 B17 一起做 |
| **B19** | AB 循环全局化 | 现有 AB 循环仅在跟唱内、按歌词行号（`KaraokeController.swift:26-27`） | — | 小-中 | 可扩展为任意时间点 + 播放器通用 |

> 2026-12-03 交付状态：B12 进行中（批 1–3 已随 2.7.0 发布）；B17 已完成（2.6.0）；B13 拆分为网络电台（搁置）/ 播客（不做）；其余未动。

---

## 5. C 类：双端不对等（macOS 有 / iOS 无）

| 编号 | 能力 | macOS | iOS | 证据 |
|---|---|---|---|---|
| **C1** | 标签编辑写回（含重命名模板） | ✅ | ❌ | `Mac/MacTagEditorView.swift:18-25` —— **iOS 端不做**（2026-12-08） |
| **C2** | 批量刮削（MusicBrainz / Discogs / 封面） | ✅ | ❌ | `Services/ScrapeBatchService.swift:389` —— **iOS 端不做**（2026-12-08） |
| **C3** | 在线搜歌下载（网易云 / 歌曲海） | ✅ | ❌ | `Mac/MacOnlineSearchView+SearchDownload.swift:82-100` —— **iOS 端不做**（2026-12-08） |
| **C4** | 可视化 / 频谱 | ✅ | ❌ | `Mac/MacVisualizerView.swift`、`Mac/MacSpectrumAnalyzer.swift` |
| **C5** | 推荐设置 / 快捷键设置 | ✅ | ❌ | `Mac/MacSettingsCatalog.swift:38-48`（iOS 仅 5 页设置） |
| **C6** | 播放位置同步开关 | ✅ | ❌ | `Mac/SyncDataPane.swift:68` |
| **C7** | 小组件规格 | 桌面有组件 | 仅 `systemMedium`，无播放按钮 | `PlayerWidget/PlayerWidget.swift:236`、`PlaylistWidget.swift:254` |

> 上架 App Store 的是 iOS 端，而它恰是功能最弱的一端 —— 建议把 C 类当成一条独立产品线。

---

## 6. D 类：分发与体验基建

| 编号 | 项 | 现状 | 影响 | 难度 |
|---|---|---|---|---|
| **D1** | macOS 状态栏常驻控件 | 无 `MenuBarExtra` / `NSStatusItem`（主菜单命令 `QQPlayerMacApp.swift:278` 不算） | 桌面播放器常见诉求 | 小-中 |
| **D2** | 自动更新 | 无 Sparkle（`SPUStandardUpdaterController` 0 命中，SPM 仅 GRDB + SFBAudioEngine） | 桌面版只能手动换包 | 中 |
| **D3** | macOS 沙盒 / 签名公证 | entitlements 无 `app-sandbox`；`scripts/build-app.sh` 无 codesign/notarytool | 无法上 Mac App Store，也影响 Gatekeeper 体验 | 中-大 | **沙盒不做**（2026-12-08：不上 MAS 就不做，本地曲库扫描与沙盒冲突） |
| **D4** | 分享扩展类型覆盖 | 显式 mp3/wav/文件夹/fileURL（`Share/ShareViewController.swift:78-103`） | 其它格式可能漏收 | 小 |
| **D5** | 文档与实现不一致 | 见下表 | 信任成本 | 小 |

### D5 明细：README 与代码不一致

| # | README 说法 | 代码事实 |
|---|---|---|
| 1 | 「ReplayGain 自动音量归一化」（4 处） | 仅解析入库，播放链无应用（A1） |
| 2 | 「倍速 0.5x–2.0x」 | 实际 `[0.5…1.0]`（A2 已判定为设计，按 1.0x 口径改 README） |
| 3 | 「5 语言本地化」 | 实际 8 种 lproj（en/es/fr/ja/ko/ru/zh-Hans/zh-Hant） |
| 4 | 「10 段常用预设」 | 内置 7 套预设（`BuiltinEQPresets.swift:7-14`） |
| 5 | 功能章节未标注「仅 macOS」 | 标签编辑 / 刮削 / 在线下载 / 可视化 / 推荐设置均为 macOS 专属（C1–C5） |

---

## 7. 决策表（逐条拍板；2026-12-03 按实际进展回填）

决策列取值：`做`（待做） / `已完成` / `进行中` / `不做` / `搁置` / `待定`。证据见 §7.1。

| 编号 | 项目 | 类别 | 难度 | 建议 | 决策 |
|---|---|---|---|---|---|
| A1 | ReplayGain 接入播放链 | A | 小-中 | 优先做 | **已完成**（2026-11-23 `fe6558b`：播放链落地 + 后台补算，经 EQManager 统一增益） |
| A2 | 变速放开到 2.0x 并与跟唱解耦 | A | 小 | 优先做 | **不做**（2026-11-25：快速播放无使用场景，慢速只为学唱，1.0x 上限是设计） |
| A3 | gapless 覆盖 SFB 路径 / 格式不一致 | A | 中 | 做 | **已完成**（2026-12-02 `9a2c19b`：macOS SFB 预排；格式不兼容按设计回退普通切歌） |
| A4 | 跨端续播默认开 + iOS 开关 | A | 小 | 优先做 | **已完成**（iOS 开关 2026-09-15；「默认开」2026-11-25 已合入） |
| A5 | 睡眠定时持久化 + 淡出 / 播完停 | A | 小 | 做 | **已完成**（2026-12-02 `fc1022e`：统一双端 SleepTimerController，持久化/淡出/播完当前曲停） |
| A6 | 用户可见重复检测工具（同 B4） | A/B | 小-中 | 做 | **已完成**（随 B4 交付，2.5.0） |
| B1 | SMB / WebDAV / DLNA / NAS | B0 | 中-大 | 先做一个协议 | 待定 |
| B2 | CUE 分轨 / 整轨 | B0 | 中 | 做 | 待定 |
| B3 | M3U / M3U8 导入导出 | B0 | 小 | 做 | **已完成**（2.5.0：双端导入导出，兼容 EXTINF 与 CR/LF 混排） |
| B4 | 重复检测工具页 | B0 | 小-中 | 做 | **已完成**（2.5.0：扫描 + 集中列表；macOS 勾选清理走废纸篓，iOS 只读） |
| B5 | iOS 标签写回 | B0 | 中 | 做 | 待定 |
| B6 | 智能歌单规则化 | B1 | 中 | 做 | **已完成**（2.7.0：自定义智能歌单，双端编辑器，规则 JSON 保存） |
| B7 | 评星 rating | B1 | 小-中 | 做 | **不做**（2026-12-01 拍板、2026-12-02 复核维持：单机版无众包评分场景，个人标记亦无使用习惯；待规则化智能歌单确有需要时再议） |
| B8 | 播放统计页 / 历史时间线 | B1 | 小-中 | 做 | **已完成**（2.7.0：统计页 + 历史时间线 + 排行榜/筛选） |
| B9 | Last.fm scrobble | B1 | 小 | 做 | **已完成**（2.7.0：签名 API + 授权 + 离线队列） |
| B10 | 备份 / 整库导出 | B1 | 小-中 | 做 | **已完成**（2.5.0 导出；2.7.0 v2 备份恢复/导入合并） |
| B11 | 本地通知 | B1 | 小 | 做 | **已完成**（2.7.0：睡眠定时/扫描/同步/歌词对齐四类） |
| B12 | Crossfade | B2 | 中 | 二选一 | **进行中**（批 1–3 随 2.7.0 发布；批 4 B1a 解码源调度已合入 main `7a98ea4`，B1b 接线 + pause/resume 未派；真机听感矩阵待验收） |
| B13 | 网络电台 | B2 | 中 | 待定 | **搁置**（2026-12-03 大象：以后再想；如重启只做最小版=手动 URL + 收藏，不做内置目录） |
| B13b | 播客 | B2 | 中-大 | 不做 | **不做**（2026-12-03 大象拍板：播客不一定是音乐，品类不同，与本地曲库模型冲突） |
| B14 | 空间音频 | B2 | 中 | 不做 | **不做**（2026-12-08：无 Atmos 源） |
| B15 | 文件夹视图 | B2 | 中 | 不做 | **不做**（2026-12-08 大象：不需要按文件夹找歌） |
| B16 | 多库 / 多根 | B2 | 中 | 不做 | **不做**（2026-12-08：维持单根） |
| B17 | 排序 / 过滤维度扩展 | B2 | 小 | 做 | **已完成**（2.6.0：按播放次数排序 + 格式/采样率/年代/次数单选筛选，先筛后排） |
| B18 | 自定义排序保存 | B2 | 小-中 | 待定 | 待定 |
| B19 | AB 循环全局化 | B2 | 小-中 | 待定 | 待定 |
| C1 | iOS 标签编辑 | C | 中 | 不做 | **不做**（2026-12-08 大象：主要在 Mac 管库，iOS 重交互收益低） |
| C2 | iOS 批量刮削 | C | 中 | 不做 | **不做**（2026-12-08 同上） |
| C3 | iOS 在线搜歌下载 | C | 中-大 | 不做 | **不做**（2026-12-08 同上） |
| C4 | iOS 可视化 / 频谱 | C | 小-中 | 待定 | 待定 |
| C5 | iOS 推荐 / 快捷键设置 | C | 小 | 待定 | 待定 |
| C6 | iOS 续播开关 | C | 小 | 做 | **已完成**（iOS 开关 2026-09-15；默认开随 A4 于 2026-11-25 合入） |
| C7 | 小组件多尺寸 + 播放按钮 | C | 小-中 | 做 | **已完成**（2.6.0 中尺寸播控；2.7.0 小/大尺寸） |
| D1 | macOS 状态栏控件 | D | 小-中 | 待定 | 待定 |
| D2 | Sparkle 自动更新 | D | 中 | 做 | **已接入**（2026-12-04 合入 main `b108eca3`+`c95f1006`，CI 全绿；待一次正式发版验证 appcast → 下载 → 安装链路） |
| D3 | macOS 沙盒 / 签名公证 | D | 中-大 | 不做沙盒 | **签名+公证已完成**；**App Sandbox 不做**（2026-12-08：不上 MAS） |
| D4 | 分享扩展类型覆盖 | D | 小 | 做 | 待定 |
| D5 | README 与实现对齐 | D | 小 | 优先做 | **部分完成**（倍速/语言说法已对齐；「10 段预设」「仅 macOS」标注待核） |

### 7.1 2026-12-03 进展快照

**已交付（有版本 / 提交证据）**
- 2026-11-23：A1 ReplayGain 播放链落地（`fe6558b`）。
- 2026-11-25：A4 跨端续播「默认开」合入。
- 2026-12-02：A3 macOS SFB 路径无缝预排（`9a2c19b`）；A5 统一睡眠定时器（持久化/淡出/播完停，`fc1022e`）。
- 2026-12-03：B12 批 4 B1a（DecodedTrackSource + 解码源流水线调度）已合入 main（`7a98ea4`）。
- 2.5.0（12-02）：B3 M3U 导入导出、B4/A6 重复检测、B10 整库导出。
- 2.6.0（12-02）：B17 排序/筛选、C7 中尺寸小组件播控、切歌跳过开头静音。
- 2.7.0（12-03，tag `v2.7.0` = `a73bc00`，Release 双架构公证 DMG）：B6 自定义智能歌单、B8 统计页、B9 Last.fm、B10 v2 备份恢复、B11 本地通知、C7 小/大尺寸、B12 交叉淡化批 1–3。

**进行中 / 待验收**
- B12 批 4：B1a（DecodedTrackSource + 解码源调度）已合入 main（`7a98ea4`）；B1b（接线 + pause/resume）未派。
- 交叉淡化真机听感矩阵：macOS 蓝牙 / 外接声卡、暂停恢复、手动切 0.4s —— 待大象验收。
- 跳过静音：1 小时整轨未验；已知限制 ogg / opus / dsf / dff 与 iOS 26 以下不支持。

**已拍板不做 / 搁置**
- 播客：不做（2026-12-03 大象：播客不一定是音乐，品类不同）。
- 网络电台：搁置（2026-12-03 大象：以后再想）；如重启只做最小版。
- 评分 B7、变速放开 A2：不做（维持原判）。

**仍未排期（候选）**
- **2026-12-08 定下的优先级**：① **B2 CUE 分轨**（最重要）→ ② **B1 网络曲库 SMB/WebDAV**（不是所有人 macOS 空间都够）→ ③ **D1 macOS 状态栏控件** → ④ **D5/D4 收尾** → ⑤ **采样率匹配** → ⑥ **B18 自定义排序保存 / B19 AB 循环全局化**。
- 结构性：B1 SMB 或 WebDAV（先选一个协议）、B2 CUE。
- ~~跨端补齐：B5、C1、C2~~ → C1/C2 已拍板不做（2026-12-08）；B5（iOS 标签写回）随 C1 一并不做。
- 其余待定：B14 空间音频、B16 多库、C3–C5、D1 / D2 / D4、D5 收尾。
- 对标补充（2026-12-01 调研）：**采样率匹配 = 做**（2026-12-08 定，去一层重采样，对所有用户成立）；**独占输出 = 不做**（2026-12-08：只对外接 DAC + 原生采样率曲目成立，且与 EQ/变速冲突）；其余待定：macOS 歌单独立窗口、多碟合并 + 封面搜索、封面主色主题、声学相似度电台、DSP / Audio Units、正则批量标签编辑、Handoff / 文件关联。

---

## 8. 参考路线（仅供参考，不预设结论）

> 2026-12-03 进度：2.1 的 A1 / A4 已完成，只剩 D5 收尾；2.2 除 B7（不做）外全部交付；3.0 仅 B6 完成，B1 / C1 / C2 / B2 未动。

| 阶段 | 内容 | 目标 |
|---|---|---|
| 2.1 修诚实性 | A1 / A4 / D5（A2 已拍板不做，仅需 README 改口） | 宣传语逐条可验，零新功能 |
| 2.2 补及格线 | B3 / B4 / B17 / B7 / B8 / B9 / B11 / B10 | 体验「像成品」 |
| 3.0 结构性升级 | B1 → C1/C2 → B2 / B6 | 从「自家生态播放器」变成「本地曲库播放器」 |

**建议明确不做**：卷积 / 房间校正、MQA、多声道、Sonic 分析 —— 成本高、受众窄，护城河不在这里。

---

## 附录 A：代码侧全量体检表

图例：✅ 已实现 ｜ 🟡 部分 / 受限 ｜ ❌ 没有。以下结论基于 `2.0.0` 检出（历史快照；最新状态以 §7 / §7.1 为准）。

### A.1 播放引擎

| 维度 | 现状 | 证据 | 备注 |
|---|---|---|---|
| gapless | ✅ | `Services/PlayerEngine.swift:112-117`；`PlayerEngine+AudioScheduling.swift:81-83` | 仅 native；前后曲格式需一致（`PlaybackModels.swift:230-238`） |
| crossfade | ❌ | 全仓 0 命中 | |
| 变速 | 🟡 | `KaraokeController.swift:57`；`PlayerEngine+PlaybackControl.swift:16-24` | 仅跟唱；上限 1.0x；SFB 不支持 |
| 变调 | ❌ | `PlayerEngine.swift:107` 注释：pitch 保持 0 | 无独立控件 |
| EQ | ✅ | `Services/EQManager.swift:78,85`；`BuiltinEQPresets.swift`；`GraphicEQCodec.swift:23` | 双端；SFB 路径也挂 EQ |
| ReplayGain | 🟡 | 见 A1 | 只有数据，没有生效 |
| 空间音频 | ❌ | 0 命中 | |
| AirPlay / 路由切换 | ✅ | `Views/Player/PlayerUtilityViews.swift:4-10`；`PlayerEngine+AudioSessionEvents.swift:42` | |
| 后台播放 | ✅ | `Info.plist` UIBackgroundModes=audio | |
| CarPlay | ✅ | `CarPlaySceneDelegate.swift:133` 起，43 文件 | 含歌词 / 自动歌单 |

### A.2 曲库

| 维度 | 现状 | 证据 | 备注 |
|---|---|---|---|
| 扫描 | ✅ | `Services/LibraryIndexer+Parsing.swift` | iOS 下拉全库重扫 |
| 文件监听 | 🟡 | `Mac/MacFolderMonitor.swift:28`（FSEventStream） | 仅 macOS |
| 标签读取 | ✅ | `AudioMetadataParser+Basic.swift:64`、`+FLAC.swift` | |
| 标签写回 | 🟡 | `Services/TagWriterService.swift:82`；`Mac/MacTagEditorView.swift:20-25` | 仅 macOS |
| CUE 分轨 | ❌ | 0 命中 | |
| 重复检测 | 🟡 | `DatabaseManager+Tracks.swift:112-134` | 无用户入口 |
| 封面管理 | 🟡 | `ArtworkManager.swift`、`ArtworkCache.swift`；歌单自定义封面 `PlaylistDetailScreen+CustomCover.swift` | Album 无 cover 字段，封面只能来自曲目或标签 |
| 多库 / 多根 | 🟡 | `SettingsModels.swift:216` 单根；`:193` 多根已退役 | |
| 搜索 | ✅ | `SearchView.swift`、`MacSearchAnythingLayer.swift` | |
| 评星 | ❌ | 无 rating 字段 | |

### A.3 播放列表

| 维度 | 现状 | 证据 | 备注 |
|---|---|---|---|
| 手动歌单 | ✅ | `DatabaseManager+Playlists.swift:15` | |
| 智能歌单 | 🟡 | `SmartPlaylistStore.swift:22` | 4 类固定 |
| M3U / M3U8 | ❌ | 0 命中 | |
| 拖拽排序 | ✅ | `PlaylistDetailScreen.swift:256`；`MacQueuePanelView.swift:75` | |
| 跨端同步 | ✅ | `Sync/` 88 文件；`SyncDataSyncModels.swift:28-33` | 局域网 P2P |

### A.4 网络与流媒体

| 维度 | 现状 | 证据 |
|---|---|---|
| SMB / WebDAV / DLNA / UPnP / NAS | ❌ | 0 命中 |
| HTTP 直链 / URL 流播 | ❌ | 无 AVPlayer / remoteURL |
| 播客 / RSS / 网络电台 | ❌ | 0 命中 |
| 云盘 / iCloud 曲库 | ❌ | 已退役 |
| 实际网络能力 | ✅ | 局域网同步；macOS 在线搜歌下载；歌词源；刮削 |

### A.5 系统集成

| 维度 | 现状 | 证据 | 备注 |
|---|---|---|---|
| 小组件 | 🟡 | `PlayerWidget/PlayerWidget.swift:236`、`PlaylistWidget.swift:254` | 仅 systemMedium，无播放按钮 |
| Live Activity | ❌ | 0 命中 | |
| 锁屏 / 控制中心 | ✅ | `PlayerEngine+NowPlaying.swift` | |
| Siri / App Intents | ✅ | `AppIntents/` 8 个意图 | |
| Shortcuts | ✅ | 同 App Intents | |
| Handoff | ❌ | 0 命中 | |
| Apple Watch | ❌ | 无 watch target | |
| Files 导入 | ✅ | `MusicFilePicker.swift:12` | |
| 分享接收 | ✅ | `Share/ShareViewController.swift:78-103` | 类型白名单偏窄 |
| Spotlight | ✅ | `SpotlightLibraryIndexer.swift:60,80` | |
| 通知 | ❌ | `UserNotifications` 0 命中 | |

### A.6 其它易漏项

| 维度 | 现状 | 证据 |
|---|---|---|
| 睡眠定时 | 🟡 | `PlayerView+PlaybackSupport.swift:22-44`（内存态） |
| 淡入淡出 | ❌ | 0 命中 |
| 播放速度记忆 | ❌ | 退出跟唱恢复 1.0 |
| AB 循环 | 🟡 | `KaraokeController.swift:26-27`（按歌词行号） |
| 歌词编辑 | ❌ | 0 命中 |
| 标签批量编辑 | ❌ | 仅 macOS 批量刮削 |
| 文件夹视图 | ❌ | 0 命中 |
| 专辑艺术家分组 | ✅ | `DatabaseModels.swift:26`、`LibraryIndexer+Parsing.swift:248-254` |
| 合辑 / 多碟 | 🟡 | 多碟分节有（`AlbumViews+AlbumDetail.swift:39-43`）；无 compilation 字段 |

### A.7 独有能力（护城河，勿丢）

- 跟唱模式：`KaraokeController.swift`、`Views/Player/KaraokeControlBar.swift`
- 歌词语音对齐（Apple SpeechAnalyzer，需 iOS/macOS 26）：`Services/LyricsAlignment/*`
- 双源在线歌词 + 7 天缓存：`Services/LyricsManager.swift:26`、`NeteaseLyricsProvider.swift:232`
- 局域网同步：`Sync/`
- 在线搜歌下载 + 批量刮削：macOS
- 端上 AI 生成歌单（Foundation Models，iOS 26+）：`AppIntents/FoundationModels/MixGenerator.swift`

---

## 附录 B：竞品功能矩阵

`✅` 官方确认 ｜ `🟡` 部分 / 存疑 ｜ `❌` 官方明确没有或未见 ｜ `✳` 推断（官方页未直接列出）

### B.1 移动端（10 款）

| 功能 | Doppler | Marvis | Cs Music | Flacbox | Evermusic | VOX | VLC | Neutron | f2k mobile | Plexamp | 有/10 |
|---|---|---|---|---|---|---|---|---|---|---|---|
| Gapless | 🟡 | 🟡 | 🟡 | 🟡 | ✅ | ✅ | 🟡 | ✅ | ✅ | ✅ | 5 |
| Crossfade | ❌ | ❌ | ❌ | 🟡 | ✅ | 🟡 | ❌ | ✅ | 🟡 | ✅ | 3 |
| 变速/变调 | ❌ | ❌ | ❌ | ✅ | 🟡 | ❌✳ | ✅ | ✅ | ❌ | ❌ | 3 |
| EQ / DSP | ❌ | ❌ | 🟡 | ✅ | ✅ | ✅ | 🟡 | ✅ | ✅ | ✅ | 6 |
| ReplayGain | ❌ | ❌ | ❌ | ✅ | ✅ | ❌ | ❌ | 🟡 | ✅ | ✅ | 4 |
| 空间音频 | ✅ | 🟡 | ❌ | 🟡 | 🟡 | 🟡 | ✅ | ❌ | ❌ | ❌ | 2 |
| DSD | ❌ | ❌ | ❌ | ✅ | 🟡 | ✅ | 🟡 | ✅ | 🟡 | ❌✳ | 3 |
| AirPlay | ✅ | ✅ | ✅ | ✅ | ✅ | 🟡 | ✅ | 🟡 | 🟡 | ✅ | 7 |
| 标签写回 | ✅ | ❌ | ❌ | 🟡 | 🟡 | ❌ | ❌ | 🟡 | 🟡 | ❌ | 1 |
| CUE 分轨 | ❌ | ❌ | ❌ | 🟡 | ❌ | ❌ | ✅ | ✅ | 🟡 | 🟡 | 2 |
| 重复检测 | ❌ | ❌ | ❌ | ❌ | ❌ | ❌ | ❌ | ❌ | ❌ | ❌ | 0 |
| 多库/多源 | ❌ | ❌ | ❌ | ✅ | ✅ | ✅ | ❌ | 🟡 | 🟡 | ✅ | 4 |
| 智能歌单规则 | 🟡✳ | 🟡✳ | 🟡 | 🟡✳ | 🟡✳ | ❌ | ❌ | ❌ | 🟡✳ | ✅ | 1 |
| 评星/收藏 | 🟡 | ✅ | ✅ | 🟡 | 🟡 | ❌ | ❌ | ✅ | 🟡 | ✅ | 4 |
| 播放统计 | ✅ | ✅ | ✅ | 🟡 | 🟡 | ❌ | ❌ | ✅ | 🟡 | ✅ | 5 |
| SMB/FTP/SFTP | 🟡 | ❌ | ❌ | ✅ | ✅ | ❌ | ✅ | ✅ | 🟡 | ❌ | 4 |
| WebDAV | ❌ | ❌ | ❌ | ✅ | ✅ | ❌ | ❌ | ✅ | ❌ | ❌ | 3 |
| DLNA/UPnP | ❌ | ❌ | ❌ | ✅ | ✅ | ❌ | ✅ | ✅ | ✅ | ❌ | 5 |
| NAS/网络盘 | 🟡 | ❌ | ❌ | ✅ | ✅ | ❌ | ✅ | ✅ | 🟡 | ✅ | 5 |
| 云盘 | 🟡 | ❌ | ❌ | ✅ | ✅ | ✅ | ✅ | 🟡 | 🟡 | 🟡 | 5 |
| 网络电台 | ❌ | ✅ | 🟡 | 🟡 | 🟡 | ✅ | ✅ | ✅ | ✅ | 🟡 | 5 |
| 播客 | ❌ | ❌ | ❌ | ❌ | ❌ | ❌ | 🟡 | ❌ | ❌ | ❌ | 0 |
| 流媒体接入 | ❌ | ✅ | ✅ | ✅ | ✅ | ✅ | 🟡 | 🟡 | ❌ | ✅ | 6 |
| CarPlay | ✅ | 🟡✳ | 🟡✳ | ✅ | ✅ | ✅ | ✅ | ❌✳ | 🟡✳ | ✅ | 6 |
| 主屏/锁屏小组件 | ✅ | ✅ | ❌ | ✅ | ✅ | 🟡 | ❌ | ❌ | ❌ | ✅ | 5 |
| Live Activity | ❌✳ | 🟡✳ | ❌ | 🟡✳ | 🟡✳ | ❌ | ❌ | ❌ | ❌ | 🟡✳ | 0 |
| Siri | ✅ | 🟡 | ❌ | 🟡 | 🟡 | ❌ | 🟡 | ❌ | ❌ | 🟡 | 1 |
| Shortcuts | 🟡 | 🟡 | ❌ | 🟡 | 🟡 | ❌ | ❌ | ❌ | ❌ | 🟡 | 0 |
| Apple Watch | ❌ | ❌ | ❌ | 🟡 | 🟡 | 🟡 | ❌ | ❌ | ❌ | 🟡 | 0 |
| Handoff/续播 | ❌ | ❌ | ❌ | ❌ | ❌ | ❌ | ❌ | ❌ | ❌ | ❌ | 0 |
| Files/分享导入 | ✅ | ❌ | ❌ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ❌ | 7 |
| MusicBrainz/Discogs | ❌ | ❌ | ❌ | 🟡 | 🟡 | ❌ | ❌ | ❌ | ❌ | ❌ | 0 |
| 封面自动获取 | ✅ | 🟡 | ✅ | ✅ | ✅ | ✅ | 🟡 | ✅ | 🟡 | ✅ | 7 |
| 多源歌词 | ❌ | 🟡 | ✅ | ✅ | ✅ | ❌ | ❌ | ✅ | 🟡 | ✅ | 4 |
| Last.fm scrobble | ✅ | ✅ | 🟡 | ✅ | ✅ | ✅ | ❌ | 🟡 | 🟡 | ✅ | 6 |
| 睡眠定时 | 🟡✳ | 🟡✳ | ❌ | ✅ | ✅ | 🟡 | ✅ | ✅ | ✅ | ✅ | 6 |
| 备份/导出 | ✅ | ❌ | ❌ | ✅ | ✅ | ❌ | ❌ | 🟡 | ❌ | ❌ | 3 |
| M3U 导入导出 | ❌ | ❌ | ❌ | ✅ | ✅ | 🟡 | ✅ | ✅ | ✅ | 🟡 | 5 |
| 媒体键/全局快捷键 | 🟡 | 🟡 | ❌ | ✅ | ✅ | ✅ | 🟡 | 🟡 | ❌ | ✅ | 4 |
| 自动更新 | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | 10 |

### B.2 桌面端（6 款）

| 功能 | Swinsian | Audirvana | Roon | foobar2000 | JRiver | Apple Music | 有/6 |
|---|---|---|---|---|---|---|---|
| Gapless | ✅ | ✅ | ✅ | ✅ | ✅ | 🟡✳ | 5 |
| Crossfade | ❌ | 🟡✳ | ✅ | ✅ | ✅ | ✅ | 4 |
| 变速/变调 | ❌ | ❌ | ❌ | 🟡 | 🟡 | ❌ | 0 |
| EQ / DSP | ✅ | ✅ | ✅ | ✅ | ✅ | 🟡 | 5 |
| ReplayGain | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | 6 |
| 空间音频 | ❌ | ❌ | 🟡 | ❌ | ❌ | ✅ | 1 |
| DSD | ✅ | ✅ | ✅ | 🟡 | ✅ | ❌ | 4 |
| AirPlay | ✅ | 🟡✳ | ✅ | 🟡 | 🟡✳ | ✅ | 3 |
| 标签写回 | ✅ | 🟡✳ | 🟡 | ✅ | ✅ | ✅ | 4 |
| CUE 分轨 | ✅ | 🟡✳ | 🟡✳ | ✅ | ✅ | ❌ | 3 |
| 重复检测 | ✅ | 🟡✳ | 🟡✳ | ✅ | ✅ | ✅ | 4 |
| 多库/多源 | 🟡 | 🟡 | ✅ | 🟡 | ✅ | ❌ | 2 |
| 智能歌单 | ✅ | ✅ | 🟡 | ✅ | ✅ | ✅ | 5 |
| 评星/收藏 | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | 6 |
| 播放统计 | ✅ | 🟡 | ✅ | ✅ | ✅ | ✅ | 5 |
| SMB/FTP/SFTP | ❌ | 🟡 | ✅ | ✅ | 🟡 | ❌ | 2 |
| WebDAV | ❌ | ❌ | 🟡✳ | 🟡 | ❌ | ❌ | 0 |
| DLNA/UPnP | ❌ | ✅ | 🟡 | ✅ | ✅ | ❌ | 3 |
| NAS | ❌ | 🟡 | ✅ | ✅ | ✅ | ❌ | 3 |
| 云盘 | ❌ | 🟡 | 🟡 | 🟡 | 🟡 | ✅ | 1 |
| 网络电台 | ❌ | ✅ | ✅ | ✅ | ✅ | ✅ | 5 |
| 播客 | ✅ | ❌ | ❌ | 🟡 | 🟡 | ❌ | 1 |
| 流媒体接入 | ❌ | ✅ | ✅ | 🟡 | 🟡 | ✅ | 3 |
| 标签/元数据刮削 | ❌ | 🟡✳ | 🟡 | 🟡 | 🟡 | ❌ | 0 |
| 封面自动获取 | ✅ | 🟡 | ✅ | ✅ | ✅ | ✅ | 5 |
| 多源歌词 | ❌ | 🟡 | ✅ | 🟡 | ✅ | ✅ | 3 |
| Last.fm | ✅ | ✅ | ✅ | ✅ | ✅ | ❌ | 5 |
| 睡眠定时 | 🟡 | 🟡 | ✅ | ✅ | ✅ | ✅ | 4 |
| 备份/导出 | ✅ | 🟡 | ✅ | 🟡 | ✅ | 🟡 | 3 |
| M3U | ✅ | ✅ | 🟡 | ✅ | ✅ | 🟡 | 4 |
| 媒体键/快捷键 | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | 6 |
| 自动更新 | 🟡 | ✅ | ✅ | 🟡 | ✅ | ✅ | 4 |

### B.3 分组结论

- **移动端及格线**只有 4 项：自动更新（10/10）、文件/分享导入（7/10）、封面获取（7/10）、AirPlay（7/10）。其余靠差异化。
- **桌面端及格线**明显更高：ReplayGain 6/6、评星 6/6、媒体键 6/6、gapless 5/6、EQ 5/6、智能歌单 5/6、统计 5/6、封面 5/6、Last.fm 5/6。
- **高端差异化**：空间音频（3/16）、DSD 原生、卷积/房间校正、DSP 推流仍 gapless（Neutron 独有）、标签写回+正则批量（4 家）。

---

## 附录 C：方法与不确定性

- 代码侧：全仓只读 grep + 读实现，结论带 `路径:行号`；未运行构建或测试。
- 竞品侧：以官方特性页 / FAQ / 官方博客为主；约 12 格标 `✳` 为推断。
- 「重复检测 0 家」「播客 0 家」等零值只代表**官方页未当作卖点**，不代表底层不支持（foobar2000 / JRiver 可靠组件实现）。
- 未覆盖安卓端（Poweramp / Symfonium / USB Audio Player Pro）；如需对标可另开一份。
- 部分站点（plex.tv、audirvana.com、marvisapp.com）取证时有 Cloudflare 超时，相关行可靠性略低。
- 未纳入本文件：性能（启动耗时 / 大库内存）、测试体系、代码结构等技术债议题。
