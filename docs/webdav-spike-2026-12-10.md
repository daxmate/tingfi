# 网络曲库一期 A 段：WebDAV 底座 + 流播 spike（2026-12-10）

范围：TingFi 2.9.0 / 114（build 114）。本文件只回答两件事：
1. WebDAV 客户端底座怎么落地（代码在同批 `TingFi/Services/WebDAV/`）；
2. 远程音频**怎么播**——AVAssetReader 直读 HTTP 到底行不行，实测结论与二期架构建议。

SMB 二期、UI、Keychain、缓存管理、入库均**不在本批**（见文末拆批建议）。

---

## 0. 结论（TL;DR）

| 方案 | 结论 | 依据 |
| --- | --- | --- |
| `AVAssetReader` 直读 `AVURLAsset(http URL)` | **不可行**（9/9 格式 `-11838 Operation Stopped`） | §2.1 |
| `AVAudioFile(forReading: http URL)` | **不可行**（`com.apple.coreaudio.avfaudio 2003334207`） | §2.2 |
| `AVPlayer` 直读 http URL | 可行（0.10s ready、seek 0.04s、走 Range），但**脱离现有引擎 DSP 链** | §2.3 |
| URLSession 下载到本地文件 → `AVAssetReader` | **可行**；本地首包 33–65ms | §2.4 |
| 下载中（成长文件）→ `AVAssetReader` | **可行**：1MB 前缀即有 PCM，首包 34–36ms；但读到**当前 EOF 就 completed**，不等待后续数据 | §2.5 |

**推荐路径（一期）：URLSession 下载到本地缓存文件（可断点续传）+ 复用现有本地播放链路**；
首段缓冲（约 1–4MB，视格式）后开播，后台继续下载；`AVAssetReader`/成长文件只作为
「解码路由要提前出声」的加速手段，不作为唯一依赖。理由：
- AVAssetReader 直读 http 是硬限制（实测 9 种格式全挂），不是配置问题；
- AVPlayer 能播但无法把 PCM 交给现有 AVAudioEngine（EQ / 交叉淡化 / 无缝衔接都在那条链上）；
- 唯一既「能流式起播」又「能接现有引擎」的形态 = 本地文件 + 现有解码器（nativeFile / decodedSFB）。

---

## 1. 实测环境与方法

- 主机：macOS 27.2.1（arm64），Xcode 27.2 SDK；Swift 6 工具链。
- 服务端：`/tmp/webdav-spike/server.py`（仅标准库，Python 3.15）——PROPFIND Depth 0/1、GET/HEAD、
  Range（206）、Basic Auth、可选限速，逐请求记录方法 / Range / 实际字节 / 耗时。
- 客户端：`/tmp/webdav-spike/spike-cli.swift`（AVFoundation，macOS CLI），模式
  `reader | audiofile | player | download | growing`。
- 素材（ffmpeg 生成）：
  - `long-30mb.mp3` 31,202,809 B / 780s（320kbps CBR，40 KB/s）
  - `long-30mb.flac` 34,746,031 B / 300s（约 926kbps，116 KB/s）
  - 10s 短样本 9 种：mp3 / m4a(AAC) / m4a(ALAC) / wav / flac / ogg(vorbis) / opus / aac(ADTS) / aiff
- 本机回环，除特别标注外不限速；限速场景用 `--rate 1048576`（1 MB/s）。

> ⚠️ 所有数字均为 **macOS 27 主机**实测。iOS 端（部署目标 18.5）必须真机复测（差异见 §5）。

---

## 2. 实测结果

### 2.1 AVAssetReader + AVURLAsset(http)：全部失败

30MB mp3（`AVURLAssetPreferPreciseDurationAndTimingKey: true`）：

```
MODE=reader
LOCAL_DURATION=780.000
DURATION=780.000 DURATION_LOAD_S=0.166
IS_PLAYABLE=true
AUDIO_TRACKS=1
READER_CREATE_ERROR=AVFoundationErrorDomain:-11838 Operation Stopped
RESULT=error
```

FLAC 同样：`DURATION=300.000 DURATION_LOAD_S=0.040` → `-11838`。

要点：**资产层能读远程**（时长与本地完全一致、`isPlayable=true`、能列出音频轨），
失败发生在 `AVAssetReader(asset:)` 创建阶段。服务端日志显示它确实做了网络探测后才放弃：

```
[16:44:08.514] GET /long-30mb.mp3 -> 401 (auth)
[16:44:08.522] GET /long-30mb.mp3 range=bytes=0-1 -> 206 sent=2/2
[16:44:08.532] GET /long-30mb.mp3 -> 401 (auth)
[16:44:08.539] GET /long-30mb.mp3 range=bytes=0-31202808 -> 206 ABORTED by client after 6029312/31202809 bytes
[16:44:08.540] GET /long-30mb.mp3 range=bytes=31195136-31202808 -> 206 sent=7673/7673
```

即：先探 2 字节、再拉 6MB、再读尾巴，然后报 `-11838`。**这是 AVAssetReader 对非本地 URL 的
结构性限制，不是 WebDAV / Basic Auth / Range 支持的问题**（同一服务端换 `file://` 立即成功，见 2.4）。

### 2.2 AVAudioFile 直读 http：失败

```
MODE=audiofile
AUDIOFILE_ERROR=com.apple.coreaudio.avfaudio:2003334207 The operation couldn't be completed.
OPENED=0 OPEN_S=0.009
RESULT=failed
```

现有引擎的 `nativeFile` 路由（wav/flac/mp3/m4a/aac 走 `AVAudioFile`）**不能直接吃远程 URL**。

### 2.3 AVPlayer 参考：能流、能 seek

30MB mp3：

