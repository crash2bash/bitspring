// The Folders section's tree (Android's FolderTreeTest.kt, case for case): folders and files in
// name order (numbers as numbers), a CUE image as its tracks, Play all through the subfolders,
// the sums, the cover, several library folders, the start, a folder gone, the search.

import Foundation
import Testing

@testable import BitSpringModel

private let music = "/storage/emulated/0/Music"
private let order = TextOrder(locale: Locale(identifier: "en"))

private func t(
    _ path: String, title: String? = nil, album: String = "a", n: Int? = nil, secs: Double = 100, rate: Int = 44100, bits: Int? = 16,
    format: String = "FLAC", hiRes: Bool = false, cover: Bool = true
) -> LibTrack {
    LibTrack(
        path: path, title: title ?? FolderPlace.name(path), artist: nil, album: album, trackNumber: n, duration: secs, sampleRate: rate, bits: bits,
        format: format, lossless: format != "MP3", hasCover: cover, albumId: album, hiRes: hiRes
    )
}

private func tree(_ tracks: [LibTrack], folders: [String] = [music], covers: Set<String>? = nil) -> FolderTree {
    FolderTree.build(tracks: tracks, libraryFolders: folders, order: order) { covers?.contains($0) ?? true }
}

private let bi2 = "\(music)/БИ-2/1) Электрические альбомы"
private let library = [
    t("\(music)/Kaleo - A.B/10 Way Down We Go.flac", album: "kaleo", n: 10),
    t("\(music)/Kaleo - A.B/2 Broken Bones.flac", album: "kaleo", n: 2),
    t("\(bi2)/10.1) 2022 - Аллилуйя/01. Колыбельная.flac", album: "alleluia", n: 1),
    t("\(bi2)/10.1) 2022 - Аллилуйя/02. Пекло.flac", album: "alleluia", n: 2),
    t("\(bi2)/02.1) 2000 - БИ-2/Image_CD.flac#cue:17266-39553", album: "bi2", n: 2),
    t("\(bi2)/02.1) 2000 - БИ-2/Image_CD.flac#cue:0-17266", album: "bi2", n: 1),
    t("\(bi2)/07.2) 2011 - Spirit/2. Bonus CD/01.flac", album: "spirit"),
    t("\(bi2)/07.2) 2011 - Spirit/1. Main CD/01.flac", album: "spirit"),
    t("\(music)/Loose.mp3", album: "", bits: nil, format: "MP3"),
]

@Suite struct FolderTreeTests {
    @Test func foldersAndFilesInNameOrderNumbersAsNumbers() throws {
        let tr = tree(library)
        let top = try #require(tr.start)
        #expect(top.path == music)
        #expect(top.folders.map(\.name) == ["Kaleo - A.B", "БИ-2"])
        #expect(top.tracks.map(\.title) == ["Loose.mp3"])
        let kaleo = top.folders[0]
        // "2 …" before "10 …": file names, numbers as numbers.
        #expect(kaleo.tracks.map(\.title) == ["2 Broken Bones.flac", "10 Way Down We Go.flac"])
        let albums = try #require(tr.find(bi2)).folders.map(\.name)
        #expect(albums == ["02.1) 2000 - БИ-2", "07.2) 2011 - Spirit", "10.1) 2022 - Аллилуйя"])
    }

    @Test func aCueImageIsItsTracksInSheetOrder() throws {
        let tr = tree(library)
        let image = try #require(tr.find("\(bi2)/02.1) 2000 - БИ-2"))
        #expect(image.tracks.map(\.trackNumber) == [1, 2])
        #expect(image.cue)
        // The player's "go to folder" for a CUE track: the image's folder.
        #expect(tr.folderOf("\(bi2)/02.1) 2000 - БИ-2/Image_CD.flac#cue:0-17266") === image)
    }

    @Test func playAllGoesThroughTheSubfoldersInTheOrderShown() throws {
        let spirit = try #require(tree(library).find("\(bi2)/07.2) 2011 - Spirit"))
        #expect(spirit.folders.map(\.name) == ["1. Main CD", "2. Bonus CD"])
        #expect(spirit.allTracks().map(\.path) == ["\(bi2)/07.2) 2011 - Spirit/1. Main CD/01.flac", "\(bi2)/07.2) 2011 - Spirit/2. Bonus CD/01.flac"])
        let top = try #require(tree(library).start)
        // The folders first, then the files right in the folder.
        #expect(top.allTracks().last?.path == "\(music)/Loose.mp3")
        #expect(top.trackCount == library.count)
        #expect(top.allTracks().count == library.count)
    }

    @Test func sums() throws {
        let tr = tree([
            t("\(music)/A/1.flac", album: "x", secs: 60, rate: 96000, bits: 24, hiRes: true),
            t("\(music)/A/2.flac", album: "x", secs: 30, rate: 44100, bits: 16),
            t("\(music)/B/1.mp3", album: "y", rate: 44100, bits: nil, format: "MP3"),
        ])
        let a = try #require(tr.find("\(music)/A"))
        #expect(a.trackCount == 2)
        #expect(a.duration == 90)
        #expect(a.maxBits == 24)
        #expect(a.maxRate == 96000)
        #expect(a.hiRes)
        #expect(a.format == "FLAC")
        #expect(a.albumId == "x")
        let top = try #require(tr.start)
        #expect(top.format == nil)
        #expect(top.albumId == nil)
        // A lossy track has no resolution to show.
        #expect(tr.find("\(music)/B")?.maxBits == nil)
    }

