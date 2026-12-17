//
//  JerusalemDirectionViewController.swift
//  Rabbi Ovadiah Yosef Calendar
//
//  Created by Elyahu Jacobi on 5/6/24.
//

import UIKit
import MapKit
import KosherSwift

class JerusalemDirectionViewController: UIViewController, CLLocationManagerDelegate, MKMapViewDelegate {
    
    @IBAction func zoomIn(_ sender: UIButton) {
        map.setCenter(CLLocationCoordinate2D(latitude: currentGeolocation.latitude, longitude: currentGeolocation.longitude), animated: false)
        zoomIn()
    }
    @IBAction func zoomOut(_ sender: UIButton) {
        map.setCenter(CLLocationCoordinate2D(latitude: currentGeolocation.latitude, longitude: currentGeolocation.longitude), animated: false)
        zoomOut()
    }
    @IBAction func info(_ sender: UIButton) {
        var longInfoMessage: String
        if Locale.isHebrewLocale() {
            longInfoMessage = "בעת תפילת העמידה יש לכוון את עצמו לכיוון ארץ ישראל, ירושלים, הר הבית ומקום קודש הקודשים (ברכות ל ע״א, על פי מלכים א׳ ח:לה–מח ודברי הימים ב׳ ו:לב). קביעת הכיוון נעשית באמצעות שיטת \"קו הרום\" (Rhumb Line), אשר \"מציירת\" קו ממיקומו של האדם לנקודה מסוימת (ובמקרה שלנו – הר הבית). זו הייתה השיטה המועדפת על מרן זצ״ל כאשר נסע לאמריקה. כאשר המעגל הופך לירוק, סימן שאתה פונה לכיוון האידיאלי לעבר הר הבית. יש לזכור שגם אם ארון הקודש בבית הכנסת שבו אתה נמצא אינו ממוקם נכון, אין להיפרד מן הציבור; אלא יש לכוון רק את הראש לכיוון הנכון."
        } else {
            longInfoMessage = "When praying the Amidah, one should direct himself towards Israel, Jerusalem, the temple mount and the Kodesh Hakodashim (Holy of Holies) area (Berakhot Bavli 30a, based on Kings I 8:35–48 & Chronicles II 6:32). Determining which direction that is in can be done through the \"Rhumb line\" method, which \"draws\" a line from one\'s location to a specific point (which in our case, would be the Temple mount). This was the preferred method of Maran ZT\"L while he was traveling to America. Once the circle turns green, you are facing the ideal direction towards the temple mount. Please keep in mind that even if the Aron in the synagogue that you are in is misplaced, you should not separate from the others. Rather, you should only adjust your head to the right direction."
        }
        
        var alertController = UIAlertController(title: "Jerusalem Direction Explained".localized(), message: longInfoMessage, preferredStyle: .actionSheet)
        
        if (UIDevice.current.userInterfaceIdiom == .pad) {
            alertController = UIAlertController(title: "Jerusalem Direction Explained".localized(), message: longInfoMessage, preferredStyle: .alert)
        }
        
        let dismissAction = UIAlertAction(title: "Dismiss".localized(), style: .cancel) { (_) in }
        alertController.addAction(dismissAction)
        
        present(alertController, animated: true, completion: nil)
    }
    @IBOutlet weak var map: MKMapView!
    @IBAction func back(_ sender: UIButton) {
        super.dismiss(animated: true)
    }
    @IBOutlet weak var back: UIButton!
    
    var locationManager = CLLocationManager()
    var northPointerImageView = UIImageView(image: UIImage(named: "North Pointer"))
    var annotationView = CustomMarkerAnnotationView()
    let jerGeolocation = GeoLocation(locationName: "Jerusalem", latitude: 31.778015, longitude: 35.235413, timeZone: TimeZone.current)
    var currentGeolocation = GlobalStruct.geoLocation
    var isCompassGreen = false
    let userAnnotation = MKPointAnnotation()
    var polyline: MKPolyline?
    public static var hideQuitButton: Bool = false
    /// Says which way to turn, and turns green when facing the Kodesh HaKodashim (as Android's bar under the map).
    let instructionBar = UIView()
    let instructionLabel = UILabel()
    let facingFeedback = UINotificationFeedbackGenerator()
    
