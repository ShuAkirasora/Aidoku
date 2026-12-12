//
//  NovelXHTMLRenderer.swift
//  Aidoku
//
//  LOCAL PATCH: kindle — renders a normalised chapter into one or more XHTML files.
//  Sections (in-chapter level-1 headings) start a new file and get a second-level TOC entry;
//  files are split at block boundaries once they exceed `maxFileBytes`.
//

import CoreGraphics
import Foundation

enum NovelWritingMode: String, Sendable, Hashable {
    case horizontal
    /// Vertical right-to-left (tategaki), experimental on Kindle.
    case vertical
}

enum NovelParagraphStyle: String, Sendable, Hashable {
    /// First-line indent of two characters, no gap between paragraphs.
    case indent
    /// No indent, a blank gap between paragraphs.
    case spaced
}

/// An image that has been written into the book.
struct NovelImageAsset: Sendable, Hashable {
    /// Path relative to the XHTML files (`../Images/i0001.jpg`).
    var href: String
    var width: Int
    var height: Int
}

struct NovelRenderOptions: Sendable {
    var writingMode: NovelWritingMode = .horizontal
    var paragraphStyle: NovelParagraphStyle = .indent
    var language = "zh-CN"
    /// Split files above this many UTF-8 bytes (Kindle handles small flows much faster).
    var maxFileBytes = 200_000
    /// Screen size used to decide whether an illustration gets a page of its own.
    var screenSize = CGSize(width: 1264, height: 1680)
    /// An image at least this share of the screen in both dimensions is shown as a full page.
    var fullPageThreshold = 0.6
}

struct NovelXHTMLFile: Sendable, Hashable {
    /// Path relative to the OPF directory (`Text/c0001.xhtml`).
    var href: String
    var content: String
}

struct NovelRenderedChapter: Sendable {
    var files: [NovelXHTMLFile]
    /// Chapter entry (pointing at the first file) with section entries as children.
    var navPoint: EPUBNavPoint
}

struct NovelXHTMLRenderer {
    var options: NovelRenderOptions
    /// Resolves an image reference to an asset in the book, or nil when it is missing.
    var resolveImage: (String) -> NovelImageAsset?

    static let missingImageText = "〔插图缺失〕"

    // MARK: Chapter

    /// - Parameter stem: file path stem without extension, e.g. `Text/c0001`.
    func render(chapter: NovelChapter, stem: String) -> NovelRenderedChapter {
        // group blocks into sections; content before the first section heading belongs to the chapter itself
        var sections: [(heading: NovelBlock?, blocks: [NovelBlock])] = [(nil, [])]
        let sectionCount = chapter.blocks.filter { if case .heading(1, _) = $0 { true } else { false } }.count
        for block in chapter.blocks {
            if sectionCount >= 2, case .heading(1, _) = block {
                sections.append((block, []))
            } else {
                sections[sections.count - 1].blocks.append(block)
            }
        }

        var files: [NovelXHTMLFile] = []
        var children: [EPUBNavPoint] = []
        var fileBody = ""
        var fileTitle = chapter.title
        // whether the open file holds anything besides the chapter title
        var fileHasContent = false

        func fileHref(_ index: Int) -> String {
            index == 0 ? "\(stem).xhtml" : "\(stem)_\(index + 1).xhtml"
        }
        func closeFile() {
            files.append(.init(href: fileHref(files.count), content: document(title: fileTitle, body: fileBody)))
            fileBody = ""
            fileHasContent = false
        }

        fileBody += "<h2 class=\"chap\" id=\"chap\">\(inline([.text(chapter.title)]))</h2>\n"
        for (sectionIndex, section) in sections.enumerated() {
            if let heading = section.heading {
                // every section starts a new file (and therefore a new page)
                if fileHasContent {
                    closeFile()
                }
                fileHasContent = true
                let anchor = "s\(sectionIndex)"
                fileTitle = heading.plainText
                fileBody += render(block: heading, anchor: anchor)
                children.append(.init(title: heading.plainText, href: "\(fileHref(files.count))#\(anchor)"))
            }
            for block in section.blocks {
                let html = render(block: block, anchor: nil)
                if fileHasContent && fileBody.utf8.count + html.utf8.count > options.maxFileBytes {
                    closeFile()
                }
                fileBody += html
                fileHasContent = true
            }
        }
        if !fileBody.isEmpty || files.isEmpty {
            closeFile()
        }

        return NovelRenderedChapter(
            files: files,
            navPoint: EPUBNavPoint(title: chapter.title, href: "\(files[0].href)#chap", children: children)
        )
    }

    // MARK: Documents