```
READY_S=0.209 LIKELY_S=0.209 STATUS=1
DURATION=780.000
PLAY_ADVANCED_S=0.963 TIME=0.205
SEEK_DONE_S=0.042 SEEK_TIME=20.000
SEEK_PLAYING_TIME=20.241
```

服务端侧确实按 Range 续传（先探 0-1，再整段，客户端中途断开后从断点续）：

```
[16:44:42.464] GET /long-30mb.mp3 range=bytes=0-1 -> 206 sent=2/2
[16:44:42.474] GET /long-30mb.mp3 range=bytes=0-31202808 -> 206 ABORTED by client after 3407872/31202809 bytes
[16:44:42.573] GET /long-30mb.mp3 range=bytes=655360-31202808 -> 206 sent=30547449/30547449
```

但 AVPlayer 直接出声 = 绕开现有 AVAudioEngine 链（EQ、交叉淡化、gapless、频谱），
只能当「播放不了时的兜底」，不能当主路径。

### 2.4 下载完再播（本地基线）

```
MODE=download
DOWNLOAD_STATUS=200 BYTES=31202809 DOWNLOAD_S=0.022        # 回环，非真实网络
MODE=reader
DURATION=780.000 DURATION_LOAD_S=0.008
IS_PLAYABLE=true
AUDIO_TRACKS=1
START_READING=true STATUS=1
FIRST_BUFFER_S=0.035 FIRST_PTS=0.000
NO_MORE_BUFFERS STATUS=2
READ_WALL_S=0.747 PACKETS=4199 FRAMES=34398000            # 全曲解码 0.75s
RESULT=ok
```

FLAC 同款：`FIRST_BUFFER_S=0.036`，`FRAMES=13230000`（300s），全曲 0.27s。

### 2.5 成长中的本地文件（限速 1 MB/s）

```
MODE=growing
FIRST_MB_S=1.040 BYTES_AT_START=1048576
DURATION=780.000 DURATION_LOAD_S=0.009
IS_PLAYABLE=true
FIRST_BUFFER_S=0.036 FIRST_PTS=0.000
NO_MORE_BUFFERS STATUS=2
READ_WALL_S=0.060 PACKETS=141 FRAMES=1153728              # 26.2s 音频（1MB @320kbps）
RESULT=ok
```

FLAC：`FIRST_BUFFER_S=0.034`，`PACKETS=49 FRAMES=396288`（8.98s 音频 = 1MB @926kbps）。

**关键语义**：文件只有 1MB 时，读取器读满现有数据就返回 `status=completed`（2），
**不会等待后续写入**。也就是「边下边播」必须由上层管窗口：读到一个 EOF 就记住位置、
等新数据落地后**重建 reader 并从该位置继续**（`reader.timeRange` 起点设成上次结束时间）。

截断文件（只留 2MB）行为一致：`DURATION=780.000`（头部信息完整）、读 269 包后 completed、
**无任何错误**。→ 下载中断会被静默当成「播完了」，必须上层用「文件是否完整」判据兜底。

seeking 到尚未下载的位置同样不报错：2MB（≈65s 音频）文件 seek 120s 返回 1 包 / 529 帧、
PTS=120.000 后 completed —— **必须自己按已下载字节范围 gate seek**，不能信 reader 的时间戳。

---

## 3. 格式矩阵（macOS 27 实测）

| 格式 | AVAssetReader(http) | AVAudioFile(http) | AVPlayer(http) | AVAssetReader(本地) |
| --- | --- | --- | --- | --- |
| mp3 | ✗ -11838 | ✗ 2003334207 | ✓ ready 0.103s | ✓ 0.065s |
| m4a / AAC | ✗ -11838 | — | ✓ ready 0.102s | ✓ 0.060s |
| m4a / ALAC | ✗ -11838 | — | ✓ ready 0.105s | ✓ 0.056s |
| wav | ✗ -11838 | — | ✓ ready 0.103s | ✓ 0.044s |
| flac | ✗ -11838 | — | ✓ ready 0.101s | ✓ 0.045s |
| ogg (vorbis) | ✗ -11838 | — | ✓ ready 0.106s | ✓ 0.049s |
| opus | ✗ -11838 | — | ✓ ready 0.104s | ✓ 0.047s |
| aac (ADTS) | ✗ -11838 | — | ✓ ready 0.107s | ✓ 0.036s |
| aiff | ✗ -11838 | — | ✓ ready 0.105s | ✓ 0.033s |
| dsf / dff | **未实测**（见下） | 未实测 | 未实测 | 未实测（TingFi 现有路由 = sfbDSD） |
| ape | **未实测**（见下） | 未实测 | 未实测 | 未实测 |

**失败与格式无关**：9 种格式同一条 `-11838`，说明卡在传输层（非本地 URL），
所以「换容器/换编码能绕过」的判断不成立。

未实测项说明（不猜）：
- `dsf/dff/ape` 本地无法用 ffmpeg 生成有效样本（DSD/APE 无对应编码器）；仓库与用户曲库也没有现成样本。
- 现有代码 `PlaybackSourceRoute` 已把 `dsf/dff` 固定路由到 `sfbDSD`（SFBAudioEngine 委托播放）、
  `ape` 走 `decodedSFB`，两者都要求**本地文件**。二期按「先下载/缓存成本地文件再播」即可，
  但 **SFBAudioEngine 能否直接读 http URL 未实测**（其 `AudioDecoder(url:)` 走 ExtAudioFile，
  大概率不支持；二期接线时先用 5 行脚本验证，别直接押注）。
- `ogg/opus` 在 macOS 27 上 AVFoundation 能解（本地与 AVPlayer 都过），**iOS 端未验证**：
  TingFi 现在把 ogg/opus 走 SFB 解码路由，正是因为它历史上不被 AVFoundation 支持。

