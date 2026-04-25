//
//  LocationViewModel.swift
//  illphated-TARS-GPS
//
//  ViewModel coordinating location tracking and network uploads.
//

import Foundation
import Combine
import CoreLocation
import UIKit

/// ViewModel for the main tracking screen
@MainActor
final class LocationViewModel: ObservableObject {

    // MARK: - Published Properties (UI State)

    /// Whether tracking is currently active
    @Published private(set) var isTracking: Bool = false

    /// Current latitude display value
    @Published private(set) var latitude: String = "--"

    /// Current longitude display value
    @Published private(set) var longitude: String = "--"

    /// Status message shown to user
    @Published private(set) var statusMessage: String = "Ready"

    /// Whether the toggle button should be enabled
    @Published private(set) var canToggleTracking: Bool = false

    /// Error message to display, if any
    @Published private(set) var errorMessage: String?

    /// Whether the user should be prompted to upgrade to "Always" location
    @Published private(set) var showAlwaysLocationPrompt: Bool = false

    /// User-assigned device name
    @Published var deviceName: String = ""

    /// Upload interval in seconds
    @Published var uploadInterval: TimeInterval = 30.0

    /// Whether to scramble GPS coordinates before upload
    @Published var scrambleEnabled: Bool = false

    /// Scramble radius in meters
    @Published var scrambleDistance: Double = 531.0

    /// Configurable upload endpoints
    @Published var uploadEndpoints: [NetworkService.EndpointConfiguration] = []

    /// Available upload interval options
    static let uploadIntervalOptions: [(label: String, value: TimeInterval)] = [
        ("30 sec", 30),
        ("5 min", 300),
        ("10 min", 600),
        ("15 min", 900),
        ("20 min", 1200),
        ("25 min", 1500),
        ("30 min", 1800),
        ("35 min", 2100),
        ("40 min", 2400),
        ("45 min", 2700),
        ("50 min", 3000),
        ("55 min", 3300),
        ("60 min", 3600),
    ]

    // MARK: - Private Properties

    private let locationService: LocationService
    private let networkService: NetworkService

    /// Stable device identifier (generated once per install)
    private let deviceId: String

    private var cancellables = Set<AnyCancellable>()

    /// Timer for throttled uploads
    private var uploadTimer: Timer?

    /// Most recent location pending upload
    private var pendingLocation: CLLocation?

    // MARK: - Initialization

    init(locationService: LocationService = LocationService(),
         networkService: NetworkService = NetworkService()) {
        self.locationService = locationService
        self.networkService = networkService

        // Load or generate stable device ID
        if let storedId = UserDefaults.standard.string(forKey: "tars_device_id") {
            self.deviceId = storedId
        } else {
            let newId = UUID().uuidString
            UserDefaults.standard.set(newId, forKey: "tars_device_id")
            self.deviceId = newId
        }

        setupBindings()

        // Load persisted settings after init (so Combine sinks are active)
        deviceName = UserDefaults.standard.string(forKey: "tars_device_name")
            ?? UIDevice.current.name
        uploadInterval = UserDefaults.standard.object(forKey: "tars_upload_interval") as? TimeInterval
            ?? 30.0
        scrambleEnabled = UserDefaults.standard.bool(forKey: "tars_scramble_enabled")
        scrambleDistance = UserDefaults.standard.object(forKey: "tars_scramble_distance") as? Double
            ?? 531.0
        uploadEndpoints = networkService.getEndpointConfigurations()
    }

    // MARK: - Public Methods

    /// Called when the view appears
    func onAppear() {
        // Request permission if not yet determined
        if locationService.authorizationStatus == .notDetermined {
            locationService.requestPermission()
        }
    }

    /// Toggle tracking on/off
    func toggleTracking() {
        if isTracking {
            stopTracking()
        } else {
            startTracking()
        }
    }