    /// A complete XHTML document around a rendered body.
    func document(title: String, body: String, bodyClass: String? = nil) -> String {
        let lang = EPUBXML.escape(options.language)
        let classes = [options.writingMode == .vertical ? "vrtl" : "hltr", options.paragraphStyle.rawValue, bodyClass]
            .compactMap { $0 }
            .joined(separator: " ")
        return EPUBXML.declaration + """
        <!DOCTYPE html>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" xml:lang="\(lang)" lang="\(lang)" class="\(options.writingMode == .vertical ? "vrtl" : "hltr")">
        <head>
        <meta charset="UTF-8"/>
        <title>\(EPUBXML.escape(title))</title>
        <link href="../Styles/novel.css" rel="stylesheet" type="text/css"/>
        </head>
        <body class="\(classes)">
        \(body)</body>
        </html>

        """
    }

    // MARK: Blocks

    func render(block: NovelBlock, anchor: String?) -> String {
        let id = anchor.map { " id=\"\($0)\"" } ?? ""
        switch block {
            case let .paragraph(inlines):
                // a paragraph that is only an inline image is still centred
                if inlines.count == 1, case let .image(key) = inlines[0] {
                    return render(block: .image(key: key, caption: nil, fullPage: nil), anchor: anchor)
                }
                return "<p\(id)>\(inline(inlines))</p>\n"
            case let .heading(level, inlines):
                let tag = "h\(min(6, level + 2))"
                let cls = level == 1 ? " class=\"sec\"" : ""
                return "<\(tag)\(cls)\(id)>\(inline(inlines))</\(tag)>\n"
            case .sceneBreak:
                return "<p class=\"scene\"\(id)>＊\u{3000}＊\u{3000}＊</p>\n"
            case let .image(key, caption, fullPage):
                guard let asset = resolveImage(key) else {
                    return "<p class=\"missing\"\(id)>\(Self.missingImageText)</p>\n"
                }
                let isFull = fullPage ?? isLarge(asset)
                var html = "<div class=\"\(isFull ? "illus-full" : "illus-inline")\"\(id)>"
                html += "<img src=\"\(EPUBXML.escape(asset.href))\" alt=\"\(EPUBXML.escape(caption ?? ""))\"/>"
                if let caption, !caption.isEmpty {
                    html += "<p class=\"caption\">\(text(caption))</p>"
                }
                return html + "</div>\n"
            case let .quote(paragraphs):
                return "<blockquote\(id)>" + paragraphs.map { "<p>\(inline($0))</p>" }.joined() + "</blockquote>\n"
            case let .list(ordered, items):
                let tag = ordered ? "ol" : "ul"
                return "<\(tag)\(id)>" + items.map { "<li>\(inline($0))</li>" }.joined() + "</\(tag)>\n"
            case let .table(rows):
                var html = "<table\(id)>"
                for row in rows {
                    html += "<tr>"
                    for cell in row {
                        let tag = cell.isHeader ? "th" : "td"
                        html += "<\(tag)>\(inline(cell.content))</\(tag)>"
                    }
                    html += "</tr>"
                }
                return html + "</table>\n"
            case let .preformatted(content):
                return "<pre\(id)>\(EPUBXML.escape(content))</pre>\n"
        }
    }

    private func isLarge(_ asset: NovelImageAsset) -> Bool {
        Double(asset.width) >= options.screenSize.width * options.fullPageThreshold
            && Double(asset.height) >= options.screenSize.height * options.fullPageThreshold
    }

    // MARK: Inlines

    func inline(_ inlines: [NovelInline]) -> String {
        inlines.map { inline in
            switch inline {
                case let .text(content): text(content)
                case let .emphasis(children): "<em>\(self.inline(children))</em>"
                case let .strong(children): "<strong>\(self.inline(children))</strong>"
                case let .superscript(children): "<sup>\(self.inline(children))</sup>"
                case let .subscript(children): "<sub>\(self.inline(children))</sub>"
                case let .ruby(base, annotation):
                    "<ruby>\(text(base))<rp>（</rp><rt>\(EPUBXML.escape(annotation))</rt><rp>）</rp></ruby>"
                case .lineBreak: "<br/>"
                case let .image(key):
                    if let asset = resolveImage(key) {
                        "<img class=\"inline\" src=\"\(EPUBXML.escape(asset.href))\" alt=\"\"/>"
                    } else {
                        Self.missingImageText
                    }
            }
        }.joined()
    }

    private static let tateChuYoko = KindleRegex.make("(?<![0-9A-Za-z.,])[0-9]{1,2}(?![0-9A-Za-z.,])")

    /// Escaped text; in vertical mode, one- and two-digit numbers are set upright (tate-chu-yoko).
    func text(_ content: String) -> String {
        guard options.writingMode == .vertical else { return EPUBXML.escape(content) }
        // match on the raw text, then escape each piece, so entities such as &#39; are never touched
        let nsContent = content as NSString
        var result = ""
        var location = 0
        for match in Self.tateChuYoko.matches(in: content, range: NSRange(location: 0, length: nsContent.length)) {
            result += EPUBXML.escape(nsContent.substring(with: NSRange(location: location, length: match.range.location - location)))
            result += "<span class=\"tcy\">\(nsContent.substring(with: match.range))</span>"
            location = match.range.location + match.range.length
        }
        result += EPUBXML.escape(nsContent.substring(from: location))
        return result
    }
}
