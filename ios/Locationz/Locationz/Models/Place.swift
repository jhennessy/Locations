import Foundation

struct PlaceInfo: Codable, Identifiable {
    let id: Int
    let latitude: Double
    let longitude: Double
    let name: String?
    let address: String?
    let visitCount: Int
    let totalDurationSeconds: Int
    /// True when the user has corrected this place by hand. The server then
    /// treats it as ground truth: it snaps over a wider radius, never drifts
    /// with the centroid, and absorbs nearby auto-detected places.
    let isManual: Bool

    enum CodingKeys: String, CodingKey {
        case id, latitude, longitude, name, address
        case visitCount = "visit_count"
        case totalDurationSeconds = "total_duration_seconds"
        case isManual = "is_manual"
    }

    init(
        id: Int,
        latitude: Double,
        longitude: Double,
        name: String?,
        address: String?,
        visitCount: Int,
        totalDurationSeconds: Int,
        isManual: Bool = false
    ) {
        self.id = id
        self.latitude = latitude
        self.longitude = longitude
        self.name = name
        self.address = address
        self.visitCount = visitCount
        self.totalDurationSeconds = totalDurationSeconds
        self.isManual = isManual
    }

    /// `is_manual` is decoded leniently so responses from an older server (or
    /// fixtures predating the field) still decode rather than throwing.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(Int.self, forKey: .id)
        latitude = try container.decode(Double.self, forKey: .latitude)
        longitude = try container.decode(Double.self, forKey: .longitude)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        address = try container.decodeIfPresent(String.self, forKey: .address)
        visitCount = try container.decode(Int.self, forKey: .visitCount)
        totalDurationSeconds = try container.decode(Int.self, forKey: .totalDurationSeconds)
        isManual = try container.decodeIfPresent(Bool.self, forKey: .isManual) ?? false
    }

    var displayName: String {
        name ?? address ?? String(format: "%.5f, %.5f", latitude, longitude)
    }

    /// Short leading line for list rows. Server data currently has no place
    /// names, so this is almost always the shortened address.
    var displayTitle: String {
        if let name, !name.isEmpty { return name }
        guard let address, !address.isEmpty else {
            return String(format: "%.5f, %.5f", latitude, longitude)
        }
        return AddressFormatter.primary(address)
    }

    /// Locality context beneath `displayTitle`. When the place has a real name
    /// the whole shortened address becomes the subtitle instead.
    var displaySubtitle: String {
        guard let address, !address.isEmpty else { return "" }
        if let name, !name.isEmpty {
            let primary = AddressFormatter.primary(address)
            let secondary = AddressFormatter.secondary(address)
            return secondary.isEmpty ? primary : "\(primary), \(secondary)"
        }
        return AddressFormatter.secondary(address)
    }

    var formattedTotalTime: String {
        DurationFormatter.compact(totalDurationSeconds)
    }

    var formattedAvgTime: String {
        guard visitCount > 0 else { return "-" }
        return DurationFormatter.compact(totalDurationSeconds / visitCount)
    }

    var accessibleTotalTime: String {
        DurationFormatter.accessible(totalDurationSeconds)
    }

    var accessibleAvgTime: String {
        guard visitCount > 0 else { return "unknown" }
        return DurationFormatter.accessible(totalDurationSeconds / visitCount)
    }
}
