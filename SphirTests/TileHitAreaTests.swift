//
//  TileHitAreaTests.swift
//  SphirTests
//
//  A tall cover is clipped on screen; it must not take the taps meant for what is above the tile.
//

import SwiftUI
import Testing
import UIKit
@testable import Sphir

@MainActor
struct TileHitAreaTests {
    private static let tall = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 400)).pngData { ctx in
        UIColor.red.setFill()
        ctx.fill(CGRect(x: 0, y: 0, width: 40, height: 400))
    }

    /// Stands for whatever is behind the tile: it gets the taps the tile does not take.
    private struct Behind: UIViewRepresentable {
        static let tag = 77
        func makeUIView(context: Context) -> UIView {
            let view = UIView()
            view.tag = Self.tag
            return view
        }
        func updateUIView(_ view: UIView, context: Context) {}
    }

    /// The highest point that takes a tap for `view`, laid out with its top at y = 300.
    private func topOfHitArea(_ view: some View) -> CGFloat? {
        let host = UIHostingController(rootView: ZStack(alignment: .top) {
            Behind()
            Button {} label: { view }.buttonStyle(.plain).frame(width: 170).padding(.top, 300)
        }.frame(width: 300, height: 800, alignment: .top).ignoresSafeArea())
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 300, height: 800))
        window.rootViewController = host
        window.isHidden = false
        window.layoutIfNeeded()
        // A row has its thumbnail on the left and a tile has its cover across the whole width.
        return stride(from: CGFloat(0), through: 320, by: 5).first { y in
            [100, 150, 200].contains { host.view.hitTest(CGPoint(x: $0, y: y), with: nil)?.tag != Behind.tag }
        }
    }

    /// The same tile without an image sets the expected top.
    private func expectSameHitArea(_ covered: some View, as plain: some View) {
        let expected = topOfHitArea(plain)
        #expect(expected == 300, "the test does not measure the tile")
        #expect(topOfHitArea(covered) == expected, "the hidden part of the cover takes taps")
    }

    @Test func aCollectionTileOnlyTakesItsOwnTaps() {
        let collection = Collection(name: "Trip", cardCount: 1)
        expectSameHitArea(CollectionCardView(collection: collection, covers: [.localData(Self.tall)]),
                          as: CollectionCardView(collection: collection))
    }

    @Test func aCardTileOnlyTakesItsOwnTaps() {
        expectSameHitArea(CardTileView(card: Card(title: "Card", sourceApp: .photos, imageData: Self.tall)),
                          as: CardTileView(card: Card(title: "Card", sourceApp: .photos)))
    }

    @Test func aCardRowOnlyTakesItsOwnTaps() {
        expectSameHitArea(CardRowView(card: Card(title: "Card", sourceApp: .photos, imageData: Self.tall)),
                          as: CardRowView(card: Card(title: "Card", sourceApp: .photos)))
    }

    // MARK: - A wide cover

    private static let wide = UIGraphicsImageRenderer(size: CGSize(width: 600, height: 60)).pngData { ctx in
        UIColor.red.setFill()
        ctx.fill(CGRect(x: 0, y: 0, width: 600, height: 60))
    }

    /// The width `view` takes when it is given 170 points.
    private func width(_ view: some View) -> CGFloat {
        UIHostingController(rootView: view).sizeThatFits(in: CGSize(width: 170, height: 800)).width
    }

    @Test func aWideCoverDoesNotWidenItsTile() {
        #expect(width(CollectionCardView(collection: Collection(name: "Trip", cardCount: 1), covers: [.localData(Self.wide)])) == 170)
        #expect(width(CardTileView(card: Card(title: "Card", sourceApp: .photos, imageData: Self.wide))) == 170)
        #expect(width(CardRowView(card: Card(title: "Card", sourceApp: .photos, imageData: Self.wide))) == 170)
    }
}
