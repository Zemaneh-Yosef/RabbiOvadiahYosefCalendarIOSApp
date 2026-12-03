//
//  LSGeoLookup.swift
//  LSGeo
//
//  Created by Thomas Hocking on 11/18/16.
//  Copyright © 2016 Thomas Hocking. All rights reserved.
//

import Foundation
import ROYZmanimKit


enum GeoError : Int{
    case authorizationExceptionError = 10
    case otherError = 12
    case databaseTimeoutError = 13
    case invalidParameterError = 14
    case noResultsFoundError = 15
    case duplicateExceptionError = 16
    case postalCodeNotFoundError = 17
    case dailyCreditLimitExceededError = 18
    case hourlyCreditLimitExceededError = 19
    case weeklyCreditLimitExceededError = 20
    case invalidInputError = 21
    case serverOverloadError = 22
    case serviceNotImplementedError = 23
}

protocol GeoLookupDelegate {
    
    func geoNamesLookup(handler:LSGeoLookup, networkIsActive:Bool)
    func geoNamesLookup(handler:LSGeoLookup, failedWithError:Error)
    func geoNamesLookup(handler:LSGeoLookup, geoNamesFound:[Any], totalFound:Int)
}


let findNearbyURL = "http://api.geonames.org/findNearbyJSON?lat=%.8f&lng=%.8f&style=FULL&username=%@"

let nearbyToponymsURL = "http://api.geonames.org/findNearbyJSON?lat=%.8f&lng=%.8f&maxRows=%d&radius=%.3f&style=FULL&username=%@"

let findNearbyWikipediaURL = "http://api.geonames.org/findNearbyWikipediaJSON?lat=%.8f&lng=%.8f&maxRows=%d&radius=%.3f&style=FULL&username=%@&lang=%@"

let searchURL = "http://api.geonames.org/searchJSON?q=%@&maxRows=%d&startRow=%d&lang=%@&isNameRequired=true&style=FULL&username=%@"

let nearbyPOI = "http://api.geonames.org/findNearbyPOIsOSMJSON?lat=%.8f&lng=%.8f&username=%@"

let nearbyPOIMaxRows = "http://api.geonames.org/findNearbyPOIsOSMJSON?lat=%.8f&lng=%.8f&maxRows=%d&username=%@"

let nearbyPOIRadius = "http://api.geonames.org/findNearbyPOIsOSMJSON?lat=%.8f&lng=%.8f&radius=%.3f&username=%@"

let nearbyPOIMaxAndRadius = "http://api.geonames.org/findNearbyPOIsOSMJSON?lat=%.8f&lng=%.8f&maxRows=%d&radius=%d&username=%@"

let errorDomain = "org.geonames"

class LSGeoLookup: NSObject, URLSessionDelegate{
    var dataConnection:URLSession?
    var done:Bool?
    var dataBuffer:NSMutableData?
    var userID:String?
    var delegate:GeoLookupDelegate?
    
    
    init(withUserID id:String) {
        self.userID = id
    }
    
    func findNearbyPlaceName(latitude:Double, longitude:Double){
        let urlString = String(format: findNearbyURL, latitude, longitude, self.userID!)
        self.sendRequestWithURLString(urlString: urlString, keyname: "geonames")
    }
    
    func findNearbyPlacesOfInterest(latitude:Double, longitude:Double){
        let urlString = String(format: nearbyPOI, latitude, longitude, self.userID!)
        self.sendRequestWithURLString(urlString: urlString, keyname: "poi")
    }
    
    func findNearbyPlacesOfInterest(latitude:Double, longitude:Double, maxRows:Int, radius:Int){
        let urlString = String(format: nearbyPOIMaxAndRadius, latitude, longitude, maxRows, radius, self.userID!)
        self.sendRequestWithURLString(urlString: urlString, keyname: "poi")
    }
    
    private func sendRequestWithURLString(urlString:String, keyname:String){
        let url: URL = URL(string: urlString)!
        self.done = false
        let request1: URLRequest = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60.0)
        
