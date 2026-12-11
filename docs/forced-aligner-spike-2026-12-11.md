# forced aligner 可行性 spike（2026-12-11）

范围：只回答一个问题——**给定已知歌词文本，离线 forced aligner 能不能把每行/每字贴到音频上，值不值得在 Apple 平台落地**。
本文件不改任何 App 代码；实验全部在 `/tmp/t5-spike/` 下完成（脚本见文末）。

---

## 0. 结论（TL;DR）

**方法可行，现成模型不合规。** 用 CTC forced alignment 在合成语音上做到了**行级起点误差 median 12–21ms、p90 ≤ 52ms；逐字 median 9ms、p90 58ms、max 76ms**，
CPU 推理 RTF ≈ **0.037**（27× 实时），冷启动 2.8s、峰值内存 2.7GB。但本次唯一一个「一个模型通吃中英」的开源权重
**MMS_FA 是 CC-BY-NC-4.0（禁止商用）**，且 1.26GB 无法随包，因此：

- **不推荐**按 MMS_FA 直接落地（许可红线 + 包体）。
- **条件推荐**：换成许可干净（Apache-2.0）的按语言 wav2vec2 模型（中文 `jonatasgrosman/wav2vec2-large-xlsr-53-chinese-zh-cn` 约 1.2GB、
  英文 `facebook/wav2vec2-base-960h` 约 0.36GB）+ **按需下载** + 质量门 + 现有 ASR 回退，才值得进入 P1。
- 若许可/包体两条任一不能接受，**维持现有 ASR 时间戳方案**即可，forced aligner 带来的收益不足以抵消成本。

> 本结论的精度数据来自 **TTS 合成、无伴奏、有明显停顿** 的音频，是乐观上界；真实歌曲（伴奏、和声、Live）未在本轮验证，见 §5。

---

## 1. 候选方案对比

| 方案 | 模型体积 | 许可 | 中英混排 | Apple CPU 速度 | 打进 App 的难度 |
| --- | --- | --- | --- | --- | --- |
| **MMS_FA**（`torchaudio.pipelines.MMS_FA`；`ctc-forced-aligner`、`torchfa` 同一套） | **1.26GB**（实测 1,262,047,414 B） | **CC-BY-NC-4.0**（`facebook/mms-300m` 权重卡实测）；代码 BSD/MIT | 单模型覆盖 31 语言；**中文必须转写**（本次用 pypinyin 转无声调拼音） | **RTF 0.037**（实测，18 核 M 系 CPU） | 难：300M 参数、24 层 transformer + conv；CoreML 转换未验证 |
| **WhisperX**（每语言 wav2vec2 对齐） | zh 1.2GB / en 0.36GB；另需 whisper（可跳过） | 代码 BSD-2；对齐模型 **Apache-2.0**（XLSR-zh、base-960h） | 按语言切换；混排需先切分语言段 | 同架构，量级相近（未实测） | 中：wav2vec2-base 有 CoreML/ONNX 先例；XLSR-large 仍重 |
| **Montreal Forced Aligner** | 词典 + 声学模型，单语言数百 MB~GB | 代码 MIT；预训练模型许可见 mfa-models 页面（未逐条核对） | 需两套词典 + 分词，混排要切语言 | 未实测（本机未装 conda） | 高：conda-only、依赖重，无法打包 |
| **torchaudio `functional.forced_align`** | 库，非模型 | BSD-2 | 取决于所配 CTC 模型 | 同模型 | 只是底层 API（本次实验即用它） |
| 现有方案：Whisper/ASR 词级时间戳 | 39MB~1.5GB | MIT / Apache-2.0 | 好（自动识别） | 已在用 | 不需要正确文本，但没有「贴已知文本」的能力 |

补充：`torchfa`（MIT，PyPI）与 `ctc-forced-aligner`（BSD-2，默认模型 CC-BY-NC）都是 MMS_FA 的封装，
**换封装不解决许可问题**；`torchfa` 的中文前端（拼音）与本次实现思路一致。

---

## 2. 实验方法与结果

### 2.1 环境与素材

- 主机：macOS 27.2.1（arm64），18 核，Python 3.12.16，torch 2.15.0 / torchaudio 2.15.0（CPU）。
- 音频：macOS `say` 合成，22.05kHz 单声道；每行单独合成后按 **0.45s 静音**拼接（逐字素材 0.35s）。
  每行真实起点 = 拼接偏移 + 该行首帧能量起点（10ms RMS 门限），作为 ground truth（±10ms 量级）。
- 素材 4 条（全部自写文本，无版权问题）：

