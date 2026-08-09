import Foundation

struct PlaceInfo: Codable, Identifiable {
    let id: Int
    let latitude: Double
    let longitude: Double
    let name: String?
    let address: String?
    let visitCount: Int
    let totalDurationSeconds: Int

    enum CodingKeys: String, CodingKey {
        case id, latitude, longitude, name, address
        case visitCount = "visit_count"
        case totalDurationSeconds = "total_duration_seconds"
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
