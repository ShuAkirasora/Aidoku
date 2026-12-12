//
//  KindlePhase0SampleTests.swift
//  AidokuTests
//
//  LOCAL PATCH: kindle — Phase 0 sample books for checking on a real Kindle.
//
//  Skipped unless KINDLE_PHASE0_OUT is set (pass TEST_RUNNER_KINDLE_PHASE0_OUT=/path to xcodebuild).
//  All text is public domain (《西游记》, 夏目漱石『吾輩は猫である』) or written here, and all images
//  are drawn by code. KINDLE_PHASE0_SAMPLE_CBZ optionally points at a locally downloaded chapter
//  that is converted for self-testing only; nothing from it is stored in the repository.
//

import CoreGraphics
import Foundation
import Testing
import UIKit
import UniformTypeIdentifiers
import ZIPFoundation
@testable import Aidoku

private let outputPath = ProcessInfo.processInfo.environment["KINDLE_PHASE0_OUT"]
private let sampleCBZ = ProcessInfo.processInfo.environment["KINDLE_PHASE0_SAMPLE_CBZ"]

@Suite(.serialized, .enabled(if: outputPath != nil, "set KINDLE_PHASE0_OUT to generate Phase 0 sample books"))
struct KindlePhase0SampleTests {
    private let device = KindleDevicePreset.colorsoftSignature
    private var outputDirectory: URL { URL(fileURLWithPath: outputPath ?? NSTemporaryDirectory()) }

    private func output(_ name: String) throws -> URL {
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        return outputDirectory.appendingPathComponent(name)
    }

    private func appendLog(_ name: String, _ lines: [String]) throws {
        let url = try output("\(name).log.txt")
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    // MARK: - Comics

    @Test("Comic samples (RTL and LTR)", arguments: [true, false])
    func comic(rightToLeft: Bool) throws {
        let options = KindleImageOptions.comic(device: device, rightToLeft: rightToLeft)
        var log: [String] = []
        var number = 0
        let next = rightToLeft ? "← 下一页在左边（向左翻）" : "下一页在右边（向右翻）→"

        func process(_ label: String, _ data: Data) throws -> [KindleProcessedImage] {
            let pages = try KindleImageProcessor.process(data: data, options: options)
            for page in pages {
                number += 1
                log.append("第\(number)页 \(label)：\(page.isColor ? "彩色" : "8-bit 灰度") \(page.width)×\(page.height) \(page.data.count / 1024)KB")
            }
            return pages
        }

        let cover = try #require(try KindleImageProcessor.process(
            data: Drawing.page(title: rightToLeft ? "漫画样书 RTL" : "漫画样书 LTR", lines: ["Phase 0 封面（彩色）", "Aidoku → Kindle"], color: true),
            options: options
        ).first)
        log.append("封面：\(cover.isColor ? "彩色" : "灰度")")

        var chapter1: [KindleProcessedImage] = []
        chapter1 += try process("灰度+宽白边", Drawing.page(
            title: "第 1 页", lines: ["灰度页，四周有很宽的白边", "白边应被自动裁掉、内容放大", next],
            color: false, margin: 220, format: .png
        ))
        chapter1 += try process("彩色", Drawing.page(
            title: "第 2 页", lines: ["彩色页，应保留彩色", next], color: true, format: .jpeg
        ))
        chapter1 += try process("灰度（RGB JPEG 源）", Drawing.page(
            title: "第 3 页", lines: ["灰度内容但存成 RGB JPEG", "应输出 8-bit 灰度", next], color: false, format: .jpeg
        ))
        let firstHalf = rightToLeft ? "右" : "左"
        let secondHalf = rightToLeft ? "左" : "右"
        chapter1 += try process("跨页（拆分）", Drawing.spread(
            leftLines: rightToLeft
                ? ["第 5 页", "跨页的左半", "应在第 4 页之后"]
                : ["第 4 页", "跨页的左半", "应先显示"],
            rightLines: rightToLeft
                ? ["第 4 页", "跨页的右半", "RTL 应先显示"]
                : ["第 5 页", "跨页的右半", "应在第 4 页之后"]
        ))
        log.append("跨页拆分顺序：先\(firstHalf)半，后\(secondHalf)半")

