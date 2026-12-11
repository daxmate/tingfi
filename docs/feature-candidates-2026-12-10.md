# TingFi 功能候选清单（2026-12-10）

> 来源：2026-12-10 与大象的对话整理 + `docs/feature-completeness-2026-11-23.md` 决策表 + `memory/qqplayer/feature-benchmark-2026-12-01.md` + 当日代码核对。
> 基线：main `1119936b`（2.9.0 / 114），guide 帮助体系 P0–P2b 已合入。
> 用途：**逐条拍板**。每条在 §4 记录「做 / 不做 / 搁置 / 待定」+ 日期，拍完再排期，不在本文档直接排工。

## 1. 已闭环，不再重复提

- CUE 分轨 / APE（2.9.0）、菜单栏迷你播放器（2.9.0）、输出采样率跟随曲目（2.9.0）、A-B 循环（2.9.0）、排序方案保存（2.9.0）。
- iOS 收藏/歌单不刷新（2026-12-08 审计 F01–P07）：`FavoritesStore` + `SyncApplyRefreshBroadcaster` + 歌单写入口唯一 post 点已落地。
- 分享扩展格式覆盖：`Share/ShareViewController.swift` 白名单已含 mp3/flac/m4a/wav/ogg/aac/opus/dsf/dff/ape。
- 交叉淡化批 1–3（iOS + macOS 原生路径）；跳过静音；M3U；重复检测；智能歌单规则化；统计页；Last.fm；备份恢复；本地通知；小组件 iOS 三尺寸 + 播控；Sparkle 自动更新。

## 2. 候选（A 级：结构性缺口 / 护城河）

| 编号 | 功能 | 现状证据 | 为什么值得 | 粗估 | 依赖 / 风险 |
|---|---|---|---|---|---|
| **T1** | 网络曲库：WebDAV 先行，SMB 二期 | 全仓 `rg -i 'webdav|smb' ` 0 命中；唯一网络通道是 `_tingfi-sync` 局域网同步 | 「本地曲库播放器」与流媒体 App 的分水岭；iPhone 存储小、Mac 空间不足场景刚需；决策表 B1 仍待定 | 中-大 | 认证/凭据存储（Keychain）、离线缓存策略、断网播放、与现有扫描/索引管线的边界；建议先做 WebDAV 单协议验证 |
| **T2** | 桌面歌词浮窗逐字高亮 | `Mac/MacLyricsOverlay.swift` 仅 96 行，全文 0 处 karaoke / `LyricKaraokeText`；播放页与全屏歌词已有 `LyricKaraokeText` | 桌面歌词是 Mac 端高频场景，逐字是 2.8.0 已建立的差异化体验，浮窗却仍是整行 | 小 | 浮窗独立窗口的刷新频率与功耗；需复用 `LyricKaraokeProgress`，不要复制时间轴逻辑 |
| **T3** | 歌词逐行微调 | `Services/LyricOffsetStore.swift` 只有整体偏移（`lyricTime` 唯一减法） | 对轴后个别行仍偏 0.3–1s 时，现在只能整首挪；跟唱/卡拉OK 场景体验直接受损 | 小-中 | 行标识要稳定（行号 vs 文本 hash）；与 aligned 文件、同步的兼容 |
| **T4** | 自制歌词跨设备同步 | 2026-12-08 交付清单明确「自制歌词跨设备同步」为待办；同步契约只覆盖收藏/歌单/历史/位置/aligned 歌词 | 用户在 iPhone 上粘贴/生成的歌词到 Mac 看不到，破坏「双端一体」卖点 | 中 | 需扩展 `sync-contract` / `sync-invariants` 与变更日志；冲突口径（保留对端？）需先定 |
| **T5** | forced aligner（替代/兜底 ASR 对轴） | 现有 ASR 方案行匹配率 65–100%，中英混排/念白偏低（`memory/qqplayer/status.md` 2026-11-16） | 对轴质量是「跟唱」体验天花板；ASR 只能做到词级，forced aligner 能贴住给定歌词文本 | 大 | 模型体积/许可、Apple 平台推理、离线可用性；先做可行性 spike，不直接排期 |
| **T6** | 交叉淡化/无缝收口（解码源 + SFB） | `CrossfadeModels.swift` `DecodedCrossfadeGate` 对解码源一律 `.ineligible(.engineUnavailable)`；`SFBAudioEngineManager.swift` 无 fade；gapless 多处 `guard !usingSFBEngine` | 现在 ogg/opus/dsf/dff 既无淡化也无 gapless，用户感知为「设置时灵时不灵」 | 中 | 解码源需要独立淡化状态机（B2）；SFB 需评估其自身 fade API 或自管包络 |

