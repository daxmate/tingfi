//
//  GesturePracticeStoreTests.swift
//  TingFiTests
//
//  手势练习场本机通关标记：三关独立、全过才 completed、reset 清空。
//  每个用例用独立 UserDefaults suite，不污染 standard。
//

import Foundation
import Testing

@testable import TingFi

@Suite("GesturePracticeStore 本机通关标记")
struct GesturePracticeStoreTests {
    /// 独立 suite + 立即清空，避免跨用例残留
    private func makeStore() -> GesturePracticeStore {
        let suite = "GesturePracticeStoreTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return GesturePracticeStore(defaults: defaults)
    }

    @Test("初始三关均未通过")
    func initiallyEmpty() {
        let store = makeStore()
        for level in PracticeLevel.allCases {
            #expect(!store.hasPassed(level))
        }
        #expect(!store.isCompleted)
    }

    @Test("三关独立，全过才算完成")
    func levelsAreIndependent() {
        let store = makeStore()

        store.markPassed(.swipeTrack)
        store.markPassed(.expandControls)
        #expect(store.hasPassed(.swipeTrack))
        #expect(store.hasPassed(.expandControls))
        #expect(!store.hasPassed(.karaoke))
        #expect(!store.isCompleted)

        store.markPassed(.karaoke)
        #expect(store.isCompleted)
    }

    @Test("重复标记同一关幂等")
    func markIsIdempotent() {
        let store = makeStore()
        store.markPassed(.karaoke)
        store.markPassed(.karaoke)
        #expect(store.hasPassed(.karaoke))
        #expect(!store.isCompleted)
    }

    @Test("reset 清空全部关卡")
    func resetClearsEverything() {
        let store = makeStore()
        for level in PracticeLevel.allCases {
            store.markPassed(level)
        }
        #expect(store.isCompleted)

        store.reset()
        for level in PracticeLevel.allCases {
            #expect(!store.hasPassed(level))
        }
        #expect(!store.isCompleted)
    }

    @Test("不同 UserDefaults suite 互不影响")
    func suitesAreIsolated() {
        let first = makeStore()
        let second = makeStore()

        first.markPassed(.swipeTrack)
        #expect(first.hasPassed(.swipeTrack))
        #expect(!second.hasPassed(.swipeTrack))
    }

    @Test("关卡顺序与标识稳定")
    func levelOrderIsStable() {
        #expect(PracticeLevel.allCases == [.swipeTrack, .expandControls, .karaoke])
        #expect(PracticeLevel.swipeTrack.id == "swipeTrack")
        #expect(PracticeLevel.allCases.count == 3)
    }
}