        var chapter2: [KindleProcessedImage] = []
        chapter2 += try process("灰度+小红章", Drawing.page(
            title: "第 6 页", lines: ["灰度页，角落有一个小红章", "整页应判为灰度", next],
            color: false, stamp: true, format: .jpeg
        ))
        chapter2 += try process("低分辨率 600×900", Drawing.page(
            title: "第 7 页", lines: ["原图只有 600×900", "应放大铺满屏幕", next],
            color: false, size: CGSize(width: 600, height: 900), format: .png
        ))
        chapter2 += try process("透明 PNG", Drawing.page(
            title: "第 8 页", lines: ["透明背景 PNG", "背景应为白色", "（最后一页）"],
            color: true, transparent: true, format: .png
        ))

        let name = rightToLeft ? "phase0-comic-rtl.epub" : "phase0-comic-ltr.epub"
        let title = rightToLeft ? "Aidoku 漫画样书 RTL 第1–2话" : "Aidoku 漫画样书 LTR 第1–2话"
        let book = FixedLayoutBook(
            metadata: EPUBMetadata(
                identifier: "urn:uuid:\(EPUBXML.uuidV5(name: name))",
                title: title,
                creators: ["Aidoku Phase 0"],
                language: rightToLeft ? "ja" : "zh-CN"
            ),
            rightToLeft: rightToLeft,
            device: device,
            cover: cover,
            chapters: [.init(title: "第1话 裁边与判色", pages: chapter1), .init(title: "第2话 杂项", pages: chapter2)]
        )
        let url = try output(name)
        try FixedLayoutEPUBBuilder.build(book, to: url)
        #expect(try KindleTestSupport.malformedEntries(url).isEmpty)
        try appendLog(name, log)
    }

    // MARK: - Novels

    @Test("N1 horizontal Chinese text")
    func n1() throws {
        let volume1 = NovelVolume(title: "第一卷 石猴出世", chapters: [
            chapter("第1章 灵根孕育源流出", raw: "第一章　灵根孕育源流出\n\n" + PublicDomainText.xiyouji),
            chapter("第2章 引号与混排", raw: PublicDomainText.punctuationSample),
            chapter("第3章 超长章节（应拆成多个文件）", raw: (1...160).map { "（第\($0)段）\(PublicDomainText.xiyouji)" }.joined(separator: "\n\n")),
            chapter("第4章 场景分隔", raw: "上一场景的最后一句。\n\n* * *\n\n下一场景的第一句。\n\n◇◇◇\n\n又一个场景。")
        ])
        let volume2 = NovelVolume(title: "第二卷 整卷单章", chapters: [
            chapter("第二卷 一卷全", raw: """
            第二卷 序

            这一章模拟「整卷一章」的书源：卷内的小节标题应各自从新页开始，并出现在目录的下一级。

            第二卷 第一章 美猴王

            \(PublicDomainText.xiyoujiShort)

            第二卷 幕间 花果山

            第七堂实验课刚刚开始。（这一行以「第」开头但不是标题。）

            第二卷 后记

            后记正文。
            """)
        ])
        let url = try output("phase0-novel-N1-horizontal.epub")
        let report = try ReflowableEPUBBuilder.build(novel(
            title: "N1 中文横排纯文字", volumes: [volume1, volume2], range: "第1–5章"
        ), to: url)
        #expect(try KindleTestSupport.malformedEntries(url).isEmpty)
        try appendLog(url.lastPathComponent, ["章节 \(report.chapterCount)，XHTML 文件 \(report.xhtmlFileCount)"])
    }

    @Test("N2 illustrated light novel", arguments: [NovelFullPageImageStyle.percent, .viewport])
    func n2(style: NovelFullPageImageStyle) throws {
        var images: [String: KindleProcessedImage] = [:]
        func add(_ key: String, _ data: Data, fullPage: Bool) throws {
            let options = KindleImageOptions.illustration(device: device, upscale: fullPage)
            let image = try #require(try KindleImageProcessor.process(data: data, options: options).first)
            images[key] = image
        }
        try add("gen://color-1", Drawing.page(title: "彩插 1", lines: ["彩色整页插图", "应独占一页、保留彩色"], color: true), fullPage: true)
        try add("gen://gray-1", Drawing.page(title: "黑白插图", lines: ["黑白整页插图", "应输出 8-bit 灰度"], color: false), fullPage: true)
        try add("gen://wide", Drawing.spread(leftLines: ["跨页彩插", "左半"], rightLines: ["跨页彩插", "右半（不拆分，按宽缩放）"]), fullPage: true)
        try add("gen://inline", Drawing.page(title: "小图", lines: ["正文内嵌小图"], color: true, size: CGSize(width: 520, height: 360)), fullPage: false)
        try add("gen://big-inline", Drawing.page(title: "大图", lines: ["正文里的大图", "按尺寸判为整页"], color: true, size: CGSize(width: 1100, height: 1500)), fullPage: false)
        try add("gen://color-2", Drawing.page(title: "彩插 2", lines: ["插图专章第一张"], color: true), fullPage: true)
        try add("gen://color-3", Drawing.page(title: "彩插 3", lines: ["插图专章第二张"], color: true), fullPage: true)

        let colorPages = NovelChapter(title: "彩页", blocks: NovelTextNormalizer.blocks(from: [
            .image(key: "gen://color-1", caption: "图注：彩插 1（来自 desc.txt）"),
            .image(key: "gen://gray-1", caption: nil),
            .image(key: "gen://wide", caption: "跨页彩插保持原样")
        ], chapterTitle: "彩页"))
        let text = NovelChapter(title: "第1章 正文嵌图", blocks: NovelTextNormalizer.blocks(from: [.text("""
        \(PublicDomainText.xiyoujiShort)

        ![小图](gen://inline)

        上面是一张正文内嵌的小图，应居中显示在文字之间。

        ![大图](gen://big-inline)

        上面是一张正文里的大图，按尺寸判为整页插图。

        ![缺失](https://example.invalid/missing.jpg)

        上面应显示「〔插图缺失〕」。
        """)], chapterTitle: "第1章 正文嵌图"))
        let gallery = NovelChapter(title: "第2章 插图", blocks: NovelTextNormalizer.blocks(from: [
            .image(key: "gen://color-2", caption: nil), .image(key: "gen://color-3", caption: nil)
        ], chapterTitle: "第2章 插图"))

        let name = "phase0-novel-N2-illustrated-\(style == .percent ? "a-percent" : "b-viewport").epub"
        let url = try output(name)
        var book = novel(
            title: "N2 轻小说图文 \(style == .percent ? "A（max-height:100%）" : "B（height:95vh）")",
            volumes: [.init(title: nil, chapters: [colorPages, text, gallery])], range: "彩页+第1–2章"
        )
        book.images = images
        book.cover = images["gen://color-1"]
        book.options.fullPageImageStyle = style
        let report = try ReflowableEPUBBuilder.build(book, to: url)
        #expect(report.missingImages == ["https://example.invalid/missing.jpg"])
        #expect(try KindleTestSupport.malformedEntries(url).isEmpty)
        try appendLog(name, ["插图 \(report.imageCount) 张，缺失 \(report.missingImages)"]
            + images.sorted { $0.key < $1.key }.map { "\($0.key)：\($0.value.isColor ? "彩色" : "灰度") \($0.value.width)×\($0.value.height)" })
    }

    @Test("N3 vertical writing")
    func n3() throws {
        let url = try output("phase0-novel-N3-vertical.epub")
        var book = novel(title: "N3 竖排测试", volumes: [.init(title: nil, chapters: [
            chapter("第1章 吾輩は猫である（日文）", raw: PublicDomainText.neko),
            chapter("第2章 西游记（中文）", raw: PublicDomainText.xiyoujiShort + "\n\n数字纵中横测试：第12回、3人、2024年、明治38年。")
        ])], range: "第1–2章")
        book.metadata.language = "ja"
        book.options.writingMode = .vertical
        try ReflowableEPUBBuilder.build(book, to: url)
        #expect(try KindleTestSupport.malformedEntries(url).isEmpty)
    }

    @Test("N4a large text-only book")
    func n4Text() throws {
        var chapters: [NovelChapter] = []
        var bytes = 0
        var number = 0
        while bytes < 8_000_000 {
            number += 1
            let body = PublicDomainText.xiyouji + "\n\n" + PublicDomainText.xiyouji
            bytes += body.utf8.count
            chapters.append(chapter("第\(number)章 测试章节", raw: body))
        }
        let url = try output("phase0-novel-N4a-large-text.epub")
        let report = try ReflowableEPUBBuilder.build(novel(
            title: "N4a 大体积纯文字", volumes: [.init(title: nil, chapters: chapters)], range: "第1–\(number)章"
        ), to: url)
        try appendLog(url.lastPathComponent, ["章节 \(report.chapterCount)，原始文字 \(bytes / 1024)KB，XHTML 文件 \(report.xhtmlFileCount)"])
    }

    @Test("N4b large illustrated book near the Gmail limit")
    func n4Illustrated() throws {
        // stay inside the 25 MB Gmail limit: (25,000,000 − 64 KiB) / 1.37 ≈ 18.2 MB of EPUB
        let budget = 17_500_000
        var images: [String: KindleProcessedImage] = [:]
        var blocks: [NovelBlock] = []
        var total = 0
        var index = 0
        while total < budget - 900_000 {
            index += 1
            let data = Drawing.noisyIllustration(seed: UInt64(index), label: "大图 \(index)")
            let image = try #require(try KindleImageProcessor.process(data: data, options: .illustration(device: device, upscale: true)).first)
            images["gen://noise-\(index)"] = image
            total += image.data.count
            blocks.append(.paragraph([.text("第\(index)张插图之前的一段文字。")]))
            blocks.append(.image(key: "gen://noise-\(index)", caption: "插图 \(index)", fullPage: true))
        }
        var book = novel(title: "N4b 大体积图文（约 17.5MB）", volumes: [.init(title: nil, chapters: [
            NovelChapter(title: "第1章 大量彩插", blocks: blocks)
        ])], range: "第1章")
        book.images = images
        let url = try output("phase0-novel-N4b-large-illustrated.epub")
        try ReflowableEPUBBuilder.build(book, to: url)
        let size = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int ?? 0
        #expect(size < 18_200_000)
        try appendLog(url.lastPathComponent, ["插图 \(index) 张，EPUB \(size) 字节，Base64 后约 \(Int(Double(size) * 1.37)) 字节"])
    }

    @Test("N5 Markdown and HTML")
    func n5() throws {
        let markdown = """
        # 一级标题（正文里降级显示）

        这是一段含有**粗体**、*斜体*和`代码`的文字。

        ## 列表

        - 无序项一
        - 无序项二

        1. 有序项一
        2. 有序项二

        > 这是一段引用。
        > 引用的第二行。

        ---

        | 角色 | 出处 |
        | --- | --- |
        | 孙悟空 | 西游记 |
        | 猪八戒 | 西游记 |

        最后一段普通文字。
        """
        let html = """
        <div id="content">&nbsp;&nbsp;&nbsp;&nbsp;这是 HTML 书源的第一段，用 &amp;nbsp; 缩进。<br/><br/>
        &nbsp;&nbsp;&nbsp;&nbsp;第二段，含有<b>粗体</b>和<i>斜体</i>。<br/><br/>
        &nbsp;&nbsp;&nbsp;&nbsp;第三段，含注音：<ruby>石猴<rt>shí hóu</rt></ruby>。<script>bad()</script><br/><br/>
        <p>&lt;尖括号&gt; 与 &amp; 符号应原样显示。</p></div>
        """
        let url = try output("phase0-novel-N5-markdown-html.epub")
        try ReflowableEPUBBuilder.build(novel(title: "N5 Markdown 与 HTML", volumes: [.init(title: nil, chapters: [
            chapter("第1章 Markdown", raw: markdown),
            chapter("第2章 HTML", raw: html)
        ])], range: "第1–2章"), to: url)
        #expect(try KindleTestSupport.malformedEntries(url).isEmpty)
    }

    // MARK: - Local self-test from a downloaded chapter (not stored in git)

    @Test("Self-test from a local downloaded chapter", .enabled(if: sampleCBZ != nil))
    func localSample() throws {
        let cbz = URL(fileURLWithPath: try #require(sampleCBZ))
        let archive = try Archive(url: cbz, accessMode: .read)
        let info = ComicInfo.load(from: archive)
        var pages: [NovelRawPage] = []
        for entry in archive.sorted(by: { $0.path.localizedStandardCompare($1.path) == .orderedAscending }) {
            let ext = (entry.path as NSString).pathExtension.lowercased()
            guard ["txt", "md"].contains(ext), !entry.path.hasSuffix("desc.txt") else { continue }
            var data = Data()
            _ = try archive.extract(entry) { data.append($0) }
            pages.append(.text(String(bytes: data, encoding: .utf8) ?? ""))
        }
        let chapterTitle = info?.title ?? "正文"
        let blocks = NovelTextNormalizer.blocks(from: pages, chapterTitle: chapterTitle)
        let series = info?.series ?? cbz.deletingPathExtension().lastPathComponent
        var book = novel(
            title: "\(series) \(chapterTitle)",
            volumes: [.init(title: nil, chapters: [NovelChapter(title: chapterTitle, blocks: blocks)])],
            range: chapterTitle
        )
        book.metadata.creators = info?.writer.map { [$0] } ?? []
        book.metadata.language = EPUBXML.languageTag(info?.languageIso)
        book.info?.description = info?.summary
        book.info?.sourceURL = info?.web
        let url = try output("local-selftest-\(cbz.deletingPathExtension().lastPathComponent).epub")
        let report = try ReflowableEPUBBuilder.build(book, to: url)
        #expect(try KindleTestSupport.malformedEntries(url).isEmpty)
        let sections = blocks.filter { if case .heading(1, _) = $0 { true } else { false } }.map(\.plainText)
        try appendLog(url.lastPathComponent, [
            "格式：\(pages.map { NovelTextNormalizer.detectFormat($0.text) })",
            "段落 \(blocks.count)，小节 \(sections.count)，XHTML 文件 \(report.xhtmlFileCount)"
        ] + sections.map { "  小节：\($0)" })
    }

    // MARK: - Helpers

    private func chapter(_ title: String, raw: String) -> NovelChapter {
        NovelChapter(title: title, blocks: NovelTextNormalizer.blocks(from: [.text(raw)], chapterTitle: title))
    }

    private func novel(title: String, volumes: [NovelVolume], range: String) -> ReflowableBook {
        var options = ReflowableEPUBOptions()
        options.device = device
        return ReflowableBook(
            metadata: EPUBMetadata(
                identifier: "urn:uuid:\(EPUBXML.uuidV5(name: "phase0|\(title)"))",
                title: title,
                creators: ["Aidoku Phase 0"],
                language: "zh-CN",
                publisher: "Aidoku"
            ),
            volumes: volumes,
            cover: nil,
            info: NovelBookInfo(description: "Phase 0 样书：用于在 Kindle 实机上检查排版。", sourceName: "Aidoku 测试", rangeText: range),
            options: options
        )
    }
}

