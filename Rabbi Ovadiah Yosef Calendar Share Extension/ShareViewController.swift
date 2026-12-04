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
        d.set(timeZone.identifier, forKey: "timezone")
        d.set(true, forKey: "useZipcode")
        d.set(false, forKey: "useAdvanced")
        for i in 1...5 { d.set(false, forKey: "useLocation\(i)") }
        d.set(true, forKey: Self.pendingKey)
    }

    // MARK: Finding it

    /// The shared text and link, then the place: from coordinates in a maps link, else by looking up the text.
    static func find(in items: [NSExtensionItem]) async -> SharedPlace? {
        var texts: [String] = []
        var urls: [URL] = []
        for provider in items.flatMap({ $0.attachments ?? [] }) {
            if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
               let url = try? await provider.loadItem(forTypeIdentifier: UTType.url.identifier) as? URL {
                urls.append(url)
            } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
                      let text = try? await provider.loadItem(forTypeIdentifier: UTType.plainText.identifier) as? String {
                texts.append(text)
            }
        }
        // links inside the text (Google Maps shares "Name\nhttps://…")
        for text in texts {
            for word in text.split(whereSeparator: \.isWhitespace) where word.hasPrefix("http") {
                if let url = URL(string: String(word)) { urls.append(url) }
            }
        }
        for url in urls {
            if let c = coordinates(in: url), let place = await reverse(c, name: name(in: url)) { return place }
        }
        // the words that aren't links, else a name or address in a link
        let query = texts.joined(separator: " ").split(whereSeparator: \.isWhitespace)
            .filter { !$0.hasPrefix("http") }.joined(separator: " ")
        for q in [query] + urls.compactMap(name(in:)) where !q.isEmpty {
            if let c = coordinates(in: q), let place = await reverse(c, name: nil) { return place }
            if let place = await geocode(q) { return place }
        }
        return nil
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
            if let place = await SharedPlace.find(in: items) { phase = .found(place) } else { phase = .notFound }
        }
    }
}
