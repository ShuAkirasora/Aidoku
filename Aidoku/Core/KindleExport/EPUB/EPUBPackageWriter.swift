//
//  EPUBPackageWriter.swift
//  Aidoku
//
//  LOCAL PATCH: kindle — OCF container writer and package document (OPF / nav / NCX) generation
//  shared by the fixed-layout (comic) and reflowable (novel) EPUB builders.
//

import Foundation
import ZIPFoundation

// MARK: - Model

struct EPUBMetadata: Sendable, Hashable {
    var identifier: String
    var title: String
    var creators: [String] = []
    var language: String
    var description: String?
    var publisher: String?
    var source: String?
    var subjects: [String] = []
    var modified: Date = Date()
}

struct EPUBManifestItem: Sendable, Hashable {
    var id: String
    var href: String
    var mediaType: String
    var properties: String?
}

struct EPUBSpineItem: Sendable, Hashable {
    var idref: String
    var linear: Bool = true
    var properties: String?
}

/// An entry of the table of contents; `href` is relative to the OPF directory.
struct EPUBNavPoint: Sendable, Hashable {
    var title: String
    var href: String
    var children: [EPUBNavPoint] = []
}

struct EPUBLandmark: Sendable, Hashable {
    /// EPUB 3 `epub:type` (cover, toc, bodymatter)
    var type: String
    /// EPUB 2 guide type (cover, toc, text)
    var guideType: String
    var title: String
    var href: String
}

struct EPUBPackage: Sendable {
    var metadata: EPUBMetadata
    /// Extra `<meta>` elements placed verbatim inside `<metadata>` (must already be escaped).
    var extraMetadata: [String] = []
    var manifest: [EPUBManifestItem] = []
    var spine: [EPUBSpineItem] = []
    /// `rtl`, `ltr`, or nil to omit the attribute.
    var pageProgressionDirection: String?
    var toc: [EPUBNavPoint] = []
    var landmarks: [EPUBLandmark] = []
}

enum EPUBMediaType {
    static let xhtml = "application/xhtml+xml"
    static let css = "text/css"
    static let jpeg = "image/jpeg"
    static let png = "image/png"
    static let ncx = "application/x-dtbncx+xml"
}

// MARK: - Writer

/// Writes an EPUB OCF container.
///
/// `mimetype` is always the first entry, stored uncompressed with no extra field, which is what
/// reading systems (and the Send to Kindle converter) use to recognise the file.
final class EPUBPackageWriter {
    static let opfDirectory = "OEBPS"

    let url: URL
    private let archive: Archive
    private var paths = Set<String>()

    init(url: URL) throws {
        self.url = url
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        archive = try Archive(url: url, accessMode: .create)
        try add(path: "mimetype", data: Data("application/epub+zip".utf8), compress: false)
        try add(path: "META-INF/container.xml", data: Data(Self.containerXML.utf8), compress: true)
    }

    /// Adds a file at a path relative to the archive root.
    func add(path: String, data: Data, compress: Bool) throws {
        guard paths.insert(path).inserted else { throw EPUBWriterError.duplicatePath(path) }
        try archive.addEntry(
            with: path,
            type: .file,
            uncompressedSize: Int64(data.count),
            compressionMethod: compress ? .deflate : .none,
            provider: { position, size in
                data.subdata(in: Int(position)..<Int(position) + size)
            }
        )
    }

    /// Adds a file at a path relative to the OPF directory (`OEBPS/`).
    func addContent(href: String, data: Data, compress: Bool) throws {
        try add(path: "\(Self.opfDirectory)/\(href)", data: data, compress: compress)
    }

    func addContent(href: String, string: String) throws {
        try addContent(href: href, data: Data(string.utf8), compress: true)
    }

    /// Writes `content.opf`, `nav.xhtml` and `toc.ncx`, which must be listed in the manifest by the caller
    /// through `standardManifestItems`.
    func finish(package: EPUBPackage) throws {
        try addContent(href: "nav.xhtml", string: Self.navXHTML(package))
        try addContent(href: "toc.ncx", string: Self.ncx(package))
        try addContent(href: "content.opf", string: Self.opf(package))
    }

