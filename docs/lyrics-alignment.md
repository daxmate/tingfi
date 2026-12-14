# 歌词时间轴自动对齐（核心层）

把「有一堆歌词行、时间戳不准或干脆没有」的歌，用 Apple SpeechAnalyzer 识别出的
词级时间轴反推每行的起止时间，结果写进 aligned 歌词库。**不改歌词文本**，
只换每行的时间戳。

实现全在 `TingFi/Services/LyricsAlignment/`：

| 文件 | 职责 |
| --- | --- |
| `LyricAlignmentTypes.swift` | `AsrToken` / `AlignedLyricLine` / `LyricAlignmentReport` / `LyricAlignmentError` |
| `LyricAlignmentTextNormalizer.swift` | 比较前的归一化（NFKC、去空白/标点/符号、小写、繁→简） |
| `LyricAlignmentAligner.swift` | 纯逻辑对齐（字符级单调 DP、偏移、插值、单调化），不 import Speech |
| `LyricsSpeechEngine.swift` | `LyricsSpeechEngine` 协议 + `AppleSpeechLyricsEngine`（iOS 26 / macOS 26） |
| `LyricAlignmentService.swift` | 编排：取歌词行 → 认语言 → 转写 → 对齐 → 落库；语言判定纯函数也在这里 |

## 算法

1. **归一化**：NFKC → 小写 → 去空白/标点/符号（emoji 一并丢）→ 中文做繁→简。
   繁→简复用项目唯一数据源 `DisplayScriptNormalizer.toSimplified`（OpenCC TSCharacters），
   不另建映射表：两套映射会让显示字形与对齐归一化漂移。
2. **字符流**：歌词按行切成归一化字符序列（每个字符记住行号）；ASR token 也归一化。
   **粒度按脚本分流**：音节文字（Han / 平假名 / 片假名 / Hangul）在 token 内按等分线性摊派时间，
   即**按字**推进（中文 / 日文 / 韩文一字一亮）；其他文字（拉丁、西里尔等）同一 token 的所有
   字母共用 token 的起止时间，即**按词**推进（整词同刻点亮，词内不摊派）。
   判据 = `isIdeographic`（Han）＋ 假名 / Hangul 的 Unicode block 区间（Swift 不暴露 script
   属性），不用「是否非 ASCII」：泰文 / 阿拉伯文等连写文字也走按词。
3. **单调 DP**（Needleman-Wunsch，全局）：匹配 +1 / 错配 −0.5 / gap −0.6。
   有原时间先验时启用**窄带**：只允许落在「该行期望时间 ±8s」内，
   期望时间按「本行先验 + 行内字符位置 × 行跨度」摊派，防止跨段错配。
4. **每行判定**：`similarity = 命中字符数 / 行有效字符数`；
   行长 ≥ 2 时 `similarity >= 0.6` 算命中；1 字符行只有那一个字精确命中才算。
5. **未命中行的兜底**：
   - 先估**全局常数偏移** = 命中行（ASR 时间 − 原时间）的中位数；
     样本 ≥ 3 行且 MAD < 0.4s 时，未命中行用「原时间 + 偏移」；
   - 否则在前后锚点之间插值：先看缺口内是否还有 ASR token——只取**完整落在缺口内**的 token，
     相邻 token 的静音 ≥ 3.0s 就切成一段「演唱簇」。
     - 能切出 **≥2 段簇**且簇总时长 ≥ 行数 × 0.2s：把未命中行按字符权重投到**簇并集**上
       （簇首尾相接成压缩时间轴，静音不占长度），每行 start 都落在某段演唱里；
       跨簇的行在簇尾截断，不把高亮拖进间奏。
     - **无 token / 只有 1 段簇 / 簇总时长不足**：退回旧口径，按字符数在前后锚点之间线性均分。
       （单簇可能是误检的尾音，保守起见不据此重排整段缺口。）
6. **单调化**：逐行 `start >= 上一行 end`，并且全部夹在 `[0, duration]`；
   行最短 0.2s。没有任何一行命中 → 抛 `alignmentFailed`。

## 阈值一览

| 参数 | 值 | 为什么 |
| --- | --- | --- |
| 行相似度门槛 | 0.6 | 4 首歌实测：真命中行 ≥ 0.8，噪声行 ≤ 0.4，0.6 留足中间带 |
| 低质判据 | 覆盖率 0.45 + 锚点 3 行 | 长行密集的中文歌行命中率天然偏低；实测 46.7% 行命中但覆盖率 0.61、45 行偏差 ≤0.88s，不应误判 |
| 先验窄带 | ±8s | 单行通常 3–8s；±8s 容得下整行，又挡住相邻段落 |
| 偏移可用 MAD | < 0.4s | 偏移如果是整体平移，各行残差应集中在 0 附近 |
| 偏移最少样本 | 3 行 | 2 行的「中位数」没有抗噪能力 |
| 每字估时 | 0.22s | 无先验时行跨度兜底（中文慢歌经验值） |
| 间奏切分 | token 静音 ≥ 3.0s | 正常换气 / 停顿 < 2s，伴奏无人声的间奏通常 ≥ 4s；取中间带避免切碎或把间奏并进演唱 |

## 落库

- 位置：`AlignedLyricsStore`（iOS `Documents/lyrics-aligned/{stableId}.json`，
  macOS `<App Support>/TingFiMac/lyrics-aligned`）——**不另建目录**，对齐结果也参与局域网同步。
- 写入内容：`Lyrics`，`plainLyrics` / `translation` / `roman` / `source` 原样保留，
  只替换 `syncedLyrics` 的 timestamp。
