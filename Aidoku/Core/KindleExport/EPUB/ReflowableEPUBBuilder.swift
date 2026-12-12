//
//  ReflowableEPUBBuilder.swift
//  Aidoku
//
//  LOCAL PATCH: kindle — reflowable EPUB 3 for novels. No fixed-layout metadata, so Kindle's
//  own font, size, line spacing, margins and table-of-contents navigation all apply.
//

import CryptoKit
import Foundation

struct NovelBookInfo: Sendable, Hashable {
    var description: String?
    var sourceName: String?
    var sourceURL: String?
    /// e.g. 「第1–120章」
    var rangeText: String?
    var generatedAt = Date()
}

struct ReflowableEPUBOptions: Sendable {
    var device: KindleDevicePreset = .default
    var writingMode: NovelWritingMode = .horizontal
    var paragraphStyle: NovelParagraphStyle = .indent
    var includeInfoPage = true
    var includeTocPage = true
    var fullPageImageStyle: NovelFullPageImageStyle = .percent
    var maxFileBytes = 200_000
    /// Entries per visible table-of-contents file.
    var tocEntriesPerFile = 400
}

struct ReflowableBook: Sendable {
    var metadata: EPUBMetadata
    var volumes: [NovelVolume]
    /// Cover art; a typographic cover is generated when nil.
    var cover: KindleProcessedImage?
    /// Processed illustrations keyed by the reference used in `NovelBlock.image` / `NovelInline.image`.
    var images: [String: KindleProcessedImage] = [:]
    var info: NovelBookInfo?
    var options = ReflowableEPUBOptions()
}

/// Summary of what went into a book, for logs and tests.
struct ReflowableBuildReport: Sendable, Hashable {
    var chapterCount = 0
    var xhtmlFileCount = 0
    var imageCount = 0
    var missingImages: [String] = []
}

