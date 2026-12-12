//
//  ReflowableEPUBTests.swift
//  AidokuTests
//
//  LOCAL PATCH: kindle — XHTML rendering of novel chapters and the reflowable EPUB builder.
//

import Foundation
import Testing
import UniformTypeIdentifiers
@testable import Aidoku

@Suite struct NovelXHTMLRendererTests {
    private func renderer(
        _ mode: NovelWritingMode = .horizontal,
        maxFileBytes: Int = 200_000,
        images: [String: NovelImageAsset] = [:]
    ) -> NovelXHTMLRenderer {
        var options = NovelRenderOptions()
        options.writingMode = mode
        options.maxFileBytes = maxFileBytes
        return NovelXHTMLRenderer(options: options, resolveImage: { images[$0] })
    }

    @Test("Output is well-formed and escaped")
    func wellFormed() {
        let chapter = NovelChapter(title: "第1章 <开始> & 结束", blocks: [
            .paragraph([.text("他说：“a < b & c > d”，\u{00A0}然后'离开'。")]),
            .paragraph([.text("第二段"), .lineBreak, .emphasis([.text("强调")]), .ruby(base: "漢", annotation: "かん")]),
            .heading(level: 2, [.text("小标题")]),
            .sceneBreak,
            .quote([[.text("引用")]]),
            .list(ordered: true, items: [[.text("一")], [.text("二")]]),
            .table([[.init(isHeader: true, content: [.text("甲")])], [.init(isHeader: false, content: [.text("乙")])]]),
            .preformatted("code <x>"),
            .image(key: "missing.jpg", caption: "图", fullPage: nil)
        ])
        let rendered = renderer().render(chapter: chapter, stem: "Text/c0001")
        #expect(rendered.files.count == 1)
        let xhtml = rendered.files[0].content
        #expect(KindleTestSupport.isWellFormedXML(xhtml))
        #expect(xhtml.contains("<h2 class=\"chap\" id=\"chap\">第1章 &lt;开始&gt; &amp; 结束</h2>"))
        #expect(xhtml.contains("&#39;离开&#39;"))
        #expect(!xhtml.contains("&nbsp;"))
        #expect(xhtml.contains(NovelXHTMLRenderer.missingImageText))
        #expect(xhtml.contains("xml:lang=\"zh-CN\""))
        #expect(rendered.navPoint.href == "Text/c0001.xhtml#chap")
    }

    @Test("Large chapters are split at paragraph boundaries")
    func splitsLargeChapters() {
        let paragraph = String(repeating: "很长的段落。", count: 100) // ~1.8 KB per paragraph
        let chapter = NovelChapter(title: "长章", blocks: Array(repeating: .paragraph([.text(paragraph)]), count: 200))
        let rendered = renderer(maxFileBytes: 50_000).render(chapter: chapter, stem: "Text/c0002")
        #expect(rendered.files.count >= 7)
        #expect(rendered.files.map(\.href).prefix(2) == ["Text/c0002.xhtml", "Text/c0002_2.xhtml"])
        for file in rendered.files {
            #expect(file.content.utf8.count < 55_000)
            #expect(KindleTestSupport.isWellFormedXML(file.content))
        }
        // every paragraph survives the split
        let total = rendered.files.map { $0.content.components(separatedBy: "<p>").count - 1 }.reduce(0, +)
        #expect(total == 200)
    }