---

## 4. 一期架构建议

### 4.1 播放层接线（复用哪条路）

现有单一路由判据（`PlaybackSourceRoute`）：

| 扩展名 | 路由 | 解码入口 |
| --- | --- | --- |
| wav / flac / mp3 / m4a / aac | `nativeFile` | `AVAudioFile(forReading:)` |
| dsf / dff | `sfbDSD` | SFBAudioEngine |
| 其它（ogg / opus / ape …） | `decodedSFB` | SFB `PCMDecoding` → `DecodedTrackSource` → 双 deck |

建议（按此顺序落地）：
1. **远程条目先落地成本地文件**（`Caches/WebDAV/…`），再把 `file://` URL 喂给上面三条既有路由。
   **路由判据不改**，WebDAV 只是「换了个 URL 来源」。
2. 起播门槛：等到「前缀足够」再开播，实测可用判据 = 首次缓冲 1MB
   （mp3 320k ≈ 26s、FLAC 926k ≈ 9s 音频）；若追求更快出声，降到 512KB 仍安全
   （mp3 ≈ 13s）。首包时间 ≈ 前缀字节 / 实际带宽 + 35ms。
3. 需要「解码路由提前出声」时，才用成长文件 + `AVAssetReader`；按 §2.5 的 EOF 语义
   自管窗口（读完当前 EOF → 等新数据 → 重建 reader 续读），并自行 gate seek。
4. `nativeFile` 路由在成长文件上的可用性**未证实**（`AVAudioFile` 对增长中的本地文件
   是否能在 EOF 后重新读到新数据，需二期实测；若不行，native 路由就等整段下载完成再播，
   解码路由用成长文件提前出声）。
   → **2026-12-10 已补验，见 §7**：1MB 可开播；追加数据可见性分格式；EOF 后必须重开；m4a 除外。

### 4.2 缓存策略（一期建议参数）

| 项 | 建议 | 理由 |
| --- | --- | --- |
| 位置 | `Caches/WebDAV/<host>-<port>/<sha256(remotePath)>.<ext>` | 缓存可被系统清理；路径不含明文凭据 |
| 进行中标记 | `.part` + 完成才改名 | 「完整」与「下载中」必须可区分（§2.5 静默截断） |
| 断点续传 | `Range: bytes=<已有>-;` + `If-Range`（ETag/Last-Modified） | 服务端支持 206 时零成本续传 |
| 上限 | 默认 2GB，设置页可调（1/2/5/10GB） | 与离线开关共用额度 |
| 淘汰 | LRU（按最后访问时间），**保留离线条目** | 用户显式「离线可用」不能被清 |
| 并发 | 同时最多 2–3 个下载；同一文件单流 | 避免 NAS 侧连接数打满 |
| 完整性 | 完成后校验 `Content-Length` == 文件大小（有 ETag 则记录） | 防半截文件被当完整 |

### 4.3 与现有 `WebDAVClient` 的边界

- 本批 `WebDAVClient` 只管「列目录 + 探测 + 给只读 URL」，**不做下载**。
- 二期下载器单独立（`WebDAVDownloader`），复用 `WebDAVPath` 的 URL 规则与 `WebDAVError` 映射，
  避免第二套编码/错误语义。
- `contentURL(for:)` 已给播放层一个可直接 GET 的 URL；下载器拿它 + Basic 头即可。

---

## 5. 风险清单

**AVAssetReader / 播放**
1. `-11838` 是硬限制（本批已实证）；不要在任何批次里假设「换个配置就能直读 http」。
2. 成长文件读到当前 EOF 即 `completed`，**不报错**：上层必须自己维护「已下载到哪」，
   否则表现是「播到缓冲末尾就静默停止」。
3. seek 到未下载区域返回伪造时间戳的垃圾包（实测 1 包 @120s）：seek 必须由下载器字节范围 gate。
4. 截断文件时长仍报完整时长（头部信息）：进度条会走完但没声音。
5. Xcode 27 起 `AVAssetReader` 的 `startReading()` / `add(_:)` / `copyNextSampleBuffer()`
   在 macOS 27 SDK 标记 deprecated（spike 编译即告警 8 条）。仓库是**零警告**口径，
   二期若引入 AVAssetReader，必须改用新 API（`start()` / `outputProvider(for:)` / `Provider.next()`）。
6. 后台/中断：iOS 音频后台模式只保播放，不保网络；后台会话（`URLSessionConfiguration.background`）
   要到**任务完成**才交付文件，无法支撑「边下边播」。→ 一期结论：**切后台就暂停远程播放**，
   回到前台再续（或用前台下载完成后的缓存文件继续播）。
7. 音频中断（来电）：现有引擎已有 interruption 处理；成长文件 reader 需在恢复时按当前位置重建。

**WebDAV 服务端兼容性**
8. href 三种形态（绝对 URL / 绝对路径 / 相对路径）与百分号编码差异：已由 `WebDAVPath` 归一，
   但服务端若返回未编码的原始 UTF-8 字节，仍按「原样解码」处理（`removingPercentEncoding` 失败时返回 nil）。
9. 部分服务器对缺尾斜杠的集合 `PROPFIND` 返回 301；客户端已按「list 目标必为集合」补尾斜杠，
   但重定向本身未做 base 重写（URLSession 自动跟随，条目 href 仍按原 base 解析）。
10. 大目录（数千条目）单次 15s 可能不够：一期按「失败可重试」处理，不做分页。
11. 认证：只做 Basic。Synology/QNAP 默认允许 Basic over HTTP，但**公网必须 HTTPS**；
    Digest 认证（部分老服务器默认）未实现，二期评估。