    /// Manifest entries for the navigation documents written by `finish(package:)`.
    static let standardManifestItems = [
        EPUBManifestItem(id: "nav", href: "nav.xhtml", mediaType: EPUBMediaType.xhtml, properties: "nav"),
        EPUBManifestItem(id: "ncx", href: "toc.ncx", mediaType: EPUBMediaType.ncx)
    ]

    static let containerXML = """
    <?xml version="1.0" encoding="UTF-8"?>
    <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
      <rootfiles>
        <rootfile full-path="\(opfDirectory)/content.opf" media-type="application/oebps-package+xml"/>
      </rootfiles>
    </container>

    """

    // MARK: Package documents

    static func opf(_ package: EPUBPackage) -> String {
        let meta = package.metadata
        let esc = EPUBXML.escape
        var lines: [String] = []
        lines.append(EPUBXML.declaration.trimmingCharacters(in: .newlines))
        lines.append(
            "<package xmlns=\"http://www.idpf.org/2007/opf\" version=\"3.0\" unique-identifier=\"bookid\" "
            + "xml:lang=\"\(esc(meta.language))\" prefix=\"rendition: http://www.idpf.org/vocab/rendition/#\">"
        )
        lines.append("  <metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\" xmlns:opf=\"http://www.idpf.org/2007/opf\">")
        lines.append("    <dc:identifier id=\"bookid\">\(esc(meta.identifier))</dc:identifier>")
        lines.append("    <dc:title id=\"title\">\(esc(meta.title))</dc:title>")
        lines.append("    <dc:language>\(esc(meta.language))</dc:language>")
        for (index, creator) in meta.creators.enumerated() {
            lines.append("    <dc:creator id=\"creator\(index)\">\(esc(creator))</dc:creator>")
        }
        if let description = meta.description, !description.isEmpty {
            lines.append("    <dc:description>\(esc(description))</dc:description>")
        }
        if let publisher = meta.publisher, !publisher.isEmpty {
            lines.append("    <dc:publisher>\(esc(publisher))</dc:publisher>")
        }
        if let source = meta.source, !source.isEmpty {
            lines.append("    <dc:source>\(esc(source))</dc:source>")
        }
        for subject in meta.subjects where !subject.isEmpty {
            lines.append("    <dc:subject>\(esc(subject))</dc:subject>")
        }
        lines.append("    <meta property=\"dcterms:modified\">\(EPUBXML.timestamp(meta.modified))</meta>")
        for extra in package.extraMetadata {
            lines.append("    \(extra)")
        }
        lines.append("  </metadata>")
        lines.append("  <manifest>")
        for item in package.manifest {
            var line = "    <item id=\"\(esc(item.id))\" href=\"\(esc(item.href))\" media-type=\"\(esc(item.mediaType))\""
            if let properties = item.properties {
                line += " properties=\"\(esc(properties))\""
            }
            lines.append(line + "/>")
        }
        lines.append("  </manifest>")
        var spineOpen = "  <spine toc=\"ncx\""
        if let direction = package.pageProgressionDirection {
            spineOpen += " page-progression-direction=\"\(direction)\""
        }
        lines.append(spineOpen + ">")
        for item in package.spine {
            var line = "    <itemref idref=\"\(esc(item.idref))\""
            if !item.linear {
                line += " linear=\"no\""
            }
            if let properties = item.properties {
                line += " properties=\"\(esc(properties))\""
            }
            lines.append(line + "/>")
        }
        lines.append("  </spine>")
        if !package.landmarks.isEmpty {
            lines.append("  <guide>")
            for landmark in package.landmarks {
                lines.append(
                    "    <reference type=\"\(esc(landmark.guideType))\" title=\"\(esc(landmark.title))\" href=\"\(esc(landmark.href))\"/>"
                )
            }
            lines.append("  </guide>")
        }
        lines.append("</package>")
        return lines.joined(separator: "\n") + "\n"
    }

