//
//  KindleVolumePlanner.swift
//  Aidoku
//
//  LOCAL PATCH: kindle — splits an export into books that each fit one mail. Parts are balanced
//  (ten chapters of equal size in a two-book export become 5 + 5, not 9 + 1), never cross a
//  forced boundary (a source volume of a novel), and a single chapter that is too big on its
//  own is cut between its items (pages or paragraphs).
//

import Foundation

struct KindlePlannerChapter: Sendable, Hashable {
    /// Estimated bytes of every item (comic page, novel block) of the chapter, in order.
    var itemSizes: [Int]
    /// A new book must start at this chapter (e.g. the first chapter of a new source volume).
    var startsGroup = false

    var size: Int { itemSizes.reduce(0, +) }
}

/// A run of items of one chapter.
struct KindlePlannedSlice: Sendable, Hashable {
    var chapter: Int
    var items: Range<Int>
}

struct KindlePlannedBook: Sendable, Hashable {
    var slices: [KindlePlannedSlice]
    /// Index of the forced group (source volume) the book belongs to.
    var group: Int
    var size: Int

    var chapterIndices: [Int] {
        var result: [Int] = []
        for slice in slices where result.last != slice.chapter {
            result.append(slice.chapter)
        }
        return result
    }
}

enum KindleVolumePlanner {
    /// Base64 grows data by 4/3 plus CRLF every 76 characters.
    static let encodingFactor = Double(78 * 4) / Double(76 * 3)

    /// Bytes of EPUB that fit in a mail of `mailLimit` bytes, keeping `reserve` for headers and the text part.
    static func budget(mailLimit: Int, reserve: Int = 64 * 1024) -> Int {
        MIMEMessageWriter.maxAttachmentBytes(mailLimit: mailLimit, overhead: reserve)
    }

    /// - Parameters:
    ///   - budget: maximum bytes per book (after `overhead`).
    ///   - overhead: fixed bytes every book needs (cover, navigation, styles).
    ///   - maxChapters: maximum chapters per book, 0 for no limit.
    static func plan(
        _ chapters: [KindlePlannerChapter],
        budget: Int,
        overhead: Int = 0,
        maxChapters: Int = 0
    ) -> [KindlePlannedBook] {
        let capacity = max(1, budget - overhead)

        // 1. units: whole chapters, or pieces of chapters larger than the capacity
        struct Unit { var slice: KindlePlannedSlice; var size: Int; var startsGroup: Bool }
        var groups: [[Unit]] = []
        for (index, chapter) in chapters.enumerated() {
            if chapter.startsGroup || groups.isEmpty {
                groups.append([])
            }
            let size = chapter.size
            if size <= capacity || chapter.itemSizes.count <= 1 {
                groups[groups.count - 1].append(Unit(
                    slice: .init(chapter: index, items: 0..<chapter.itemSizes.count), size: size, startsGroup: chapter.startsGroup
                ))
                continue
            }
            // balanced pieces of the chapter
            let pieces = Int((Double(size) / Double(capacity)).rounded(.up))
            for range in balancedRanges(chapter.itemSizes, parts: pieces, capacity: capacity) {
                let pieceSize = chapter.itemSizes[range].reduce(0, +)
                groups[groups.count - 1].append(Unit(
                    slice: .init(chapter: index, items: range), size: pieceSize, startsGroup: false
                ))
            }
        }

        // 2. balanced books inside every group
        var books: [KindlePlannedBook] = []
        for (groupIndex, units) in groups.enumerated() where !units.isEmpty {
            let sizes = units.map(\.size)
            let chapterOf = units.map(\.slice.chapter)
            for range in balancedRanges(sizes, parts: nil, capacity: capacity, maxChapters: maxChapters, chapterOf: chapterOf) {
                let slices = mergeSlices(units[range].map(\.slice))
                books.append(KindlePlannedBook(slices: slices, group: groupIndex, size: sizes[range].reduce(0, +) + overhead))
            }
        }
        return books
    }

    /// Splits `sizes` into the fewest consecutive ranges that respect `capacity` (and `maxChapters`),
    /// then evens them out. `parts` forces a minimum number of ranges.
    static func balancedRanges(
        _ sizes: [Int],
        parts: Int?,
        capacity: Int,
        maxChapters: Int = 0,
        chapterOf: [Int]? = nil
    ) -> [Range<Int>] {
        guard !sizes.isEmpty else { return [] }
        let total = sizes.reduce(0, +)
        func chapters(in range: Range<Int>) -> Int {
            guard let chapterOf else { return range.count }
            return Set(chapterOf[range]).count
        }
        func fits(_ range: Range<Int>) -> Bool {
            let size = sizes[range].reduce(0, +)
            if size > capacity && range.count > 1 { return false }
            return maxChapters <= 0 || chapters(in: range) <= maxChapters
        }

        // fewest parts from a greedy fill
        var minimum = 0
        var start = 0
        while start < sizes.count {
            var end = start + 1
            while end < sizes.count && fits(start..<(end + 1)) { end += 1 }
            minimum += 1
            start = end
        }
        var count = max(minimum, parts ?? 1, Int((Double(total) / Double(capacity)).rounded(.up)))
        count = min(count, sizes.count)

        // cut close to the even targets, then repair any range that does not fit
        while true {
            var ranges: [Range<Int>] = []
            var lower = 0
            var cumulative = 0
            for part in 1..<count {
                let target = Double(total) * Double(part) / Double(count)
                var end = lower + 1
                var running = cumulative + sizes[lower]
                // advance while the next cut is closer to the target and enough items remain
                while end < sizes.count - (count - part) {
                    let next = running + sizes[end]
                    if abs(Double(next) - target) <= abs(Double(running) - target) {
                        running = next
                        end += 1
                    } else {
                        break
                    }
                }
                ranges.append(lower..<end)
                cumulative = running
                lower = end
            }
            ranges.append(lower..<sizes.count)
            if ranges.allSatisfy(fits) || count >= sizes.count {
                return ranges
            }
            count += 1
        }
    }

    private static func mergeSlices(_ slices: [KindlePlannedSlice]) -> [KindlePlannedSlice] {
        var result: [KindlePlannedSlice] = []
        for slice in slices {
            if let last = result.last, last.chapter == slice.chapter, last.items.upperBound == slice.items.lowerBound {
                result[result.count - 1].items = last.items.lowerBound..<slice.items.upperBound
            } else {
                result.append(slice)
            }
        }
        return result
    }
}
