//
//  NovelTextNormalizerTests.swift
//  AidokuTests
//
//  LOCAL PATCH: kindle — text format detection and normalisation of novel chapters.
//

import Foundation
import Testing
@testable import Aidoku

@Suite struct NovelTextNormalizerTests {
    private func paragraphs(_ blocks: [NovelBlock]) -> [String] {
        blocks.compactMap { if case let .paragraph(inlines) = $0 { inlines.plainText } else { nil } }
    }

    // MARK: Detection

    @Test("Format detection", arguments: [
        ("第一行。\n\n第二行。", NovelTextFormat.plain),
        ("#1\n今天天气很好。", .plain),
        ("* * *\n今天天气很好。\n* * *", .plain),
        ("他说：“1. 不要去。”", .plain),
        ("# 标题\n\n正文\n\n## 小节\n\n正文", .markdown),
        ("这是**重点**内容。", .markdown),
        ("![插图](https://example.com/a.jpg)", .markdown),
        ("<p>第一段</p><p>第二段</p>", .html),
        ("　　第一段<br/><br/>　　第二段<br/>", .html),
        ("<div>正文</div>", .html)
    ])
    func detection(text: String, expected: NovelTextFormat) {
        #expect(NovelTextNormalizer.detectFormat(text) == expected)
    }

    // MARK: Plain text

    @Test("Each line is a paragraph and indentation is removed")
    func linesAreParagraphs() {
        let text = "\u{FEFF}　　第一段。\r\n    第二段。\r\n\r\n\u{00A0}\u{00A0}第三段。\n\n\n\t第四段\u{200B}。"
        let blocks = NovelTextNormalizer.blocks(fromText: text)
        #expect(paragraphs(blocks) == ["第一段。", "第二段。", "第三段。", "第四段。"])
    }

    @Test("Scene breaks", arguments: ["***", "* * *", "---", "◇◇◇", "☆　☆　☆", "＊＊＊"])
    func sceneBreak(line: String) {
        #expect(NovelTextNormalizer.isSceneBreak(line))
        #expect(NovelTextNormalizer.blocks(fromText: "前文。\n\(line)\n后文。")[1] == .sceneBreak)
    }

    @Test("Not scene breaks", arguments: ["……", "——", "**", "* 一项", "。。。"])
    func notSceneBreak(line: String) {
        #expect(!NovelTextNormalizer.isSceneBreak(line))
    }

    @Test("Section headings", arguments: [
        "第一卷 序", "第一卷 ～第一战～出发前夜", "第3章：出发", "第十二话", "后记", "插图",
        "番外 夏日祭", "Chapter 12 The Road", "第一卷 幕间 不，其实是个好天气"
    ])
    func heading(line: String) {
        #expect(NovelTextNormalizer.isSectionHeading(line))
    }

    @Test("Not section headings", arguments: [
        "第七堂实验课刚刚开始。", "第三节课结束后我走出教室", "第二天早上", "「第一章是什么？」", "第一次见面，",
        "序言写得很长很长很长很长很长很长很长很长很长很长很长很长很长很长很长很长很长很长很长很长很长"
    ])
    func notHeading(line: String) {
        #expect(!NovelTextNormalizer.isSectionHeading(line))
    }

    @Test("Headings inside a whole-volume chapter become sections")
    func sections() {
        let text = "第一卷 序\n\n开头。\n\n第一卷 第一章 出发\n\n正文。\n\n第一卷 后记\n\n感谢。"
        let blocks = NovelTextNormalizer.blocks(fromText: text)
        let headings = blocks.filter { if case .heading(1, _) = $0 { true } else { false } }
        #expect(headings.count == 3)
    }

    @Test("Runs of heading-like lines are a list, not sections")
    func headingFlood() {
        let text = (1...10).map { "第\($0)章" }.joined(separator: "\n") + "\n正文。"
        let blocks = NovelTextNormalizer.blocks(fromText: text)
        #expect(!blocks.contains { if case .heading = $0 { true } else { false } })
    }