## 3. 候选（B 级：小改动、高感知）

| 编号 | 功能 | 现状证据 | 为什么值得 | 粗估 | 依赖 / 风险 |
|---|---|---|---|---|---|
| **T7** | macOS 文件关联 +「打开方式 TingFi」 | `TingFi/Info.plist` 无 `CFBundleDocumentTypes`；只有 `tingfi://` scheme 与分享扩展 | 桌面播放器基本项；双击/右键打开/拖 Dock 图标直接播；也补 `onOpenURL` 的音频分支 | 小 | 需定「打开文件」语义：直接播 vs 先入库；建议先入库再播 |
| **T8** | macOS 小组件 | `project.pbxproj` 中 Widget target `SUPPORTED_PLATFORMS = "iphoneos iphonesimulator"`；iOS 已有 small/medium/large + 播控 | TODO 里挂着的「macOS 第二批（medium+large）」；桌面端常驻信息位 | 小-中 | 需要 App Group / 数据共享；macOS WidgetKit 尺寸与交互限制 |
| **T9** | macOS 歌单独立窗口 | 无独立歌单窗口；歌单编辑在主窗侧栏 + 详情 sheet/detail | Swinsian 的标志性整理体验：拖拽排序不用来回切视图 | 中 | 多窗口状态同步（写入口已有 `.playlistsChanged` 唯一 post 点，可直接复用） |
| **T10** | 筛选多选 + 结果计数 | B17 已完成单选筛选；无多选、无「筛出 N 首」计数 | 曲库大时单选不够用；计数是低成本心智反馈 | 小 | 筛选偏好持久化已有；注意与排序偏好存储的版本兼容 |
| **T11** | 封面主色主题 | 无取色逻辑；现有 `ArtworkGlassScreenBackground` 是固定雾面 | 从封面取色驱动强调色/玻璃底，沉浸感提升明显；Doppler/Cs Music 验证过 | 小-中 | 取色性能（大图降采样）、浅色/深色对比度、与现有主题/强调色体系的关系 |
| **T12** | Handoff（iPhone ↔ Mac 接力播放） | 全仓无 `NSUserActivity` 的 Handoff 注册（Siri 的 `onContinueUserActivity` 是意图通道，不是 Handoff） | 双端同曲库 + 跨端续播已默认开，Handoff 是自然补全 | 小-中 | 需要同一 Apple ID / iCloud；与现有跨端续播语义别打架 |

## 4. 候选（C 级：差异化，投入大）

| 编号 | 功能 | 现状证据 | 为什么值得 | 粗估 | 依赖 / 风险 |
|---|---|---|---|---|---|
| **T13** | 「以这首歌为种子」电台 / 相似歌曲连续队列 | 已有 `RecommendationV3Engine` / `RecommendationSelectionV4` / 排序器 / 结果缓存；无「种子曲 → 队列」入口 | 复用现有推荐引擎，成本远低于声学分析；Plexamp Sonic Radio 的轻量版 | 中 | 推荐质量依赖元数据画像；需要「解释为什么推荐」与可跳过；不加流媒体 |
| **T14** | iPhone 遥控 Mac 播放 | 局域网配对 + 传输通道已有；`rg 'remoteControl|playbackCommand'` 在 Sync 0 命中 | 双端产品自然能力；iPhone 本地没歌时的实际用法 | 中 | 需要新的命令通道 + 权限/配对确认；后台保活；与「本端播放」的互斥语义 |
| **T15** | 多碟合并 + 封面搜索 | 无多碟合并；封面仅本地提取/自定义，无在线搜索（刮削 batch 有 MusicBrainz/Discogs，但未接「按专辑搜封面」独立入口） | 解决实际脏数据（多碟专辑被拆成多个 album；封面缺失） | 小-中 | 多碟合并要定 album 唯一键规则，避免误合并；封面搜索要处理版权/来源 |

