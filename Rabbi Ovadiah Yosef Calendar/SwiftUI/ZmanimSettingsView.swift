//
//  ZmanimSettingsView.swift
//  Rabbi Ovadiah Yosef Calendar
//
//  Created by Elyahu Jacobi on 2/24/25.
//

import SwiftUI

struct ZmanimSettingsView: View {
    private static let defaults = UserDefaults.getMyUserDefaults()
    
    @State private var showCandleLightingAlert = false
    @State private var showTekufaOpinionAlert = false
    @State private var showShabbatEndMinutesAlert = false
    @State private var showEndShabbatOpinionAlert = false

    @AppStorage("LuachAmudeiHoraah", store: defaults) private var amudeiHoraahMode = false
    @AppStorage("overrideAHEndShabbatTime", store: defaults) private var overrideShabbatTime = false
    @AppStorage("overrideRTZman", store: defaults) private var alwaysCalcTenthOfDay = false
    @AppStorage("candleLightingOffset", store: defaults) private var candleLightingOffset = 20
    /// The minutes before sunset to choose from (Android's candle_lighting_values). A value typed in an older version is
    /// kept until another is chosen.
    private static let candleLightingChoices = [15, 18, 20, 21, 22, 30, 40]
    @AppStorage("tekufaOpinion", store: defaults) private var tekufaOpinion = 0
    @AppStorage("shabbatOffset", store: defaults) private var shabbatOffset = 40
    @AppStorage("endOfShabbatOpinion", store: defaults) private var endOfShabbatOpinion = 1

    // The weather / terrain / haze switches (same keys and defaults, on, as Android) and the elevation setting
    @AppStorage(ZmanimDataSwitch.useRefractionData, store: defaults) private var useRefractionData: Bool = ZmanimDataSwitch.defaultValue
    @AppStorage(ZmanimDataSwitch.useTerrainData, store: defaults) private var useTerrainData: Bool = ZmanimDataSwitch.defaultValue
    @AppStorage(ZmanimDataSwitch.useHazeTzet, store: defaults) private var useHazeTzet: Bool = ZmanimDataSwitch.defaultValue
    @AppStorage(ZmanimDataSwitch.refrHumidity, store: defaults) private var useHumidity: Bool = false
    // The effective elevation setting; the user's own choice is kept apart from it (see ElevationSetting)
    @AppStorage(ElevationSetting.effectiveKey, store: defaults) private var useElevation: Bool = false
    @State private var hasElevationChoice = defaults.useElevationUserChoice != nil
    /// Whether the place shown has a base level (from the weather / terrain data loaded; see ElevationSetting).
    @State private var baseLevelAvailable = ElevationSetting.isBaseLevelAvailable()
    
