import Foundation

/// An approximate location for a public address.
public struct Place: Hashable, Sendable {
    public enum Precision: Sendable { case country, city }

    public var countryCode: String
    public var city: String?
    public var latitude: Double
    public var longitude: Double
    public var precision: Precision

    /// Endpoints that share an id are drawn as one marker.
    public var id: String { city.map { "\(countryCode)/\($0)" } ?? countryCode }

    public var countryName: String { Self.countryName(countryCode) }

    public var label: String { city.map { "\($0), \(countryName)" } ?? countryName }

    public static func countryName(_ code: String) -> String {
        Locale.current.localizedString(forRegionCode: code) ?? code
    }
}

/// Resolves addresses to places entirely on this Mac.
///
/// The bundled database knows countries only, so endpoints are placed at the country's label point
/// and never presented as a city. A GeoLite2 City or DB-IP City file can be supplied for more detail.
public final class GeoLocator: @unchecked Sendable {
    private let database: MMDBReader
    private let countryPoints: [String: [Double]]
    private let lock = NSLock()
    private var cache: [IPAddress: Place?] = [:]
    private let cacheLimit = 4_096

    public init(database: URL, countryPoints: URL) throws {
        self.database = try MMDBReader(url: database)
        self.countryPoints = try JSONDecoder().decode([String: [Double]].self, from: Data(contentsOf: countryPoints))
    }

    /// The user's city database if there is one that works, otherwise the country database of the app.
    public static func bundled(in resources: URL?, cityDatabase: URL?) -> GeoLocator? {
        guard let folder = resources?.appending(path: "Geo") else { return nil }
        let countries = folder.appending(path: "countries.json")
        if let cityDatabase, let locator = try? GeoLocator(database: cityDatabase, countryPoints: countries) { return locator }
        return try? GeoLocator(database: folder.appending(path: "country.mmdb"), countryPoints: countries)
    }

    /// Nil for private addresses and for public ones the database does not cover.
    public func place(for address: IPAddress) -> Place? {
        if let hit = lock.withLock({ cache[address] }) { return hit }
        let place = address.isPublic ? resolve(address) : nil
        lock.withLock {
            if cache.count >= cacheLimit { cache.removeAll(keepingCapacity: true) }
            cache[address] = .some(place)
        }
        return place
    }

    public func place(forCountry code: String) -> Place? {
        guard let point = countryPoints[code], point.count == 2 else { return nil }
        return Place(countryCode: code, city: nil, latitude: point[1], longitude: point[0], precision: .country)
    }

    public var countryCodes: [String] { countryPoints.keys.sorted() }

    private func resolve(_ address: IPAddress) -> Place? {
        guard let record = try? database.lookup(address) else { return nil }
        // Flat `country_code` (ip-location-db) or nested `country.iso_code` (MaxMind, DB-IP).
        guard let code = record["country_code"]?.string ?? record["country"]?["iso_code"]?.string else { return nil }
        if let city = record["city"]?["names"]?["en"]?.string,
           let latitude = record["location"]?["latitude"]?.double,
           let longitude = record["location"]?["longitude"]?.double {
            return Place(countryCode: code, city: city, latitude: latitude, longitude: longitude, precision: .city)
        }
        return place(forCountry: code)
    }
}