    @Test func theResolutionShownIsOneTracksNotAMixOfTwo() throws {
        let tr = tree([
            t("\(music)/Mixed/a.flac", rate: 48000, bits: 24),
            t("\(music)/Mixed/b.flac", rate: 96000, bits: 16),
            t("\(music)/Mixed/Sub/c.dsf", rate: 2_822_400, bits: 1, format: "DSF"),
        ])
        let mixed = try #require(tr.find("\(music)/Mixed"))
        #expect(mixed.maxBits == 24)
        #expect(mixed.maxRate == 48000)
        // DSD alone shows as DSD.
        #expect(tr.find("\(music)/Mixed/Sub")?.maxBits == 1)
        #expect(tr.find("\(music)/Mixed/Sub")?.maxRate == 2_822_400)
    }

    @Test func theAlbumsCoverCountsEvenWhenNoFileEmbedsIt() {
        // (cover.jpg beside the files: the album has a cover, no track does.)
        let tr = tree([t("\(music)/Kaleo/1.flac", album: "kaleo", cover: false)], covers: ["kaleo"])
        #expect(tr.find("\(music)/Kaleo")?.coverAlbum == "kaleo")
    }

    @Test func theCoverIsTheFirstAlbumWithOneItsOwnFilesFirst() {
        let tr = tree(
            [t("\(music)/Artist/One/1.flac", album: "one"), t("\(music)/Artist/Two/1.flac", album: "two"), t("\(music)/Artist/x.flac", album: "own")],
            covers: ["two", "own"]
        )
        #expect(tr.find("\(music)/Artist")?.coverAlbum == "own")
        #expect(tr.find("\(music)/Artist/One")?.coverAlbum == nil)
    }

    @Test func severalLibraryFoldersAreTheTopList() throws {
        let card = "/storage/1234-ABCD/Music"
        let tr = tree([t("\(music)/A/1.flac"), t("\(card)/B/1.flac")], folders: [card, "\(music)/"])
        #expect(tr.start == nil)
        #expect(Set(tr.roots.map(\.path)) == [music, card])
        let a = try #require(tr.find("\(music)/A"))
        #expect(tr.up(a) === tr.find(music))
        #expect(tr.up(try #require(tr.find(music))) == nil)
        #expect(a.chain().map(\.path) == [music, "\(music)/A"])
    }

    @Test func oneLibraryFolderOpensStraightIn() throws {
        let tr = tree(library)
        let top = try #require(tr.start)
        #expect(tr.up(top) == nil)
        #expect(tr.up(top.folders[0]) === top)
    }

    @Test func aTrackOutsideTheLibraryFoldersHasItsOwnTop() {
        let own = "/Users/me/Library/Containers/app.bitspring.player/Data/Music"
        let tr = tree([t("\(music)/A/1.flac"), t("\(own)/x.dsf", bits: 1, format: "DSF")])
        #expect(tr.roots.count == 2)
        #expect(tr.folderOf("\(own)/x.dsf")?.path == own)
    }

    @Test func aFolderGoneShowsTheNearestOneAbove() {
        let tr = tree(library)
        #expect(tr.nearest("\(bi2)/99) gone/deeper")?.path == bi2)
        #expect(tr.nearest(nil) === tr.start)
        #expect(tr.nearest("/elsewhere/x") === tr.start)
    }

    @Test func anAlbumsFolderIsWhereAllItsFilesAre() {
        #expect(FolderPlace.common(["\(bi2)/02.1) 2000 - БИ-2/Image_CD.flac#cue:0-17266", "\(bi2)/02.1) 2000 - БИ-2/Image_CD.flac#cue:17266-39553"]) == "\(bi2)/02.1) 2000 - БИ-2")
        #expect(FolderPlace.common(["\(music)/Spirit/1. Main CD/01.flac", "\(music)/Spirit/2. Bonus CD/01.flac"]) == "\(music)/Spirit")
        #expect(FolderPlace.common(["\(music)/Loose.mp3"]) == music)
        #expect(FolderPlace.common([]) == nil)
    }

    @Test func aBackslashIsPartOfAName() throws {
        // (On a Mac or an iPhone "\\" is a character a name may hold, not a separator.)
        #expect(FolderPlace.parent("/Music/Live\\Set.flac") == "/Music")
        #expect(FolderPlace.name("/Music/Live\\Set.flac") == "Live\\Set.flac")
        #expect(FolderPlace.parts("/Music/AC\\DC/x.flac") == ["Music", "AC\\DC", "x.flac"])
        #expect(!FolderPlace.isInside("/Music/AC\\DC/x.flac", "/Music/AC"))
        #expect(FolderPlace.isInside("/Music/AC\\DC/x.flac", "/Music/AC\\DC"))
        let tr = tree([t("\(music)/Live\\Set.flac"), t("\(music)/AC\\DC/1.flac")])
        let top = try #require(tr.start)
        #expect(top.path == music)
        #expect(top.tracks.map(\.title) == ["Live\\Set.flac"])
        #expect(top.folders.map(\.name) == ["AC\\DC"])
        #expect(tr.find("\(music)/Live") == nil)
        #expect(tr.folderOf("\(music)/Live\\Set.flac") === top)
    }

    @Test func searchFindsFoldersAndTracksBelow() {
        let tr = tree(library)
        let (folders, tracks) = tr.search(tr.find(bi2), "аллилуйя")
        #expect(folders.map(\.name) == ["10.1) 2022 - Аллилуйя"])
        #expect(tracks.isEmpty)
        let byTitle = tr.search(tr.start, "пекло").tracks
        #expect(byTitle.map(\.title) == ["02. Пекло.flac"])
        // Not outside the folder searched.
        #expect(tr.search(tr.find("\(music)/Kaleo - A.B"), "пекло").tracks.isEmpty)
    }
}