- 展示优先级（`LyricsManager.getLyrics`）：**aligned（与手动歌词同源时）** > 手动指定 > 内存缓存
  > 磁盘缓存 > 内嵌/网络。手动歌词没有逐字时间（渲染只能整行），所以存在与其**同源**的
  aligned 产物（`isStaleAligned` 为 false）时直接采用 aligned 的时间轴 + `charTimings`——
  「手动歌词优先」的产品口径不变，只是时间轴以对齐结果为准；不同源则照旧作废产物、回手动歌词原文。
- 「恢复原时间轴」仍只删 aligned 产物：删掉后 `getLyrics` 回到**手动歌词原样子**（原文 + 原时间轴），
  没有手动歌词时回到缓存/网络歌词。

## 手动调整：逐行 / 整首

对齐结果不是每首都完美；残留偏差分三层，**各自独立存储、互不污染**：

| 层 | 入口 | 作用域 | 存储 |
| --- | --- | --- | --- |
| 设备延迟 | 设置 → 歌词显示 → 歌词延迟校准 | 当前输出路由（车机 / 蓝牙 / 耳机…） | `LyricOffsetStore`（iOS，按路由）/ `DeleteSettings.lyricOffset`（Mac，全局） |
| 整首偏移 | 歌词页长按拾起 → 面板「整首」；对齐结果 sheet 滑杆 | **仅这一首歌** | `LyricSongOffsetStore`（按 `stableId`） |
| 逐行偏移 | 歌词页长按拾起 → 面板「本行」（上拖提前 / 下拖延后） | 该行（键 = 归一化文本 + 出现序号） | `LyricLineOffsetStore`（按 `stableId`） |

生效顺序固定：**原起点 + 行偏移 + 整首偏移**，设备偏移仍在 `lyricTime` 处只减一次。
两层偏移都是 0.1s 步进、夹 ±5s；整首负方向夹到「最早一行不早于 0」；归零 = 删该曲 / 该行记录。

交互（T3.1）：

- iOS：同步歌词行长按 0.35s 进入调整态（暂停播放，完成后从原位续播）；调整态内其余行降透明度、
  页面禁滚；点另一行 = 换目标行（不 seek）；「试听」循环播放本句（到下一行前 0.2s 或最长 6s 收尾，
  回跳由播放 tick 驱动）。跟唱模式仍保留旧的四档 `contextMenu` 兜底（面板会与跟唱条重叠）。
- macOS：行右键「调整本行… / 整首调整…」进入底部调整条；目标行可按住鼠标竖向拖动；
  四档精确项保留在菜单里。
- 对齐结果 sheet 的滑杆写的是**整首偏移（仅这首歌）**，不再是设备延迟——这是 2026-12-14 修的 bug
  （旧行为：调一首歌会改掉当前输出路由的全局校准值）。

## 系统门槛

- `SpeechAnalyzer` 需要 **iOS 26 / macOS 26**；更低版本抛 `unsupportedSystem`，**不崩**，功能不可用。
- 首次使用某语言要下载模型（20–40s，慢网更久，需联网，进度回调 0…0.15）；App 会等待并在失败时重试，最长 120s 后报资源失败（500ms 轮询 / 120s 预算，状态与底层错误全部落日志）。`assetInstallationRequest` 返回 nil 只表示系统已在下载 / 排队，**不是失败**；`.unsupported` → `localeUnavailable`，预算耗尽才 → `assetInstallFailed`。
- 音频**必须落文件**再喂 analyzer：内部统一 `AVURLAsset + AVAssetReader
  （outputSettings = 16k/1ch/Int16 LPCM）→ 16k 单声道 Int16 WAV`
  （`NSTemporaryDirectory()/lyric-align-<UUID>.wav`，用完即删），
  再走 `start(inputAudioFile:finishAfterFile:)`。
  ⚠️ 别用 `AVAudioFile` 逐块读源音频：真实 4 分钟 mp3 上 macOS 27.2 抛
  `-39 eofErr`、macOS 26.6 抛 `_GenericObjCError.nilError`（短音频能过，长音频必挂）。
  ⚠️ 把 PCM 逐块塞进 `AsyncStream<AnalyzerInput>` 会在 macOS 26.6 上于
  `Speech.SpeechRecognizerWorker.preRunRecognition()` 崩 `EXC_BREAKPOINT`（不可捕获），
  2026-11-16 已实测证伪旧方案。

## 已知限制

- **重复 hook**：同文本多次出现靠「位置单调 + 先验窄带」区分；没有先验的纯文本歌词遇到完全重复的行，
  只能按顺序分配，可能整体提前/延后一行。
- **纯音乐段 / 长间奏**：间奏里还有零散人声时按「演唱簇」分配（不再摊进静音）；
  完全无人声的缺口仍只能线性插值，可能偏早或偏晚。
- **伴奏、和声、Live 版**：识别文本与歌词差异大时覆盖率掉，报告会给低质告警（覆盖率 <45% 或命中 <3 行）；
  低于门槛就不该覆盖原时间（调用方看 `coverage` / `warnings` 决定是否采纳）。
- **单字符行**：只要求那一个字命中，弱锚点可能被相似发音的字骗到；影响限于该行本身。
- **翻译/罗马音**：本层不参与匹配（只跟随原文行的时间）。
- **逐字粒度**：中文 / 日文 / 韩文按字，拉丁等按词。逐字时间随 aligned 产物落库，
  因此**旧的 aligned JSON 仍是按字母的旧粒度**，需要重新对齐一次才会变成按词。