## 5. 明确不做 / 搁置（已拍板，不再提）

- 不做：评分（B7）、播客（B13b）、空间音频（B14）、文件夹视图（B15）、多库多根（B16）、iOS 标签编辑/刮削/在线下载/标签写回（C1–C3 + B5）、App Sandbox（D3）、独占输出。
- 搁置：网络电台（B13，如重启只做手动 URL + 收藏）。
- 工程债（不属功能，另议）：Q7 PlayerEngine 注入化剩余、Q8 Mac 迁 Swift 6、Q9 去重/拆巨函数、Q10 分支保护。

## 6. 拍板记录

> 格式：`日期 | 编号 | 决策 | 备注`。拍完一条填一条。

| 日期 | 编号 | 决策 | 备注 |
|---|---|---|---|
| 2026-12-10 | T1 | 做 | WebDAV 一期 → SMB 二期；播放方式 = c（流式 + 可选离线缓存）；曲库接入 = c（一期只读浏览不入库，二期索引进本地 DB）。先做技术 spike 验证远程流播路径，再落 UI。 |
| 2026-12-10 | T2 | 做（A） | 桌面歌词浮窗逐字高亮：复用播放页 `LyricKaraokeText` / `LyricKaraokeProgress`，不复制时间轴逻辑；Mac only，待演示批合入后落。 |
| 2026-12-10 | T1-spike | 完成（有结论） | `AVAssetReader` 直读 http 不可行（9/9 格式 `-11838`）；`AVAudioFile(http)` 不可行；`AVPlayer(http)` 可行但绕开 EQ/淡化/gapless；唯一保 DSP 路径 = **URLSession 下载到本地缓存 → 现有三路由**。成长文件 1MB 前缀可出声，但读到当前 EOF 即 completed、seek 越界返回垃圾包。报告：`docs/webdav-spike-2026-12-10.md`。 |
| 2026-12-10 | T3 | 做（A） | 完整逐行微调：播放页歌词长按行 → ±0.1s/±0.5s；行级偏移独立存储（不改 `LyricOffsetStore` 的整体偏移语义），播放/跟唱都生效；随同步。实现排在演示批合入后（`LyricsView.swift` 冲突）。 |
| 2026-12-10 | T4 | 做（A） | 自制歌词纳入局域网同步：新增手动歌词变更事件 + 契约（`sync-contract` / `sync-invariants`），冲突保留对端最新，设文本容量上限。 |
| 2026-12-11 | T15 | 做（A） | 多碟合并（专辑名归一 + 手动确认，防误合并）+ 单专辑「搜索封面」（复用 MusicBrainz/Discogs 刮削源）。 |
| 2026-12-11 | T14 | 做（A） | iPhone 完整遥控 Mac：当前曲目/封面/进度、播放暂停/切歌/音量、队列查看与跳转、搜索曲库；新增局域网 playback command 通道（复用现有配对与加密传输）。 |
| 2026-12-11 | T13 | 做（A） | 种子电台：右键/播放页「以这首歌开始电台」，复用 RecommendationV3/V4 生成 20–50 首队列，提供“更多类似/更多冷门”微调；不引入声学特征分析。 |
| 2026-12-11 | T12 | 做（A） | Handoff：播放页注册 `NSUserActivity`（payload = stableId + 播放位置），iPhone/Mac 双向接力；需同 Apple ID + 系统 Handoff 开启；目标曲目不在本机时提示并降级。 |
| 2026-12-10 | T11 | 做（A） | 强调色跟随封面（双端）：取封面主色驱动强调色/选中态/进度条；手动主题优先，提供开关；取色降采样 + 对比度阈值。背景毛玻璃维持现状（已是封面模糊）。 |
| 2026-12-10 | T10 | 做（A） | 筛选多选 + 结果计数徽标；筛选模型从单值改集合，保留现有持久化兼容。 |
| 2026-12-10 | T9 | 做（A） | macOS 歌单独立窗口：可并开多个、拖拽排序、批量移动/移除；复用 `.playlistsChanged` 唯一 post 点同步多窗口。 |
| 2026-12-10 | T8 | 做（A） | macOS 小组件 medium + large：正在播放 + 接下来；不做播控（与菜单栏播放器重复）。需 App Group 数据共享。 |
| 2026-12-10 | T7 | 做（A） | 注册音频文件类型；打开文件：已在库直接播，不在库先导入再播；UI 明示导入行为；不复制已在库路径。 |
| 2026-12-10 | T6 | 做（B） | 一致性优先：不可淡化格式（ogg/opus/ape/dsf/dff）在播放页/设置页明示「该格式不支持交叉淡化/无缝」；引擎不动，完整收口（A）暂不排。 |
| 2026-12-10 | T5 | 做（macOS-only，升最低版本到 15） | 模型：对齐 = Qwen3-ForcedAligner-0.6B（CoreML INT4），转写 = Qwen3-ASR-1.7B（MLX 5-bit）；经 `soniqo/speech-swift`（Apache-2.0）接入，按需下载、iOS 不引入；先跑 10–20 首对比 spike。macOS 部署目标 14.0 → **15.0**（2026-12-10 大象拍板）。 |
| 2026-12-10 | T1-播放落地 | 已拍板（混合策略） | 原「c 流式」需折中：① 前缀缓冲就绪开播（解码路由），native 路由整段下载；② 统一整段下载后播 + 进度；③ 先补验 `AVAudioFile` 成长文件 / SFBAudioEngine http，再定。**已选 ③，已补验**：SFB 无 http 输入源（源码核实）；`AVAudioFile` 对成长文件 1MB 即可开播（mp3/flac/aac/wav，open 3–7ms），但 `length` 不可信、EOF 粘滞，须窗口重开（每 10–20s）；m4a/ALAC 必须整段下载。建议：mp3/flac/aac/wav 走 1MB 开播 + 窗口重读，m4a/ALAC 与 dsf/dff/ogg/opus/ape 整段下载；进度/seek 用下载器字节，尾部留 ≥128KB。 |

