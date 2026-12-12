//
//  KindleExportTests.swift
//  AidokuTests
//
//  LOCAL PATCH: kindle — volume planning, comic/novel detection, reading downloaded chapters,
//  book naming, assembling books, and the export queue end to end (with a mock mail server).
//  All pages are generated and all text is written for the tests.
//

import Foundation
import Testing
import UniformTypeIdentifiers
import ZIPFoundation
@testable import Aidoku

@Suite struct KindleVolumePlannerTests {
    private func chapters(_ sizes: [[Int]], groups: Set<Int> = []) -> [KindlePlannerChapter] {
        sizes.enumerated().map { KindlePlannerChapter(itemSizes: $1, startsGroup: groups.contains($0)) }
    }

    @Test("Everything that fits goes into one book")
    func single() {
        let plan = KindleVolumePlanner.plan(chapters([[10, 10], [10], [5]]), budget: 100)
        #expect(plan.count == 1)
        #expect(plan[0].chapterIndices == [0, 1, 2])
        #expect(plan[0].size == 35)
    }

    @Test("Books are balanced instead of filled greedily")
    func balanced() {
        // greedy filling would give 9 + 1 chapters
        let plan = KindleVolumePlanner.plan(chapters(Array(repeating: [10], count: 10)), budget: 90)
        #expect(plan.count == 2)
        #expect(plan.map(\.chapterIndices.count) == [5, 5])
        #expect(plan.allSatisfy { $0.size <= 90 })
    }

    @Test("Every book respects the budget including the fixed overhead")
    func budgetWithOverhead() {
        let sizes = [[30], [25], [40], [10], [35], [20], [45], [15]]
        let plan = KindleVolumePlanner.plan(chapters(sizes), budget: 80, overhead: 10)
        #expect(plan.allSatisfy { $0.size <= 80 })
        #expect(plan.flatMap(\.chapterIndices) == Array(0..<8))
    }

    @Test("A new source volume always starts a new book")
    func forcedGroups() {
        let plan = KindleVolumePlanner.plan(chapters([[1], [1], [1], [1]], groups: [2]), budget: 1000)
        #expect(plan.count == 2)
        #expect(plan.map(\.chapterIndices) == [[0, 1], [2, 3]])
        #expect(plan.map(\.group) == [0, 1])
    }

    @Test("A chapter larger than the budget is cut between its items")
    func oversizedChapter() {
        let plan = KindleVolumePlanner.plan(chapters([Array(repeating: 10, count: 25)]), budget: 100)
        #expect(plan.count == 3)
        #expect(plan.allSatisfy { $0.size <= 100 })
        let ranges = plan.flatMap(\.slices).map(\.items)
        #expect(ranges.first?.lowerBound == 0)
        #expect(ranges.last?.upperBound == 25)
        for (left, right) in zip(ranges, ranges.dropFirst()) {
            #expect(left.upperBound == right.lowerBound)
        }
    }

    @Test("The chapter limit splits books as well")
    func chapterLimit() {
        let plan = KindleVolumePlanner.plan(chapters(Array(repeating: [1], count: 7)), budget: 1000, maxChapters: 3)
        #expect(plan.count == 3)
        #expect(plan.allSatisfy { $0.chapterIndices.count <= 3 })
    }

    @Test("Mail budget for Gmail")
    func gmailBudget() {
        let budget = KindleVolumePlanner.budget(mailLimit: 25_000_000)
        #expect(budget > 18_000_000 && budget < 18_400_000)
    }
}

@Suite struct KindleContentClassifierTests {
    private func chapter(_ pages: [KindleSourcePage]) -> KindleChapterPages {
        KindleChapterPages(pages: pages)
    }

    private let image = KindleSourcePage.image(.file(URL(fileURLWithPath: "/tmp/x.png")), description: nil)

    @Test("Image-only chapters are comics")
    func comic() {
        #expect(KindleContentClassifier.classify([chapter([image, image]), chapter([image])]) == .comic)
    }

    @Test("Short captions do not make a comic a novel")
    func captions() {
        #expect(KindleContentClassifier.classify([chapter([image, .text("译者：某人"), image])]) == .comic)
    }

    @Test("A chapter of prose makes the export a novel, illustrations included")
    func novel() {
        let prose = String(repeating: "天色渐渐暗了下来，他收拾好行李准备出门。", count: 20)
        #expect(KindleContentClassifier.classify([chapter([image]), chapter([image, .text(prose)])]) == .novel)
        // several medium text pages
        let medium = String(repeating: "这是一个段落。", count: 20)
        #expect(KindleContentClassifier.isTextChapter([medium, medium, medium]))
        #expect(!KindleContentClassifier.isTextChapter(["短", "短", "短"]))
    }
}

@Suite struct KindlePageReaderTests {
    private func makeChapterDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("kindle-reader-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let png = KindleTestSupport.encode(KindleTestSupport.grayPage(width: 200, height: 300), type: .png)
        try png.write(to: directory.appendingPathComponent("010.PNG"))
        try png.write(to: directory.appendingPathComponent("002.jpg"))
        try Data("第一段。".utf8).write(to: directory.appendingPathComponent("001.txt"))
        try Data("插图说明".utf8).write(to: directory.appendingPathComponent("002.desc.txt"))
        try Data().write(to: directory.appendingPathComponent(".hidden.png"))
        let info = """
        <?xml version="1.0" encoding="utf-8"?>
        <ComicInfo><Title>出发</Title><Series>测试作品</Series><Number>3</Number><LanguageISO>zh</LanguageISO></ComicInfo>
        """
        try Data(info.utf8).write(to: directory.appendingPathComponent("ComicInfo.xml"))
        return directory
    }