    var body: some View {
        Form {
            Section {
                Toggle("Amudei Horaah Mode", isOn: $amudeiHoraahMode)
            } header: {
                VStack {
                    Text("Zemanim Settings").textCase(nil)
                }
            }
            
            Section {
                Button("Tekufa Opinion: \(tekufaOpinionText())") {
                    showTekufaOpinionAlert = true
                }
            } header: {
                VStack {
                    Text("Tekufa Settings").textCase(nil)
                }
            }
            
            Section {
                Toggle("Override the time for Shabbat End", isOn: $overrideShabbatTime)
                
                Button("Minutes till Shabbat Ends: \(ZmanimFactory.shabbatOffset(defaults: Self.defaults))") {
                    if overrideShabbatTime {
                        showShabbatEndMinutesAlert = true
                    }
                }
                .disabled(!overrideShabbatTime)
                
                Button("End Shabbat Opinion: \(endShabbatOpinionText())") {
                    if overrideShabbatTime {
                        showEndShabbatOpinionAlert = true
                    }
                }
                .disabled(!overrideShabbatTime)
            } header: {
                VStack {
                    Text("Shabbat/Chag Settings").textCase(nil)
                }
            }
            
            Section {
                Toggle("Always use a 10th of the day for Rabbenu Tam", isOn: $alwaysCalcTenthOfDay)
                
                Button("Candle Lighting Time: \(candleLightingOffset) min before sunset") {
                    showCandleLightingAlert = true
                }
            } header: {
                VStack {
                    Text("Other Settings").textCase(nil)
                }
            }
            
            Section {
                Toggle(isOn: $useRefractionData) {
                    Label("Weather", systemImage: "cloud.sun")
                }
                .onChange(of: useRefractionData) { _ in
                    dataSwitchChanged()
                }
            } header: {
                Text("Weather, Terrain & Haze").textCase(nil)
            } footer: {
                Text("Compute sunrise and sunset through the actual air of the day (Open-Meteo and the ROYZmanim refraction server). Weather data by Open-Meteo.com.")
            }
            Section {
                Toggle(isOn: $useHumidity) {
                    Label("Humidity in the Refraction", systemImage: "drop")
                }
                .disabled(!useRefractionData)
                .onChange(of: useHumidity) { _ in
                    dataSwitchChanged()
                }
            } footer: {
                Text("Include water vapor in the refraction of the weather. Moves sunrise and sunset by a few seconds at most. Dew points by Open-Meteo.com.")
            }
            Section {
                Toggle(isOn: $useTerrainData) {
                    Label("Terrain (visible sunrise)", systemImage: "sunrise")
                }
                .onChange(of: useTerrainData) { _ in
                    dataSwitchChanged()
                }
            } footer: {
                Text("Compute the visible sunrise over the terrain around you (the ROYZmanim refraction server). Off: the sea-level sunrise.")
            }
            Section {
                Toggle(isOn: $useHazeTzet) {
                    Label("Haze for Shabbat Ends", systemImage: "sun.haze")
                }
                .onChange(of: useHazeTzet) { _ in
                    dataSwitchChanged()
                }
            } footer: {
                Text("Move the time Shabbat ends by degrees (Luach Amudei Horaah) by the haze of the evening: later on hazy evenings, earlier on clear ones, by at most 15 minutes. Haze data by Open-Meteo.com.")
            }
            Section {
                Toggle(isOn: Binding(get: { useElevation }, set: { newValue in
                    Self.defaults.setUseElevationByUser(newValue)
                    elevationSettingChanged()
                })) {
                    Label("Use Elevation", systemImage: "arrow.up.and.down")
                }
                if hasElevationChoice {
                    Button("Use the Default") {
                        Self.defaults.resetUseElevationToDefault()
                        elevationSettingChanged()
                    }
                }
            } footer: {
                Text("By default, elevation is on wherever the base level (the height of the land the horizon lies on) can be loaded; otherwise it is on in Israel and off outside it. Your own choice is always kept, even in Israel.")
                    + Text(" ")
                    + (hasElevationChoice ? Text("You chose this setting.") : Text("Now following the default."))
                    + Text(" ")
                    + (baseLevelAvailable ? Text("A base level was found for this place.") : Text("No base level was found for this place (yet)."))
            }
            .onAppear {
                baseLevelAvailable = ElevationSetting.isBaseLevelAvailable()
            }
            Section {
                NavigationLink {
                    DataSourcesView()
                } label: {
                    Label("Data Sources", systemImage: "info.circle")
                }
            }
        }
        .navigationTitle("Zemanim Settings")
        
        .confirmationDialog("Candle Lighting Time", isPresented: $showCandleLightingAlert, titleVisibility: .visible) {
            // the same choices as Android's candle_lighting_values
            ForEach(Self.candleLightingChoices, id: \.self) { minutes in
                Button("\(minutes) Minutes") { candleLightingOffset = minutes }
            }
        }
        
        .confirmationDialog("Choose Tekufa Opinion", isPresented: $showTekufaOpinionAlert, titleVisibility: .visible) {
            Button("12PM start time (Ohr Hachaim)") { tekufaOpinion = 1 }
            Button("11:39AM start time (Amudei Horaah)") { tekufaOpinion = 2 }
            Button("Show Both") { tekufaOpinion = 3 }
            Button("Calendar Based") { tekufaOpinion = 0 }
        }
        
        .alert("Set Minutes till Shabbat Ends", isPresented: $showShabbatEndMinutesAlert) {
            TextField("Minutes", value: $shabbatOffset, format: .number)
                .keyboardType(.numberPad)
            Button("Save", role: .cancel) { }
        }
        
        .confirmationDialog("Choose End Shabbat Opinion", isPresented: $showEndShabbatOpinionAlert, titleVisibility: .visible) {
            Button("Regular Minutes") { endOfShabbatOpinion = 1 }
            Button("7.165 Degrees") { endOfShabbatOpinion = 2 }
            Button("Lesser of the two") { endOfShabbatOpinion = 3 }
        }
    }
    
    /// After the user changes elevation here: refresh the switch, the app's copy and the notifications.
    private func elevationSettingChanged() {
        hasElevationChoice = Self.defaults.useElevationUserChoice != nil
        useElevation = Self.defaults.bool(forKey: ElevationSetting.effectiveKey)
        GlobalStruct.useElevation = useElevation
        baseLevelAvailable = ElevationSetting.isBaseLevelAvailable()
        NotificationManager.instance.initializeLocationObjectsAndSetNotifications()
        ROYZmanim.dataSettingsChanged() // the zmanim screen makes a new calendar with the new setting
    }

    /// After the user turns weather, terrain or haze on or off: the zmanim screen loads the data now in use (or drops it) and
    /// then refreshes the list, the widgets, the notifications and the watch.
    private func dataSwitchChanged() {
        NotificationManager.instance.initializeLocationObjectsAndSetNotifications() // the switches move the zmanim the notifications use
        ROYZmanim.dataSettingsChanged()
        baseLevelAvailable = ElevationSetting.isBaseLevelAvailable()
    }

    private func tekufaOpinionText() -> String {
        switch tekufaOpinion {
        case 1: return "12PM (Ohr Hachaim)".localized()
        case 2: return "11:39AM (Amudei Horaah)".localized()
        case 3: return "Show Both".localized()
        default: return "Calendar Based".localized()
        }
    }
    
    private func endShabbatOpinionText() -> String {
        switch endOfShabbatOpinion {
        case 1: return "Regular Minutes".localized()
        case 2: return "7.165 Degrees".localized()
        case 3: return "Lesser of the two".localized()
        default: return "Calendar Based".localized()
        }
    }
}


#Preview {
    ZmanimSettingsView()
}
