import CoreLocation
import Foundation

/// Turns pasted text into a coordinate. Swift port of the desktop app's `locsim/geo.py`, so both
/// accept the same formats:
///
/// * decimal pairs: `47.4979, 19.0402` / `47.4979 19.0402` / `47,4979; 19,0402`
/// * hemisphere letters: `47.4979 N 19.0402 E` / `N47.4979, E19.0402`
/// * degrees-minutes-seconds: `47°29'52.4"N 19°02'24.7"E` (also ′ ″ and decimal minutes)
/// * map links: Google Maps `…/@47.49,19.04,15z` or `?q=47.49,19.04`, Apple Maps `?ll=…`,
///   OpenStreetMap `#map=15/47.49/19.04` or `?mlat=…&mlon=…`, and `geo:47.49,19.04`
enum CoordinateParser {
    enum ParseError: LocalizedError, Equatable {
        case empty
        case unreadable
        case linkWithoutCoordinates
        case outOfRange(String)

        var errorDescription: String? {
            switch self {
            case .empty:
                return "Enter a place or coordinates, e.g. 47.4979, 19.0402"
            case .unreadable:
                return "Couldn't read coordinates. Try 47.4979, 19.0402 or 47°29'52\"N 19°02'24\"E."
            case .linkWithoutCoordinates:
                return "This link has no coordinates. Copy a link that shows a pin or “@lat,lon”."
            case .outOfRange(let message):
                return message
            }
        }
    }

    private static let dec = #"[-+]?\d+(?:\.\d+)?"#
    private static let commaDec = #"[-+]?\d+(?:,\d+)?"#

    static func parse(_ text: String) -> Result<CLLocationCoordinate2D, ParseError> {
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty { return .failure(.empty) }
        let decoded = raw.removingPercentEncoding ?? raw

        if let g = groups(#"[?&]mlat=("# + dec + #").*?[?&]mlon=("# + dec + ")", in: decoded, caseInsensitive: true) {
            return validate(g[0], g[1])
        }
        let linkPatterns = [
            #"@("# + dec + #"),\s*("# + dec + ")",
            #"[?&#](?:q|ll|sll|query|daddr|saddr|center|destination|cp|mlat)=("# + dec + #")(?:,|~|\s|%2C)+\s*("# + dec + ")",
            #"^\s*geo:("# + dec + "),(" + dec + ")",
            #"#map=\d+/("# + dec + ")/(" + dec + ")",
        ]
        for pattern in linkPatterns {
            if let g = groups(pattern, in: decoded, caseInsensitive: true) {
                return validate(g[0], g[1])
            }
        }
        if groups(#"^[a-z]+://"#, in: decoded, caseInsensitive: true) != nil {
            return .failure(.linkWithoutCoordinates)
        }
        if let g = groups(#"^\s*("# + dec + #")\s*(?:[,;]\s*|\s+)("# + dec + #")\s*$"#, in: decoded) {
            return validate(g[0], g[1])
        }
        if let g = groups(#"^\s*("# + commaDec + #")\s*(?:;\s*|\s+)("# + commaDec + #")\s*$"#, in: decoded) {
            return validate(g[0], g[1])
        }
        if let parsed = parseComponents(decoded) {
            return parsed
        }
        return .failure(.unreadable)
    }

    static func validate(latitude: Double, longitude: Double) -> Result<CLLocationCoordinate2D, ParseError> {
        guard latitude.isFinite, longitude.isFinite else { return .failure(.unreadable) }
        guard (-90...90).contains(latitude) else {
            let swapped = (-90...90).contains(longitude) && (-180...180).contains(latitude)
            return .failure(.outOfRange(
                "Latitude \(format(latitude)) is out of range (−90…90)." + (swapped ? " Did you swap latitude and longitude?" : "")
            ))
        }
        guard (-180...180).contains(longitude) else {
            return .failure(.outOfRange("Longitude \(format(longitude)) is out of range (−180…180)."))
        }
        return .success(CLLocationCoordinate2D(latitude: latitude + 0.0, longitude: longitude + 0.0))
    }

    /// `47.497900, 19.040200`
    static func decimalText(_ c: CLLocationCoordinate2D) -> String {
        String(format: "%.6f, %.6f", c.latitude, c.longitude)
    }

