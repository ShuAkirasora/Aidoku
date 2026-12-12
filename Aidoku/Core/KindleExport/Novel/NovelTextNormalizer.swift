//
//  NovelTextNormalizer.swift
//  Aidoku
//
//  LOCAL PATCH: kindle — turns downloaded text pages (plain text, Markdown or HTML) into
//  `NovelBlock`s: one paragraph per line, indentation removed (CSS indents instead), scene
//  breaks, in-chapter section headings, duplicate chapter titles dropped, optional
//  conservative Chinese punctuation fixes.
//

import Foundation
import MarkdownUI
import SwiftSoup

enum NovelTextFormat: Sendable, Hashable {
    case plain
    case markdown
    case html
}

struct NovelNormalizeOptions: Sendable, Hashable {
    /// Drop the first block when it repeats the chapter title.
    var dedupeTitle = true
    /// Recognise short lines such as 「第一卷 序」 or 「后记」 as section headings in plain text.
    var detectSections = true
    /// Convert half-width , ; : ? ! ( ) between Chinese characters, `...` and `--`.
    var punctuationFix = false
}

enum NovelTextNormalizer {
    // MARK: Pages

    static func blocks(
        from pages: [NovelRawPage],
        chapterTitle: String?,
        options: NovelNormalizeOptions = .init()
    ) -> [NovelBlock] {
        var blocks: [NovelBlock] = []
        for page in pages {
            switch page {
                case let .text(text):
                    blocks += self.blocks(fromText: text, options: options)
                case let .image(key, caption):
                    let caption = caption.map(cleanText).flatMap { $0.isEmpty ? nil : $0 }
                    blocks.append(.image(key: key, caption: caption, fullPage: true))
            }
        }
        if options.dedupeTitle, let chapterTitle {
            blocks = dropDuplicateTitle(blocks, chapterTitle: chapterTitle)
        }
        if options.punctuationFix {
            blocks = blocks.map(fixPunctuation)
        }
        return blocks
    }

    static func blocks(fromText text: String, options: NovelNormalizeOptions = .init()) -> [NovelBlock] {
        let text = preclean(text)
        switch detectFormat(text) {
            case .plain: return plainTextBlocks(text, detectSections: options.detectSections)
            case .markdown: return markdownBlocks(text)
            case .html: return htmlBlocks(text)
        }
    }

    // MARK: Format detection

    private static let htmlBlockTag = KindleRegex.make(
        "<(p|div|br|h[1-6]|section|article|img|blockquote|ul|ol|li|table|hr)(\\s[^<>]*)?/?>",
        options: [.caseInsensitive]
    )
    private static let htmlAnyTag = KindleRegex.make(
        "</?(p|div|br|span|b|i|em|strong|ruby|rt|a|img|font|u|s|sup|sub|h[1-6])(\\s[^<>]*)?/?>",
        options: [.caseInsensitive]
    )
    private static let markdownLineSyntax = KindleRegex.make(
        "^(#{1,6} \\S|> |```|~~~|[-*+] \\S|\\d{1,3}\\. \\S|\\|.*\\|\\s*$)",
        options: [.anchorsMatchLines]
    )
    private static let markdownInlineSyntax = KindleRegex.make(
        "!\\[[^\\]]*\\]\\([^)\\s]+\\)|\\[[^\\]]+\\]\\([^)\\s]+\\)|\\*\\*[^*\\n]+\\*\\*|__[^_\\n]+__",
        options: []
    )

    static func detectFormat(_ text: String) -> NovelTextFormat {
        let range = NSRange(text.startIndex..., in: text)
        let blockTags = htmlBlockTag.numberOfMatches(in: text, range: range)
        if blockTags >= 2 || (blockTags >= 1 && text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<")) {
            return .html
        }
        if htmlAnyTag.numberOfMatches(in: text, range: range) >= 4 {
            return .html
        }
        // a lone 「#1」 or 「* * *」 is not enough: need two syntax lines, or inline syntax
        let lineSyntax = markdownLineSyntax.matches(in: text, range: range).filter { match in
            guard let r = Range(match.range, in: text) else { return false }
            let line = text[r]
            // a scene-break such as "* * *" is not a list
            return !(line.hasPrefix("* ") && line.allSatisfy { $0 == "*" || $0 == " " })
        }
        if lineSyntax.count >= 2 || markdownInlineSyntax.numberOfMatches(in: text, range: range) >= 1 {
            return .markdown
        }
        return .plain
    }