| 名称 | 内容 | 行/字数 | 时长 |
| --- | --- | --- | --- |
| `zh` | 中文 6 行 | 6 行 / 54 字 | 13.27s |
| `en` | 英文 5 行 | 5 行 / 30 词 | 10.71s |
| `mix` | 中英混排 5 行 | 5 行 | 11.27s |
| `zh_chars` | 中文逐字朗读 9 字 | 9 字 | 6.84s |

### 2.2 对齐实现

1. 文本归一化：只保留汉字与拉丁字母，丢弃标点/空白；汉字 → `pypinyin.lazy_pinyin`（无声调）→ 字母序列。
2. `MMS_FA.get_model()` 取帧级 CTC 后验（帧移实测 **20ms**）。
3. `MMS_FA.get_aligner()` 做 Viterbi 强制对齐（`torchaudio.functional.forced_align`），每个字取首 token 的 `start`。
4. 行起点 = 该行所有字起点的最小值；误差 = |预测 − ground truth|。

### 2.3 结果（干净合成音，无伴奏）

| 素材 | median | p90 | max | 推理耗时 | RTF |
| --- | --- | --- | --- | --- | --- |
| zh（6 行） | **18ms** | 39ms | 55ms | 0.509s / 13.27s | 0.038 |
| en（5 行） | **21ms** | 52ms | 73ms | 0.407s / 10.71s | 0.038 |
| mix（5 行） | **12ms** | 46ms | 63ms | 0.410s / 11.27s | 0.036 |
| zh_chars（9 字） | **9ms** | 58ms | 76ms | 0.254s / 6.84s | 0.037 |

- 逐字素材（每个字单独发音、字间 0.35s 停顿）上，9 个字起点误差 3–76ms，说明**字级边界可恢复**；
  但这是「逐字朗读」，不等于连续演唱中的字边界精度。
- 混排没有额外惩罚：中英行混在同一段文本里直接对齐，误差与纯中文/纯英文同量级。

### 2.4 鲁棒性（同一条 zh 素材）

| 场景 | median | p90 | max | 说明 |
| --- | --- | --- | --- | --- |
| 基线 | 18ms | 39ms | 55ms | — |
| **歌词缺一行**（文本少第 3 行，音频仍唱） | 20ms | 43ms | 55ms | 其余行误差不变；CTC 把多出来的语音吸收进 blank，没有整体漂移 |
| **歌词错一字**（「来」→「到」，非同音） | 18ms | 39ms | 55ms | 单字错误不污染相邻行 |
| 分段对齐（oracle 切段，逐行独立对齐） | 20ms | 51ms | 61ms | 与整段对齐同级，**没有额外收益** |
| 白噪声 SNR 10/5/0dB（zh） | 18 / 18 / 39ms | ≤49ms | ≤55ms | 噪声下仍稳（白噪声比伴奏「温和」，见 §5） |
| 白噪声 SNR 10/5/0dB（en / mix） | 21 / 21 / 21ms；12 / 17 / 29ms | ≤64ms | ≤93ms | 同上 |

> 缺行/错字在**干净音频**下没造成漂移，是因为行间有 0.45s 静音、CTC 有 blank 可以吸收。
> 真实歌曲里「多唱一段/少唱一段」往往没有干净边界，不能据此认为无需回退策略。

### 2.5 资源占用

| 指标 | 实测 |
| --- | --- |
| 模型文件 | 1,262,047,414 B（1.26GB，float32） |
| 冷启动（进程起 → 模型可用） | **2.79s**（含 `import torch`） |
| 模型加载（进程内，磁盘已缓存） | 0.64–0.70s |
| 峰值 RSS | **2.74GB**（torch 运行时 + float32 权重 + 激活） |

---

## 3. 与现有 ASR 方案的关系

现有链路是「ASR 转写 → 词级时间戳 → difflib 字符对齐 → 行时间」，问题是 ASR 文本与歌词不一致时（中英混排、念白、伴奏干扰）
行匹配率掉到 65–100%。forced aligner 的定位**不是替代 ASR**，而是：

- **有正确歌词文本时**：跳过「识别文本」这一步，直接把人声贴到已知文本，天然免疫 ASR 的错字/漏词；
- **没有歌词/歌词不可信时**：仍走 ASR。

两者输入假设互补，推荐组合：

1. 先用 ASR 拿到「实际唱了什么」（检测增删行、段落顺序）；
2. 歌词文本与 ASR 文本做行级比对：
   - 一致度高 → forced aligner 直接对齐（精度最高、可到字级）；
   - 局部不一致（个别错字/缺行）→ 按段落切分，仅对一致段做 forced alignment，其余段回退 ASR 时间；
   - 大面积不一致（Live/改编/纯音乐）→ 整体回退 ASR，并沿用现有低质告警；
