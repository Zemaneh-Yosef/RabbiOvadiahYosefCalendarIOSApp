//
//  ZmanimPlaceholder.swift
//  Rabbi Ovadiah Yosef Calendar
//

import SwiftUI

/// The outline of the zemanim tab, shimmering until the first times are ready.
struct ZmanimPlaceholder: View {
    let isWeekly: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Color(.systemBackground)
            .overlay(alignment: .top) { // more rows than fit: cut off at the bottom
                outline.fixedSize(horizontal: false, vertical: !isWeekly)
            }
            .overlay {
                if !reduceMotion { Shimmer() }
            }
            .clipped()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Loading..."))
    }

    @ViewBuilder
    private var outline: some View {
        if isWeekly {
            VStack(spacing: 0) {
                bar(width: 220).padding(.vertical, 8)
                ForEach(0..<7, id: \.self) { _ in
                    RoundedRectangle(cornerRadius: 4).fill(Self.fill).padding(4)
                }
            }
        } else {
            VStack(spacing: 0) {
                bar(width: 220).padding(.vertical, 16)
                card(height: 70)
                card(height: 90)
                ForEach(0..<20, id: \.self) { row in
                    HStack {
                        bar(width: row.isMultiple(of: 2) ? 130 : 170)
                        Spacer()
                        bar(width: 80)
                    }
                    .frame(height: 53)
                    Divider()
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private static let fill = Color(.secondarySystemFill)

    private func card(height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Self.fill).frame(height: height).padding(.bottom, 16)
    }

    private func bar(width: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 5).fill(Self.fill).frame(width: width, height: 18)
    }
}

/// Dims what is under it, except for a band passing over it again and again. A Core Animation animation, because those keep
/// moving while the main thread is busy building the zemanim list; a SwiftUI animation stands still then.
private struct Shimmer: UIViewRepresentable {
    func makeUIView(context: Context) -> ShimmerView { ShimmerView() }
    func updateUIView(_ view: ShimmerView, context: Context) {}

    final class ShimmerView: UIView {
        override class var layerClass: AnyClass { CAGradientLayer.self }

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            let gradient = layer as! CAGradientLayer
            gradient.startPoint = CGPoint(x: 0, y: 0.5)
            gradient.endPoint = CGPoint(x: 1, y: 0.5)
            gradient.locations = [0, 0.5, 1]
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func layoutSubviews() {
            super.layoutSubviews()
            setColors()
        }

        override func traitCollectionDidChange(_ previous: UITraitCollection?) {
            super.traitCollectionDidChange(previous)
            setColors()
        }

        private func setColors() {
            let background = UIColor.systemBackground.resolvedColor(with: traitCollection)
            let dim = background.withAlphaComponent(0.6).cgColor, clear = background.withAlphaComponent(0).cgColor
            (layer as! CAGradientLayer).colors = [dim, clear, dim]
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            let sweep = CABasicAnimation(keyPath: "locations")
            sweep.fromValue = [-1, -0.5, 0]
            sweep.toValue = [1, 1.5, 2]
            sweep.duration = 1.2
            sweep.repeatCount = .infinity
            sweep.isRemovedOnCompletion = false // also after the app comes back from the background
            layer.add(sweep, forKey: "sweep")
        }
    }
}
