//
//  WebDAVSessionFactory.swift
//  TingFi
//
//  网络曲库 · WebDAV 会话工厂（2026-12-21）。
//
//  - 唯一入口：WebDAVClient / WebDAVDownloader 在未注入 session（测试）时都从这里取。
//  - 默认走 ephemeral 配置（不落盘缓存 / cookie），每次按服务器信任开关新建；
//    delegate 由 URLSession 强持有，直到 session 释放。
//  - 只有显式开启「信任自签名证书」时才在 server trust 质询上放行系统信任评估结果；
//    其余质询一律 performDefaultHandling（不改 Basic 认证与其它认证路径）。
//

import Foundation

enum WebDAVSessionFactory {
    /// 按服务器信任开关创建 ephemeral 会话（真实网络路径）。
    static func makeSession(trustSelfSignedCertificate: Bool) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        let delegate = WebDAVServerTrustDelegate(trustSelfSignedCertificate: trustSelfSignedCertificate)
        return URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }
}

/// 服务器信任质询的纯决策（单测可直接断言；delegate 只执行不另写条件）。
enum WebDAVServerTrustPolicy {
    static func disposition(
        trustSelfSignedCertificate: Bool,
        authenticationMethod: String,
        hasServerTrust: Bool
    ) -> URLSession.AuthChallengeDisposition {
        guard trustSelfSignedCertificate,
              authenticationMethod == NSURLAuthenticationMethodServerTrust,
              hasServerTrust
        else {
            return .performDefaultHandling
        }
        return .useCredential
    }
}

/// URLSession 强持有本 delegate（直到 session 失效）；只有不可变存储属性 → 编译器校验的 Sendable。
final class WebDAVServerTrustDelegate: NSObject, URLSessionDelegate, Sendable {
    private let trustSelfSignedCertificate: Bool

    init(trustSelfSignedCertificate: Bool) {
        self.trustSelfSignedCertificate = trustSelfSignedCertificate
        super.init()
    }

    func urlSession(
        _: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let space = challenge.protectionSpace
        guard WebDAVServerTrustPolicy.disposition(
                  trustSelfSignedCertificate: trustSelfSignedCertificate,
                  authenticationMethod: space.authenticationMethod,
                  hasServerTrust: space.serverTrust != nil
              ) == .useCredential,
              let trust = space.serverTrust
        else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }
}
