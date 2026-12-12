//
//  KindleSettingsView.swift
//  Aidoku
//
//  LOCAL PATCH: kindle — Settings → Kindle: mail account (password in the keychain), Kindle
//  address, connection test, device and conversion options, and the jobs list.
//

import SwiftUI

private let kindleSettings = AppSettings.kindle

struct KindleSettingsView: View {
    @ObservedObject private var center = KindleExportCenter.shared

    @AppStorage(kindleSettings.kindleAddress.key) private var kindleAddress = kindleSettings.kindleAddress.defaultValue
    @AppStorage(kindleSettings.smtpHost.key) private var smtpHost = kindleSettings.smtpHost.defaultValue
    @AppStorage(kindleSettings.smtpPort.key) private var smtpPort = kindleSettings.smtpPort.defaultValue
    @AppStorage(kindleSettings.smtpSecurity.key) private var smtpSecurity = kindleSettings.smtpSecurity.defaultValue
    @AppStorage(kindleSettings.smtpUsername.key) private var smtpUsername = kindleSettings.smtpUsername.defaultValue
    @AppStorage(kindleSettings.fromAddress.key) private var fromAddress = kindleSettings.fromAddress.defaultValue
    @AppStorage(kindleSettings.maxMailMegabytes.key) private var maxMailMegabytes = kindleSettings.maxMailMegabytes.defaultValue
    @AppStorage(kindleSettings.notifyOnFinish.key) private var notifyOnFinish = kindleSettings.notifyOnFinish.defaultValue
    @AppStorage(kindleSettings.device.key) private var device = kindleSettings.device.defaultValue
    @AppStorage(kindleSettings.contentPreference.key) private var contentPreference = kindleSettings.contentPreference.defaultValue

    @AppStorage(kindleSettings.readingDirection.key) private var readingDirection = kindleSettings.readingDirection.defaultValue
    @AppStorage(kindleSettings.colorMode.key) private var colorMode = kindleSettings.colorMode.defaultValue
    @AppStorage(kindleSettings.colorQuality.key) private var colorQuality = kindleSettings.colorQuality.defaultValue
    @AppStorage(kindleSettings.cropBorders.key) private var cropBorders = kindleSettings.cropBorders.defaultValue
    @AppStorage(kindleSettings.widePages.key) private var widePages = kindleSettings.widePages.defaultValue

    @AppStorage(kindleSettings.novelWritingMode.key) private var novelWritingMode = kindleSettings.novelWritingMode.defaultValue
    @AppStorage(kindleSettings.novelParagraphStyle.key) private var novelParagraphStyle = kindleSettings.novelParagraphStyle.defaultValue
    @AppStorage(kindleSettings.novelDedupeTitle.key) private var novelDedupeTitle = kindleSettings.novelDedupeTitle.defaultValue
    @AppStorage(kindleSettings.novelPunctuationFix.key) private var novelPunctuationFix = kindleSettings.novelPunctuationFix.defaultValue
    @AppStorage(kindleSettings.novelInfoPage.key) private var novelInfoPage = kindleSettings.novelInfoPage.defaultValue
    @AppStorage(kindleSettings.novelTocPage.key) private var novelTocPage = kindleSettings.novelTocPage.defaultValue
    @AppStorage(kindleSettings.novelFetchRemoteImages.key) private var novelFetchRemoteImages = kindleSettings.novelFetchRemoteImages.defaultValue
    @AppStorage(kindleSettings.novelSplitBySourceVolume.key)
    private var novelSplitBySourceVolume = kindleSettings.novelSplitBySourceVolume.defaultValue
    @AppStorage(kindleSettings.novelMaxChaptersPerBook.key) private var novelMaxChaptersPerBook = kindleSettings.novelMaxChaptersPerBook.defaultValue

    @State private var password = ""
    @State private var passwordSaved = false
    @State private var testing = false
    @State private var testResult: (success: Bool, message: String)?

