import Foundation
import NetWatchCore

/// User settings, stored as one JSON value. New fields must decode when missing.
nonisolated struct Preferences: Codable, Equatable, Sendable {
    var mode = FirewallPolicy.Mode.monitor
    var isPaused = false
    var defaultAction = FirewallPolicy.DefaultAction.ask
    var allowsAppleSoftware = true
    var retentionDays = 7
    var looksUpHostNames = false
    var usesOnlineMap = true
    var mapStyleLight = Self.defaultLightStyle
    var mapStyleDark = Self.defaultDarkStyle
    var showsOrigin = true
    /// ISO country code for the "This Mac" marker; nil uses the region set in System Settings.
    var originCountry: String?
    /// GeoLite2 City or DB-IP City file chosen by the user.
    var cityDatabase: URL?
    var hasCompletedSetup = false

    static let defaultLightStyle = "https://tiles.openfreemap.org/styles/positron"
    static let defaultDarkStyle = "https://tiles.openfreemap.org/styles/dark"
    private static let key = "preferences"

    init() {}

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            (try? values.decodeIfPresent(T.self, forKey: key)) ?? fallback
        }
        let defaults = Preferences()
        mode = read(.mode, defaults.mode)
        isPaused = read(.isPaused, defaults.isPaused)
        defaultAction = read(.defaultAction, defaults.defaultAction)
        allowsAppleSoftware = read(.allowsAppleSoftware, defaults.allowsAppleSoftware)
        retentionDays = read(.retentionDays, defaults.retentionDays)
        looksUpHostNames = read(.looksUpHostNames, defaults.looksUpHostNames)
        usesOnlineMap = read(.usesOnlineMap, defaults.usesOnlineMap)
        mapStyleLight = read(.mapStyleLight, defaults.mapStyleLight)
        mapStyleDark = read(.mapStyleDark, defaults.mapStyleDark)
        showsOrigin = read(.showsOrigin, defaults.showsOrigin)
        originCountry = read(.originCountry, defaults.originCountry)
        cityDatabase = read(.cityDatabase, defaults.cityDatabase)
        hasCompletedSetup = read(.hasCompletedSetup, defaults.hasCompletedSetup)
    }

    static func load() -> Preferences {
        guard let data = UserDefaults.standard.data(forKey: key) else { return Preferences() }
        return (try? JSONDecoder().decode(Preferences.self, from: data)) ?? Preferences()
    }

    func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: Self.key)
    }

    func policy(rules: [Rule]) -> FirewallPolicy {
        FirewallPolicy(mode: mode, isPaused: isPaused, defaultAction: defaultAction,
                       allowsAppleSoftware: allowsAppleSoftware, rules: rules)
    }
}
