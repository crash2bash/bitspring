// The shared translations as the native apps read them, the language picked as the web UI and
// Android pick it, and the settings file in the web UI's terms.

import Foundation
import Testing

@testable import BitSpringModel

/// Every key the native screens look up. A key missing from a language falls back to English,
/// but none should: the dictionaries are complete, and this keeps them so for these screens.
let nativeKeys = """
    tab.player tab.library tab.eq tab.queue np.faces np.face.cover np.face.signal np.face.lyrics np.openSignal
    np.idle np.hintIos np.hint np.promise signal.bitPerfect signal.processing lamp.error lamp.noSignal lamp.clipping
    lamp.unchanged lamp.altered lamp.crossfade source.file source.bits source.waiting chain.file chain.test
    chain.engine chain.processing chain.unchanged chain.integer chain.float chain.hal chain.headphones chain.lossy
    chain.lossless verdict.empty verdict.dop verdict.bitPerfect verdict.network verdict.lossy verdict.processed
    verdict.changed verdict.iosVolume verdict.iosVolumeWired unit.khz unit.mhz unit.bit dev.choose dev.dialog dev.default dev.upTo
    dev.noBitPerfect dev.exclusive dev.exclusiveHelp dev.iosNote dev.speaker transport.BuiltIn enh.button enh.dialog
    enh.forDevice enh.perDevice enh.eq enh.eqHelp eq.title settings.label settings.language settings.system
    settings.about common.play common.pause common.next common.prev common.shuffle common.cover repeat.off repeat.all
    repeat.one fav.add fav.remove mini.openPlayer queue.clear queue.remove queue.emptyIos queue.empty lyrics.none
    lyrics.noneHelp lib.label err.play err.devices mixer.ios mixer.mac list.sep lib.back
    lib.section lib.albums lib.artists lib.tracks lib.genres lib.search lib.sortLabel lib.sort.artist lib.sort.title
    lib.sort.year lib.sort.added lib.hiresOnly lib.unknownArtist lib.noGenre lib.nTracks lib.nAlbums lib.scanning lib.looking
    lib.foldersDialog lib.iosTitle lib.iosHelp lib.foldersTitle lib.removeFolder lib.remove lib.noFolders lib.addFolder
    lib.except lib.ownFolder lib.skippedState lib.iosOnlyFolder lib.skipHelp lib.skipFolder lib.skip lib.skipThis
    lib.include lib.includeFolder lib.skipNone lib.openFolder lib.failed lib.empty lib.emptyIos lib.emptyDesktop
    lib.chooseFolder lib.enqueue lib.nothing lib.nothingFor col.number col.title col.artist col.album col.year
    col.duration col.format col.rating col.fav track.play swipe.fav swipe.unfav fav.addNamed fav.removeNamed
    fav.addAlbum fav.removeAlbum fav.album fav.only fav.noTracks fav.noAlbums fav.tracksIn rate.give rate.clear
    settings.ratings settings.ratingsHelp common.playing common.rescan dur.hm dur.m dialog.musicFolder np.openAlbum
    np.openArtist mini.openAlbum mini.openArtist common.addFiles
    signal.resumeReady signal.resumeHint settings.playOnPlug settings.playOnPlugHelp sleep.title sleep.help
    sleep.helpComputer sleep.minutes sleep.track sleep.left sleep.leftTrack sleep.off
    """.split(whereSeparator: \.isWhitespace).map(String.init)

@Suite struct StringsTests {
    @Test(arguments: UiLocale.all)
    func everyLanguageLoadsWithTheNativeKeys(_ locale: UiLocale) {
        let dict = dictionaries.of(locale.code)
        #expect(dict.count > 500, "\(locale.code).json didn't load")
        let missing = nativeKeys.filter { dict[$0] == nil }
        #expect(missing.isEmpty, "\(locale.code) lacks \(missing)")
    }

    @Test func placeholdersAndPlurals() {
        #expect(english.t("err.play", ["name": "Hurt", "error": "no"]) == "Couldn't play “Hurt”: no")
        #expect(english.t("no.such.key") == "no.such.key")
        #expect(english.tn("layout.channels", 6) == "6 channels")
        #expect(english.tn("layout.channels", 1) == "1 channel")
        #expect(english.t("native.libDisc", ["n": "2"]) == "Disc 2")
        #expect(english.list("a", nil, "", "b") == "a, b")
    }

    @Test func aScanSaysWhatItFoundBeforeHowFarItIs() {
        // While the files are still being looked for (total 0): how many were found, no bar.
        #expect(english.scanText(done: 1200, total: 0) == "1,200 files found")
        #expect(LibraryStatus.scanFraction(done: 1200, total: 0) == nil)
        #expect(english.scanText(done: 12, total: 340) == "Scanning 12 of 340")
        #expect(LibraryStatus.scanFraction(done: 85, total: 340) == 0.25)
    }

    @Test func pluralCategories() {
        #expect(PluralRules.category(of: 1, language: "ru") == "one")
        #expect(PluralRules.category(of: 3, language: "ru") == "few")
        #expect(PluralRules.category(of: 5, language: "uk") == "many")
        #expect(PluralRules.category(of: 21, language: "ru") == "one")
        #expect(PluralRules.category(of: 12, language: "pl") == "many")
        #expect(PluralRules.category(of: 22, language: "pl") == "few")
        #expect(PluralRules.category(of: 0, language: "ar") == "zero")
        #expect(PluralRules.category(of: 2, language: "ar") == "two")
        #expect(PluralRules.category(of: 11, language: "ar") == "many")
        #expect(PluralRules.category(of: 0, language: "fr") == "one")
        #expect(PluralRules.category(of: 0, language: "en") == "other")
        #expect(PluralRules.category(of: 1, language: "ja") == "other")
        #expect(PluralRules.category(of: 3, language: "cs") == "few")
    }

