// The quality check, the dynamics and the rip check's cache against the Rust core itself, on the
// silent library (PlaylistsOnTheCoreTests): the model's types as the core answers them. Nothing
// plays, and nothing goes online: the rip check itself (one request to the CUETools Database)
// is never run here, only its cache is read.

import Foundation
import Testing

@testable import BitSpringCore
import BitSpringModel

@MainActor
@Suite(.serialized, .enabled(if: FileManager.default.fileExists(atPath: "/opt/homebrew/bin/ffmpeg")))
struct ChecksOnTheCoreTests {
    @Test func silenceIsTooQuietToTellAndIsKept() async throws {
        let files = try await SilentMusic.files()
        let api = PlayerApi(backend: Core.backend)
        let path = try #require(files["none"])
        // The whole file decoded; silence says nothing, so there is nothing to judge.
        let report = try await api.qualityCheck(path)
        #expect(report.verdict.kind == "inconclusive")
        #expect(report.sampleRate == 44100 && report.bits == 16 && report.clipped == 0)
        #expect(report.spectrum.count == 400 && report.analysedSecs < 3)
        #expect(verdictDetail(report).key == "q.d.short")
        // Kept: asked again, it is known at once; a file never checked is not.
        let cached = try await api.qualityCached([path, files["spare"]!])
        #expect(cached.count == 2 && cached[0]?.verdict.kind == "inconclusive" && cached[1] == nil)
        // The dynamics: the handshake answers everything once, then nothing new for its revision.
        let first = try await api.dynamics(nil)
        #expect(first.tracks != nil && first.albums != nil)
        let again = try await api.dynamics(first.rev)
        #expect(again.rev == first.rev && again.tracks == nil)
    }

    @Test func aRipCheckNeverRunIsNotKnown() async throws {
        let files = try await SilentMusic.files()
        let api = PlayerApi(backend: Core.backend)
        #expect(try await api.ripCached([files["synced"]!, files["plain"]!]) == nil)
        #expect(try await api.ripProgress() == nil)
    }
}
