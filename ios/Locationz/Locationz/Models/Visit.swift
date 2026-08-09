import Foundation

/// Helpers for turning verbose reverse-geocoded addresses into something that
/// fits on a phone screen.
///
/// The server stores raw Nominatim display names, which average ~106 characters
/// and end in a long administrative tail, e.g.
/// "40g, Anemonenstrasse, Albisrieden, Kreis 9, Zürich, Bezirk Zürich, Zürich,
/// 8047, Schweiz/Suisse/Svizzera/Svizra". Rendering that verbatim in a list row
/// makes every row look identical, so we split it into a short leading title and
/// a locality subtitle and drop the postcode/country tail entirely.
enum AddressFormatter {
    /// Splits an address into trimmed, non-empty comma components.
    static func components(_ address: String) -> [String] {
        address
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// The most specific part of the address — typically "house number, street".
    /// A bare house number on its own is meaningless, so it is merged with the
    /// following component.
    static func primary(_ address: String) -> String {
        let parts = components(address)
        guard let first = parts.first else { return address }

        // A leading component that is mostly digits is a house number; pair it
        // with the street name that follows it.
        if isHouseNumber(first), parts.count > 1 {
            return "\(first) \(parts[1])"
        }
        return first
    }

    /// Locality context for the address — the town/district, without postcode or
    /// country. Empty when the address has no usable context.
    static func secondary(_ address: String) -> String {
        var parts = components(address)
        guard !parts.isEmpty else { return "" }

        // Drop whatever `primary` already consumed.
        let consumed = (isHouseNumber(parts[0]) && parts.count > 1) ? 2 : 1
        parts.removeFirst(min(consumed, parts.count))

        // Trailing postcode and country add nothing on a phone screen.
        while let last = parts.last, isPostcode(last) || isCountry(last) {
            parts.removeLast()
        }

        // Nominatim repeats city names across admin levels ("Zürich, Bezirk
        // Zürich, Zürich"); collapse to distinct values, keeping first order.
        var seen = Set<String>()
        let distinct = parts.filter { seen.insert($0).inserted }

        // Two components is enough context; more just wraps.
        return distinct.prefix(2).joined(separator: ", ")
    }

    private static func isHouseNumber(_ part: String) -> Bool {
        guard let first = part.first, first.isNumber else { return false }
        // "40g" and "742" are house numbers; "18th St" is a street.
        return part.count <= 6 && !part.contains(" ")
    }

    private static func isPostcode(_ part: String) -> Bool {
        !part.isEmpty && part.allSatisfy { $0.isNumber || $0 == "-" || $0 == " " }
    }

    private static func isCountry(_ part: String) -> Bool {
        // Multilingual country names arrive slash-separated
        // ("Schweiz/Suisse/Svizzera/Svizra").
        part.contains("/")
    }
}

/// Shared duration formatting. Server-side crediting of overnight and silent
/// periods means multi-hour and multi-day durations are now common, so the
/// day/hour tiers matter as much as the minute tier.
enum DurationFormatter {
    /// Compact form for badges, e.g. "12m", "3h 5m", "2d 4h".
    static func compact(_ seconds: Int) -> String {
        let totalMinutes = max(0, seconds) / 60
        if totalMinutes < 60 { return "\(totalMinutes)m" }

        let totalHours = totalMinutes / 60
        let minutes = totalMinutes % 60
        if totalHours < 24 {
            // Past a few hours the trailing minutes are noise and only make the
            // badge wider.
            return minutes == 0 ? "\(totalHours)h" : "\(totalHours)h \(minutes)m"
        }

        let days = totalHours / 24
        let hours = totalHours % 24
        return hours == 0 ? "\(days)d" : "\(days)d \(hours)h"
    }