    override func viewDidLoad() {
        super.viewDidLoad()
        
        if JerusalemDirectionViewController.hideQuitButton {
            back.isHidden = true
        }
        
        map.delegate = self
        locationManager.delegate = self
        
        // Start location services to get the true heading.
        locationManager.desiredAccuracy = kCLLocationAccuracyKilometer
        locationManager.startUpdatingLocation()
        
        //Start heading updating.
        if CLLocationManager.headingAvailable() {
            locationManager.headingFilter = 1
            locationManager.startUpdatingHeading()
        }
        
        // Define the center coordinate using your current location
        let centerCoordinate = CLLocationCoordinate2D(latitude: GlobalStruct.geoLocation.latitude, longitude: GlobalStruct.geoLocation.longitude)
        
        // Define the region span (in degrees)
        let regionSpan = MKCoordinateSpan(latitudeDelta: 0.05, longitudeDelta: 0.05)
        
        // Create a region based on the center coordinate and span
        let region = MKCoordinateRegion(center: centerCoordinate, span: regionSpan)
        
        // Set the region on the map
        map.setRegion(region, animated: true)
        map.showsUserLocation = true
        map.isScrollEnabled = false
        map.isZoomEnabled = false
        map.isPitchEnabled = false
        map.isUserInteractionEnabled = false // if we want to enable map rotation, this needs to be implemented for the compass to turn green: https://stackoverflow.com/questions/26530546/track-mkmapview-rotation
        map.userTrackingMode = .none
        
        // Define Jerusalem coordinates
        let jerusalemCoordinate = CLLocationCoordinate2D(latitude: 31.778015, longitude: 35.235413)
        
        // Set up the northPointerImageView
        northPointerImageView.frame = CGRect(x: 0, y: 0, width: 40, height: 70)
        map.addSubview(northPointerImageView)
        
        let jerusalemAnnotation = MKPointAnnotation()
        jerusalemAnnotation.coordinate = jerusalemCoordinate
        jerusalemAnnotation.title = "Jerusalem".localized()
        jerusalemAnnotation.subtitle = "Kodesh HaKodashim".localized()
        map.addAnnotation(jerusalemAnnotation)
        
        showLine(from: centerCoordinate)
        map.addAnnotation(userAnnotation)
        addInstructionBar()
    }
    