private extension NovelRawPage {
    var text: String {
        if case let .text(text) = self { return text }
        return ""
    }
}

// MARK: - Drawing

private enum Drawing {
    enum Format { case png, jpeg }

    /// A page with a big title and a few lines of explanation, drawn with UIKit.
    static func page(
        title: String,
        lines: [String],
        color: Bool,
        margin: CGFloat = 0,
        size: CGSize = CGSize(width: 1000, height: 1440),
        stamp: Bool = false,
        transparent: Bool = false,
        format: Format = .png
    ) -> Data {
        let rendererFormat = UIGraphicsImageRendererFormat()
        rendererFormat.scale = 1
        rendererFormat.opaque = !transparent
        let image = UIGraphicsImageRenderer(size: size, format: rendererFormat).image { context in
            let full = CGRect(origin: .zero, size: size)
            if !transparent {
                UIColor.white.setFill()
                context.fill(full)
            }
            let content = full.insetBy(dx: margin, dy: margin)
            let panel = content.insetBy(dx: size.width * 0.04, dy: size.width * 0.04)
            if color {
                let colors = [UIColor(red: 0.98, green: 0.85, blue: 0.4, alpha: 1), UIColor(red: 0.45, green: 0.75, blue: 0.95, alpha: 1)]
                colors[0].setFill()
                UIBezierPath(rect: CGRect(x: panel.minX, y: panel.minY, width: panel.width, height: panel.height / 2)).fill()
                colors[1].setFill()
                UIBezierPath(rect: CGRect(x: panel.minX, y: panel.midY, width: panel.width, height: panel.height / 2)).fill()
                UIColor(red: 0.9, green: 0.2, blue: 0.3, alpha: 1).setFill()
                let radius = panel.width * 0.2
                UIBezierPath(ovalIn: CGRect(x: panel.midX - radius, y: panel.midY - radius, width: radius * 2, height: radius * 2)).fill()
            } else {
                UIColor(white: 0.82, alpha: 1).setFill()
                UIBezierPath(rect: panel.insetBy(dx: panel.width * 0.05, dy: panel.height * 0.35)).fill()
                // screentone-like dots
                UIColor(white: 0.35, alpha: 1).setFill()
                var y = panel.maxY - panel.height * 0.3
                while y < panel.maxY - 20 {
                    var x = panel.minX + 20
                    while x < panel.maxX - 20 {
                        UIBezierPath(ovalIn: CGRect(x: x, y: y, width: 6, height: 6)).fill()
                        x += 14
                    }
                    y += 14
                }
            }
            UIColor.black.setStroke()
            let border = UIBezierPath(rect: panel)
            border.lineWidth = max(3, size.width * 0.006)
            border.stroke()
            if stamp {
                UIColor.red.setFill()
                UIBezierPath(ovalIn: CGRect(x: panel.maxX - 70, y: panel.minY + 20, width: 40, height: 40)).fill()
            }
            let style = NSMutableParagraphStyle()
            style.alignment = .center
            var top = panel.minY + panel.height * 0.08
            for (index, line) in ([title] + lines).enumerated() {
                let font = UIFont.boldSystemFont(ofSize: size.width * (index == 0 ? 0.09 : 0.045))
                let text = NSAttributedString(string: line, attributes: [.font: font, .foregroundColor: UIColor.black, .paragraphStyle: style])
                let height = text.boundingRect(with: CGSize(width: panel.width - 40, height: .greatestFiniteMagnitude),
                                               options: [.usesLineFragmentOrigin], context: nil).height
                text.draw(with: CGRect(x: panel.minX + 20, y: top, width: panel.width - 40, height: ceil(height)),
                          options: [.usesLineFragmentOrigin], context: nil)
                top += ceil(height) + size.width * 0.02
            }
        }
        let cgImage = image.cgImage!
        return KindleTestSupport.encode(cgImage, type: format == .png ? .png : .jpeg, quality: 0.92)
    }

