import Foundation

/// User settings, kept by the agent as one JSON value. New fields must decode when missing.
public struct Preferences: Codable, Equatable, Sendable {
    /// Raised when saved settings have to change. Settings without a number are version 1.
    private var version = 3
    public var mode = FirewallPolicy.Mode.monitor
    public var isPaused = false
    public var defaultAction = FirewallPolicy.DefaultAction.ask
    public var allowsAppleSoftware = true
    public var retentionDays = 7
    public var looksUpHostNames = false
    public var usesOnlineMap = true
    public var mapStyleLight = Self.defaultLightStyle
    public var mapStyleDark = Self.defaultDarkStyle
    public var showsOrigin = true
    /// ISO country code for the "This Mac" marker; nil uses the region set in System Settings.
    public var originCountry: String?
    /// GeoLite2 City or DB-IP City file chosen by the user.
    public var cityDatabase: URL?
    public var hasCompletedSetup = false

    public static let defaultLightStyle = "https://tiles.openfreemap.org/styles/positron"
    public static let defaultDarkStyle = "https://tiles.openfreemap.org/styles/dark"
    private static let key = "preferences"
    /// The settings file of the app, which the agent reads and writes for it.
    private static var defaults: UserDefaults { UserDefaults(suiteName: Identifiers.app) ?? .standard }

    public init() {}

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            (try? values.decodeIfPresent(T.self, forKey: key)) ?? fallback
        }
        let defaults = Preferences()
        mode = read(.mode, defaults.mode)
        isPaused = read(.isPaused, defaults.isPaused)
        defaultAction = read(.defaultAction, defaults.defaultAction)
        // Version 2 saved "allow" for everyone, chosen or not. Later versions save it only when chosen.
        if read(.version, 1) < 3 && defaultAction == .allow { defaultAction = .ask }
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

    public static func load() -> Preferences {
        guard let data = defaults.data(forKey: key) else { return Preferences() }
        return (try? JSONDecoder().decode(Preferences.self, from: data)) ?? Preferences()
    }

    public func save() {
        Self.defaults.set(try? JSONEncoder().encode(self), forKey: Self.key)
    }

    public func policy(rules: [Rule]) -> FirewallPolicy {
        FirewallPolicy(mode: mode, isPaused: isPaused, defaultAction: defaultAction,
                       allowsAppleSoftware: allowsAppleSoftware, rules: rules)
    }
}