    // MARK: Cleaning

    /// Characters stripped at paragraph edges: ASCII and Unicode spaces including the ideographic space
    /// (U+3000) and no-break space that sources use for indentation.
    static let edgeWhitespace: CharacterSet = {
        var set = CharacterSet.whitespacesAndNewlines
        set.insert(charactersIn: "\u{3000}\u{00A0}\u{200B}\u{FEFF}")
        return set
    }()

    /// Normalises line endings and removes byte-order marks and zero-width characters.
    static func preclean(_ text: String) -> String {
        var text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        for invisible in ["\u{FEFF}", "\u{200B}", "\u{200C}", "\u{200D}", "\u{2060}"] where text.contains(invisible) {
            text = text.replacingOccurrences(of: invisible, with: "")
        }
        return EPUBXML.sanitize(text)
    }

    static func cleanText(_ text: String) -> String {
        preclean(text).trimmingCharacters(in: edgeWhitespace)
    }

    // MARK: Plain text

    static func plainTextBlocks(_ text: String, detectSections: Bool = true) -> [NovelBlock] {
        let lines = text.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: edgeWhitespace) }
            .filter { !$0.isEmpty }
        guard !lines.isEmpty else { return [] }

        var headingIndexes = Set<Int>()
        if detectSections {
            for (index, line) in lines.enumerated() where isSectionHeading(line) {
                headingIndexes.insert(index)
            }
            // three or more heading-like lines in a row are a list (e.g. a contents page inside the text),
            // not sections; isolated headings and pairs such as 「插图」「小剧场」 stay
            var run: [Int] = []
            for index in headingIndexes.sorted() + [Int.max] {
                if let last = run.last, index == last + 1 {
                    run.append(index)
                    continue
                }
                if run.count >= 3 {
                    headingIndexes.subtract(run)
                }
                run = [index]
            }
        }

        return lines.enumerated().map { index, line in
            if isSceneBreak(line) {
                return .sceneBreak
            }
            if headingIndexes.contains(index) {
                return .heading(level: 1, [.text(line)])
            }
            return .paragraph([.text(line)])
        }
    }

    private static let sceneBreakCharacters = Set("*＊-=＝~～·・◇◆□■○●☆★※#＃_◎♢♦❖✻✽ 　")

    /// A line made only of decoration symbols, e.g. `***`, `* * *`, `---`, `◇◇◇`.
    static func isSceneBreak(_ line: String) -> Bool {
        let symbols = line.filter { $0 != " " && $0 != "\u{3000}" }
        return symbols.count >= 3 && line.count <= 40 && line.allSatisfy { sceneBreakCharacters.contains($0) }
    }

    private static let numberedHeading = KindleRegex.make(
        "^第[0-9０-９零〇一二两三四五六七八九十百千万]+[卷部篇章节節回话話幕集](?:$|[\\s\u{3000}:：·・\\-—～~、.．])"
    )
    private static let namedHeading = KindleRegex.make(
        "^(?:序章|序幕|序言|序|楔子|引子|尾声|尾聲|终章|終章|后记|後記|番外|插图|插圖|插画|插畫|间章|間章|幕间|幕間|"
            + "prologue|epilogue|afterword|interlude)(?:$|[\\s\u{3000}:：·・\\-—～~])",
        options: [.caseInsensitive]
    )
    private static let englishHeading = KindleRegex.make(
        "^chapter\\s+([0-9]+|[ivxlc]+)\\b",
        options: [.caseInsensitive]
    )
    private static let sentenceEnders = Set("。，、；;,")

    /// Whether a short plain-text line is a section heading inside a chapter.
    static func isSectionHeading(_ line: String) -> Bool {
        guard line.count <= 60, let last = line.last, !sentenceEnders.contains(last) else { return false }
        guard !line.hasPrefix("「"), !line.hasPrefix("『"), !line.hasPrefix("“") else { return false }
        let range = NSRange(line.startIndex..., in: line)
        return numberedHeading.firstMatch(in: line, range: range) != nil
            || (line.count <= 40 && namedHeading.firstMatch(in: line, range: range) != nil)
            || englishHeading.firstMatch(in: line, range: range) != nil
    }

    // MARK: Duplicate title

    private static let titlePrefix = KindleRegex.make(
        "^第[0-9０-９零〇一二两三四五六七八九十百千万]+[卷部篇章节節回话話幕集]"
    )

    /// Text reduced to letters and digits, for comparing titles.
    static func comparableTitle(_ text: String) -> String {
        String(text.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init)).lowercased()
    }

    static func titleWithoutNumber(_ comparable: String) -> String {
        let range = NSRange(comparable.startIndex..., in: comparable)
        return titlePrefix.stringByReplacingMatches(in: comparable, range: range, withTemplate: "")
    }

    static func dropDuplicateTitle(_ blocks: [NovelBlock], chapterTitle: String) -> [NovelBlock] {
        guard let first = blocks.first else { return blocks }
        switch first {
            case .paragraph, .heading: break
            default: return blocks
        }
        let line = first.plainText
        guard line.count <= 80 else { return blocks }
        let a = comparableTitle(line)
        let b = comparableTitle(chapterTitle)
        guard !a.isEmpty, !b.isEmpty else { return blocks }
        let strippedA = titleWithoutNumber(a)
        let strippedB = titleWithoutNumber(b)
        if a == b || (!strippedA.isEmpty && strippedA == strippedB) {
            return Array(blocks.dropFirst())
        }
        return blocks
    }

    // MARK: Markdown

    static func markdownBlocks(_ text: String) -> [NovelBlock] {
        var lines = text.components(separatedBy: "\n")
        var inFence = false
        for (index, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: edgeWhitespace)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                inFence.toggle()
                lines[index] = trimmed
                continue
            }
            // indentation is presentation, not an indented code block
            if !inFence {
                lines[index] = trimmed
            }
        }
        // sources that put one paragraph per line without blank lines would otherwise collapse into one paragraph
        let nonEmpty = lines.filter { !$0.isEmpty }.count
        let blank = lines.count - nonEmpty
        let promote = nonEmpty > 4 && blank * 4 < nonEmpty

        // MarkdownUI's HTML renderer drops <td>/<th> from GFM tables, so tables are parsed here and
        // everything between them goes through cmark
        var blocks: [NovelBlock] = []
        var pending: [String] = []
        func flushPending() {
            guard pending.contains(where: { !$0.isEmpty }) else { pending = []; return }
            let markdown = promote ? promoteLineBreaks(pending) : pending.joined(separator: "\n")
            blocks += htmlBlocks(MarkdownContent(markdown).renderHTML())
            pending = []
        }
        var index = 0
        inFence = false
        while index < lines.count {
            let line = lines[index]
            if line.hasPrefix("```") || line.hasPrefix("~~~") {
                inFence.toggle()
            }
            if !inFence, index + 1 < lines.count, line.contains("|"), isTableDelimiter(lines[index + 1]) {
                var rows = [line]
                index += 2
                while index < lines.count, lines[index].contains("|"), !lines[index].isEmpty {
                    rows.append(lines[index])
                    index += 1
                }
                flushPending()
                let table = rows.enumerated().map { rowIndex, row in
                    tableCells(row).map { NovelTableCell(isHeader: rowIndex == 0, content: markdownInlines($0)) }
                }
                blocks.append(.table(table))
                continue
            }
            pending.append(line)
            index += 1
        }
        flushPending()
        return blocks
    }

    private static let tableDelimiter = KindleRegex.make(
        "^\\|?\\s*:?-{3,}:?\\s*(\\|\\s*:?-{3,}:?\\s*)*\\|?$"
    )

    static func isTableDelimiter(_ line: String) -> Bool {
        line.contains("|") && line.contains("-") && tableDelimiter.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil
    }

    static func tableCells(_ row: String) -> [String] {
        var row = row.trimmingCharacters(in: .whitespaces)
        if row.hasPrefix("|") { row.removeFirst() }
        if row.hasSuffix("|") && !row.hasSuffix("\\|") { row.removeLast() }
        var cells: [String] = []
        var current = ""
        var escaped = false
        for character in row {
            if escaped {
                current.append(character)
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else if character == "|" {
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                current.append(character)
            }
        }
        cells.append(current.trimmingCharacters(in: .whitespaces))
        return cells
    }

    /// Inline Markdown (emphasis, code, links) of a single line.
    static func markdownInlines(_ text: String) -> [NovelInline] {
        guard !text.isEmpty else { return [] }
        for block in htmlBlocks(MarkdownContent(text).renderHTML()) {
            if case let .paragraph(inlines) = block { return inlines }
        }
        return [.text(text)]
    }

    /// Joins lines with blank lines, keeping table rows, list items and fenced code together.
    private static func promoteLineBreaks(_ lines: [String]) -> String {
        var result = ""
        var inFence = false
        var previous: String?
        for line in lines {
            if line.hasPrefix("```") || line.hasPrefix("~~~") {
                inFence.toggle()
            }
            if let previous {
                let keepTogether = inFence
                    || (line.hasPrefix("|") && previous.hasPrefix("|"))
                    || (isListLine(line) && isListLine(previous))
                result += keepTogether ? "\n" : "\n\n"
            }
            result += line
            previous = line
        }
        return result
    }

    private static func isListLine(_ line: String) -> Bool {
        line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("+ ")
            || line.range(of: "^\\d{1,3}\\. ", options: .regularExpression) != nil
    }

    // MARK: HTML

    static func htmlBlocks(_ html: String) -> [NovelBlock] {
        guard let document = try? SwiftSoup.parseBodyFragment(html), let body = document.body() else {
            return plainTextBlocks(html)
        }
        var builder = HTMLBlockBuilder()
        builder.walk(body)
        builder.flush()
        return builder.blocks
    }
}