    private struct Preset: Identifiable, Hashable {
        let id: String
        let name: String
        let host: String
        let port: Int
        let security: KindleSMTPSecurity
    }

    private static let presets: [Preset] = [
        .init(id: "gmail", name: "Gmail", host: "smtp.gmail.com", port: 465, security: .implicitTLS),
        .init(id: "icloud", name: "iCloud", host: "smtp.mail.me.com", port: 587, security: .startTLS),
        .init(id: "qq", name: "QQ", host: "smtp.qq.com", port: 465, security: .implicitTLS),
        .init(id: "163", name: "163", host: "smtp.163.com", port: 465, security: .implicitTLS)
    ]

    private var presetSelection: Binding<String> {
        Binding(
            get: {
                Self.presets.first { $0.host == smtpHost && $0.port == smtpPort && $0.security == smtpSecurity }?.id ?? "custom"
            },
            set: { id in
                guard let preset = Self.presets.first(where: { $0.id == id }) else { return }
                smtpHost = preset.host
                smtpPort = preset.port
                smtpSecurity = preset.security
            }
        )
    }

    private var selectedDevice: KindleDevicePreset {
        KindleDevicePreset.all.first { $0.id == device } ?? .default
    }

    private static func text(_ key: String) -> String { KindleL10n.string(key) }

    var body: some View {
        List {
            jobsSection
            kindleSection
            accountSection
            testSection
            comicSection
            novelSection
            generalSection
            helpSection
        }
        .navigationTitle("Kindle")
        .onAppear {
            password = KindleCredentials.password ?? ""
            passwordSaved = !password.isEmpty
        }
    }

    // MARK: Sections

