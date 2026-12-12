//
//  KindleImageProcessorTests.swift
//  AidokuTests
//
//  LOCAL PATCH: kindle — crop, colour detection, split and scaling of comic pages.
//

import CoreGraphics
import Foundation
import Testing
import UniformTypeIdentifiers
@testable import Aidoku

@Suite struct KindleImageProcessorTests {
    private let comic = KindleImageOptions.comic(device: .colorsoftSignature, rightToLeft: true)

    @Test("Grey page becomes an 8-bit greyscale JPEG padded to the screen")
    func grayPage() throws {
        // stored as an RGB JPEG, like most scans; larger than the screen, so scaled down to it
        let data = KindleTestSupport.encode(KindleTestSupport.grayPage(width: 1800, height: 2600), type: .jpeg)
        let result = try KindleImageProcessor.process(data: data, options: comic)
        #expect(result.count == 1)
        let page = try #require(result.first)
        #expect(!page.isColor)
        let info = KindleTestSupport.inspect(page.data)
        #expect(info.colorModel == "Gray")
        #expect(info.width == 1264 && info.height == 1680)
    }

    @Test("Colour page stays colour")
    func colorPage() throws {
        let data = KindleTestSupport.encode(KindleTestSupport.colorPage(), type: .png)
        let page = try #require(try KindleImageProcessor.process(data: data, options: comic).first)
        #expect(page.isColor)
        #expect(KindleTestSupport.inspect(page.data).colorModel == "RGB")
    }

    @Test("Forced greyscale converts colour pages")
    func forcedGray() throws {
        var options = comic
        options.colorMode = .grayscale
        let data = KindleTestSupport.encode(KindleTestSupport.colorPage(), type: .png)
        let page = try #require(try KindleImageProcessor.process(data: data, options: options).first)
        #expect(!page.isColor)
        #expect(KindleTestSupport.inspect(page.data).colorModel == "Gray")
    }

