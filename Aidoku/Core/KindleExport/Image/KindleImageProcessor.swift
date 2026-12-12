//
//  KindleImageProcessor.swift
//  Aidoku
//
//  LOCAL PATCH: kindle — page / illustration pipeline:
//  downsampled decode → flatten on white → auto-crop borders → per-page colour detection
//  → wide-page split → aspect-fit into the device box → 8-bit grey or colour JPEG.
//

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct KindleImageOptions: Sendable {
    enum ColorMode: String, Sendable, Hashable {
        /// Detect per page: grey/black-and-white pages become 8-bit grey, colour pages stay colour.
        case auto
        case grayscale
        case color
    }

    enum WidePageMode: String, Sendable, Hashable {
        /// Split into two pages (right half first when reading right-to-left).
        case split
        /// Rotate 90° clockwise to fill the portrait screen.
        case rotate
        /// Fit as is.
        case keep
    }

    var targetSize: CGSize
    var colorMode: ColorMode = .auto
    var cropBorders = true
    var widePages: WidePageMode = .split
    var rightToLeft = true
    /// Pad the output with white to the shape of `targetSize` (fixed-layout pages); otherwise output the fitted size.
    var padToTarget = true
    /// Scale small images up to fill the box. When false, a padded page of a small image is a
    /// proportionally smaller canvas of the same shape (margins scaled along), which the reading
    /// system scales up to the screen: same layout, without spending bytes on upscaled pixels.
    var allowUpscale = true
    var colorQuality: Double = 0.75
    var grayQuality: Double = 0.8
    /// Width / height ratio from which a page counts as a double-page spread.
    var wideRatio: Double = 1.2
    /// White space kept above and below the drawn page (pixels, only with `padToTarget`).
    /// Kindle firmware draws its own chrome over and hides a few dozen pixels at the screen edges
    /// of fixed-layout books, so panel borders that touch the edge would be cut off.
    var verticalSafeMargin: Double = 0

    /// Default top / bottom safe margin of fixed-layout comic pages (≈2.4% of a 1680px screen).
    static let comicVerticalSafeMargin: Double = 40

    /// Defaults for fixed-layout comic pages.
    static func comic(device: KindleDevicePreset, rightToLeft: Bool) -> KindleImageOptions {
        KindleImageOptions(
            targetSize: device.size,
            colorMode: device.isColor ? .auto : .grayscale,
            rightToLeft: rightToLeft,
            allowUpscale: false,
            verticalSafeMargin: (comicVerticalSafeMargin * device.size.height / 1680).rounded()
        )
    }

    /// Defaults for novel illustrations: no cropping or splitting, no padding.
    static func illustration(device: KindleDevicePreset, upscale: Bool = false) -> KindleImageOptions {
        KindleImageOptions(
            targetSize: device.size,
            colorMode: device.isColor ? .auto : .grayscale,
            cropBorders: false,
            widePages: .keep,
            padToTarget: false,
            allowUpscale: upscale,
            colorQuality: 0.85,
            grayQuality: 0.85
        )
    }
}

struct KindleProcessedImage: Sendable, Hashable {
    let data: Data
    let width: Int
    let height: Int
    let isColor: Bool
}

enum KindleImageError: Error, Equatable {
    case unreadable
    case encodingFailed
}

enum KindleImageProcessor {
    // MARK: Entry points

