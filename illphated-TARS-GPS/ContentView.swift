//
//  ContentView.swift
//  illphated-TARS-GPS
//
//  Main UI for the Live Location Uploader app.
//

import SwiftUI

struct ContentView: View {

    @StateObject private var viewModel = LocationViewModel()
    @State private var isShowingEndpointsEditor = false

    var body: some View {
        VStack(spacing: 32) {
            Spacer()

            // App title
            Text("Live Location Uploader")
                .font(.title)
                .fontWeight(.bold)

            // Device name & upload interval
            DeviceNameField(deviceName: $viewModel.deviceName)
            UploadIntervalPicker(interval: $viewModel.uploadInterval)
            ScrambleToggle(isEnabled: $viewModel.scrambleEnabled, distance: $viewModel.scrambleDistance)
            EndpointsSummaryCard(
                endpoints: viewModel.uploadEndpoints,
                onEditTap: { isShowingEndpointsEditor = true }
            )

            // Status indicator
            StatusView(
                isTracking: viewModel.isTracking,
                statusMessage: viewModel.statusMessage
            )

            // Coordinates display
            CoordinatesView(
                latitude: viewModel.latitude,
                longitude: viewModel.longitude
            )

            // Error message if any
            if let errorMessage = viewModel.errorMessage {
                ErrorMessageView(
                    message: errorMessage,
                    onSettingsTap: viewModel.openSettings
                )
            }

            // Prompt to upgrade to "Always" location
            if viewModel.showAlwaysLocationPrompt {
                AlwaysLocationBanner(onSettingsTap: viewModel.openSettings)
            }

            Spacer()

            // Toggle button
            TrackingButton(
                isTracking: viewModel.isTracking,
                isEnabled: viewModel.canToggleTracking,
                action: viewModel.toggleTracking
            )

            Spacer()
                .frame(height: 40)
        }
        .padding(.horizontal, 24)
        .onAppear {
            viewModel.onAppear()
        }
        .sheet(isPresented: $isShowingEndpointsEditor) {
            NavigationStack {
                EndpointsEditorView(
                    endpoints: $viewModel.uploadEndpoints,
                    onRestoreDefaults: viewModel.restoreDefaultEndpoints
                )
            }
        }
    }
}

// MARK: - Device Name Field

struct DeviceNameField: View {
    @Binding var deviceName: String
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "iphone")
                .foregroundColor(.secondary)
            TextField("Device Name", text: $deviceName)
                .font(.body)
                .focused($isFocused)
                .submitLabel(.done)
                .onSubmit { isFocused = false }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color(.systemGray6))
        )
    }
}

// MARK: - Upload Interval Picker

struct UploadIntervalPicker: View {
    @Binding var interval: TimeInterval

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "timer")
                .foregroundColor(.secondary)
            Text("Upload every")
                .font(.body)
                .foregroundColor(.secondary)
            Spacer()
            Picker("Interval", selection: $interval) {
                ForEach(LocationViewModel.uploadIntervalOptions, id: \.value) { option in
                    Text(option.label).tag(option.value)
                }
            }
            .pickerStyle(.menu)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color(.systemGray6))
        )
    }
}

// MARK: - Scramble Toggle

struct ScrambleToggle: View {
    @Binding var isEnabled: Bool
    @Binding var distance: Double
    @FocusState private var isFocused: Bool

    private var distanceText: Binding<String> {
        Binding(
            get: { String(Int(distance)) },
            set: { newValue in
                if let parsed = Double(newValue), parsed > 0 {
                    distance = parsed
                }
            }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "location.slash")
                    .foregroundColor(isEnabled ? .orange : .secondary)
                Text("Scramble Location")
                    .font(.body)
                Spacer()
                Toggle("", isOn: $isEnabled)
                    .labelsHidden()
            }

            if isEnabled {
                Divider()
                    .padding(.vertical, 8)
                HStack(spacing: 8) {
                    Text("Radius")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                    Spacer()
                    TextField("meters", text: distanceText)
                        .font(.system(.body, design: .monospaced))
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 80)
                        .focused($isFocused)
                    Text("m")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color(.systemGray6))
        )
        .animation(.easeInOut(duration: 0.2), value: isEnabled)
    }
}

