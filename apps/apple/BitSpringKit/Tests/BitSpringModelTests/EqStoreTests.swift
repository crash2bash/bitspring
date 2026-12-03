// The equalizer's store on the stand-in core: what the Equalizer tab does, as the web UI's
// Equalizer.svelte and HeadphonePicker.svelte do it, and what the player and the processing
// sheet then show.

import BitSpringCore
import Foundation
import Testing

@testable import BitSpringModel

@MainActor
func makeEq(_ scene: DemoScene = .eq) async -> (EqStore, PlayerStore, FakeBackend) {
    let (player, backend) = await makeStore(scene)
    let eq = EqStore(api: PlayerApi(backend: backend), player: player)
    await eq.open().value
    return (eq, player, backend)
}

@MainActor
@Suite struct EqStoreTests {
    @Test func opensOnThePresetThatPlays() async {
        let (eq, player, _) = await makeEq()
        #expect(eq.editId == "eq1")
        #expect(eq.heard)
        #expect(eq.draft?.name == "Living room")
        #expect(eq.draft?.bands.count == 10)
        #expect(player.eqName == "Living room")
        #expect(player.now?.signal.eq == "Living room")
        #expect(player.signal == .processed)
        #expect(activeProcessing(player.dsp, eqName: player.eqName) == ["enh.on.eq"])
    }

    @Test func aDragIsHeardAtOnceAndWrittenWhenItEnds() async {
        let (eq, _, backend) = await makeEq()
        for f in stride(from: 1000.0, through: 1400, by: 50) {
            eq.dragBand(5, freq: f, gain: f / 200, final: false)
        }
        await eq.settled()
        // Heard: the core has the latest; not written yet, no undo step.
        #expect(backend.eqState.preset("eq1")?.preset.bands[5].freq == 1400)
        #expect(backend.eqWrites == 0)
        #expect(!eq.canUndo)
        eq.commit()
        await eq.settled()
        #expect(backend.eqWrites == 1)
        #expect(eq.canUndo)
        #expect(eq.draft?.bands[5].gain == 7)
        eq.undo()
        await eq.settled()
        #expect(eq.draft?.bands[5].freq == 1000)
        #expect(backend.eqState.preset("eq1")?.preset.bands[5].freq == 1000)
        #expect(eq.canRedo)
        eq.redo()
        await eq.settled()
        #expect(backend.eqState.preset("eq1")?.preset.bands[5].freq == 1400)
    }

    @Test func bandsAddedChangedAndRemoved() async {
        let (eq, _, backend) = await makeEq()
        eq.addBand()
        await eq.settled()
        #expect(eq.draft?.bands.count == 11)
        #expect(eq.selectedBand == 10)
        eq.patchBand(10) {
            $0.kind = .highPass
            $0.slope = 24
            $0.channels = .left
        }
        await eq.settled()
        #expect(backend.eqState.preset("eq1")?.preset.bands[10] == EqBand(kind: .highPass, freq: eq.draft!.bands[10].freq, q: 1.41, slope: 24, channels: .left))
        eq.removeBand(10)
        await eq.settled()
        #expect(backend.eqState.preset("eq1")?.preset.bands.count == 10)
        #expect(eq.selectedBand == nil)
        eq.patch { $0.autoPreamp = false; $0.preamp = -3 }
        await eq.settled()
        #expect(eq.draft.map(EqMath.clips) == true)
    }

    @Test func offOnAndCompare() async {
        let (eq, player, _) = await makeEq()
        await eq.toggleOn().value
        #expect(!eq.heard)
        // Off: the Allegro goes to the DAC untouched again.
        #expect(player.now?.signal.eq == nil)
        #expect(player.signal == .bitPerfect)
        #expect(player.eqName == nil)
        await eq.toggleOn().value
        #expect(eq.heard)
        #expect(player.signal == .processed)
        await eq.toggleCompare().value
        #expect(eq.bypass)
        await eq.toggleCompare().value
        #expect(!eq.bypass)
    }

