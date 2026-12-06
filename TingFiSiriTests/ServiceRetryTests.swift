//
//  ServiceRetryTests.swift
//  TingFiSiriTests
//
//  Pins the retry policy itself: it must absorb LinkServices/XPC transport
//  failures exactly once, and must never swallow a real failure.
//

import XCTest

final class ServiceRetryTests: XCTestCase {
    private func linkServicesError() -> NSError {
        NSError(
            domain: "com.apple.linkd",
            code: 1,
            userInfo: [
                NSLocalizedDescriptionKey:
                    "The operation couldn't be completed. (LNConnectionErrorCodeOperationFailure error 1.)",
            ]
        )
    }

    func testMatchesLinkServicesDescription() {
        XCTAssertTrue(ServiceRetry.isServiceInterruption(linkServicesError()))
    }

    func testMatchesXPCConnectionInterrupted() {
        XCTAssertTrue(
            ServiceRetry.isServiceInterruption(
                NSError(domain: NSCocoaErrorDomain, code: 4097)
            )
        )
        XCTAssertTrue(
            ServiceRetry.isServiceInterruption(
                NSError(
                    domain: "NSCocoaErrorDomain",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "XPCConnectionInterrupted"]
                )
            )
        )
    }

    func testDoesNotMatchAppErrors() {
        XCTAssertFalse(
            ServiceRetry.isServiceInterruption(
                NSError(domain: "com.daxmate.qqplayer.ios", code: 42)
            )
        )
        XCTAssertFalse(ServiceRetry.isServiceInterruption(XCTSkip("empty library")))
    }

    func testRetriesOnceOnServiceInterruption() async throws {
        var attempts = 0
        try await ServiceRetry.run(delayNanoseconds: 0) {
            attempts += 1
            if attempts == 1 { throw self.linkServicesError() }
        }
        XCTAssertEqual(attempts, 2, "A service interruption must be retried exactly once")
    }

    func testDoesNotRetryAppErrors() async {
        var attempts = 0
        do {
            try await ServiceRetry.run(delayNanoseconds: 0) {
                attempts += 1
                throw NSError(domain: "com.daxmate.qqplayer.ios", code: 42)
            }
            XCTFail("An app error must propagate instead of being retried")
        } catch {
            XCTAssertEqual(attempts, 1, "An app error must not be retried")
        }
    }

    func testSurfacesPersistentServiceInterruption() async {
        var attempts = 0
        do {
            try await ServiceRetry.run(delayNanoseconds: 0) {
                attempts += 1
                throw self.linkServicesError()
            }
            XCTFail("A repeated interruption must surface after the single retry")
        } catch {
            XCTAssertEqual(attempts, 2, "Only one retry is allowed")
            XCTAssertTrue(ServiceRetry.isServiceInterruption(error))
        }
    }
}
