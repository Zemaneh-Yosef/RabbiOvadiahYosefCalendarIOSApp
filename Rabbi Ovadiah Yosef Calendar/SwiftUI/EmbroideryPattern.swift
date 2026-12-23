//
//  EmbroideryPattern.swift
//  Rabbi Ovadiah Yosef Calendar
//

import CoreGraphics
import Foundation

/// The gold embroidery of the glima worn by the Rishonei LeZion, drawn as shapes so that it can grow: winding vines that start beside
/// the app's name and spread outwards until they leave the screen at its sides. The outermost ones first follow the name's edge
/// further up and down and send more vines outwards, so that both sides are filled like a rectangle. Small branches sprout wherever
/// there is room: ferns, lilies and five-petaled flowers. Nothing is on, above or below the name, and nothing overlaps.
///
/// Only the lower right quarter is described, from the middle of the name (x to the right, y down); the others are its mirror images.
struct EmbroideryPattern {
    struct Line {
        let path: CGPath
        let width: CGFloat
    }

    /// A line that is drawn from its start to its end.
    struct Vine {
        let line: Line
        /// When it starts and how long it takes, in parts of the whole growth (0...1).
        let start: Double, duration: Double
    }

    /// A leaf or petal.
    struct Leaf {
        /// From (0, 0), the point it is attached at, towards +x.
        let path: CGPath
        let position: CGPoint, angle: CGFloat
        /// The pale middle of a flower.
        var isFlowerCenter = false
    }

    /// A small branch or a few leaves, which open together from the point where they leave the vine.
    struct Sprig {
        let root: CGPoint
        let start: Double, duration: Double
        var lines: [Line] = []
        var leaves: [Leaf] = []
    }

    private(set) var vines: [Vine] = []
    private(set) var sprigs: [Sprig] = []

    private enum Branch: CaseIterable { case lily, fern, flower }

    /// A round area that something was drawn in.
    private struct Spot {
        let center: CGPoint, radius: CGFloat
    }

    private let unit: CGFloat
    private var taken: [Spot] = []
    private var lowest: CGFloat = 0
    private static let vineTime = 0.72, branchTime = 0.28, leafTime = 0.14