    @Test("Short chapters keep many isolated sections, and pairs survive")
    func denseSections() {
        let text = "第二卷 序\n正文。\n第二卷 第一章\n正文。\n第二卷 插图\n第二卷 小剧场\n正文。\n目录\n第1章\n第2章\n第3章\n正文。\n第二卷 后记\n正文。"
        let headings = NovelTextNormalizer.blocks(fromText: text).compactMap { block -> String? in
            if case let .heading(1, inlines) = block { return inlines.plainText }
            return nil
        }
        #expect(headings == ["第二卷 序", "第二卷 第一章", "第二卷 插图", "第二卷 小剧场", "第二卷 后记"])
    }

    // MARK: Title

    @Test("A first line repeating the chapter title is dropped", arguments: [
        ("第12章 风起", "第12章 风起"),
        ("第12章 风起", "第十二章　风起"),
        ("风起", "第12章：风起"),
        ("Chapter 3", "chapter 3")
    ])
    func dedupe(title: String, firstLine: String) {
        let blocks = NovelTextNormalizer.blocks(from: [.text("\(firstLine)\n正文。")], chapterTitle: title)
        #expect(paragraphs(blocks) == ["正文。"])
        #expect(blocks.count == 1)
    }

    @Test("A different first line is kept")
    func keepsFirstLine() {
        let blocks = NovelTextNormalizer.blocks(from: [.text("第一卷 序\n正文。")], chapterTitle: "第一卷 一卷全")
        #expect(blocks.count == 2)
    }

    @Test("Image pages become full-page illustrations with captions")
    func imagePages() {
        let blocks = NovelTextNormalizer.blocks(
            from: [.text("正文。"), .image(key: "002.jpg", caption: " 彩页 ")], chapterTitle: nil
        )
        #expect(blocks.last == .image(key: "002.jpg", caption: "彩页", fullPage: true))
    }

    // MARK: Markdown