// MARK: - HTML conversion

private let droppedTags: Set<String> = [
    "script", "style", "head", "title", "noscript", "iframe", "object", "embed", "template", "svg", "math",
    "button", "input", "select", "textarea", "video", "audio", "canvas", "rp"
]

/// Marks whitespace that contained a line break, which disappears between CJK characters.
private let softBreak: Character = "\u{E000}"

private struct HTMLBlockBuilder {
    var blocks: [NovelBlock] = []
    var inlines: [NovelInline] = []

    mutating func flush() {
        let paragraphs = splitParagraph(finalize(inlines))
        inlines = []
        for paragraph in paragraphs {
            appendParagraph(paragraph)
        }
    }

    private mutating func appendParagraph(_ paragraph: [NovelInline]) {
        guard !paragraph.isEmpty else { return }
        // a paragraph holding nothing but images becomes standalone illustrations
        let images = paragraph.compactMap { inline -> String? in
            if case let .image(key) = inline { return key }
            return nil
        }
        let onlyImages = paragraph.allSatisfy { inline in
            switch inline {
                case .image, .lineBreak: true
                case let .text(text): text.trimmingCharacters(in: NovelTextNormalizer.edgeWhitespace).isEmpty
                default: false
            }
        }
        if !images.isEmpty && onlyImages {
            for key in images {
                blocks.append(.image(key: key, caption: nil, fullPage: nil))
            }
            return
        }
        let text = paragraph.plainText.trimmingCharacters(in: NovelTextNormalizer.edgeWhitespace)
        if paragraph.count == 1, NovelTextNormalizer.isSceneBreak(text) {
            blocks.append(.sceneBreak)
        } else {
            blocks.append(.paragraph(paragraph))
        }
    }

