// The Folders section's and the network's track orders (Android's FolderSortTest.kt, case for
// case; 4PDA: "sort the tracks of a folder"): the folder's own order, the track list's orders
// the way up their headers start, discs before numbers and untagged last, a media server's
// entries by their tags, no format order on the network; and Play all through the subfolders.

import Foundation
import Testing

@testable import BitSpringModel

private let order = TextOrder(locale: Locale(identifier: "en"))

private func t(
    _ file: String, _ title: String, n: Int? = nil, disc: Int? = nil, artist: String? = nil, album: String? = nil, year: String? = nil,
    secs: Double = 200, bits: Int? = 16, rate: Int = 44100
) -> LibTrack {
    LibTrack(
        path: "/m/\(file)", title: title, artist: artist, album: album, year: year, trackNumber: n, discNumber: disc, duration: secs,
        sampleRate: rate, bits: bits, format: "FLAC", lossless: true, albumId: album ?? "", hiRes: (bits ?? 0) > 16
    )
}

// A folder as its files are named: the names don't follow the tags.
private let folder = [
    t("a.flac", "Zebra", n: 3, artist: "Beta", album: "Two", year: "2001", secs: 100),
    t("b.flac", "apple", n: 1, artist: "alpha", album: "One", year: "1999", secs: 300, bits: 24, rate: 96000),
    t("c.flac", "Mango", n: 2, artist: "Gamma", album: "One", year: "2010", secs: 200),
]

private func titles(_ sort: FolderSort, _ tracks: [LibTrack] = folder) -> [String] {
    sortFolderTracks(tracks, sort, order: order).map(\.title)
}

@Suite struct FolderSortTests {
    @Test func nameKeepsTheFoldersOwnOrder() {
        // (The Folders section's files by name, a media server's own order: as they came.)
        #expect(sortFolderTracks(folder, .name, order: order) == folder)
        #expect(FolderSort.of(nil) == .name)
        #expect(FolderSort.of("gone") == .name)
        #expect(FolderSort.of("year") == .year)
    }

    @Test func textAndNumbersFromTheFirst() {
        #expect(titles(.number) == ["apple", "Mango", "Zebra"])
        #expect(titles(.title) == ["apple", "Mango", "Zebra"])
        #expect(titles(.artist) == ["apple", "Zebra", "Mango"])
        #expect(titles(.year) == ["apple", "Zebra", "Mango"])
        // Album ties in album order: disc, then track number.
        #expect(titles(.album) == ["apple", "Mango", "Zebra"])
    }

    @Test func lengthAndFormatFromTheLargest() {
        #expect(titles(.duration) == ["apple", "Mango", "Zebra"])
        #expect(titles(.format).first == "apple")
    }

    @Test func discsBeforeTrackNumbersAndUntaggedLast() {
        let discs = [
            t("1.flac", "d2t1", n: 1, disc: 2, album: "X"),
            t("2.flac", "d1t2", n: 2, disc: 1, album: "X"),
            t("3.flac", "d1t1", n: 1, disc: 1, album: "X"),
        ]
        #expect(titles(.number, discs) == ["d1t1", "d1t2", "d2t1"])
        #expect(titles(.album, discs) == ["d1t1", "d1t2", "d2t1"])
        // A track without a number stays where the folder had it, after the numbered ones.
        let loose = [t("0.flac", "intro", disc: 2), t("1.flac", "two", n: 2), t("2.flac", "one", n: 1), t("3.flac", "outro")]
        #expect(titles(.number, loose) == ["one", "two", "intro", "outro"])

        let someUntagged = [t("1.flac", "no year"), t("2.flac", "old", year: "1970"), t("3.flac", "new", year: "2020")]
        #expect(titles(.year, someUntagged) == ["old", "new", "no year"])
    }

