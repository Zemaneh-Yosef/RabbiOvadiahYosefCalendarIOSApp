//
//  ZmanimShowcase.swift
//  Rabbi Ovadiah Yosef Calendar
//
//  A short walkthrough of the zmanim list, shown once after the first setup (the Android app's ZmanimShowcase, which
//  replaced the tip screen's video on both apps):
//  1. The Talit/Tefilin row is highlighted until the user taps on it, which adds the second opinion (66 minutes) under it.
//  2. Both rows are then highlighted, and the user is asked to tap on either one, which opens its explanation.
//  The user can skip it at any step, and it isn't shown again.
//

import SwiftUI

enum ZmanimShowcase {
    /// Set when the first setup finishes; cleared when the walkthrough is done or skipped (the Android key).
    static let pendingKey = "showZmanimShowcase"

    /// Which step is showing: none, the Talit/Tefilin row, or both of its rows.
    enum Step {
        case none, tapTalit, tapEither

        var text: String {
            switch self {
            case .none: return ""
            case .tapTalit: return "Some zemanim have more than one opinion. Tap on this time to see the other one.".localized()
            case .tapEither: return "Now tap on either time to learn more about it. Most times and listings in the app show an explanation when you tap on them.".localized()
            }
        }

        /// The rows highlighted at this step.
        func highlights(_ type: ZmanListEntryType) -> Bool {
            switch self {
            case .none: return false
            case .tapTalit: return type == .misheyakir60Zman
            case .tapEither: return type == .misheyakir60Zman || type == .misheyakir66Zman
            }
        }
    }

    /// How long the 66 row takes to slide in before the second step is shown (as Android's WAIT_FOR_SECOND_ROW_MILLIS).
    static let waitForSecondRow: TimeInterval = 0.45
}

/// The bounds of the highlighted rows, reported by the rows themselves (the list can be rebuilt while it shows).
struct ShowcaseRowsKey: PreferenceKey {
    static var defaultValue: [Anchor<CGRect>] = []
    static func reduce(value: inout [Anchor<CGRect>], nextValue: () -> [Anchor<CGRect>]) {
        value.append(contentsOf: nextValue())
    }
}

/// The dimmed screen with a hole over the highlighted rows, the step's text and Skip. Taps in the hole reach the rows
/// underneath (Android's setTargetTouchable); the rest of the screen doesn't take them.
struct ShowcaseOverlay: View {
    let hole: CGRect
    let text: String
    let onSkip: () -> Void

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let mask = Path { path in
                path.addRect(CGRect(origin: .zero, size: size))
                path.addRoundedRect(in: hole, cornerSize: CGSize(width: 10, height: 10))
            }
            ZStack(alignment: .topLeading) {
                mask
                    .fill(Color.black.opacity(0.9), style: FillStyle(eoFill: true))
                    .contentShape(mask, eoFill: true)// the hole lets taps through
                    .onTapGesture {}// the dimmed part takes the taps, as Android's setDismissOnTouch(false)
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Color.white.opacity(0.9), lineWidth: 2)
                    .frame(width: hole.width, height: hole.height)
                    .offset(x: hole.minX, y: hole.minY)
                    .allowsHitTesting(false)
                // the text and Skip under the rows, or above them when they are in the lower half
                let below = hole.midY < size.height / 2
                VStack(spacing: 16) {
                    Text(text)
                        .font(.title3.weight(.semibold))
                        .foregroundColor(.white)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(action: onSkip) {
                        Text("Skip".localized())
                            .font(.headline)
                            .padding(.horizontal, 24)
                            .padding(.vertical, 10)
                            .background(Capsule().stroke(Color.white, lineWidth: 1.5))
                            .foregroundColor(.white)
                    }
                }
                .padding(.horizontal, 24)
                .frame(width: size.width)
                .frame(height: below ? max(0, size.height - hole.maxY) : hole.minY, alignment: below ? .top : .bottom)
                .padding(.top, below ? 24 : 0)
                .offset(y: below ? hole.maxY : -24)
            }
        }
        .transition(.opacity)
        .accessibilityElement(children: .contain)
    }
}
