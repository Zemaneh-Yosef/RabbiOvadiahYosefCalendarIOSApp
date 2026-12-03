//
//  WatchInterface.swift
//  Rabbi Ovadiah Yosef Calendar watchOS Watch App
//
//  Created by User on 12/10/23.
//

import Foundation
import WatchKit
import WatchConnectivity

class InterfaceController: WCSessionDelegate, ObservableObject {
    func isEqual(_ object: Any?) -> Bool {
        return true
    }
    
    var superclass: AnyClass?
    
    func `self`() -> Self {
        return self
    }
    
    func perform(_ aSelector: Selector!) -> Unmanaged<AnyObject>! {
        return nil
    }
    
    func perform(_ aSelector: Selector!, with object: Any!) -> Unmanaged<AnyObject>! {
        return nil
    }
    
    func perform(_ aSelector: Selector!, with object1: Any!, with object2: Any!) -> Unmanaged<AnyObject>! {
        return nil
    }
    
    func isProxy() -> Bool {
        return true
    }
    
    func isKind(of aClass: AnyClass) -> Bool {
        return true
    }
    
    func isMember(of aClass: AnyClass) -> Bool {
        return true
    }
    
    func conforms(to aProtocol: Protocol) -> Bool {
        return true
    }
    
    func responds(to aSelector: Selector!) -> Bool {
        return true
    }
    
    @Published var hash: Int
    
    @Published var description: String
        
    init() {
        hash = 1
        description = "זמני יוסף"
        if WCSession.isSupported() {
            let session = WCSession.default
            session.delegate = self
            session.activate()
        }
    }
    
    func session(_ session: WCSession, didReceiveMessageData messageData: Data) {}
    
    func sessionCompanionAppInstalledDidChange(_ session: WCSession) {}
    
    func session(_ session: WCSession, didReceive file: WCSessionFile) {}
    
    func sessionReachabilityDidChange(_ session: WCSession) {}
    
    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        if activationState == .activated && !session.receivedApplicationContext.isEmpty {
            apply(session.receivedApplicationContext)
        }
    }
    
    func session(_ session: WCSession, didReceiveMessage message: [String : Any]) {
        apply(message)
    }
    
    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String : Any]) {
        apply(applicationContext)
    }
    
    /// Settings the phone only sends when they have a value; without one the shared code uses its defaults. (The user's own
    /// elevation choice is absent when they never chose. The synced zmanim table is not in this list: the phone sends it only
    /// once it has built one, and until then the watch keeps its last, which counts only for its own place.)
    private static let optionalNumberKeys = ["tekufaOpinion", "plagOpinion", "candleLightingOffset", "shabbatOffset", "endOfShabbatOpinion",
                                             ElevationSetting.userChoiceKey]
    
    /// Stores the phone's settings as they are (a 0 stays 0 instead of meaning "not set").
    private func apply(_ settings: [String : Any]) {
        DispatchQueue.main.async {
            for (key, value) in settings {
                UserDefaults.standard.set(value, forKey: key)
            }
            for key in InterfaceController.optionalNumberKeys where settings[key] == nil {
                UserDefaults.standard.removeObject(forKey: key)
            }
            UserDefaults.standard.setValue(true, forKey: "hasGottenDataFromApp")
            self.hash += 1
            self.objectWillChange.send()
        }
    }
}
