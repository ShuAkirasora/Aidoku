//
//  KindleDevicePreset.swift
//  Aidoku
//
//  LOCAL PATCH: kindle — target screen presets.
//

import CoreGraphics

struct KindleDevicePreset: Sendable, Hashable, Identifiable {
    let id: String
    let name: String
    let width: Int
    let height: Int
    /// Whether the screen can show colour; colour pages are only kept on colour screens.
    let isColor: Bool

    var size: CGSize { CGSize(width: width, height: height) }

    static let colorsoftSignature = KindleDevicePreset(
        id: "colorsoft-signature", name: "Kindle Colorsoft Signature Edition", width: 1264, height: 1680, isColor: true
    )
    static let colorsoft = KindleDevicePreset(
        id: "colorsoft", name: "Kindle Colorsoft", width: 1264, height: 1680, isColor: true
    )
    static let paperwhite2024 = KindleDevicePreset(
        id: "paperwhite-2024", name: "Kindle Paperwhite (2024)", width: 1264, height: 1680, isColor: false
    )
    static let paperwhite5 = KindleDevicePreset(
        id: "paperwhite-5", name: "Kindle Paperwhite 5 / Signature", width: 1236, height: 1648, isColor: false
    )
    static let basic2022 = KindleDevicePreset(
        id: "basic-2022", name: "Kindle (2022+) / Paperwhite 3/4", width: 1072, height: 1448, isColor: false
    )
    static let scribe = KindleDevicePreset(
        id: "scribe", name: "Kindle Scribe", width: 1860, height: 2480, isColor: false
    )

    static let all: [KindleDevicePreset] = [
        .colorsoftSignature, .colorsoft, .paperwhite2024, .paperwhite5, .basic2022, .scribe
    ]
    static let `default` = colorsoftSignature
}
