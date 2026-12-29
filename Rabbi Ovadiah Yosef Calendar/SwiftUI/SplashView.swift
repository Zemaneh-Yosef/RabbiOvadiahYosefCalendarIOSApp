//
//  SplashView.swift
//  Rabbi Ovadiah Yosef Calendar
//

import SwiftUI

/// The app icon coming to life. Continues the launch screen (a storyboard, which can't move): the same name on the same background. The
/// name stays still, in the icon's proportions, while the icon's tree grows behind it from the middle of the screen to its edges, and all of
/// it fades into the app, which is built underneath meanwhile. When the app is ready before that, the rest grows at once; when it is not
/// there yet, the full tree waits for it. A tap skips it, and with Reduce Motion it is only faded out.
struct SplashView: UIViewRepresentable {
    /// Once each time the app starts, not each time ContentView is made (the setup makes another).
    static var hasPlayed = false

    /// There is something to fade into.
    let isAppThere: Bool
    /// The app is ready: finish quickly.
    let isCutShort: Bool
    let onFinish: () -> Void

    func makeUIView(context: Context) -> SplashUIView {
        Self.hasPlayed = true
        return SplashUIView(onFinish: onFinish)
    }

    func updateUIView(_ view: SplashUIView, context: Context) {
        if isAppThere { view.planFade() }
        if isCutShort { view.cutShort() }
    }
}

/// Only Core Animation animations: they keep moving while the main thread builds the zemanim list.
final class SplashUIView: UIView, CAAnimationDelegate {
    private static let pause: CFTimeInterval = 0.25, fade: CFTimeInterval = 0.35
    /// The most that is left of the growth when the app is ready.
    private static let rush: CFTimeInterval = 0.45
    /// In parts of the growth: the stems get longer all this time, a branch opens when they reach it, a loose leaf up to `leafDelay` later.
    private static let stemTime = 0.6, branchTime = 0.28, leafDelay = 0.12
    /// As faint as in the icon, so that it doesn't compete with the name.
    private static let treeOpacity: Float = 0.2
    /// The size of the name's image, in parts of the screen, as in LaunchScreen.storyboard: the letters are as wide as in the icon.
    private static let nameSize: CGFloat = 0.85

    /// The icon's gradient, light and rays. Stretched to any screen, as in LaunchScreen.storyboard.
    private let background = UIImageView(image: UIImage(named: "SplashBackground"))
    private let name = UIImageView(image: UIImage(named: "Splash"))
    /// Everything that grows, and one of its branches, to see how far it is.
    private var tree: CALayer?, branch: CALayer?
    /// How long the tree takes to grow.
    private let growth = LaunchTime.expected
    private var onFinish: (() -> Void)?
    private var builtSize = CGSize.zero
    private var isAppThere = false, isLeaving = false
    /// Tapped before there was an app to show.
    private var isSkipped = false

