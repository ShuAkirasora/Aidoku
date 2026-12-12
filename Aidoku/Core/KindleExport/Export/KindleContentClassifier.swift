//
//  KindleContentClassifier.swift
//  Aidoku
//
//  LOCAL PATCH: kindle — decides whether downloaded chapters are a comic (fixed-layout pages)
//  or a novel (reflowable text). Image-only chapters are comics; a chapter with real text makes
//  the whole export a novel, so illustrations inside novels do not tip it over.
//

import Foundation

enum KindleContentKind: String, Codable, Sendable, Hashable, CaseIterable {
    case comic
    case novel
}

enum KindleContentClassifier {
    /// Text characters from which a chapter counts as prose.
    static let minimumCharacters = 300
    /// Several short text pages also count (e.g. a source that splits a chapter into many pages).
    static let minimumTextPages = 3
    static let minimumAverageCharacters = 100

    static func isTextChapter(_ texts: [String]) -> Bool {
        let counts = texts.map { text in
            text.unicodeScalars.reduce(0) { count, scalar in
                CharacterSet.whitespacesAndNewlines.contains(scalar) ? count : count + 1
            }
        }
        let total = counts.reduce(0, +)
        if total >= minimumCharacters { return true }
        return counts.count >= minimumTextPages && total / max(1, counts.count) >= minimumAverageCharacters
    }

    static func classify(_ chapters: [KindleChapterPages]) -> KindleContentKind {
        chapters.contains { isTextChapter($0.textPages) } ? .novel : .comic
    }
}
