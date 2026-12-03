// Streaming against the Rust core itself, with no account: the status reads as the model's
// types, in folders of the tests' own nobody is signed in, and what the build has decides the
// rest. A build with the services (the default) lists both and asks for a sign-in before
// anything else; a store build (`crates/apple/build.sh --store`) answers that it has none
// (stream_off.rs). Nothing goes online and no sign-in page is asked for.

import Foundation
import Testing

@testable import BitSpringCore
import BitSpringModel

@MainActor
@Suite struct StreamingOnTheCoreTests {
    @Test func theStatusSaysWhatTheBuildHas() async throws {
        let api = PlayerApi(backend: Core.backend)
        let status = try await api.streamingStatus()
        if status.available {
            #expect(status.accounts.map(\.service) == streamingServices)
            #expect(status.accounts.allSatisfy { !$0.signedIn })
            #expect(streamQualities.contains(status.quality))
            for command in ["search", "favorites"] {
                do {
                    if command == "search" { _ = try await api.streamingSearch("qobuz", "silence") } else { _ = try await api.streamingFavorites("tidal") }
                    Issue.record("\(command) answered signed out")
                } catch {
                    let e = engineError(error)
                    #expect(e.code == "signInNeeded" && ["Qobuz", "TIDAL"].contains(e.service ?? ""))
                }
            }
        } else {
            #expect(status.accounts.isEmpty)
            do {
                _ = try await api.streamingSearch("qobuz", "silence")
                Issue.record("searched without the services")
            } catch {
                #expect(engineError(error).code == "streamingOff")
            }
        }
        // The answer of a sign-in page nobody waits for goes nowhere.
        try await api.streamingLoginResult(nil)
    }
}
