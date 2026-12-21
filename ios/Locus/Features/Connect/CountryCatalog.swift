import CoreLocation
import Foundation

/// One selectable city of the country picker (decoded from Countries.json).
struct CatalogCity: Codable, Hashable, Identifiable {
    let name: String
    let latitude: Double
    let longitude: Double

    var id: String { name }

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

/// One country row. The first city is where a plain tap on the country connects to.
struct CatalogCountry: Codable, Hashable, Identifiable {
    let code: String
    let name: String
    let region: String
    let cities: [CatalogCity]

    var id: String { code }

    /// Flag emoji built from the ISO 3166-1 code (regional indicator symbols).
    var flag: String {
        var scalars = String.UnicodeScalarView()
        for letter in code.uppercased().unicodeScalars {
            if let indicator = UnicodeScalar(127_397 + letter.value) {
                scalars.append(indicator)
            }
        }
        return String(scalars)
    }

    /// The catalog loader drops countries without cities, so this is always safe.
    var defaultCity: CatalogCity { cities[0] }

    func matches(_ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty { return true }
        if name.localizedStandardContains(q) || code.caseInsensitiveCompare(q) == .orderedSame { return true }
        return cities.contains { $0.name.localizedStandardContains(q) }
    }

    /// Cities to list under the country while searching (all of them when the country itself matched).
    func cities(matching query: String) -> [CatalogCity] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty || name.localizedStandardContains(q) { return cities }
        return cities.filter { $0.name.localizedStandardContains(q) }
    }
}

enum CountryCatalog {
    static let regions = ["Europe", "Americas", "Asia Pacific", "Africa & Middle East"]

    /// All countries, alphabetical (the JSON is generated sorted by ios/tools/build_countries.py).
    static let all: [CatalogCountry] = load()

    static func country(code: String?) -> CatalogCountry? {
        guard let code else { return nil }
        return all.first { $0.code == code }
    }

    private static func load() -> [CatalogCountry] {
        guard let url = Bundle.main.url(forResource: "Countries", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([CatalogCountry].self, from: data) else {
            return []
        }
        return decoded.filter { !$0.cities.isEmpty }
    }
}
