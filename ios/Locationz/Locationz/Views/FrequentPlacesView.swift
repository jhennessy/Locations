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
                                    Text("\(place.visitCount)")
                                        .font(.caption.bold())
                                        .monospacedDigit()
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 7)
                                        .frame(minWidth: 30, minHeight: 30)
                                        .background(
                                            expandedPlaceId == place.id ? Color.blue : Color.orange,
                                            in: Capsule()
                                        )
                                        .overlay(Capsule().strokeBorder(.white, lineWidth: 1.5))
                                        .shadow(color: .black.opacity(0.2), radius: 2, y: 1)
                                        .accessibilityLabel(
                                            "\(place.displayTitle), \(place.visitCount) visits"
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
        }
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
                    Text(place.displayTitle)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)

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
                if let arrival = visit.arrivalDate {
                    Text(arrival, format: .dateTime.weekday(.abbreviated).month(.abbreviated).day())
                        .font(.caption.weight(.semibold))
                }
                HStack(spacing: 4) {
                    if let arrival = visit.arrivalDate {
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

#Preview("With Places") {
    FrequentPlacesView()
        .environmentObject(APIService.shared)
}

#Preview("Empty") {
    FrequentPlacesView()
        .environmentObject(APIService.shared)
}
