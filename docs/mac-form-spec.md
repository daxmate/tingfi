# macOS 表单规范（Mac Form Spec）

> 适用：TingFiMac target 的全部设置页 / 设置谱系 sheet / 表单式浮层（`TingFi/Mac/**` 与 macOS 可达共享文件的 macOS 分支）。
> 唯一行组件：`TingFi/Mac/MacFormRow.swift`；输入框外观唯一实现：`TingFi/Mac/MacSettingsGlassField.swift`（跨端入口 `TingFi/Views/Shared/MacGlassPresentation.swift` 的 `.macSettingsGlassField()` / `.macSettingsGlassTextEditor()`）。
> 契约守卫：`TingFiMacTests/MacFormSpecContractTests.swift`。

## 1. 行布局：左标签（框外）+ 右控件（占满）

- 每一行 = **左侧标签**（在输入框外，独立一列）+ **右侧控件**（填满剩余宽度）。
- 用 `MacFormRow`（内部是 `LabeledContent`）负责对齐，与同表单的原生 `Toggle` / `Picker` 行一致；不要自己写 `HStack { Text(label); TextField(...) }` 去估宽度。
- 标签文案用**已本地化的行名**（如「服务器名称」「服务器地址」「用户名」），不用示例值、不用操作提示。
- 标签字号走系统 `.body`（macOS 13pt），不写 `font(.system(size:))`、不加自造字号 / 颜色。
- 控件一侧由 `MacFormRow` 统一加 `.frame(maxWidth: .infinity, alignment: .leading)`；调用方不要再限定宽度（文本字段例外见 `2 数值输入）。

## 2. 输入控件

- `TextField` / `SecureField` 的 **title 参数只给 iOS 原生行标签语义；macOS 一律传空串 `""`**，行标签交给 `MacFormRow`。
- 示例值 / 占位提示只放 `prompt:`：`TextField("", text: $x, prompt: Text(示例))`；示例地址、示例 URL **永远不能当 label**。
- `.macSettingsGlassField()` **只允许**贴在**无标签**的 `TextField` / `SecureField` 上（空 title，或 title 为 `""`）。
- 数值输入：`TextField("", value: $x, format: .number)`（放在 `MacFormRow` 里）。
- 密码：`SecureField("", text: $password)`；说明文字沿用 Section footer（如 `WebDAVStrings.passwordHint`），不要把长提示塞进 prompt。
- 多行输入：`TextEditor(text: $x)` + `.macSettingsGlassTextEditor()`，标签放 Section header（或 sheet 标题承载其语义），不要再套 `MacFormRow`。
- 不生效时 `.macSettingsGlassField()` 自身回落 `.roundedBorder`，调用方不要在 platform 上写第二套输入框外观。

## 3. 提示 / 校验文字

- 说明文字（hint / footer）：`.font(.caption)` + `.foregroundColor(.secondary)`，统一放 **Section footer** 或**字段下方**；短 hint 可用 `MacFormRow(_:hint:)` 的 `hint` 参数（同一套 caption + secondary）。
- 错误红字：`.font(.caption)` + `.foregroundColor(.red)`，放在**触发控件下方**（如保存校验错误、测试失败结果）。
- 成功态绿字：`.font(.caption)` + `.foregroundColor(.green)`，同样放在触发控件 / 按钮下方。
- 警告态（如允许不安全 HTTP 的 footer）用 `.orange`，不放输入框里。

## 4. 按钮

- **Sheet 顶栏**（macOS 自定义 header，对齐 `TingFi/Mac/MacEQImportView.swift` 的 header）：
  - `HStack`：标题 `.font(.title2).fontWeight(.bold)` + `Spacer()` + 取消（`.keyboardShortcut(.cancelAction)`）+ 主操作（保存 / 导入 / 创建，`.keyboardShortcut(.defaultAction)`，随表单校验禁用）；整行 `.padding()`。
  - 有主操作按钮时用系统 `.borderedProminent` 或与现有 sheet 一致的默认 bordered 样式，同一批保持一致，不新造按钮外观。
- **底部操作行**：与顶栏同款——取消在左、主操作在右，主操作带 `.defaultAction` 快捷键。
- macOS 不使用 `NavigationStack` + `navigationTitle` + `.toolbar` 呈现 sheet 顶栏（会渲染成一条白块，与自制 header 不一致）；iOS 分支保留原 NavigationStack 语义。

## 5. 搜索框 / 紧凑字段（不在 Form 行里）

不在 `Form` 行里、与按钮并排或作为搜索栏的字段（如 `HStack` 搜索栏、列表行内改名框）：

- `TextField("", text: $query, prompt: Text(标签))`（空 title + prompt 放标签 / 占位文案）
- `.macSettingsGlassField()`
- `.accessibilityLabel(标签)`（prompt 文案同时作为无障碍标签）

与行内按钮并排时（如「保存」按钮紧挨输入框）按紧凑字段处理，不拆成 `MacFormRow`。

## 6. 禁止项

1. 带非空 label 的 `TextField` / `SecureField` 直接挂 `.macSettingsGlassField()`（标签会被包进圆角框里）。
2. 把示例地址 / 示例 URL（如 `http://192.168.1.100:8081`）当 label 传给 `TextField` / `SecureField`。
3. 同一屏混用两套输入框外观（自绘 `.roundedBorder` / 自加背景 / 另写一套玻璃配方）；外观只走 `.macSettingsGlassField()` 与 `.macSettingsGlassTextEditor()`。
4. 自造标签字号 / 颜色（标签用系统 `.body`，尺寸 / 间距走 `DesignTokens`）。
5. 在 macOS sheet 上用 `NavigationStack` + `navigationTitle` + `.toolbar` 当顶栏。
6. 数值输入用字符串绑定冒充数字字段（应用 `format:`）。