    mutating func walk(_ node: Node) {
        for child in node.getChildNodes() {
            if let text = child as? TextNode {
                inlines.append(.text(collapse(text.getWholeText())))
                continue
            }
            guard let element = child as? Element else { continue }
            let tag = element.tagName().lowercased()
            if droppedTags.contains(tag) { continue }
            switch tag {
                case "p":
                    flush()
                    inlines = convertInlines(element)
                    flush()
                case "br":
                    flush()
                case "h1", "h2", "h3", "h4", "h5", "h6":
                    flush()
                    let level = Int(tag.dropFirst()) ?? 1
                    let content = finalize(convertInlines(element))
                    if !content.isEmpty {
                        blocks.append(.heading(level: level, content))
                    }
                case "hr":
                    flush()
                    blocks.append(.sceneBreak)
                case "blockquote":
                    flush()
                    var nested = HTMLBlockBuilder()
                    nested.walk(element)
                    nested.flush()
                    let paragraphs = nested.blocks.compactMap { block -> [NovelInline]? in
                        if case let .paragraph(inlines) = block { return inlines }
                        let text = block.plainText
                        return text.isEmpty ? nil : [.text(text)]
                    }
                    if !paragraphs.isEmpty {
                        blocks.append(.quote(paragraphs))
                    }
                case "ul", "ol":
                    flush()
                    let items = element.children().array()
                        .filter { $0.tagName().lowercased() == "li" }
                        .map { finalize(convertInlines($0)) }
                        .filter { !$0.isEmpty }
                    if !items.isEmpty {
                        blocks.append(.list(ordered: tag == "ol", items: items))
                    }
                case "table":
                    flush()
                    let rows = (try? element.select("tr").array()) ?? []
                    let table = rows.map { row -> [NovelTableCell] in
                        let cells = row.children().array()
                            .filter { ["td", "th"].contains($0.tagName().lowercased()) }
                            .map { NovelTableCell(isHeader: $0.tagName().lowercased() == "th", content: finalize(convertInlines($0))) }
                        // keep the text of malformed rows rather than dropping it
                        if cells.isEmpty {
                            let content = finalize(convertInlines(row))
                            return content.isEmpty ? [] : [NovelTableCell(isHeader: false, content: content)]
                        }
                        return cells
                    }.filter { !$0.isEmpty }
                    if !table.isEmpty {
                        blocks.append(.table(table))
                    }
                case "pre":
                    flush()
                    let text = (try? element.text(trimAndNormaliseWhitespace: false)) ?? ""
                    if !text.isEmpty {
                        blocks.append(.preformatted(text))
                    }
                case "figure":
                    flush()
                    let image = (try? element.select("img").first()).flatMap(imageSource)
                    let caption = (try? element.select("figcaption").first()?.text())
                        .map(NovelTextNormalizer.cleanText)
                        .flatMap { $0.isEmpty ? nil : $0 }
                    if let image {
                        blocks.append(.image(key: image, caption: caption, fullPage: nil))
                    } else if let caption {
                        blocks.append(.paragraph([.text(caption)]))
                    }
                case "img":
                    if let key = imageSource(element) {
                        inlines.append(.image(key))
                    }
                case "div", "section", "article", "main", "body", "header", "footer", "center", "aside", "nav", "dl", "dd", "dt", "li":
                    flush()
                    walk(element)
                    flush()
                default:
                    if isInlineTag(tag) {
                        inlines += convertInline(element)
                    } else {
                        flush()
                        walk(element)
                        flush()
                    }
            }
        }
    }

