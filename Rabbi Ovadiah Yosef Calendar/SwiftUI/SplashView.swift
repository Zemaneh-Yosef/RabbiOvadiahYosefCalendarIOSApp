//
//  SplashView.swift
//  Rabbi Ovadiah Yosef Calendar
//

import SwiftUI

/// Continues the launch screen (a storyboard, which can't move): the same name on the same blue. The name zooms in while the
/// embroidery of the glima grows out of its sides and off the screen, then all of it zooms on and fades into the app, which is
/// built underneath meanwhile. It is cut short when the app is ready before it ends. A tap skips it, and with Reduce Motion it is only faded out.
struct SplashView: UIViewRepresentable {
    /// Once each time the app starts, not each time ContentView is made (the setup makes another).
    static var hasPlayed = false

    /// The app is ready: fade into it now, however far the animation is.
    let isCutShort: Bool
    let onFinish: () -> Void

    func makeUIView(context: Context) -> SplashUIView {
        Self.hasPlayed = true
        return SplashUIView(onFinish: onFinish)
    }

    func updateUIView(_ view: SplashUIView, context: Context) {
        if isCutShort { view.cutShort() }
    }
}

/// Only Core Animation animations: they keep moving while the main thread builds the zemanim list.
final class SplashUIView: UIView, CAAnimationDelegate {
    private static let growth: CFTimeInterval = 1.4, pause: CFTimeInterval = 0.25, fade: CFTimeInterval = 0.35
    /// LaunchScreen.storyboard's color.
    private static let background = UIColor(displayP3Red: 0.13333, green: 0.14118, blue: 0.22896, alpha: 1)
    private static let gold = UIColor(displayP3Red: 0.93, green: 0.76, blue: 0.4, alpha: 1)
    private static let flowerCenter = UIColor(displayP3Red: 1, green: 0.95, blue: 0.8, alpha: 1)

    /// The size of the name, in parts of the screen: in LaunchScreen.storyboard, and at the end.
    private static let smallName: CGFloat = 0.5, largeName: CGFloat = 0.7
    /// The part of the image "Splash" that the letters take up.
    private static let letters = CGRect(x: 0.072, y: 0.083, width: 0.848, height: 0.847)

    private let name = UIImageView(image: UIImage(named: "Splash"))
    private var onFinish: (() -> Void)?
    private var builtSize = CGSize.zero
    private var isLeaving = false