## 7. 建议顺序（仅建议，等拍板）

1. **T2 桌面歌词逐字** + **T7 文件关联**：小改动、立刻可感知，适合先建立节奏。
2. **T1 WebDAV 网络曲库**：唯一大件，单独立项；先做协议 spike（认证 + 目录浏览 + 单曲流播）。
3. **T3/T4 歌词收口**：跟唱优势的纵深。
4. **T6 淡化收口**：体验一致性修复。
5. 其余 B/C 级按拍板结果排。

---

_创建：2026-12-10 · Coco_

## 8. 并行安全：WebDAV 与 iOS 演示改动的边界

> 2026-12-10 16:37 核对：main 已推进到 `62778e29`（guide 演示批次），另有 `.worktrees/guide-demo-fix`、`.worktrees/guide-demo-screens` 两个活跃 worktree。

**结论：互不影响，前提是 WebDAV 在自己的 worktree 里做，且一期不碰下列共享文件。**

| 碰撞点 | 演示批次现状 | WebDAV 一期策略 |
|---|---|---|
| `TingFi/Views/Library/LibraryView.swift` | 正在改（空态） | **一期不改**：远程曲库入口放独立页面 + 设置页新 section；二期再接入侧栏 |
| `TingFi/Views/Player/*`、`GuideDemo*` | 正在改 | **完全不碰**；播放接线只走 `Services/` 新文件 |
| 8 个 `.strings` | 演示文案在加键 | 一期不新增用户文案（先英文硬编码 + TODO），二期一次性补 8 语言 |
| `project.pbxproj` | 新文件已登记 | 新文件登记走 `scripts/check-target-membership.py` / 仓库脚本，不手改 |
| DB schema / migration | 演示不涉及 | **一期零 migration**（只读浏览 + 流播）；二期入库再单独一批 |
| `SettingsModels.swift` | 未改 | 一期只加 WebDAV 配置模型（新文件），不动既有设置结构 |