    private func isInlineTag(_ tag: String) -> Bool {
        [
            "a", "span", "font", "em", "i", "strong", "b", "u", "s", "strike", "del", "ins", "small", "big", "sub", "sup",
            "ruby", "rb", "rt", "code", "cite", "q", "label", "abbr", "mark", "tt", "var", "kbd", "samp", "time", "bdi", "bdo"
        ].contains(tag)
    }

    /// Converts an element's content in inline context. Block elements nested inside are flattened with line breaks.
    func convertInlines(_ element: Element) -> [NovelInline] {
        var result: [NovelInline] = []
        for child in element.getChildNodes() {
            if let text = child as? TextNode {
                result.append(.text(collapse(text.getWholeText())))
            } else if let child = child as? Element {
                result += convertInline(child, hasPrevious: !result.isEmpty)
            }
        }
        return result
    }

    /// Converts one element (the element itself, not just its children) in inline context.
    func convertInline(_ element: Element, hasPrevious: Bool = false) -> [NovelInline] {
        let tag = element.tagName().lowercased()
        if droppedTags.contains(tag) { return [] }
        switch tag {
            case "br":
                return [.lineBreak]
            case "img":
                return imageSource(element).map { [.image($0)] } ?? []
            case "em", "i", "cite", "var":
                return [.emphasis(convertInlines(element))]
            case "strong", "b":
                return [.strong(convertInlines(element))]
            case "sup":
                return [.superscript(convertInlines(element))]
            case "sub":
                return [.subscript(convertInlines(element))]
            case "ruby":
                return convertRuby(element)
            case "p", "div", "li", "h1", "h2", "h3", "h4", "h5", "h6", "blockquote", "section":
                return (hasPrevious ? [.lineBreak] : []) + convertInlines(element) + [.lineBreak]
            default:
                return convertInlines(element)
        }
    }

