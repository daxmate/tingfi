//
//  SyncPlaybackRemoteWiring.swift
//  TingFi
//
//  T14（2026-12-11）Mac 侧遥控播放接线的持有者。
//
//  从 SyncHostCenter 拆出（单文件 600 行纪律）：会话 → 遥控宿主的 attach/detach、
//  「允许已配对设备遥控播放」开关的读写都集中在这里；SyncHostCenter 只保留一行
//  持有与三个生命周期调用。默认关闭。
//

import Foundation

@MainActor
final class SyncPlaybackRemoteWiring {
    static let allowsRemotePlaybackDefaultsKey = "sync.allowsPairedDevicePlaybackControl.v1"

    private var hosts: [ObjectIdentifier: SyncPlaybackRemoteHost] = [:]
    private let executor = PlayerEnginePlaybackRemote()

    var allowsPlaybackControl: Bool {
        get {
            UserDefaults.standard.object(forKey: Self.allowsRemotePlaybackDefaultsKey) as? Bool ?? false
        }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.allowsRemotePlaybackDefaultsKey)
            accessDidChange()
        }
    }

    /// 开关变化后通知已挂载宿主立即重估授权（从关到开时立即补推当前状态）。
    func accessDidChange() {
        for host in hosts.values {
            host.accessDidChange()
        }
    }

    /// ready 会话 → 挂一个遥控宿主（同一会话幂等）。
    func attach(to session: SyncPeerSession) {
        let key = ObjectIdentifier(session)
        guard hosts[key] == nil else { return }
        let defaultsKey = Self.allowsRemotePlaybackDefaultsKey
        let host = SyncPlaybackRemoteHost(
            session: session,
            executor: executor,
            isEnabled: { UserDefaults.standard.object(forKey: defaultsKey) as? Bool ?? false }
        )
        hosts[key] = host
        AppLog.info(.sync, "🎛️ playback remote host attached (peer=\(Self.shortPeerID(session)))")
    }

    /// 只拆连接在这个会话上的遥控宿主。
    func detach(session: SyncPeerSession) {
        let key = ObjectIdentifier(session)
        guard let host = hosts.removeValue(forKey: key) else { return }
        host.stop()
        AppLog.info(.sync, "🎛️ playback remote host detached (peer=\(Self.shortPeerID(session)))")
    }

    func detachAll() {
        let current = Array(hosts.values)
        hosts.removeAll()
        current.forEach { $0.stop() }
    }

    private static func shortPeerID(_ session: SyncPeerSession) -> String {
        let peerID = session.peerHelloValue?.deviceID ?? ""
        return peerID.isEmpty ? "未知" : String(peerID.prefix(8))
    }
}

extension SyncHostCenter {
    /// T14：允许已配对设备遥控播放（持久化在 SyncPlaybackRemoteWiring；缺省 false）。
    var allowsRemotePlayback: Bool {
        get { remotePlayback.allowsPlaybackControl }
        set {
            stateChanges.send()
            remotePlayback.allowsPlaybackControl = newValue
        }
    }
}