    private func check(_ pages: KindleChapterPages) {
        #expect(pages.pages.count == 3)
        if case let .text(text) = pages.pages[0] {
            #expect(text == "第一段。")
        } else {
            Issue.record("first page should be text")
        }
        if case let .image(location, description) = pages.pages[1] {
            #expect(location.fileName == "002.jpg")
            #expect(description == "插图说明")
            #expect((try? location.loadData())?.isEmpty == false)
        } else {
            Issue.record("second page should be an image")
        }
        if case let .image(location, description) = pages.pages[2] {
            #expect(location.fileName == "010.PNG")
            #expect(description == nil)
        } else {
            Issue.record("third page should be an image")
        }
        #expect(pages.comicInfo?.title == "出发")
        #expect(pages.comicInfo?.languageIso == "zh")
    }

    @Test("Folder chapters are read in natural order with descriptions")
    func folder() throws {
        let directory = try makeChapterDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        check(try KindlePageReader.read(chapterAt: directory))
    }

    @Test("Compressed chapters are read the same way")
    func archive() throws {
        let directory = try makeChapterDirectory()
        let archiveURL = directory.appendingPathExtension("cbz")
        defer {
            try? FileManager.default.removeItem(at: directory)
            try? FileManager.default.removeItem(at: archiveURL)
        }
        try FileManager.default.zipItem(at: directory, to: archiveURL, shouldKeepParent: false)
        try FileManager.default.removeItem(at: directory)
        check(try KindlePageReader.read(chapterAt: directory))
    }

    @Test("GB 18030 and UTF-8 with BOM are decoded")
    func encodings() throws {
        let text = "第一章　出发前夜"
        let encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        ))
        let gb = try #require(text.data(using: encoding))
        #expect(String(bytes: gb, encoding: .utf8) == nil)
        #expect(KindlePageReader.decodeText(gb) == text)
        #expect(KindlePageReader.decodeText(Data([0xEF, 0xBB, 0xBF]) + Data(text.utf8)) == text)
    }
}

@Suite struct KindleBookNamingTests {
    private func chapter(_ number: Float?, volume: Float? = nil, title: String? = nil) -> KindleExportChapter {
        KindleExportChapter(key: "k\(number ?? 0)", title: title, chapterNumber: number, volumeNumber: volume)
    }

    private var comicUnit: String { KindleL10n.string("KINDLE_UNIT_COMIC") }
    private var novelUnit: String { KindleL10n.string("KINDLE_UNIT_NOVEL") }

    @Test("Comic titles carry the chapter range and the part")
    func comicTitle() {
        let range = String(format: KindleL10n.string("KINDLE_RANGE"), "1", "12.5", comicUnit)
        let title = KindleBookNaming.comicTitle(series: "作品", chapters: [chapter(12.5), chapter(1), chapter(3)], part: 1, of: 2)
        #expect(title == "作品 \(range) (1/2)")
        let single = String(format: KindleL10n.string("KINDLE_RANGE_SINGLE"), "7", comicUnit)
        #expect(KindleBookNaming.comicTitle(series: "作品", chapters: [chapter(7)], part: 1, of: 1) == "作品 \(single)")
    }

    @Test("Novel titles use the source volume when the book is one volume")
    func novelTitle() {
        let volume = String(format: KindleL10n.string("KINDLE_VOLUME_X"), "3")
        let chapters = [chapter(1, volume: 3), chapter(2, volume: 3)]
        #expect(KindleBookNaming.novelTitle(series: "书", chapters: chapters, volume: 3, part: 1, of: 1) == "书 \(volume)")
        #expect(KindleBookNaming.novelTitle(series: "书", chapters: chapters, volume: 3, part: 2, of: 2) == "书 \(volume) (2/2)")
        let range = String(format: KindleL10n.string("KINDLE_RANGE"), "1", "2", novelUnit)
        #expect(KindleBookNaming.novelTitle(series: "书", chapters: chapters, volume: nil, part: 1, of: 3) == "书 \(range) (1/3)")
    }

    @Test("Unnumbered chapters fall back to titles")
    func unnumbered() {
        let range = KindleBookNaming.range([chapter(nil, title: "序章"), chapter(nil, title: "终章")], unit: novelUnit)
        #expect(range == "序章 – 终章")
    }