## 7. 例外清单

| 文件 | 理由 |
| --- | --- |
| `TingFi/Mac/MacSettingsGlassField.swift` | 输入框外观唯一实现本身（`MacGlassFieldSurface`），不适用「字段行」规则。 |
| `TingFi/Views/Shared/MacGlassPresentation.swift` | 跨端入口 `.macSettingsGlassField()` / `.macSettingsGlassTextEditor()` 定义处，iOS 透传。 |
| `TingFi/Views/Shared/LyricsDraftSheet.swift` | 共享 sheet 无 Form / Section：多行编辑器的标签语义由 sheet 标题承载；macOS 已是 `TextEditor` + `.macSettingsGlassTextEditor()`，iOS 自绘底不改。 |
| `TingFi/Mac/MacSmartPlaylistRuleViews.swift` 的条件行 | 一行是「字段 Picker + 操作符 Picker + 紧凑字段 + 删除按钮」，不是标签-控件表单行；字段按 `5 紧凑字段处理。 |

除上表外，全仓 macOS 表单字段都走 `MacFormRow` 或 `5 紧凑字段写法。

## 8. 标准示例

正确：

```swift
// Form 内（左标签 + 右控件）
MacFormRow(WebDAVStrings.serverURL) {
    HStack(spacing: DesignTokens.space8) {
        TextField("", text: $serverURL, prompt: Text(Self.exampleServerURL))
            .macSettingsGlassField()
        Button {
            showingAddressHelp = true
        } label: {
            Image(systemName: "questionmark.circle")
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(WebDAVStrings.addressHelpTitle)
    }
}

// 数值字段
MacFormRow("settings_download_max_speed".localized) {
    TextField("", value: $deleteSettings.downloadMaxSpeed, format: .number)
        .macSettingsGlassField()
}

// 紧凑字段（搜索栏）
TextField("", text: $query, prompt: Text("online_search_placeholder".localized))
    .macSettingsGlassField()
    .accessibilityLabel("online_search_placeholder".localized)
```

反例（禁止）：

```swift
// ❌ 带 label 的 TextField 挂玻璃：标签被框进去
TextField(WebDAVStrings.serverName, text: $displayName)
    .macSettingsGlassField()

// ❌ 示例地址当 label：框里出现一段示例地址，没有「服务器地址」标签
TextField("http://192.168.1.100:8081", text: $serverURL)
    .macSettingsGlassField()

// ❌ macOS sheet 用 NavigationStack 当顶栏（渲染成白块）
NavigationStack {
    Form { ... }
        .navigationTitle(WebDAVStrings.addServer)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button(WebDAVStrings.save) { save() } } }
}
```

## 9. 守卫

`TingFiMacTests/MacFormSpecContractTests.swift`（fail-closed）：
- 扫描 `TingFi/Mac/**` 与 Mac 白名单里 macOS 可达的共享文件（只取 macOS 分支），禁止「带非空 label 的 TextField / SecureField 挂 `.macSettingsGlassField()`」与「示例 URL 当 label」，报文件 + 行号；
- 点名断言 `TingFi/Views/OnlineLibrary/WebDAVServerEditorView.swift` 的 macOS 分支用 `MacFormRow` + `prompt:` 示例地址、不再用 `navigationTitle`；
- 点名断言迁移过的文件都走 `MacFormRow` 或紧凑字段写法；
- 自带反例自证：合成带 label 的 TextField + glass 片段必红，注释 / 字符串里的写法不算。