    private func addInstructionBar() {
        instructionLabel.font = .preferredFont(forTextStyle: .title2)
        instructionLabel.adjustsFontForContentSizeCategory = true
        instructionLabel.textAlignment = .center
        instructionLabel.numberOfLines = 0
        instructionLabel.translatesAutoresizingMaskIntoConstraints = false
        instructionBar.translatesAutoresizingMaskIntoConstraints = false
        instructionBar.addSubview(instructionLabel)
        view.addSubview(instructionBar)
        NSLayoutConstraint.activate([
            instructionBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            instructionBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            instructionBar.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            instructionLabel.leadingAnchor.constraint(equalTo: instructionBar.leadingAnchor, constant: 16),
            instructionLabel.trailingAnchor.constraint(equalTo: instructionBar.trailingAnchor, constant: -16),
            instructionLabel.topAnchor.constraint(equalTo: instructionBar.topAnchor, constant: 16),
            instructionLabel.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
            instructionLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 40),
        ])
        updateInstructionBar(turn: nil)
    }
    
    /// Android's words: which way to turn and by how much, or that you are facing the Kodesh HaKodashim.
    private func updateInstructionBar(turn: Double?) {
        let facing = turn.map { abs($0) <= 10 } ?? false
        if let turn, !facing {
            let degrees = abs(Int(turn.rounded()))
            instructionLabel.text = String(format: (turn > 0 ? "Turn right %d°" : "Turn left %d°").localized(), degrees)
        } else {
            instructionLabel.text = (facing ? "✓ Facing the Kodesh HaKodashim" : "Hold your phone flat and turn slowly").localized()
        }
        instructionBar.backgroundColor = facing ? UIColor(red: 0x4C / 255, green: 0xAF / 255, blue: 0x50 / 255, alpha: 1) : .secondarySystemBackground
        instructionLabel.textColor = facing ? .black : .label
    }
    
    /// Moves the compass and the line to Jerusalem to the given location.
    func showLine(from coordinate: CLLocationCoordinate2D) {
        userAnnotation.coordinate = coordinate
        if let polyline {
            map.removeOverlay(polyline)
        }
        let coordinates = [coordinate, CLLocationCoordinate2D(latitude: 31.778015, longitude: 35.235413)]
        let newPolyline = MKPolyline(coordinates: coordinates, count: coordinates.count)
        map.addOverlay(newPolyline)
        polyline = newPolyline
    }
    
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        currentGeolocation = GeoLocation(locationName: "", latitude: location.coordinate.latitude, longitude: location.coordinate.longitude, timeZone: TimeZone.current)
        map.setCenter(location.coordinate, animated: false)
        showLine(from: location.coordinate)
    }
    
    func zoomIn() {
        var region = map.region
        region.span.latitudeDelta /= 2
        region.span.longitudeDelta /= 2
        map.setRegion(region, animated: true)
    }
    
    func zoomOut() {
        var region = map.region
        let maxLatitudeDelta: CLLocationDegrees = 180
        let maxLongitudeDelta: CLLocationDegrees = 180
        
        region.span.latitudeDelta = min(region.span.latitudeDelta * 2, maxLatitudeDelta)
        region.span.longitudeDelta = min(region.span.longitudeDelta * 2, maxLongitudeDelta)
        
        map.setRegion(region, animated: true)
    }
    
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        return .portrait // disable landscape orientation
    }
    
    func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
        // Return nil for user location annotation
        guard !(annotation is MKUserLocation) else { return nil }
        guard !(annotation.title == "Jerusalem".localized()) else { return nil }
        
        // Reuse or create a custom annotation view
        var customAnnotationView = mapView.dequeueReusableAnnotationView(withIdentifier: "customAnnotation") as? CustomMarkerAnnotationView
        if customAnnotationView == nil {
            customAnnotationView = CustomMarkerAnnotationView(annotation: annotation, reuseIdentifier: "customAnnotation")
        } else {
            customAnnotationView?.annotation = annotation
        }
        annotationView = customAnnotationView!
        return customAnnotationView
    }
    
    func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
        if let polyline = overlay as? MKPolyline {
            let renderer = MKPolylineRenderer(polyline: polyline)
            renderer.strokeColor = UIColor.blue
            renderer.lineWidth = 10
            return renderer
        }
        return MKOverlayRenderer()
    }
    
    func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        
        if newHeading.headingAccuracy < 0 {
            return
        }
        
        // Get the heading (direction)
        let heading = ((newHeading.trueHeading >= 0) ? newHeading.trueHeading : newHeading.magneticHeading)
        
        let bearing = currentGeolocation.getRhumbLineBearing(location: jerGeolocation)
        
        // Signed, as Android's: positive is a turn to the right
        let turn = ((bearing - Double(heading)).truncatingRemainder(dividingBy: 360) + 540).truncatingRemainder(dividingBy: 360) - 180
        let directionDifference = abs(turn)
        
        let threshold = 10.0
        
        DispatchQueue.main.async { [self] in
            updateInstructionBar(turn: turn)
        }
        
        if directionDifference <= threshold {
            if (!isCompassGreen) {
                DispatchQueue.main.async { [self] in
                    annotationView.image = nil
                    annotationView.image = UIImage(named: "green_compass")
                    isCompassGreen = true
                    facingFeedback.notificationOccurred(.success)// once, when it turns green
                }
            }
        } else {
            if (isCompassGreen) {
                DispatchQueue.main.async { [self] in
                    annotationView.image = nil
                    annotationView.image = UIImage(named: "compass_without_text")
                    isCompassGreen = false
                }
            }
        }
        
        // Convert heading from degrees to radians
        let headingRadians = CGFloat(heading) * .pi / 180.0
        
        // Rotate the image view using CGAffineTransform
        DispatchQueue.main.async { [self] in
            annotationView.transform = CGAffineTransform(rotationAngle: headingRadians)
        }
    }
}

class CustomMarkerAnnotationView: MKAnnotationView {
    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        self.image = UIImage(named: "compass_without_text") // start with regular compass
    }
    
    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
