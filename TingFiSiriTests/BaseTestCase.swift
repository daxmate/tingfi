//
//  BaseTestCase.swift
//  TingFiSiriTests
//
//  Shared XCUITest base exposing typed accessors for the app's intents,
//  entities and enums via the AppIntentsTesting framework. Tests drive the
//  real app across the IPC boundary, so the library on the test device
//  determines how much each test can exercise — helpers skip gracefully
//  when the library is empty.
//

import AppIntentsTesting
import XCTest

/// Retry policy for the App Intents test suite.
///
/// On the self-hosted runner a contended simulator host makes LinkServices
/// answer with `LNConnectionErrorCodeOperationFailure` (timeout) or
/// `XPCConnectionInterrupted`. Those never originate in the app, so one retry
/// removes the noise without weakening a single assertion: XCTAssert failures
/// are not thrown, and app-thrown errors fail the match and propagate as-is.
enum ServiceRetry {
    /// Delay before the single retry. Overridable so the policy itself can be
    /// tested without paying the real backoff.
    static let defaultDelay: UInt64 = 3_000_000_000

    static func run(
        delayNanoseconds: UInt64 = defaultDelay,
        _ body: () async throws -> Void
    ) async throws {
        do {
            try await body()
        } catch {
            guard isServiceInterruption(error) else { throw error }
            print("⚠️ App Intents service interruption, retrying once: \(error)")
            try await Task.sleep(nanoseconds: delayNanoseconds)
            try await body()
        }
    }

    /// Conservative matcher: only LinkServices / XPC transport failures. It
    /// reads the rendered description because LinkServices surfaces its
    /// `LNConnectionErrorCode` in localized text rather than a stable domain.
    static func isServiceInterruption(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain, nsError.code == 4097 {
            return true // NSXPCConnectionInterrupted
        }
        let rendered = String(describing: error) + " " + nsError.domain
        return rendered.contains("LNConnectionError")
            || rendered.contains("XPCConnectionInterrupted")
    }
}

class BaseTestCase: XCTestCase {
    @MainActor
    let app = XCUIApplication()

    let definitions = IntentDefinitions(bundleIdentifier: "com.daxmate.qqplayer.ios")

    // MARK: - Intent definitions

    var resumePlaybackDefinition: AppIntentDefinition {
        definitions.intents["ResumePlaybackIntent"]
    }

    var favoriteCurrentSongDefinition: AppIntentDefinition {
        definitions.intents["FavoriteCurrentSongIntent"]
    }

    var playAudioDefinition: AppIntentDefinition {
        definitions.intents["PlayAudioIntent"]
    }

    var updateAffinityDefinition: AppIntentDefinition {
        definitions.intents["UpdateAudioAffinityIntent"]
    }

    var addToPlaylistDefinition: AppIntentDefinition {
        definitions.intents["AddToPlaylistIntent"]
    }

    var generateMixDefinition: AppIntentDefinition {
        definitions.intents["GenerateMixIntent"]
    }

    // MARK: - Test-support intents (DEBUG builds only)

    var clearSpotlightDefinition: AppIntentDefinition {
        definitions.intents["ClearSpotlightIntent"]
    }

    var reindexSpotlightDefinition: AppIntentDefinition {
        definitions.intents["ReindexSpotlightIntent"]
    }

    // MARK: - Entity definitions

    var songEntityDefinition: AppEntityDefinition {
        definitions.entities["SongEntity"]
    }

    var albumEntityDefinition: AppEntityDefinition {
        definitions.entities["AlbumEntity"]
    }

    var artistEntityDefinition: AppEntityDefinition {
        definitions.entities["ArtistEntity"]
    }

    var playlistEntityDefinition: AppEntityDefinition {
        definitions.entities["PlaylistEntity"]
    }

    // MARK: - Enum definitions

    var affinityStateDefinition: AppEnumDefinition {
        definitions.enums["AffinityState"]
    }

    // MARK: - Setup

    @MainActor
    override func setUp() async throws {
        try await super.setUp()
        continueAfterFailure = false
        app.launch()
    }

    // MARK: - Helpers

    /// The first IPC call after a fresh install can race the system's
    /// ingestion of the app's App Intents metadata (403 from
    /// AppIntentsServicesMetadataErrorDomain) — wait and retry once.
    func entitiesWithRetry(
        _ definition: AppEntityDefinition,
        matching string: String
    ) async throws -> [AnyAppEntity] {
        do {
            return try await definition.entities(matching: string)
        } catch {
            try await Task.sleep(nanoseconds: 3_000_000_000)
            return try await definition.entities(matching: string)
        }
    }

    // MARK: - Service-level retry

    /// Runs `body`, retrying it once when it failed because the App Intents
    /// service dropped the XPC connection instead of because TingFi
    /// misbehaved. See `ServiceRetry` for the matching rules.
    func retryingOnServiceInterruption(
        _ body: () async throws -> Void
    ) async throws {
        try await ServiceRetry.run(body)
    }

    /// Returns Spotlight-indexed songs, forcing a reindex once if the index
    /// is empty (fresh simulator install).
    func indexedSongs() async throws -> [AnyAppEntity] {
        var songs = try await songEntityDefinition.spotlightQuery()
        if songs.isEmpty {
            try await reindexSpotlightDefinition.makeIntent().run()
            songs = try await songEntityDefinition.spotlightQuery()
        }
        return songs
    }

    /// First indexed song, or skips the test when the library is empty.
    func requireAnySong() async throws -> AnyAppEntity {
        let songs = try await indexedSongs()
        guard let song = songs.first else {
            throw XCTSkip("The library on this device is empty — add music to exercise this test.")
        }
        return song
    }
}
