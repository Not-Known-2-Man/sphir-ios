//
//  CollectionCover.swift
//  Sphir
//
//  Helper to extract cover image sources from collection cards.
//

import Foundation

enum CollectionCover {
    static func sources(for cards: [Card]) -> [CoverSource] {
        Array(
            cards
                .map { CardDetailView.coverSource(for: $0) }
                .filter { $0 != .placeholder }
                .prefix(3)
        )
    }

    /// Index of the first cover that has not failed, or nil when all have failed.
    static func visibleIndex(count: Int, failed: Set<Int>) -> Int? {
        (0..<max(0, count)).first { !failed.contains($0) }
    }
}