    @Test func aMediaServersTracksByTheirTags() {
        func e(_ id: String, _ title: String, n: Int? = nil, year: Int? = nil) -> NetEntry {
            NetEntry(kind: "track", id: "http://nas/\(id)", title: title, year: year, trackNumber: n)
        }
        // A server's "Recently added": its own order until another is chosen.
        let listed = [e("3", "c", n: 3, year: 2020), e("1", "a", n: 1), e("2", "b", n: 2, year: 1990)]
        #expect(sortNetTracks(listed, .name, order: order) == listed)
        #expect(sortNetTracks(listed, .number, order: order).map(\.title) == ["a", "b", "c"])
        // The entries themselves come back (what Play and the queue take), untagged last.
        #expect(sortNetTracks(listed, .year, order: order).map(\.id) == ["http://nas/2", "http://nas/3", "http://nas/1"])
        // Two entries with the same tags stay apart (and so do two of the same address: a
        // server's playlist may hold a track twice).
        let twins = [e("x", "same"), e("y", "same")]
        #expect(Set(sortNetTracks(twins, .title, order: order).map(\.id)) == ["http://nas/x", "http://nas/y"])
        let twice = [e("x", "b"), e("x", "a")]
        #expect(sortNetTracks(twice, .title, order: order).map(\.title) == ["a", "b"])
    }

    @Test func theNetworkHasNoFormatOrAddedOrder() {
        // (A media server's entries carry "FLAC" or "MP3", no bits or rate to order by, and no file time.)
        #expect(!FolderSort.network.contains(.format))
        #expect(!FolderSort.network.contains(.added))
        #expect(FolderSort.network.count == FolderSort.allCases.count - 2)
        // (And a kept one is passed by, should it come: the server's order stays.)
        let listed = [NetEntry(kind: "track", id: "http://nas/b", title: "b"), NetEntry(kind: "track", id: "http://nas/a", title: "a")]
        #expect(sortNetTracks(listed, .added, order: order) == listed)
    }

    @Test func addedPutsTheNewestFilesFirst() {
        // 4PDA (KoltsOFF_KF): "by date added, the latest first". Same time: the folder's own order.
        func dated(_ file: String, _ title: String, _ mtime: Int64) -> LibTrack {
            var x = t(file, title)
            x.mtime = mtime
            return x
        }
        let files = [dated("a.flac", "old", 100), dated("b.flac", "newest", 300), dated("c.flac", "same 1", 200), dated("d.flac", "same 2", 200)]
        #expect(titles(.added, files) == ["newest", "same 1", "same 2", "old"])
        #expect(FolderSort.of("added") == .added)
        // Named as the albums' order names it.
        #expect(FolderSort.added.labelKey(ownOrder: "lib.trackSort.name") == "lib.sort.added")
    }

    @Test func playAllTakesEachFoldersTracksInTheOrderChosen() throws {
        // The subfolders first, in name order, each folder's own tracks in the order chosen.
        let root = "/m"
        let tracks = [
            t("CD1/b.flac", "one", n: 1), t("CD1/a.flac", "two", n: 2),
            t("b.flac", "loose one", n: 1), t("a.flac", "loose two", n: 2),
        ]
        let tree = FolderTree.build(tracks: tracks, libraryFolders: [root], order: order) { _ in false }
        let top = try #require(tree.start)
        #expect(top.allTracks().map(\.title) == ["two", "one", "loose two", "loose one"])
        #expect(top.allTracks { sortFolderTracks($0, .number, order: order) }.map(\.title) == ["one", "two", "loose one", "loose two"])
    }

    @Test func theOrderIsTakenFromTheWebUI() {
        let (values, dropped) = WebSettingsImport.map(["lib.folderSort": "\"duration\"", "x": "1"])
        #expect(values["lib.folderSort"] == .string("duration"))
        #expect(dropped.isEmpty)
        // (One this version doesn't know is left out.)
        #expect(WebSettingsImport.map(["lib.folderSort": "\"mood\""]).dropped == ["lib.folderSort"])
    }
}
