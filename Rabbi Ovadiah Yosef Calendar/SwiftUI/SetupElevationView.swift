//
//  SetupElevationView.swift
//  Rabbi Ovadiah Yosef Calendar
//
//  Created by Elyahu Jacobi on 5/13/25.
//

import SwiftUI

struct SetupElevationView: View {
    /// The current location's name: its elevation is stored under "elevation" + this.
    var locationName: String = ""
    @State private var text: String = ""
    @State private var showManualAlert = false
    @State private var showAlert = false
    @State private var alertMessage = "Please only enter numbers and decimals! For example: 30.0".localized()
    @State private var isLoading = false
    @State private var showDownloadFailedAlert = false

    private let acceptableCharacters = CharacterSet(charactersIn: "0123456789.")

    var body: some View {
        ZStack {
            ScrollView {
                Text(currentElevationText)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
                Text(Locale.isHebrewLocale() ? hebrewText : englishText)
                    .font(.body)
                    .multilineTextAlignment(.center)
                    .padding()
                
                Button {
                    text = "0"
                    handleManualInput(useElevation: false)
                } label: {
                    Text("Use Mishor (Sea Level) Sunrise/Sunset")
                        .foregroundStyle(.black)
                        .font(.title3.bold())
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        .padding()
                        .frame(maxWidth: .infinity)
                        .background(
                            LinearGradient(
                                gradient: Gradient(colors: [Color("Gold"), Color("GoldStart"), Color("Gold")]),
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                
                Button {
                    showManualAlert = true
                } label: {
                    Text("Enter Elevation Manually")
                        .foregroundStyle(.black)
                        .font(.title3.bold())
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        .padding()
                        .frame(maxWidth: .infinity)
                        .background(
                            LinearGradient(
                                gradient: Gradient(colors: [Color("Gold"), Color("GoldStart"), Color("Gold")]),
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                
                Text("If you want the ground height from the ROYZmanim terrain server (the same terrain the visible sunrise uses), press this button:")
                    .font(.body)
                    .multilineTextAlignment(.center)
                    .padding([.top, .horizontal])
                Button {
                    fetchElevationFromSources()
                } label: {
                    Text("ROYZmanim terrain")
                        .foregroundStyle(.black)
                        .font(.title3.bold())
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        .padding()
                        .frame(maxWidth: .infinity)
                        .background(
                            LinearGradient(
                                gradient: Gradient(colors: [Color("Gold"), Color("GoldStart"), Color("Gold")]),
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }
            }
            .navigationTitle("Setup Elevation")
            .padding()
            .alert("Could not get the elevation", isPresented: $showDownloadFailedAlert) {
                Button("OK") {}
            } message: {
                Text("The elevation could not be downloaded. Check your internet connection and try again, or enter it manually.")
            }
            .alert("Invalid input", isPresented: $showAlert) {
                Button("OK") {}
            } message: {
                Text(alertMessage)
            }
            .alert("Enter elevation in meters", isPresented: $showManualAlert) {
                TextField(text: $text, prompt: Text("ex: 30.0")) {}
                Button("OK") {
                    handleManualInput()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Enter elevation in meters")
            }
            if isLoading {
                Color.black.opacity(0.25)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .frame(maxWidth: .infinity)
                ProgressView("Downloading...")
                    .progressViewStyle(CircularProgressViewStyle(tint: .white))
                    .foregroundStyle(.white)
            }
        }
    }

    private func handleManualInput(useElevation: Bool = true) {
        guard !text.isEmpty else { return }

        if CharacterSet(charactersIn: text).isSubset(of: acceptableCharacters) && text.range(of: "^[0-9]+(\\.[0-9]+)?$", options: .regularExpression) != nil { // a whole or decimal number of meters, as on Android
            setUseElevation(useElevation)
            GroundElevation.markSetByUser(UserDefaults.getMyUserDefaults(), locationName) // typed (or Mishor): not looked up again
            NotificationCenter.default.post(name: NSNotification.Name("elevation"), object: text)
            goBackToRootView()
        } else {
            showAlert = true
        }
    }

    private func fetchElevationFromSources() {
        isLoading = true
        // the ground height from the ROYZmanim terrain server (else AWS's, temporary), stored for the location
        GroundElevation.lookUpAndStore(UserDefaults.getMyUserDefaults(), name: locationName,
                                       latitude: GlobalStruct.geoLocation.latitude, longitude: GlobalStruct.geoLocation.longitude) { ground in
            guard let ground else { // every source failed (offline), and there was none: keep the current elevation
                isLoading = false
                showDownloadFailedAlert = true
                return
            }
            setUseElevation(true)
            NotificationCenter.default.post(name: NSNotification.Name("elevation"), object: String(ground))
            isLoading = false
            goBackToRootView()
        }
    }
    
    /// The location and the elevation used for it (or Mishor), so the user knows what is set before changing it (as on Android),
    /// with a note when it is AWS's temporary stand-in.
    private var currentElevationText: String {
        let defaults = UserDefaults.getMyUserDefaults()
        let value = defaults.bool(forKey: "useElevation")
            ? String(defaults.double(forKey: "elevation" + locationName)) + " " + "meters".localized()
            : "Mishor (Sea Level)".localized()
        return locationName + "\n" + "Elevation:".localized() + " " + value + temporaryElevationNote(defaults)
    }

    /// For AWS's stand-in: that it is temporary, and when the ROYZmanim terrain server expected its own height to be ready (it
    /// replaces the stand-in then, and the times move with it). Empty for any other elevation.
    private func temporaryElevationNote(_ defaults: UserDefaults) -> String {
        guard defaults.bool(forKey: "useElevation"), GroundElevation.hasTemporaryElevation(defaults, locationName) else { return "" }
        let left = (GroundElevation.serverReadyAt(defaults, locationName)?.timeIntervalSinceNow ?? 0)
        if left <= 0 {
            return "\n" + "(temporary, from the AWS Terrain Tiles: the height from the ROYZmanim terrain server replaces it once it is ready)".localized()
        }
        let minutes = max(1, Int((left / 60).rounded()))
        return "\n" + String.localizedStringWithFormat(NSLocalizedString("(temporary, from the AWS Terrain Tiles: the ROYZmanim terrain server is preparing this area, ready in about %lld minutes)", comment: ""), minutes)
    }

    private func setUseElevation(_ useElevation: Bool) {
        UserDefaults.getMyUserDefaults().setUseElevationByUser(useElevation) // chosen here by the user
        GlobalStruct.useElevation = useElevation
    }

    private func goBackToRootView() {
        guard let firstScene = UIApplication.shared.connectedScenes.first as? UIWindowScene else {
          return
        }
        guard let firstWindow = firstScene.windows.first else {
          return
        }
        firstWindow.rootViewController = UIHostingController(rootView: ContentView())
        firstWindow.makeKeyAndVisible()
    }

    private var englishText: String {
        """
        Rabbi Asher Darshan (who was on the team for the Ohr HaChaim calendar in Israel) told me that Rabbi Ovadiah Yosef ZT\"L held that the actual sunrise/sunset that should be used for calculating zmanim is when sunrise/sunset is seen at the highest point in the city. However, Rabbi David Yosef Shlita writes that many have told him that Rabbi Ovadiah ZT\"L held to use Mishor (Sea Level) sunrise/sunset. Rabbi Leeor Dahan says that it makes sense to use elevation in cities that have hills, and to not use it when the city, E.G. New York, is close to sea level. You can use the buttons below to choose the appropriate settings that you want. (See Halacha Berura vol. 14, in Otzrot Yosef (Kuntrus Ki Ba Hashemesh), Siman 6, Perek 21 for an in depth discussion)
        """
    }

    private var hebrewText: String {
        """
        הרב אשר דרשן (שהיה בצוות לוח אור החיים בישראל) אמר לי שהרב עובדיה יוסף זצ\"ל סבר כי זמן הזריחה/שקיעה שיש להשתמש בו לחישוב הזמנים הוא כאשר הזריחה/שקיעה נראית בנקודה הגבוהה ביותר בעיר. עם זאת, הרב דוד יוסף שליט\"א כותב שרבים אמרו לו שהרב עובדיה זצ\"ל סבר שיש להשתמש בזריחה/שקיעה לפי מישור (גובה פני הים). הרב ליאור דהן אומר שהגיוני להשתמש בגובה בערים שיש בהן גבעות, ולא להשתמש בו כאשר העיר, למשל ניו יורק, קרובה לגובה פני הים. ניתן להשתמש בכפתורים למטה כדי לבחור את ההגדרות המתאימות עבורכם. (ראו הלכה ברורה חלק י\"ד, באוצרות יוסף (קונטרוס כי בא השמש), סימן ו', פרק כ\"א לדיון מעמיק)
        """
    }
}

#Preview {
    SetupElevationView()
}
