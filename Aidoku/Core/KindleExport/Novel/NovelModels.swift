//
//  NovelModels.swift
//  Aidoku
//
//  LOCAL PATCH: kindle — intermediate document model for text (novel) chapters.
//  Plain text, Markdown and HTML are all normalised into these blocks, and only the
//  renderer turns them into XHTML, so the output is always well-formed.
//

import Foundation

indirect enum NovelInline: Sendable, Hashable {
    case text(String)
    case emphasis([NovelInline])
    case strong([NovelInline])
    case superscript([NovelInline])
    case `subscript`([NovelInline])
    case ruby(base: String, annotation: String)
    case lineBreak
    /// An image inside running text, identified by its source reference.
    case image(String)
}

struct NovelTableCell: Sendable, Hashable {
    var isHeader: Bool
    var content: [NovelInline]
}

enum NovelBlock: Sendable, Hashable {
    case paragraph([NovelInline])
    /// A heading inside a chapter; level 1 is a section (e.g. 「第一卷 序」 inside a whole-volume chapter).
    case heading(level: Int, [NovelInline])
    case sceneBreak
    /// A standalone illustration. `fullPage == nil` lets the renderer decide from the image size.
    case image(key: String, caption: String?, fullPage: Bool?)
    case quote([[NovelInline]])
    case list(ordered: Bool, items: [[NovelInline]])
    case table([[NovelTableCell]])
    case preformatted(String)
}

/// One downloaded page of a text chapter, in reading order.
enum NovelRawPage: Sendable, Hashable {
    case text(String)
    /// A standalone image page; `caption` comes from the page description (`NNN.desc.txt`).
    case image(key: String, caption: String?)
}

struct NovelChapter: Sendable, Hashable {
    var title: String
    var blocks: [NovelBlock]
}

struct NovelVolume: Sendable, Hashable {
    /// Shown as a volume title page and a first-level table of contents entry when set.
    var title: String?
    var chapters: [NovelChapter]
}

extension NovelInline {
    /// The plain text content, used for comparisons and titles.
    var plainText: String {
        switch self {
            case let .text(text): text
            case let .emphasis(children), let .strong(children), let .superscript(children), let .subscript(children):
                children.map(\.plainText).joined()
            case let .ruby(base, _): base
            case .lineBreak: "\n"
            case .image: ""
        }
    }
}

extension Array where Element == NovelInline {
    var plainText: String { map(\.plainText).joined() }
}

extension NovelBlock {
    var plainText: String {
        switch self {
            case let .paragraph(inlines), let .heading(_, inlines): inlines.plainText
            case .sceneBreak, .image: ""
            case let .quote(paragraphs): paragraphs.map(\.plainText).joined(separator: "\n")
            case let .list(_, items): items.map(\.plainText).joined(separator: "\n")
            case let .table(rows): rows.map { $0.map(\.content.plainText).joined(separator: " ") }.joined(separator: "\n")
            case let .preformatted(text): text
        }
    }
}
