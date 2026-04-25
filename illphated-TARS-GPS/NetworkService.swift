//
//  NetworkService.swift
//  illphated-TARS-GPS
//
//  Handles uploading location data to the remote API endpoint.
//

import Foundation

/// Service for uploading location data to the remote server
final class NetworkService {

    struct EndpointConfiguration: Codable, Identifiable, Equatable {
        let id: UUID
        var name: String
        var urlString: String
        var apiKey: String
        var isEnabled: Bool

        init(id: UUID = UUID(), name: String, urlString: String, apiKey: String, isEnabled: Bool = true) {
            self.id = id
            self.name = name
            self.urlString = urlString
            self.apiKey = apiKey
            self.isEnabled = isEnabled
        }

        var url: URL? {
            URL(string: urlString.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    private struct UploadTarget {
        let name: String
        let url: URL
        let apiKey: String
    }

    private struct PendingUpload {
        let locationData: LocationData
        let target: UploadTarget
    }

    // MARK: - Configuration

    /// Maximum number of retry attempts for failed uploads
    private let maxRetryAttempts = 3

    /// Delay between retry attempts (seconds)
    private let retryDelay: TimeInterval = 2.0

    // MARK: - Private Properties

    private let urlSession: URLSession

    /// Queue for managing upload operations
    private let uploadQueue = DispatchQueue(label: "com.illphated.tars-gps.upload", qos: .utility)

    /// Pending locations that failed to upload (for retry)
    private var endpointConfigurations: [EndpointConfiguration]

    private var pendingUploads: [PendingUpload] = []

    private let pendingUploadsLock = NSLock()
    private let endpointsLock = NSLock()

    // MARK: - Initialization

    init() {
        self.endpointConfigurations = Self.loadEndpointConfigurations()

        // Configure URLSession for background-capable uploads
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 60
        configuration.waitsForConnectivity = true

        self.urlSession = URLSession(configuration: configuration)
    }

    // MARK: - Public Methods

    /// Upload location data to the remote API
    /// - Parameter locationData: The location data to upload
    ///
    /// This method handles the upload asynchronously and will silently retry
    /// on failure. It does not block the calling thread.
    func uploadLocation(_ locationData: LocationData) {
        activeUploadTargets().forEach { target in
            uploadQueue.async { [weak self] in
                self?.performUpload(locationData, to: target, attempt: 1)
            }
        }
    }

    func getEndpointConfigurations() -> [EndpointConfiguration] {
        endpointsLock.lock()
        defer { endpointsLock.unlock() }
        return endpointConfigurations
    }

    func setEndpointConfigurations(_ configurations: [EndpointConfiguration]) {
        endpointsLock.lock()
        endpointConfigurations = configurations
        endpointsLock.unlock()
        Self.saveEndpointConfigurations(configurations)
    }

    // MARK: - Private Methods

    private func activeUploadTargets() -> [UploadTarget] {
        endpointsLock.lock()
        let configurations = endpointConfigurations
        endpointsLock.unlock()

        return configurations.compactMap { endpoint in
            guard endpoint.isEnabled, let url = endpoint.url else {
                return nil
            }

            return UploadTarget(
                name: endpoint.name,
                url: url,
                apiKey: endpoint.apiKey
            )
        }
    }

    private func performUpload(_ locationData: LocationData, to target: UploadTarget, attempt: Int) {
        // Build the request
        var request = URLRequest(url: target.url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(target.apiKey, forHTTPHeaderField: "X-API-KEY")

        // Encode location data as JSON
        do {
            let encoder = JSONEncoder()
            request.httpBody = try encoder.encode(locationData)
        } catch {
            // Encoding should never fail for LocationData, but log if it does
            print("[NetworkService] Failed to encode location data: \(error)")
            return
        }

        // Perform the upload
        let task = urlSession.dataTask(with: request) { [weak self] data, response, error in
            guard let self = self else { return }

            // Check for network errors
            if let error = error {
                self.handleUploadFailure(locationData, target: target, attempt: attempt, error: error)
                return
            }

            // Check HTTP status code
            if let httpResponse = response as? HTTPURLResponse {
                if (200...299).contains(httpResponse.statusCode) {
                    // Success - upload completed
                    #if DEBUG
                    print("[NetworkService] Upload successful to \(target.name): \(locationData.latitude), \(locationData.longitude)")
                    #endif
                } else {
                    // Server error - retry
                    let error = NSError(
                        domain: "NetworkService",
                        code: httpResponse.statusCode,
                        userInfo: [NSLocalizedDescriptionKey: "HTTP \(httpResponse.statusCode)"]
                    )
                    self.handleUploadFailure(locationData, target: target, attempt: attempt, error: error)
                }
            }
        }

        task.resume()
    }

    private func handleUploadFailure(_ locationData: LocationData, target: UploadTarget, attempt: Int, error: Error) {
        #if DEBUG
        print("[NetworkService] Upload to \(target.name) failed (attempt \(attempt)): \(error.localizedDescription)")
        #endif

        // Retry if under max attempts
        if attempt < maxRetryAttempts {
            uploadQueue.asyncAfter(deadline: .now() + retryDelay) { [weak self] in
                self?.performUpload(locationData, to: target, attempt: attempt + 1)
            }
        } else {
            // Max retries exceeded - add to pending queue for later retry
            addToPendingUploads(locationData, target: target)
        }
    }

    private func addToPendingUploads(_ locationData: LocationData, target: UploadTarget) {
        pendingUploadsLock.lock()
        defer { pendingUploadsLock.unlock() }

        // Limit pending queue size to prevent memory issues
        if pendingUploads.count < 100 {
            pendingUploads.append(PendingUpload(locationData: locationData, target: target))
        }

        #if DEBUG
        print("[NetworkService] Added \(target.name) upload to pending queue. Queue size: \(pendingUploads.count)")
        #endif
    }

    /// Retry any pending uploads that previously failed
    func retryPendingUploads() {
        pendingUploadsLock.lock()
        let uploadsToRetry = pendingUploads
        pendingUploads.removeAll()
        pendingUploadsLock.unlock()

        for pendingUpload in uploadsToRetry {
            uploadQueue.async { [weak self] in
                self?.performUpload(pendingUpload.locationData, to: pendingUpload.target, attempt: 1)
            }
        }
    }

    private static func loadEndpointConfigurations() -> [EndpointConfiguration] {
        let defaults = UserDefaults.standard

        if let data = defaults.data(forKey: "tars_upload_endpoints"),
           let endpoints = try? JSONDecoder().decode([EndpointConfiguration].self, from: data),
           !endpoints.isEmpty {
            return endpoints
        }

        return defaultEndpointConfigurations()
    }

    private static func saveEndpointConfigurations(_ configurations: [EndpointConfiguration]) {
        guard let data = try? JSONEncoder().encode(configurations) else {
            return
        }

        UserDefaults.standard.set(data, forKey: "tars_upload_endpoints")
    }

    static func defaultEndpointConfigurations() -> [EndpointConfiguration] {
        let sharedKey = "HwdgYMetEB3LPFb1cGxNWSZGPGwcUfJB8cO860IQaDokrnHb"

        return [
            EndpointConfiguration(
                name: "illphated",
                urlString: "https://illphated.com/wp-json/tars-gps/v1/location",
                apiKey: sharedKey
            ),
            EndpointConfiguration(
                name: "jimwashkau-site",
                urlString: "https://jimwashkau.com/api/location",
                apiKey: sharedKey
            )
        ]
    }
}