        self.dataConnection = URLSession(configuration: .default)
        self.delegate?.geoNamesLookup(handler: self, networkIsActive: true)
        
        self.dataConnection?.dataTask(with: request1, completionHandler: { (data, response, error) in
            do {
                if data != nil{
                    if let jsonResult = try JSONSerialization.jsonObject(with: data!, options: []) as? NSDictionary {
                        let geoNames:[Any] = jsonResult.object(forKey: keyname) as! [Any]
                        var total = geoNames.count
                        if (jsonResult.object(forKey: TotalResultsCountKey) != nil){
                            total = Int( (jsonResult.object(forKey: TotalResultsCountKey) as! String) )!
                        }
                        self.delegate?.geoNamesLookup(handler: self, geoNamesFound: geoNames, totalFound: total)
                        self.delegate?.geoNamesLookup(handler: self, networkIsActive: true)
                        
                        print("ASynchronous\(jsonResult)")
                    }
                }
            } catch let error as NSError {
                print(error.localizedDescription)
            }
            
        }).resume()
        
    }
    
    
    func findNearbyToponymsForLatitude(latitude:Double, longitude:Double, maxRows:Int, radius:Double){
        let urlString = String(format: nearbyToponymsURL, latitude, longitude, maxRows, radius ,self.userID!)
        self.sendRequestWithURLString(urlString: urlString, keyname: "geonames")
    }
    
    func findNearbyWikipediaForLatitude(latitude:Double, longitude:Double, maxRows:Int, radius:Double, languageCode:String){
        var langCode = languageCode
        if languageCode == ""{
            langCode = "en"
        }
        
        let urlString = String(format: nearbyToponymsURL, latitude, longitude, maxRows, radius ,self.userID!, langCode)
        //not proper keyname, see constants
        self.sendRequestWithURLString(urlString: urlString, keyname: "geonames")
    }
    
    func search(query:String, maxRows:Int, startRow:Int, languageCode:String){
        //english default
        var mRows = maxRows
        if maxRows > 1000{
            mRows = 1000
        }
        
        let escQuery = query.addingPercentEncoding(withAllowedCharacters: .urlHostAllowed)
        
        let urlString = String(format: searchURL, escQuery!, mRows, startRow, "en", self.userID!)
        //might be able to change keyname here too
        self.sendRequestWithURLString(urlString: urlString, keyname: "geonames")
    }
    
    func cancel(){
        let lockQueue = DispatchQueue(label: "com.lion.LockQueue")
        lockQueue.sync() {
            print("canceled")
            self.dataConnection?.invalidateAndCancel()
            done = true
        }
    }
    
    func findElevationGtopo30(latitude: Double, longitude: Double, completion: @escaping (NSNumber?) -> Void) {
        let urlString = "http://api.geonames.org/gtopo30JSON?lat=\(latitude)&lng=\(longitude)&username=\(self.userID!)"
        return self.sendElevationRequestWithURLString(urlString: urlString, keyname: "gtopo30", completion: completion)
    }
    
    func findElevationSRTM3(latitude: Double, longitude: Double, completion: @escaping (NSNumber?) -> Void) {
        let urlString = "http://api.geonames.org/srtm3JSON?lat=\(latitude)&lng=\(longitude)&username=\(self.userID!)"
        return self.sendElevationRequestWithURLString(urlString: urlString, keyname: "srtm3", completion: completion)
    }
    
    func findElevationAstergdem(latitude: Double, longitude: Double, completion: @escaping (NSNumber?) -> Void) {
        let urlString = "http://api.geonames.org/astergdemJSON?lat=\(latitude)&lng=\(longitude)&username=\(self.userID!)"
        return self.sendElevationRequestWithURLString(urlString: urlString, keyname: "astergdem", completion: completion)
    }
    
    func sendElevationRequestWithURLString(urlString:String, keyname:String, completion: @escaping (NSNumber?) -> Void) {
        // The completion is called exactly once, with nil when anything goes wrong (offline, GeoNames refusing the request,
        // unexpected JSON). Callers wait on it with a DispatchGroup, so skipping it would leave them waiting forever.
        guard let url = URL(string: urlString) else {
            completion(nil)
            return
        }
        self.done = false
        let request1: URLRequest = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60.0)
        
        self.dataConnection = URLSession(configuration: .default)
        self.delegate?.geoNamesLookup(handler: self, networkIsActive: true)
        
        let session = self.dataConnection
        session?.dataTask(with: request1, completionHandler: { (data, response, error) in
            defer { session?.finishTasksAndInvalidate() } // one session per request; let it go when done
            guard let data = data, error == nil,
                  let jsonResult = (try? JSONSerialization.jsonObject(with: data, options: [])) as? NSDictionary else {
                if let error = error { print(error.localizedDescription) }
                completion(nil)
                return
            }
            if let value = jsonResult.object(forKey: keyname) {
                if let geoNames = value as? [Any] {
                    self.delegate?.geoNamesLookup(handler: self, geoNamesFound: geoNames, totalFound: geoNames.count)
                    completion(nil)
                } else if let elevation = value as? NSNumber {
                    completion(elevation)
                } else {
                    self.delegate?.geoNamesLookup(handler: self, failedWithError: NSError(domain: errorDomain, code: GeoError.otherError.rawValue, userInfo: [NSLocalizedDescriptionKey: "Unable to parse JSON"]))
                    completion(nil)
                }
            } else {
                self.delegate?.geoNamesLookup(handler: self, failedWithError: NSError(domain: errorDomain, code: GeoError.otherError.rawValue, userInfo: [NSLocalizedDescriptionKey: "Keyname not found in JSON"]))
                completion(nil)
            }
        }).resume()
        
    }
}