    static func process(data: Data, options: KindleImageOptions) throws -> [KindleProcessedImage] {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) else {
            throw KindleImageError.unreadable
        }
        return try process(source: source, options: options)
    }

    static func process(url: URL, options: KindleImageOptions) throws -> [KindleProcessedImage] {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions) else {
            throw KindleImageError.unreadable
        }
        return try process(source: source, options: options)
    }

    static func process(image: CGImage, options: KindleImageOptions) throws -> [KindleProcessedImage] {
        try autoreleasepool {
            guard let flat = flatten(image) else { throw KindleImageError.unreadable }
            return try process(flattened: flat, options: options)
        }
    }

    // MARK: Pipeline

    private static func process(source: CGImageSource, options: KindleImageOptions) throws -> [KindleProcessedImage] {
        try autoreleasepool {
            guard
                let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                let pixelWidth = properties[kCGImagePropertyPixelWidth] as? Int,
                let pixelHeight = properties[kCGImagePropertyPixelHeight] as? Int,
                pixelWidth > 0, pixelHeight > 0
            else {
                throw KindleImageError.unreadable
            }
            let orientation = properties[kCGImagePropertyOrientation] as? UInt32 ?? 1
            let rotated = (5...8).contains(orientation)
            let width = Double(rotated ? pixelHeight : pixelWidth)
            let height = Double(rotated ? pixelWidth : pixelHeight)

            // decode at no more than twice the size the page will finally be shown at
            let target = options.targetSize
            let fit = min(target.width / width, target.height / height)
            let halfFit = min(target.width / (width / 2), target.height / height)
            let decodeScale = min(1, max(fit, halfFit) * 2)
            let maxPixelSize = max(1, Int((max(width, height) * decodeScale).rounded(.up)))

            let thumbnailOptions = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
            ] as [CFString: Any] as CFDictionary
            guard
                let decoded = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions),
                let flat = flatten(decoded)
            else {
                throw KindleImageError.unreadable
            }
            return try process(flattened: flat, options: options)
        }
    }

    private static func process(flattened flat: FlatImage, options: KindleImageOptions) throws -> [KindleProcessedImage] {
        let fullRect = CGRect(x: 0, y: 0, width: flat.width, height: flat.height)
        let contentRect = options.cropBorders ? (cropRect(in: flat) ?? fullRect) : fullRect

        let isColor: Bool = switch options.colorMode {
            case .grayscale: false
            case .color: true
            case .auto: isColorful(flat, in: contentRect)
        }

        var parts: [CGRect] = [contentRect]
        var rotate = false
        if contentRect.width >= contentRect.height * options.wideRatio {
            switch options.widePages {
                case .split:
                    let half = (contentRect.width / 2).rounded(.down)
                    let left = CGRect(x: contentRect.minX, y: contentRect.minY, width: half, height: contentRect.height)
                    let right = CGRect(
                        x: contentRect.minX + half, y: contentRect.minY,
                        width: contentRect.width - half, height: contentRect.height
                    )
                    parts = options.rightToLeft ? [right, left] : [left, right]
                case .rotate:
                    rotate = true
                case .keep:
                    break
            }
        }

        return try parts.map { rect in
            try autoreleasepool {
                guard let cropped = flat.image.cropping(to: rect) else { throw KindleImageError.unreadable }
                return try render(cropped, rotate: rotate, isColor: isColor, options: options)
            }
        }
    }

    private static func render(
        _ image: CGImage,
        rotate: Bool,
        isColor: Bool,
        options: KindleImageOptions
    ) throws -> KindleProcessedImage {
        let sourceWidth = Double(rotate ? image.height : image.width)
        let sourceHeight = Double(rotate ? image.width : image.height)
        var target = options.targetSize
        var margin = options.padToTarget ? max(0, min(options.verticalSafeMargin, target.height / 4)) : 0
        var scale = min(target.width / sourceWidth, (target.height - 2 * margin) / sourceHeight)
        if !options.allowUpscale && scale > 1 {
            if options.padToTarget {
                // shrink the whole page box instead of enlarging the picture
                target = CGSize(width: (target.width / scale).rounded(), height: (target.height / scale).rounded())
                margin /= scale
            }
            scale = 1
        }
        let drawWidth = max(1, min(target.width, (sourceWidth * scale).rounded()))
        let drawHeight = max(1, min(target.height - 2 * margin, (sourceHeight * scale).rounded()))
        let canvasWidth = Int(options.padToTarget ? target.width : drawWidth)
        let canvasHeight = Int(options.padToTarget ? target.height : drawHeight)

        let colorSpace = isColor ? CGColorSpace(name: CGColorSpace.sRGB)! : CGColorSpaceCreateDeviceGray()
        let bitmapInfo = isColor ? CGImageAlphaInfo.noneSkipLast.rawValue : CGImageAlphaInfo.none.rawValue
        guard let context = CGContext(
            data: nil,
            width: canvasWidth,
            height: canvasHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            throw KindleImageError.encodingFailed
        }
        context.interpolationQuality = .high
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: canvasWidth, height: canvasHeight))

        let originX = ((Double(canvasWidth) - drawWidth) / 2).rounded(.down)
        let originY = ((Double(canvasHeight) - drawHeight) / 2).rounded(.down)
        if rotate {
            // rotate 90° clockwise: the image's top edge ends up on the right
            context.translateBy(x: originX, y: originY + drawHeight)
            context.rotate(by: -.pi / 2)
            context.draw(image, in: CGRect(x: 0, y: 0, width: drawHeight, height: drawWidth))
        } else {
            context.draw(image, in: CGRect(x: originX, y: originY, width: drawWidth, height: drawHeight))
        }

        guard let output = context.makeImage() else { throw KindleImageError.encodingFailed }
        let quality = isColor ? options.colorQuality : options.grayQuality
        let data = try encodeJPEG(output, quality: quality)
        return KindleProcessedImage(data: data, width: canvasWidth, height: canvasHeight, isColor: isColor)
    }

    static func encodeJPEG(_ image: CGImage, quality: Double) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil
        ) else {
            throw KindleImageError.encodingFailed
        }
        CGImageDestinationAddImage(
            destination, image,
            [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        )
        guard CGImageDestinationFinalize(destination) else { throw KindleImageError.encodingFailed }
        return data as Data
    }

    // MARK: Flattening

    /// An 8-bit RGBX copy of the image composited on white, kept for analysis and cropping.
    struct FlatImage {
        let image: CGImage
        let pixels: [UInt8]
        let width: Int
        let height: Int
        let bytesPerRow: Int

        @inline(__always)
        // swiftlint:disable:next large_tuple
        func rgb(_ x: Int, _ y: Int) -> (Int, Int, Int) {
            let offset = y * bytesPerRow + x * 4
            return (Int(pixels[offset]), Int(pixels[offset + 1]), Int(pixels[offset + 2]))
        }
    }

    static func flatten(_ image: CGImage) -> FlatImage? {
        let width = image.width
        let height = image.height
        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 255, count: bytesPerRow * height)
        let made: CGImage? = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ) else { return nil }
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return context.makeImage()
        }
        guard let made else { return nil }
        return FlatImage(image: made, pixels: pixels, width: width, height: height, bytesPerRow: bytesPerRow)
    }

    // MARK: Analysis

    /// Minimum chroma (max − min channel, 0–255) for a pixel to count as coloured.
    /// JPEG noise on grey scans stays well below this; yellowed paper mostly does too.
    static let chromaThreshold = 40
    /// Share of coloured pixels from which a page counts as a colour page.
    static let colorPixelFraction = 0.008

    /// Whether the region contains a meaningful amount of colour.
    static func isColorful(_ flat: FlatImage, in rect: CGRect) -> Bool {
        let minX = max(0, Int(rect.minX)), maxX = min(flat.width, Int(rect.maxX))
        let minY = max(0, Int(rect.minY)), maxY = min(flat.height, Int(rect.maxY))
        guard maxX > minX, maxY > minY else { return false }
        let area = Double((maxX - minX) * (maxY - minY))
        let step = max(1, Int((area / 250_000).squareRoot()))
        var total = 0
        var colored = 0
        var y = minY
        while y < maxY {
            var x = minX
            while x < maxX {
                let (r, g, b) = flat.rgb(x, y)
                if max(r, g, b) - min(r, g, b) > chromaThreshold {
                    colored += 1
                }
                total += 1
                x += step
            }
            y += step
        }
        return total > 0 && Double(colored) / Double(total) >= colorPixelFraction
    }

    /// The content rectangle after removing uniform white (or black) margins, in flattened-image pixel
    /// coordinates (origin top-left). Returns nil when no margin is found or cropping looks unsafe.
    static func cropRect(in flat: FlatImage) -> CGRect? {
        let width = flat.width, height = flat.height
        guard width >= 16, height >= 16 else { return nil }

        func luma(_ x: Int, _ y: Int) -> Int {
            let (r, g, b) = flat.rgb(x, y)
            return (r * 299 + g * 587 + b * 114) / 1000
        }

        // decide the background from the outermost ring of pixels
        var light = 0, dark = 0, samples = 0
        let ringStep = max(1, (width + height) / 400)
        for x in stride(from: 0, to: width, by: ringStep) {
            for y in [0, height - 1] {
                let l = luma(x, y)
                if l >= 225 { light += 1 } else if l <= 30 { dark += 1 }
                samples += 1
            }
        }
        for y in stride(from: 0, to: height, by: ringStep) {
            for x in [0, width - 1] {
                let l = luma(x, y)
                if l >= 225 { light += 1 } else if l <= 30 { dark += 1 }
                samples += 1
            }
        }
        let background: Int
        if Double(light) >= Double(samples) * 0.85 {
            background = 255
        } else if Double(dark) >= Double(samples) * 0.85 {
            background = 0
        } else {
            return nil
        }

        func isContent(_ x: Int, _ y: Int) -> Bool {
            let (r, g, b) = flat.rgb(x, y)
            let l = (r * 299 + g * 587 + b * 114) / 1000
            return abs(l - background) > 48 || max(r, g, b) - min(r, g, b) > chromaThreshold
        }
        // a line is content when more than ~0.4% of its pixels differ from the background (tolerates specks)
        func rowHasContent(_ y: Int) -> Bool {
            let limit = max(2, width / 250)
            var count = 0
            for x in 0..<width where isContent(x, y) {
                count += 1
                if count > limit { return true }
            }
            return false
        }
        func columnHasContent(_ x: Int, from top: Int, to bottom: Int) -> Bool {
            let limit = max(2, (bottom - top) / 250)
            var count = 0
            for y in top..<bottom where isContent(x, y) {
                count += 1
                if count > limit { return true }
            }
            return false
        }

        var top = 0
        while top < height && !rowHasContent(top) { top += 1 }
        guard top < height else { return nil } // blank page
        var bottom = height - 1
        while bottom > top && !rowHasContent(bottom) { bottom -= 1 }
        var left = 0
        while left < width && !columnHasContent(left, from: top, to: bottom + 1) { left += 1 }
        var right = width - 1
        while right > left && !columnHasContent(right, from: top, to: bottom + 1) { right -= 1 }

        // keep a small margin so line art never touches the screen edge
        let padX = max(2, width / 200), padY = max(2, height / 200)
        let rect = CGRect(
            x: max(0, left - padX),
            y: max(0, top - padY),
            width: min(width, right + padX + 1) - max(0, left - padX),
            height: min(height, bottom + padY + 1) - max(0, top - padY)
        )
        guard rect.width > 0, rect.height > 0 else { return nil }
        // nearly blank pages (a few words in the middle) are left alone
        if rect.width * rect.height < Double(width * height) * 0.2 { return nil }
        // nothing worth cropping
        if rect.width >= Double(width) - 2 && rect.height >= Double(height) - 2 { return nil }
        return rect
    }
}