enum ReflowableEPUBBuilder {
    @discardableResult
    static func build(_ book: ReflowableBook, to url: URL) throws -> ReflowableBuildReport {
        let chapters = book.volumes.flatMap(\.chapters)
        guard !chapters.isEmpty else { throw EPUBWriterError.emptyBook }

        let options = book.options
        let writer = try EPUBPackageWriter(url: url)
        var report = ReflowableBuildReport(chapterCount: chapters.count)

        var package = EPUBPackage(metadata: book.metadata)
        package.manifest = EPUBPackageWriter.standardManifestItems
        if options.writingMode == .vertical {
            package.pageProgressionDirection = "rtl"
            package.extraMetadata.append("<meta name=\"primary-writing-mode\" content=\"vertical-rl\"/>")
        } else {
            package.pageProgressionDirection = "ltr"
        }

        try writer.addContent(
            href: "Styles/novel.css",
            string: NovelStyles.css(writingMode: options.writingMode, fullPageImageStyle: options.fullPageImageStyle)
        )
        package.manifest.append(.init(id: "css", href: "Styles/novel.css", mediaType: EPUBMediaType.css))

        // images are written once, on first use, and deduplicated by content
        var assets: [String: NovelImageAsset] = [:]
        var assetsByHash: [String: NovelImageAsset] = [:]
        var missing: [String] = []
        func resolve(_ key: String) -> NovelImageAsset? {
            if let asset = assets[key] { return asset }
            guard let image = book.images[key] else {
                if !missing.contains(key) { missing.append(key) }
                return nil
            }
            let hash = SHA256.hash(data: image.data).map { String(format: "%02x", $0) }.joined()
            if let existing = assetsByHash[hash] {
                assets[key] = existing
                return existing
            }
            let number = assetsByHash.count + 1
            let href = String(format: "Images/i%04d.jpg", number)
            do {
                try writer.addContent(href: href, data: image.data, compress: false)
            } catch {
                return nil
            }
            package.manifest.append(.init(id: String(format: "img%04d", number), href: href, mediaType: EPUBMediaType.jpeg))
            let asset = NovelImageAsset(href: "../\(href)", width: image.width, height: image.height)
            assets[key] = asset
            assetsByHash[hash] = asset
            return asset
        }

        let renderOptions = NovelRenderOptions(
            writingMode: options.writingMode,
            paragraphStyle: options.paragraphStyle,
            language: book.metadata.language,
            maxFileBytes: options.maxFileBytes,
            screenSize: options.device.size
        )
        let renderer = NovelXHTMLRenderer(options: renderOptions, resolveImage: resolve)

        // MARK: body (rendered first so the table of contents knows every target)

        struct BodyFile { var id: String; var file: NovelXHTMLFile }
        var body: [BodyFile] = []
        var toc: [EPUBNavPoint] = []
        let useVolumeLevel = book.volumes.contains { $0.title != nil }
        var chapterNumber = 0
        for (volumeIndex, volume) in book.volumes.enumerated() {
            var volumePoint: EPUBNavPoint?
            if let title = volume.title, useVolumeLevel {
                let href = String(format: "Text/v%02d.xhtml", volumeIndex + 1)
                let content = renderer.document(
                    title: title,
                    body: "<h1 class=\"vol\" id=\"vol\">\(renderer.text(title))</h1>\n"
                )
                body.append(.init(id: String(format: "v%02d", volumeIndex + 1), file: .init(href: href, content: content)))
                volumePoint = EPUBNavPoint(title: title, href: href)
            }
            for chapter in volume.chapters {
                chapterNumber += 1
                let stem = String(format: "Text/c%04d", chapterNumber)
                let rendered = renderer.render(chapter: chapter, stem: stem)
                for (fileIndex, file) in rendered.files.enumerated() {
                    let id = fileIndex == 0
                        ? String(format: "c%04d", chapterNumber)
                        : String(format: "c%04d_%d", chapterNumber, fileIndex + 1)
                    body.append(.init(id: id, file: file))
                }
                if volumePoint != nil {
                    volumePoint?.children.append(rendered.navPoint)
                } else {
                    toc.append(rendered.navPoint)
                }
            }
            if let volumePoint {
                toc.append(volumePoint)
            }
        }
        report.xhtmlFileCount = body.count

        // MARK: cover

        let coverImage = try book.cover ?? KindleTextCoverRenderer.render(
            title: book.metadata.title,
            author: book.metadata.creators.first,
            subtitle: book.info?.rangeText,
            device: options.device
        )
        try writer.addContent(href: "Images/cover.jpg", data: coverImage.data, compress: false)
        package.manifest.append(.init(id: "cover-img", href: "Images/cover.jpg", mediaType: EPUBMediaType.jpeg, properties: "cover-image"))
        package.extraMetadata.insert("<meta name=\"cover\" content=\"cover-img\"/>", at: 0)
        try writer.addContent(
            href: "Text/cover.xhtml",
            string: renderer.document(
                title: book.metadata.title,
                body: "<div class=\"cover\"><img src=\"../Images/cover.jpg\" alt=\"\(EPUBXML.escape(book.metadata.title))\"/></div>\n",
                bodyClass: "cover"
            )
        )
        package.manifest.append(.init(id: "cover", href: "Text/cover.xhtml", mediaType: EPUBMediaType.xhtml))
        package.spine.append(.init(idref: "cover"))
        package.landmarks.append(.init(type: "cover", guideType: "cover", title: "封面", href: "Text/cover.xhtml"))

        // MARK: info page

        if options.includeInfoPage {
            try writer.addContent(href: "Text/info.xhtml", string: infoPage(book, renderer: renderer))
            package.manifest.append(.init(id: "info", href: "Text/info.xhtml", mediaType: EPUBMediaType.xhtml))
            package.spine.append(.init(idref: "info"))
        }

        // MARK: visible table of contents

        if options.includeTocPage {
            let pages = tocPages(toc, title: book.metadata.title, renderer: renderer, perFile: options.tocEntriesPerFile)
            for (index, page) in pages.enumerated() {
                let id = index == 0 ? "toc-page" : "toc-page\(index + 1)"
                try writer.addContent(href: page.href, string: page.content)
                package.manifest.append(.init(id: id, href: page.href, mediaType: EPUBMediaType.xhtml))
                package.spine.append(.init(idref: id))
            }
            if let first = pages.first {
                package.landmarks.append(.init(type: "toc", guideType: "toc", title: "目录", href: first.href))
            }
        }

        // MARK: body files

        for item in body {
            try writer.addContent(href: item.file.href, string: item.file.content)
            package.manifest.append(.init(id: item.id, href: item.file.href, mediaType: EPUBMediaType.xhtml))
            package.spine.append(.init(idref: item.id))
        }
        if let first = body.first {
            package.landmarks.append(.init(type: "bodymatter", guideType: "text", title: "正文", href: first.file.href))
        }

        package.toc = toc

        try writer.finish(package: package)
        report.imageCount = assetsByHash.count
        report.missingImages = missing
        return report
    }