    /// Open system settings for the app
    func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }

    // MARK: - Private Methods

    private func setupBindings() {
        // Observe authorization status changes
        locationService.$authorizationStatus
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                self?.handleAuthorizationChange(status)
            }
            .store(in: &cancellables)

        // Observe tracking state
        locationService.$isTracking
            .receive(on: DispatchQueue.main)
            .sink { [weak self] tracking in
                self?.isTracking = tracking
                self?.updateStatusMessage()
            }
            .store(in: &cancellables)

        // Observe location updates
        locationService.$currentLocation
            .receive(on: DispatchQueue.main)
            .compactMap { $0 }
            .sink { [weak self] location in
                self?.handleLocationUpdate(location)
            }
            .store(in: &cancellables)

        // Observe errors
        locationService.$errorMessage
            .receive(on: DispatchQueue.main)
            .sink { [weak self] error in
                self?.errorMessage = error
            }
            .store(in: &cancellables)

        // Subscribe to location publisher for network uploads (throttled)
        locationService.locationPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] location in
                self?.pendingLocation = location
            }
            .store(in: &cancellables)

        // Persist device name changes to UserDefaults
        $deviceName
            .dropFirst() // skip initial value
            .sink { name in
                UserDefaults.standard.set(name, forKey: "tars_device_name")
            }
            .store(in: &cancellables)

        // Persist upload interval changes and restart timer if tracking
        $uploadInterval
            .dropFirst()
            .sink { [weak self] interval in
                UserDefaults.standard.set(interval, forKey: "tars_upload_interval")
                guard let self = self, self.isTracking else { return }
                self.startUploadTimer()
            }
            .store(in: &cancellables)

        // Persist scramble toggle
        $scrambleEnabled
            .dropFirst()
            .sink { enabled in
                UserDefaults.standard.set(enabled, forKey: "tars_scramble_enabled")
            }
            .store(in: &cancellables)

        // Persist scramble distance
        $scrambleDistance
            .dropFirst()
            .sink { distance in
                UserDefaults.standard.set(distance, forKey: "tars_scramble_distance")
            }
            .store(in: &cancellables)

        $uploadEndpoints
            .dropFirst()
            .sink { [weak self] endpoints in
                self?.networkService.setEndpointConfigurations(endpoints)
            }
            .store(in: &cancellables)
    }

    private func handleAuthorizationChange(_ status: LocationAuthorizationStatus) {
        canToggleTracking = status.canTrack
        showAlwaysLocationPrompt = (status == .authorizedWhenInUse)

        if !status.canTrack && status != .notDetermined {
            statusMessage = status.statusMessage
            errorMessage = "Please enable location access in Settings"
        } else {
            updateStatusMessage()
            if status.canTrack {
                errorMessage = nil
            }
        }
    }

    private func handleLocationUpdate(_ location: CLLocation) {
        // Format coordinates for display (6 decimal places)
        latitude = String(format: "%.6f", location.coordinate.latitude)
        longitude = String(format: "%.6f", location.coordinate.longitude)
    }

    private func startTracking() {
        guard locationService.authorizationStatus.canTrack else {
            if locationService.authorizationStatus == .notDetermined {
                locationService.requestPermission()
            } else {
                errorMessage = "Location permission required"
            }
            return
        }

        errorMessage = nil
        locationService.startTracking()
        startUploadTimer()

        // Retry any pending uploads when tracking resumes
        networkService.retryPendingUploads()
    }

    private func stopTracking() {
        locationService.stopTracking()
        stopUploadTimer()
        pendingLocation = nil
        updateStatusMessage()
    }

    private func updateStatusMessage() {
        if isTracking {
            statusMessage = "Tracking Active"
        } else if locationService.authorizationStatus.canTrack {
            statusMessage = "Tracking Stopped"
        } else if locationService.authorizationStatus == .notDetermined {
            statusMessage = "Waiting for permission..."
        } else {
            statusMessage = locationService.authorizationStatus.statusMessage
        }
    }

    // MARK: - Upload Throttling

    private func startUploadTimer() {
        // Invalidate any existing timer
        stopUploadTimer()

        // Create timer that fires at the selected interval
        uploadTimer = Timer.scheduledTimer(withTimeInterval: uploadInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.uploadPendingLocation()
            }
        }

        // Also fire immediately if we have data
        if pendingLocation != nil {
            uploadPendingLocation()
        }
    }

    private func stopUploadTimer() {
        uploadTimer?.invalidate()
        uploadTimer = nil
    }

    private func uploadPendingLocation() {
        guard let location = pendingLocation else { return }

        // Clear pending data
        pendingLocation = nil

        // Create LocationData with device info and upload (scramble if enabled)
        let scramble = scrambleEnabled ? scrambleDistance : 0
        let locationData = LocationData(from: location, deviceId: deviceId, deviceName: deviceName, scrambleDistanceMeters: scramble)
        networkService.uploadLocation(locationData)
    }

    func restoreDefaultEndpoints() {
        uploadEndpoints = NetworkService.defaultEndpointConfigurations()
    }
}