    @Test func numbers() {
        let de = Strings(locale: UiLocale.all.first { $0.code == "de" }!, dictionaries: dictionaries)
        #expect(de.num(44.1) == "44,1")
        #expect(english.num(5.6448, maxFraction: 2) == "5.64")
        #expect(english.khz(192000) == "192")
        let ar = Strings(locale: UiLocale.all.first { $0.code == "ar" }!, dictionaries: dictionaries)
        #expect(ar.num(44.1) == "44.1")
    }

    @Test func matchesLikeTheDesktop() {
        #expect(UiLocale.match("pt-PT")?.code == "pt-br")
        #expect(UiLocale.match("zh-TW")?.code == "zh-hant")
        #expect(UiLocale.match("zh-Hant-HK")?.code == "zh-hant")
        #expect(UiLocale.match("zh-CN")?.code == "zh-hans")
        #expect(UiLocale.match("no")?.code == "nb")
        #expect(UiLocale.match("nn-NO")?.code == "nb")
        #expect(UiLocale.match("ru_RU")?.code == "ru")
        #expect(UiLocale.match("sr-Latn") == nil)
    }

    @Test func firstKnownSystemLanguageWins() {
        #expect(UiLocale.pick(["sr-Latn", "de-AT", "fr"]).code == "de")
        #expect(UiLocale.pick(["sr-Latn"]).code == "en")
        #expect(UiLocale.resolve("auto", systemTags: ["ar-EG"]).code == "ar")
        #expect(UiLocale.resolve("ja", systemTags: ["ar-EG"]).code == "ja")
        #expect(UiLocale.resolve("xx", systemTags: ["ar-EG"]).code == "en")
    }

    @Test func formats() {
        #expect(Format.clock(251) == "4:11")
        #expect(Format.clock(-3) == "0:00")
        #expect(Format.trackName("/m/a/01 So What.flac") == "So What")
        #expect(Format.trackName("/m/a/1999.flac") == "1999")
        #expect(Format.formatOf("/m/a/album.flac#cue:3-") == "FLAC")
        #expect(Format.formatOf("/m/a/noext") == nil)
        #expect(Format.dsdName(2_822_400) == "DSD64")
        #expect(Format.dsdName(12_288_000) == "DSD256")
    }
}

@MainActor
@Suite struct UiSettingsTests {
    @Test func keepsWhatItDoesNotKnowAndSavesAtOnce() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "bitspring-settings-\(UUID().uuidString)")
        let file = folder.appending(path: UiSettings.fileName)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(#"{"look":"glass","dspByDevice":{"x":{"name":"Q7"}},"npFace":"signal"}"#.utf8).write(to: file)
        let settings = UiSettings(file: file)
        #expect(settings.string("npFace", "cover") == "signal")
        #expect(settings.choice("repeat", repeatModes, "off") == "off")
        settings.put("repeat", "all")
        settings.put("shuffle", true)
        settings.put("dopDevices", ["a", "b"])
        await settings.flush()
        let again = UiSettings(file: file)
        #expect(again.string("repeat", "") == "all")
        #expect(again.bool("shuffle", false))
        #expect(again.stringList("dopDevices") == ["a", "b"])
        #expect(again.string("look", "") == "glass")
        #expect(again["dspByDevice"] == .object(["x": .object(["name": .string("Q7")])]))
    }

    /// Damaged, or no JSON object: kept beside, not overwritten by the next save (Android's
    /// SettingsFilesTest.kt).
    @Test func aDamagedFileIsMovedAside() async throws {
        for text in [#"{"language":"de","excl"#, "[1,2]", ""] {
            let folder = FileManager.default.temporaryDirectory.appending(path: "bitspring-settings-\(UUID().uuidString)")
            let file = folder.appending(path: UiSettings.fileName)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
            var warned: [String] = []
            let settings = UiSettings(file: file) { warned.append($0) }
            #expect(settings.values.isEmpty)
            #expect(warned.count == 1)
            settings.put("repeat", "all")
            await settings.flush()
            let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
            #expect(names.count == 2)
            let kept = try #require(names.first { $0.hasPrefix("\(UiSettings.fileName).bad-") })
            #expect(try String(contentsOf: folder.appending(path: kept), encoding: .utf8) == text)
            #expect(UiSettings(file: file).string("repeat", "") == "all")
        }
        // None yet: a fresh start, nothing moved and nothing said.
        let none = FileManager.default.temporaryDirectory.appending(path: "bitspring-settings-\(UUID().uuidString)/\(UiSettings.fileName)")
        #expect(UiSettings(file: none) { _ in Issue.record("nothing to warn of") }.values.isEmpty)
    }
}

@Suite struct QueueTests {
    @Test func shuffledOrderLeadsWithTheOneAskedFor() {
        var random = SeededRandom(seed: 1)
        let order = shuffledOrder(10, first: 4, using: &random)
        #expect(order.first == 4)
        #expect(Set(order) == Set(0..<10))
        #expect(straightOrder([2, 0, 1]) == [1, 2, 0])
    }

    @Test func appendRemoveMove() {
        var q = QueueState().replacing(with: ["a", "b", "c"])
        q.index = 1
        q = q.appending(["d"])
        #expect(q.straight == [0, 1, 2, 3])
        let moved = q.moving(from: [3], to: 0)
        #expect(moved.paths == ["d", "a", "b", "c"])
        #expect(moved.index == 2)
        let (rest, current) = moved.removing(at: 2)
        #expect(current)
        #expect(rest.index == -1)
        #expect(rest.paths == ["d", "a", "c"])
    }
}
