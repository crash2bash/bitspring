// The quality check, the dynamics and the rip check: the verdicts in the web UI's words
// (quality.ts), the DR order (TrackTable.svelte), whether an album looks like a CD rip and what
// its check says (Library.svelte), the chart's geometry (QualityDialog.svelte), and the checks
// on the stand-in core.

import BitSpringCore
import Foundation
import Testing

@testable import BitSpringModel

private func report(_ kind: String, rate: Int = 96000, cutoff: Double? = nil, wall: Bool = false, secs: Double = 60) -> QualityReport {
    QualityReport(verdict: QualityVerdict(kind: kind), sampleRate: rate, cutoffHz: cutoff, wall: wall, analysedSecs: secs)
}

@Suite struct QualityWordsTests {
    @Test func eachVerdictHasItsSentence() {
        #expect(verdictDetail(report("genuine")) == Words("q.d.genuineFull"))
        #expect(verdictDetail(report("genuine", cutoff: 38_000)) == Words("q.d.genuineHigh", ["khz": 38]))
        #expect(verdictDetail(report("genuine", rate: 44100, cutoff: 19_800)) == Words("q.d.genuineFade", ["khz": 19.8]))
        #expect(verdictDetail(report("upsampled", cutoff: 22_050, wall: true)) == Words("q.d.upsampled", ["khz": 22.05, "rate": 96]))
        // No wall: the mirror image gave it away; the old file's rate is twice the cutoff.
        #expect(verdictDetail(report("upsampled", rate: 192_000, cutoff: 24_000)) == Words("q.d.mirror", ["khz": 24, "rate": 192, "from": 48]))
        #expect(verdictDetail(report("fromLossy", rate: 44100, cutoff: 16_000, wall: true)) == Words("q.d.fromLossy", ["khz": 16]))
        #expect(verdictDetail(report("padded")).key == "q.d.padded")
        #expect(verdictDetail(report("lossy")).key == "q.d.lossy")
        #expect(verdictDetail(report("dsd")).key == "q.d.dsd")
        #expect(verdictDetail(report("inconclusive", secs: 2.1)).key == "q.d.short")
        #expect(verdictDetail(report("inconclusive", rate: 44100, cutoff: 19_500, wall: true)) == Words("q.d.wallAmbiguous", ["khz": 19.5]))
        #expect(verdictDetail(report("inconclusive", rate: 48000, cutoff: 15_500)) == Words("q.d.gradualLow", ["khz": 15.5]))
    }

    @Test func inEnglish() {
        #expect(english.verdictText(report("fromLossy", rate: 44100, cutoff: 16_000, wall: true))
            == "Everything above 16 kHz is cut off sharply, the way MP3 and AAC encoders do it. A lossless copy can't bring back what they removed.")
        #expect(english.verdictText(report("upsampled", rate: 192_000, cutoff: 24_000)).contains("made from a 48 kHz one"))
        #expect(english.verdictLabel("padded") == "16 bits in 24")
        // Most common first; counts only when there is more than one kind.
        let album = [report("upsampled"), report("genuine"), report("upsampled")]
        #expect(english.qualitySummary(album) == "Upsampled (2), Looks genuine (1)")
        #expect(english.qualitySummary([report("upsampled")]) == "Upsampled")
        #expect(english.dynamicsLine(Dynamics(dr: 9.4, lra: 6.6)) == "DR 9, loudness range 7 LU")
        #expect(english.dynamicsLine(nil) == "")
        #expect(english.drFigure(Dynamics(dr: 11.5)) == "12")
        #expect(english.drFigure(nil) == "–")
    }

    @Test func badges() {
        #expect(BadgeTone("upsampled") == .suspect && BadgeTone("fromLossy") == .suspect && BadgeTone("padded") == .suspect)
        #expect(BadgeTone("genuine") == .ok)
        #expect(BadgeTone("inconclusive") == .open && BadgeTone("lossy") == .open && BadgeTone("dsd") == .open)
    }

    @Test func anAlbumIsCheckedWhenEveryTrackIsCheckedAndMeasured() {
        let q = ["a": report("genuine"), "b": report("genuine")]
        #expect(albumChecked(["a", "b"], quality: q, dynamics: ["a": Dynamics(dr: 9), "b": Dynamics(dr: 8)]))
        // Checked before the dynamics were measured: still owes those.
        #expect(!albumChecked(["a", "b"], quality: q, dynamics: ["a": Dynamics(dr: 9)]))
        #expect(!albumChecked([], quality: q, dynamics: [:]))
    }

    @Test func theChartsGeometry() {
        // QualityDialog.svelte: at least 280 wide, 40% as high within 160...210.
        let r = QualityReport(verdict: QualityVerdict(kind: "upsampled"), sampleRate: 96000, cutoffHz: 22050, wall: true, spectrum: [-23, -60, -140, -141])
        let c = SpectrumChart(width: 560, report: r)
        #expect(c.height == 210 && c.top == -20 && c.bottom == -140)
        #expect(SpectrumChart(width: 200, report: r).width == 280)
        #expect(SpectrumChart(width: 300, report: r).height == 160)
        // 48 kHz over 512 points: a label every 10 kHz; the CD's line; the cutoff at its wall.
        #expect(c.xStep == 10_000 && c.xTicks == [0, 10_000, 20_000, 30_000, 40_000])
        #expect(c.yTicks == [-20, -50, -80, -110, -140])
        #expect(c.showsCd && c.cutoff == 22050 && c.suspect)
        #expect(c.x(0) == 38 && c.y(-20) == 10 && c.y(-200) == c.padT + c.plotHeight)
        // A CD-rate file: no CD line; a gradual fade draws no cutoff.
        let cd = SpectrumChart(width: 560, report: report("genuine", rate: 44100, cutoff: 19_800))
        #expect(!cd.showsCd && cd.cutoff == nil)
    }
}

