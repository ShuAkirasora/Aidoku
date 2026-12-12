//
//  KindleL10n.swift
//  Aidoku
//
//  LOCAL PATCH: kindle — strings of the Kindle export live in their own `Kindle.strings` table so
//  the upstream `Localizable.strings` files stay untouched. Languages without a translation fall
//  back to English.
//

import Foundation

enum KindleL10n {
    static let table = "Kindle"

    private static let englishBundle: Bundle? = Bundle.main.path(forResource: "en", ofType: "lproj").flatMap(Bundle.init(path:))

    static func string(_ key: String) -> String {
        let missing = "\u{1}"
        let value = Bundle.main.localizedString(forKey: key, value: missing, table: table)
        if value != missing {
            return value
        }
        return englishBundle?.localizedString(forKey: key, value: key, table: table) ?? key
    }

    static func format(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: string(key), locale: Locale.current, arguments: arguments)
    }
}