// MARK: - Endpoints

struct EndpointsSummaryCard: View {
    let endpoints: [NetworkService.EndpointConfiguration]
    let onEditTap: () -> Void

    private var enabledCount: Int {
        endpoints.filter(\.isEnabled).count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Upload Endpoints", systemImage: "network")
                    .font(.body)
                Spacer()
                Button("Edit", action: onEditTap)
                    .font(.subheadline.weight(.semibold))
            }

            Text("\(enabledCount) of \(max(endpoints.count, 0)) enabled")
                .font(.subheadline)
                .foregroundColor(.secondary)

            ForEach(endpoints.prefix(3)) { endpoint in
                HStack(spacing: 10) {
                    Circle()
                        .fill(endpoint.isEnabled ? Color.green : Color.gray)
                        .frame(width: 8, height: 8)
                    Text(endpoint.name)
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Text(endpoint.urlString)
                        .font(.caption.monospaced())
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color(.systemGray6))
        )
    }
}

struct EndpointsEditorView: View {
    @Binding var endpoints: [NetworkService.EndpointConfiguration]
    let onRestoreDefaults: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var draft = NetworkService.EndpointConfiguration(name: "", urlString: "", apiKey: "")
    @State private var editingId: NetworkService.EndpointConfiguration.ID?

    var body: some View {
        Form {
            Section("Configured Endpoints") {
                if endpoints.isEmpty {
                    Text("No endpoints configured yet.")
                        .foregroundColor(.secondary)
                }

                ForEach($endpoints) { $endpoint in
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Toggle("Enabled", isOn: $endpoint.isEnabled)
                            Spacer()
                            Button("Edit") {
                                draft = endpoint
                                editingId = endpoint.id
                            }
                            .font(.subheadline.weight(.semibold))
                        }
                        TextField("Name", text: $endpoint.name)
                            .textInputAutocapitalization(.never)
                        TextField("Endpoint URL", text: $endpoint.urlString)
                            .textInputAutocapitalization(.never)
                            .keyboardType(.URL)
                            .autocorrectionDisabled()
                        SecureField("API Key", text: $endpoint.apiKey)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    .padding(.vertical, 4)
                }
                .onDelete { offsets in
                    endpoints.remove(atOffsets: offsets)
                }
            }

            Section(editingId == nil ? "Add Endpoint" : "Update Draft") {
                TextField("Name", text: $draft.name)
                    .textInputAutocapitalization(.never)
                TextField("Endpoint URL", text: $draft.urlString)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    .autocorrectionDisabled()
                SecureField("API Key", text: $draft.apiKey)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                Button(editingId == nil ? "Add Endpoint" : "Save Endpoint") {
                    let cleaned = NetworkService.EndpointConfiguration(
                        id: editingId ?? UUID(),
                        name: draft.name.trimmingCharacters(in: .whitespacesAndNewlines),
                        urlString: draft.urlString.trimmingCharacters(in: .whitespacesAndNewlines),
                        apiKey: draft.apiKey.trimmingCharacters(in: .whitespacesAndNewlines),
                        isEnabled: true
                    )

                    guard !cleaned.name.isEmpty, !cleaned.urlString.isEmpty, !cleaned.apiKey.isEmpty else {
                        return
                    }

                    if let editingId, let index = endpoints.firstIndex(where: { $0.id == editingId }) {
                        endpoints[index] = cleaned
                    } else {
                        endpoints.append(cleaned)
                    }

                    draft = NetworkService.EndpointConfiguration(name: "", urlString: "", apiKey: "")
                    editingId = nil
                }

                if editingId != nil {
                    Button("Cancel Edit", role: .cancel) {
                        draft = NetworkService.EndpointConfiguration(name: "", urlString: "", apiKey: "")
                        editingId = nil
                    }
                }
            }

            Section {
                Button("Restore Default Endpoints", role: .destructive) {
                    onRestoreDefaults()
                }
            }
        }
        .navigationTitle("Endpoints")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Done") {
                    dismiss()
                }
            }
        }
        .onChange(of: endpoints) { _, updatedEndpoints in
            if let current = updatedEndpoints.first(where: { $0.id == editingId }) {
                draft = current
            }
        }
        .onTapGesture {
            // Keep Form tap from doing nothing when the user wants to end editing.
        }
    }
}