3. 质量门：`TokenSpan.score`（每 token 后验）与行覆盖率一起作为采纳判据；低于阈值不覆盖原时间轴。

注意：forced aligner 会把**任何**文本强行贴到音频上，错得再离谱也会给出时间——所以「能不能用」完全取决于质量门和回退，
不能只看「跑通了」。

---

## 4. 风险与最小落地切片

### 4.1 风险

| 风险 | 结论 | 依据 |
| --- | --- | --- |
| **许可** | **阻断级**：MMS_FA 权重 CC-BY-NC-4.0，不能商用/上架 | HF 模型卡；换封装（torchfa/ctc-forced-aligner）无效 |
| 包体 | 1.2GB 不能随包；只能按需下载（Wi-Fi/蜂窝策略、断点续传、校验） | 实测模型 1.26GB |
| 内存 | 峰值 2.7GB（float32）在 iOS 上风险高，需 int8 量化（~1.3GB）或更小模型 | 实测 RSS |
| 首次加载 | 冷启动 2.8s（桌面 CPU）；手机上更慢，必须后台预加载 | 实测 |
| 推理路径 | CoreML 转换**未验证**（24 层 transformer + conv，coremltools 对新 torch 版本算子支持需实测）；MLX 可跑但 CTC 对齐要自己写 kernel，不是「打包即用」 | 本轮未做转换 |
| 真实音频 | 本轮只有 TTS 无伴奏；伴奏/和声会显著抬高错误率，必须用真实歌曲复测 | 见 §5 |
| 中文前端 | 拼音转写会引入同音字歧义（多音字、儿化），需固定词典 + 人工校对 | 本轮 pypinyin 默认读音 |

### 4.2 最小落地切片（如果做）

- **S（2–3 天，先做）**：Python 侧把「已知歌词 → 行/字时间」跑通在**真实歌曲**上（挑 3–5 首已有正确歌词与人工时间轴的歌），
  产出误差分布 + 质量门阈值；同时确认许可干净模型清单（zh/en 各一个，Apache-2.0）。
- **M（2–3 周）**：选定模型 → 导出（CoreML 或 ONNX Runtime Mobile，二选一先做通一个）→ 量化 → Swift 侧 `LyricsAlignmentEngine` 协议
  增加 forced-align 实现 → 质量门 + ASR 回退 → 模型按需下载（复用现有 asset 下载/进度基建）。
- **L（1–2 月）**：多语言模型池、自动语言切分、字级渲染与缓存（复用现有 `charTimings` 落库）。

**不建议**在没有解决许可和包体之前进入 M。

---

## 5. 本轮没做的事（诚实边界）

- 只验证了 **MMS_FA 一个模型**（1.26GB，已占满 1.5GB 预算）；Apache-2.0 的 XLSR-zh / base-960h **未实测**，
  它们的精度只能按「同架构 CTC」推断，不能引用本报告的数字。
- 未用真实歌曲（伴奏/和声/Live）验证；白噪声不能等价伴奏。
- 未做 CoreML/ONNX 转换、未测 iOS 真机耗时与内存。
- MFA 未安装（conda-only、体积大），表中的评价来自文档与生态现状，非实测。

---

## 附：实验脚本与复现

全部在 `/tmp/t5-spike/`（临时目录，未入库）：

| 文件 | 作用 |
| --- | --- |
| `gen_audio.py` | 用 `say` 合成 4 条素材，输出 `audio/meta.json`（含每行 ground truth） |
| `align.py` | MMS_FA 强制对齐主程序，输出 `align_result.json` |
| `robust.py` | 缺行 / 错字 / 分段对齐对比，输出 `robust_result.json` |
| `noise.py` | 白噪声 SNR 10/5/0dB 鲁棒性，输出 `noise_result.json` |
| `dl_chunks.sh` / `fix.sh` | 1.26GB 权重的并行分片下载与拼装（本机到 HF/facebook 直连被限速，单流 ~0.2MB/s，分片后 ~8MB/s） |

复现步骤：

`````````bash
python3.12 -m venv venv && ./venv/bin/pip install torch torchaudio soundfile numpy pypinyin
./venv/bin/python gen_audio.py          # 生成素材 + ground truth
./venv/bin/python align.py              # 首次会下载 1.26GB MMS_FA 权重到 ~/.cache/torch/hub/checkpoints
./venv/bin/python robust.py
./venv/bin/python noise.py
`````````

> 权重下载注意：`huggingface.co` 与 `dl.fbaipublicfiles.com` 在本机单流都被限速（0.2–1.7MB/s 波动），
> 并行 Range 分片可到 ~8MB/s；这段只影响开发环境，不影响产品结论。
