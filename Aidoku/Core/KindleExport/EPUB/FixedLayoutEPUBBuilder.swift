//
//  FixedLayoutEPUBBuilder.swift
//  Aidoku
//
//  LOCAL PATCH: kindle — fixed-layout (pre-paginated) EPUB 3 for comics, with the Kindle comic
//  metadata (fixed-layout, original-resolution, book-type, primary-writing-mode) and an
//  rtl/ltr page progression.
//

import Foundation

/// A page image, in memory or in a file so that big books are written one page at a time.
struct FixedLayoutPage: Sendable, Hashable {
    enum Content: Sendable, Hashable {
        case data(Data)
        case file(URL)
    }

    var content: Content
    var width: Int
    var height: Int

    init(_ image: KindleProcessedImage) {
        content = .data(image.data)
        width = image.width
        height = image.height
    }

    init(file: URL, width: Int, height: Int) {
        content = .file(file)
        self.width = width
        self.height = height
    }

    func data() throws -> Data {
        switch content {
            case let .data(data): data
            case let .file(url): try Data(contentsOf: url)
        }
    }
}

struct FixedLayoutChapter: Sendable {
    var title: String
    var pages: [FixedLayoutPage]

    init(title: String, pages: [FixedLayoutPage]) {
        self.title = title
        self.pages = pages
    }

    init(title: String, pages: [KindleProcessedImage]) {
        self.init(title: title, pages: pages.map(FixedLayoutPage.init))
    }
}

struct FixedLayoutBook: Sendable {
    var metadata: EPUBMetadata
    var rightToLeft: Bool
    var device: KindleDevicePreset
    var cover: KindleProcessedImage?
    var chapters: [FixedLayoutChapter]
}

enum FixedLayoutEPUBBuilder {
    @discardableResult
    static func build(_ book: FixedLayoutBook, to url: URL) throws -> URL {
        let pageCount = book.chapters.reduce(0) { $0 + $1.pages.count }
        guard pageCount > 0 else { throw EPUBWriterError.emptyBook }

        let writer = try EPUBPackageWriter(url: url)
        let width = book.device.width
        let height = book.device.height
        let lang = EPUBXML.escape(book.metadata.language)

        var package = EPUBPackage(metadata: book.metadata)
        package.pageProgressionDirection = book.rightToLeft ? "rtl" : "ltr"
        package.extraMetadata = [
            "<meta property=\"rendition:layout\">pre-paginated</meta>",
            "<meta property=\"rendition:orientation\">portrait</meta>",
            "<meta property=\"rendition:spread\">none</meta>",
            "<meta name=\"fixed-layout\" content=\"true\"/>",
            "<meta name=\"original-resolution\" content=\"\(width)x\(height)\"/>",
            "<meta name=\"book-type\" content=\"comic\"/>",
            "<meta name=\"primary-writing-mode\" content=\"\(book.rightToLeft ? "horizontal-rl" : "horizontal-lr")\"/>",
            "<meta name=\"zero-gutter\" content=\"true\"/>",
            "<meta name=\"zero-margin\" content=\"true\"/>",
            "<meta name=\"ke-border-color\" content=\"#FFFFFF\"/>",
            "<meta name=\"ke-border-width\" content=\"0\"/>",
            "<meta name=\"orientation-lock\" content=\"portrait\"/>",
            "<meta name=\"region-mag\" content=\"false\"/>"
        ]
        package.manifest = EPUBPackageWriter.standardManifestItems
        package.manifest.append(.init(id: "css", href: "Styles/fixed.css", mediaType: EPUBMediaType.css))
        try writer.addContent(href: "Styles/fixed.css", string: css(width: width, height: height))

        // the first page doubles as cover when there is no separate cover image
        let cover = book.cover.map(FixedLayoutPage.init) ?? book.chapters.first { !$0.pages.isEmpty }?.pages.first
        if let cover {
            package.extraMetadata.insert("<meta name=\"cover\" content=\"cover-img\"/>", at: 0)
            try autoreleasepool {
                try writer.addContent(href: "Images/cover.jpg", data: cover.data(), compress: false)
            }
            package.manifest.append(.init(
                id: "cover-img", href: "Images/cover.jpg", mediaType: EPUBMediaType.jpeg, properties: "cover-image"
            ))
            if book.cover != nil {
                try writer.addContent(
                    href: "Text/cover.xhtml",
                    string: pageXHTML(title: book.metadata.title, image: "../Images/cover.jpg", page: cover, book: book, lang: lang)
                )
                package.manifest.append(.init(
                    id: "page-cover", href: "Text/cover.xhtml", mediaType: EPUBMediaType.xhtml
                ))
                package.spine.append(.init(idref: "page-cover"))
                package.landmarks.append(.init(type: "cover", guideType: "cover", title: "封面", href: "Text/cover.xhtml"))
            }
        }

        var number = 0
        for chapter in book.chapters where !chapter.pages.isEmpty {
            var firstHref: String?
            for page in chapter.pages {
                number += 1
                let name = String(format: "p%05d", number)
                let imageHref = "Images/\(name).jpg"
                let pageHref = "Text/\(name).xhtml"
                try autoreleasepool {
                    try writer.addContent(href: imageHref, data: page.data(), compress: false)
                }
                try writer.addContent(
                    href: pageHref,
                    string: pageXHTML(title: "\(chapter.title) \(number)", image: "../\(imageHref)", page: page, book: book, lang: lang)
                )
                package.manifest.append(.init(id: "img-\(name)", href: imageHref, mediaType: EPUBMediaType.jpeg))
                package.manifest.append(.init(id: name, href: pageHref, mediaType: EPUBMediaType.xhtml))
                package.spine.append(.init(idref: name))
                if firstHref == nil {
                    firstHref = pageHref
                }
            }
            if let firstHref {
                package.toc.append(.init(title: chapter.title, href: firstHref))
            }
        }
        if let first = package.toc.first {
            package.landmarks.append(.init(type: "bodymatter", guideType: "text", title: "开始", href: first.href))
        }

        try writer.finish(package: package)
        return url
    }