    /// - Parameters:
    ///   - name: half the size of the name.
    ///   - screen: from the middle of the name to the nearest side of the screen, and to its nearest end.
    init(beside name: CGSize, in screen: CGSize) {
        unit = min(max(min(screen.width, screen.height) / 200, 0.8), 1.6) // the size of the embroidery: larger on an iPad
        let inner = name.width + 8 * unit, outer = screen.width + 40 * unit
        let end = screen.height - 78 // of the rectangle, clear of the clock
        lowest = end + 10 * unit
        let count = max(2, Int((end / (42 * unit)).rounded())), spacing = end / (CGFloat(count) - 0.5)
        let rows = (0..<count).map { (CGFloat($0) + 0.5) * spacing }
        let besideName = max(1, rows.filter { $0 < name.height * 0.95 }.count)

        /// All of them reach the side of the screen at the same time.
        var curves: [(curve: Curve, start: Double)] = []
        func add(_ curve: Curve, start: Double) {
            curves.append((curve.winding(by: 3.2 * unit, every: 36 * unit, startingWith: curves.count.isMultiple(of: 2) ? 1 : -1), start))
        }
        for y in rows.prefix(besideName) {
            add(Curve(CGPoint(x: inner, y: y), CGPoint(x: inner + (outer - inner) / 3, y: y), CGPoint(x: inner + (outer - inner) * 2 / 3, y: y), CGPoint(x: outer, y: y)), start: 0)
        }
        if besideName < count {
            // along the edge of the name and on, then around the corner
            let from = CGPoint(x: inner, y: rows[besideName - 1]), edge = inner + 9 * unit, corner = 30 * unit
            let climb = Curve(from, CGPoint(x: inner + 12 * unit, y: from.y + 2 * unit), CGPoint(x: edge, y: from.y + 14 * unit), CGPoint(x: edge, y: from.y + 30 * unit))
            let turn = Curve(CGPoint(x: edge, y: end - corner), CGPoint(x: edge, y: end - corner * 0.4), CGPoint(x: edge + corner * 0.4, y: end), CGPoint(x: edge + corner, y: end))
            let long = Curve(through: climb.points + turn.points + [CGPoint(x: outer, y: end)])
            add(long, start: 0)
            let main = curves[curves.count - 1].curve
            for y in rows[besideName..<(count - 1)] {
                // leaves it a little earlier and bends outwards
                guard let index = main.points.firstIndex(where: { $0.y > y - 13 * unit }) else { continue }
                let root = main.points[index], width = outer - root.x
                add(Curve(root, CGPoint(x: root.x + 7 * unit, y: y - 2 * unit), CGPoint(x: root.x + width * 0.4, y: y), CGPoint(x: outer, y: y)),
                    start: Self.vineTime * Double(main.lengths[index] / main.length)) // when it is reached
            }
        }

        // the vines first, then branches where there is room for them, then leaves
        for (vine, start) in curves {
            vines.append(Vine(line: Line(path: path(of: vine), width: 1.9 * unit), start: start, duration: Self.vineTime - start))
            for distance in stride(from: 0, through: vine.length, by: 3 * unit) { taken.append(Spot(center: vine.point(distance / vine.length), radius: 1.2 * unit)) }
        }
        var next = 0
        for (vine, begins) in curves {
            var distance = 8 * unit, side: CGFloat = 1
            while distance < vine.length {
                let start = begins + (Self.vineTime - begins) * Double(distance / vine.length)
                var branch = roomForBranch(on: vine, at: distance / vine.length, side: side, inside: inner)
                if branch == nil { branch = roomForBranch(on: vine, at: distance / vine.length, side: -side, inside: inner) }
                if let branch {
                    addSprig(Branch.allCases[next % 3], branch, start: start)
                    next += 1
                    side = -side
                    distance += 16 * unit
                } else {
                    distance += 4 * unit
                }
            }
        }
        for (vine, begins) in curves {
            var group: Sprig?
            for (index, distance) in stride(from: 4 * unit, to: vine.length, by: 8 * unit).enumerated() {
                let t = distance / vine.length, point = vine.point(t), angle = vine.angle(t)
                guard point.x < screen.width + 12 * unit else { continue }
                if index.isMultiple(of: 2) { // two pairs open together
                    if let group, !group.leaves.isEmpty { sprigs.append(group) }
                    group = nil
                }
                for side in [-1, 1] as [CGFloat] {
                    let turn = angle + side * 0.85, size = 11 * unit
                    let spot = Spot(center: CGPoint(x: point.x + cos(turn) * size * 0.68, y: point.y + sin(turn) * size * 0.68), radius: 2.3 * unit)
                    guard spot.center.x > inner - 2 * unit, isFree(spot) else { continue }
                    taken.append(spot)
                    var leaves = group ?? Sprig(root: point, start: begins + (Self.vineTime - begins) * Double(t), duration: Self.leafTime)
                    leaves.leaves.append(Leaf(path: Self.pointedLeaf(length: size, width: size * 0.36), position: point, angle: turn))
                    group = leaves
                }
            }
            if let group { sprigs.append(group) }
        }
    }

    /// Nothing is there yet, and it is in the rectangle and not in the quarter above.
    private func isFree(_ spot: Spot) -> Bool {
        spot.center.y > spot.radius + unit && spot.center.y + spot.radius < lowest && !taken.contains { hypot($0.center.x - spot.center.x, $0.center.y - spot.center.y) < $0.radius + spot.radius + 1.3 * unit }
    }

    // MARK: Vines

