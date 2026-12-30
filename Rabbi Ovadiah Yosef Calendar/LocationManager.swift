//
//  LocationManager.swift
//  Rabbeinu Tam
//
//  Created by Elyahu on 1/22/22.
//

import Foundation
import CoreLocation
import ROYZmanimKit

class LocationManager: NSObject, CLLocationManagerDelegate {
    static let shared = LocationManager()

    /// How long to wait for a location before answering with nil.
    static let timeout: TimeInterval = 30
    /// A name found for a place this close (in meters) is reused instead of looking it up again.
    static let sameNameDistance: CLLocationDistance = 1000

    /// Created on the main thread the first time it is needed: CLLocationManager only delivers updates on the thread it was created on,
    /// so creating it on a background thread (e.g. the first call coming from a background queue) meant no location ever arrived.
    private var _manager: CLLocationManager?
    var manager: CLLocationManager {
        if let _manager { return _manager }
        let created = CLLocationManager()
        created.delegate = self
        _manager = created
        return created
    }

    /// Everyone waiting for the current location request. They all get the same answer, exactly once, on the main thread.
    private var waiting: [(CLLocation?) -> Void] = []
    private var requestID = 0

    /// Gets the device location once. The completion is always called exactly once, on the main thread: with the location,
    /// or with nil if access is denied, location services fail or no location arrives in time.
    /// Calls made while a request is already running share its answer instead of starting another one.
    public func getUserLocation(timeout: TimeInterval = LocationManager.timeout, completion: @escaping ((CLLocation?) -> Void)) {
        DispatchQueue.main.async { [self] in
            waiting.append(completion)
            guard waiting.count == 1 else { return } // a request is already running
            requestID += 1
            let thisRequest = requestID
            let status = manager.authorizationStatus
            if status == .denied || status == .restricted {
                finish(with: nil)
                return
            }
            manager.requestAlwaysAuthorization()
            manager.startUpdatingLocation()
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
                guard let self, self.requestID == thisRequest, !self.waiting.isEmpty else { return }
                self.finish(with: nil)
            }
        }
    }

    private func finish(with location: CLLocation?) {
        manager.stopUpdatingLocation()
        requestID += 1 // cancels this request's timeout
        let callbacks = waiting
        waiting = []
        let steadyLocation = location.map(Self.steady)
        callbacks.forEach { $0(steadyLocation) }
    }

    /// The position to use for a new fix (the Android app's LocationResolver.steady): the last one unless the new one shows that the
    /// phone has moved (`PositionNoise`), else the new one, which becomes the last. So opening the app again in the same place
    /// gives the same coordinates: the zmanim don't move by fractions of a second each time, and the visible sunrise computed
    /// and stored for the exact place is found again instead of computed again.
    static func steady(_ location: CLLocation) -> CLLocation {
        let defaults = UserDefaults.getMyUserDefaults()
        if defaults.object(forKey: "steadyFixLat") != nil && defaults.object(forKey: "steadyFixLong") != nil {
            let last = CLLocation(latitude: defaults.double(forKey: "steadyFixLat"), longitude: defaults.double(forKey: "steadyFixLong"))
            // (one kept by an older version of the app has no accuracy: taken to be as good as the new one)
            if PositionNoise.isSamePlace(metres: last.distance(from: location), accuracy: location.horizontalAccuracy,
                                         lastAccuracy: defaults.object(forKey: "steadyFixAccuracy") as? Double) {
                return CLLocation(coordinate: last.coordinate, altitude: location.altitude, horizontalAccuracy: location.horizontalAccuracy,
                                  verticalAccuracy: location.verticalAccuracy, course: location.course, speed: location.speed,
                                  timestamp: location.timestamp)
            }
        }
        defaults.set(location.coordinate.latitude, forKey: "steadyFixLat")
        defaults.set(location.coordinate.longitude, forKey: "steadyFixLong")
        defaults.set(location.horizontalAccuracy, forKey: "steadyFixAccuracy")
        return location
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        if waiting.isEmpty {
            manager.stopUpdatingLocation() // a late update after we already answered
            return
        }
        finish(with: location)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        print(error)
        // "Location unknown" only means Core Location has no fix yet and is still trying, so keep waiting (the timeout still applies).
        if let clError = error as? CLError, clError.code == .locationUnknown {
            return
        }
        if !waiting.isEmpty {
            finish(with: nil)
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        if (status == .denied || status == .restricted) && !waiting.isEmpty {
            finish(with: nil) // the user said no: answer now instead of waiting for the timeout
        }
    }

    // MARK: - Place names

    /// The last place we looked up, so the same spot is not looked up again (Apple limits how often an app may look up places).
    private var cachedLocation: CLLocation?
    private var cachedPlacemark: CLPlacemark?
    /// Lookups waiting for the one already in progress. Only one runs at a time, because extra concurrent ones are refused by Apple.
    private var placemarkWaiting: [(location: CLLocation, completion: (CLPlacemark?) -> Void)] = []
    private let geocoder = CLGeocoder()

    /// Looks up the place at a location, once at a time and with a small cache. Calls back on the main thread, with nil on failure.
    func reversePlacemark(for location: CLLocation, completion: @escaping (CLPlacemark?) -> Void) {
        DispatchQueue.main.async { [self] in
            if let cachedLocation, let cachedPlacemark, cachedLocation.distance(from: location) < Self.sameNameDistance {
                completion(cachedPlacemark)
                return
            }
            placemarkWaiting.append((location, completion))
            guard placemarkWaiting.count == 1 else { return } // a lookup is already running; it answers everyone
            geocoder.reverseGeocodeLocation(location, preferredLocale: nil) { [self] placemarks, error in
                DispatchQueue.main.async { [self] in
                    let placemark = error == nil ? placemarks?.first : nil
                    if let placemark {
                        cachedLocation = location
                        cachedPlacemark = placemark
                    } else {
                        print("Error getting location name: \(String(describing: error))")
                    }
                    let callbacks = placemarkWaiting
                    placemarkWaiting = []
                    for waiter in callbacks {
                        // Everyone asked within moments of each other, almost always for the same place.
                        if placemark != nil && waiter.location.distance(from: location) >= Self.sameNameDistance {
                            reversePlacemark(for: waiter.location, completion: waiter.completion) // somewhere else: look it up separately
                        } else {
                            waiter.completion(placemark)
                        }
                    }
                }
            }
        }
    }

    public func resolveLocationName(with location: CLLocation, completion: @escaping ((String?) -> Void)) {
        reversePlacemark(for: location) { place in
            guard let place else {
                completion(nil)
                return
            }
            completion(LocationManager.formatName(place))
        }
    }

    /// A shorter name, "City, State", used as the subtitle of notifications.
    public func resolveShortLocationName(with location: CLLocation, completion: @escaping ((String?) -> Void)) {
        reversePlacemark(for: location) { place in
            guard let place else {
                completion(nil)
                return
            }
            var name = place.locality ?? ""
            if let adminRegion = place.administrativeArea {
                name += ", \(adminRegion)"
            }
            completion(name)
        }
    }

    static func formatName(_ place: CLPlacemark) -> String {
        var name = ""
        var strings = Array<String>()

        let useSubLocalOnly = place.locality?.split(separator: " ").compactMap({ $0.first.map(String.init) }).joined() == place.administrativeArea

        if let subLocality = place.subLocality {
            strings.append(subLocality)
        }

        if !useSubLocalOnly, let locality = place.locality {
            strings.append(locality)
        }

        if let adminRegion = place.administrativeArea, !adminRegion.contains(place.locality ?? "") {
            strings.append(adminRegion)
        }

        name = strings.joined(separator: ", ")

        if let zipcode = place.postalCode {
            name += " (\(zipcode))"
        }

        return name
    }
}
