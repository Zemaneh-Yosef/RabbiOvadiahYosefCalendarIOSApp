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
    /// The place dialog's details and actions (its screens open from the zemanim tab).
    @Published var locationInfoMessage = ""
    var changeLocation: (() -> Void)?
    var setElevation: (() -> Void)?
    var shareLocation: (() -> Void)?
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
    /// Brings the zemanim tab forward (its dialogs open there).
    var showZmanim: () -> Void = {}

    /// Shows the zemanim tab, then (once it is on screen) one of its dialogs.
    private func open(_ dialog: (() -> Void)?) {
        showZmanim()
        DispatchQueue.main.async { dialog?() }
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
                // presented here so on the iPad it points at the place name
                .confirmationDialog("Location info for: " + summary.locationName, isPresented: $showLocationInfo) {
                    Button("Change Location".localized()) { open(summary.changeLocation) }
                    Button("Set Elevation".localized()) { open(summary.setElevation) }
                    Button("Share".localized()) { open(summary.shareLocation) }
                } message: {
                    Text(summary.locationInfoMessage)
                }

                if let status = summary.dataStatus {
                    HStack(spacing: 6) {
                        if summary.dataStatusIsLoading {
                            ProgressView().controlSize(.small)
                        }
                        Text(status)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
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

extension View {
    /// While `isPresented`, the iPad sidebar slides away (see `DailySummary.coveringViews`).
    func coversDailySummary(_ opener: String, _ isPresented: Bool) -> some View {
        onChange(of: isPresented) { DailySummary.shared.setCovered(opener, $0) }
            .onDisappear { if !isPresented { DailySummary.shared.setCovered(opener, false) } }
    }
}
