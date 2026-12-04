//
//  ShareViewController.swift
//  Rabbi Ovadiah Yosef Calendar Share Extension
//
//  Share a place into the app (like Android's ACTION_SEND text/plain): a place shared from Maps, a link or any text is found,
//  and after the user confirms it becomes the app's location, saved the way Search For A Place saves it. The app picks it up
//  when it is next opened (`SharedPlace.pendingKey`).
//

import UIKit
import SwiftUI
import CoreLocation
import UniformTypeIdentifiers
import MapKit

final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        let view = SharePlaceView(items: items) { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: nil)
        }
        let host = UIHostingController(rootView: view)
        addChild(host)
        host.view.frame = self.view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        self.view.addSubview(host.view)
        host.didMove(toParent: self)
    }
}

/// A place found from what was shared.
struct SharedPlace: Equatable {
    var name: String
    var latitude: Double
    var longitude: Double
    var timeZone: TimeZone

    /// Set when a shared place was saved; the app reloads its location when it sees it.
    static let pendingKey = "sharedPlacePending"
    static let defaults = UserDefaults(suiteName: "group.com.elyjacobi.Rabbi-Ovadiah-Yosef-Calendar") ?? .standard

    /// Saves it as the app's location, as Search For A Place does.
    func save() {
        let d = Self.defaults
        d.set(name, forKey: "locationName")
        d.set(latitude, forKey: "lat")
        d.set(longitude, forKey: "long")
        // as the app's TimeZone.corrected(): the Jerusalem area's lookups can come back as Hebron or Gaza
        let zone = ["Asia/Hebron", "Asia/Gaza"].contains(timeZone.identifier) ? "Asia/Jerusalem" : timeZone.identifier
        d.set(zone, forKey: "timezone")
        d.set(true, forKey: "useZipcode")
        d.set(false, forKey: "useAdvanced")
        for i in 1...5 { d.set(false, forKey: "useLocation\(i)") }
        d.set(true, forKey: Self.pendingKey)
    }

    // MARK: Finding it

    /// The place in what was shared: a map item (Apple Maps), coordinates in a maps link or card (a short link is followed
    /// first), else the shared text or a name in a link looked up as Search For A Place does.
    static func find(in items: [NSExtensionItem]) async -> SharedPlace? {
        var texts: [String] = []     // plain text (a name or address to look up)
        var cards: [String] = []     // vCards (Apple Maps' location card): only their links and coordinates are used
        var urls: [URL] = []
        for provider in items.flatMap({ $0.attachments ?? [] }) {
            // Apple Maps shares the place itself: its coordinates, name and time zone
            if provider.canLoadObject(ofClass: MKMapItem.self), let item = await loadMapItem(provider),
               let place = await place(from: item) {
                return place
            }
            if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
               let url = await loadURL(provider) {
                urls.append(url)
            }
            if provider.hasItemConformingToTypeIdentifier(UTType.vCard.identifier),
               let card = await loadText(provider, UTType.vCard.identifier) {
                cards.append(card)
            } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
                      let text = await loadText(provider, UTType.plainText.identifier) {
                texts.append(text)
            }
        }
        // links inside the text or the card (Google Maps shares "Name\nhttps://…")
        for text in texts + cards { urls += links(in: text) }
        for url in urls {
            if let c = coordinates(in: url), let place = await reverse(c, name: name(in: url)) { return place }
        }
        for card in cards {
            if let c = coordinates(in: card), let place = await reverse(c, name: nil) { return place }
        }
        // a short link (maps.apple/p/…, maps.app.goo.gl/…) has no coordinates: follow it to the full link
        var followed: [URL] = []
        for url in urls where isShortLink(url) {
            if let full = await resolve(url) {
                followed.append(full)
                if let c = coordinates(in: full), let place = await reverse(c, name: name(in: full)) { return place }
            }
        }
        // the shared words that aren't links, else a name or address in a link
        let query = texts.joined(separator: " ").replacingOccurrences(of: #"https?://\S+"#, with: " ", options: .regularExpression)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        for q in [query] + (urls + followed).compactMap(name(in:)) where !q.isEmpty {
            if let c = coordinates(in: q), let place = await reverse(c, name: nil) { return place }
            if let place = await geocode(q) { return place }
        }
        return nil
    }