    /// A colour double-page spread with labelled halves.
    static func spread(leftLines: [String], rightLines: [String]) -> Data {
        let half = page(title: leftLines[0], lines: Array(leftLines.dropFirst()), color: true, format: .png)
        let other = page(title: rightLines[0], lines: Array(rightLines.dropFirst()), color: true, format: .png)
        let left = UIImage(data: half)!, right = UIImage(data: other)!
        let size = CGSize(width: left.size.width * 2, height: left.size.height)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            left.draw(in: CGRect(x: 0, y: 0, width: size.width / 2, height: size.height))
            right.draw(in: CGRect(x: size.width / 2, y: 0, width: size.width / 2, height: size.height))
        }
        return KindleTestSupport.encode(image.cgImage!, type: .jpeg, quality: 0.92)
    }

    /// A colourful, noisy image that compresses like a real illustration.
    static func noisyIllustration(seed: UInt64, label: String) -> Data {
        let width = 1264, height = 1680
        var state = seed &* 6364136223846793005 &+ 1442695040888963407
        func random() -> UInt8 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return UInt8(truncatingIfNeeded: state >> 33)
        }
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let offset = (y * width + x) * 4
                let noise = Int(random() % 48) - 24
                pixels[offset] = UInt8(clamping: (x * 255 / width) + noise)
                pixels[offset + 1] = UInt8(clamping: (y * 255 / height) + noise)
                pixels[offset + 2] = UInt8(clamping: Int((seed * 37) % 255) + noise)
            }
        }
        let image: CGImage = pixels.withUnsafeMutableBytes { buffer in
            let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            )!
            UIGraphicsPushContext(context)
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: 1, y: -1)
            NSAttributedString(string: label, attributes: [.font: UIFont.boldSystemFont(ofSize: 120), .foregroundColor: UIColor.white])
                .draw(at: CGPoint(x: 80, y: 120))
            UIGraphicsPopContext()
            return context.makeImage()!
        }
        return KindleTestSupport.encode(image, type: .png)
    }
}

