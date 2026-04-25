//
//  LocationService.swift
//  illphated-TARS-GPS
//
//  Core Location service handling GPS tracking with background support.
//

import Foundation
import CoreLocation
import Combine

/// Represents a single location data point for upload
struct LocationData: Codable {
    let latitude: Double
    let longitude: Double
    let accuracy: Double
    let speed: Double
    let timestamp: String
    let device_id: String
    let device_name: String

    init(from location: CLLocation, deviceId: String, deviceName: String, scrambleDistanceMeters: Double = 0) {
        var lat = location.coordinate.latitude
        var lon = location.coordinate.longitude

        if scrambleDistanceMeters > 0 {
            let offset = LocationData.randomOffset(maxDistanceMeters: scrambleDistanceMeters, atLatitude: lat)
            lat += offset.latDelta
            lon += offset.lonDelta
        }

        self.latitude = lat
        self.longitude = lon
        self.accuracy = location.horizontalAccuracy
        // Speed is -1 when invalid, clamp to 0
        self.speed = max(0, location.speed)
        self.device_id = deviceId
        self.device_name = deviceName

        // ISO 8601 format for timestamp
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        self.timestamp = formatter.string(from: location.timestamp)
    }

    /// Generate a random lat/lon offset within a given radius.
    /// Uses uniform distribution within a circle (sqrt for even area coverage).
    /// - Parameters:
    ///   - maxDistanceMeters: Maximum offset distance (531m ≈ 0.33 miles)
    ///   - atLatitude: Current latitude (needed to compute longitude degrees)
    /// - Returns: Lat and lon deltas in degrees
    private static func randomOffset(maxDistanceMeters: Double, atLatitude latitude: Double) -> (latDelta: Double, lonDelta: Double) {
        let angle = Double.random(in: 0..<(2.0 * .pi))
        let distance = sqrt(Double.random(in: 0...1)) * maxDistanceMeters

        // 1 degree of latitude ≈ 111,320 meters
        let metersPerDegreeLat = 111_320.0
        // 1 degree of longitude varies by latitude
        let metersPerDegreeLon = 111_320.0 * cos(latitude * .pi / 180.0)

        let latDelta = (distance * cos(angle)) / metersPerDegreeLat
        let lonDelta = (distance * sin(angle)) / metersPerDegreeLon

        return (latDelta, lonDelta)
    }
}

/// Authorization status for location services
enum LocationAuthorizationStatus {
    case notDetermined
    case denied
    case authorizedWhenInUse
    case authorizedAlways

    var canTrack: Bool {
        self == .authorizedWhenInUse || self == .authorizedAlways
    }

    var statusMessage: String {
        switch self {
        case .notDetermined:
            return "Location permission not requested"
        case .denied:
            return "Location access denied"
        case .authorizedWhenInUse:
            return "Location authorized (when in use)"
        case .authorizedAlways:
            return "Location authorized (always)"
        }
    }
}

/// Service class managing CoreLocation for real-time GPS tracking
final class LocationService: NSObject, ObservableObject {

    // MARK: - Published Properties

    /// Current location authorization status
    @Published private(set) var authorizationStatus: LocationAuthorizationStatus = .notDetermined

    /// Most recent location update
    @Published private(set) var currentLocation: CLLocation?

    /// Whether tracking is currently active
    @Published private(set) var isTracking: Bool = false

    /// Last error message if any
    @Published private(set) var errorMessage: String?

    // MARK: - Private Properties

    private let locationManager: CLLocationManager

    /// Publisher for location updates that external subscribers can listen to
    let locationPublisher = PassthroughSubject<CLLocation, Never>()

    // MARK: - Initialization

    override init() {
        locationManager = CLLocationManager()
        super.init()

        configureLocationManager()
        updateAuthorizationStatus(locationManager.authorizationStatus)
    }

    // MARK: - Configuration

    private func configureLocationManager() {
        locationManager.delegate = self

        // High accuracy for GPS tracking
        locationManager.desiredAccuracy = kCLLocationAccuracyBest

        // Minimum distance change to trigger update (meters)
        // Set to 0 for continuous updates, throttling handled at upload layer
        locationManager.distanceFilter = kCLDistanceFilterNone

        // Allow background location updates
        locationManager.allowsBackgroundLocationUpdates = true

        // Keep location indicator visible when app is backgrounded
        locationManager.showsBackgroundLocationIndicator = true

        // Pause updates automatically when device is stationary (battery optimization)
        locationManager.pausesLocationUpdatesAutomatically = false

        // Activity type for better battery/accuracy tradeoffs
        locationManager.activityType = .other
    }

    // MARK: - Public Methods

    /// Request location permissions from the user
    func requestPermission() {
        switch locationManager.authorizationStatus {
        case .notDetermined:
            // Request "always" permission for background tracking
            locationManager.requestAlwaysAuthorization()
        case .authorizedWhenInUse:
            // Upgrade to "always" if only "when in use" granted
            locationManager.requestAlwaysAuthorization()
        default:
            break
        }
    }

    /// Start tracking location updates
    func startTracking() {
        guard authorizationStatus.canTrack else {
            errorMessage = "Location permission required to start tracking"
            return
        }

        errorMessage = nil
        isTracking = true
        locationManager.startUpdatingLocation()
    }

    /// Stop tracking location updates
    func stopTracking() {
        isTracking = false
        locationManager.stopUpdatingLocation()
    }

    // MARK: - Private Methods

    private func updateAuthorizationStatus(_ status: CLAuthorizationStatus) {
        switch status {
        case .notDetermined:
            authorizationStatus = .notDetermined
        case .restricted, .denied:
            authorizationStatus = .denied
        case .authorizedWhenInUse:
            authorizationStatus = .authorizedWhenInUse
        case .authorizedAlways:
            authorizationStatus = .authorizedAlways
        @unknown default:
            authorizationStatus = .denied
        }
    }
}

// MARK: - CLLocationManagerDelegate

extension LocationService: CLLocationManagerDelegate {

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        updateAuthorizationStatus(manager.authorizationStatus)

        // Auto-start tracking if permission granted while waiting
        if authorizationStatus.canTrack && isTracking {
            locationManager.startUpdatingLocation()
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        // Use the most recent location
        guard let location = locations.last else { return }

        // Filter out invalid locations
        guard location.horizontalAccuracy >= 0 else { return }

        // Update published property
        currentLocation = location

        // Publish to subscribers
        locationPublisher.send(location)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // Handle specific error cases
        if let clError = error as? CLError {
            switch clError.code {
            case .denied:
                errorMessage = "Location access denied by user"
                stopTracking()
            case .network:
                errorMessage = "Network error - location may be inaccurate"
            case .locationUnknown:
                // Temporary error, keep trying
                errorMessage = "Unable to determine location"
            default:
                errorMessage = "Location error: \(clError.localizedDescription)"
            }
        } else {
            errorMessage = "Location error: \(error.localizedDescription)"
        }
    }
}
