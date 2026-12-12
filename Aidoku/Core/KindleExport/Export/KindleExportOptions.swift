//
//  KindleExportOptions.swift
//  Aidoku
//
//  LOCAL PATCH: kindle — the settings an export runs with, captured once when it starts.
//

import Foundation

struct KindleExportOptions: Sendable {
    var device: KindleDevicePreset = .default
    var maxMailBytes = 25 * 1000 * 1000

    // comics
    var colorMode: KindleImageOptions.ColorMode = .auto
    var colorQuality = 0.75
    var cropBorders = true
    var widePages: KindleImageOptions.WidePageMode = .split

    // novels
    var writingMode: NovelWritingMode = .horizontal
    var paragraphStyle: NovelParagraphStyle = .indent
    var dedupeTitle = true
    var punctuationFix = false
    var includeInfoPage = true
    var includeTocPage = true
    var fetchRemoteImages = true
    var splitBySourceVolume = true
    var maxChaptersPerBook = 0

    /// EPUB bytes per book.
    var bookBudget: Int { KindleVolumePlanner.budget(mailLimit: maxMailBytes) }

    static func current() -> KindleExportOptions {
        let settings = AppSettings.kindle
        var options = KindleExportOptions()
        options.device = settings.devicePreset
        // Gmail's 25MB is decimal megabytes of the encoded mail
        options.maxMailBytes = min(50, max(5, settings.maxMailMegabytes.get())) * 1000 * 1000
        options.colorMode = settings.colorMode.get()
        options.colorQuality = min(0.95, max(0.4, settings.colorQuality.get()))
        options.cropBorders = settings.cropBorders.get()
        options.widePages = settings.widePages.get()
        options.writingMode = settings.novelWritingMode.get()
        options.paragraphStyle = settings.novelParagraphStyle.get()
        options.dedupeTitle = settings.novelDedupeTitle.get()
        options.punctuationFix = settings.novelPunctuationFix.get()
        options.includeInfoPage = settings.novelInfoPage.get()
        options.includeTocPage = settings.novelTocPage.get()
        options.fetchRemoteImages = settings.novelFetchRemoteImages.get()
        options.splitBySourceVolume = settings.novelSplitBySourceVolume.get()
        options.maxChaptersPerBook = max(0, settings.novelMaxChaptersPerBook.get())
        return options
    }

    func comicImageOptions(rightToLeft: Bool) -> KindleImageOptions {
        var options = KindleImageOptions.comic(device: device, rightToLeft: rightToLeft)
        if device.isColor {
            options.colorMode = colorMode
        }
        options.colorQuality = colorQuality
        options.cropBorders = cropBorders
        options.widePages = widePages
        return options
    }

    var illustrationOptions: KindleImageOptions {
        var options = KindleImageOptions.illustration(device: device)
        if !device.isColor {
            options.colorMode = .grayscale
        } else if colorMode == .grayscale {
            options.colorMode = .grayscale
        }
        return options
    }
}
