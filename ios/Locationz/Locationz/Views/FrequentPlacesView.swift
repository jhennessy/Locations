import SwiftUI
import MapKit

struct FrequentPlacesView: View {
    @EnvironmentObject var api: APIService

    @State private var places: [PlaceInfo] = []
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var cameraPosition: MapCameraPosition = .automatic
    @State private var expandedPlaceId: Int?
    @State private var placeVisits: [Int: [VisitInfo]] = [:]
    @State private var loadingVisitsFor: Int?
    @State private var placeBeingCorrected: PlaceInfo?

    var body: some View {
        NavigationStack {
            ScrollView {
                if isLoading && places.isEmpty {
                    ProgressView("Loading places…")
                        .controlSize(.large)
                        .frame(maxWidth: .infinity, minHeight: 300)
                } else if let errorMessage, places.isEmpty {
                    ContentUnavailableView {
                        Label("Couldn't Load Places", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(errorMessage)
                    } actions: {
                        Button("Try Again") {
                            Task { await loadPlaces() }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .frame(maxWidth: .infinity, minHeight: 400)
                } else if places.isEmpty {
                    ContentUnavailableView(
                        "No Frequent Places",
                        systemImage: "star.slash",
                        description: Text("Places visited two or more times will appear here.")
                    )
                    .frame(maxWidth: .infinity, minHeight: 400)
                } else {
                    VStack(spacing: 16) {
                        // Map with all known places
                        // (padding applied below so cards align with the map)
                        Map(position: $cameraPosition) {
                            ForEach(places) { place in
                                Annotation(
                                    place.displayTitle,
                                    coordinate: .init(
                                        latitude: place.latitude,
                                        longitude: place.longitude
                                    )
                                ) {
                                    HStack(spacing: 2) {
                                        if place.isManual {
                                            Image(systemName: "checkmark.seal.fill")
                                                .font(.caption2)
                                        }
                                        Text("\(place.visitCount)")
                                            .font(.caption.bold())
                                            .monospacedDigit()
                                    }
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 7)
                                    .frame(minWidth: 30, minHeight: 30)
                                    .background(
                                        annotationColor(for: place),
                                        in: Capsule()
                                    )
                                    .overlay(Capsule().strokeBorder(.white, lineWidth: 1.5))
                                    .shadow(color: .black.opacity(0.2), radius: 2, y: 1)
                                    .accessibilityLabel(
                                        place.isManual
                                        ? "\(place.displayTitle), custom place, \(place.visitCount) visits"
                                        : "\(place.displayTitle), \(place.visitCount) visits"
                                    )
                                }
                            }
                        }
                        .frame(height: 300)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .padding(.horizontal)

                        // Ranked list
                        LazyVStack(spacing: 10) {
                            ForEach(Array(places.enumerated()), id: \.element.id) { index, place in
                                Button {
                                    handlePlaceTap(place)
                                } label: {
                                    placeRow(place, rank: index + 1)
                                }
                                .buttonStyle(.plain)
                                .accessibilityHint(
                                    expandedPlaceId == place.id ? "Collapses visit history" : "Expands visit history"
                                )
                                .contextMenu {
                                    Button {
                                        placeBeingCorrected = place
                                    } label: {
                                        Label("Correct Place", systemImage: "square.and.pencil")
                                    }
                                }
                            }
                        }
                        .padding(.horizontal)
                    }
                    .padding(.top, 8)
                    .padding(.bottom, 16)
                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Frequent Places")
            .task {
                await loadPlaces()
            }
            .refreshable {
                await loadPlaces()
            }
            .sheet(item: $placeBeingCorrected) { place in
                PlaceCorrectionView(place: place) { updated in
                    apply(updated)
                }
                .environmentObject(api)
            }
        }
    }

    /// Merges a server-corrected place back into the list. A correction can
    /// absorb other places and repoint their visits, so the whole list and any
    /// cached visits are refetched rather than patched in place.
    private func apply(_ updated: PlaceInfo) {
        if let index = places.firstIndex(where: { $0.id == updated.id }) {
            places[index] = updated
        }
        placeVisits.removeValue(forKey: updated.id)
        Task { await loadPlaces() }
    }

    /// Selected place wins over the custom tint, so the expanded row is still
    /// findable on the map.
    private func annotationColor(for place: PlaceInfo) -> Color {
        if expandedPlaceId == place.id { return .blue }
        return place.isManual ? .indigo : .orange
    }

    private func placeRow(_ place: PlaceInfo, rank: Int) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                // Rank badge. Top three get a filled treatment so the ranking
                // reads without counting rows.
                Text("\(rank)")
                    .font(.footnote.weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(rank <= 3 ? .white : .secondary)
                    .frame(minWidth: 26, minHeight: 26)
                    .background {
                        if rank <= 3 {
                            Circle().fill(Color.accentColor)
                        } else {
                            Circle().fill(Color(.tertiarySystemFill))
                        }
                    }
                    .accessibilityLabel("Rank \(rank)")

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        // Custom places are user-corrected ground truth; the
                        // filled seal marks them apart from auto-detected ones.
                        if place.isManual {
                            Image(systemName: "checkmark.seal.fill")
                                .font(.caption)
                                .foregroundStyle(.blue)
                                .accessibilityLabel("Custom place")
                        }

                        Text(place.displayTitle)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(2)
                    }

                    // Previously gated on `place.name != nil`, which meant the
                    // locality never showed for the (very common) unnamed place.
                    if !place.displaySubtitle.isEmpty {
                        Text(place.displaySubtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    statsRow(place)
                        .padding(.top, 3)
                }

                Spacer(minLength: 0)

                // Correcting a place is a separate action from expanding it,
                // so it gets its own hit target rather than sharing the row tap.
                Button {
                    placeBeingCorrected = place
                } label: {
                    Image(systemName: "square.and.pencil")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Correct \(place.displayTitle)")
                .accessibilityHint("Opens search and map to fix this place")

                Image(systemName: "chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(expandedPlaceId == place.id ? 180 : 0))
                    .frame(width: 28, height: 28)
                    .accessibilityHidden(true)
            }
            .padding(12)

            // Expanded visits section
            if expandedPlaceId == place.id {
                Divider()

                if loadingVisitsFor == place.id {
                    ProgressView()
                        .padding()
                } else if let visits = placeVisits[place.id], !visits.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(visits) { visit in
                            visitRow(visit)
                            if visit.id != visits.last?.id {
                                Divider().padding(.leading, 16)
                            }
                        }
                    }
                } else {
                    Text("No visits found")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                }
            }
        }
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    /// Visit count / total / average. Uses a wrapping layout because long-stay
    /// durations ("12d 4h") no longer fit on one line at larger text sizes.
    private func statsRow(_ place: PlaceInfo) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                statsContent(place)
            }
            VStack(alignment: .leading, spacing: 3) {
                statsContent(place)
            }
        }
        .font(.caption)
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            "\(place.visitCount) visits, \(place.accessibleTotalTime) total, \(place.accessibleAvgTime) average"
        )
    }

    @ViewBuilder
    private func statsContent(_ place: PlaceInfo) -> some View {
        Label("\(place.visitCount)", systemImage: "arrow.counterclockwise")
        Label(place.formattedTotalTime, systemImage: "clock")
        Label("avg \(place.formattedAvgTime)", systemImage: "timer")
    }

    private func visitRow(_ visit: VisitInfo) -> some View {
        HStack(spacing: 12) {
            Text(visit.formattedDuration)
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(visit.isLongStay ? Color.indigo : Color.blue, in: Capsule())
                .fixedSize()
                .accessibilityLabel("Duration \(visit.accessibleDuration)")

            VStack(alignment: .leading, spacing: 2) {
                // Recent visits read relatively ("3 days ago"); older ones fall
                // back to the calendar date, where "43 weeks ago" would be worse.
                if let arrival = visit.arrivalDate {
                    Text(VisitDateFormatter.display(arrival))
                        .font(.caption.weight(.semibold))
                }
                HStack(spacing: 4) {
                    if let arrival = visit.arrivalDate {
                        // A relative label alone loses the actual day, so keep
                        // the short date beside the times.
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
                }
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }

    private func handlePlaceTap(_ place: PlaceInfo) {
        withAnimation {
            if expandedPlaceId == place.id {
                expandedPlaceId = nil
            } else {
                expandedPlaceId = place.id
                cameraPosition = .region(MKCoordinateRegion(
                    center: .init(latitude: place.latitude, longitude: place.longitude),
                    latitudinalMeters: 2000,
                    longitudinalMeters: 2000
                ))

                // Load visits if not already cached
                if placeVisits[place.id] == nil {
                    loadingVisitsFor = place.id
                    Task {
                        do {
                            let visits = try await api.fetchPlaceVisits(placeId: place.id)
                            placeVisits[place.id] = visits
                        } catch {
                            placeVisits[place.id] = []
                        }
                        loadingVisitsFor = nil
                    }
                }
            }
        }
    }

    private func loadPlaces() async {
        isLoading = true
        do {
            places = try await api.fetchFrequentPlaces()
            errorMessage = nil
            if let first = places.first {
                cameraPosition = .region(MKCoordinateRegion(
                    center: .init(latitude: first.latitude, longitude: first.longitude),
                    latitudinalMeters: 5000,
                    longitudinalMeters: 5000
                ))
            }
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }
}

// MARK: - Place Correction Sheet

/// Lets the user correct a place by hand — pick the real business/address from
/// a MapKit search, then nudge the exact pin position if the search result is
/// slightly off (or skip the search entirely and just move the pin).
///
/// Saving marks the place *custom* server-side, which stops the GPS centroid
/// from dragging it back and absorbs nearby auto-detected duplicates.
struct PlaceCorrectionView: View {
    let place: PlaceInfo
    /// Called with the server's updated place once a correction is saved.
    var onSaved: (PlaceInfo) -> Void

    @EnvironmentObject private var api: APIService
    @Environment(\.dismiss) private var dismiss

    @State private var name: String = ""
    @State private var address: String = ""
    @State private var coordinate: CLLocationCoordinate2D
    @State private var cameraPosition: MapCameraPosition

    @State private var searchText: String = ""
    @State private var searchResults: [SearchResult] = []
    @State private var isSearching = false
    @State private var searchError: String?
    /// The picked search result, so it can be shown as selected and so we know
    /// not to overwrite its address with a reverse-geocode.
    @State private var selectedResultId: SearchResult.ID?

    @State private var isSaving = false
    @State private var saveError: String?
    @State private var isReverseGeocoding = false
    @State private var absorbNearby = true

    /// Search debounce + reverse-geocode task, cancelled when superseded.
    @State private var searchTask: Task<Void, Never>?
    @State private var geocodeTask: Task<Void, Never>?

    private let geocoder = CLGeocoder()

    /// A flattened `MKMapItem`, so the row rendering stays simple and the
    /// distance from the original place position is computed once.
    struct SearchResult: Identifiable {
        let id = UUID()
        let name: String
        let address: String
        let coordinate: CLLocationCoordinate2D
        let distanceMeters: CLLocationDistance

        var formattedDistance: String {
            if distanceMeters < 1000 {
                return "\(Int(distanceMeters.rounded())) m"
            }
            return String(format: "%.1f km", distanceMeters / 1000)
        }
    }

    init(place: PlaceInfo, onSaved: @escaping (PlaceInfo) -> Void) {
        self.place = place
        self.onSaved = onSaved
        let start = CLLocationCoordinate2D(latitude: place.latitude, longitude: place.longitude)
        _coordinate = State(initialValue: start)
        _name = State(initialValue: place.name ?? "")
        _address = State(initialValue: place.address ?? "")
        _cameraPosition = State(initialValue: .region(MKCoordinateRegion(
            center: start,
            latitudinalMeters: 400,
            longitudinalMeters: 400
        )))
    }

    /// The place's original position, used as the search bias centre and the
    /// reference point for result distances.
    private var origin: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: place.latitude, longitude: place.longitude)
    }

    /// How far the pin has been moved from where the server thinks the place is.
    private var offsetFromOriginal: CLLocationDistance {
        CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
            .distance(from: CLLocation(latitude: origin.latitude, longitude: origin.longitude))
    }

    var body: some View {
        NavigationStack {
            Form {
                detailsSection
                searchSection
                fineTuneSection
                if place.isManual {
                    clearCustomSection
                }
                if let saveError {
                    Section {
                        Label(saveError, systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Correct Place")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                    } else {
                        Button("Save") { Task { await save() } }
                            .fontWeight(.semibold)
                            .disabled(!hasChanges)
                    }
                }
            }
            .interactiveDismissDisabled(isSaving)
        }
    }

    /// Enabled only when there is something to send — avoids marking a place
    /// custom by opening and closing the sheet.
    private var hasChanges: Bool {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedAddress = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedName != (place.name ?? "") { return true }
        if trimmedAddress != (place.address ?? "") { return true }
        // Sub-metre jitter from the map camera shouldn't count as an edit.
        return offsetFromOriginal > 1
    }

    // MARK: Sections

    private var detailsSection: some View {
        Section {
            TextField("Name", text: $name)
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
            TextField("Address", text: $address, axis: .vertical)
                .lineLimit(1...3)
        } header: {
            Text("Details")
        } footer: {
            if place.isManual {
                Label("This is already a custom place.", systemImage: "checkmark.seal.fill")
                    .font(.caption)
                    .foregroundStyle(.blue)
            } else {
                Text("Saving marks this as a custom place, so it won't drift as new GPS data arrives.")
            }
        }
    }

    private var searchSection: some View {
        Section {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Search business or address", text: $searchText)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .onSubmit { runSearch(immediately: true) }
                    .onChange(of: searchText) { _, _ in runSearch() }
                if isSearching {
                    ProgressView()
                } else if !searchText.isEmpty {
                    Button {
                        searchText = ""
                        searchResults = []
                        searchError = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }
            }

            if let searchError {
                Text(searchError)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            ForEach(searchResults) { result in
                Button {
                    select(result)
                } label: {
                    searchResultRow(result)
                }
                .buttonStyle(.plain)
            }
        } header: {
            Text("Search Nearby")
        } footer: {
            Text("Results are ranked around this place's current position. Tap one to fill in its name, address and coordinates.")
        }
    }

    private func searchResultRow(_ result: SearchResult) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: selectedResultId == result.id ? "checkmark.circle.fill" : "mappin.circle")
                .foregroundStyle(selectedResultId == result.id ? Color.accentColor : .secondary)
                .imageScale(.large)

            VStack(alignment: .leading, spacing: 2) {
                Text(result.name)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                if !result.address.isEmpty {
                    Text(result.address)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }

            Spacer(minLength: 0)

            Text(result.formattedDistance)
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Selects this location")
    }

    private var fineTuneSection: some View {
        Section {
            ZStack {
                // The pin stays pinned to the centre of the map; panning the
                // map underneath it is what repositions the place. This avoids
                // the fiddly drag-a-small-target problem on a phone.
                Map(position: $cameraPosition)
                    .frame(height: 220)
                    .onMapCameraChange(frequency: .onEnd) { context in
                        coordinate = context.region.center
                        reverseGeocodeIfNeeded()
                    }
                    .accessibilityLabel("Map for fine-tuning the place position")

                Image(systemName: "mappin")
                    .font(.title)
                    .foregroundStyle(.red)
                    .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
                    // Nudge up so the pin's point sits on the map centre.
                    .offset(y: -11)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .listRowInsets(EdgeInsets())

            HStack {
                Label {
                    Text(String(format: "%.5f, %.5f", coordinate.latitude, coordinate.longitude))
                        .monospacedDigit()
                } icon: {
                    Image(systemName: "location.fill")
                }
                .font(.caption)
                .foregroundStyle(.secondary)

                Spacer()

                if isReverseGeocoding {
                    ProgressView()
                } else if offsetFromOriginal > 1 {
                    Text("moved \(Int(offsetFromOriginal.rounded())) m")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if offsetFromOriginal > 1 {
                Button("Reset Position") {
                    withAnimation {
                        coordinate = origin
                        cameraPosition = .region(MKCoordinateRegion(
                            center: origin,
                            latitudinalMeters: 400,
                            longitudinalMeters: 400
                        ))
                    }
                }
                .font(.subheadline)
            }

            Toggle("Absorb nearby places", isOn: $absorbNearby)
                .font(.subheadline)
        } header: {
            Text("Fine-Tune Position")
        } footer: {
            Text(absorbNearby
                 ? "Drag the map to place the pin exactly. Nearby auto-detected places will be merged into this one and their visits moved here."
                 : "Drag the map to place the pin exactly. Nearby auto-detected places will be left alone.")
        }
    }

    private var clearCustomSection: some View {
        Section {
            Button(role: .destructive) {
                Task { await clearCustom() }
            } label: {
                Label("Clear Custom Place", systemImage: "arrow.uturn.backward")
            }
            .disabled(isSaving)
        } footer: {
            Text("Keeps the name, address and position but lets the server manage this place automatically again.")
        }
    }

    // MARK: Search

    /// Debounced so typing doesn't fire a request per keystroke; `immediately`
    /// skips the delay when the user explicitly submits.
    private func runSearch(immediately: Bool = false) {
        searchTask?.cancel()
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.count >= 2 else {
            searchResults = []
            searchError = nil
            isSearching = false
            return
        }

        searchTask = Task {
            if !immediately {
                try? await Task.sleep(nanoseconds: 350_000_000)
                if Task.isCancelled { return }
            }

            isSearching = true
            defer { isSearching = false }

            let request = MKLocalSearch.Request()
            request.naturalLanguageQuery = query
            // Bias results to the neighbourhood of the place being corrected,
            // so "Migros" finds the one down the street, not one nationwide.
            request.region = MKCoordinateRegion(
                center: origin,
                latitudinalMeters: 5000,
                longitudinalMeters: 5000
            )

            do {
                let response = try await MKLocalSearch(request: request).start()
                if Task.isCancelled { return }
                let originLocation = CLLocation(latitude: origin.latitude, longitude: origin.longitude)
                searchResults = response.mapItems.compactMap { item in
                    guard let itemCoordinate = item.placemark.location?.coordinate else { return nil }
                    return SearchResult(
                        name: item.name ?? item.placemark.title ?? "Unnamed",
                        address: Self.formattedAddress(from: item.placemark),
                        coordinate: itemCoordinate,
                        distanceMeters: originLocation.distance(
                            from: CLLocation(
                                latitude: itemCoordinate.latitude,
                                longitude: itemCoordinate.longitude
                            )
                        )
                    )
                }
                searchError = searchResults.isEmpty ? "No matches found." : nil
            } catch {
                if Task.isCancelled { return }
                searchResults = []
                // MKLocalSearch reports "no results" as an error; don't dress
                // that up as a failure.
                let nsError = error as NSError
                if nsError.domain == MKError.errorDomain,
                   nsError.code == MKError.placemarkNotFound.rawValue {
                    searchError = "No matches found."
                } else {
                    searchError = error.localizedDescription
                }
            }
        }
    }

    private func select(_ result: SearchResult) {
        selectedResultId = result.id
        name = result.name
        address = result.address
        coordinate = result.coordinate
        withAnimation {
            cameraPosition = .region(MKCoordinateRegion(
                center: result.coordinate,
                latitudinalMeters: 300,
                longitudinalMeters: 300
            ))
        }
    }

    /// Fills the address from the dropped pin, but only when the user hasn't
    /// picked a search result — their explicit choice outranks a geocode.
    private func reverseGeocodeIfNeeded() {
        guard selectedResultId == nil else { return }
        guard offsetFromOriginal > 5 else { return }

        geocodeTask?.cancel()
        let target = coordinate
        geocodeTask = Task {
            try? await Task.sleep(nanoseconds: 500_000_000)
            if Task.isCancelled { return }

            isReverseGeocoding = true
            defer { isReverseGeocoding = false }

            let location = CLLocation(latitude: target.latitude, longitude: target.longitude)
            guard let placemark = try? await geocoder.reverseGeocodeLocation(location).first else {
                return
            }
            if Task.isCancelled { return }
            let resolved = Self.formattedAddress(from: placemark)
            if !resolved.isEmpty {
                address = resolved
            }
        }
    }

    /// Builds a single-line address from a placemark, skipping the fields
    /// CLPlacemark leaves nil.
    private static func formattedAddress(from placemark: CLPlacemark) -> String {
        var parts: [String] = []
        if let number = placemark.subThoroughfare, let street = placemark.thoroughfare {
            parts.append("\(number) \(street)")
        } else if let street = placemark.thoroughfare {
            parts.append(street)
        }
        if let city = placemark.locality { parts.append(city) }
        if let postal = placemark.postalCode { parts.append(postal) }
        if let country = placemark.country { parts.append(country) }
        return parts.joined(separator: ", ")
    }

    // MARK: Saving

    private func save() async {
        isSaving = true
        saveError = nil
        defer { isSaving = false }

        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedAddress = address.trimmingCharacters(in: .whitespacesAndNewlines)
        // Only send a position when it actually moved; lat and lon always
        // travel together or the server returns 422.
        let moved = offsetFromOriginal > 1

        do {
            let updated = try await api.updatePlace(
                id: place.id,
                name: trimmedName,
                address: trimmedAddress,
                latitude: moved ? coordinate.latitude : nil,
                longitude: moved ? coordinate.longitude : nil,
                absorbNearby: absorbNearby
            )
            onSaved(updated)
            dismiss()
        } catch {
            saveError = error.localizedDescription
        }
    }

    private func clearCustom() async {
        isSaving = true
        saveError = nil
        defer { isSaving = false }

        do {
            let updated = try await api.clearCustomPlace(id: place.id)
            onSaved(updated)
            dismiss()
        } catch {
            saveError = error.localizedDescription
        }
    }
}

#Preview("With Places") {
    FrequentPlacesView()
        .environmentObject(APIService.shared)
}

#Preview("Correction Sheet") {
    PlaceCorrectionView(place: TestData.samplePlaces[0]) { _ in }
        .environmentObject(APIService.shared)
}

#Preview("Empty") {
    FrequentPlacesView()
        .environmentObject(APIService.shared)
}