    private var jobsSection: some View {
        Section {
            NavigationLink(destination: KindleJobsView()) {
                HStack {
                    Text(Self.text("KINDLE_JOBS"))
                    Spacer()
                    let active = center.jobs.filter(\.status.isActive).count
                    if active > 0 {
                        Text(KindleL10n.format("KINDLE_ACTIVE_COUNT", active))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var kindleSection: some View {
        Section {
            TextField(Self.text("KINDLE_ADDRESS_PLACEHOLDER"), text: $kindleAddress)
                .keyboardType(.emailAddress)
                .textContentType(.emailAddress)
                .textInputAutocapitalization(.never)
                .disableAutocorrection(true)
            Picker(Self.text("KINDLE_DEVICE"), selection: $device) {
                ForEach(KindleDevicePreset.all) { preset in
                    Text(preset.name).tag(preset.id)
                }
            }
        } header: {
            Text(Self.text("KINDLE_ADDRESS"))
        } footer: {
            Text(Self.text("KINDLE_ADDRESS_FOOTER"))
        }
    }

    private var accountSection: some View {
        Section {
            Picker(Self.text("KINDLE_SMTP_SERVICE"), selection: presetSelection) {
                ForEach(Self.presets) { preset in
                    Text(preset.name).tag(preset.id)
                }
                Text(Self.text("KINDLE_SMTP_CUSTOM")).tag("custom")
            }
            if presetSelection.wrappedValue == "custom" {
                TextField(Self.text("KINDLE_SMTP_HOST"), text: $smtpHost)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .disableAutocorrection(true)
                Stepper(value: $smtpPort, in: 1...65535) {
                    HStack {
                        Text(Self.text("KINDLE_SMTP_PORT"))
                        Spacer()
                        TextField("", value: $smtpPort, format: .number.grouping(.never))
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .frame(maxWidth: 80)
                    }
                }
                Picker(Self.text("KINDLE_SMTP_SECURITY"), selection: $smtpSecurity) {
                    Text("SSL/TLS").tag(KindleSMTPSecurity.implicitTLS)
                    Text("STARTTLS").tag(KindleSMTPSecurity.startTLS)
                }
            }
            TextField(Self.text("KINDLE_SMTP_USERNAME"), text: $smtpUsername)
                .keyboardType(.emailAddress)
                .textContentType(.username)
                .textInputAutocapitalization(.never)
                .disableAutocorrection(true)
            HStack {
                SecureField(Self.text("KINDLE_SMTP_PASSWORD"), text: $password)
                    .textContentType(.password)
                    .onChange(of: password) { newValue in
                        do {
                            try KindleCredentials.setPassword(newValue)
                            passwordSaved = !newValue.trimmingCharacters(in: .whitespaces).isEmpty
                        } catch {
                            passwordSaved = false
                        }
                    }
                if passwordSaved {
                    Image(systemName: "lock.fill")
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(Self.text("KINDLE_PASSWORD_SAVED"))
                }
            }
            TextField(Self.text("KINDLE_FROM_ADDRESS_PLACEHOLDER"), text: $fromAddress)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .disableAutocorrection(true)
        } header: {
            Text(Self.text("KINDLE_ACCOUNT"))
        } footer: {
            Text(Self.text("KINDLE_ACCOUNT_FOOTER"))
        }
    }

    private var testSection: some View {
        Section {
            Button {
                runTest(sendMail: false)
            } label: {
                Text(Self.text("KINDLE_TEST_CONNECTION"))
            }
            .disabled(testing)
            Button {
                runTest(sendMail: true)
            } label: {
                Text(Self.text("KINDLE_TEST_MAIL"))
            }
            .disabled(testing)
            if testing {
                HStack {
                    ProgressView()
                    Text(Self.text("KINDLE_TESTING"))
                        .foregroundStyle(.secondary)
                }
            } else if let testResult {
                Label(testResult.message, systemImage: testResult.success ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(testResult.success ? Color.green : Color.red)
            }
        } footer: {
            Text(Self.text("KINDLE_TEST_FOOTER"))
        }
    }

    private var comicSection: some View {
        Section {
            Picker(Self.text("KINDLE_READING_DIRECTION"), selection: $readingDirection) {
                Text(Self.text("KINDLE_DIRECTION_AUTO")).tag(KindleReadingDirection.auto)
                Text(Self.text("KINDLE_DIRECTION_RTL")).tag(KindleReadingDirection.rightToLeft)
                Text(Self.text("KINDLE_DIRECTION_LTR")).tag(KindleReadingDirection.leftToRight)
            }
            if selectedDevice.isColor {
                Picker(Self.text("KINDLE_COLOR_MODE"), selection: $colorMode) {
                    Text(Self.text("KINDLE_COLOR_AUTO")).tag(KindleImageOptions.ColorMode.auto)
                    Text(Self.text("KINDLE_COLOR_GRAY")).tag(KindleImageOptions.ColorMode.grayscale)
                    Text(Self.text("KINDLE_COLOR_COLOR")).tag(KindleImageOptions.ColorMode.color)
                }
                VStack(alignment: .leading) {
                    Text(KindleL10n.format("KINDLE_COLOR_QUALITY", Int((colorQuality * 100).rounded())))
                    Slider(value: $colorQuality, in: 0.5...0.95, step: 0.05)
                }
            }
            Toggle(Self.text("KINDLE_CROP_BORDERS"), isOn: $cropBorders)
            Picker(Self.text("KINDLE_WIDE_PAGES"), selection: $widePages) {
                Text(Self.text("KINDLE_WIDE_SPLIT")).tag(KindleImageOptions.WidePageMode.split)
                Text(Self.text("KINDLE_WIDE_ROTATE")).tag(KindleImageOptions.WidePageMode.rotate)
                Text(Self.text("KINDLE_WIDE_KEEP")).tag(KindleImageOptions.WidePageMode.keep)
            }
        } header: {
            Text(Self.text("KINDLE_COMICS"))
        } footer: {
            Text(Self.text("KINDLE_COMICS_FOOTER"))
        }
    }

    private var novelSection: some View {
        Section {
            Picker(Self.text("KINDLE_WRITING_MODE"), selection: $novelWritingMode) {
                Text(Self.text("KINDLE_WRITING_HORIZONTAL")).tag(NovelWritingMode.horizontal)
                Text(Self.text("KINDLE_WRITING_VERTICAL")).tag(NovelWritingMode.vertical)
            }
            Picker(Self.text("KINDLE_PARAGRAPH_STYLE"), selection: $novelParagraphStyle) {
                Text(Self.text("KINDLE_PARAGRAPH_INDENT")).tag(NovelParagraphStyle.indent)
                Text(Self.text("KINDLE_PARAGRAPH_SPACED")).tag(NovelParagraphStyle.spaced)
            }
            Toggle(Self.text("KINDLE_DEDUPE_TITLE"), isOn: $novelDedupeTitle)
            Toggle(Self.text("KINDLE_PUNCTUATION_FIX"), isOn: $novelPunctuationFix)
            Toggle(Self.text("KINDLE_INFO_PAGE"), isOn: $novelInfoPage)
            Toggle(Self.text("KINDLE_TOC_PAGE"), isOn: $novelTocPage)
            Toggle(Self.text("KINDLE_FETCH_IMAGES"), isOn: $novelFetchRemoteImages)
            Toggle(Self.text("KINDLE_SPLIT_VOLUMES"), isOn: $novelSplitBySourceVolume)
            Stepper(value: $novelMaxChaptersPerBook, in: 0...2000, step: 50) {
                HStack {
                    Text(Self.text("KINDLE_MAX_CHAPTERS"))
                    Spacer()
                    Text(novelMaxChaptersPerBook == 0 ? Self.text("KINDLE_UNLIMITED") : "\(novelMaxChaptersPerBook)")
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text(Self.text("KINDLE_NOVELS"))
        } footer: {
            Text(Self.text("KINDLE_NOVELS_FOOTER"))
        }
    }

    private var generalSection: some View {
        Section {
            Picker(Self.text("KINDLE_CONTENT_TYPE"), selection: $contentPreference) {
                Text(Self.text("KINDLE_CONTENT_AUTO")).tag(KindleContentPreference.auto)
                Text(Self.text("KINDLE_KIND_COMIC")).tag(KindleContentPreference.comic)
                Text(Self.text("KINDLE_KIND_NOVEL")).tag(KindleContentPreference.novel)
            }
            Stepper(value: $maxMailMegabytes, in: 5...50) {
                HStack {
                    Text(Self.text("KINDLE_MAX_MAIL_SIZE"))
                    Spacer()
                    Text("\(maxMailMegabytes) MB")
                        .foregroundStyle(.secondary)
                }
            }
            Toggle(Self.text("KINDLE_NOTIFY"), isOn: $notifyOnFinish)
        } header: {
            Text(Self.text("KINDLE_GENERAL"))
        } footer: {
            Text(Self.text("KINDLE_GENERAL_FOOTER"))
        }
    }

    private var helpSection: some View {
        Section {
            Text(Self.text("KINDLE_HELP"))
                .font(.footnote)
                .foregroundStyle(.secondary)
        } header: {
            Text(Self.text("KINDLE_HELP_TITLE"))
        }
    }

    // MARK: Actions

    private func runTest(sendMail: Bool) {
        testing = true
        testResult = nil
        Task {
            let result: (Bool, String)
            do {
                let configuration = try KindleMailConfiguration.current()
                let work = FileManager.default.temporaryDirectory.appendingPathComponent("KindleExportTest", isDirectory: true)
                if sendMail {
                    try await KindleMailer.sendTestMail(configuration, to: configuration.from, workDirectory: work)
                    result = (true, KindleL10n.format("KINDLE_TEST_MAIL_SENT", configuration.from))
                } else {
                    try await KindleMailer.testConnection(configuration)
                    result = (true, Self.text("KINDLE_TEST_OK"))
                }
            } catch {
                result = (false, KindleErrorMessages.message(for: error))
            }
            testResult = result
            testing = false
        }
    }
}
