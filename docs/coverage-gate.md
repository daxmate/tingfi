# 覆盖率闸门（CI）

CI 的 Swift job 在跑完单元测试后执行 `scripts/coverage-gate.py`，把覆盖率变成可判断的事实：
**唯一能让 job 变红的覆盖率判据是新增行 diff 覆盖**，总行覆盖率只是趋势线（2026-12-07 口径）。

## 一道硬闸 + 一条趋势线

口径变更日 **2026-12-07**，用户（大象）拍板**方案 A**：

1. **硬闸：新增行 diff 覆盖率**
   相对 base 提交，`TingFi/Services/` 与 `TingFi/Sync/` 里**新增且可执行**的行，
   命中率不得低于 `diffThreshold`（60%）。低于 → 步骤失败、job 红。
   口径意图不变：存量覆盖率不返工，但新写的同步/服务代码必须有测试。
   这条闸**没有随方案 A 放宽**：warn 模式也不会吞掉它的红。
2. **趋势线：总行覆盖率（只降不升 → 只降不「红」）**
   `scripts/coverage-baseline.json` 的 `totalLineCoverage`（当前 66.4%）保留为趋势基线。
   日志与 Step Summary 打印实测值 / 基线 / 差值；低于「基线 − 容差」时产出
   `::warning title=Coverage trend::…`，**不再使 job 失败**。

**为什么改**：正常提交新增了没被单测覆盖的行，总覆盖必然被拉低——这是正常记账，不是回归。
旧口径（总覆盖低于基线−容差即红）把这类正常提交整条 job 判红：最近 20 次 CI 红里约 8 次
来源于此，属假红，反而掩盖真正的失败。

**怎么切换**：基线字段 `totalGatePolicy`，允许 `enforce`（旧行为：低于基线−容差 → 退出 1）
与 `warn`（2026-12-07 起现行）。**缺字段按 `enforce` 处理**（向后兼容）；
**非法值直接退出 1**（不静默当 enforce 或 warn）。校准/自测可用
`--total-policy enforce|warn` 临时覆盖；CI 不传该参数，策略只从基线读。

## 口径细节

- **哪些 target 计入总覆盖**：只计产品 App target `TingFi.app`，**排除** SPM PackageProduct
  （GRDB / SFBAudioEngine 等）、三个 appex 扩展与 `*.xctest`。
  测试代码写多写少不该抬高或稀释产品覆盖率；三方框架的低覆盖也不该把产品覆盖率拖到个位数。
  2026-12-05 CI 首跑实证：把全部 target 相加会把 TingFi.app 的 38.9% 稀释成 8.1%，所以必须按 target 名过滤。
- **为什么排除 `TingFi/Views/`**（2026-12-06 用户拍板）：产品 target 内**逐文件累加**，
  路径含 `/Views/` 的文件**既不计分子也不计分母**。View 层只做布局与文案拼装，
  单测无法覆盖 SwiftUI 渲染，靠真机验收；纯逻辑已经抽到 `Views/` 之外或单独测试，
  留在分母里只会让「视图数量」稀释真实逻辑覆盖率（变更前 Views 占 41,510/109,755 行、覆盖仅 4.46%）。
  排除规则只定义在 `coverage-gate.py` 的 `DEFAULT_EXCLUDE_PATH_SEGMENTS`，
  可用 `--exclude-path`（可重复，指定后覆盖默认值）调整。日志会打印计入/排除的文件数与行数。
  排除后若产品 target 下所有文件都被排除、或可执行行为 0，闸门**报错退出**，不会静默变成 0。
- **噪声容差**：基线文件里的 `tolerancePoints`（当前 1.0）吸收 CI/本地测量差异；
  实际值 ≥ 基线 − 容差视为趋势正常，但日志始终打印真实差值。容差不是降基线：
  `enforce` 下超过容差仍红，`warn` 下超过容差产出 `::warning`、退出 0。
- **可执行行**：以 xccov 的 `executableLines` 为准；缺这个字段时用 `coveredLines / lineCoverage` 反推。
  新增行里空行、注释、纯声明不在覆盖率数据里，**不计入分母**（否则改一段注释就能拉低覆盖率）。
- **逐行执行次数**：报告 JSON 自带 `lines` 时直接用；否则用
  `xcrun xccov view --archive --file <path> --json <xcresult>` 现取。
  两者都拿不到 → **失败**，不会当作通过。
- **base 从哪来**：
  - push 到 main：`github.event.before`（上一个提交）；
  - pull_request：`github.event.pull_request.base.sha`；
  - workflow_dispatch / 本地：空 → 打印 `SKIP diff`，总覆盖按 `totalGatePolicy` 判（当前仅趋势）。
- **base 不可用**（全 0、首次推送、浅克隆缺对象）→ 打印 `SKIP diff`，diff 不判定。
  这不是「通过」，是明示该项未评估；日志里能搜到 `SKIP`。
  ⚠️ **diff SKIP 时本次运行没有任何覆盖率硬判据**：warn 下总覆盖只是趋势，
  于是覆盖率维度事实上未守门（编译、单测、编译警告仍是硬判据）。要守门就让 base 可用
  （`fetch-depth: 0`、PR 触发）。
- **fail-closed**：报告 / 基线缺失、JSON 损坏、基线缺字段、diff 无法测量 → 一律退出 1。

## 纯 macOS 文件名单（allowlist）