// MARK: - Status View

struct StatusView: View {
    let isTracking: Bool
    let statusMessage: String

    var body: some View {
        HStack(spacing: 12) {
            // Animated indicator dot
            Circle()
                .fill(isTracking ? Color.green : Color.gray)
                .frame(width: 12, height: 12)
                .overlay(
                    Circle()
                        .stroke(isTracking ? Color.green.opacity(0.5) : Color.clear, lineWidth: 4)
                        .scaleEffect(isTracking ? 1.5 : 1.0)
                        .opacity(isTracking ? 0 : 1)
                        .animation(
                            isTracking ?
                                Animation.easeOut(duration: 1.0).repeatForever(autoreverses: false) :
                                .default,
                            value: isTracking
                        )
                )

            Text(statusMessage)
                .font(.headline)
                .foregroundColor(isTracking ? .green : .secondary)
        }
        .padding(.vertical, 16)
        .padding(.horizontal, 24)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color(.systemGray6))
        )
    }
}

// MARK: - Coordinates View

struct CoordinatesView: View {
    let latitude: String
    let longitude: String

    var body: some View {
        VStack(spacing: 16) {
            CoordinateRow(label: "Latitude", value: latitude)
            CoordinateRow(label: "Longitude", value: longitude)
        }
        .padding(20)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(Color(.systemBackground))
                .shadow(color: .black.opacity(0.1), radius: 8, y: 4)
        )
    }
}

struct CoordinateRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack {
            Text(label)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .frame(width: 80, alignment: .leading)

            Spacer()

            Text(value)
                .font(.system(.title2, design: .monospaced))
                .fontWeight(.medium)
        }
    }
}

// MARK: - Error Message View

struct ErrorMessageView: View {
    let message: String
    let onSettingsTap: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Text(message)
                .font(.subheadline)
                .foregroundColor(.red)
                .multilineTextAlignment(.center)

            Button("Open Settings") {
                onSettingsTap()
            }
            .font(.subheadline)
            .foregroundColor(.blue)
        }
        .padding()
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color.red.opacity(0.1))
        )
    }
}

// MARK: - Tracking Button

struct TrackingButton: View {
    let isTracking: Bool
    let isEnabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: isTracking ? "stop.fill" : "location.fill")
                Text(isTracking ? "Stop Tracking" : "Start Tracking")
                    .fontWeight(.semibold)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
            .background(
                RoundedRectangle(cornerRadius: 14)
                    .fill(buttonBackgroundColor)
            )
            .foregroundColor(.white)
        }
        .disabled(!isEnabled && !isTracking)
        .opacity(isEnabled || isTracking ? 1.0 : 0.5)
    }

    private var buttonBackgroundColor: Color {
        if isTracking {
            return .red
        } else if isEnabled {
            return .blue
        } else {
            return .gray
        }
    }
}

// MARK: - Always Location Banner

struct AlwaysLocationBanner: View {
    let onSettingsTap: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "location.slash.circle.fill")
                    .foregroundColor(.orange)
                    .font(.title3)
                Text("Background tracking limited")
                    .font(.subheadline)
                    .fontWeight(.semibold)
            }
            Text("Location is only tracked while the app is open. To track in the background, change location access to \"Always\" in Settings.")
                .font(.caption)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
            Button("Open Settings") {
                onSettingsTap()
            }
            .font(.subheadline)
            .fontWeight(.medium)
            .foregroundColor(.white)
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
            .background(Capsule().fill(Color.orange))
            .padding(.top, 4)
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color.orange.opacity(0.1))
        )
    }
}

// MARK: - Preview

#Preview {
    ContentView()
}
