//
//  KindleEPUBTests.swift
//  AidokuTests
//
//  LOCAL PATCH: kindle — OCF container, package documents and the fixed-layout comic builder.
//

import Foundation
import Testing
import UniformTypeIdentifiers
@testable import Aidoku

@Suite struct EPUBPackageWriterTests {
    @Test("mimetype is the first entry, stored, without extra field")
    func mimetypeFirst() throws {
        let url = KindleTestSupport.temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try EPUBPackageWriter(url: url)
        try writer.addContent(href: "Text/a.xhtml", string: "<html/>")
        var package = EPUBPackage(metadata: KindleTestSupport.metadata)
        package.manifest = EPUBPackageWriter.standardManifestItems
        try writer.finish(package: package)

        let bytes = [UInt8](try Data(contentsOf: url))
        // local file header: signature, …, method at 8, name length at 26, extra length at 28
        #expect(bytes[0..<4] == [0x50, 0x4B, 0x03, 0x04])
        #expect(bytes[8] == 0 && bytes[9] == 0) // stored
        #expect(bytes[26] == 8 && bytes[27] == 0) // "mimetype"
        #expect(bytes[28] == 0 && bytes[29] == 0) // no extra field
        #expect(String(bytes: bytes[30..<38], encoding: .ascii) == "mimetype")
        #expect(String(bytes: bytes[38..<58], encoding: .ascii) == "application/epub+zip")

        let entries = try KindleTestSupport.entries(url)
        #expect(entries.first == "mimetype")
        #expect(entries.contains("META-INF/container.xml"))
        #expect(entries.contains("OEBPS/content.opf"))
        #expect(try KindleTestSupport.malformedEntries(url).isEmpty)
    }

    @Test("Duplicate paths are rejected")
    func duplicatePath() throws {
        let url = KindleTestSupport.temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try EPUBPackageWriter(url: url)
        try writer.addContent(href: "a.css", string: "")
        #expect(throws: EPUBWriterError.duplicatePath("OEBPS/a.css")) {
            try writer.addContent(href: "a.css", string: "")
        }
    }

    @Test("Escaping produces only XML entities and drops invalid characters")
    func escaping() {
        #expect(EPUBXML.escape("a<b>&\"'") == "a&lt;b&gt;&amp;&quot;&#39;")
        #expect(EPUBXML.escape("x\u{0}\u{8}y\u{B}z\tw") == "xyz\tw")
        #expect(EPUBXML.escape("\u{00A0}") == "\u{00A0}") // stays a character, never &nbsp;
    }

    @Test("Language tags", arguments: [
        ("zh", "zh-CN"), ("zh-Hans", "zh-CN"), ("zh-hant", "zh-TW"), ("zh_TW", "zh-TW"),
        ("ja", "ja"), ("pt-br", "pt-BR"), ("", "zh-CN")
    ])
    func languageTags(input: String, expected: String) {
        #expect(EPUBXML.languageTag(input) == expected)
    }

    @Test("UUID v5 is stable and versioned")
    func uuidV5() {
        let a = EPUBXML.uuidV5(name: "source|manga|1-12")
        let b = EPUBXML.uuidV5(name: "source|manga|1-12")
        let c = EPUBXML.uuidV5(name: "source|manga|1-13")
        #expect(a == b)
        #expect(a != c)
        #expect(a.uuidString.dropFirst(14).first == "5")
    }

    @Test("Nested navigation produces matching nav and NCX")
    func navigation() {
        var package = EPUBPackage(metadata: KindleTestSupport.metadata)
        package.toc = [
            .init(title: "第一卷", href: "Text/v01.xhtml", children: [
                .init(title: "第1章", href: "Text/c0001.xhtml#chap", children: [.init(title: "序", href: "Text/c0001.xhtml#s1")])
            ])
        ]
        let nav = EPUBPackageWriter.navXHTML(package)
        let ncx = EPUBPackageWriter.ncx(package)
        #expect(KindleTestSupport.isWellFormedXML(nav))
        #expect(KindleTestSupport.isWellFormedXML(ncx))
        #expect(nav.contains("epub:type=\"toc\""))
        #expect(ncx.contains("<meta name=\"dtb:depth\" content=\"3\"/>"))
        #expect(ncx.components(separatedBy: "<navPoint ").count - 1 == 3)
        #expect(ncx.contains("playOrder=\"3\""))
    }
}