    /// `47°29'52.4"N 19°02'24.7"E`
    static func dmsText(_ c: CLLocationCoordinate2D) -> String {
        "\(dms(c.latitude, isLatitude: true)) \(dms(c.longitude, isLatitude: false))"
    }

    // MARK: - Private

    private static func validate(_ a: String, _ b: String) -> Result<CLLocationCoordinate2D, ParseError> {
        guard let lat = number(a), let lon = number(b) else { return .failure(.unreadable) }
        return validate(latitude: lat, longitude: lon)
    }

    private static func number(_ text: String) -> Double? {
        Double(text.replacingOccurrences(of: ",", with: "."))
    }

    private static func format(_ value: Double) -> String {
        String(format: "%g", value)
    }

    /// Capture groups of the first match (empty string for a group that did not take part).
    private static func groups(_ pattern: String, in text: String, caseInsensitive: Bool = false) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: caseInsensitive ? [.caseInsensitive] : []),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else {
            return nil
        }
        return (1..<match.numberOfRanges).map { index in
            let range = match.range(at: index)
            guard range.location != NSNotFound, let swiftRange = Range(range, in: text) else { return "" }
            return String(text[swiftRange])
        }
    }

    // Degrees with optional minutes/seconds; hemisphere letter before ("N 47°29'") or after ("47°29'N").
    private static let dmsBody = #"(?<deg>[-+]?\d+(?:[.,]\d+)?)\s*(?:°|deg|d(?![a-z]))?\s*(?:(?<min>\d+(?:[.,]\d+)?)\s*'(?!')\s*)?(?:(?<sec>\d+(?:[.,]\d+)?)\s*(?:"|'')\s*)?"#
    private static let prefixed = #"(?<h>[NSEWnsew])\s*"# + dmsBody
    private static let suffixed = dmsBody + #"(?<h>[NSEWnsew](?![a-z]))?"#

    private static func parseComponents(_ text: String) -> Result<CLLocationCoordinate2D, ParseError>? {
        var normalised = text
        for (from, to) in [("′", "'"), ("’", "'"), ("‘", "'"), ("″", "\""), ("”", "\""), ("“", "\""), ("º", "°"), ("˚", "°")] {
            normalised = normalised.replacingOccurrences(of: from, with: to)
        }
        normalised = normalised.trimmingCharacters(in: .whitespaces)
        let startsWithHemisphere = groups(#"^[NSEWnsew](?![a-z])"#, in: normalised) != nil
        guard let regex = try? NSRegularExpression(pattern: startsWithHemisphere ? prefixed : suffixed) else { return nil }

        var parts: [(value: Double, hemisphere: String)] = []
        let fullRange = NSRange(normalised.startIndex..., in: normalised)
        for match in regex.matches(in: normalised, range: fullRange) {
            func named(_ name: String) -> String? {
                let range = match.range(withName: name)
                guard range.location != NSNotFound, let swiftRange = Range(range, in: normalised) else { return nil }
                return String(normalised[swiftRange])
            }
            guard let degText = named("deg"), var value = number(degText) else { continue }
            var sign = value < 0 ? -1.0 : 1.0
            value = abs(value)
            if let minutes = named("min").flatMap(number) { value += minutes / 60 }
            if let seconds = named("sec").flatMap(number) { value += seconds / 3600 }
            let hemisphere = (named("h") ?? "").uppercased()
            if hemisphere == "S" || hemisphere == "W" { sign = -1 }
            parts.append((sign * value, hemisphere))
        }
        guard parts.count == 2 else { return nil }
        var (a, b) = (parts[0], parts[1])
        if a.hemisphere == "E" || a.hemisphere == "W" || b.hemisphere == "N" || b.hemisphere == "S" {
            swap(&a, &b)
        }
        return validate(latitude: a.value, longitude: b.value)
    }

    private static func dms(_ value: Double, isLatitude: Bool) -> String {
        let hemisphere = isLatitude ? (value >= 0 ? "N" : "S") : (value >= 0 ? "E" : "W")
        var rest = abs(value)
        var degrees = Int(rest)
        rest = (rest - Double(degrees)) * 60
        var minutes = Int(rest)
        var seconds = ((rest - Double(minutes)) * 60 * 10).rounded() / 10
        if seconds >= 60 { seconds = 0; minutes += 1 }
        if minutes >= 60 { minutes = 0; degrees += 1 }
        return String(format: "%ld°%02ld'%04.1f\"%@", degrees, minutes, seconds, hemisphere)
    }
}