12. 自签证书：一期不做信任覆盖（ATS 默认拒绝）；提示用户用有效证书或内网 http。

---

## 6. 下一步拆批建议

1. **B1 UI**：网络曲库入口 + 目录浏览（列表/面包屑/加载态/错误态）。避开本批禁改文件
   （`LibraryView*`、`Views/Player/**`、`GuideDemo*`、`*.strings`）在演示批结束后再动。
2. **B2 设置与凭据**：连接配置页（地址/用户名/密码/「测试连接」→ `probe()`）+ Keychain 存储 + 多服务器条目。
3. **B3 下载与缓存**：`WebDAVDownloader`（Range 续传、`.part`、LRU、离线开关、限额）。
4. **B4 播放接线**：WebDAV 条目 → 缓存 → 现有三条路由；起播门槛、seek gate、切后台暂停。
5. **B5 二期入库**：远程条目进 DB（新表 + 增量扫描 + 与本地曲目去重策略）——需单独立项。
6. **B6 SMB**：协议抽象（`RemoteFileSource` protocol）后再接 SMB，避免 WebDAV 语义泄漏到播放层。

---

## 7. 补验：AVAudioFile 成长文件（2026-12-10）

> 本节回答 §4.1 第 4 条「`nativeFile` 路由在成长文件上的可用性未证实」——**该条以本节为准**。
> 一句话结论：**mp3 / flac / aac / wav 在 1MB 前缀即可开播**（m4a 除外）；追加数据在「句柄尚未读到 EOF」时**无需重开即可读到**；
> 但**一旦读到 EOF，该句柄会粘在旧边界（seek 也救不回），必须重开**。重开 0–10ms，
> 且重开 + seek 后的 PCM 与整文件**逐样本一致**（mp3 / flac 实测）。

### 7.1 方法与素材

新写探针 `/tmp/webdav-spike/audiofile-grow.swift`（**不进仓库**），macOS 27 / Swift 6 直编，输出 KEY=value：

| 模式 | 作用 |
| --- | --- |
| `full <file>` | 打开完整文件，打印 `length` / `processingFormat` / 读到 EOF 的帧数（基线） |
| `sequence <src> <dir>` | 复制前 1MB → 打开 → 读到 EOF → 追加 2MB（**不重开**）→ 再读 → 重开 → 再读 |
| `midappend <src> <dir>` | 1MB 打开 → 先读 3 个 chunk（未到 EOF）→ 追加 2MB → 继续读到 EOF |
| `stream <src> <dir> [秒]` | 每轮读 N 秒、追加 2MB，模拟「下载始终领先播放」的稳态 |
| `seek <file> <frame>` / `seekrecover` | seek 到物理数据之外 / 失败后 seek 0 能否恢复 |
| `pcmhash <file> <frame> <n>` | seek 后读 n 帧，对 float PCM 做 FNV-1a，比对重开边界是否逐样本一致 |

素材同 §1：`long-30mb.mp3`（780s、320kbps CBR、带 LAME `Info` 头，等价 Xing）、`long-30mb.flac`（300s、24-bit）。
补测素材（ffmpeg 现场生成）：`long.aac`（ADTS 256k）、`long-noxing.mp3`（320kbps、`-write_xing 0`）、
`long-m4a-faststart.m4a` / `long-m4a-default.m4a`（AAC 256k）、`sample60.wav`（60s PCM 16/44.1）。

```bash
swiftc -O -o /tmp/webdav-spike/audiofile-grow /tmp/webdav-spike/audiofile-grow.swift

# 1MB 前缀 → 读到 EOF → 追加 2MB（不重开）→ 再读 → 重开 → 再读
/tmp/webdav-spike/audiofile-grow sequence /tmp/webdav-spike/media/long-30mb.mp3 /tmp/webdav-spike/grow-mp3
/tmp/webdav-spike/audiofile-grow sequence /tmp/webdav-spike/media/long-30mb.flac /tmp/webdav-spike/grow-flac
# 未到 EOF 时追加（模拟边下边播）
/tmp/webdav-spike/audiofile-grow midappend /tmp/webdav-spike/media/long-30mb.mp3 /tmp/webdav-spike/mid-mp3
# 稳态：每轮读 20s、追加 2MB
/tmp/webdav-spike/audiofile-grow stream /tmp/webdav-spike/media/long-30mb.mp3 /tmp/webdav-spike/stream-mp3 20
# seek 到未下载区 / 重开边界 PCM 比对
/tmp/webdav-spike/audiofile-grow seek /tmp/webdav-spike/grow-mp3/prefix1mb.mp3 2000000
/tmp/webdav-spike/audiofile-grow pcmhash /tmp/webdav-spike/media/long-30mb.mp3 1153728 16384
/tmp/webdav-spike/audiofile-grow pcmhash /tmp/webdav-spike/grow-mp3/growing.mp3 1153728 16384
```

### 7.2 mp3：1MB 打开 → 读到 EOF → 追加 2MB（不重开）→ 重开

