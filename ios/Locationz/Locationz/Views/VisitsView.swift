import SwiftUI
import MapKit

struct VisitsView: View {
    @EnvironmentObject var api: APIService
    @ObservedObject var locationService = LocationService.shared

    @State private var visits: [VisitInfo] = []
    @State private var routeCoordinates: [CLLocationCoordinate2D] = []
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var cameraPosition: MapCameraPosition = .automatic
    @State private var selectedMapStyle: MapStyleOption = .standard
    @State private var selectedDate: Date = Calendar.current.startOfDay(for: Date())
    @State private var showAllVisits = false
    @State private var selectedPlaceDetail: PlaceDetail?

    struct PlaceDetail: Identifiable {
        let id: Int
        let visits: [VisitInfo]
    }

    enum MapStyleOption: String, CaseIterable {
        case standard = "Standard"
        case satellite = "Satellite"
        case hybrid = "Hybrid"

        var mapStyle: MapStyle {
            switch self {
            case .standard: .standard
            case .satellite: .imagery
            case .hybrid: .hybrid
            }
        }
    }

    private var visitsByPlace: [Int: [VisitInfo]] {
        Dictionary(grouping: visits, by: \.placeId)
    }

    var body: some View {
        NavigationStack {
            Group {
                if isLoading && visits.isEmpty {
                    ProgressView("Loading visits…")
                        .controlSize(.large)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(.systemGroupedBackground))
                } else {
                    VStack(spacing: 0) {
                        mapSection
                        dateNavigationBar
                        visitList
                    }
                }
            }
            .navigationTitle("Visits")
            .navigationBarTitleDisplayMode(.inline)
            .task { await loadVisits() }
            .sheet(item: $selectedPlaceDetail) { detail in
                placeDetailSheet(detail)
            }
        }
    }

    // MARK: - Visit List

    @ViewBuilder
    private var visitList: some View {
        if let errorMessage, visits.isEmpty {
            ContentUnavailableView {
                Label("Couldn't Load Visits", systemImage: "exclamationmark.triangle")
            } description: {
                Text(errorMessage)
            } actions: {
                Button("Try Again") {
                    Task { await loadVisits() }
                }
                .buttonStyle(.borderedProminent)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(.systemGroupedBackground))
        } else if visits.isEmpty {
            ContentUnavailableView(
                showAllVisits ? "No Visits Yet" : "No Visits",
                systemImage: "mappin.slash",
                description: Text(showAllVisits
                    ? "Visits are detected when you stay in one place for at least 5 minutes."
                    : "No visits recorded on this day.")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(.systemGroupedBackground))
        } else {
            ScrollView {
                LazyVStack(spacing: 10) {
                    summaryBar

                    ForEach(visits) { visit in
                        Button {
                            withAnimation {
                                cameraPosition = .region(MKCoordinateRegion(
                                    center: .init(
                                        latitude: visit.latitude,
                                        longitude: visit.longitude
                                    ),
                                    latitudinalMeters: 1000,
                                    longitudinalMeters: 1000
                                ))
                            }
                        } label: {
                            visitRow(visit)
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Shows this visit on the map")
                    }
                }
                .padding(.horizontal)
                .padding(.vertical, 12)
            }
            .background(Color(.systemGroupedBackground))
            .refreshable {
                await loadVisits()
            }
        }
    }

    /// Visit count and total time recorded for the current selection.
    private var summaryBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "mappin.and.ellipse")
                .imageScale(.small)
            Text("\(visits.count) visit\(visits.count == 1 ? "" : "s")")
            Text("·")
            Image(systemName: "clock")
                .imageScale(.small)
            Text(DurationFormatter.compact(totalDurationSeconds))
            Spacer()
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            "\(visits.count) visits, \(DurationFormatter.accessible(totalDurationSeconds)) total"
        )
        .padding(.horizontal, 4)
    }

    private var totalDurationSeconds: Int {
        visits.reduce(0) { $0 + $1.durationSeconds }
    }

    // MARK: - Map

    private var mapSection: some View {
        Map(position: $cameraPosition) {
            // Route polyline — only drawn in the single-day view, where the
            // server has cleaned the trace down to a useful number of points.
            if !showAllVisits, routeCoordinates.count >= 2 {
                MapPolyline(coordinates: routeCoordinates)
                    .stroke(.blue.opacity(0.7), lineWidth: 4)
            }

            ForEach(Array(visitsByPlace.keys.sorted()), id: \.self) { placeId in
                if let placeVisits = visitsByPlace[placeId],
                   let representative = placeVisits.first {
                    Annotation(
                        representative.displayTitle,
                        coordinate: .init(
                            latitude: representative.latitude,
                            longitude: representative.longitude
                        )
                    ) {
                        VStack(spacing: 2) {
                            if placeVisits.count > 1 {
                                Text("\(placeVisits.count)")
                                    .font(.caption2.bold())
                                    .monospacedDigit()
                                    .foregroundStyle(.white)
                                    .frame(minWidth: 20, minHeight: 20)
                                    .background(.red, in: Capsule())
                            }
                            Image(systemName: "mappin.circle.fill")
                                .font(.title2)
                                .foregroundStyle(.white, .red)
                                .shadow(color: .black.opacity(0.25), radius: 1, y: 1)
                        }
                        .contentShape(Rectangle())
                        .accessibilityLabel(
                            "\(representative.displayTitle), \(placeVisits.count) visit\(placeVisits.count == 1 ? "" : "s")"
                        )
                        .onTapGesture {
                            selectedPlaceDetail = PlaceDetail(
                                id: placeId,
                                visits: placeVisits.sorted {
                                    ($0.arrivalDate ?? .distantPast) > ($1.arrivalDate ?? .distantPast)
                                }
                            )
                        }
                    }
                }
            }
        }
        .mapStyle(selectedMapStyle.mapStyle)
        .frame(height: 300)
        .overlay(alignment: .bottomTrailing) {
            Picker("Map Style", selection: $selectedMapStyle) {
                ForEach(MapStyleOption.allCases, id: \.self) { option in
                    Text(option.rawValue).tag(option)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 220)
            // Segmented controls wash out over satellite imagery without a
            // backing surface.
            .padding(4)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .padding(8)
        }
    }

    // MARK: - Date Navigation

    private var dateNavigationBar: some View {
        HStack(spacing: 4) {
            Button {
                selectedDate = Calendar.current.date(byAdding: .day, value: -1, to: selectedDate) ?? selectedDate
                showAllVisits = false
                Task { await loadVisits() }
            } label: {
                Image(systemName: "chevron.left")
                    .fontWeight(.semibold)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .disabled(showAllVisits)
            .accessibilityLabel("Previous day")

            Spacer(minLength: 0)

            if showAllVisits {
                Text("All Visits")
                    .font(.headline)
            } else {
                Button {
                    selectedDate = Calendar.current.startOfDay(for: Date())
                    Task { await loadVisits() }
                } label: {
                    Group {
                        if Calendar.current.isDateInToday(selectedDate) {
                            Text("Today")
                        } else if Calendar.current.isDateInYesterday(selectedDate) {
                            Text("Yesterday")
                        } else {
                            Text(selectedDate, format: .dateTime.weekday(.abbreviated).month().day())
                        }
                    }
                    .font(.headline)
                }
                .foregroundStyle(.primary)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
                .accessibilityHint("Jump to today")
            }

            Spacer(minLength: 0)

            Button {
                selectedDate = Calendar.current.date(byAdding: .day, value: 1, to: selectedDate) ?? selectedDate
                showAllVisits = false
                Task { await loadVisits() }
            } label: {
                Image(systemName: "chevron.right")
                    .fontWeight(.semibold)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .disabled(showAllVisits || Calendar.current.isDateInToday(selectedDate))
            .accessibilityLabel("Next day")

            Divider()
                .frame(height: 20)
                .padding(.horizontal, 2)

            Button(showAllVisits ? "Today" : "All") {
                if showAllVisits {
                    showAllVisits = false
                    selectedDate = Calendar.current.startOfDay(for: Date())
                } else {
                    showAllVisits = true
                }
                Task { await loadVisits() }
            }
            .font(.subheadline.weight(.semibold))
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .padding(.horizontal, 8)
        .background(Color(.secondarySystemBackground))
        .overlay(alignment: .bottom) {
            Divider()
        }
    }

    // MARK: - Place Detail Sheet

    private func placeDetailSheet(_ detail: PlaceDetail) -> some View {
        NavigationStack {
            List {
                // Full address once at the top, rather than repeated per row.
                if let address = detail.visits.first?.address, !address.isEmpty {
                    Section {
                        Text(address)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }

                Section("\(detail.visits.count) visit\(detail.visits.count == 1 ? "" : "s")") {
                    ForEach(detail.visits) { visit in
                        VStack(alignment: .leading, spacing: 4) {
                            // Relative for the last month, absolute date beyond.
                            if let arrival = visit.arrivalDate {
                                Text(VisitDateFormatter.display(arrival))
                                    .font(.subheadline.weight(.semibold))
                            }
                            HStack(spacing: 4) {
                                if let arrival = visit.arrivalDate {
                                    // Keep the concrete day visible when the
                                    // heading above is only relative.
                                    if visit.hasRelativeDate {
                                        Text(arrival, format: .dateTime.month(.abbreviated).day())
                                        Text("·")
                                    }
                                    Text(arrival, format: .dateTime.hour().minute())
                                }
                                if let departure = visit.departureDate {
                                    Text("–")
                                    Text(departure, format: .dateTime.hour().minute())
                                }
                                Spacer()
                                Text(visit.formattedDuration)
                                    .fontWeight(.medium)
                                    .foregroundStyle(visit.isLongStay ? Color.indigo : .secondary)
                                    .accessibilityLabel(visit.accessibleDuration)
                            }
                            .font(.subheadline)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            .navigationTitle(detail.visits.first?.displayTitle ?? "Visits")
            .navigationBarTitleDisplayMode(.inline)
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
    }

    // MARK: - Visit Row

    private func visitRow(_ visit: VisitInfo) -> some View {
        HStack(alignment: .top, spacing: 12) {
            // Leading duration badge. Long stays get a distinct tint so
            // overnight/multi-day visits are scannable at a glance.
            Text(visit.formattedDuration)
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(visit.isLongStay ? Color.indigo : Color.blue, in: Capsule())
                .fixedSize()
                .accessibilityLabel("Duration \(visit.accessibleDuration)")

            VStack(alignment: .leading, spacing: 3) {
                Text(visit.displayTitle)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)

                if !visit.displaySubtitle.isEmpty {
                    Text(visit.displaySubtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                if let arrival = visit.arrivalDate {
                    // In the all-visits list the rows span months, so lead with
                    // how long ago it was; the single-day view already has the
                    // date in its navigation bar.
                    if showAllVisits {
                        Text(VisitDateFormatter.display(arrival))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.top, 2)
                    }

                    timeRangeLabel(visit: visit, arrival: arrival)
                        .padding(.top, 2)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    /// Arrival → departure times. Multi-day visits show the date on each end,
    /// otherwise a bare time would be ambiguous.
    private func timeRangeLabel(visit: VisitInfo, arrival: Date) -> some View {
        let departure = visit.departureDate
        let spansDays = departure.map { !Calendar.current.isDate($0, inSameDayAs: arrival) } ?? false
        let showDate = showAllVisits || spansDays

        return HStack(spacing: 5) {
            Image(systemName: "arrow.down.right.circle.fill")
                .foregroundStyle(.green)
                .imageScale(.small)
            Text(arrival, format: showDate
                 ? .dateTime.month(.abbreviated).day().hour().minute()
                 : .dateTime.hour().minute())

            if let departure {
                Image(systemName: "arrow.up.right.circle.fill")
                    .foregroundStyle(.orange)
                    .imageScale(.small)
                    .padding(.leading, 2)
                Text(departure, format: showDate
                     ? .dateTime.month(.abbreviated).day().hour().minute()
                     : .dateTime.hour().minute())
            }
        }
        .font(.caption)
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }

    // MARK: - Data Loading

    private func loadVisits() async {
        guard let deviceId = locationService.deviceId else {
            isLoading = false
            return
        }
        isLoading = true
        routeCoordinates = []

        do {
            if showAllVisits {
                visits = try await api.fetchVisits(deviceId: deviceId, limit: 1000)
            } else {
                let endOfDay = Calendar.current.date(byAdding: .day, value: 1, to: selectedDate)!
                visits = try await api.fetchVisits(
                    deviceId: deviceId,
                    limit: 200,
                    startDate: selectedDate,
                    endDate: endOfDay
                )
                // Best-effort route fetch — failures here shouldn't block the
                // visit list, so swallow and just leave routeCoordinates empty.
                do {
                    let route = try await api.fetchRoute(
                        deviceId: deviceId,
                        startDate: selectedDate,
                        endDate: endOfDay
                    )
                    routeCoordinates = route.map {
                        CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)
                    }
                } catch {
                    routeCoordinates = []
                }
            }
            // Sort earliest first
            visits.sort { ($0.arrivalDate ?? .distantPast) < ($1.arrivalDate ?? .distantPast) }
            errorMessage = nil
            zoomToFitVisits()
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func zoomToFitVisits() {
        guard !visits.isEmpty else { return }
        if visits.count == 1, let only = visits.first {
            withAnimation {
                cameraPosition = .region(MKCoordinateRegion(
                    center: .init(latitude: only.latitude, longitude: only.longitude),
                    latitudinalMeters: 2000,
                    longitudinalMeters: 2000
                ))
            }
            return
        }
        let lats = visits.map(\.latitude)
        let lons = visits.map(\.longitude)
        let center = CLLocationCoordinate2D(
            latitude: (lats.min()! + lats.max()!) / 2,
            longitude: (lons.min()! + lons.max()!) / 2
        )
        let span = MKCoordinateSpan(
            latitudeDelta: max((lats.max()! - lats.min()!) * 1.5, 0.01),
            longitudeDelta: max((lons.max()! - lons.min()!) * 1.5, 0.01)
        )
        withAnimation {
            cameraPosition = .region(MKCoordinateRegion(center: center, span: span))
        }
    }
}

#Preview("With Visits") {
    let service = LocationService.shared
    service.deviceId = 1
    return VisitsView()
        .environmentObject(APIService.shared)
}

#Preview("Empty") {
    VisitsView()
        .environmentObject(APIService.shared)
}
