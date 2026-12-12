//
//  KindleTestSupport.swift
//  AidokuTests
//
//  LOCAL PATCH: kindle — helpers for the Kindle export tests: procedurally generated images
//  (no copyrighted material), EPUB entry access and XML well-formedness checks.
//

import CoreGraphics
import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers
import ZIPFoundation
@testable import Aidoku

enum KindleTestSupport {
    // MARK: Images

    /// Draws into an 8-bit sRGB context and returns the image.
    static func makeImage(width: Int, height: Int, draw: (CGContext) -> Void) -> CGImage {
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        draw(context)
        return context.makeImage()!
    }

    /// A grey "manga" page: white background, black frames and grey screentone blocks.
    static func grayPage(width: Int = 900, height: Int = 1300, margin: Int = 0) -> CGImage {
        makeImage(width: width, height: height) { ctx in
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            let inner = CGRect(x: margin, y: margin, width: width - margin * 2, height: height - margin * 2)
            ctx.setFillColor(gray: 0.55, alpha: 1)
            ctx.fill(inner.insetBy(dx: inner.width * 0.1, dy: inner.height * 0.1))
            ctx.setStrokeColor(gray: 0, alpha: 1)
            ctx.setLineWidth(6)
            ctx.stroke(inner.insetBy(dx: 3, dy: 3))
        }
    }

    /// A colour page.
    static func colorPage(width: Int = 900, height: Int = 1300) -> CGImage {
        makeImage(width: width, height: height) { ctx in
            ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            ctx.setFillColor(red: 0.9, green: 0.2, blue: 0.2, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: width / 2, height: height / 2))
            ctx.setFillColor(red: 0.1, green: 0.4, blue: 0.9, alpha: 1)
            ctx.fill(CGRect(x: width / 2, y: height / 2, width: width / 2, height: height / 2))
        }
    }

    /// A wide spread: left half filled red, right half filled blue (so the split order is observable).
    static func spread(width: Int = 1800, height: Int = 1300) -> CGImage {
        makeImage(width: width, height: height) { ctx in
            ctx.setFillColor(red: 0.9, green: 0.1, blue: 0.1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
            ctx.setFillColor(red: 0.1, green: 0.1, blue: 0.9, alpha: 1)
            ctx.fill(CGRect(x: width / 2, y: 0, width: width - width / 2, height: height))
        }
    }

    /// A colour page of random noise: compresses badly, so books get big quickly.
    static func noisePage(width: Int = 400, height: Int = 600, seed: UInt64) -> CGImage {
        var state = seed &* 6364136223846793005 &+ 1442695040888963407
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for index in stride(from: 0, to: bytes.count, by: 4) {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            bytes[index] = UInt8(truncatingIfNeeded: state >> 24)
            bytes[index + 1] = UInt8(truncatingIfNeeded: state >> 32)
            bytes[index + 2] = UInt8(truncatingIfNeeded: state >> 40)
            bytes[index + 3] = 255
        }
        let provider = CGDataProvider(data: Data(bytes) as CFData)!
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )!
    }

    static func encode(_ image: CGImage, type: UTType, quality: Double = 0.9) -> Data {
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data as CFMutableData, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        CGImageDestinationFinalize(destination)
        return data as Data
    }

    /// Colour model and pixel size of an encoded image.
    static func inspect(_ data: Data) -> (colorModel: String, width: Int, height: Int) { // swiftlint:disable:this large_tuple
        let source = CGImageSourceCreateWithData(data as CFData, nil)!
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        return (
            properties[kCGImagePropertyColorModel] as? String ?? "",
            properties[kCGImagePropertyPixelWidth] as? Int ?? 0,
            properties[kCGImagePropertyPixelHeight] as? Int ?? 0
        )
    }

    /// RGB of a pixel (x, y from the top-left) in an encoded image.
    static func pixel(_ data: Data, x: Int, y: Int) -> (Int, Int, Int) { // swiftlint:disable:this large_tuple
        let source = CGImageSourceCreateWithData(data as CFData, nil)!
        let image = CGImageSourceCreateImageAtIndex(source, 0, nil)!
        let flat = KindleImageProcessor.flatten(image)!
        return flat.rgb(x, y)
    }

    // MARK: EPUB

    static func temporaryURL(_ name: String = UUID().uuidString, ext: String = "epub") -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("\(name).\(ext)")
    }

    static func entries(_ url: URL) throws -> [String] {
        try Archive(url: url, accessMode: .read).map(\.path)
    }

    static func string(_ url: URL, _ path: String) throws -> String {
        let archive = try Archive(url: url, accessMode: .read)
        guard let entry = archive[path] else { throw CocoaError(.fileNoSuchFile) }
        var data = Data()
        _ = try archive.extract(entry) { data.append($0) }
        return String(bytes: data, encoding: .utf8) ?? ""
    }

    static func isWellFormedXML(_ string: String) -> Bool {
        let parser = XMLParser(data: Data(string.utf8))
        return parser.parse()
    }

    /// Every XML-ish entry of the book must parse.
    static func malformedEntries(_ url: URL) throws -> [String] {
        try entries(url)
            .filter { $0.hasSuffix(".xhtml") || $0.hasSuffix(".opf") || $0.hasSuffix(".ncx") || $0.hasSuffix(".xml") }
            .filter { !isWellFormedXML(try string(url, $0)) }
    }

    /// `href`s of manifest items, and `idref`s of the spine, from an OPF document.
    static func manifestAndSpine(_ opf: String) -> (hrefs: [String: String], spine: [String]) {
        final class Delegate: NSObject, XMLParserDelegate {
            var hrefs: [String: String] = [:]
            var spine: [String] = []
            func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                        qualifiedName: String?, attributes: [String: String] = [:]) {
                if name == "item", let id = attributes["id"], let href = attributes["href"] { hrefs[id] = href }
                if name == "itemref", let idref = attributes["idref"] { spine.append(idref) }
            }
        }
        let delegate = Delegate()
        let parser = XMLParser(data: Data(opf.utf8))
        parser.delegate = delegate
        parser.parse()
        return (delegate.hrefs, delegate.spine)
    }

    static let metadata = EPUBMetadata(
        identifier: "urn:uuid:\(EPUBXML.uuidV5(name: "aidoku-test"))",
        title: "测试书 <A & B>",
        creators: ["作者"],
        language: "zh-CN"
    )
}
