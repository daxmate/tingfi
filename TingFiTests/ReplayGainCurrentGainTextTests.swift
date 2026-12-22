//
//  ReplayGainCurrentGainTextTests.swift
//  TingFiTests
//
//  当前增益行文案（2026-12-22）：模板保留 %.1f，代入后不得露出未替换占位符，并带符号显示。
//

import Testing
@testable import TingFi

struct ReplayGainCurrentGainTextTests {
    @Test("增益文案代入后不含 %.1f 占位符，并带符号显示")
    func formatsCurrentGainWithoutPlaceholder() {
        let template = Localized.replayGainCurrentGain
        #expect(template.contains("%.1f"), "模板应从 Localizable.strings 保留 %.1f（本批不改模板）")

        let positive = ReplayGainCurrentGainText.format(gainDB: 3.24, template: template)
        #expect(!positive.contains("%."), "渲染后不得残留未代入占位符：\(positive)")
        #expect(positive.contains("+3.2"), "正增益应带符号：\(positive)")

        let negative = ReplayGainCurrentGainText.format(gainDB: -1.26, template: template)
        #expect(!negative.contains("%."), "渲染后不得残留未代入占位符：\(negative)")
        #expect(negative.contains("-1.3"), "负增益应带符号：\(negative)")
    }
}
