//
//  SplashTree.swift
//  Rabbi Ovadiah Yosef Calendar
//

import UIKit

/// The tree of the app icon (the embroidery of the glima worn by the Rishonei LeZion), cut into pieces so that it can grow.
///
/// The pieces were cut out of the drawing in "Zmanei Yosef App Icon.ai": the image "SplashTree" has all of them side by side,
/// and "SplashTreePieces" says where each belongs. Places are in units of the drawing: x from the middle between its two bars, y upwards
/// from its lower end. The drawing is about as high as it is wide, so a screen shows it twice: growing up from the middle, and mirrored, down.
struct SplashTree: Decodable {
    struct Piece: Decodable {
        /// Where it is in the image, in pixels: x, y, width, height.
        let sprite: [CGFloat]
        /// Its top left corner.
        let origin: [CGFloat]
        /// The point it grows out of: where it leaves its stem, or for a loose leaf its end nearest to the stem.
        let root: [CGFloat]
        /// From the root to the stem: more than 0 only for loose leaves.
        let gap: CGFloat
    }

    let pixelsPerUnit: CGFloat
    /// The two stems and the two bars between them.
    let stems: Piece
    /// The branches and the loose leaves.
    let pieces: [Piece]

    /// Where the two halves meet: above the last bit of the drawing, which spreads out at its cut end.
    static let join: CGFloat = 3.5
    /// The width that the icon shows, and the height from the join to the collar, which is left out.
    private static let iconWidth: CGFloat = 511, height: CGFloat = 508

    static func load() -> SplashTree? {
        NSDataAsset(name: "SplashTreePieces").flatMap { try? JSONDecoder().decode(SplashTree.self, from: $0.data) }
    }

    /// How large a unit is: as wide as in the icon, or larger when the two halves wouldn't reach the ends of the screen.
    static func scale(filling size: CGSize) -> CGFloat {
        max(size.width / iconWidth, size.height / 2 / height)
    }
}