    private static func loadMapItem(_ provider: NSItemProvider) async -> MKMapItem? {
        await withCheckedContinuation { done in
            _ = provider.loadObject(ofClass: MKMapItem.self) { item, _ in done.resume(returning: item as? MKMapItem) }
        }
    }

    private static func place(from item: MKMapItem) async -> SharedPlace? {
        let c = item.placemark.coordinate
        guard CLLocationCoordinate2DIsValid(c), c.latitude != 0 || c.longitude != 0 else { return nil }
        let place = await reverse(c, name: item.name)
        guard var place else { return nil }
        if displayName(item.placemark) == nil, let name = item.name { place.name = name }
        if let tz = item.timeZone { place.timeZone = tz }
        return place
    }

    /// A URL item, which apps send as a URL, its text or its bytes.
    private static func loadURL(_ provider: NSItemProvider) async -> URL? {
        let item = try? await provider.loadItem(forTypeIdentifier: UTType.url.identifier)
        if let url = item as? URL { return url }
        if let s = item as? String { return URL(string: s) }
        if let d = item as? Data, let s = String(data: d, encoding: .utf8) { return URL(string: s) }
        return nil
    }

    private static func loadText(_ provider: NSItemProvider, _ type: String) async -> String? {
        let item = try? await provider.loadItem(forTypeIdentifier: type)
        if let s = item as? String { return s }
        if let a = item as? NSAttributedString { return a.string }
        if let d = item as? Data { return String(data: d, encoding: .utf8) }
        if let url = item as? URL, url.isFileURL { return try? String(contentsOf: url, encoding: .utf8) }
        return nil
    }

    /// Every http(s) link in a text.
    static func links(in text: String) -> [URL] {
        guard let re = try? NSRegularExpression(pattern: #"https?://[^\s"<>]+"#) else { return [] }
        return re.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            Range($0.range, in: text).flatMap { URL(string: String(text[$0])) }
        }
    }

    static func isShortLink(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host == "maps.apple" || host.hasSuffix("goo.gl") || (host == "maps.apple.com" && url.path.hasPrefix("/p/"))
    }

    /// Where a short link leads (following its redirects); nil when it can't be reached.
    private static func resolve(_ url: URL) async -> URL? {
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpMethod = "GET"
        guard let (_, response) = try? await URLSession.shared.data(for: request) else { return nil }
        return response.url
    }

    /// "lat,long" in a maps link (Apple Maps ll / coordinate / sll / q, Google Maps q / query / @lat,long).
    static func coordinates(in url: URL) -> CLLocationCoordinate2D? {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        for key in ["ll", "coordinate", "sll", "q", "query", "center", "daddr"] {
            if let v = items.first(where: { $0.name == key })?.value, let c = coordinates(in: v) { return c }
        }
        if let at = url.absoluteString.range(of: "@") {
            return coordinates(in: String(url.absoluteString[at.upperBound...]))
        }
        return nil
    }

