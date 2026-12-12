//
//  KindleSettings.swift
//  Aidoku
//
//  LOCAL PATCH: kindle — settings of the Send to Kindle export. The SMTP password is not stored
//  here but in the keychain (see `KindleCredentials`).
//

import Foundation

enum KindleSMTPSecurity: String, CaseIterable, Sendable, Codable, SettingsValue {
    /// TLS from the first byte (port 465).
    case implicitTLS = "tls"
    /// Plain connection upgraded with STARTTLS (port 587).
    case startTLS = "starttls"
}

enum KindleReadingDirection: String, CaseIterable, Sendable, SettingsValue {
    /// Follow the reader's reading mode of the series; right-to-left when unknown.
    case auto
    case rightToLeft = "rtl"
    case leftToRight = "ltr"
}

enum KindleContentPreference: String, CaseIterable, Sendable, Codable, SettingsValue {
    case auto
    case comic
    case novel
}

extension KindleImageOptions.ColorMode: SettingsValue {}
extension KindleImageOptions.WidePageMode: SettingsValue {}
extension NovelWritingMode: SettingsValue {}
extension NovelParagraphStyle: SettingsValue {}

struct KindleSettings: Sendable {
    var keys: [any SettingsDefault] {
        [
            kindleAddress, smtpHost, smtpPort, smtpSecurity, smtpUsername, fromAddress, device,
            maxMailMegabytes, notifyOnFinish, contentPreference,
            readingDirection, colorMode, colorQuality, cropBorders, widePages,
            novelWritingMode, novelParagraphStyle, novelDedupeTitle, novelPunctuationFix,
            novelInfoPage, novelTocPage, novelFetchRemoteImages, novelSplitBySourceVolume, novelMaxChaptersPerBook
        ]
    }

    // MARK: Mail
    let kindleAddress = SettingsKey<String>("Kindle.kindleAddress", default: "")
    let smtpHost = SettingsKey<String>("Kindle.smtpHost", default: "smtp.gmail.com")
    let smtpPort = SettingsKey<Int>("Kindle.smtpPort", default: 465)
    let smtpSecurity = SettingsKey<KindleSMTPSecurity>("Kindle.smtpSecurity", default: .implicitTLS)
    let smtpUsername = SettingsKey<String>("Kindle.smtpUsername", default: "")
    /// Sender address; the user name is used when empty.
    let fromAddress = SettingsKey<String>("Kindle.fromAddress", default: "")
    /// Size limit of one mail after encoding, in MB (Gmail: 25).
    let maxMailMegabytes = SettingsKey<Int>("Kindle.maxMailMegabytes", default: 25)
    let notifyOnFinish = SettingsKey<Bool>("Kindle.notifyOnFinish", default: true)

    // MARK: Device and content
    let device = SettingsKey<String>("Kindle.device", default: KindleDevicePreset.default.id)
    let contentPreference = SettingsKey<KindleContentPreference>("Kindle.contentPreference", default: .auto)

    // MARK: Comics
    let readingDirection = SettingsKey<KindleReadingDirection>("Kindle.readingDirection", default: .auto)
    let colorMode = SettingsKey<KindleImageOptions.ColorMode>("Kindle.colorMode", default: .auto)
    let colorQuality = SettingsKey<Double>("Kindle.colorQuality", default: 0.75)
    let cropBorders = SettingsKey<Bool>("Kindle.cropBorders", default: true)
    let widePages = SettingsKey<KindleImageOptions.WidePageMode>("Kindle.widePages", default: .split)

    // MARK: Novels
    let novelWritingMode = SettingsKey<NovelWritingMode>("Kindle.novelWritingMode", default: .horizontal)
    let novelParagraphStyle = SettingsKey<NovelParagraphStyle>("Kindle.novelParagraphStyle", default: .indent)
    let novelDedupeTitle = SettingsKey<Bool>("Kindle.novelDedupeTitle", default: true)
    let novelPunctuationFix = SettingsKey<Bool>("Kindle.novelPunctuationFix", default: false)
    let novelInfoPage = SettingsKey<Bool>("Kindle.novelInfoPage", default: true)
    let novelTocPage = SettingsKey<Bool>("Kindle.novelTocPage", default: true)
    let novelFetchRemoteImages = SettingsKey<Bool>("Kindle.novelFetchRemoteImages", default: true)
    let novelSplitBySourceVolume = SettingsKey<Bool>("Kindle.novelSplitBySourceVolume", default: true)
    /// 0 = no limit besides the mail size.
    let novelMaxChaptersPerBook = SettingsKey<Int>("Kindle.novelMaxChaptersPerBook", default: 0)

    var devicePreset: KindleDevicePreset {
        let id = device.get()
        return KindleDevicePreset.all.first { $0.id == id } ?? .default
    }
}