// MARK: - Public domain text

private enum PublicDomainText {
    /// 《西游记》第一回开头（明·吴承恩，公有领域）
    static let xiyouji = """
    诗曰：混沌未分天地乱，茫茫渺渺无人见。自从盘古破鸿蒙，开辟从兹清浊辨。覆载群生仰至仁，发明万物皆成善。欲知造化会元功，须看西游释厄传。

    盖闻天地之数，有十二万九千六百岁为一元。将一元分为十二会，乃子、丑、寅、卯、辰、巳、午、未、申、酉、戌、亥之十二支也。每会该一万八百岁。且就一日而论：子时得阳气，而丑则鸡鸣；寅不通光，而卯则日出；辰时食后，而巳则挨排；日午天中，而未则西蹉；申时晡而日落酉；戌黄昏而人定亥。

    譬于大数，若到戌会之终，则天地昏蒙而万物否矣。再去五千四百岁，交亥会之初，则当黑暗，而两间人物俱无矣，故曰混沌。又五千四百岁，亥会将终，贞下起元，近子之会，而复逐渐开明。邵康节曰：“冬至子之半，天心无改移。一阳初动处，万物未生时。”到此，天始有根。

    感盘古开辟，三皇治世，五帝定伦，世界之间，遂分为四大部洲：曰东胜神洲，曰西牛贺洲，曰南赡部洲，曰北俱芦洲。这部书单表东胜神洲。海外有一国土，名曰傲来国。国近大海，海中有一座山，唤为花果山。此山乃十洲之祖脉，三岛之来龙，自开清浊而立，鸿蒙判后而成。

    那座山正当顶上，有一块仙石。其石有三丈六尺五寸高，有二丈四尺围圆。三丈六尺五寸高，按周天三百六十五度；二丈四尺围圆，按政历二十四气。上有九窍八孔，按九宫八卦。\
    四面更无树木遮阴，左右倒有芝兰相衬。盖自开辟以来，每受天真地秀，日精月华，感之既久，遂有灵通之意。内育仙胞，一日迸裂，产一石卵，似圆球样大。因见风，化作一个石猴，五官俱备，四肢皆全。
    """