```text
MODE=sequence
SOURCE_BYTES=31202809
PHASE=open_1mb
COPIED_BYTES=1048576 FILE_BYTES=1048576
OPEN_OK=1
OPEN1_OPEN_S=0.005
OPEN1_LENGTH_FRAMES=34398000
OPEN1_LENGTH_S=780.000
OPEN1_FORMAT=sr=44100.000 ch=2 common=1 interleaved=false
READ1_FRAMES=1153728
READ1_SECONDS=26.162
READ1_CHUNKS=71
READ1_LAST_FRAME_LENGTH=6848
READ1_ERROR=Error Domain=NSOSStatusErrorDomain Code=-39 "eofErr: End of file"
READ1_FRAME_POSITION=1153728
READ1_FRAMES_VS_LENGTH_DELTA=-33244272
EOF_RETRY_FRAMES=0 EOF_RETRY_ERROR=Error Domain=NSOSStatusErrorDomain Code=-39 "eofErr: End of file" FIRST_PASS_ERROR=Error Domain=NSOSStatusErrorDomain Code=-39 "eofErr: End of file"
PHASE=append_2mb
APPENDED_BYTES=2097152 FILE_BYTES=3145728
LENGTH_AFTER_APPEND_NO_REOPEN=34398000
POSITION_AFTER_APPEND_NO_REOPEN=1153728
READ2_NO_REOPEN_FRAMES=0
READ2_NO_REOPEN_SECONDS=0.000
READ2_NO_REOPEN_CHUNKS=0
READ2_NO_REOPEN_LAST_FRAME_LENGTH=0
READ2_NO_REOPEN_ERROR=Error Domain=NSOSStatusErrorDomain Code=-39 "eofErr: End of file"
READ2_NO_REOPEN_FRAME_POSITION=1153728
SEEK_BACK_TO_OLD_EOF=1153728 POSITION_NOW=1153728
READ3_NO_REOPEN_AFTER_SEEK_FRAMES=0
READ3_NO_REOPEN_AFTER_SEEK_SECONDS=0.000
READ3_NO_REOPEN_AFTER_SEEK_CHUNKS=0
READ3_NO_REOPEN_AFTER_SEEK_LAST_FRAME_LENGTH=0
READ3_NO_REOPEN_AFTER_SEEK_ERROR=Error Domain=NSOSStatusErrorDomain Code=-39 "eofErr: End of file"
READ3_NO_REOPEN_AFTER_SEEK_FRAME_POSITION=1153728
READ3_FRAMES_VS_LENGTH_DELTA=-34398000
PHASE=reopen_after_append
REOPEN_OK=1
OPEN2_OPEN_S=0.000
OPEN2_LENGTH_FRAMES=34398000
OPEN2_LENGTH_S=780.000
OPEN2_FORMAT=sr=44100.000 ch=2 common=1 interleaved=false
READ4_REOPEN_FRAMES=3465792
READ4_REOPEN_SECONDS=78.589
READ4_REOPEN_CHUNKS=212
READ4_REOPEN_LAST_FRAME_LENGTH=8768
READ4_REOPEN_ERROR=Error Domain=NSOSStatusErrorDomain Code=-39 "eofErr: End of file"
READ4_REOPEN_FRAME_POSITION=3465792
READ4_FRAMES_VS_LENGTH_DELTA=-30932208
SEEK_REOPEN_100_POSITION=100
FINAL_FILE_BYTES=3145728
```

完整文件基线（`full`）：`length=34,398,000` 帧 / 780.000s，读到 EOF 恰为 34,398,000 帧，末块 7,984 帧。

### 7.3 flac：同一流程

```text
MODE=sequence
SOURCE_BYTES=34746031
PHASE=open_1mb
COPIED_BYTES=1048576 FILE_BYTES=1048576
OPEN_OK=1
OPEN1_OPEN_S=0.005
OPEN1_LENGTH_FRAMES=13230000
OPEN1_LENGTH_S=300.000
OPEN1_FORMAT=sr=44100.000 ch=2 common=1 interleaved=false
READ1_FRAMES=396288
READ1_SECONDS=8.986
READ1_CHUNKS=25
READ1_LAST_FRAME_LENGTH=3072
READ1_ERROR=Error Domain=NSOSStatusErrorDomain Code=-39 "eofErr: End of file"
READ1_FRAME_POSITION=396288
READ1_FRAMES_VS_LENGTH_DELTA=-12833712
EOF_RETRY_FRAMES=0 EOF_RETRY_ERROR=Error Domain=NSOSStatusErrorDomain Code=-39 "eofErr: End of file" FIRST_PASS_ERROR=Error Domain=NSOSStatusErrorDomain Code=-39 "eofErr: End of file"
PHASE=append_2mb
APPENDED_BYTES=2097152 FILE_BYTES=3145728
LENGTH_AFTER_APPEND_NO_REOPEN=13230000
POSITION_AFTER_APPEND_NO_REOPEN=396288
READ2_NO_REOPEN_FRAMES=0
READ2_NO_REOPEN_SECONDS=0.000
READ2_NO_REOPEN_CHUNKS=0
READ2_NO_REOPEN_LAST_FRAME_LENGTH=0
READ2_NO_REOPEN_ERROR=Error Domain=NSOSStatusErrorDomain Code=-39 "eofErr: End of file"
READ2_NO_REOPEN_FRAME_POSITION=396288
SEEK_BACK_TO_OLD_EOF=396288 POSITION_NOW=396288
READ3_NO_REOPEN_AFTER_SEEK_FRAMES=0
READ3_NO_REOPEN_AFTER_SEEK_SECONDS=0.000
READ3_NO_REOPEN_AFTER_SEEK_CHUNKS=0
READ3_NO_REOPEN_AFTER_SEEK_LAST_FRAME_LENGTH=0
READ3_NO_REOPEN_AFTER_SEEK_ERROR=Error Domain=NSOSStatusErrorDomain Code=-39 "eofErr: End of file"
READ3_NO_REOPEN_AFTER_SEEK_FRAME_POSITION=396288
READ3_FRAMES_VS_LENGTH_DELTA=-13230000
PHASE=reopen_after_append
REOPEN_OK=1
OPEN2_OPEN_S=0.000
OPEN2_LENGTH_FRAMES=13230000
OPEN2_LENGTH_S=300.000
OPEN2_FORMAT=sr=44100.000 ch=2 common=1 interleaved=false
READ4_REOPEN_FRAMES=1195008
READ4_REOPEN_SECONDS=27.098
READ4_REOPEN_CHUNKS=73
READ4_REOPEN_LAST_FRAME_LENGTH=15360
READ4_REOPEN_ERROR=Error Domain=NSOSStatusErrorDomain Code=-39 "eofErr: End of file"
READ4_REOPEN_FRAME_POSITION=1195008
READ4_FRAMES_VS_LENGTH_DELTA=-12034992
SEEK_REOPEN_100_POSITION=100
FINAL_FILE_BYTES=3145728
```

