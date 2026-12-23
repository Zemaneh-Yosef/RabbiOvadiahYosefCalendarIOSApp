import SwiftUI
import MapKit
import KosherSwift
import SwiftUISnackbar

struct JerDirectionView: View {
    var body: some View {
        if #available(iOS 17.0, *) {// fun fact, SwiftUI Maps don't support Polylines until iOS 17! How fun!
            JerusalemDirectionView()
        } else {// revert to UIKit/Storyboard view
            UIKitJerDirectionControllerView()
        }
    }
}

struct UIKitJerDirectionControllerView : UIViewControllerRepresentable {
     func updateUIViewController(_ uiViewController: UIViewControllerType, context: Context) {}
     func makeUIViewController(context: Context) -> some UIViewController {
         JerusalemDirectionViewController.hideQuitButton = true
         return UIStoryboard(name: "Main", bundle: nil).instantiateViewController(identifier: "jerDirection")
     }
}

@available(iOS 17.0, *)
struct JerusalemDirectionView: View {
    @StateObject private var locationManager = CompassManager()
    @State private var cameraPosition: MapCameraPosition = .region(MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: GlobalStruct.geoLocation.latitude, longitude: GlobalStruct.geoLocation.longitude),
        span: MKCoordinateSpan(latitudeDelta: 0.05, longitudeDelta: 0.05)))
    @State var latDelta = 0.05
    @State var longDelta = 0.05
    /// Where the phone points, clockwise from north.
    @State private var heading = 0.0
    /// The map turns with the phone, with the user near the bottom; otherwise north stays up (the Android key).
    @AppStorage("jerusalemDirectionCompassView", store: .standard) private var isCompassView = false
    /// Which way is up on the map in the compass view.
    @State private var mapHeading = 0.0
    /// The camera's distance for each degree of `latDelta`, once the map has shown a region: the compass view's zoom.
    @State private var distancePerDegree: Double?
    /// The map isn't turned before this: that would cut off the zoom buttons' animation.
    @State private var zoomingUntil = Date.distantPast
    @State private var northButtonFrame: CGRect = .zero
    @State private var showInfoAlert = false
    
    @State private var showLowAccuracySnackbar = false
    @State private var showOkayAccuracySnackbar = false
    @State private var showUnreliableSnackbar = false
    
    /// Degrees to turn to face the Kodesh HaKodashim (positive is to the right), once the compass has a heading.
    @State private var turn: Double?
    /// Where the "Kodesh HaKodashim" label goes along the line, when Jerusalem is off the screen.
    @State private var edgeLabel: EdgeLabelPlacement?
    @State private var edgeLabelSize: CGSize = .zero
    @State private var mapSize: CGSize = .zero
    /// Where the map is in the screen's space (it reaches under the navigation bar), to turn its points into the walkthrough's.
    @State private var mapOrigin: CGPoint = .zero
    /// Jerusalem on the map, for the walkthrough to point at when it is on the screen.
    @State private var jerusalemPoint: CGPoint?
    @State private var barFrame: CGRect = .zero
    @State private var walkthroughStep: WalkthroughStep?
    @State private var walkthroughChecked = false
    
    /// Shown once, on the first visit (the Android key); "Show me how" in the help shows it again.
    static let walkthroughKey = "showJerusalemDirectionWalkthrough"
    private static let space = "jerusalemDirection"
    private static let facingThreshold = 10.0
    /// In the compass view the user is this far below the middle, in parts of the map's height (Android: a fifth of the way up).
    private static let compassViewDrop = 0.3
    
    let jerusalemLocation = CLLocationCoordinate2D(latitude: 31.778015, longitude: 35.235413)
    
    var currentCoordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: locationManager.currentGeolocation.latitude, longitude: locationManager.currentGeolocation.longitude)
    }
    
    var polyline: [CLLocationCoordinate2D] {
        [currentCoordinate, jerusalemLocation]
    }
    
    private var isFacing: Bool {
        guard let turn else { return false }
        return abs(turn) <= Self.facingThreshold
    }
    
    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                MapReader { proxy in
                    Map(position: $cameraPosition, interactionModes: []) {
                        UserAnnotation()
                        Annotation("", coordinate: jerusalemLocation) {
                            Text("Kodesh HaKodashim".localized())
                            Image(systemName: "mappin.circle.fill")
                                .foregroundColor(.red)
                                .font(.title)
                        }
                        MapPolyline(coordinates: polyline)
                            .stroke(.blue, lineWidth: 10)
                    }
                    .mapControlVisibility(.hidden)// no second compass when the map is turned
                    .safeAreaPadding(.top, compassDrop * 2)// the camera's center goes in the middle of the rest
                    .disabled(true)
                    .onMapCameraChange(frequency: .continuous) {
                        placeEdgeLabel(proxy)
                    }
                    .onMapCameraChange(frequency: .onEnd) { context in
                        guard context.camera.heading == 0, latDelta < 45, distancePerDegree == nil else { return }
                        distancePerDegree = context.camera.distance / latDelta
                        if isCompassView { showMapView() }// it opened on the region, for its zoom
                    }
                    .onChange(of: edgeLabelSize) {
                        placeEdgeLabel(proxy)
                    }
                    .onChange(of: mapSize) {
                        placeEdgeLabel(proxy)
                    }
                    .overlay(alignment: .topLeading) {
                        Group {
                            if let edgeLabel {
                                EdgeLabel(flipped: edgeLabel.flipped)
                                    .background(GeometryReader { geometry in
                                        Color.clear
                                            .onAppear { edgeLabelSize = geometry.size }
                                            .onChange(of: geometry.size) { _, size in edgeLabelSize = size }
                                    })
                                    .rotationEffect(.degrees(edgeLabel.angle))
                                    .position(edgeLabel.center)
                                    .allowsHitTesting(false)
                            }
                        }
                        .environment(\.layoutDirection, .leftToRight)// the map's points, which Hebrew would otherwise mirror
                    }
                    .background(GeometryReader { geometry in
                        Color.clear
                            .onAppear {
                                mapSize = geometry.size
                                mapOrigin = geometry.frame(in: .named(Self.space)).origin
                            }
                            .onChange(of: geometry.frame(in: .named(Self.space))) { _, frame in
                                mapSize = frame.size
                                mapOrigin = frame.origin
                            }
                    })
                }
                
                // Compass at the user's place on the map
                Image(isFacing ? "green_compass" : "compass_without_text")
                    .rotationEffect(.degrees(isCompassView ? heading - mapHeading : heading))
                    .offset(y: compassDrop)
                    .onReceive(locationManager.$heading) { heading in
                        updateCompass(heading: heading)
                    }
                
                // Aligning elements using GeometryReader for absolute positioning
                GeometryReader { geometry in
                    VStack {
                        HStack {
                            northButton
                            Spacer()
                        }
                        Spacer()
                        
                        HStack {
                            Spacer()
                            VStack(spacing: 8) {
                                Button {
                                    zoomIn()
                                } label: {
                                    Image(systemName: "plus.magnifyingglass")
                                        .resizable()
                                        .scaledToFit()
                                        .frame(width: 60, height: 60)
                                        .padding(10)
                                        .background(Color.white)
                                        .clipShape(RoundedRectangle(cornerRadius: 10))
                                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.gray, lineWidth: 2)) // Border
                                        .foregroundStyle(Color.blue)
                                }
                                
                                Divider() // Line between buttons
                                    .frame(width: 50) // Controls the width of the divider
                                
                                Button {
                                    zoomOut()
                                } label: {
                                    Image(systemName: "minus.magnifyingglass")
                                        .resizable()
                                        .scaledToFit()
                                        .frame(width: 60, height: 60)
                                        .padding(10)
                                        .background(Color.white)
                                        .clipShape(RoundedRectangle(cornerRadius: 10))
                                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.gray, lineWidth: 2)) // Border
                                        .foregroundStyle(Color.blue)
                                }
                            }
                            .padding()
                        }
                    }
                }
            }
            // over the map, so they don't cover the instruction bar
            .snackbar(isShowing: $showLowAccuracySnackbar, title: "Sensor accuracy is low".localized(), text: "[Tap to dismiss]".localized(), style: .custom(.orange))
            .snackbar(isShowing: $showOkayAccuracySnackbar, title: "Sensor accuracy is okay".localized(), text: "[Tap to dismiss]".localized(), style: .custom(.green))
            .snackbar(isShowing: $showUnreliableSnackbar, title: "No sensor found or unreliable".localized(), text: "[Tap to dismiss]".localized(), style: .custom(.red))
            
            instructionBar
        }
        .coordinateSpace(.named(Self.space))
        .overlay {
            if let walkthroughStep, let hole = hole(for: walkthroughStep) {
                JerusalemDirectionWalkthroughOverlay(hole: hole, isCircle: walkthroughStep.isCircle, text: walkthroughStep.text,
                                                     buttonTitle: walkthroughStep.next == nil ? "Got it".localized() : "Next".localized()) {
                    withAnimation { self.walkthroughStep = walkthroughStep.next }
                }
                .ignoresSafeArea(edges: .bottom)
            }
        }
        .sensoryFeedback(.success, trigger: isFacing) { _, facing in facing }// once, when it turns green
        .onAppear {
            updateSnackbarStatus(for: locationManager.accuracyStatus)
            showWalkthroughOnFirstVisit()
        }
        .onReceive(locationManager.$currentGeolocation) { geolocation in
            showMapView(at: CLLocationCoordinate2D(latitude: geolocation.latitude, longitude: geolocation.longitude))
            updateCompass(heading: locationManager.heading, from: geolocation)
        }
        .onChange(of: locationManager.accuracyStatus) { _, newStatus in
            updateSnackbarStatus(for: newStatus)
        }
        .toolbar {
            ToolbarItem(placement: .automatic) {
                Button {
                    showInfoAlert = true
                } label: {
                    Image(systemName: "info.circle")
                }
            }
        }
        .alert("Jerusalem Direction Explained".localized(), isPresented: $showInfoAlert) {
            Button("Show me how".localized()) {
                showWalkthrough()
            }
            Button("Dismiss", role: .cancel) { }
        } message: {
            Text("When praying the Amidah, one should direct himself towards Israel, Jerusalem, the temple mount and the Kodesh Hakodashim (Holy of Holies) area (Berakhot Bavli 30a, based on Kings I 8:35–48 & Chronicles II 6:32). Determining which direction that is in can be done through the \"Rhumb line\" method, which \"draws\" a line from one\'s location to a specific point (which in our case, would be the Temple mount). This was the preferred method of Maran ZT\"L while he was traveling to America. Once the circle turns green, you are facing the ideal direction towards the temple mount. Please keep in mind that even if the Aron in the synagogue that you are in is misplaced, you should not separate from the others. Rather, you should only adjust your head to the right direction.")
        }.textCase(nil)
    }
    
    /// Switches between north up and the compass view, where it turns to keep pointing north (Android's northButton).
    private var northButton: some View {
        Button {
            isCompassView.toggle()
            mapHeading = isCompassView ? heading : 0
            showMapView()
        } label: {
            Image("North Pointer")
                .resizable()
                .scaledToFit()
                .padding(8)
                .frame(width: 56, height: 56)
                .background(Circle().fill(Color.white).shadow(radius: 3))// white in dark mode too: the picture is black
                .rotationEffect(.degrees(-mapHeading))
        }
        .buttonStyle(.plain)
        .accessibilityLabel((isCompassView ? "Switch to north up" : "Switch to the compass view").localized())
        .background(GeometryReader { geometry in
            Color.clear
                .onAppear { northButtonFrame = geometry.frame(in: .named(Self.space)) }
                .onChange(of: geometry.frame(in: .named(Self.space))) { _, frame in northButtonFrame = frame }
        })
        .padding(8)
    }
    
    /// How far below the middle of the map the user is.
    private var compassDrop: CGFloat { isCompassView && distancePerDegree != nil ? mapSize.height * Self.compassViewDrop : 0 }
    
    /// Places the camera for the chosen view: north up, or turned the way the phone points.
    private func showMapView(at center: CLLocationCoordinate2D? = nil) {
        let center = center ?? currentCoordinate
        if isCompassView, let distancePerDegree {
            cameraPosition = .camera(MapCamera(centerCoordinate: center, distance: distancePerDegree * latDelta, heading: mapHeading))
        } else {
            cameraPosition = .region(MKCoordinateRegion(center: center, span: MKCoordinateSpan(latitudeDelta: latDelta, longitudeDelta: longDelta)))
        }
    }
    
    /// Under the map: which way to turn, and green once the phone faces the Kodesh HaKodashim (as Android's instruction bar).
    private var instructionBar: some View {
        Text(instructionText)
            .font(.title2)
            .multilineTextAlignment(.center)
            .foregroundStyle(isFacing ? Color.black : Color.primary)
            .padding(16)
            .frame(maxWidth: .infinity, minHeight: 72)
            .background((isFacing ? Color(red: 0x4C / 255, green: 0xAF / 255, blue: 0x50 / 255) : Color(.secondarySystemBackground))
                .ignoresSafeArea(edges: .bottom))
            .background(GeometryReader { geometry in
                Color.clear
                    .onAppear { barFrame = geometry.frame(in: .named(Self.space)) }
                    .onChange(of: geometry.frame(in: .named(Self.space))) { _, frame in barFrame = frame }
            })
            .accessibilityAddTraits(.updatesFrequently)
    }
    
    private var instructionText: String {
        guard let turn else { return "Hold your phone flat and turn slowly".localized() }
        if isFacing { return "✓ Facing the Kodesh HaKodashim".localized() }
        let shown = Int(turn.rounded())
        return String(format: (shown > 0 ? "Turn right %d°" : "Turn left %d°").localized(), abs(shown))
    }
    
    /// How many degrees to turn to face Jerusalem: positive is to the right (clockwise), negative to the left, -180 to 180.
    static func turnDegrees(heading: Double, bearing: Double) -> Double {
        ((bearing - heading).truncatingRemainder(dividingBy: 360) + 540).truncatingRemainder(dividingBy: 360) - 180
    }
    
    private func updateCompass(heading: Double?, from geolocation: GeoLocation? = nil) {
        guard let heading = heading else { return }
        let bearing = (geolocation ?? locationManager.currentGeolocation).getRhumbLineBearing(location: GeoLocation(locationName: "Jerusalem", latitude: 31.778015, longitude: 35.235413, timeZone: TimeZone.current))
        turn = Self.turnDegrees(heading: heading, bearing: bearing)
        self.heading = heading
        // turning the map would cut off the zoom, or move what the walkthrough points to
        guard isCompassView, walkthroughStep == nil, Date() >= zoomingUntil, distancePerDegree != nil else { return }
        mapHeading = heading
        showMapView(at: geolocation.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) })
    }
    
    /// When the Kodesh HaKodashim is off the screen (it usually is, since the map shows the area around the user), writes its
    /// name along the line, just above it and close to where it leaves the screen, so it is clear what the line points to.
    private func placeEdgeLabel(_ proxy: MapProxy) {
        guard mapSize.width > 0, var you = proxy.convert(currentCoordinate, to: .local), var jerusalem = proxy.convert(jerusalemLocation, to: .local) else { return }
        if isCompassView {// the points don't count the padding that puts the user near the bottom: move them to where the user is
            let x = mapSize.width / 2 - you.x, y = mapSize.height / 2 + compassDrop - you.y
            you = CGPoint(x: you.x + x, y: you.y + y)
            jerusalem = CGPoint(x: jerusalem.x + x, y: jerusalem.y + y)
        }
        jerusalemPoint = jerusalem
        let margin = 8.0
        let minX = margin, maxX = mapSize.width - margin
        let minY = margin, maxY = mapSize.height - margin
        if jerusalem.x >= minX && jerusalem.x <= maxX && jerusalem.y >= minY && jerusalem.y <= maxY {
            edgeLabel = nil// it is on the screen, with its own marker
            return
        }
        let dx = jerusalem.x - you.x, dy = jerusalem.y - you.y
        let length = hypot(dx, dy)
        guard length > 0 else { return }
        // How far along the line (0 = you, 1 = Jerusalem) it reaches the edge
        var t = 1.0
        if dx > 0 { t = min(t, (maxX - you.x) / dx) }
        if dx < 0 { t = min(t, (minX - you.x) / dx) }
        if dy > 0 { t = min(t, (maxY - you.y) / dy) }
        if dy < 0 { t = min(t, (minY - you.y) / dy) }
        t = max(t, 0)
        let ux = dx / length, uy = dy / length
        // The label's middle: back from the edge by half its width, then up off the line by half its height
        let back = edgeLabelSize.width / 2, up = edgeLabelSize.height / 2
        let angle = atan2(dy, dx) * 180 / .pi
        // Turned around to keep the text upright, so the arrow goes on its left. Facing Jerusalem in the compass view, the line
        // goes straight up: there it only turns around well past that, or it would keep jumping from side to side.
        let slack = !isCompassView ? 0.0 : edgeLabel?.flipped == true ? -15 : 15
        let flipped = abs(angle) > 90 + slack
        let nx = flipped ? -uy : uy, ny = flipped ? ux : -ux// at right angles to the line, on the side above the text
        edgeLabel = EdgeLabelPlacement(center: CGPoint(x: you.x + t * dx - ux * back + nx * up, y: you.y + t * dy - uy * back + ny * up),
                                       angle: flipped ? angle + 180 : angle, flipped: flipped)
    }
    
    // MARK: Walkthrough
    
    /// Five steps: the compass, the line, the instruction bar, the north button, and calibrating the compass.
    enum WalkthroughStep {
        case compass, line, bar, view, calibrate
        
        var text: String {
            switch self {
            case .compass: return "This compass shows where your phone is pointing. Hold the phone flat.".localized()
            case .line: return "This line points to the Kodesh HaKodashim.".localized()
            case .bar: return "Turn until this says you are facing the Kodesh HaKodashim. The compass turns green and the phone vibrates.".localized()
            case .view: return "Tap here to switch to the compass view: the map turns with you, and you stay at the bottom of the screen. Turn until the line goes straight up. Tap again to keep north at the top.".localized()
            case .calibrate: return "If the compass seems off, or a message says the sensor accuracy is low, move your phone in a figure 8 a few times to calibrate it.".localized()
            }
        }
        
        var next: WalkthroughStep? {
            switch self {
            case .compass: return .line
            case .line: return .bar
            case .bar: return .view
            case .view: return .calibrate
            case .calibrate: return nil
            }
        }
        
        /// The label and the bar get a rectangle, the rest a circle (as Android's).
        var isCircle: Bool { self != .line && self != .bar }
    }
    
    /// What the step points at, in the screen's space.
    private func hole(for step: WalkthroughStep) -> CGRect? {
        let radius = 48.0
        func circle(_ point: CGPoint?) -> CGRect? {
            point.map { CGRect(x: mapOrigin.x + $0.x - radius, y: mapOrigin.y + $0.y - radius, width: radius * 2, height: radius * 2) }
        }
        switch step {
        case .compass, .calibrate:
            guard mapSize != .zero else { return nil }
            return CGRect(x: mapOrigin.x + mapSize.width / 2 - radius, y: mapOrigin.y + mapSize.height / 2 + compassDrop - radius, width: radius * 2, height: radius * 2)
        case .line:
            if let edgeLabel {// the label's box, turned as it is
                let radians = edgeLabel.angle * .pi / 180
                let width = abs(edgeLabelSize.width * cos(radians)) + abs(edgeLabelSize.height * sin(radians))
                let height = abs(edgeLabelSize.width * sin(radians)) + abs(edgeLabelSize.height * cos(radians))
                return CGRect(x: mapOrigin.x + edgeLabel.center.x - width / 2, y: mapOrigin.y + edgeLabel.center.y - height / 2,
                              width: width, height: height).insetBy(dx: -6, dy: -6)
            }
            return circle(jerusalemPoint)
        case .bar:
            return barFrame == .zero ? nil : barFrame
        case .view:
            return northButtonFrame == .zero ? nil : northButtonFrame.insetBy(dx: -6, dy: -6)
        }
    }
    
    private func showWalkthrough() {
        withAnimation { walkthroughStep = .compass }
    }
    
    /// Once the map has settled, so the compass and the line are where the walkthrough points.
    private func showWalkthroughOnFirstVisit() {
        guard !walkthroughChecked else { return }
        walkthroughChecked = true
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: Self.walkthroughKey) as? Bool ?? true else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            defaults.set(false, forKey: Self.walkthroughKey)
            showWalkthrough()
        }
    }
    
    private func zoomIn() { zoom(by: 0.5) }
    
    private func zoomOut() { zoom(by: 2) }
    
    private func zoom(by factor: Double) {
        zoomingUntil = Date().addingTimeInterval(0.5)
        withAnimation {
            latDelta = min(latDelta * factor, 180)
            longDelta = min(longDelta * factor, 180)
            showMapView()
        }
    }
    
    private func updateSnackbarStatus(for status: CompassAccuracyStatus) {
        showLowAccuracySnackbar = false
        showOkayAccuracySnackbar = false
        showUnreliableSnackbar = false
        
        switch status {
        case .low:
            showLowAccuracySnackbar = true
        case .okay:
            showOkayAccuracySnackbar = true
        case .unreliable:
            showUnreliableSnackbar = true
        case .unknown:
            break
        }
    }
}

