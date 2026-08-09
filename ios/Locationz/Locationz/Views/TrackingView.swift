import SwiftUI
import MapKit

struct TrackingView: View {
    @ObservedObject var locationService = LocationService.shared

    @State private var cameraPosition: MapCameraPosition = .automatic
    @State private var serverPositions: [ServerPosition] = []
    @State private var positionFetchTimer: Timer?

    var body: some View {
        VStack(spacing: 0) {
            // Map
            Map(position: $cameraPosition) {
                if let location = locationService.lastLocation {
                    Annotation("Current", coordinate: location.coordinate) {
                        Image(systemName: "location.fill")
                            .foregroundStyle(.blue)
                            .padding(6)
                            .background(.background, in: Circle())
                            .overlay(Circle().strokeBorder(.blue.opacity(0.3), lineWidth: 1))
                            .shadow(color: .black.opacity(0.2), radius: 2, y: 1)
                            .accessibilityLabel("Your current location")
                    }
                }

                // Server positions (orange) — exclude own device
                ForEach(serverPositions.filter { $0.deviceId != locationService.deviceId }) { pos in
                    Annotation(pos.username, coordinate: CLLocationCoordinate2D(
                        latitude: pos.latitude, longitude: pos.longitude
                    )) {
                        Image(systemName: pos.isStale ? "clock" : "figure.stand")
                            .foregroundStyle(.white)
                            .padding(5)
                            .background(pos.isStale ? Color.gray : Color.orange, in: Circle())
                            .shadow(color: .black.opacity(0.2), radius: 2, y: 1)
                            .accessibilityLabel(
                                "\(pos.username)\(pos.isStale ? ", last known position" : "")"
                            )
                    }
                }
            }
            .frame(maxHeight: .infinity)
            .onChange(of: locationService.lastLocation) { _, newValue in
                if let loc = newValue {
                    withAnimation {
                        cameraPosition = .region(MKCoordinateRegion(
                            center: loc.coordinate,
                            latitudinalMeters: 500,
                            longitudinalMeters: 500
                        ))
                    }
                }
            }

            // Status panel
            VStack(spacing: 12) {
                // Tracking toggle
                Toggle(isOn: Binding(
                    get: { locationService.isTracking },
                    set: { newValue in
                        if newValue {
                            locationService.requestPermission()
                            locationService.startTracking()
                        } else {
                            locationService.stopTracking()
                        }
                    }
                )) {
                    Label {
                        Text(locationService.isTracking ? "Tracking Active" : "Tracking Paused")
                            .font(.headline)
                    } icon: {
                        Image(systemName: locationService.isTracking ? "location.fill" : "location.slash")
                            .foregroundStyle(locationService.isTracking ? .green : .secondary)
                    }
                }

                // Tracking state chips. A wrapping layout keeps these readable
                // at large Dynamic Type sizes instead of clipping.
                if locationService.isTracking {
                    trackingModeChips
                }

                // Nearby devices reported by the server
                let otherPositions = serverPositions.filter { $0.deviceId != locationService.deviceId }
                if !otherPositions.isEmpty {
                    Divider()
                    HStack(spacing: 6) {
                        Image(systemName: "globe")
                            .foregroundStyle(.orange)
                            .font(.caption)
                        Text("\(otherPositions.count) device\(otherPositions.count == 1 ? "" : "s") on server")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }

                Divider()

                // Stats
                HStack(alignment: .top, spacing: 0) {
                    statItem(title: "Buffered", value: "\(locationService.buffer.count)")
                        .frame(maxWidth: .infinity)
                    statItem(title: "Batch Size", value: "\(locationService.batchSize)")
                        .frame(maxWidth: .infinity)

                    if let loc = locationService.lastLocation {
                        statItem(
                            title: "Accuracy",
                            value: String(format: "%.0fm", loc.horizontalAccuracy)
                        )
                        .frame(maxWidth: .infinity)
                    }
                }

                // Upload error
                if let error = locationService.uploadError {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("Upload error: \(error)")
                }

                // Manual flush button
                if !locationService.buffer.isEmpty {
                    Button {
                        Task { await locationService.flushBuffer() }
                    } label: {
                        Label(
                            "Upload Now (\(locationService.buffer.count) points)",
                            systemImage: "arrow.up.circle.fill"
                        )
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                }

                // Coordinates display
                if let loc = locationService.lastLocation {
                    Text(String(
                        format: "%.6f, %.6f",
                        loc.coordinate.latitude,
                        loc.coordinate.longitude
                    ))
                    .font(.caption2.monospaced())
                    .foregroundStyle(.tertiary)
                    .textSelection(.enabled)
                    .accessibilityLabel("Current coordinates")
                }
            }
            .padding()
            // The panel can grow tall (many peers, large text), so let it
            // scroll internally rather than squeezing the map off screen.
            .frame(maxWidth: .infinity)
            .scrollableIfNeeded()
            .background(.ultraThinMaterial)
        }
        .ignoresSafeArea(.keyboard)
        .onAppear { startPositionFetch() }
        .onDisappear { stopPositionFetch() }
    }

    // MARK: - Tracking mode chips

    private var trackingModeChips: some View {
        // Chips are laid out with a wrapping HStack so nothing clips when the
        // user bumps up text size.
        WrapHStack(spacing: 6) {
            chip(
                text: locationService.trackingMode.description,
                systemImage: trackingModeIcon,
                color: trackingModeColor,
                prominent: true
            )

            if locationService.trackingMode == .sleeping {
                chip(
                    text: "Fence \(Int(locationService.geofenceRadius))m",
                    systemImage: "dot.circle.and.hand.point.up.left.fill",
                    color: .secondary
                )
                if locationService.lastSpeed > 0.5 {
                    chip(
                        text: String(format: "%.0f km/h", locationService.lastSpeed * 3.6),
                        systemImage: "speedometer",
                        color: .secondary
                    )
                }
            }

            if locationService.trackingMode == .continuous {
                chip(text: "10m filter", systemImage: "line.3.horizontal.decrease", color: .secondary)
            }

            if locationService.isCharging {
                chip(text: "Charging", systemImage: "bolt.fill", color: .green)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func chip(
        text: String,
        systemImage: String,
        color: Color,
        prominent: Bool = false
    ) -> some View {
        Label(text, systemImage: systemImage)
            .font(prominent ? .caption.weight(.semibold) : .caption)
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(color.opacity(0.12), in: Capsule())
            .accessibilityElement(children: .combine)
    }

    // MARK: - Position fetch timer

    private func startPositionFetch() {
        fetchServerPositions()
        positionFetchTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { _ in
            fetchServerPositions()
        }
    }

    private func stopPositionFetch() {
        positionFetchTimer?.invalidate()
        positionFetchTimer = nil
    }

    private func fetchServerPositions() {
        Task {
            if let positions = try? await APIService.shared.fetchAllPositions() {
                serverPositions = positions
            }
        }
    }

    // MARK: - Helpers

    private var trackingModeIcon: String {
        switch locationService.trackingMode {
        case .gettingFix: return "antenna.radiowaves.left.and.right"
        case .sleeping: return "moon.zzz.fill"
        case .continuous: return "arrow.triangle.swap"
        }
    }

    private var trackingModeColor: Color {
        switch locationService.trackingMode {
        case .gettingFix: return .blue
        case .sleeping: return .orange
        case .continuous: return .green
        }
    }

    private func statItem(title: String, value: String) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.title3.bold())
                .monospacedDigit()
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title): \(value)")
    }

}

private extension View {
    /// Wraps the view in a ScrollView that only scrolls once the content
    /// actually exceeds the available height, and caps how much of the screen
    /// the panel may claim.
    func scrollableIfNeeded() -> some View {
        ScrollView(.vertical) { self }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: 420)
    }
}

/// A horizontal stack that wraps onto additional lines when it runs out of
/// width. Used for status chips, which otherwise clip at large Dynamic Type
/// sizes.
struct WrapHStack: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let rows = layoutRows(maxWidth: maxWidth, subviews: subviews)

        let width = rows.map(\.width).max() ?? 0
        let height = rows.reduce(into: CGFloat.zero) { $0 += $1.height }
            + lineSpacing * CGFloat(max(0, rows.count - 1))

        return CGSize(width: min(width, maxWidth), height: height)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        let rows = layoutRows(maxWidth: bounds.width, subviews: subviews)
        var y = bounds.minY

        for row in rows {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(
                    at: CGPoint(x: x, y: y + (row.height - size.height) / 2),
                    proposal: ProposedViewSize(size)
                )
                x += size.width + spacing
            }
            y += row.height + lineSpacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func layoutRows(maxWidth: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var current = Row()

        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let needed = current.indices.isEmpty ? size.width : current.width + spacing + size.width

            if needed > maxWidth, !current.indices.isEmpty {
                rows.append(current)
                current = Row()
                current.indices = [index]
                current.width = size.width
                current.height = size.height
            } else {
                current.indices.append(index)
                current.width = needed
                current.height = max(current.height, size.height)
            }
        }

        if !current.indices.isEmpty { rows.append(current) }
        return rows
    }
}
