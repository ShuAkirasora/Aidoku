//
//  KindleTextCoverRenderer.swift
//  Aidoku
//
//  LOCAL PATCH: kindle — a plain typographic cover for books without cover art, so the
//  Kindle library never shows an empty thumbnail.
//

import UIKit

enum KindleTextCoverRenderer {
    static func render(title: String, author: String?, subtitle: String? = nil, device: KindleDevicePreset) throws -> KindleProcessedImage {
        let size = device.size
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))

            let inset = size.width * 0.1
            UIColor.black.setStroke()
            let frame = UIBezierPath(rect: CGRect(origin: .zero, size: size).insetBy(dx: inset / 2, dy: inset / 2))
            frame.lineWidth = 6
            frame.stroke()

            let centered = NSMutableParagraphStyle()
            centered.alignment = .center
            centered.lineBreakMode = .byWordWrapping
            let textWidth = size.width - inset * 2

            func draw(_ text: String, font: UIFont, top: CGFloat) -> CGFloat {
                let attributed = NSAttributedString(string: text, attributes: [
                    .font: font, .foregroundColor: UIColor.black, .paragraphStyle: centered
                ])
                let bounds = attributed.boundingRect(
                    with: CGSize(width: textWidth, height: .greatestFiniteMagnitude),
                    options: [.usesLineFragmentOrigin, .usesFontLeading],
                    context: nil
                )
                attributed.draw(with: CGRect(x: inset, y: top, width: textWidth, height: ceil(bounds.height)),
                                options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
                return top + ceil(bounds.height)
            }

            var y = size.height * 0.3
            y = draw(title, font: .boldSystemFont(ofSize: size.width * 0.075), top: y)
            if let subtitle, !subtitle.isEmpty {
                y = draw(subtitle, font: .systemFont(ofSize: size.width * 0.045), top: y + size.height * 0.03)
            }
            if let author, !author.isEmpty {
                _ = draw(author, font: .systemFont(ofSize: size.width * 0.05), top: y + size.height * 0.06)
            }
            _ = draw("Aidoku", font: .systemFont(ofSize: size.width * 0.03), top: size.height * 0.86)
        }
        guard let cgImage = image.cgImage else { throw KindleImageError.encodingFailed }
        var options = KindleImageOptions.illustration(device: device)
        options.colorMode = .grayscale
        options.padToTarget = true
        guard let cover = try KindleImageProcessor.process(image: cgImage, options: options).first else {
            throw KindleImageError.encodingFailed
        }
        return cover
    }
}