    private func convertRuby(_ element: Element) -> [NovelInline] {
        var result: [NovelInline] = []
        var base = ""
        for child in element.getChildNodes() {
            if let text = child as? TextNode {
                base += text.getWholeText().trimmingCharacters(in: .whitespacesAndNewlines)
            } else if let child = child as? Element {
                switch child.tagName().lowercased() {
                    case "rt":
                        let annotation = (try? child.text()) ?? ""
                        if !base.isEmpty {
                            result.append(.ruby(base: base, annotation: annotation))
                        }
                        base = ""
                    case "rp":
                        break
                    default:
                        base += (try? child.text()) ?? ""
                }
            }
        }
        if !base.isEmpty {
            result.append(.text(base))
        }
        return result
    }

    private func imageSource(_ element: Element) -> String? {
        for attribute in ["src", "data-src", "data-original", "data-lazy-src"] {
            if let value = try? element.attr(attribute), !value.isEmpty, !value.hasPrefix("data:image/gif;base64,R0lGOD") {
                return value
            }
        }
        return nil
    }

    /// HTML whitespace collapsing; runs that contained a line break become a soft break.
    private func collapse(_ text: String) -> String {
        var result = ""
        var pendingSpace = false
        var pendingNewline = false
        for character in text {
            if character == " " || character == "\t" || character == "\n" || character == "\r" || character == "\u{0C}" {
                pendingSpace = true
                if character == "\n" || character == "\r" { pendingNewline = true }
                continue
            }
            if pendingSpace {
                result.append(pendingNewline ? softBreak : " ")
                pendingSpace = false
                pendingNewline = false
            }
            result.append(character)
        }
        if pendingSpace {
            result.append(pendingNewline ? softBreak : " ")
        }
        return result
    }

    /// Merges adjacent text, resolves soft breaks and trims the paragraph edges.
    func finalize(_ inlines: [NovelInline]) -> [NovelInline] {
        var merged: [NovelInline] = []
        for inline in inlines {
            if case let .text(text) = inline, case let .text(previous)? = merged.last {
                merged[merged.count - 1] = .text(previous + text)
            } else {
                merged.append(inline)
            }
        }
        merged = merged.compactMap { inline in
            guard case let .text(text) = inline else { return inline }
            let resolved = resolveSoftBreaks(text)
            return resolved.isEmpty ? nil : .text(resolved)
        }
        // trim leading and trailing whitespace / line breaks
        while let first = merged.first {
            if case .lineBreak = first {
                merged.removeFirst()
            } else if case let .text(text) = first {
                let trimmed = String(text.drop { NovelTextNormalizer.edgeWhitespace.contains($0.unicodeScalars.first!) })
                if trimmed.isEmpty { merged.removeFirst() } else { merged[0] = .text(trimmed); break }
            } else {
                break
            }
        }
        while let last = merged.last {
            if case .lineBreak = last {
                merged.removeLast()
            } else if case let .text(text) = last {
                var trimmed = text
                while let character = trimmed.last, NovelTextNormalizer.edgeWhitespace.contains(character.unicodeScalars.first!) {
                    trimmed.removeLast()
                }
                if trimmed.isEmpty { merged.removeLast() } else { merged[merged.count - 1] = .text(trimmed); break }
            } else {
                break
            }
        }
        return merged
    }