    @Test("Sections start new files and appear as child TOC entries")
    func sections() {
        let chapter = NovelChapter(title: "第一卷 一卷全", blocks: [
            .heading(level: 1, [.text("第一卷 序")]),
            .paragraph([.text("序文。")]),
            .heading(level: 1, [.text("第一卷 第一章")]),
            .paragraph([.text("正文。")]),
            .heading(level: 1, [.text("第一卷 后记")]),
            .paragraph([.text("后记。")])
        ])
        let rendered = renderer().render(chapter: chapter, stem: "Text/c0001")
        #expect(rendered.files.count == 3)
        #expect(rendered.navPoint.children.map(\.title) == ["第一卷 序", "第一卷 第一章", "第一卷 后记"])
        #expect(rendered.navPoint.children.map(\.href) == [
            "Text/c0001.xhtml#s1", "Text/c0001_2.xhtml#s2", "Text/c0001_3.xhtml#s3"
        ])
        // the chapter title and the first section share the first file
        #expect(rendered.files[0].content.contains("class=\"chap\""))
        #expect(rendered.files[0].content.contains("<h3 class=\"sec\" id=\"s1\">"))
    }

    @Test("A single heading stays inline")
    func singleHeading() {
        let chapter = NovelChapter(title: "第2章", blocks: [.paragraph([.text("甲")]), .heading(level: 1, [.text("第一节")]), .paragraph([.text("乙")])])
        let rendered = renderer().render(chapter: chapter, stem: "Text/c0002")
        #expect(rendered.files.count == 1)
        #expect(rendered.navPoint.children.isEmpty)
    }

    @Test("Large images are full pages, small ones inline")
    func imagePlacement() {
        let images = [
            "big": NovelImageAsset(href: "../Images/i0001.jpg", width: 1200, height: 1600),
            "small": NovelImageAsset(href: "../Images/i0002.jpg", width: 400, height: 300)
        ]
        let r = renderer(images: images)
        #expect(r.render(block: .image(key: "big", caption: nil, fullPage: nil), anchor: nil).contains("illus-full"))
        #expect(r.render(block: .image(key: "small", caption: nil, fullPage: nil), anchor: nil).contains("illus-inline"))
        #expect(r.render(block: .image(key: "small", caption: "说明", fullPage: true), anchor: nil).contains("illus-full"))
        #expect(r.render(block: .image(key: "small", caption: "说明", fullPage: true), anchor: nil).contains("<p class=\"caption\">说明</p>"))
    }

    @Test("Vertical mode sets short numbers upright without breaking entities")
    func tateChuYoko() {
        let r = renderer(.vertical)
        #expect(r.text("明治38年の'春'、2024年") == "明治<span class=\"tcy\">38</span>年の&#39;春&#39;、2024年")
        #expect(r.text("3.14") == "3.14")
        let doc = r.document(title: "t", body: "<p>\(r.text("第1話 & 'x'"))</p>")
        #expect(KindleTestSupport.isWellFormedXML(doc))
        #expect(doc.contains("class=\"vrtl\""))
    }
}

@Suite struct ReflowableEPUBBuilderTests {
    private func book(
        volumes: [NovelVolume],
        options: ReflowableEPUBOptions = .init(),
        images: [String: KindleProcessedImage] = [:]
    ) -> ReflowableBook {
        ReflowableBook(
            metadata: KindleTestSupport.metadata,
            volumes: volumes,
            cover: nil,
            images: images,
            info: NovelBookInfo(description: "简介第一行\n简介第二行", sourceName: "测试源", sourceURL: "https://example.com/?a=1&b=2", rangeText: "第1–2章"),
            options: options
        )
    }

    private let chapters = [
        NovelChapter(title: "第1章 开始", blocks: [.paragraph([.text("正文一。")])]),
        NovelChapter(title: "第2章 结束", blocks: [.paragraph([.text("正文二。")]), .image(key: "a", caption: nil, fullPage: true)])
    ]

    private func illustration() throws -> KindleProcessedImage {
        let data = KindleTestSupport.encode(KindleTestSupport.colorPage(), type: .png)
        return try #require(try KindleImageProcessor.process(data: data, options: .illustration(device: .default)).first)
    }

    @Test("Reflowable package metadata")
    func packageMetadata() throws {
        let url = KindleTestSupport.temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let input = book(volumes: [.init(title: nil, chapters: chapters)], images: ["a": try illustration()])
        let report = try ReflowableEPUBBuilder.build(input, to: url)
        #expect(report.chapterCount == 2)
        #expect(report.imageCount == 1)
        #expect(report.missingImages.isEmpty)

        let opf = try KindleTestSupport.string(url, "OEBPS/content.opf")
        #expect(!opf.contains("pre-paginated"))
        #expect(!opf.contains("fixed-layout"))
        #expect(!opf.contains("book-type"))
        #expect(!opf.contains("original-resolution"))
        #expect(opf.contains("<dc:language>zh-CN</dc:language>"))
        #expect(opf.contains("xml:lang=\"zh-CN\""))
        #expect(opf.contains("page-progression-direction=\"ltr\""))
        #expect(opf.contains("properties=\"cover-image\""))
        #expect(opf.contains("<meta name=\"cover\" content=\"cover-img\"/>"))
        #expect(opf.contains("<reference type=\"text\""))
        #expect(try KindleTestSupport.malformedEntries(url).isEmpty)

        let (hrefs, spine) = KindleTestSupport.manifestAndSpine(opf)
        let entries = Set(try KindleTestSupport.entries(url))
        for href in hrefs.values {
            #expect(entries.contains("OEBPS/\(href)"), "missing \(href)")
        }
        #expect(spine == ["cover", "info", "toc-page", "c0001", "c0002"])

        let css = try KindleTestSupport.string(url, "OEBPS/Styles/novel.css")
        #expect(!css.contains("!important"))
        #expect(!css.contains("font-family"))
        #expect(!css.contains("line-height"))
        #expect(css.contains("text-indent: 2em"))

        let nav = try KindleTestSupport.string(url, "OEBPS/nav.xhtml")
        #expect(nav.contains("epub:type=\"landmarks\""))
        #expect(nav.contains("epub:type=\"bodymatter\""))
        let info = try KindleTestSupport.string(url, "OEBPS/Text/info.xhtml")
        #expect(info.contains("https://example.com/?a=1&amp;b=2"))
    }