// MARK: - The ground elevation of a place

extension LSGeoLookup {
    /// The ground height (m above sea level) at a point, as the Android app finds it: the refraction server's terrain tiles
    /// (the heights its horizons use), else the AWS Terrain Tiles; GeoNames' average of three elevation sets only when neither
    /// answers. Calls back once on `queue`, with nil when every source failed (nothing should be saved then, so a later
    /// lookup tries again).
    static func groundElevation(latitude: Double, longitude: Double, queue: DispatchQueue = .main, completion: @escaping (Double?) -> Void) {
        Task.detached(priority: .utility) {
            let tiles = TerrainTiles(cacheDirectory: ROYZmanim.cacheDirectory, decodeImagery: nil)
            if let ground = await tiles.groundHeight(lat: latitude, lon: longitude), ground.isFinite {
                let meters = max(0, (ground * 100).rounded() / 100)
                queue.async { completion(meters) }
                return
            }
            geoNamesAverage(latitude: latitude, longitude: longitude) { average in queue.async { completion(average) } }
        }
    }

    /// GeoNames' gtopo30, SRTM3 and ASTER GDEM elevations, averaged over those that answered with a height above 0.
    private static func geoNamesAverage(latitude: Double, longitude: Double, completion: @escaping (Double?) -> Void) {
        let lookup = LSGeoLookup(withUserID: "Elyahu41")
        let group = DispatchGroup()
        let lock = NSLock()
        var heights: [Int] = []
        let add: (NSNumber?) -> Void = { value in
            if let value, value.intValue > 0 { lock.lock(); heights.append(value.intValue); lock.unlock() }
            group.leave()
        }
        group.enter(); lookup.findElevationGtopo30(latitude: latitude, longitude: longitude, completion: add)
        group.enter(); lookup.findElevationSRTM3(latitude: latitude, longitude: longitude, completion: add)
        group.enter(); lookup.findElevationAstergdem(latitude: latitude, longitude: longitude, completion: add)
        group.notify(queue: .global(qos: .utility)) {
            completion(heights.isEmpty ? nil : Double(heights.reduce(0, +)) / Double(heights.count))
        }
    }
}
