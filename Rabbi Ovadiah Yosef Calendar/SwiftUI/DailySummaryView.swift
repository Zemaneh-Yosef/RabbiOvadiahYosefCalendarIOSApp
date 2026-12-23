//
//  DailySummaryView.swift
//  Rabbi Ovadiah Yosef Calendar
//
//  The summary of the day shown (place, date, parasha) as a sidebar next to every tab on a wide iPad, like the Android app's
//  wide-screen DailySummaryController. On an iPhone (or a narrow iPad window) it stays at the top of the zmanim list.
//

import SwiftUI

/// The day the zmanim tab shows, published by it for the sidebar.
final class DailySummary: ObservableObject {
    static let shared = DailySummary()

    @Published var locationName = ""
    @Published var dataStatus: String?
    @Published var dataStatusIsLoading = false
    @Published var weekday = ""
    @Published var date = ""
    @Published var otherDate = ""
    @Published var parasha = ""
    @Published var haftarahText = ""
    @Published var haftarahSource = ""
    @Published var makam = ""
    /// The location info's details and actions (its screens open from the zemanim tab).
    @Published var locationInfoMessage = ""
    var changeLocation: (() -> Void)?
    var setElevation: (() -> Void)?
    var viewHorizon: (() -> Void)?
    var shareLocation: (() -> Void)?
    /// Hides the status pill for this place (tapping it, as on Android).
    var dismissDataStatus: (() -> Void)?
    /// Opens the month's explanation on the zemanim tab.
    var showMonthInfo: (() -> Void)?

    /// The full-screen views open now (the siddur, the netz countdown, settings, ...), as "tab:opener" (e.g. "2:zmanim"):
    /// while one is open in the selected tab the sidebar slides away, so the view has the whole screen.
    @Published private(set) var coveringViews: Set<String> = []

    /// `opener` ("tab:name", one per presenting flag) shows or closes its full-screen view.
    func setCovered(_ opener: String, _ covered: Bool) {
        if covered { coveringViews.insert(opener) } else { coveringViews.remove(opener) }
    }

    /// Whether a full-screen view is open in `tab`.
    func isCovered(tab: Int) -> Bool {
        coveringViews.contains { $0.hasPrefix("\(tab):") }
    }

    /// Whether the sidebar is used: an iPad at a regular width.
    static func isShown(_ sizeClass: UserInterfaceSizeClass?) -> Bool {
        UIDevice.current.userInterfaceIdiom == .pad && sizeClass == .regular
    }
}

struct DailySummaryView: View {
    @ObservedObject var summary = DailySummary.shared
    @State private var showLocationInfo = false
    /// The button chosen in the location info, run once its sheet is closed.
    @State private var pendingLocationAction: ZmanEntryInfoView.Action?
    /// Brings the zemanim tab forward (its dialogs open there).
    var showZmanim: () -> Void = {}

    /// Shows the zemanim tab, then (once it is on screen) one of its dialogs.
    private func open(_ dialog: (() -> Void)?) {
        showZmanim()
        DispatchQueue.main.async { dialog?() }
    }