    @Test("Volumes give a two-level table of contents")
    func volumes() throws {
        let url = KindleTestSupport.temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        try ReflowableEPUBBuilder.build(book(volumes: [
            .init(title: "第一卷", chapters: [chapters[0]]),
            .init(title: "第二卷", chapters: [chapters[1]])
        ]), to: url)
        let ncx = try KindleTestSupport.string(url, "OEBPS/toc.ncx")
        #expect(ncx.contains("<meta name=\"dtb:depth\" content=\"2\"/>"))
        let opf = try KindleTestSupport.string(url, "OEBPS/content.opf")
        let (_, spine) = KindleTestSupport.manifestAndSpine(opf)
        #expect(spine == ["cover", "info", "toc-page", "v01", "c0001", "v02", "c0002"])
        let toc = try KindleTestSupport.string(url, "OEBPS/Text/toc.xhtml")
        #expect(toc.contains("<li class=\"vol\"><a href=\"v01.xhtml\">第一卷</a></li>"))
        #expect(toc.contains("<a href=\"c0002.xhtml#chap\">第2章 结束</a>"))
    }

    @Test("Missing and duplicate images")
    func images() throws {
        let url = KindleTestSupport.temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let image = try illustration()
        let chapter = NovelChapter(title: "第1章", blocks: [
            .image(key: "a", caption: nil, fullPage: nil),
            .image(key: "b", caption: nil, fullPage: nil),
            .image(key: "gone", caption: nil, fullPage: nil)
        ])
        let input = book(volumes: [.init(title: nil, chapters: [chapter])], images: ["a": image, "b": image])
        let report = try ReflowableEPUBBuilder.build(input, to: url)
        #expect(report.imageCount == 1)
        #expect(report.missingImages == ["gone"])
        let entries = try KindleTestSupport.entries(url)
        #expect(entries.filter { $0.hasPrefix("OEBPS/Images/i") }.count == 1)
    }

    @Test("Vertical writing mode")
    func vertical() throws {
        let url = KindleTestSupport.temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        var options = ReflowableEPUBOptions()
        options.writingMode = .vertical
        try ReflowableEPUBBuilder.build(book(volumes: [.init(title: nil, chapters: chapters)], options: options), to: url)
        let opf = try KindleTestSupport.string(url, "OEBPS/content.opf")
        #expect(opf.contains("page-progression-direction=\"rtl\""))
        #expect(opf.contains("<meta name=\"primary-writing-mode\" content=\"vertical-rl\"/>"))
        let css = try KindleTestSupport.string(url, "OEBPS/Styles/novel.css")
        #expect(css.contains("writing-mode: vertical-rl"))
        #expect(try KindleTestSupport.malformedEntries(url).isEmpty)
    }

    @Test("Front matter can be turned off")
    func noFrontMatter() throws {
        let url = KindleTestSupport.temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        var options = ReflowableEPUBOptions()
        options.includeInfoPage = false
        options.includeTocPage = false
        try ReflowableEPUBBuilder.build(book(volumes: [.init(title: nil, chapters: chapters)], options: options), to: url)
        let (_, spine) = KindleTestSupport.manifestAndSpine(try KindleTestSupport.string(url, "OEBPS/content.opf"))
        #expect(spine == ["cover", "c0001", "c0002"])
    }

    @Test("Text cover is generated when there is no cover art")
    func textCover() throws {
        let cover = try KindleTextCoverRenderer.render(title: "测试书", author: "作者", device: .colorsoftSignature)
        #expect(cover.width == 1264 && cover.height == 1680)
        #expect(KindleTestSupport.inspect(cover.data).colorModel == "Gray")
    }
}