    // MARK: Front matter

    private static func infoPage(_ book: ReflowableBook, renderer: NovelXHTMLRenderer) -> String {
        let meta = book.metadata
        var html = "<h1 class=\"book\">\(renderer.text(meta.title))</h1>\n"
        if !meta.creators.isEmpty {
            html += "<p class=\"meta\">作者：\(renderer.text(meta.creators.joined(separator: "、")))</p>\n"
        }
        if let info = book.info {
            if let range = info.rangeText, !range.isEmpty {
                html += "<p class=\"meta\">范围：\(renderer.text(range))</p>\n"
            }
            if let source = info.sourceName, !source.isEmpty {
                html += "<p class=\"meta\">来源：\(renderer.text(source))</p>\n"
            }
            if let url = info.sourceURL, !url.isEmpty {
                html += "<p class=\"meta\">链接：\(EPUBXML.escape(url))</p>\n"
            }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "zh_CN")
            formatter.dateFormat = "yyyy-MM-dd HH:mm"
            html += "<p class=\"meta\">生成：\(formatter.string(from: info.generatedAt))（Aidoku）</p>\n"
            if let description = info.description?.trimmingCharacters(in: .whitespacesAndNewlines), !description.isEmpty {
                html += "<h3 class=\"sec\">简介</h3>\n"
                for line in description.components(separatedBy: .newlines) {
                    let line = line.trimmingCharacters(in: NovelTextNormalizer.edgeWhitespace)
                    if !line.isEmpty {
                        html += "<p class=\"desc\">\(renderer.text(line))</p>\n"
                    }
                }
            }
        }
        return renderer.document(title: "信息", body: html)
    }

    private static func tocPages(
        _ toc: [EPUBNavPoint],
        title: String,
        renderer: NovelXHTMLRenderer,
        perFile: Int
    ) -> [NovelXHTMLFile] {
        // flatten volumes and chapters (sections stay in the navigation menu only)
        struct Entry {
            var title: String
            var href: String
            var isVolume: Bool
        }
        var entries: [Entry] = []
        for point in toc {
            let isVolume = point.href.hasPrefix("Text/v")
            entries.append(Entry(title: point.title, href: point.href, isVolume: isVolume))
            if isVolume {
                entries += point.children.map { Entry(title: $0.title, href: $0.href, isVolume: false) }
            }
        }
        let chunks = stride(from: 0, to: max(entries.count, 1), by: max(1, perFile)).map {
            Array(entries[$0..<min($0 + perFile, entries.count)])
        }
        return chunks.enumerated().map { index, chunk in
            var html = index == 0 ? "<h1 class=\"book\" id=\"toc\">目录</h1>\n" : ""
            html += "<ol class=\"toc\">\n"
            for entry in chunk {
                // links are relative to Text/
                let href = String(entry.href.dropFirst("Text/".count))
                let cls = entry.isVolume ? " class=\"vol\"" : ""
                html += "<li\(cls)><a href=\"\(EPUBXML.escape(href))\">\(renderer.text(entry.title))</a></li>\n"
            }
            html += "</ol>\n"
            let href = index == 0 ? "Text/toc.xhtml" : "Text/toc\(index + 1).xhtml"
            return NovelXHTMLFile(href: href, content: renderer.document(title: "目录", body: html))
        }
    }
}