    /// Splits a paragraph at double line breaks (`<br><br>` inside one `<p>`).
    func splitParagraph(_ inlines: [NovelInline]) -> [[NovelInline]] {
        var paragraphs: [[NovelInline]] = [[]]
        var index = 0
        while index < inlines.count {
            if
                case .lineBreak = inlines[index],
                index + 1 < inlines.count,
                case .lineBreak = inlines[index + 1]
            {
                paragraphs.append([])
                while index < inlines.count, case .lineBreak = inlines[index] { index += 1 }
                continue
            }
            paragraphs[paragraphs.count - 1].append(inlines[index])
            index += 1
        }
        return paragraphs.map(finalize).filter { !$0.isEmpty }
    }

    private func resolveSoftBreaks(_ text: String) -> String {
        guard text.contains(softBreak) else { return text }
        let characters = Array(text)
        var result = ""
        for (index, character) in characters.enumerated() {
            guard character == softBreak else {
                result.append(character)
                continue
            }
            let previous = index > 0 ? characters[index - 1] : nil
            let next = index + 1 < characters.count ? characters[index + 1] : nil
            if let previous, let next, isCJK(previous), isCJK(next) {
                continue
            }
            result.append(" ")
        }
        return result
    }

    private func isCJK(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first else { return false }
        switch scalar.value {
            case 0x3000...0x303F, 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0xFF00...0xFFEF, 0x20000...0x2FA1F:
                return true
            default:
                return false
        }
    }
}

// MARK: - Punctuation

extension NovelTextNormalizer {
    private static let halfToFull: [Character: Character] = [
        ",": "，", ";": "；", ":": "：", "?": "？", "!": "！", "(": "（", ")": "）"
    ]

    private static func isHan(_ character: Character?) -> Bool {
        guard let scalar = character?.unicodeScalars.first else { return false }
        switch scalar.value {
            case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x2FA1F: return true
            default: return false
        }
    }

    /// Conservative fixes for Chinese text. Quotes, URLs, numbers and Latin-only text are left alone.
    static func fixPunctuation(_ text: String) -> String {
        var characters = Array(text)
        guard characters.contains(where: { isHan($0) }) else { return text }
        var result: [Character] = []
        result.reserveCapacity(characters.count)
        var index = 0
        while index < characters.count {
            let character = characters[index]
            let previous = result.last
            // "..." / "。。。" → "……"
            if character == "." || character == "。" {
                var end = index
                while end < characters.count && characters[end] == character { end += 1 }
                let following = end < characters.count ? characters[end] : nil
                if end - index >= 3 && (isHan(previous) || isHan(following) || previous == "」" || previous == "”") {
                    result += ["…", "…"]
                    index = end
                    continue
                }
            }
            // "--" between Chinese characters → "——"
            if character == "-", index + 1 < characters.count, characters[index + 1] == "-" {
                var end = index
                while end < characters.count && characters[end] == "-" { end += 1 }
                if isHan(previous) && isHan(end < characters.count ? characters[end] : nil) {
                    result += ["—", "—"]
                    index = end
                    continue
                }
            }
            if let full = halfToFull[character] {
                let next = index + 1 < characters.count ? characters[index + 1] : nil
                let convert: Bool = switch character {
                    case "(": isHan(next)
                    case ")": isHan(previous)
                    default: isHan(previous) && (isHan(next) || next == nil || next == " " || next == "」" || next == "”")
                }
                if convert {
                    result.append(full)
                    // drop the space that usually follows half-width punctuation
                    if next == " ", character != "(" { index += 1 }
                    index += 1
                    continue
                }
            }
            result.append(character)
            index += 1
        }
        characters = result
        return String(characters)
    }

    static func fixPunctuation(_ block: NovelBlock) -> NovelBlock {
        func fix(_ inlines: [NovelInline]) -> [NovelInline] {
            inlines.map { inline in
                switch inline {
                    case let .text(text): .text(fixPunctuation(text))
                    case let .emphasis(children): .emphasis(fix(children))
                    case let .strong(children): .strong(fix(children))
                    default: inline
                }
            }
        }
        switch block {
            case let .paragraph(inlines): return .paragraph(fix(inlines))
            case let .heading(level, inlines): return .heading(level: level, fix(inlines))
            case let .quote(paragraphs): return .quote(paragraphs.map(fix))
            case let .list(ordered, items): return .list(ordered: ordered, items: items.map(fix))
            default: return block
        }
    }
}