@Suite struct FixedLayoutEPUBBuilderTests {
    private func pages(_ count: Int) throws -> [KindleProcessedImage] {
        let options = KindleImageOptions.comic(device: .default, rightToLeft: true)
        let data = KindleTestSupport.encode(KindleTestSupport.grayPage(), type: .png)
        let page = try #require(try KindleImageProcessor.process(data: data, options: options).first)
        return Array(repeating: page, count: count)
    }

    private func build(rightToLeft: Bool) throws -> URL {
        let url = KindleTestSupport.temporaryURL()
        let book = FixedLayoutBook(
            metadata: KindleTestSupport.metadata,
            rightToLeft: rightToLeft,
            device: .default,
            cover: nil,
            chapters: [
                .init(title: "第1话", pages: try pages(3)),
                .init(title: "第2话 <特别篇>", pages: try pages(2))
            ]
        )
        try FixedLayoutEPUBBuilder.build(book, to: url)
        return url
    }

    @Test("RTL book declares Kindle comic metadata")
    func rightToLeft() throws {
        let url = try build(rightToLeft: true)
        defer { try? FileManager.default.removeItem(at: url) }
        let opf = try KindleTestSupport.string(url, "OEBPS/content.opf")
        #expect(opf.contains("page-progression-direction=\"rtl\""))
        #expect(opf.contains("<meta name=\"primary-writing-mode\" content=\"horizontal-rl\"/>"))
        #expect(opf.contains("<meta property=\"rendition:layout\">pre-paginated</meta>"))
        #expect(opf.contains("<meta name=\"fixed-layout\" content=\"true\"/>"))
        #expect(opf.contains("<meta name=\"original-resolution\" content=\"1264x1680\"/>"))
        #expect(opf.contains("<meta name=\"book-type\" content=\"comic\"/>"))
        #expect(opf.contains("<meta name=\"cover\" content=\"cover-img\"/>"))
        #expect(try KindleTestSupport.malformedEntries(url).isEmpty)
    }

    @Test("LTR book uses ltr progression")
    func leftToRight() throws {
        let url = try build(rightToLeft: false)
        defer { try? FileManager.default.removeItem(at: url) }
        let opf = try KindleTestSupport.string(url, "OEBPS/content.opf")
        #expect(opf.contains("page-progression-direction=\"ltr\""))
        #expect(opf.contains("content=\"horizontal-lr\""))
    }

    @Test("Manifest, spine and files agree; one TOC entry per chapter")
    func manifestConsistency() throws {
        let url = try build(rightToLeft: true)
        defer { try? FileManager.default.removeItem(at: url) }
        let opf = try KindleTestSupport.string(url, "OEBPS/content.opf")
        let (hrefs, spine) = KindleTestSupport.manifestAndSpine(opf)
        let entries = Set(try KindleTestSupport.entries(url))
        for href in hrefs.values {
            #expect(entries.contains("OEBPS/\(href)"), "missing \(href)")
        }
        #expect(spine.count == 5)
        #expect(spine.allSatisfy { hrefs[$0] != nil })
        let page = try KindleTestSupport.string(url, "OEBPS/Text/p00001.xhtml")
        #expect(page.contains("<meta name=\"viewport\" content=\"width=1264, height=1680\"/>"))
        let nav = try KindleTestSupport.string(url, "OEBPS/nav.xhtml")
        #expect(nav.contains("Text/p00004.xhtml"))
        #expect(nav.contains("第2话 &lt;特别篇&gt;"))
    }

    @Test("An empty book is rejected")
    func emptyBook() {
        let book = FixedLayoutBook(metadata: KindleTestSupport.metadata, rightToLeft: true, device: .default, cover: nil, chapters: [])
        #expect(throws: EPUBWriterError.emptyBook) {
            try FixedLayoutEPUBBuilder.build(book, to: KindleTestSupport.temporaryURL())
        }
    }
}