### 7.4 mp3 / flac 结论表

| 指标 | mp3（LAME Info 头） | flac（24-bit） |
| --- | --- | --- |
| 1MB 打开 | 成功，5ms | 成功，5ms |
| 打开时 `length` | 34,398,000 帧 / 780.000s（头部声明总长） | 13,230,000 / 300.000s（STREAMINFO 总长） |
| 读到 EOF 实读 | 1,153,728 帧 / 26.162s | 396,288 帧 / 8.986s |
| `length` − 实读 | 33,244,272 帧（96.6% 未到） | 12,833,712 帧（97.0% 未到） |
| EOF 后重试 | 0 帧，`-39` | 0 帧，`-39` |
| 追加 2MB 后（不重开）`length` | 34,398,000（不变） | 13,230,000（不变） |
| 追加 2MB 后在旧 EOF 再读 | 0 帧，`-39` | 0 帧，`-39` |
| 重开后的 `length` | 34,398,000（仍是声明总长） | 13,230,000（不变） |
| 重开实读 | 3,465,792 帧 / 78.589s（≈3MB） | 1,195,008 帧 / 27.098s（≈3MB） |
| 重开 open 耗时 | 0.000–0.004s | 0.000–0.004s |
| `processingFormat` | 44100 / 2ch / float32 / 非交织 | 同左 |

### 7.5 关键事实（附补测）

1. **1MB 开播成立**：mp3 前缀即 26.16s 音频、flac 8.99s，足够起播缓冲；open 3–7ms。
2. **`length` 分两类**：
   - mp3（带 Xing/Info）与 flac：`length` = 头部声明的**总时长**（780s / 300s），与实际可读差 96–97%；
   - aac / 无 Xing mp3 / wav：`length` = **打开时的物理可读量**（见补测），重开后才会变。
   → 进度条和 seek 上界**都不能**直接拿 `length` 当「已下载边界」。
3. **EOF 不是返回 0 帧**：读完最后一个 chunk 后，下一次 `read(into:)` 抛 `-39 eofErr`，`framePosition` 停在最后成功帧。
   播放器若把 0 帧当 EOF、忽略 `-39`，会表现为「播到缓冲末尾静默停止」。
4. **未到 EOF 时，追加数据能否直接读到，取决于格式**：
   - mp3（Info/Xing）与 flac：**能**。`midappend`（先读 49,152 帧 → 追加 2MB → 继续读）合计读到 3,465,792 / 1,195,008 帧（= 3MB 音频）；`stream` 每轮 20s / 5s 跨追加继续读，位置 2,646,000 / 661,500 帧全程无错。
   - aac / 无 Xing mp3 / wav：**不能**，句柄停在打开时大小（1,440,768 / 1,155,456 / 262,119 帧），追加后继续读立即 `-39`；必须重开。
5. **EOF 粘滞**：一旦 `-39`，seek 回 1s 或 0 都只能重读到旧边界（mp3 1,153,728 / flac 396,288），新数据永远不可见；只能重开。
6. **重开安全**：新 `AVAudioFile` 立即可见当前全部字节；mp3 3MB → 3,465,792 帧、flac → 1,195,008、aac → 4,304,896、wav → 786,407；open 0–4ms；两次打开的 `processingFormat` 完全一致。
7. **重开边界逐样本一致**：重开 + seek 到上一句柄终点，读 16,384 帧的 PCM 哈希与整文件同位置相同（mp3 `4aa27ecee950c4d5`、flac `dcf306d92f242ca1`；控制组 seek 500,000 亦相同）。无重样、无丢样。
8. **seek 到未下载区**：`framePosition` 赋值不抛错（超过 `length` 也接受），下一次 `read` 才 `-39`；未触发过 EOF 的新句柄 seek 回 0 可恢复（`seekrecover` 读到 49,152 帧无错）。→ UI 必须 gate，失败后重建句柄。

补测原始输出（aac / 无 Xing mp3 / wav 的「追加后不可见」与 mp3、flac 的「可见」对照）：