/// The DR order, as TrackTable.svelte's.
@Suite struct DrOrderTests {
    @Test func byDrWithTheUnmeasuredLast() {
        let lib = FakeLibrary.demo(root: "/m", playerPaths: (1...5).map { "/m/p\($0).flac" })
        let index = LibraryIndex(albums: lib.albums, tracks: lib.tracks, order: TextOrder(locale: Locale(identifier: "en")), unknownLabel: unknownArtist)
        let rows = Array(index.trackRows.prefix(6))
        let dr = [rows[0].track.path: 7.0, rows[1].track.path: 14.2, rows[2].track.path: 9.5, rows[3].track.path: 12]
        let down = sortTracks(rows, .dr, ascending: false, marks: MarkSnapshot(), dr: dr).map(\.track.path)
        #expect(Array(down.prefix(4)) == [rows[1], rows[3], rows[2], rows[0]].map(\.track.path))
        let up = sortTracks(rows, .dr, ascending: true, marks: MarkSnapshot(), dr: dr).map(\.track.path)
        #expect(Array(up.prefix(4)) == [rows[0], rows[2], rows[3], rows[1]].map(\.track.path))
        // Not measured: last whichever way, in album order.
        #expect(Set(down.suffix(2)) == Set([rows[4].track.path, rows[5].track.path]))
        #expect(Set(up.suffix(2)) == Set([rows[4].track.path, rows[5].track.path]))
        // A new pick of DR starts from the lowest, as the web's (only lengths, formats and stars
        // start from the top).
        #expect(nextTrackSort(.title, ascending: true, picked: .dr) == (.dr, true))
        #expect(nextTrackSort(.dr, ascending: true, picked: .dr) == (.dr, false))
    }
}

@Suite struct RipRulesTests {
    private func track(_ n: Int, rate: Int = 44100, bits: Int? = 16, channels: Int = 2, lossless: Bool = true) -> LibTrack {
        LibTrack(path: "/m/\(n).flac", title: "T\(n)", artist: nil, album: "A", trackNumber: n, duration: 200, sampleRate: rate, bits: bits, channels: channels, format: "FLAC", lossless: lossless, albumId: "a", hiRes: false)
    }

    @Test func whatLooksLikeACdRip() {
        #expect(ripFit([track(1), track(2)]))
        #expect(!ripFit([]))
        #expect(!ripFit([track(1), track(2, bits: 24)]))
        #expect(!ripFit([track(1, rate: 48000)]))
        #expect(!ripFit([track(1, channels: 1)]))
        #expect(!ripFit([track(1, bits: nil, lossless: false)]))
    }