    @Test("A volume listed as one chapter is named after the volume, not its odd chapter number")
    func volumeEntries() {
        let volume17 = KindleBookNaming.volumeName(17)
        #expect(volume17 == String(format: KindleL10n.string("KINDLE_VOLUME_X"), "17"))
        // volume number and an internal id as the chapter number
        let byVolume = chapter(2554, volume: 17)
        #expect(KindleBookNaming.reliableChapterNumber(byVolume) == nil)
        #expect(KindleBookNaming.comicTitle(series: "作品", chapters: [byVolume], part: 1, of: 1) == "作品 \(volume17)")
        #expect(KindleBookNaming.fileName(KindleBookNaming.comicTitle(series: "作品", chapters: [byVolume], part: 1, of: 1))
            == "作品 \(volume17).epub")
        #expect(!KindleBookNaming.comicTitle(series: "作品", chapters: [byVolume], part: 1, of: 1).contains("2554"))
        // a title naming the volume, with or without a volume number
        for title in ["第17卷", "第十七巻", "Vol. 17", "单行本 17"] {
            let entry = chapter(2554, title: title)
            #expect(KindleBookNaming.reliableChapterNumber(entry) == nil, "\(title)")
            #expect(KindleBookNaming.comicTitle(series: "作品", chapters: [entry], part: 1, of: 1) == "作品 \(title)")
        }
        // the volume's own number given as chapter number
        #expect(KindleBookNaming.range([chapter(17, title: "第17卷")], unit: comicUnit) == "第17卷")
        // a title that is not a volume name is used as is
        #expect(KindleBookNaming.range([chapter(2554, volume: 17, title: "番外 雨天")], unit: comicUnit) == "番外 雨天")
        // several volumes
        let volumes = KindleBookNaming.range([chapter(2554, volume: 17), chapter(2600, volume: 18)], unit: comicUnit)
        #expect(volumes == String(format: KindleL10n.string("KINDLE_VOLUME_RANGE"), "17", "18"))
        // the chapter list of the book
        #expect(KindleBookAssembler.chapterTitle(byVolume, kind: .comic) == volume17)
        #expect(KindleBookAssembler.chapterTitle(chapter(2554, title: "第17卷"), kind: .comic) == "第17卷")
    }

    @Test("Ordinary chapter numbers are kept")
    func plausibleNumbers() {
        let single = String(format: KindleL10n.string("KINDLE_RANGE_SINGLE"), "160", comicUnit)
        // a chapter of volume 17
        #expect(KindleBookNaming.range([chapter(160, volume: 17)], unit: comicUnit) == single)
        #expect(KindleBookNaming.reliableChapterNumber(chapter(1100, volume: 108)) == 1100)
        #expect(KindleBookNaming.reliableChapterNumber(chapter(150, volume: 1)) == 150)
        // a chapter whose title also names its volume
        #expect(KindleBookNaming.reliableChapterNumber(chapter(160, volume: 17, title: "第17卷 第160话")) == 160)
        #expect(KindleBookAssembler.chapterTitle(chapter(160, volume: 17, title: "第17卷 第160话"), kind: .comic) == "第17卷 第160话")
        // chapter titles that merely mention a book or a number
        #expect(KindleBookNaming.reliableChapterNumber(chapter(12, title: "第十二章 一册书")) == 12)
        #expect(KindleBookNaming.reliableChapterNumber(chapter(7, title: "Lucky 7")) == 7)
        #expect(!KindleBookNaming.isVolumeTitle("卷土重来"))
        #expect(KindleBookNaming.isVolumeTitle("卷17"))
        #expect(KindleBookNaming.isVolumeTitle("Volume 3"))
        #expect(!KindleBookNaming.isVolumeTitle("Revolver 3"))
    }

    @Test("The jobs list names what was sent")
    func selectionLabels() {
        // one entry: its volume or title, not “1 chapter”
        #expect(KindleBookNaming.selectionLabel([chapter(2554, volume: 17)], unit: comicUnit) == KindleBookNaming.volumeName(17))
        #expect(KindleBookNaming.selectionLabel([chapter(2554, title: "第17卷")], unit: comicUnit) == "第17卷")
        #expect(KindleBookNaming.selectionLabel([chapter(12, title: "出发")], unit: comicUnit)
            == "\(String(format: KindleL10n.string("KINDLE_RANGE_SINGLE"), "12", comicUnit)) 出发")
        #expect(KindleBookNaming.selectionLabel([chapter(nil, volume: 3)], unit: comicUnit) == KindleBookNaming.volumeName(3))
        // several: the volume range when every entry has one, otherwise only the count is shown
        #expect(KindleBookNaming.selectionLabel([chapter(1, volume: 2), chapter(9, volume: 3)], unit: comicUnit)
            == String(format: KindleL10n.string("KINDLE_VOLUME_RANGE"), "2", "3"))
        #expect(KindleBookNaming.selectionLabel([chapter(1, volume: 2), chapter(2, volume: 2)], unit: comicUnit)
            == KindleBookNaming.volumeName(2))
        #expect(KindleBookNaming.selectionLabel([chapter(1), chapter(2)], unit: comicUnit) == nil)
    }

    @Test("Numbers and file names")
    func numbers() {
        #expect(KindleBookNaming.number(12) == "12")
        #expect(KindleBookNaming.number(12.5) == "12.5")
        #expect(KindleBookNaming.number(0.25) == "0.25")
        #expect(KindleBookNaming.fileName("a/b: c?") == "a_b_ c_.epub")
        #expect(KindleBookNaming.fileName("   ") == "book.epub")
    }

    @Test("Reading order: numbers first, then the reverse of the source list")
    func ordering() {
        let numbered = KindleBookAssembler.sortChapters([chapter(3), chapter(1, volume: 2), chapter(2, volume: 1)])
        // volume 1 before volume 2; the chapter without a volume is placed by its number
        #expect(numbered.map(\.chapterNumber) == [2, 1, 3])
        let byVolume = KindleBookAssembler.sortChapters([chapter(5, volume: 2), chapter(9, volume: 1), chapter(1, volume: 2)])
        #expect(byVolume.map(\.chapterNumber) == [9, 1, 5])
        var newest = KindleExportChapter(key: "b", title: "B", sourceOrder: 0)
        var oldest = KindleExportChapter(key: "a", title: "A", sourceOrder: 1)
        #expect(KindleBookAssembler.sortChapters([newest, oldest]).map(\.key) == ["a", "b"])
        newest.sourceOrder = nil
        oldest.sourceOrder = nil
        #expect(KindleBookAssembler.sortChapters([newest, oldest]).map(\.key) == ["b", "a"])
    }

    @Test("Chapter titles add the number only when missing")
    func chapterTitles() {
        let numbered = String(format: KindleL10n.string("KINDLE_RANGE_SINGLE"), "12", novelUnit)
        #expect(KindleBookAssembler.chapterTitle(chapter(12, title: "第12章 出发"), kind: .novel) == "第12章 出发")
        #expect(KindleBookAssembler.chapterTitle(chapter(12, title: "出发"), kind: .novel) == "\(numbered) 出发")
        #expect(KindleBookAssembler.chapterTitle(chapter(12), kind: .novel) == numbered)
    }

    @Test("Source volumes start groups only when enabled")
    func volumeGroups() {
        let chapters = [chapter(1, volume: 1), chapter(2, volume: 1), chapter(3, volume: 2)]
        #expect(KindleBookAssembler.volumeGroupStarts(chapters, enabled: true) == [2])
        #expect(KindleBookAssembler.volumeGroupStarts(chapters, enabled: false).isEmpty)
        #expect(KindleBookAssembler.volumeGroupStarts([chapter(1), chapter(2)], enabled: true).isEmpty)
    }
}