    /// The longest branch that fits on one side of the vine, bending along with it. Its place is taken then.
    private mutating func roomForBranch(on vine: Curve, at part: CGFloat, side: CGFloat, inside inner: CGFloat) -> Curve? {
        let root = vine.point(part), angle = vine.angle(part)
        func point(_ distance: CGFloat, _ turn: CGFloat) -> CGPoint {
            CGPoint(x: root.x + cos(angle + side * turn) * distance, y: root.y + sin(angle + side * turn) * distance)
        }
        for length in [60, 52, 44, 37] as [CGFloat] {
            let size = length * unit
            let branch = Curve(root, point(size * 0.35, 0.95), point(size * 0.7, 0.72), point(size, 0.5))
            let spots = stride(from: 15 * unit, through: branch.length - 4 * unit, by: 5 * unit).map { Spot(center: branch.point($0 / branch.length), radius: 7.6 * unit) }
            if spots.allSatisfy({ $0.center.x > inner + 6 * unit && isFree($0) }) {
                taken += spots
                return branch
            }
        }
        return nil
    }

    private func path(of curve: Curve) -> CGPath {
        let path = CGMutablePath()
        path.move(to: curve.p0)
        for distance in stride(from: 3 * unit, to: curve.length, by: 3 * unit) { path.addLine(to: curve.point(distance / curve.length)) }
        path.addLine(to: curve.p3)
        return path
    }

    private mutating func addSprig(_ kind: Branch, _ whole: Curve, start: Double) {
        let radius = 7.5 * unit
        let curve = whole.shortened(by: kind == .lily ? 19 * unit : kind == .flower ? radius : 8 * unit) // what is added after its end
        var sprig = Sprig(root: curve.p0, start: start, duration: Self.branchTime)
        sprig.lines.append(Line(path: path(of: curve), width: 1.4 * unit))
        func add(_ path: CGPath, at position: CGPoint, angle: CGFloat, isFlowerCenter: Bool = false) {
            sprig.leaves.append(Leaf(path: path, position: position, angle: angle, isFlowerCenter: isFlowerCenter))
        }

        let isFern = kind == .fern, step = (isFern ? 5.5 : 7.5) * unit, size = (isFern ? 7.5 : 8.5) * unit
        let end = curve.length - (kind == .flower ? 12 * unit : step * 0.6)
        for distance in stride(from: 13 * unit, to: end, by: step) {
            let t = distance / curve.length
            for side in [-1, 1] as [CGFloat] {
                let leaf = isFern ? Self.roundLeaf(length: size, width: size * 0.4) : Self.pointedLeaf(length: size, width: size * 0.38)
                add(leaf, at: curve.point(t), angle: curve.angle(t) + side * (isFern ? 0.9 : 0.7))
            }
        }

        let tip = curve.p3, angle = curve.angle(1)
        switch kind {
        case .fern:
            add(Self.pointedLeaf(length: 8 * unit, width: 3.4 * unit), at: tip, angle: angle)
        case .flower:
            for petal in 0..<5 { add(Self.petal(length: radius, width: radius * 0.8), at: tip, angle: angle + CGFloat(petal) * 2 * .pi / 5) }
            let r = radius * 0.27
            add(CGPath(ellipseIn: CGRect(x: -r, y: -r, width: 2 * r, height: 2 * r), transform: nil), at: tip, angle: 0, isFlowerCenter: true)
        case .lily:
            // spiky petals fanning out one behind the other, the longest in the middle
            let size = 19 * unit, petals: [(along: CGFloat, turn: CGFloat, length: CGFloat)] = [(0, 0.95, 0.42), (0.1, 0.62, 0.55), (0.24, 0.4, 0.62), (0.3, 0, 0.7)]
            for petal in petals {
                let root = CGPoint(x: tip.x + cos(angle) * size * petal.along, y: tip.y + sin(angle) * size * petal.along)
                for side in petal.turn == 0 ? [1] : [-1, 1] as [CGFloat] {
                    add(Self.pointedLeaf(length: size * petal.length, width: size * 0.16), at: root, angle: angle + side * petal.turn)
                }
            }
        }
        sprigs.append(sprig)
    }

    // MARK: Shapes, from (0, 0) towards +x