    private func runPendingLocationAction() {
        guard let action = pendingLocationAction else { return }
        pendingLocationAction = nil
        switch action {
        case .changeLocation: open(summary.changeLocation)
        case .setupElevation: open(summary.setElevation)
        case .viewHorizon: open(summary.viewHorizon)
        case .shareLocation: open(summary.shareLocation)
        case .showFullText, .showDatePicker: break // not in the location info
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Button {
                    showLocationInfo = true
                } label: {
                    Text(summary.locationName)
                        .bold()
                        .underline()
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .minimumScaleFactor(0.5)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.plain)
                .sheet(isPresented: $showLocationInfo, onDismiss: runPendingLocationAction) {
                    ZmanEntryInfoView(type: .location, entryTitle: summary.locationName, locationInfo: summary.locationInfoMessage) { action in
                        pendingLocationAction = action
                    }
                }

                if let status = summary.dataStatus {
                    DataStatusPill(text: status, isLoading: summary.dataStatusIsLoading) {
                        summary.dismissDataStatus?()
                    }
                }

                Button {
                    open(summary.showMonthInfo)
                } label: {
                    card {
                        Text(summary.weekday)
                        Text(summary.date)
                            .font(.title3)
                            .multilineTextAlignment(.center)
                        Text(summary.otherDate)
                            .multilineTextAlignment(.center)
                    }
                }
                .buttonStyle(.plain)

                card {
                    Text(summary.parasha)
                        .font(.custom("Guttman Mantova", size: 20))
                    HStack(spacing: 4) {
                        Image("megila_icon")
                            .resizable()
                            .frame(width: 20, height: 20)
                        Text(Locale.isHebrewLocale() ? "מפטירין:" : "Haftarah:")
                        Text("\(summary.haftarahText) (\(summary.haftarahSource))")
                            .multilineTextAlignment(.center)
                    }
                    .minimumScaleFactor(0.5)
                    HStack {
                        Image("musical_score")
                            .resizable()
                            .frame(width: 20, height: 20)
                        Text(summary.makam)
                            .minimumScaleFactor(0.5)
                    }
                }
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
    }

    /// A rounded card, as on the zmanim list.
    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 4, content: content)
            .lineLimit(2)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(.secondarySystemBackground)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.secondary.opacity(0.25), lineWidth: 1))
            .shadow(color: Color.black.opacity(0.1), radius: 4, x: 0, y: 2)
    }
}

/// The weather / terrain / visible-sunrise status, as Android's refraction banner: a green pill with white text that slowly
/// brightens and darkens while the times are updating. Tapping it closes it.
struct DataStatusPill: View {
    let text: String
    let isLoading: Bool
    let onDismiss: () -> Void

    /// Android's refraction_banner and refraction_banner_pulse (#2E7D32, #1B5E20), as 0...1 components.
    private static let green: [Double] = [46.0 / 255, 125.0 / 255, 50.0 / 255]
    private static let pulseGreen: [Double] = [27.0 / 255, 94.0 / 255, 32.0 / 255]

    var body: some View {
        content
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(background)
            .contentShape(Rectangle())
            .onTapGesture(perform: onDismiss)// a gesture, not a Button: in the zmanim list's rows Buttons don't get the tap
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityText)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { onDismiss() }
            .frame(maxWidth: .infinity)
    }

    private var accessibilityText: String { text + ". " + "Dismiss".localized() }

    private var content: some View {
        HStack(spacing: 10) {
            if isLoading {
                ProgressView()
                    .progressViewStyle(.circular)
                    .tint(.white)
                    .controlSize(.small)
            }
            Text(text)
                .font(.subheadline)
                .foregroundColor(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text("✕")
                .font(.footnote)
                .foregroundColor(.white.opacity(0.7))
        }
    }

    /// While loading, the green goes to the darker one and back every 1.8 s (Android's 900 ms reversing ValueAnimator).
    /// Driven by the clock, so the list redrawing doesn't stop it.
    @ViewBuilder private var background: some View {
        if isLoading {
            TimelineView(.animation) { context in
                pill(Self.mix(Self.phase(context.date)))
            }
        } else {
            pill(Self.mix(0))
        }
    }

    private static func phase(_ date: Date) -> Double {
        let t: Double = date.timeIntervalSinceReferenceDate
        return (1 - cos(t * Double.pi / 0.9)) / 2
    }

    private func pill(_ color: Color) -> some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous).fill(color)
    }

    private static func mix(_ f: Double) -> Color {
        var c: [Double] = []
        for i in 0..<3 {
            c.append(green[i] + (pulseGreen[i] - green[i]) * f)
        }
        return Color(red: c[0], green: c[1], blue: c[2])
    }
}

extension View {
    /// While `isPresented`, the iPad sidebar slides away (see `DailySummary.coveringViews`).
    func coversDailySummary(_ opener: String, _ isPresented: Bool) -> some View {
        onChange(of: isPresented) { DailySummary.shared.setCovered(opener, $0) }
            .onDisappear { if !isPresented { DailySummary.shared.setCovered(opener, false) } }
    }
}