```text
## midappend mp3
OPEN_OK=1 LENGTH=34398000
PRE_APPEND_FRAMES=49152 POSITION=49152
PHASE=append_2mb APPENDED=2097152 FILE_BYTES=3145728 LENGTH_CACHED=34398000
POST_APPEND_FRAMES=3416640 CHUNKS=209 ERROR=Error Domain=NSOSStatusErrorDomain Code=-39 "eofErr: End of file" TOTAL=3465792 POSITION=3465792
## midappend flac
OPEN_OK=1 LENGTH=13230000
PRE_APPEND_FRAMES=49152 POSITION=49152
PHASE=append_2mb APPENDED=2097152 FILE_BYTES=3145728 LENGTH_CACHED=13230000
POST_APPEND_FRAMES=1145856 CHUNKS=70 ERROR=Error Domain=NSOSStatusErrorDomain Code=-39 "eofErr: End of file" TOTAL=1195008 POSITION=1195008
## midappend aac
OPEN_OK=1 LENGTH=1440768
PRE_APPEND_FRAMES=49152 POSITION=49152
PHASE=append_2mb APPENDED=2097152 FILE_BYTES=3145728 LENGTH_CACHED=1440768
POST_APPEND_FRAMES=1391616 CHUNKS=85 ERROR=Error Domain=NSOSStatusErrorDomain Code=-39 "eofErr: End of file" TOTAL=1440768 POSITION=1440768
## midappend noxing
OPEN_OK=1 LENGTH=1155456
PRE_APPEND_FRAMES=49152 POSITION=49152
PHASE=append_2mb APPENDED=2097152 FILE_BYTES=3145728 LENGTH_CACHED=1155456
POST_APPEND_FRAMES=1106304 CHUNKS=68 ERROR=Error Domain=NSOSStatusErrorDomain Code=-39 "eofErr: End of file" TOTAL=1155456 POSITION=1155456
## midappend wav
OPEN_OK=1 LENGTH=262119
PRE_APPEND_FRAMES=49152 POSITION=49152
PHASE=append_2mb APPENDED=2097152 FILE_BYTES=3145728 LENGTH_CACHED=262119
POST_APPEND_FRAMES=212967 CHUNKS=13 ERROR=Error Domain=NSOSStatusErrorDomain Code=-39 "eofErr: End of file" TOTAL=262119 POSITION=262119
```

```text
## stream mp3 20s / 轮
ROUND=1 READ_FRAMES=882000 POSITION=882000 ERROR=none
ROUND=2 READ_FRAMES=882000 POSITION=1764000 ERROR=none
ROUND=3 READ_FRAMES=882000 POSITION=2646000 ERROR=none
## stream flac 5s / 轮
ROUND=1 READ_FRAMES=220500 POSITION=220500 ERROR=none
ROUND=2 READ_FRAMES=220500 POSITION=441000 ERROR=none
ROUND=3 READ_FRAMES=220500 POSITION=661500 ERROR=none
## stream aac 20s / 轮（第 2 轮在旧边界 1,440,768 处 -39）
ROUND=2 READ_FRAMES=558768 POSITION=1440768 ERROR=Error Domain=NSOSStatusErrorDomain Code=-39 "eofErr: End of file"
## stream noxing 15s / 轮（第 2 轮在旧边界 1,155,456 处 -39）
ROUND=2 READ_FRAMES=493956 POSITION=1155456 ERROR=Error Domain=NSOSStatusErrorDomain Code=-39 "eofErr: End of file"
## stream wav 10s / 轮（首轮就到 262,119 后 -39）
ROUND=1 READ_FRAMES=262119 POSITION=262119 ERROR=Error Domain=NSOSStatusErrorDomain Code=-39 "eofErr: End of file"
```

EOF 粘滞（mp3）：

```text
MODE=stickyrecover
FIRST_EOF_FRAMES=1153728 ERROR=Error Domain=NSOSStatusErrorDomain Code=-39 "eofErr: End of file" POSITION=1153728
APPENDED=2097152 FILE_BYTES=3145728
SEEK_BACK_ONE_SECOND=1109628 POSITION=1109628
SECOND_READ_FRAMES=44100 CHUNKS=3 ERROR=Error Domain=NSOSStatusErrorDomain Code=-39 "eofErr: End of file" POSITION=1153728
SEEK0_FULL_READ_FRAMES=1153728 CHUNKS=71 ERROR=Error Domain=NSOSStatusErrorDomain Code=-39 "eofErr: End of file" POSITION=1153728
```

flac 同样：`SEEK_BACK_ONE_SECOND=352188` → 读 44,100 帧后又停在 `396288`；seek 0 全读仍只有 `396288`。

### 7.6 格式矩阵（含补测；均为 1MB 前缀）

| 格式 | 1MB 打开 | 打开时 `length` | 实读 | 未到 EOF 追加可见 | 重开后实读（3MB） | 结论 |
| --- | --- | --- | --- | --- | --- | --- |
| mp3（Info/Xing, CBR320） | ✓ 5ms | 34,398,000（声明 780s） | 1,153,728（26.16s） | ✓ | 3,465,792 | 可早播；窗口重开兜底 |
| mp3（无 Xing, CBR320） | ✓ 5ms | 1,155,456（26.2s，按物理大小） | 1,155,456 | ✗ | 3,467,520 | 可早播；必须窗口重开 |
| flac（24-bit） | ✓ 5ms | 13,230,000（STREAMINFO 300s） | 396,288（8.99s） | ✓ | 1,195,008 | 可早播；窗口重开兜底 |
| aac（ADTS 256k） | ✓ 7ms | 1,440,768（32.67s，按物理大小） | 1,440,768 | ✗ | 4,304,896 | 可早播；必须窗口重开 |
| wav（PCM 16/44.1） | ✓ 3ms | 262,119（5.94s，按物理大小） | 262,119 | ✗ | 786,407 | 可早播；必须窗口重开 |
| m4a（AAC, faststart） | ✗ `2003334207` | — | — | — | 25MB/25.09MB（99.65%）才 open，尾部 `-50` | 整段下载 |
| m4a（AAC, moov 尾） | ✗ `1685348671` | — | — | — | 未测中间尺寸（1MB 打不开） | 整段下载 |

m4a 原始输出（faststart）：

```text
1MB:  OPEN_OK=0 OPEN_ERROR=Error Domain=com.apple.coreaudio.avfaudio Code=2003334207 "(null)" UserInfo={failed call=ExtAudioFileOpenURL((__bridge CFURLRef)fileURL, &_extAudioFile)}
10MB: OPEN_OK=0 OPEN_ERROR=Error Domain=com.apple.coreaudio.avfaudio Code=2003334207 "(null)" UserInfo={failed call=ExtAudioFileOpenURL((__bridge CFURLRef)fileURL, &_extAudioFile)}
25MB: OPEN_OK=1 FULL_LENGTH_FRAMES=34398000
      FULL_READ_FRAMES=34275328 FULL_READ_SECONDS=777.218
      FULL_READ_ERROR=Error Domain=com.apple.coreaudio.avfaudio Code=-50 "(null)" UserInfo={failed call=ExtAudioFileRead(_impl->_extAudioFile, &ioFrames, buffer.mutableAudioBufferList)}
```