    /// Spelled-out form for VoiceOver, e.g. "2 days 4 hours".
    static func accessible(_ seconds: Int) -> String {
        let totalMinutes = max(0, seconds) / 60
        if totalMinutes < 60 {
            return "\(totalMinutes) minute\(totalMinutes == 1 ? "" : "s")"
        }

        let totalHours = totalMinutes / 60
        let minutes = totalMinutes % 60
        if totalHours < 24 {
            let hourPart = "\(totalHours) hour\(totalHours == 1 ? "" : "s")"
            guard minutes > 0 else { return hourPart }
            return "\(hourPart) \(minutes) minute\(minutes == 1 ? "" : "s")"
        }

        let days = totalHours / 24
        let hours = totalHours % 24
        let dayPart = "\(days) day\(days == 1 ? "" : "s")"
        guard hours > 0 else { return dayPart }
        return "\(dayPart) \(hours) hour\(hours == 1 ? "" : "s")"
    }
}

/// Shared date formatting for visit timestamps.
///
/// Recent visits are far easier to place relative to now ("3 days ago") than as
/// an absolute date, but that stops being true once enough time has passed —
/// "43 weeks ago" is worse than the date itself. So anything within the last
/// month reads relative, and anything older reads as a calendar date.
enum VisitDateFormatter {
    /// Visits at or under this age are shown relative to now.
    static let relativeCutoff: TimeInterval = 30 * 24 * 3600

    private static let relative: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .full
        return f
    }()

    private static let absolute: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("EEE d MMM yyyy")
        return f
    }()

    /// True when `date` is recent enough to be worth showing relatively.
    static func isRecent(_ date: Date, now: Date = Date()) -> Bool {
        let age = now.timeIntervalSince(date)
        // Future timestamps (clock skew between phone and server) are recent.
        return age < relativeCutoff
    }

    /// "3 days ago" / "yesterday" for the last month, otherwise "Mon 4 Mar 2024".
    ///
    /// Calendar-relative phrasing ("yesterday") is preferred where it applies,
    /// since `RelativeDateTimeFormatter` alone would say "1 day ago".
    static func display(_ date: Date, now: Date = Date()) -> String {
        guard isRecent(date, now: now) else {
            return absolute.string(from: date)
        }
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        if calendar.isDateInTomorrow(date) { return "Tomorrow" }
        return relative.localizedString(for: date, relativeTo: now)
    }
}

struct VisitInfo: Codable, Identifiable {
    let id: Int
    let deviceId: Int
    let placeId: Int
    let latitude: Double
    let longitude: Double
    let arrival: String
    let departure: String
    let durationSeconds: Int
    let address: String?

    enum CodingKeys: String, CodingKey {
        case id, latitude, longitude, arrival, departure, address
        case deviceId = "device_id"
        case placeId = "place_id"
        case durationSeconds = "duration_seconds"
    }

    var formattedDuration: String {
        DurationFormatter.compact(durationSeconds)
    }

    /// Spelled-out duration for VoiceOver, where "2d 4h" reads poorly.
    var accessibleDuration: String {
        DurationFormatter.accessible(durationSeconds)
    }

    /// True once a visit spans a long enough period to be worth calling out
    /// visually — overnight stays and longer.
    var isLongStay: Bool { durationSeconds >= 6 * 3600 }

    private static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static func parseDate(_ str: String) -> Date? {
        // Try with fractional seconds first, then without, then with Z appended
        if let d = isoFormatter.date(from: str) { return d }
        let basic = ISO8601DateFormatter()
        basic.formatOptions = [.withInternetDateTime]
        if let d = basic.date(from: str) { return d }
        // Server sends naive UTC without Z suffix
        if let d = basic.date(from: str + "Z") { return d }
        return nil
    }

    var arrivalDate: Date? { Self.parseDate(arrival) }
    var departureDate: Date? { Self.parseDate(departure) }

    /// Arrival shown relative to now when recent, as a date when older.
    /// Empty when the server timestamp could not be parsed.
    var displayDate: String {
        guard let arrivalDate else { return "" }
        return VisitDateFormatter.display(arrivalDate)
    }

    /// Whether `displayDate` is currently phrased relatively. Views use this to
    /// decide if the absolute date still needs to be shown alongside it.
    var hasRelativeDate: Bool {
        guard let arrivalDate else { return false }
        return VisitDateFormatter.isRecent(arrivalDate)
    }

    var displayLocation: String {
        address ?? String(format: "%.5f, %.5f", latitude, longitude)
    }

    /// Short leading line for list rows — street and house number, or
    /// coordinates when the server has no address.
    var displayTitle: String {
        guard let address, !address.isEmpty else {
            return String(format: "%.5f, %.5f", latitude, longitude)
        }
        return AddressFormatter.primary(address)
    }

    /// Locality context beneath `displayTitle`. Empty when there is nothing
    /// useful to add.
    var displaySubtitle: String {
        guard let address, !address.isEmpty else { return "" }
        return AddressFormatter.secondary(address)
    }
}