    private static func pointedLeaf(length: CGFloat, width: CGFloat) -> CGPath {
        let path = CGMutablePath()
        path.move(to: .zero)
        path.addCurve(to: CGPoint(x: length, y: 0), control1: CGPoint(x: length * 0.25, y: -width * 0.8), control2: CGPoint(x: length * 0.6, y: -width * 0.6))
        path.addCurve(to: .zero, control1: CGPoint(x: length * 0.6, y: width * 0.6), control2: CGPoint(x: length * 0.25, y: width * 0.8))
        return path
    }

    /// Narrow where it is attached, round at its end.
    private static func roundLeaf(length: CGFloat, width: CGFloat) -> CGPath {
        let path = CGMutablePath()
        path.move(to: .zero)
        path.addCurve(to: CGPoint(x: length, y: 0), control1: CGPoint(x: length * 0.45, y: -width * 0.35), control2: CGPoint(x: length, y: -width))
        path.addCurve(to: .zero, control1: CGPoint(x: length, y: width), control2: CGPoint(x: length * 0.45, y: width * 0.35))
        return path
    }

    private static func petal(length: CGFloat, width: CGFloat) -> CGPath {
        let path = CGMutablePath()
        path.move(to: .zero)
        path.addCurve(to: CGPoint(x: length, y: 0), control1: CGPoint(x: length * 0.2, y: -width * 0.62), control2: CGPoint(x: length * 1.05, y: -width * 0.72))
        path.addCurve(to: .zero, control1: CGPoint(x: length * 1.05, y: width * 0.72), control2: CGPoint(x: length * 0.2, y: width * 0.62))
        return path
    }

    /// A curve measured by its length: halfway is 0.5.
    private struct Curve {
        let length: CGFloat
        let points: [CGPoint], lengths: [CGFloat]
        var p0: CGPoint { points[0] }
        var p3: CGPoint { points[points.count - 1] }

        init(_ p0: CGPoint, _ p1: CGPoint, _ p2: CGPoint, _ p3: CGPoint) {
            self.init(through: (0...60).map { step in
                let t = CGFloat(step) / 60, s = 1 - t, a = s * s * s, b = 3 * s * s * t, c = 3 * s * t * t, d = t * t * t
                return CGPoint(x: a * p0.x + b * p1.x + c * p2.x + d * p3.x, y: a * p0.y + b * p1.y + c * p2.y + d * p3.y)
            })
        }

        init(through points: [CGPoint]) {
            self.points = points
            var lengths: [CGFloat] = [0]
            for (from, to) in zip(points, points.dropFirst()) { lengths.append(lengths[lengths.count - 1] + hypot(to.x - from.x, to.y - from.y)) }
            self.lengths = lengths
            length = lengths[lengths.count - 1]
        }

        /// Swinging to both sides of the curve, not yet at its beginning.
        func winding(by swing: CGFloat, every bend: CGFloat, startingWith side: CGFloat) -> Curve {
            let steps = max(60, Int(length / bend * 12))
            return Curve(through: (0...steps).map { step in
                let t = CGFloat(step) / CGFloat(steps), distance = t * length, middle = point(t), across = angle(t) + .pi / 2
                let out = side * swing * min(1, distance / bend) * sin(.pi * distance / bend)
                return CGPoint(x: middle.x + cos(across) * out, y: middle.y + sin(across) * out)
            })
        }

        func shortened(by end: CGFloat) -> Curve {
            Curve(through: (0...60).map { point(CGFloat($0) / 60 * max(0.1, 1 - end / length)) })
        }

        func point(_ part: CGFloat) -> CGPoint {
            let distance = max(0, min(1, part)) * length, index = max(1, lengths.firstIndex { $0 >= distance } ?? points.count - 1)
            let from = points[index - 1], to = points[index], between = (distance - lengths[index - 1]) / max(lengths[index] - lengths[index - 1], 0.001)
            return CGPoint(x: from.x + (to.x - from.x) * between, y: from.y + (to.y - from.y) * between)
        }

        func angle(_ part: CGFloat) -> CGFloat {
            let before = point(part - 0.01), after = point(part + 0.01)
            return atan2(after.y - before.y, after.x - before.x)
        }
    }
}
