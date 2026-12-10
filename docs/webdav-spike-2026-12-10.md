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

## 7. 复现与产物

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