    @Test("A few coloured pixels do not make a page colourful")
    func smallColorMark() throws {
        let image = KindleTestSupport.makeImage(width: 900, height: 1300) { ctx in
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: 900, height: 1300))
            ctx.setFillColor(gray: 0.3, alpha: 1)
            ctx.fill(CGRect(x: 100, y: 100, width: 700, height: 1100))
            ctx.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
            ctx.fill(CGRect(x: 10, y: 10, width: 40, height: 40)) // ~0.14% of the page
        }
        let flat = try #require(KindleImageProcessor.flatten(image))
        #expect(!KindleImageProcessor.isColorful(flat, in: CGRect(x: 0, y: 0, width: 900, height: 1300)))
    }

    @Test("White margins are cropped before scaling")
    func cropsMargins() throws {
        let image = KindleTestSupport.grayPage(width: 1000, height: 1400, margin: 150)
        let flat = try #require(KindleImageProcessor.flatten(image))
        let rect = try #require(KindleImageProcessor.cropRect(in: flat))
        #expect(abs(rect.minX - 150) <= 8)
        #expect(abs(rect.minY - 150) <= 8)
        #expect(abs(rect.width - 700) <= 16)
        #expect(abs(rect.height - 1100) <= 16)

        // with cropping the content fills more of the screen than without (compared at screen size)
        var comic = comic
        comic.allowUpscale = true
        var noCrop = comic
        noCrop.cropBorders = false
        let data = KindleTestSupport.encode(image, type: .png)
        let cropped = try #require(try KindleImageProcessor.process(data: data, options: comic).first)
        let uncropped = try #require(try KindleImageProcessor.process(data: data, options: noCrop).first)
        // the frame line sits just inside the 40px safe margin only when cropped
        let firstDark = stride(from: 0, to: 120, by: 2).first { KindleTestSupport.pixel(cropped.data, x: 632, y: $0).0 < 200 }
        #expect(firstDark.map { (40...70).contains($0) } == true, "first dark row \(String(describing: firstDark))")
        #expect(KindleTestSupport.pixel(uncropped.data, x: 632, y: 60).0 > 240)
    }

    @Test("Comic pages keep a white safe margin above and below the content")
    func verticalSafeMargin() throws {
        #expect(comic.verticalSafeMargin == 40)
        #expect(!comic.allowUpscale)
        // the frame touches every edge of the source, as in a full-bleed scan
        let data = KindleTestSupport.encode(KindleTestSupport.grayPage(width: 1350, height: 1950), type: .png)
        let page = try #require(try KindleImageProcessor.process(data: data, options: comic).first)
        #expect(page.width == 1264 && page.height == 1680)
        // height-limited fit into 1264×1600, centred: rows 0..<40 and 1640..<1680 stay white
        for x in [300, 632, 960] {
            for y in [2, 20, 34, 1646, 1660, 1677] {
                #expect(KindleTestSupport.pixel(page.data, x: x, y: y).0 > 235, "x \(x) y \(y)")
            }
            // the frame lines are still drawn, just inside the margin
            #expect(KindleTestSupport.pixel(page.data, x: x, y: 42).0 < 100, "top frame at x \(x)")
            #expect(KindleTestSupport.pixel(page.data, x: x, y: 1637).0 < 100, "bottom frame at x \(x)")
        }
        // the aspect ratio is kept: 1350×1950 scaled by 1600/1950 → 1108 wide
        let leftFrame = KindleTestSupport.pixel(page.data, x: 80, y: 840)
        let outside = KindleTestSupport.pixel(page.data, x: 70, y: 840)
        #expect(leftFrame.0 < 100)
        #expect(outside.0 > 235)

        // without padding (illustrations) no margin is added
        var unpadded = comic
        unpadded.padToTarget = false
        let fitted = try #require(try KindleImageProcessor.process(data: data, options: unpadded).first)
        #expect(fitted.height == 1680)
    }

    @Test("Small pages are not enlarged: a smaller canvas of the screen's shape with the margin scaled along")
    func smallPageNotUpscaled() throws {
        // 600×900 is smaller than the 1264×1600 content box: scale would be 1600/900 ≈ 1.78
        let data = KindleTestSupport.encode(KindleTestSupport.grayPage(width: 600, height: 900), type: .png)
        // no border cropping, so the picture keeps exactly 600×900 (cropping has its own test)
        var options = comic
        options.cropBorders = false
        #expect(!options.allowUpscale)
        let page = try #require(try KindleImageProcessor.process(data: data, options: options).first)
        let scale: Double = 1600 / 900
        #expect(page.width == Int((1264 / scale).rounded()))
        #expect(page.height == Int((1680 / scale).rounded()))
        // same shape as the screen, so the reader fills the screen without borders
        #expect(abs(Double(page.width) / Double(page.height) - 1264 / Double(1680)) < 0.002)
        // the picture is kept at its own size (900 rows) and the margin shrinks with the canvas (40 / 1.78 ≈ 22)
        let margin = 40 / scale
        #expect(abs(Double(page.height) - 900 - 2 * margin) <= 1)
        for y in [1, 10, 16, page.height - 16, page.height - 2] {
            #expect(KindleTestSupport.pixel(page.data, x: page.width / 2, y: y).0 > 235, "row \(y)")
        }
        #expect(KindleTestSupport.pixel(page.data, x: page.width / 2, y: Int(margin.rounded()) + 2).0 < 100)

        // a smaller file than the enlarged page would be
        var upscaled = options
        upscaled.allowUpscale = true
        let big = try #require(try KindleImageProcessor.process(data: data, options: upscaled).first)
        #expect(big.width == 1264 && big.height == 1680)
        #expect(page.data.count < big.data.count)
    }

    @Test("Safe margin scales with the device height")
    func safeMarginPerDevice() {
        #expect(KindleImageOptions.comic(device: .scribe, rightToLeft: true).verticalSafeMargin == 59)
        #expect(KindleImageOptions.comic(device: .basic2022, rightToLeft: true).verticalSafeMargin == 34)
        #expect(KindleImageOptions.illustration(device: .colorsoftSignature).verticalSafeMargin == 0)
    }

    @Test("Blank and nearly blank pages are not cropped")
    func blankPage() throws {
        let blank = KindleTestSupport.makeImage(width: 400, height: 600) { ctx in
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: 400, height: 600))
            ctx.setFillColor(gray: 0, alpha: 1)
            ctx.fill(CGRect(x: 190, y: 290, width: 20, height: 20))
        }
        let flat = try #require(KindleImageProcessor.flatten(blank))
        #expect(KindleImageProcessor.cropRect(in: flat) == nil)
    }

    @Test("Spreads split right half first when reading right-to-left")
    func splitRightToLeft() throws {
        let data = KindleTestSupport.encode(KindleTestSupport.spread(), type: .png)
        let pages = try KindleImageProcessor.process(data: data, options: comic)
        #expect(pages.count == 2)
        let first = KindleTestSupport.pixel(pages[0].data, x: 632, y: 840)
        let second = KindleTestSupport.pixel(pages[1].data, x: 632, y: 840)
        #expect(first.2 > 150 && first.0 < 100) // blue (right half)
        #expect(second.0 > 150 && second.2 < 100) // red (left half)
    }

    @Test("Spreads split left half first when reading left-to-right")
    func splitLeftToRight() throws {
        var options = comic
        options.rightToLeft = false
        let data = KindleTestSupport.encode(KindleTestSupport.spread(), type: .png)
        let pages = try KindleImageProcessor.process(data: data, options: options)
        #expect(pages.count == 2)
        #expect(KindleTestSupport.pixel(pages[0].data, x: 632, y: 840).0 > 150)
    }

    @Test("Keep and rotate modes produce a single page")
    func keepAndRotate() throws {
        let data = KindleTestSupport.encode(KindleTestSupport.spread(), type: .png)
        var options = comic
        options.widePages = .keep
        #expect(try KindleImageProcessor.process(data: data, options: options).count == 1)
        options.widePages = .rotate
        let rotated = try #require(try KindleImageProcessor.process(data: data, options: options).first)
        // rotated clockwise: the left (red) half ends up at the top
        #expect(KindleTestSupport.pixel(rotated.data, x: 632, y: 400).0 > 150)
        #expect(KindleTestSupport.pixel(rotated.data, x: 632, y: 1300).2 > 150)
    }

    @Test("Illustrations are fitted without padding or upscaling")
    func illustration() throws {
        let options = KindleImageOptions.illustration(device: .colorsoftSignature)
        let small = KindleTestSupport.encode(KindleTestSupport.colorPage(width: 600, height: 400), type: .png)
        let image = try #require(try KindleImageProcessor.process(data: small, options: options).first)
        #expect(image.width == 600 && image.height == 400)

        let large = KindleTestSupport.encode(KindleTestSupport.colorPage(width: 3000, height: 2000), type: .jpeg)
        let fitted = try #require(try KindleImageProcessor.process(data: large, options: options).first)
        #expect(fitted.width == 1264)
        #expect(fitted.height == 843)
    }

    @Test("Transparent PNG is flattened on white")
    func transparency() throws {
        let image = KindleTestSupport.makeImage(width: 300, height: 400) { ctx in
            ctx.clear(CGRect(x: 0, y: 0, width: 300, height: 400))
            ctx.setFillColor(gray: 0, alpha: 1)
            ctx.fill(CGRect(x: 100, y: 100, width: 100, height: 200))
        }
        var options = KindleImageOptions.illustration(device: .colorsoftSignature)
        options.cropBorders = false
        let page = try #require(try KindleImageProcessor.process(data: KindleTestSupport.encode(image, type: .png), options: options).first)
        #expect(KindleTestSupport.pixel(page.data, x: 5, y: 5).0 > 240)
    }

    @Test("Unreadable data throws")
    func unreadable() {
        #expect(throws: KindleImageError.unreadable) {
            try KindleImageProcessor.process(data: Data("not an image".utf8), options: comic)
        }
    }
}