    @Test func whenItIsOfferedAndWhatItSays() {
        let unknown = RipResult(kind: "checked", status: "unknown")
        let partly = RipResult(kind: "checked", status: "partly", known: 12, tracks: [true, false, nil, false])
        #expect(ripOffer(fit: true, nil))
        #expect(ripOffer(fit: true, unknown))
        #expect(!ripOffer(fit: true, partly))
        #expect(!ripOffer(fit: false, nil))
        #expect(ripMiss(partly, 1) && !ripMiss(partly, 0) && !ripMiss(partly, 2) && !ripMiss(partly, 9))
        #expect(ripBad(partly) && !ripBad(unknown) && !ripBad(RipResult(kind: "unfit", why: "frames")))
        #expect(ripBadTracks(partly, numbers: [1, 2, 3, nil]) == [2, 4])
        #expect(english.ripText(partly, numbers: [1, 2, 3, 4]) == "tracks 2, 4 differ from other people's rips of this disc, the rest match. Those tracks were probably ripped with errors.")
        #expect(english.ripText(RipResult(kind: "checked", status: "verified", matching: 1, known: 3, offset: -6), numbers: [])
            == "verified. The audio is the same as in 1 other rip of this disc. It is another pressing: its audio is shifted by 6 samples.")
        #expect(english.ripText(RipResult(kind: "checked", status: "different", known: 5), numbers: []) == "it matches nothing in the database, which holds 5 rips of this disc.")
        #expect(english.ripText(unknown, numbers: []).hasPrefix("this disc isn't in the database yet"))
        #expect(english.ripText(RipResult(kind: "unfit", why: "frames"), numbers: []).hasPrefix("not checked. A track isn't a whole number"))
    }

    @Test func theCoresAnswersDecode() throws {
        let checked = try JSONDecoder().decode(RipResult.self, from: Data(#"{"kind":"checked","status":"partly","matching":0,"known":12,"offset":0,"tracks":[true,false,null],"checkedAt":5}"#.utf8))
        #expect(checked.tracks == [true, false, nil] && checked.known == 12)
        let unfit = try JSONDecoder().decode(RipResult.self, from: Data(#"{"kind":"unfit","why":"format"}"#.utf8))
        #expect(unfit.why == "format" && unfit.tracks.isEmpty)
        let q = try JSONDecoder().decode(QualityReport.self, from: Data(#"{"verdict":{"kind":"padded","bits":16},"sampleRate":96000,"bits":24,"effectiveBits":16,"cutoffHz":41000,"wall":false,"spectrum":[-20.5,-30],"peakDb":-0.3,"clipped":0,"analysedSecs":12.5}"#.utf8))
        #expect(q.verdict.bits == 16 && q.cutoffHz == 41000 && q.spectrum.count == 2)
        let d = try JSONDecoder().decode(DynamicsUpdate.self, from: Data(#"{"rev":3,"tracks":null,"albums":null}"#.utf8))
        #expect(d.rev == 3 && d.tracks == nil)
    }
}

/// The checks through their stores, on the stand-in core.
@MainActor
@Suite struct AlbumChecksTests {
    private func make(_ scene: DemoScene = .bitPerfect) async throws -> (LibraryStore, AlbumChecks, FakeBackend) {
        let backend = FakeBackend(scene: scene, platform: .iPhone)
        backend.quick = true
        let api = PlayerApi(backend: backend)
        let settings = UiSettings(values: [:])
        let player = PlayerStore(api: api, settings: settings)
        let library = LibraryStore(api: api, settings: settings, player: player, strings: english)
        try await library.refresh()
        return (library, AlbumChecks(api: api, library: library), backend)
    }

    @Test func checkingAnAlbumFillsTheVerdictsAndTheDynamics() async throws {
        let (library, checks, backend) = try await make()
        let album = try #require(library.albums.first { $0.title == "Polar Night Suite" })
        #expect(!checks.checked(album))
        #expect(library.dynamics.isEmpty && !library.anyDynamics)
        await checks.checkQuality(album).value
        #expect(checks.checking == nil)
        #expect(checks.reports(album).count == 6)
        #expect(english.qualitySummary(checks.reports(album)) == "Upsampled")
        // The same pass measured the dynamics: the rows' DR, the album's figures, the DR order.
        #expect(library.tracks(of: album).allSatisfy { library.dynamics[$0.path]?.dr != nil })
        #expect(library.albumDynamics[album.id]?.dr != nil && library.anyDynamics)
        #expect(checks.checked(album))
        // Known from now on: what the core keeps comes back when the album opens again.
        let again = AlbumChecks(api: PlayerApi(backend: backend), library: library)
        await again.loadCached(album)
        #expect(again.reports(album).count == 6)
    }

    @Test func oneTrackFromItsMenu() async throws {
        let (library, checks, _) = try await make()
        let album = try #require(library.albums.first { $0.title == "Late Night Sessions" })
        let track = library.tracks(of: album)[1]
        await checks.checkTrack(track).value
        #expect(checks.quality[track.path]?.verdict.kind == "fromLossy")
        #expect(checks.shown == track)
        #expect(library.dynamics[track.path] != nil)
    }

    @Test func dynamicsAreFetchedOnlyWhenSomethingNewWasMeasured() async throws {
        let (library, _, _) = try await make(.levelling)
        // Levelling has measured two fifths of the library.
        let measured = library.dynamics.count
        #expect(measured > 0 && measured < library.tracks.count)
        await library.loadDynamics()
        #expect(library.dynamics.count == measured)
    }

    @Test func theRipCheck() async throws {
        let (library, checks, backend) = try await make()
        let late = try #require(library.albums.first { $0.title == "Late Night Sessions" })
        #expect(ripFit(library.tracks(of: late)))
        checks.ripAsking = late.id
        await checks.checkRip(late).value
        #expect(checks.ripAsking == nil && checks.ripping == nil)
        #expect(checks.rips[late.id]?.status == "partly")
        #expect(ripMiss(checks.rips[late.id], 1))
        #expect(!ripOffer(fit: true, checks.rips[late.id]))
        #expect(backend.ripLookups == 1)
        // Not whole CD frames: nothing is asked of the database.
        let demos = try #require(library.albums.first { $0.title == "Basement Demos" })
        await checks.checkRip(demos).value
        #expect(checks.rips[demos.id]?.kind == "unfit")
        #expect(backend.ripLookups == 1)
    }

    @Test func theDatabaseOutOfReach() async throws {
        let (library, checks, _) = try await make(.ripOffline)
        let album = try #require(library.albums.first { $0.artist == "The Long Corridors" })
        await checks.checkRip(album).value
        #expect(checks.rips[album.id] == nil)
        let error = try #require(checks.ripError)
        #expect(error.album == album.id && error.error.code == "serviceUnreachable")
        #expect(english.t("rip.error", ["error": english.errorText(error.error)]).hasPrefix("Couldn't verify the rip: couldn't reach CUETools Database"))
        // Offered again.
        #expect(ripOffer(fit: true, checks.rips[album.id]))
    }
}

/// The album's own folder (Library.svelte's `albumFolder`): skippable only inside a library folder.
@Suite struct AlbumFolderTests {
    @Test func theFolderAllTheFilesAreIn() {
        let folders = ["/Music", "/Volumes/NAS/Rips"]
        #expect(FolderPlace.albumFolder(["/Music/Ada Kerr/Small Hours/01 a.flac", "/Music/Ada Kerr/Small Hours/02 b.flac"], folders: folders) == "/Music/Ada Kerr/Small Hours")
        // Two discs in folders of their own: the folder above them.
        #expect(FolderPlace.albumFolder(["/Music/X/Box/CD1/01.flac", "/Music/X/Box/CD2/01.flac"], folders: folders) == "/Music/X/Box")
        // A CUE sheet's tracks name their image file.
        #expect(FolderPlace.albumFolder(["/Music/Y/Live/live.flac#cue:1-2", "/Music/Y/Live/live.flac#cue:2-"], folders: folders) == "/Music/Y/Live")
        // A library folder itself, or outside the library: not here.
        #expect(FolderPlace.albumFolder(["/Music/01.flac"], folders: folders) == nil)
        #expect(FolderPlace.albumFolder(["/Elsewhere/a/01.flac"], folders: folders) == nil)
        #expect(FolderPlace.albumFolder([], folders: folders) == nil)
    }

    @Test func itsName() {
        let docs = "/var/mobile/Containers/Data/Application/ABC/Documents"
        #expect(FolderPlace.label("\(docs)/Ada Kerr/Small Hours", folders: [docs], platform: .iPhone) == "Ada Kerr / Small Hours")
        #expect(FolderPlace.label("/Music/Ada Kerr/Small Hours", folders: ["/Music"], platform: .mac) == "/Music/Ada Kerr/Small Hours")
    }
}
