import SwiftUI

struct DeviceSelectionView: View {
    @EnvironmentObject var api: APIService
    @ObservedObject var locationService = LocationService.shared

    @State private var devices: [DeviceInfo] = []
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var showAddDevice = false
    @State private var newDeviceName = ""
    @State private var newDeviceIdentifier = ""

    var body: some View {
        NavigationStack {
            Group {
                if isLoading && devices.isEmpty {
                    ProgressView("Loading devices…")
                        .controlSize(.large)
                } else if let errorMessage, devices.isEmpty {
                    ContentUnavailableView {
                        Label("Couldn't Load Devices", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(errorMessage)
                    } actions: {
                        Button("Try Again") {
                            Task { await loadDevices() }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                } else if devices.isEmpty {
                    ContentUnavailableView {
                        Label("No Devices", systemImage: "iphone.slash")
                    } description: {
                        Text("Register a device to start tracking locations.")
                    } actions: {
                        Button("Add Device") { showAddDevice = true }
                            .buttonStyle(.borderedProminent)
                    }
                } else {
                    List {
                        ForEach(devices) { device in
                            deviceRow(device)
                        }
                        .onDelete(perform: deleteDevice)
                    }
                }
            }
            .navigationTitle("Select Device")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button(action: { showAddDevice = true }) {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Add device")
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button("Logout") {
                        locationService.stopTracking()
                        locationService.deviceId = nil
                        Task { await api.logout() }
                    }
                }
            }
            .task {
                await loadDevices()
            }
            .refreshable {
                await loadDevices()
            }
            .alert("Add Device", isPresented: $showAddDevice) {
                TextField("Device Name", text: $newDeviceName)
                TextField("Unique Identifier", text: $newDeviceIdentifier)
                Button("Cancel", role: .cancel) {
                    newDeviceName = ""
                    newDeviceIdentifier = ""
                }
                Button("Add") {
                    Task { await addDevice() }
                }
            } message: {
                Text("Enter a name and unique identifier for this device.")
            }
        }
    }

    private func deviceRow(_ device: DeviceInfo) -> some View {
        let isSelected = locationService.deviceId == device.id

        return Button(action: { selectDevice(device) }) {
            HStack(spacing: 12) {
                Image(systemName: "iphone.gen3")
                    .font(.title3)
                    .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                    .frame(width: 28)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    Text(device.name)
                        .font(.headline)
                    Text(device.identifier)
                        .font(.caption)
                        .monospaced()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let lastSeen = formattedLastSeen(device.lastSeen) {
                        Text("Last seen \(lastSeen)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer(minLength: 0)

                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.white, .green)
                        .accessibilityHidden(true)
                }
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .foregroundStyle(.primary)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    /// Server sends naive ISO timestamps; show them relative ("2 hours ago")
    /// rather than dumping the raw string.
    private func formattedLastSeen(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var date = formatter.date(from: raw)
        if date == nil {
            let basic = ISO8601DateFormatter()
            basic.formatOptions = [.withInternetDateTime]
            date = basic.date(from: raw) ?? basic.date(from: raw + "Z")
        }
        guard let date else { return raw }
        return date.formatted(.relative(presentation: .named))
    }

    private func selectDevice(_ device: DeviceInfo) {
        locationService.deviceId = device.id
    }

    private func loadDevices() async {
        isLoading = true
        do {
            devices = try await api.fetchDevices()
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func addDevice() async {
        guard !newDeviceName.isEmpty, !newDeviceIdentifier.isEmpty else { return }
        do {
            let device = try await api.createDevice(name: newDeviceName, identifier: newDeviceIdentifier)
            devices.append(device)
            newDeviceName = ""
            newDeviceIdentifier = ""
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func deleteDevice(at offsets: IndexSet) {
        for index in offsets {
            let device = devices[index]
            Task {
                do {
                    try await api.deleteDevice(id: device.id)
                    await MainActor.run {
                        devices.remove(at: index)
                        if locationService.deviceId == device.id {
                            locationService.deviceId = nil
                            locationService.stopTracking()
                        }
                    }
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
        }
    }
}