**并行纪律**：WebDAV 分支从 `origin/main` 拉出后，每次合入前 rebase；提交只动本批文件；主检出保持干净。

## 9. T5 研究记录：端侧对齐 / 高质量转写模型（2026-12-10）

> 结论先行：**对齐用 Qwen3-ForcedAligner-0.6B（CoreML INT4 ≈662MB / MLX 4-bit ≈979MB），转写用 Qwen3-ASR-1.7B（MLX 5-bit，支持歌声/带 BGM 歌曲）**；两者都有 Apache-2.0 的 Swift 包（soniqo/speech-swift），但**要求 macOS 15.0+**（TingFi 当前 macOS 14.0）。

| 能力 | 推荐模型 | 规格 | 证据 |
|---|---|---|---|
| 强制对齐（已知歌词） | Qwen3-ForcedAligner-0.6B | NAR 单次前向；80ms 分辨率；11 语言（zh/en/ja/ko/es/fr/de/ru/it/pt/ar）；官方可对齐任意单位、≤5 分钟 | [Qwen3-ASR README](https://github.com/QwenLM/Qwen3-ASR)、[speech-swift align guide](https://soniqo.audio/guides/align) |
| 歌词转写 / 自制歌词 | Qwen3-ASR-1.7B（MLX 5-bit） | 52 语言 + 22 中文方言；官方支持 Speech / **Singing Voice / Songs with BGM**；RTF 0.027、峰值 1.92GB（M5 Pro） | [transcribe guide](https://soniqo.audio/guides/transcribe) |
| 轻量备选 | Qwen3-ASR-0.6B（MLX 5-bit） | 1.03GB、RTF 0.014、WER 1.74% | 同上 |
| 对齐备选 | WhisperKit large-v3-turbo（CoreML） | 词级时间戳，macOS 13+；但仍属“听写”，非文本约束对齐 | [WhisperKit](https://github.com/argmaxinc/whisperkit) |

**已知限制（必须设计兜底）**
- 对齐模型在**开头有音乐/长静音**时，常把第一个词钉在 0s → 需 VAD 预检（speech-swift 自带 Silero VAD）或裁剪前奏。
- 可靠训练长度约 **270s**，超过会饱和 → 长曲必须分段对齐（CLI 已内置 chunk）。
- 官方对齐模型音频类型标 “Speech”，**歌声质量需用现有评估集实测**（`memory/qqplayer/lyric-alignment-eval-2026-12-03.md`）；ASR 明确支持歌声，但对齐器未必。
- speech-swift 平台要求 **macOS 15 / iOS 18**；TingFi macOS 部署目标 14.0 → 要么升最低版本，要么只对 macOS 15+ 开放该功能（SwiftPM 平台约束可能需独立 helper/子 target）。

**建议落地**
1. 先做 macOS 15+（或升最低版本后）的对比 spike：现有 Apple ASR+DP vs Qwen3-ForcedAligner，用 10–20 首既有样本，看行级中位误差/覆盖率/credit 行误对齐。
2. 通过后：模型按需下载（设置页入口，不塞进 DMG），默认仍走 Apple 链路；iOS 不引入模型。
3. 同一模型可复用到「自制歌词生成」，转写质量优于系统 ASR。