    @Test func presetsMadeRenamedCopiedAndDeleted() async {
        let (eq, player, backend) = await makeEq()
        await eq.create(EqTemplate.all[3].make(eq.freshName(english.t("eq.tpl.tone")))).value
        let made = try! #require(eq.editId)
        #expect(made != "eq1")
        #expect(eq.draft?.name == "Bass, mids, treble")
        // A new preset plays where it was made, and only there.
        #expect(eq.heard)
        #expect(backend.eqState.devices["usb:fiio-q7"] == .preset(made))
        eq.rename("  Evening ")
        await eq.settled()
        #expect(backend.eqState.preset(made)?.name == "Evening")
        #expect(player.now?.signal.eq == "Evening")
        eq.rename("   ")
        #expect(eq.draft?.name == "Evening")
        await eq.duplicate(named: english.t("eq.copyName", ["name": "Evening"])).value
        #expect(eq.draft?.name == "Evening copy")
        await eq.duplicate(named: english.t("eq.copyName", ["name": "Evening"])).value
        #expect(eq.draft?.name == "Evening copy 2")
        // Delete asks first.
        let doomed = eq.editId!
        await eq.remove().value
        #expect(eq.confirmDelete)
        #expect(backend.eqState.preset(doomed) != nil)
        await eq.remove().value
        #expect(backend.eqState.preset(doomed) == nil)
        // The output that played it goes to off; the editor shows another.
        #expect(!eq.heard)
        #expect(eq.editId != nil)
        await eq.choose("eq1").value
        #expect(eq.heard && eq.editId == "eq1")
    }

    @Test func eachOutputHasItsOwn() async {
        let (eq, player, _) = await makeEq()
        player.pickDevice("builtin:speaker")
        eq.follow()
        // Nothing of its own there: the one chosen last, off.
        #expect(eq.editId == "eq1")
        #expect(!eq.heard)
        await eq.choose("eq3").value
        #expect(eq.heard && eq.draft?.name == "Late night")
        player.pickDevice("usb:fiio-q7")
        eq.follow()
        #expect(eq.editId == "eq1" && eq.heard)
    }

    @Test func importedPastedAndRefused() async {
        let (eq, player, _) = await makeEq()
        eq.pasting = true
        eq.pasteText = "Preamp: -6.4 dB\nFilter 1: ON LSC Fc 105 Hz Gain 6.0 dB Q 0.70\nFilter 2: ON PK Fc 2700 Hz Gain -3.1 dB Q 1.41"
        await eq.importText(defaultName: english.t("eq.defaultName")).value
        #expect(!eq.pasting)
        #expect(eq.note == .imported(1))
        #expect(eq.draft?.name == "My EQ")
        #expect(eq.draft?.bands.map(\.kind) == [.lowShelf, .peak])
        #expect(eq.draft?.preamp == -6.4)
        #expect(player.now?.signal.eq == "My EQ")
        // Not a preset: the sheet stays, with the core's refusal in the web UI's words.
        eq.pasting = true
        eq.pasteText = "Hello, these are my favourite settings!"
        await eq.importText(defaultName: "x").value
        #expect(eq.pasting)
        #expect(eq.error?.code == "eqFormat")
        #expect(english.errorText(eq.error!).hasPrefix("this isn't an equalizer preset"))
        eq.pasteText = "Preamp: 0 dB"
        await eq.importText(defaultName: "x").value
        #expect(eq.error?.code == "eqEmpty")
        #expect(english.errorText(eq.error!) == "the preset has no filters")
    }

    @Test func exportedAndReadBackTheSame() async throws {
        let (eq, _, _) = await makeEq()
        let folder = FileManager.default.temporaryDirectory.appending(path: "eq-export-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #expect(eq.exportName(.apo, all: false) == "Living room.txt")
        #expect(eq.exportName(.graphicEq, all: false) == "Living room GraphicEQ.txt")
        #expect(eq.exportName(.hifi, all: true) == "BitSpring EQ.json")
        let original = try #require(eq.draft)
        let file = try await eq.exportFile(.hifi, all: false, into: folder)
        #expect(file.lastPathComponent == "Living room.json")
        await eq.importFiles([file.path(percentEncoded: false)]).value
        #expect(eq.note == .imported(1))
        #expect(eq.editId != "eq1")
        #expect(eq.draft == original)
        // The text a save panel writes is the core's.
        let text = await eq.exportText(.apo, all: false)
        #expect(text?.contains("Filter 1: ON PK Fc 31.5 Hz Gain 4 dB Q 1.41") == true)
        var copied = ""
        await eq.copyText { copied = $0 }.value
        #expect(copied.hasPrefix("# Living room"))
        #expect(eq.note == .copied)
        // A file that isn't there: the core's words for it.
        await eq.importFiles(["/nowhere/at/all.txt"]).value
        #expect(eq.error?.code == "profileUnreadable")
    }

    @Test func aHeadphoneProfileFromTheCatalogue() async throws {
        let (eq, player, _) = await makeEq()
        let index = HeadphoneIndex(builtIn: try await eq.headphones(), catalog: try await eq.catalog(refresh: false))
        #expect(index.models.count > 1000)
        let found = index.search("hd650")
        let hd650 = try #require(found.first)
        #expect(hd650.name == "Sennheiser HD 650")
        #expect(hd650.popular)
        // Measured by several: the most careful first.
        #expect(hd650.measures.first?.source == "oratory1990")
        let pick = try #require(hd650.measures.first { $0.index != nil })
        try await eq.addProfile(name: hd650.name, index: pick.index, source: pick.source)
        #expect(eq.draft?.name == "Sennheiser HD 650 (oratory1990)")
        #expect(eq.heard)
        #expect(player.now?.signal.eq == "Sennheiser HD 650 (oratory1990)")
        #expect(eq.note == .imported(1))
        // A built-in one, by its name alone.
        try await eq.addProfile(name: "AirPods Pro", index: nil, source: "oratory1990")
        #expect(eq.draft?.name == "AirPods Pro")
    }
}

@Suite struct HeadphoneSearchTests {
    let index = HeadphoneIndex(builtIn: FakeEq.builtIn, catalog: FakeEq.catalog)