    init(onFinish: @escaping () -> Void) {
        self.onFinish = onFinish
        super.init(frame: .zero)
        clipsToBounds = true
        addSubview(background)
        name.contentMode = .scaleAspectFit
        addSubview(name)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(skip)))
        isAccessibilityElement = false
        accessibilityElementsHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        background.frame = bounds
        name.bounds.size = CGSize(width: bounds.width * Self.nameSize, height: bounds.height * Self.nameSize)
        name.center = CGPoint(x: bounds.midX, y: bounds.midY)
        guard window != nil, bounds.width > 0, bounds.height > 0, bounds.size != builtSize else { return }
        guard builtSize == .zero else { return finish() } // turned while it was growing
        builtSize = bounds.size
        LaunchTime.start()
        if !UIAccessibility.isReduceMotionEnabled { grow() }
        if isAppThere { fadeOut() }
    }

    private func grow() {
        guard let pattern = SplashTree.load(), let image = UIImage(named: "SplashTree")?.cgImage else { return }
        let unit = SplashTree.scale(filling: bounds.size), reach = bounds.height / 2 / unit, join = SplashTree.join

        // the upper half, and its mirror image below
        let halves = CAReplicatorLayer()
        halves.instanceCount = 2
        halves.instanceTransform = CATransform3DMakeScale(1, -1, 1)
        // cut off at the join, except for half a point, so that no line shows between them
        let half = CALayer()
        half.bounds = CGRect(x: -bounds.width / 2, y: -bounds.height / 2 - join * unit, width: bounds.width, height: bounds.height / 2 + 0.5)
        half.anchorPoint = CGPoint(x: 0.5, y: 1)
        half.position = CGPoint(x: 0, y: 0.5)
        half.masksToBounds = true
        halves.addSublayer(half)

        /// Only images: they move smoothly while the app is being built.
        func addLayer(for piece: SplashTree.Piece) -> CALayer {
            let sprite = CGRect(x: piece.sprite[0], y: piece.sprite[1], width: piece.sprite[2], height: piece.sprite[3])
            let width = CGFloat(image.width), height = CGFloat(image.height), scale = unit / pattern.pixelsPerUnit
            let layer = CALayer()
            layer.contents = image
            layer.contentsRect = CGRect(x: sprite.minX / width, y: sprite.minY / height, width: sprite.width / width, height: sprite.height / height)
            layer.bounds.size = CGSize(width: sprite.width * scale, height: sprite.height * scale)
            layer.anchorPoint = CGPoint(x: (piece.root[0] - piece.origin[0]) * unit / layer.bounds.width,
                                        y: (piece.origin[1] - piece.root[1]) * unit / layer.bounds.height)
            layer.position = CGPoint(x: piece.root[0] * unit, y: -piece.root[1] * unit)
            half.addSublayer(layer)
            return layer
        }

        // the stems are uncovered from the middle of the screen outwards
        let stems = addLayer(for: pattern.stems), cover = CALayer()
        cover.backgroundColor = UIColor.black.cgColor
        cover.anchorPoint = CGPoint(x: 0.5, y: 1)
        cover.bounds.size = CGSize(width: stems.bounds.width, height: bounds.height / 2 + join * unit + 8) // it starts below the join
        cover.position = CGPoint(x: stems.bounds.midX, y: stems.bounds.maxY)
        stems.mask = cover
        animate(cover, "transform.scale.y", start: 0, duration: Self.stemTime, timing: CAMediaTimingFunction(name: .linear)) // the branches keep up with it

        for piece in pattern.pieces where piece.origin[1] - piece.sprite[3] / pattern.pixelsPerUnit < reach + join { // the others are off the screen
            let reached = Double(min(1, max(0, (piece.root[1] - join) / reach))) * Self.stemTime
            let branch = addLayer(for: piece)
            self.branch = branch
            animate(branch, "transform.scale", start: reached + min(1, Double(piece.gap) / 150) * Self.leafDelay, duration: Self.branchTime,
                    timing: CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.3, 1))
        }

        let tree = CALayer()
        tree.position = CGPoint(x: bounds.midX, y: bounds.midY)
        tree.opacity = Self.treeOpacity // of the whole, so that nothing shows where pieces overlap
        tree.allowsGroupOpacity = true
        tree.addSublayer(halves)
        layer.insertSublayer(tree, below: name.layer)
        self.tree = tree
    }

    /// Every animation is a group of the whole growth, so they all start together, when they are first drawn.
    private func animate(_ layer: CALayer, _ keyPath: String, start: Double, duration: Double, timing: CAMediaTimingFunction) {
        let animation = CABasicAnimation(keyPath: keyPath)
        animation.fromValue = 0
        animation.toValue = 1
        animation.beginTime = start * growth
        animation.duration = duration * growth
        animation.timingFunction = timing
        animation.fillMode = .both
        let group = CAAnimationGroup()
        group.animations = [animation]
        group.duration = growth
        layer.add(group, forKey: "grow")
    }

    /// How long the tree still grows. 0 when it is done, or with Reduce Motion.
    private var growthLeft: CFTimeInterval {
        guard let tree, let begin = branch?.animation(forKey: "grow")?.beginTime else { return 0 }
        guard begin > 0 else { return growth } // not drawn yet
        return max(0, begin + growth - tree.convertTime(CACurrentMediaTime(), from: nil))
    }

    /// The app is there: fade into it when the tree is grown, or now if it was waiting. Planned here, because the main thread is busy later.
    func planFade() {
        guard !isAppThere else { return }
        isAppThere = true
        if isSkipped { return skip() }
        if builtSize != .zero { fadeOut() }
    }

    private func fadeOut() {
        let left = growthLeft, delay = left > 0 ? left + Self.pause : 0
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = 1
        animation.toValue = 0
        animation.beginTime = delay
        animation.duration = Self.fade
        animation.timingFunction = CAMediaTimingFunction(name: .easeIn)
        animation.fillMode = .both
        let group = CAAnimationGroup()
        group.animations = [animation]
        group.duration = delay + Self.fade
        group.fillMode = .forwards
        group.isRemovedOnCompletion = false // invisible until it is taken off the screen
        group.delegate = self
        layer.add(group, forKey: "fade")
    }

    /// Speeds up what is left of the growth. Returns how long it takes.
    private func rush() -> CFTimeInterval {
        let left = growthLeft
        guard let tree, left > Self.rush else { return left }
        tree.timeOffset = tree.convertTime(CACurrentMediaTime(), from: nil)
        tree.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil)
        tree.speed = Float(left / Self.rush)
        return Self.rush
    }

    @objc private func skip() {
        if isAppThere { leave(in: 0.15) } else { isSkipped = true }
    }

    func cutShort() {
        if !isLeaving { leave(in: Self.fade, after: rush()) }
    }

    private func leave(in duration: TimeInterval, after delay: TimeInterval = 0) {
        guard onFinish != nil else { return }
        isLeaving = true
        // The planned fade would show everything again when this one ends: go on from what is seen now without it.
        alpha = CGFloat(layer.presentation()?.opacity ?? 1)
        layer.removeAnimation(forKey: "fade")
        UIView.animate(withDuration: duration, delay: delay, options: [.curveEaseIn, .allowUserInteraction, .beginFromCurrentState]) {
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

/// How long the app takes from the splash until the zemanim are shown. It can't be known beforehand, so the tree grows as long as it took
/// the last time: then it is full when the app is ready. Ready sooner, the rest is rushed; later, the full tree waits.
enum LaunchTime {
    private static let key = "splashLaunchTime"
    /// Long enough to be seen growing, and not so long that it seems stuck (e.g. after waiting for the phone's location).
    private static let range: ClosedRange<CFTimeInterval> = 0.6...3
    private static var started: CFTimeInterval?

    static var expected: CFTimeInterval {
        let last = UserDefaults.getMyUserDefaults().double(forKey: key)
        return last > 0 ? min(max(last, range.lowerBound), range.upperBound) : 1.4 // the first time
    }

    static func start() { started = CACurrentMediaTime() }

    static func appIsReady() {
        guard let started else { return } // there was no splash
        UserDefaults.getMyUserDefaults().set(CACurrentMediaTime() - started, forKey: key)
        self.started = nil
    }
}
