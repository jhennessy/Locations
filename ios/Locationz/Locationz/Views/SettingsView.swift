import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var api: APIService
    @ObservedObject var locationService = LocationService.shared

    @State private var serverURL: String = APIService.shared.baseURL
    @State private var batchSize: Double = Double(LocationService.shared.batchSize)
    @State private var flushInterval: Double = LocationService.shared.maxBufferAge

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Server URL", text: $serverURL)
                        .textContentType(.URL)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .onSubmit {
                            api.baseURL = serverURL
                        }
                        .onChange(of: serverURL) { _, newValue in
                            api.baseURL = newValue
                        }
                } header: {
                    Text("Server")
                } footer: {
                    Text("The base URL of your Locationz server.")
                }

                Section {
                    Toggle("Aggressive upload", isOn: $locationService.aggressiveUpload)

                    VStack(alignment: .leading, spacing: 4) {
                        LabeledContent("Batch size") {
                            Text("\(Int(batchSize)) points")
                                .monospacedDigit()
                        }
                        Slider(value: $batchSize, in: 1...50, step: 1) {
                            Text("Batch size")
                        }
                        .onChange(of: batchSize) { _, newValue in
                            locationService.batchSize = Int(newValue)
                        }
                        .accessibilityValue("\(Int(batchSize)) points")
                    }
                    .disabled(locationService.aggressiveUpload)

                    VStack(alignment: .leading, spacing: 4) {
                        LabeledContent("Max buffer age") {
                            Text("\(Int(flushInterval))s")
                                .monospacedDigit()
                        }
                        Slider(value: $flushInterval, in: 30...1800, step: 30) {
                            Text("Max buffer age")
                        }
                        .onChange(of: flushInterval) { _, newValue in
                            locationService.maxBufferAge = newValue
                        }
                        .accessibilityValue("\(Int(flushInterval)) seconds")
                    }
                    .disabled(locationService.aggressiveUpload)
                } header: {
                    Text("Upload")
                } footer: {
                    if locationService.aggressiveUpload {
                        Text("Aggressive upload sends each point as soon as it is recorded, ignoring the settings below.")
                    }
                }

                Section("Device") {
                    Button {
                        locationService.stopTracking()
                        locationService.deviceId = nil
                    } label: {
                        Label("Change Device", systemImage: "iphone.gen3")
                    }
                }

                Section("Account") {
                    if let user = api.currentUser {
                        LabeledContent("Signed in as", value: user.username)
                    }

                    Button(role: .destructive) {
                        locationService.stopTracking()
                        locationService.deviceId = nil
                        Task { await api.logout() }
                    } label: {
                        Label("Logout", systemImage: "rectangle.portrait.and.arrow.right")
                    }
                }

                Section("Info") {
                    LabeledContent("Buffer", value: "\(locationService.buffer.count) points")
                    LabeledContent("Status") {
                        Label(
                            locationService.isTracking ? "Tracking" : "Stopped",
                            systemImage: locationService.isTracking ? "location.fill" : "location.slash"
                        )
                        .foregroundStyle(locationService.isTracking ? .green : .secondary)
                    }
                    LabeledContent("Permission", value: permissionText)
                    if let version = Bundle.main.object(
                        forInfoDictionaryKey: "CFBundleShortVersionString"
                    ) as? String {
                        LabeledContent("Version", value: version)
                    }
                }
            }
            .navigationTitle("Settings")
        }
    }

    private var permissionText: String {
        switch locationService.authorizationStatus {
        case .authorizedAlways: return "Always"
        case .authorizedWhenInUse: return "When In Use"
        case .denied: return "Denied"
        case .restricted: return "Restricted"
        case .notDetermined: return "Not Set"
        @unknown default: return "Unknown"
        }
    }
}