/// Builds download folders with generated content.
struct KindleDownloadFixture {
    let root: URL
    let sourceKey = "test.source"
    let mangaKey = "series/1"

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("kindle-downloads-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    var mangaDirectory: URL {
        root.appendingSafePathComponent(sourceKey).appendingSafePathComponent(mangaKey)
    }

    func chapterDirectory(_ key: String) -> URL {
        mangaDirectory.appendingSafePathComponent(key)
    }

    func addComicChapter(_ key: String, pages: Int, noise: Bool = false, seed: UInt64 = 1) throws {
        let directory = chapterDirectory(key)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for page in 1...pages {
            let image = noise
                ? KindleTestSupport.noisePage(seed: seed &* 1000 &+ UInt64(page))
                : KindleTestSupport.grayPage(width: 600, height: 900)
            try KindleTestSupport.encode(image, type: .png).write(to: directory.appendingPathComponent(String(format: "%03d.png", page)))
        }
    }

    func addNovelChapter(_ key: String, text: String, illustration: Bool = false, noisyIllustrations: Int = 0) throws {
        let directory = chapterDirectory(key)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: directory.appendingPathComponent("001.txt"))
        if illustration {
            let image = KindleTestSupport.colorPage(width: 400, height: 600)
            try KindleTestSupport.encode(image, type: .png).write(to: directory.appendingPathComponent("002.png"))
        }
        for index in 0..<noisyIllustrations {
            let image = KindleTestSupport.noisePage(width: 600, height: 900, seed: UInt64(index + 7))
            try KindleTestSupport.encode(image, type: .png).write(to: directory.appendingPathComponent(String(format: "%03d.png", index + 10)))
        }
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }
}

private func sampleProse(_ chapter: Int) -> String {
    let lines = (1...30).map { "第\(chapter)章的第\($0)段：清晨的雾气还没有散去，旅人沿着河岸慢慢走着，想着前方的城镇。" }
    return lines.joined(separator: "\n")
}

@Suite(.serialized) struct KindleBookAssemblerTests {
    private func input(_ fixture: KindleDownloadFixture, chapters: [KindleExportChapter]) throws -> KindleAssemblyInput {
        KindleAssemblyInput(
            title: "测试作品",
            authors: ["测试作者"],
            summary: "简介",
            sourceName: "测试源",
            webURL: "https://example.com/series/1",
            language: "zh",
            seriesID: "test.source/series-1",
            rightToLeft: true,
            chapters: try chapters.map { ($0, try KindlePageReader.read(chapterAt: fixture.chapterDirectory($0.key))) }
        )
    }