    static func css(width: Int, height: Int) -> String {
        """
        @charset "UTF-8";
        @page { margin: 0; }
        html, body { margin: 0; padding: 0; width: \(width)px; height: \(height)px; background-color: #FFFFFF; }
        div.fs { position: relative; width: \(width)px; height: \(height)px; margin: 0; padding: 0; overflow: hidden; }
        div.fs img { position: absolute; margin: 0; padding: 0; border: 0; }

        """
    }

    /// One image per page, centred in a viewport the size of the device screen.
    static func pageXHTML(
        title: String,
        image: String,
        page: FixedLayoutPage,
        book: FixedLayoutBook,
        lang: String
    ) -> String {
        let width = book.device.width
        let height = book.device.height
        // pages have the shape of the screen (smaller when the source was small): fit them to the
        // viewport, so they fill it, and centre anything of another shape
        let scale = min(Double(width) / Double(page.width), Double(height) / Double(page.height))
        let shownWidth = Int((Double(page.width) * scale).rounded())
        let shownHeight = Int((Double(page.height) * scale).rounded())
        let left = (width - shownWidth) / 2
        let top = (height - shownHeight) / 2
        return EPUBXML.declaration + """
        <!DOCTYPE html>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" xml:lang="\(lang)" lang="\(lang)">
        <head>
        <meta charset="UTF-8"/>
        <title>\(EPUBXML.escape(title))</title>
        <meta name="viewport" content="width=\(width), height=\(height)"/>
        <link href="../Styles/fixed.css" rel="stylesheet" type="text/css"/>
        </head>
        <body>
        <div class="fs"><img src="\(EPUBXML.escape(image))" alt="" \
        style="left:\(left)px; top:\(top)px; width:\(shownWidth)px; height:\(shownHeight)px;"/></div>
        </body>
        </html>

        """
    }
}