    static func coordinates(in text: String) -> CLLocationCoordinate2D? {
        guard let m = text.range(of: #"-?\d{1,2}(\.\d+)?\s*,\s*-?\d{1,3}(\.\d+)?"#, options: .regularExpression) else { return nil }
        let parts = text[m].split(separator: ",").map { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count == 2, let lat = parts[0], let lon = parts[1], abs(lat) <= 90, abs(lon) <= 180 else { return nil }
        return CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }

    /// A place name or address in a link (Apple Maps q / address / name).
    static func name(in url: URL) -> String? {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        for key in ["address", "q", "name"] {
            if let v = items.first(where: { $0.name == key })?.value, !v.isEmpty, coordinates(in: v) == nil { return v }
        }
        return nil
    }

    private static func reverse(_ c: CLLocationCoordinate2D, name: String?) async -> SharedPlace? {
        let placemark = try? await CLGeocoder().reverseGeocodeLocation(CLLocation(latitude: c.latitude, longitude: c.longitude)).first
        return SharedPlace(name: displayName(placemark) ?? name ?? String(format: "%.4f, %.4f", c.latitude, c.longitude),
                           latitude: c.latitude, longitude: c.longitude, timeZone: placemark?.timeZone ?? .current)
    }

    private static func geocode(_ query: String) async -> SharedPlace? {
        guard let placemark = try? await CLGeocoder().geocodeAddressString(query).first, let location = placemark.location else { return nil }
        return SharedPlace(name: displayName(placemark) ?? query, latitude: location.coordinate.latitude,
                           longitude: location.coordinate.longitude, timeZone: placemark.timeZone ?? .current)
    }

    /// "City, Region", as Search For A Place names a place.
    private static func displayName(_ p: CLPlacemark?) -> String? {
        guard let p else { return nil }
        let name = [p.locality, p.administrativeArea].compactMap { $0 }.joined(separator: ", ")
        return name.isEmpty ? nil : name
    }
}

struct SharePlaceView: View {
    let items: [NSExtensionItem]
    let done: () -> Void

    private enum Phase: Equatable { case finding, found(SharedPlace), notFound }
    @State private var phase = Phase.finding
    /// What was shared (debug builds): to see why no place was found.
    @State private var received = ""

    static func describe(_ items: [NSExtensionItem]) async -> String {
        var lines: [String] = []
        for (i, provider) in items.flatMap({ $0.attachments ?? [] }).enumerated() {
            lines.append("#\(i) \(provider.registeredTypeIdentifiers.joined(separator: ", "))")
            for id in provider.registeredTypeIdentifiers {
                let item = try? await provider.loadItem(forTypeIdentifier: id)
                let text: String
                switch item {
                case let u as URL: text = "URL \(u.absoluteString)"
                case let s as String: text = "String \(s)"
                case let d as Data: text = "Data \(d.count) B: \(String(data: d.prefix(300), encoding: .utf8) ?? "(binary)")"
                case let a as NSAttributedString: text = "Attributed \(a.string)"
                case .some(let o): text = "\(type(of: o))"
                case .none: text = "nil"
                }
                lines.append("  \(id): \(text.prefix(400))")
            }
        }
        return lines.joined(separator: "\n")
    }

    var body: some View {
        NavigationView {
            VStack(spacing: 16) {
                switch phase {
                case .finding:
                    ProgressView("Finding the place…")
                case .found(let place):
                    Image(systemName: "mappin.and.ellipse").font(.largeTitle)
                    Text(place.name).font(.title2).bold().multilineTextAlignment(.center)
                    Text(String(format: "%.4f, %.4f", place.latitude, place.longitude)).foregroundStyle(.secondary)
                    Text("Use this place for the zmanim?").multilineTextAlignment(.center)
                    Button {
                        place.save()
                        done()
                    } label: {
                        Text("Use This Place").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                case .notFound:
                    Image(systemName: "mappin.slash").font(.largeTitle)
                    Text("Couldn't find a place in what was shared.").multilineTextAlignment(.center)
                    #if DEBUG
                    ScrollView { Text(received).font(.caption2).textSelection(.enabled) }
                    #endif
                }
            }
            .padding()
            .navigationTitle("Rabbi Ovadia Yosef Calendar")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: done) }
            }
        }
        .navigationViewStyle(.stack)
        .task {
            if let place = await SharedPlace.find(in: items) { phase = .found(place) } else {
                #if DEBUG
                received = await Self.describe(items)
                #endif
                phase = .notFound
            }
        }
    }
}