    @Test("Markdown structure")
    func markdown() {
        let text = """
        # 第一章

        这是**重点**和*强调*。

        > 引用的一句话

        - 甲
        - 乙

        ---

        | 名字 | 年龄 |
        | --- | --- |
        | 小明 | 12 |

        ![插图](images/a.png)
        """
        let blocks = NovelTextNormalizer.blocks(fromText: text)
        #expect(blocks.contains(.heading(level: 1, [.text("第一章")])))
        #expect(blocks.contains(.paragraph([.text("这是"), .strong([.text("重点")]), .text("和"), .emphasis([.text("强调")]), .text("。")])))
        #expect(blocks.contains(.quote([[.text("引用的一句话")]])))
        #expect(blocks.contains(.list(ordered: false, items: [[.text("甲")], [.text("乙")]])))
        #expect(blocks.contains(.sceneBreak))
        #expect(blocks.contains(.table([
            [.init(isHeader: true, content: [.text("名字")]), .init(isHeader: true, content: [.text("年龄")])],
            [.init(isHeader: false, content: [.text("小明")]), .init(isHeader: false, content: [.text("12")])]
        ])))
        #expect(blocks.contains(.image(key: "images/a.png", caption: nil, fullPage: nil)))
    }

    @Test("Markdown table cells keep inline formatting and escaped pipes")
    func markdownTableCells() {
        let text = "前文\n\n| A | B |\n|:---|---:|\n| **粗** | a\\|b |\n\n后文"
        let blocks = NovelTextNormalizer.blocks(fromText: text)
        #expect(blocks.count == 3)
        #expect(blocks[1] == .table([
            [.init(isHeader: true, content: [.text("A")]), .init(isHeader: true, content: [.text("B")])],
            [.init(isHeader: false, content: [.strong([.text("粗")])]), .init(isHeader: false, content: [.text("a|b")])]
        ]))
        #expect(NovelTextNormalizer.isTableDelimiter("| --- | :---: |"))
        #expect(!NovelTextNormalizer.isTableDelimiter("---"))
    }

    @Test("Markdown with one paragraph per line keeps paragraphs apart")
    func markdownSingleNewlines() {
        let text = "**第一章**\n　　第一段。\n　　第二段。\n    第三段。\n第四段。\n第五段。"
        let blocks = NovelTextNormalizer.blocks(fromText: text)
        #expect(paragraphs(blocks) == ["第一章", "第一段。", "第二段。", "第三段。", "第四段。", "第五段。"])
    }

    // MARK: HTML

    @Test("HTML paragraphs, line breaks and indentation")
    func html() {
        let text = "<div id=\"content\">&nbsp;&nbsp;&nbsp;&nbsp;第一段，\n很长。<br/><br/>　　第二段<br>\n<br>　　第三段</div><p>第<em>四</em>段</p>"
        let blocks = NovelTextNormalizer.blocks(fromText: text)
        #expect(paragraphs(blocks) == ["第一段，很长。", "第二段", "第三段", "第四段"])
    }

    @Test("HTML: inline formatting directly inside a div keeps its element")
    func htmlInlineInDiv() {
        let text = "<div>含有<b>粗体</b>和<i>斜体</i>，注音<ruby>石猴<rt>shí hóu</rt></ruby>。<br/><br/>第二段<sup>1</sup></div>"
        let blocks = NovelTextNormalizer.blocks(fromText: text)
        #expect(blocks == [
            .paragraph([
                .text("含有"), .strong([.text("粗体")]), .text("和"), .emphasis([.text("斜体")]), .text("，注音"),
                .ruby(base: "石猴", annotation: "shí hóu"), .text("。")
            ]),
            .paragraph([.text("第二段"), .superscript([.text("1")])])
        ])
    }

    @Test("HTML: scripts dropped, images and ruby kept")
    func htmlElements() {
        let text = "<p>前<script>alert(1)</script>文</p><p><img data-src=\"https://e.com/x.jpg\" src=\"\"/></p><p><ruby>漢字<rt>かんじ</rt></ruby>です</p><hr/>"
        let blocks = NovelTextNormalizer.blocks(fromText: text)
        #expect(blocks[0] == .paragraph([.text("前文")]))
        #expect(blocks[1] == .image(key: "https://e.com/x.jpg", caption: nil, fullPage: nil))
        #expect(blocks[2] == .paragraph([.ruby(base: "漢字", annotation: "かんじ"), .text("です")]))
        #expect(blocks[3] == .sceneBreak)
    }

    // MARK: Punctuation

    @Test("Punctuation fixes", arguments: [
        ("你好,世界!", "你好，世界！"),
        ("他说:好的?", "他说：好的？"),
        ("然后...就没了", "然后……就没了"),
        ("这样--那样", "这样——那样"),
        ("(注释)", "（注释）"),
        ("访问 https://a.com:8080/x?y=1 吧", "访问 https://a.com:8080/x?y=1 吧"),
        ("圆周率是3.14", "圆周率是3.14"),
        ("Mr. Smith, hello!", "Mr. Smith, hello!"),
        ("「你好」「再见」", "「你好」「再见」")
    ])
    func punctuation(input: String, expected: String) {
        #expect(NovelTextNormalizer.fixPunctuation(input) == expected)
    }

    @Test("Punctuation fixing is off by default")
    func punctuationOff() {
        #expect(paragraphs(NovelTextNormalizer.blocks(from: [.text("你好,世界")], chapterTitle: nil)) == ["你好,世界"])
        var options = NovelNormalizeOptions()
        options.punctuationFix = true
        #expect(paragraphs(NovelTextNormalizer.blocks(from: [.text("你好,世界")], chapterTitle: nil, options: options)) == ["你好，世界"])
    }
}