/// Where the edge label goes: its middle, its angle along the line, and whether it is turned around to stay upright.
struct EdgeLabelPlacement: Equatable {
    let center: CGPoint
    let angle: Double
    let flipped: Bool
}

/// "Kodesh HaKodashim" with an arrow pointing along the line to it, on a dark rounded plate (Android's jerusalemEdgeLabel).
struct EdgeLabel: View {
    let flipped: Bool
    
    var body: some View {
        HStack(spacing: 4) {
            if flipped { Image(systemName: "arrow.left") }
            Text("Kodesh HaKodashim".localized())
            if !flipped { Image(systemName: "arrow.right") }
        }
        .font(.subheadline.weight(.semibold))
        .foregroundColor(.white)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.5)))
        .fixedSize()
        .environment(\.layoutDirection, .leftToRight)// the arrow points along the line, whatever the language
    }
}

/// The dimmed screen with a hole over what a walkthrough step points at, its text, and Next (or Got it on the last step).
struct JerusalemDirectionWalkthroughOverlay: View {
    let hole: CGRect
    let isCircle: Bool
    let text: String
    let buttonTitle: String
    let onNext: () -> Void
    
    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let mask = Path { path in
                path.addRect(CGRect(origin: .zero, size: size))
                if isCircle {
                    path.addEllipse(in: hole)
                } else {
                    path.addRoundedRect(in: hole, cornerSize: CGSize(width: 10, height: 10))
                }
            }
            ZStack(alignment: .topLeading) {
                mask
                    .fill(Color.black.opacity(0.9), style: FillStyle(eoFill: true))
                    .contentShape(Rectangle())// the whole screen takes the taps while it shows
                    .onTapGesture {}
                // the text and the button under what it points at, or above it when that is in the lower half
                let below = hole.midY < size.height / 2
                VStack(spacing: 16) {
                    Text(text)
                        .font(.title3.weight(.semibold))
                        .foregroundColor(.white)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(action: onNext) {
                        Text(buttonTitle)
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

class CompassManager: NSObject, ObservableObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    @Published var heading: Double?
    @Published var accuracyStatus: CompassAccuracyStatus = .unknown
    
    /// The device location when location access is allowed, otherwise the location chosen in the app.
    @Published var currentGeolocation = GlobalStruct.geoLocation
    
    override init() {
        super.init()
        manager.delegate = self
        manager.requestWhenInUseAuthorization()
        manager.startUpdatingLocation()
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
        
        if CLLocationManager.headingAvailable() {
            manager.headingFilter = 1
            manager.startUpdatingHeading()
        }
    }
    
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        currentGeolocation = GeoLocation(locationName: "", latitude: location.coordinate.latitude, longitude: location.coordinate.longitude, timeZone: TimeZone.current)
    }
    
    func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        if newHeading.headingAccuracy >= 0 {
            heading = newHeading.trueHeading >= 0 ? newHeading.trueHeading : newHeading.magneticHeading
        }
        
        let newStatus: CompassAccuracyStatus
        if newHeading.headingAccuracy < 0 {
            newStatus = .unreliable
        } else if newHeading.headingAccuracy > 25.0 {// 25+ degrees of error is generally considered low accuracy
            newStatus = .low
        } else {
            newStatus = .okay
        }
        
        // Only update if the status category actually changed to prevent snackbar spam
        if newStatus != accuracyStatus {
            accuracyStatus = newStatus
        }
    }
}

enum CompassAccuracyStatus: Equatable {
    case unknown
    case unreliable
    case low
    case okay
}
