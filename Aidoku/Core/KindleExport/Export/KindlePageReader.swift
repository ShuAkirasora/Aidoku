//
//  KindlePageReader.swift
//  Aidoku
//
//  LOCAL PATCH: kindle — reads the pages of a downloaded chapter (a folder or a .cbz) in reading
//  order: images stay on disk until they are processed, text pages are decoded right away.
//

import Foundation
import ZIPFoundation

enum KindleImageLocation: Sendable, Hashable {
    case file(URL)
    case archive(URL, path: String)

    func loadData() throws -> Data {
        switch self {
            case let .file(url):
                return try Data(contentsOf: url)
            case let .archive(url, path):
                let archive = try Archive(url: url, accessMode: .read)
                guard let entry = archive[path] else { throw CocoaError(.fileNoSuchFile) }
                var data = Data()
                _ = try archive.extract(entry, skipCRC32: true) { data.append($0) }
                return data
        }
    }

    var fileName: String {
        switch self {
            case let .file(url): url.lastPathComponent
            case let .archive(_, path): (path as NSString).lastPathComponent
        }
    }
}

enum KindleSourcePage: Sendable, Hashable {
    case image(KindleImageLocation, description: String?)
    case text(String)
}

struct KindleChapterPages: Sendable {
    var pages: [KindleSourcePage]
    var comicInfo: ComicInfo?

    var imageCount: Int {
        pages.reduce(0) { if case .image = $1 { $0 + 1 } else { $0 } }
    }

    var textPages: [String] {
        pages.compactMap { if case let .text(text) = $0 { text } else { nil } }
    }
}

enum KindlePageReader {
    static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "webp", "gif", "heic", "heif", "avif", "jxl", "bmp", "tif", "tiff"]
    static let textExtensions: Set<String> = ["txt", "md", "html", "htm", "xhtml"]

    /// Reads a chapter downloaded to `directory` (or to `directory.cbz`).
    static func read(chapterAt directory: URL) throws -> KindleChapterPages {
        let archiveURL = directory.pathExtension.lowercased() == "cbz" ? directory : directory.appendingPathExtension("cbz")
        if FileManager.default.fileExists(atPath: archiveURL.path) {
            return try read(archive: archiveURL)
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw CocoaError(.fileNoSuchFile)
        }
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        var entries: [Entry] = []
        for file in files {
            entries.append(Entry(name: file.lastPathComponent, load: { try Data(contentsOf: file) }, location: .file(file)))
        }
        var pages = assemble(entries)
        let infoURL = directory.appendingPathComponent("ComicInfo.xml")
        pages.comicInfo = (try? String(contentsOf: infoURL, encoding: .utf8)).flatMap(ComicInfo.load(xmlString:))
        return pages
    }

    static func read(archive url: URL) throws -> KindleChapterPages {
        let archive = try Archive(url: url, accessMode: .read)
        var entries: [Entry] = []
        var comicInfo: ComicInfo?
        for entry in archive where entry.type == .file {
            let path = entry.path
            let load: () throws -> Data = {
                var data = Data()
                _ = try archive.extract(entry, skipCRC32: true) { data.append($0) }
                return data
            }
            if (path as NSString).lastPathComponent.lowercased() == "comicinfo.xml" {
                comicInfo = (try? load()).flatMap { String(bytes: $0, encoding: .utf8) }.flatMap(ComicInfo.load(xmlString:))
                continue
            }
            entries.append(Entry(name: path, load: load, location: .archive(url, path: path)))
        }
        var pages = assemble(entries)
        pages.comicInfo = comicInfo
        return pages
    }

    private struct Entry {
        var name: String
        var load: () throws -> Data
        var location: KindleImageLocation
    }

    private static func assemble(_ entries: [Entry]) -> KindleChapterPages {
        let sorted = entries
            .filter { !($0.name as NSString).lastPathComponent.hasPrefix(".") && !$0.name.contains("__MACOSX") }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

        // descriptions are stored as `NNN.desc.txt` next to page `NNN.*`
        var descriptions: [String: String] = [:]
        for entry in sorted where entry.name.lowercased().hasSuffix(".desc.txt") {
            let stem = String((entry.name as NSString).lastPathComponent.dropLast(".desc.txt".count))
            if let data = try? entry.load(), let text = decodeText(data) {
                descriptions[stem] = text
            }
        }

        var pages: [KindleSourcePage] = []
        for entry in sorted {
            let fileName = (entry.name as NSString).lastPathComponent
            let lower = fileName.lowercased()
            if lower.hasSuffix(".desc.txt") { continue }
            let ext = (lower as NSString).pathExtension
            let stem = (fileName as NSString).deletingPathExtension
            if imageExtensions.contains(ext) {
                pages.append(.image(entry.location, description: descriptions[stem]))
            } else if textExtensions.contains(ext) {
                if let data = try? entry.load(), let text = decodeText(data) {
                    pages.append(.text(text))
                }
            }
        }
        return KindleChapterPages(pages: pages)
    }

    /// UTF-8 (with or without BOM), UTF-16 with BOM, then GB 18030 and Big5 for older Chinese text.
    static func decodeText(_ data: Data) -> String? {
        if data.starts(with: [0xEF, 0xBB, 0xBF]) {
            return String(bytes: data.dropFirst(3), encoding: .utf8)
        }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            return String(bytes: data, encoding: .utf16)
        }
        if let text = String(bytes: data, encoding: .utf8) {
            return text
        }
        for cfEncoding in [CFStringEncodings.GB_18030_2000, .big5_HKSCS_1999] {
            let encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(cfEncoding.rawValue)))
            if let text = String(bytes: data, encoding: encoding) {
                return text
            }
        }
        return String(bytes: data, encoding: .isoLatin1)
    }
}