结论：m4a **不具备 1MB 早播条件**（moov 位置无关；sample table 指向未下载的 mdat 尾部）。

### 7.7 对一期播放策略的最终建议：混合（按格式）

| 方案 | 首播等待（1MB/s 带宽） | 改动量 | 结论 |
| --- | --- | --- | --- |
| 统一整段下载后播 | mp3 31MB ≈ 31s，flac 34MB ≈ 34s | 0 | 只作兜底/降级 |
| 解码路由 1MB 提前出声（AVAssetReader + 成长文件） | ≈1s + 35ms | 中；且 §5.5 的 deprecated API 必须改 | **不再需要**（native 已验证） |
| **混合：nativeFile + 1MB 开播 + 窗口重开** | ≈1s + 5–10ms | 中（窗口读器 + 字节 gate） | **推荐** |

按格式落地的最终口径：

- **mp3（有无 Xing 均可）/ flac / aac(ADTS) / wav → `nativeFile` 1MB 开播**，用「窗口读器」每 10–20s 音频重开一次 `AVAudioFile`；
  不要依赖「不重开也能读新数据」——mp3/flac 只在未碰 EOF 时成立，aac/无 Xing/wav 根本不成立。
- **m4a / ALAC → 整段下载完成后播**（`.part` 改名后再进 `nativeFile`）：1MB / 10MB 前缀都打不开，25MB（≈99.65%）才 open 且尾部 `-50`。
- **dsf/dff/ogg/opus/ape → 仍走 SFB，整段下载后播**（SFB 对成长文件未验证，本期不扩）。
- 若一期排期紧：B4 先交付「整段下载」基线（功能与音质链零风险），窗口读器作为同批开关打开；
  **但不要**以「nativeFile 不能边下边播」为由改走 AVAssetReader——该前提已被本节推翻。

窗口读器落地要点：

1. **进度/seek 边界用下载器字节**，不用 `AVAudioFile.length`（见 7.5 第 2 条）。
2. **seek gate**：目标帧对应字节必须已落盘；否则 UI 钳制，禁止把「赋 framePosition 成功」当可播。
3. **读到 `-39` 不原地重试**（EOF 粘滞）：丢弃句柄 → 等新字节 → 重开 → `framePosition` seek 回最后交付帧。
4. **重开不需要重建引擎**：两次打开 `processingFormat` 完全一致（44100/2ch/float32/非交织），
   同一 `AVAudioPlayerNode` 直接续 scheduleBuffer 即可；提前一个窗口预开，4–10ms 完全可隐藏。
5. **尾部留 ≥128KB 余量**：避免撞上「写了一半的最后一帧」；下载器按 chunk flush 后再让读端可见。
6. 首段门槛沿用 §4.1：1MB（mp3 ≈ 26s / flac ≈ 9s 音频），512KB 亦可但余量更小。

### 7.8 未验证项（不猜）

- **iOS 真机**：本节全在 macOS 27；`AVAudioFile` 同属 CoreAudio 栈，行为大概率一致，但必须真机复测后再开关。
- **真机听感**：重开接缝是否有爆音/间隙（PCM 已逐样本一致，但未跑 AVAudioEngine 实时调度与 EQ/淡化链）。
- **VBR mp3**（带 Xing、码率可变）：只测 CBR 320。
- **m4a 完整文件的实时播放**：只测 open/read，未接引擎。
- **下载写入与 open 并发**（写一半时打开）：未测；建议写端 chunk flush + 读端余量规避。
- **数小时长播的窗口累计漂移**：窗口按帧对齐理论上无漂移，未实测。
- **iOS 后台/中断**：沿用 §5.6 / §5.7 的一期结论（切后台暂停远程播放）。

---

## 8. 复现与产物

临时产物（**不进仓库**，均在 `/tmp/webdav-spike/`）：
- `server.py`：最小 WebDAV（PROPFIND / Range / Basic / 限速 / 逐请求日志）
- `spike-cli.swift`：`reader|audiofile|player|download|growing` 五种模式
- `media/`：30MB mp3 + 34MB flac + 9 个 10s 格式样本

```bash
# 起服务（限速 1MB/s 用于成长文件实验）
python3 /tmp/webdav-spike/server.py --port 8767 --root /tmp/webdav-spike/media --rate 1048576

# AVAssetReader 直读 http（预期 -11838）
/tmp/webdav-spike/spike-cli reader 'http://spike:spike@127.0.0.1:8767/long-30mb.mp3' --read 3
# 下载完再读
/tmp/webdav-spike/spike-cli download 'http://spike:spike@127.0.0.1:8767/long-30mb.mp3' --read 3
# 成长文件 + seek
/tmp/webdav-spike/spike-cli growing 'http://spike:spike@127.0.0.1:8767/long-30mb.mp3' --seek 20 --read 2
```

底座自测（本批代码，macOS 直编跑同一份源文件，28 条断言全过）：
```bash
swiftc -swift-version 6 -o /tmp/webdav-logic-check/check \
  TingFi/Services/WebDAV/{WebDAVModels,WebDAVPath,WebDAVClient}.swift \
  /tmp/webdav-typecheck-stub.swift /tmp/webdav-logic-check/main.swift
/tmp/webdav-logic-check/check   # ALL_LOGIC_CHECKS_PASSED
```
