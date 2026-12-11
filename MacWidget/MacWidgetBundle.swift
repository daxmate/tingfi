//
//  MacWidgetBundle.swift
//  TingFiMacWidget
//
//  小组件扩展入口。目前只有一个「正在播放」小组件。
//

import SwiftUI
import WidgetKit

@main
struct MacWidgetBundle: WidgetBundle {
    var body: some Widget {
        MacPlayerWidget()
    }
}