只编译 macOS target 的文件（如 `TingFi/Services/PlayerEngine+PlaybackControl+Mac.swift`）
在 iOS 覆盖率报告里**根本不存在**，diff 覆盖测不到；按 fail-closed 会永久判红，而这种红灯
没有可操作性。`scripts/coverage-gate-mac-only.txt` 用来登记这类文件：命中的文件在 diff
统计前**整体剔除**——既不计入分母，也不参与 fail-closed。

**准入条件**（全部满足才可加，评审时逐条可举证）：

1. 只编译 macOS target（TingFiMac），iOS target 不编译该文件；
2. iOS 覆盖率报告里不存在该文件（不是「覆盖率低」，是压根没有可测对象）；
3. 纯平台胶水 / UI，不含可共享业务逻辑。可共享逻辑必须抽到跨平台文件并补单测，
   **不允许用名单绕过**。

**纪律**：

- **新文件默认不在名单里，必须显式加一行**；不做通配、不做目录级豁免。
- 文件迁到跨平台 / 新增可共享逻辑 → 必须从名单删除，否则等于长期免检。
- 名单文件缺失 / 为空 / 只有注释 = 不跳过任何文件，行为与没有该功能完全一致。
- 名单只影响 diff 覆盖，不影响总覆盖率；命中时日志打印
  `ℹ️ 跳过纯 macOS 文件 N 个（allowlist）` 与逐条路径，便于审计。
- 加入 / 删除都算口径变更：提交信息写清原因。校准/自测可用
  `--mac-only-allowlist <path>` 临时换名单；CI 用默认路径。

## 如何读失败日志

- `总行覆盖率：xx.xx%（n/m 行，product target，逐文件累加；计入 X 个文件；排除 Y 个文件 / Z 可执行行…）`
  先核对 X / Y / Z 是否与预期一致（口径突然变化通常是构建配置问题）。
- `总行覆盖率：xx.xx%（n/m 行…）` + `❌ 总行覆盖率低于基线` → 产品覆盖掉了，
  先看这次改动是否删了测试或新增大量未覆盖代码。（`❌` 只出现在 `policy=enforce`。）
- `⚠️  总行覆盖率 x < 基线 y` + `::warning title=Coverage trend::…` → 现行 warn 口径下
  的趋势提示：job 不红，但值得看一眼是不是新增了大量未覆盖代码。
- `COVERAGE_TREND actual=65.30 baseline=66.40 delta=-1.10 policy=warn verdict=warn`
  → 一行机器可读趋势（CI 直接 grep 它写 Step Summary）。
  `verdict=ok` 达标；`verdict=warn` 低于基线但策略为 warn；`verdict=fail` 仅 enforce 下出现。
- `· TingFi/Services/Foo.swift: 3/10 可执行新增行命中` + `❌ diff 覆盖率` → 新增代码缺测试。
- `ℹ️ 跳过纯 macOS 文件 N 个（allowlist）` → 本次 diff 命中了名单文件，其新增行不参与
  diff 判据；顺手核对列出的路径是否确实只编 macOS target（见上一节准入条件）。
- `SKIP diff 覆盖率：…` → 本次没有可比 base（新分支/手动触发），只查总覆盖。

## 更新基线

基线只有一个数字来源：`scripts/coverage-baseline.json`。

- **只许上调**：覆盖率提升后，把 `totalLineCoverage` 改成新的实测值（向下取整到 0.1），
  同步更新 `updatedAt` 与 `source`，提交信息写明依据（哪次 CI run / 哪台机器）。
- `tolerancePoints` 默认 1.0，只用于吸收测量噪声；调整它属于口径变更，要写明原因。
- **不许为了过闸而下调**：确需下调 = 口径变更或用户拍板，必须在提交信息里写原因。
- `diffThreshold` 默认 60；调整属于口径变更，同样要写明原因。
- `totalGatePolicy` 是口径开关：改回 `enforce` 等于恢复总覆盖硬闸，须用户拍板并在提交信息写原因；
  缺字段等同 `enforce`，非法值会让闸门直接失败。

## CI 首次实测校准（与本地实测差 1–2 个点怎么办）

1. 先确认**测量口径**一致：CI 用 `-only-testing:TingFiTests` + `-enableCodeCoverage YES`，
   总覆盖只算产品 target；不同 iPhone 型号 / 运行时对覆盖率影响通常在 1 个点以内。
2. **±1–2 个百分点视为噪声**：容差内不因此改基线，也不因此判定回归；
   连续两次 run 都稳定低于基线 >2 个点，才算真信号。
3. 若稳定差异 >2 个点：
   - 看 CI 日志里的 `targets：…` 与分母（可执行行总数）是否与本地一致；
   - 分母明显不同 → 是口径/构建配置差异，按 CI 值校准基线并在 `source` 记录原因；
   - 分母一致而覆盖数下降 → 按回归处理，修代码/补测试，**不要降基线**。

## 本地怎么跑

本机禁起模拟器，因此本地不产出真实覆盖率数据；用 CI 产物或 `--print-current` 校准：

```
python3 scripts/coverage-gate.py --report report.json --print-current
python3 scripts/coverage-gate.py --selftest
```

`--print-current` 只测量、打印，不判定（CI 禁用，否则等于关闸）。
`--total-policy enforce|warn` 临时覆盖基线策略（校准/自测用；CI 从基线读，不传）。
`--selftest` 用 /tmp 合成仓库与合成 JSON 自证判据：达标绿 / 总覆盖红 / warn 趋势（退出 0）/
非法策略红 / diff 红绿（warn 下仍红）/ 无 diff 绿 / base 不可用 SKIP /
坏输入 fail-closed / Views 排除与全排除报错 / 纯 macOS 名单命中跳过、非名单文件照常判红、
名单缺失或为空时行为不变。