    private func workDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("kindle-work-\(UUID().uuidString)", isDirectory: true)
    }

    @Test("A comic export is one complete book, even when it is larger than a mail")
    func comicIsOneBook() async throws {
        let fixture = try KindleDownloadFixture()
        defer { fixture.remove() }
        var chapters: [KindleExportChapter] = []
        for number in 1...4 {
            try fixture.addComicChapter("c\(number)", pages: 3, noise: true, seed: UInt64(number))
            chapters.append(KindleExportChapter(key: "c\(number)", title: nil, chapterNumber: Float(number)))
        }
        let work = workDirectory()
        defer { try? FileManager.default.removeItem(at: work) }
        var options = KindleExportOptions()
        // a mail limit far below the size of the book
        options.maxMailBytes = 200_000
        let books = try await KindleBookAssembler(workDirectory: work, options: options)
            .buildComic(try input(fixture, chapters: chapters))

        #expect(books.count == 1)
        let book = try #require(books.first)
        #expect(book.bytes > options.bookBudget)
        let range = String(format: KindleL10n.string("KINDLE_RANGE"), "1", "4", KindleL10n.string("KINDLE_UNIT_COMIC"))
        #expect(book.title == "测试作品 \(range)")
        #expect(try KindleTestSupport.malformedEntries(book.url).isEmpty)
        let opf = try KindleTestSupport.string(book.url, "OEBPS/content.opf")
        #expect(opf.contains("<meta name=\"book-type\" content=\"comic\"/>"))
        #expect(opf.contains("page-progression-direction=\"rtl\""))
        // all 12 pages are there, once
        #expect(try KindleTestSupport.entries(book.url).filter { $0.hasPrefix("OEBPS/Text/p") }.count == 12)
        // the 400×600 noise pages were not enlarged; the page is still shown full screen
        let page = try KindleTestSupport.string(book.url, "OEBPS/Text/p00001.xhtml")
        #expect(page.contains("left:0px; top:0px; width:1264px; height:1680px;"))
    }

    @Test("A tankōbon stored as one chapter is titled by its volume, not the source's odd number")
    func volumeEntryTitle() async throws {
        let fixture = try KindleDownloadFixture()
        defer { fixture.remove() }
        try fixture.addComicChapter("v17", pages: 2)
        let chapters = [KindleExportChapter(key: "v17", title: nil, chapterNumber: 2554, volumeNumber: 17)]
        let work = workDirectory()
        defer { try? FileManager.default.removeItem(at: work) }
        let books = try await KindleBookAssembler(workDirectory: work, options: KindleExportOptions())
            .buildComic(try input(fixture, chapters: chapters))
        let book = try #require(books.first)
        let volume = String(format: KindleL10n.string("KINDLE_VOLUME_X"), "17")
        #expect(book.title == "测试作品 \(volume)")
        #expect(book.url.lastPathComponent.contains(volume))
        #expect(!book.url.lastPathComponent.contains("2554"))
        let opf = try KindleTestSupport.string(book.url, "OEBPS/content.opf")
        #expect(opf.contains("<dc:title id=\"title\">测试作品 \(volume)</dc:title>"))
        let nav = try KindleTestSupport.string(book.url, "OEBPS/nav.xhtml")
        #expect(nav.contains(volume) && !nav.contains("2554"))
    }

    @Test("A novel volume is not cut to fit a mail; only source volumes and the chapter limit split books")
    func novelNotCutByMailSize() async throws {
        let fixture = try KindleDownloadFixture()
        defer { fixture.remove() }
        var chapters: [KindleExportChapter] = []
        for number in 1...5 {
            try fixture.addNovelChapter("n\(number)", text: sampleProse(number), noisyIllustrations: number == 1 ? 2 : 0)
            chapters.append(KindleExportChapter(key: "n\(number)", title: nil, chapterNumber: Float(number), volumeNumber: 1))
        }
        let work = workDirectory()
        defer { try? FileManager.default.removeItem(at: work) }
        var options = KindleExportOptions()
        options.maxMailBytes = 150_000
        let books = try await KindleBookAssembler(workDirectory: work.appendingPathComponent("a"), options: options)
            .buildNovel(try input(fixture, chapters: chapters))
        #expect(books.count == 1)
        #expect(try #require(books.first).bytes > options.bookBudget)

        // the chapter limit the user set still applies
        options.maxChaptersPerBook = 2
        options.splitBySourceVolume = false
        let limited = try await KindleBookAssembler(workDirectory: work.appendingPathComponent("b"), options: options)
            .buildNovel(try input(fixture, chapters: chapters))
        #expect(limited.count == 3)
    }

    @Test("Small comic pages fill the fixed-layout viewport")
    func smallPageFillsViewport() {
        let book = FixedLayoutBook(
            metadata: EPUBMetadata(identifier: "urn:uuid:x", title: "t", language: "ja"),
            rightToLeft: true,
            device: .colorsoftSignature,
            cover: nil,
            chapters: []
        )
        let page = FixedLayoutPage(file: URL(fileURLWithPath: "/tmp/x.jpg"), width: 711, height: 945)
        let xhtml = FixedLayoutEPUBBuilder.pageXHTML(title: "p", image: "../Images/p.jpg", page: page, book: book, lang: "ja")
        #expect(xhtml.contains("left:0px; top:0px; width:1264px; height:1680px;"))
        #expect(xhtml.contains("<meta name=\"viewport\" content=\"width=1264, height=1680\"/>"))
    }

    @Test("Novels become one book per source volume with illustrations")
    func novelVolumes() async throws {
        let fixture = try KindleDownloadFixture()
        defer { fixture.remove() }
        var chapters: [KindleExportChapter] = []
        for number in 1...4 {
            try fixture.addNovelChapter("n\(number)", text: sampleProse(number), illustration: number == 1)
            chapters.append(KindleExportChapter(
                key: "n\(number)", title: "第\(number)章 旅途", chapterNumber: Float(number), volumeNumber: number <= 2 ? 1 : 2
            ))
        }
        let work = workDirectory()
        defer { try? FileManager.default.removeItem(at: work) }
        let assembler = KindleBookAssembler(workDirectory: work, options: KindleExportOptions())
        let books = try await assembler.buildNovel(try input(fixture, chapters: chapters))

        #expect(books.count == 2)
        let volume1 = String(format: KindleL10n.string("KINDLE_VOLUME_X"), "1")
        let volume2 = String(format: KindleL10n.string("KINDLE_VOLUME_X"), "2")
        #expect(books.map(\.title) == ["测试作品 \(volume1)", "测试作品 \(volume2)"])
        for book in books {
            #expect(try KindleTestSupport.malformedEntries(book.url).isEmpty)
            let opf = try KindleTestSupport.string(book.url, "OEBPS/content.opf")
            #expect(!opf.contains("pre-paginated"))
            #expect(opf.contains("<dc:language>zh-CN</dc:language>"))
        }
        let first = try KindleTestSupport.entries(books[0].url)
        #expect(first.contains { $0.hasPrefix("OEBPS/Images/i") })
        #expect(first.contains("OEBPS/Text/c0002.xhtml"))
        let chapterText = try KindleTestSupport.string(books[0].url, "OEBPS/Text/c0001.xhtml")
        #expect(chapterText.contains("清晨的雾气还没有散去"))
        // the illustration page is a full-page image, not missing
        #expect(!chapterText.contains(NovelXHTMLRenderer.missingImageText))
        let second = try KindleTestSupport.string(books[1].url, "OEBPS/Text/c0001.xhtml")
        #expect(second.contains("第3章"))
    }
}