    static func navXHTML(_ package: EPUBPackage) -> String {
        let esc = EPUBXML.escape
        let lang = esc(package.metadata.language)
        var out = EPUBXML.declaration
        out += "<!DOCTYPE html>\n"
        out += "<html xmlns=\"http://www.w3.org/1999/xhtml\" xmlns:epub=\"http://www.idpf.org/2007/ops\" "
            + "xml:lang=\"\(lang)\" lang=\"\(lang)\">\n"
        out += "<head><meta charset=\"UTF-8\"/><title>\(esc(package.metadata.title))</title></head>\n<body>\n"
        out += "<nav epub:type=\"toc\" id=\"toc\"><h1>目录</h1>\n"
        out += navList(package.toc, indent: 0)
        out += "</nav>\n"
        if !package.landmarks.isEmpty {
            out += "<nav epub:type=\"landmarks\" id=\"landmarks\" hidden=\"hidden\"><ol>\n"
            for landmark in package.landmarks {
                out += "<li><a epub:type=\"\(esc(landmark.type))\" href=\"\(esc(landmark.href))\">\(esc(landmark.title))</a></li>\n"
            }
            out += "</ol></nav>\n"
        }
        out += "</body>\n</html>\n"
        return out
    }

    private static func navList(_ points: [EPUBNavPoint], indent: Int) -> String {
        guard !points.isEmpty else { return "<ol><li><a href=\"nav.xhtml\">-</a></li></ol>\n" }
        let pad = String(repeating: "  ", count: indent)
        var out = "\(pad)<ol>\n"
        for point in points {
            out += "\(pad)  <li><a href=\"\(EPUBXML.escape(point.href))\">\(EPUBXML.escape(point.title))</a>"
            if !point.children.isEmpty {
                out += "\n" + navList(point.children, indent: indent + 2) + "\(pad)  "
            }
            out += "</li>\n"
        }
        out += "\(pad)</ol>\n"
        return out
    }

    static func ncx(_ package: EPUBPackage) -> String {
        let esc = EPUBXML.escape
        var playOrder = 0
        func depth(_ points: [EPUBNavPoint]) -> Int {
            points.map { 1 + depth($0.children) }.max() ?? 0
        }
        func navPoints(_ points: [EPUBNavPoint], indent: Int) -> String {
            let pad = String(repeating: "  ", count: indent)
            var out = ""
            for point in points {
                playOrder += 1
                out += "\(pad)<navPoint id=\"np\(playOrder)\" playOrder=\"\(playOrder)\">\n"
                out += "\(pad)  <navLabel><text>\(esc(point.title))</text></navLabel>\n"
                out += "\(pad)  <content src=\"\(esc(point.href))\"/>\n"
                out += navPoints(point.children, indent: indent + 1)
                out += "\(pad)</navPoint>\n"
            }
            return out
        }
        var out = EPUBXML.declaration
        out += "<ncx xmlns=\"http://www.daisy.org/z3986/2005/ncx/\" version=\"2005-1\" xml:lang=\"\(esc(package.metadata.language))\">\n"
        out += "<head>\n"
        out += "  <meta name=\"dtb:uid\" content=\"\(esc(package.metadata.identifier))\"/>\n"
        out += "  <meta name=\"dtb:depth\" content=\"\(max(1, depth(package.toc)))\"/>\n"
        out += "  <meta name=\"dtb:totalPageCount\" content=\"0\"/>\n"
        out += "  <meta name=\"dtb:maxPageNumber\" content=\"0\"/>\n"
        out += "</head>\n"
        out += "<docTitle><text>\(esc(package.metadata.title))</text></docTitle>\n"
        for creator in package.metadata.creators {
            out += "<docAuthor><text>\(esc(creator))</text></docAuthor>\n"
        }
        out += "<navMap>\n"
        out += navPoints(package.toc, indent: 1)
        out += "</navMap>\n</ncx>\n"
        return out
    }
}

enum EPUBWriterError: Error, Equatable {
    case duplicatePath(String)
    case emptyBook
    case imageEncodingFailed
}