    static let xiyoujiShort = """
    那猴在山中，却会行走跳跃，食草木，饮涧泉，采山花，觅树果；与狼虫为伴，虎豹为群，獐鹿为友，猕猿为亲；夜宿石崖之下，朝游峰洞之中。真是“山中无甲子，寒尽不知年。”
    """

    /// 夏目漱石『吾輩は猫である』冒頭（公有領域）
    static let neko = """
    吾輩は猫である。名前はまだ無い。

    どこで生れたかとんと見当がつかぬ。何でも薄暗いじめじめした所でニャーニャー泣いていた事だけは記憶している。吾輩はここで始めて人間というものを見た。しかもあとで聞くとそれは書生という人間中で一番獰悪な種族であったそうだ。

    （縦中横の確認：明治38年、第1章、12月。）
    """

    /// Written for this test.
    static let punctuationSample = """
    “双引号里的话”，‘单引号’，「直角引号」和『双直角引号』都应正常显示。

    省略号……破折号——间隔号·书名号《西游记》〈第一回〉。

    中英数字混排：Kindle Colorsoft Signature Edition 的屏幕是 1264×1680，彩色层约 150 ppi；iPhone 16 Pro 与 iPad 也能用 Aidoku。

    行首有全角空格缩进的段落不应出现双重缩进。

    孙悟空说：“俺老孙去也！”八戒道：“哥哥，等等我……”
    """
}