    init(onFinish: @escaping () -> Void) {
        self.onFinish = onFinish
        super.init(frame: .zero)
        backgroundColor = Self.background
        clipsToBounds = true
        name.contentMode = .scaleAspectFit
        addSubview(name)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(skip)))
        isAccessibilityElement = false
        accessibilityElementsHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        name.transform = .identity
        name.bounds.size = CGSize(width: bounds.width * Self.smallName, height: bounds.height * Self.smallName)
        name.center = CGPoint(x: bounds.midX, y: bounds.midY)
        guard window != nil, bounds.width > 0, bounds.height > 0, bounds.size != builtSize else { return }
        guard builtSize == .zero else { return finish() } // turned while it was growing
        builtSize = bounds.size
        if UIAccessibility.isReduceMotionEnabled {
            fadeOut(after: 0)
        } else {
            grow()
            fadeOut(after: Self.growth + Self.pause)
        }
    }

    private func grow() {
        guard let image = name.image else { return }
        // where the letters are at the end: the image is fitted into its view, and has empty edges
        let scale = min(bounds.width / image.size.width, bounds.height / image.size.height) * Self.largeName
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let letters = CGRect(x: bounds.midX + (Self.letters.minX - 0.5) * size.width, y: bounds.midY + (Self.letters.minY - 0.5) * size.height,
                             width: Self.letters.width * size.width, height: Self.letters.height * size.height)
        let pattern = EmbroideryPattern(beside: CGSize(width: letters.width / 2, height: letters.height / 2),
                                        in: CGSize(width: min(letters.midX, bounds.width - letters.midX), height: min(letters.midY, bounds.height - letters.midY)))
        // the left half is the mirror image of the right one, and the upper part of the lower one
        let mirror = CAReplicatorLayer(), upperAndLower = CAReplicatorLayer(), quarter = CALayer()
        mirror.position = CGPoint(x: letters.midX, y: letters.midY)
        mirror.instanceCount = 2
        mirror.instanceTransform = CATransform3DMakeScale(-1, 1, 1)
        upperAndLower.instanceCount = 2
        upperAndLower.instanceTransform = CATransform3DMakeScale(1, -1, 1)
        mirror.addSublayer(upperAndLower)
        upperAndLower.addSublayer(quarter)

        for vine in pattern.vines {
            let layer = CAShapeLayer()
            layer.path = vine.line.path
            layer.fillColor = nil
            layer.strokeColor = Self.gold.cgColor
            layer.lineWidth = vine.line.width
            quarter.addSublayer(layer)
            animate(layer, "strokeEnd", from: 0, start: vine.start, duration: vine.duration, timing: CAMediaTimingFunction(name: .linear)) // the leaves keep up with it
        }
        // Everything zooms while it opens, which is only smooth with few layers and with images.
        for sprig in pattern.sprigs {
            var box = CGRect.null
            for shape in sprig.leaves {
                var place = CGAffineTransform(translationX: shape.position.x, y: shape.position.y).rotated(by: shape.angle)
                box = box.union((shape.path.copy(using: &place) ?? shape.path).boundingBoxOfPath)
            }
            for line in sprig.lines { box = box.union(line.path.boundingBoxOfPath) }
            box = box.insetBy(dx: -2, dy: -2)
            let image = UIGraphicsImageRenderer(size: box.size).image { renderer in
                let context = renderer.cgContext
                context.translateBy(x: -box.minX, y: -box.minY)
                context.setLineCap(.round)
                context.setStrokeColor(Self.gold.cgColor)
                for line in sprig.lines {
                    context.setLineWidth(line.width)
                    context.addPath(line.path)
                    context.strokePath()
                }
                for shape in sprig.leaves {
                    context.saveGState()
                    context.translateBy(x: shape.position.x, y: shape.position.y)
                    context.rotate(by: shape.angle)
                    context.addPath(shape.path)
                    context.setFillColor((shape.isFlowerCenter ? Self.flowerCenter : Self.gold).cgColor)
                    context.fillPath()
                    context.restoreGState()
                }
            }
            let layer = CALayer()
            layer.contents = image.cgImage
            layer.bounds.size = box.size
            layer.anchorPoint = CGPoint(x: (sprig.root.x - box.minX) / box.width, y: (sprig.root.y - box.minY) / box.height)
            layer.position = sprig.root
            quarter.addSublayer(layer)
            animate(layer, "transform.scale", from: 0, start: sprig.start, duration: sprig.duration,
                    timing: CAMediaTimingFunction(controlPoints: 0.3, 1.3, 0.6, 1)) // opens a little too far and settles
        }
        self.layer.insertSublayer(mirror, below: name.layer)

        // the embroidery zooms along, so that it stays attached to the name
        let zoom = Self.largeName / Self.smallName, zooming = CAMediaTimingFunction(controlPoints: 0.45, 0, 0.2, 1)
        name.transform = CGAffineTransform(scaleX: zoom, y: zoom)
        animate(name.layer, "transform.scale", from: 1, to: zoom, start: 0, duration: 1, timing: zooming)
        animate(mirror, "transform.scale", from: 1 / zoom, start: 0, duration: 1, timing: zooming)
    }

    /// Every animation is a group of the whole growth, so they all start together: when they are first drawn.
    private func animate(_ layer: CALayer, _ keyPath: String, from: CGFloat, to: CGFloat = 1, start: Double, duration: Double, timing: CAMediaTimingFunction) {
        let animation = CABasicAnimation(keyPath: keyPath)
        animation.fromValue = from
        animation.toValue = to
        animation.beginTime = start * Self.growth
        animation.duration = duration * Self.growth
        animation.timingFunction = timing
        animation.fillMode = .both
        let group = CAAnimationGroup()
        group.animations = [animation]
        group.duration = Self.growth
        layer.add(group, forKey: "grow")
    }

    /// Everything zooms on a little while it fades into the app.
    private func fadeOut(after delay: CFTimeInterval) {
        let animations = [("opacity", 1, 0), ("transform.scale", 1, UIAccessibility.isReduceMotionEnabled ? 1 : 1.12)].map { (keyPath: String, from: Double, to: Double) in
            let animation = CABasicAnimation(keyPath: keyPath)
            animation.fromValue = from
            animation.toValue = to
            animation.beginTime = delay
            animation.duration = Self.fade
            animation.timingFunction = CAMediaTimingFunction(name: .easeIn)
            animation.fillMode = .both
            return animation
        }
        let group = CAAnimationGroup()
        group.animations = animations
        group.duration = delay + Self.fade
        group.fillMode = .forwards
        group.isRemovedOnCompletion = false // invisible until it is taken off the screen
        group.delegate = self
        layer.add(group, forKey: "fade")
    }

    @objc private func skip() { leave(in: 0.15) }

    func cutShort() {
        if !isLeaving { leave(in: Self.fade) }
    }

    private func leave(in duration: TimeInterval) {
        guard onFinish != nil else { return }
        isLeaving = true
        // The planned fade would show everything again when this one ends: go on from what is seen now without it.
        alpha = CGFloat(layer.presentation()?.opacity ?? 1)
        layer.removeAnimation(forKey: "fade")
        UIView.animate(withDuration: duration, delay: 0, options: [.curveEaseIn, .allowUserInteraction, .beginFromCurrentState]) {
            self.alpha = 0
        } completion: { _ in self.finish() }
    }

    /// Also when it is cut short, e.g. by leaving the app.
    func animationDidStop(_ animation: CAAnimation, finished: Bool) {
        if !isLeaving { finish() }
    }

    private func finish() {
        guard let onFinish else { return }
        self.onFinish = nil
        isHidden = true
        DispatchQueue.main.async(execute: onFinish) // may be called while laying out
    }
}