@Suite(.serialized) struct KindleExportManagerTests {
    private struct Environment {
        let fixture: KindleDownloadFixture
        let state: URL
        let work: URL
        let server: MockSMTPServer
        let manager: KindleExportManager

        enum MailSetup { case configured, missing, invalidAddress }

        init(
            behavior: MockSMTPServer.Behavior = .init(),
            options: KindleExportOptions = .init(),
            password: String = "app-password",
            mail: MailSetup = .configured
        ) throws {
            fixture = try KindleDownloadFixture()
            state = FileManager.default.temporaryDirectory.appendingPathComponent("kindle-state-\(UUID().uuidString)", isDirectory: true)
            work = FileManager.default.temporaryDirectory.appendingPathComponent("kindle-jobs-\(UUID().uuidString)", isDirectory: true)
            let server = MockSMTPServer(behavior)
            self.server = server
            let configuration = KindleMailConfiguration(
                smtp: .mock(password: password), from: "reader@example.com", kindleAddress: "someone@kindle.com"
            )
            manager = KindleExportManager(
                stateDirectory: state,
                workRoot: work,
                downloadsRoot: fixture.root,
                options: { options },
                mailConfiguration: {
                    switch mail {
                        case .configured: return configuration
                        case .missing: throw KindleMailConfiguration.Problem.missingPassword
                        case .invalidAddress: throw KindleMailConfiguration.Problem.invalidAddress("someone@kindle")
                    }
                },
                mailFactory: server.factory,
                retryDelayUnit: 1_000_000 // milliseconds
            )
        }

        func job(_ keys: [String], kind: KindleContentKind? = nil) -> KindleExportJob {
            KindleExportJob(
                id: UUID(),
                sourceKey: fixture.sourceKey,
                mangaKey: fixture.mangaKey,
                title: "测试作品",
                chapters: keys.enumerated().map { KindleExportChapter(key: $1, title: nil, chapterNumber: Float($0 + 1)) },
                kindOverride: kind
            )
        }

        func cleanUp() {
            fixture.remove()
            try? FileManager.default.removeItem(at: state)
            try? FileManager.default.removeItem(at: work)
        }
    }

    @Test("A comic job is built, mailed and cleaned up")
    func comicJob() async throws {
        let env = try Environment()
        defer { env.cleanUp() }
        try env.fixture.addComicChapter("c1", pages: 2)
        try env.fixture.addComicChapter("c2", pages: 2)
        let job = await env.manager.enqueue(env.job(["c1", "c2", "missing"]))
        await env.manager.waitUntilIdle()

        let done = try #require(await env.manager.jobs.first { $0.id == job.id })
        #expect(done.status == .completed)
        #expect(done.detectedKind == .comic)
        #expect(done.parts.count == 1 && done.allPartsDelivered)
        #expect(done.parts.first?.delivery == .mail)
        #expect(done.parts.first?.sent == true)
        #expect(done.exportedParts.isEmpty)
        #expect(done.skippedChapters.count == 1)
        #expect(!FileManager.default.fileExists(atPath: env.work.appendingPathComponent(job.id.uuidString).path))

        let message = try #require(env.server.messages.first)
        let (headers, _) = MIMETestParser.split(message)
        #expect(headers.contains("To: someone@kindle.com"))
        let attachment = try #require(MIMETestParser.parts(message).last)
        #expect(attachment.headers.contains("application/epub+zip"))
        #expect(attachment.data.starts(with: Data("PK".utf8)))
        #expect(String(bytes: attachment.data[30..<38], encoding: .ascii) == "mimetype")

        // the jobs list survives a relaunch
        let reloaded = KindleExportManager(stateDirectory: env.state, workRoot: env.work, downloadsRoot: env.fixture.root)
        await reloaded.load()
        #expect(await reloaded.jobs.first?.status == .completed)
    }