    @Test func everyWordTypedIsInTheName() {
        // Nothing typed: the popular models, by name.
        let popular = index.search("")
        #expect(popular.count == FakeEq.builtIn.count)
        #expect(popular.first?.name == "AirPods Max")
        #expect(index.search("sony 1000xm").map(\.name).prefix(3).allSatisfy { $0.hasPrefix("Sony W") })
        // Starts with it, before a word starting with it, before anywhere.
        let pro = index.search("pro")
        #expect(pro.first.map { $0.compact.hasPrefix("pro") || $0.key.contains(" pro") } == true)
        #expect(index.search("zzzz").isEmpty)
        // Accents and punctuation don't matter.
        #expect(index.search("Senn-héiser hd 600").first?.name == "Sennheiser HD 600")
    }

    @Test func theMatchedPartsAreMarked() {
        let p = HeadphoneIndex.pieces("Sennheiser HD 600", query: "hd600")
        #expect(p.map(\.text) == ["Sennheiser ", "HD 600"])
        #expect(p.map(\.hit) == [false, true])
        #expect(HeadphoneIndex.pieces("AKG K371", query: "").map(\.text) == ["AKG K371"])
    }
}

@Suite struct EqWordsTests {
    @Test func theEditorsNumbersInWords() {
        #expect(english.signed(3.5) == "+3.5")
        #expect(english.signed(-2) == "−2")
        // An automatic preamp of a hair below nothing reads 0, not −0.
        #expect(english.signed(-0.00001) == "0")
        #expect(english.presetMeta(EqPreset(bands: [EqBand()], curve: [CurvePoint(20, 1)], phase: .linear)) == "1 band, curve, linear phase")
        #expect(english.hertz(1250) == "1.25 kHz")
        #expect(english.hertz(440) == "440 Hz")
        #expect(english.hertzTick(10000) == "10k")
        #expect(english.balanceText(1.5) == "R 1.5")
        #expect(english.balanceText(-2) == "L 2")
        #expect(english.balanceSpoken(0) == "centre")
        #expect(english.bandLabel(EqBand(freq: 1000, gain: 3, q: 1.41), 2) == "Band 3, Peak, 1,000 Hz, +3 dB, Q 1.41")
        #expect(english.plainNum(2230) == "2230")
        #expect(english.eqNoteText(.imported(2)) == "2 presets imported")
        let russian = Strings(locale: UiLocale.all.first { $0.code == "ru" }!, dictionaries: Dictionaries(folder: Dictionaries.repositoryLocales))
        #expect(russian.plainNum(2230.5) == "2230,5")
        #expect(EqMath.parseTyped(russian.plainNum(2230.5), k: true) == 2230.5)
    }
}

@MainActor
@Suite struct HeadphoneProfilesTests {
    @Test func theCatalogueComesWhenTheBuiltInProfilesDoNot() async throws {
        let (eq, _, backend) = await makeEq()
        backend.refuse("eq_headphones")
        // (HeadphonePicker.svelte: the error said, the catalogue asked for all the same.)
        let (built, error) = await eq.builtInProfiles()
        #expect(built.isEmpty)
        #expect(error != nil)
        let index = HeadphoneIndex(builtIn: built, catalog: try await eq.catalog(refresh: false))
        #expect(index.models.count > 1000)
        #expect(index.search("hd650").first?.name == "Sennheiser HD 650")
        // Nothing is "popular" without the built-in list: nothing listed before anyone types.
        #expect(index.search("").isEmpty)
        backend.refuse("eq_headphones", false)
        let again = await eq.builtInProfiles()
        #expect(again.error == nil)
        #expect(again.profiles.count == FakeEq.builtIn.count)
    }
}