    @Test("Novel chapters are detected and sent as a reflowable book")
    func novelJob() async throws {
        let env = try Environment()
        defer { env.cleanUp() }
        try env.fixture.addNovelChapter("n1", text: sampleProse(1))
        try env.fixture.addNovelChapter("n2", text: sampleProse(2))
        let job = await env.manager.enqueue(env.job(["n1", "n2"]))
        await env.manager.waitUntilIdle()
        let done = try #require(await env.manager.jobs.first { $0.id == job.id })
        #expect(done.status == .completed)
        #expect(done.detectedKind == .novel)
        #expect(env.server.messages.count == 1)
    }

    @Test("Temporary mail errors are retried")
    func retriesTemporaryErrors() async throws {
        let env = try Environment(behavior: .init(failingConnections: 1, temporaryDataFailures: 1))
        defer { env.cleanUp() }
        try env.fixture.addComicChapter("c1", pages: 1)
        let job = await env.manager.enqueue(env.job(["c1"]))
        await env.manager.waitUntilIdle()
        let done = try #require(await env.manager.jobs.first { $0.id == job.id })
        #expect(done.status == .completed)
        #expect(done.attempts == 3)
        #expect(env.server.connections == 3)
        #expect(env.server.messages.count == 1)
    }

    @Test("A wrong password fails at once and keeps the built books for a retry")
    func authenticationFailure() async throws {
        let env = try Environment(password: "wrong")
        defer { env.cleanUp() }
        try env.fixture.addComicChapter("c1", pages: 1)
        let job = await env.manager.enqueue(env.job(["c1"]))
        await env.manager.waitUntilIdle()
        let failed = try #require(await env.manager.jobs.first { $0.id == job.id })
        #expect(failed.status == .failed)
        #expect(failed.errorMessage == KindleL10n.string("KINDLE_ERROR_AUTH"))
        #expect(env.server.connections == 1)
        let books = env.work.appendingPathComponent(job.id.uuidString).appendingPathComponent("books")
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: books.path)) ?? []).count == 1)

        // stale failed jobs and their files go away after a week
        await env.manager.cleanupStale(now: Date().addingTimeInterval(KindleExportManager.retentionInterval + 60))
        #expect(await env.manager.jobs.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: books.path))
    }

    @Test("Nothing downloaded fails with a clear message")
    func nothingDownloaded() async throws {
        let env = try Environment()
        defer { env.cleanUp() }
        let job = await env.manager.enqueue(env.job(["absent"]))
        await env.manager.waitUntilIdle()
        let failed = try #require(await env.manager.jobs.first { $0.id == job.id })
        #expect(failed.status == .failed)
        #expect(failed.errorMessage == KindleL10n.string("KINDLE_ERROR_NOT_DOWNLOADED"))
        #expect(env.server.connections == 0)
    }

    @Test("Resending as another kind queues a new job with that kind")
    func resendAsNovel() async throws {
        let env = try Environment()
        defer { env.cleanUp() }
        try env.fixture.addComicChapter("c1", pages: 1)
        let job = await env.manager.enqueue(env.job(["c1"]))
        await env.manager.waitUntilIdle()
        await env.manager.resend(job.id, as: .novel)
        await env.manager.waitUntilIdle()
        let jobs = await env.manager.jobs
        #expect(jobs.count == 2)
        let resent = try #require(jobs.first { $0.id != job.id })
        #expect(resent.kindOverride == .novel)
        #expect(resent.kind == .novel)
        #expect(resent.status == .completed)
        #expect(env.server.messages.count == 2)
    }

    @Test("Cancelling a running job stops it")
    func cancel() async throws {
        let env = try Environment(behavior: .init(acceptDelay: 5))
        defer { env.cleanUp() }
        try env.fixture.addComicChapter("c1", pages: 1)
        let job = await env.manager.enqueue(env.job(["c1"]))
        // wait until sending has started
        for _ in 0..<200 {
            if await env.manager.jobs.first?.status == .sending { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        await env.manager.cancel(job.id)
        await env.manager.waitUntilIdle()
        let cancelled = try #require(await env.manager.jobs.first { $0.id == job.id })
        #expect(cancelled.status == .cancelled)
    }

    @Test("A book larger than the mail limit is exported as a file instead of mailed")
    func oversizedBookIsExported() async throws {
        var options = KindleExportOptions()
        options.maxMailBytes = 150_000
        let env = try Environment(options: options)
        defer { env.cleanUp() }
        for number in 1...2 {
            try env.fixture.addComicChapter("c\(number)", pages: 3, noise: true, seed: UInt64(number))
        }
        let job = await env.manager.enqueue(env.job(["c1", "c2"]))
        await env.manager.waitUntilIdle()

        let done = try #require(await env.manager.jobs.first { $0.id == job.id })
        #expect(done.status == .exported)
        #expect(done.status.isSuccess)
        #expect(done.errorMessage == nil)
        #expect(done.parts.count == 1)
        let part = try #require(done.parts.first)
        #expect(part.delivery == .file)
        #expect(part.exportReason == .tooLarge)
        #expect(!part.sent)
        #expect(part.bytes > options.bookBudget)
        // no mail was attempted
        #expect(env.server.connections == 0)

        // the complete book stays on disk, outside the work folder, with a readable name
        let url = try #require(env.manager.exportedFileURL(job: job.id, part: part))
        #expect(url.lastPathComponent == KindleBookNaming.fileName(part.title))
        #expect(FileManager.default.fileExists(atPath: url.path))
        #expect((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) == part.bytes)
        #expect(try KindleTestSupport.malformedEntries(url).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: env.work.appendingPathComponent(job.id.uuidString).path))

        // it survives a relaunch and the stale-file cleanup of a young job
        let reloaded = KindleExportManager(stateDirectory: env.state, workRoot: env.work, downloadsRoot: env.fixture.root)
        await reloaded.load()
        #expect(await reloaded.jobs.first?.status == .exported)
        #expect(FileManager.default.fileExists(atPath: url.path))

        // deleting the job deletes the file
        await env.manager.remove(job.id)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test("Exported files are removed with their job after the retention period")
    func exportRetention() async throws {
        let env = try Environment(mail: .missing)
        defer { env.cleanUp() }
        try env.fixture.addComicChapter("c1", pages: 1)
        let job = await env.manager.enqueue(env.job(["c1"]))
        await env.manager.waitUntilIdle()
        let part = try #require(await env.manager.jobs.first?.parts.first)
        let url = try #require(env.manager.exportedFileURL(job: job.id, part: part))
        // kept while the job is young
        await env.manager.cleanupStale()
        #expect(FileManager.default.fileExists(atPath: url.path))
        // gone once the job has expired
        await env.manager.cleanupStale(now: Date().addingTimeInterval(KindleExportManager.retentionInterval + 60))
        #expect(await env.manager.jobs.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test("Without a mail account books are still exported")
    func exportWithoutMailAccount() async throws {
        let env = try Environment(mail: .missing)
        defer { env.cleanUp() }
        try env.fixture.addComicChapter("c1", pages: 1)
        let job = await env.manager.enqueue(env.job(["c1"]))
        await env.manager.waitUntilIdle()
        let done = try #require(await env.manager.jobs.first { $0.id == job.id })
        #expect(done.status == .exported)
        let part = try #require(done.parts.first)
        // small enough for a mail, but there is no account
        #expect(part.delivery == .mail)
        #expect(part.exportReason == .mailNotConfigured)
        #expect(env.server.connections == 0)
        let url = try #require(env.manager.exportedFileURL(job: job.id, part: part))
        #expect(FileManager.default.fileExists(atPath: url.path))
    }

    @Test("A wrong Kindle address is an error, not a silent export")
    func invalidAddressFails() async throws {
        let env = try Environment(mail: .invalidAddress)
        defer { env.cleanUp() }
        try env.fixture.addComicChapter("c1", pages: 1)
        let job = await env.manager.enqueue(env.job(["c1"]))
        await env.manager.waitUntilIdle()
        let done = try #require(await env.manager.jobs.first { $0.id == job.id })
        #expect(done.status == .failed)
        #expect(done.exportedParts.isEmpty)
    }

    @Test("Volumes within the limit are mailed, bigger ones exported, in the same job")
    func mixedDelivery() async throws {
        // measure the two volumes first
        let probe = try Environment()
        defer { probe.cleanUp() }
        try probe.fixture.addNovelChapter("n1", text: sampleProse(1), noisyIllustrations: 2)
        try probe.fixture.addNovelChapter("n2", text: sampleProse(2))
        let chapters = [
            KindleExportChapter(key: "n1", title: nil, chapterNumber: 1, volumeNumber: 1),
            KindleExportChapter(key: "n2", title: nil, chapterNumber: 2, volumeNumber: 2)
        ]
        let measured = try await KindleBookAssembler(
            workDirectory: probe.work.appendingPathComponent("measure"), options: KindleExportOptions()
        ).buildNovel(KindleAssemblyInput(
            title: "测试作品",
            seriesID: "x",
            chapters: try chapters.map { ($0, try KindlePageReader.read(chapterAt: probe.fixture.chapterDirectory($0.key))) }
        ))
        #expect(measured.count == 2)
        let large = measured[0].bytes
        let small = measured[1].bytes
        #expect(large > small * 2)

        // a mail limit between the two
        var options = KindleExportOptions()
        options.maxMailBytes = (small + large) / 2 * 78 / 57 + 64 * 1024
        #expect(options.bookBudget > small && options.bookBudget < large)
        let env = try Environment(options: options)
        defer { env.cleanUp() }
        try env.fixture.addNovelChapter("n1", text: sampleProse(1), noisyIllustrations: 2)
        try env.fixture.addNovelChapter("n2", text: sampleProse(2))
        var job = env.job([])
        job.chapters = chapters
        let queued = await env.manager.enqueue(job)
        await env.manager.waitUntilIdle()

        let done = try #require(await env.manager.jobs.first { $0.id == queued.id })
        #expect(done.status == .exported)
        #expect(done.parts.count == 2)
        #expect(done.parts[0].isExported && done.parts[0].exportReason == .tooLarge)
        #expect(done.parts[1].sent && !done.parts[1].isExported)
        #expect(env.server.messages.count == 1)
    }

    @Test("Jobs saved by the previous version still load")
    func decodesOldParts() throws {
        let json = #"{"title":"书 第1卷","fileName":"01-书.epub","bytes":1234,"sent":true}"#
        let part = try JSONDecoder().decode(KindleExportPart.self, from: Data(json.utf8))
        #expect(part.delivery == .mail)
        #expect(part.sent && part.isDelivered && !part.isExported)
    }

}
