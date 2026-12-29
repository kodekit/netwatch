import Foundation
import Testing
@testable import NetWatchCore

private func ip(_ text: String) throws -> IPAddress {
    try #require(IPAddress(text))
}

@Suite struct AddressTests {
    @Test func parsesAndNormalises() {
        #expect(IPAddress("fe80::1%en0")?.description == "fe80::1")
        #expect(IPAddress("::ffff:1.2.3.4") == IPAddress("1.2.3.4"))
        #expect(IPAddress("1.2.3") == nil)
        #expect(IPAddress("") == nil)
    }

    @Test(arguments: ["10.1.2.3", "172.31.0.1", "192.168.1.1", "127.0.0.1", "169.254.1.1", "100.64.0.1", "224.0.0.251",
                      "255.255.255.255", "::1", "fe80::1", "fd00::1", "ff02::fb", "::ffff:192.168.0.1"])
    func privateAddresses(text: String) throws {
        #expect(try ip(text).isPublic == false)
    }

    @Test(arguments: ["8.8.8.8", "172.32.0.1", "100.128.0.1", "2606:4700:4700::1111"])
    func publicAddresses(text: String) throws {
        #expect(try ip(text).isPublic)
    }

    @Test func rangesMatchOnPartialBytes() throws {
        let range = try #require(CIDR("172.16.0.0/12"))
        #expect(try range.contains(ip("172.31.255.255")))
        #expect(try !range.contains(ip("172.32.0.0")))
        #expect(try !range.contains(ip("::1")))
        let everything = try #require(CIDR("0.0.0.0/0"))
        #expect(try everything.contains(ip("8.8.8.8")))
    }
}

@Suite struct GeoTests {
    private static let folder = URL(filePath: #filePath).deletingLastPathComponent()
        .appending(path: "../../Resources/Geo").standardizedFileURL
    private let locator: GeoLocator

    init() throws {
        locator = try GeoLocator(database: Self.folder.appending(path: "country.mmdb"),
                                 countryPoints: Self.folder.appending(path: "countries.json"))
    }

    @Test(arguments: [("193.252.117.1", "FR"), ("150.65.7.130", "JP"), ("200.160.2.3", "BR"), ("2a02:26f0::1", "NL"), ("2606:4700:4700::1111", "US")])
    func findsCountry(address: String, code: String) throws {
        let place = try #require(try locator.place(for: ip(address)))
        #expect(place.countryCode == code)
        #expect(place.precision == .country && place.city == nil)
    }

    @Test func neverPlacesPrivateAddresses() throws {
        #expect(try locator.place(for: ip("192.168.1.10")) == nil)
    }

    @Test func damagedDatabaseIsAnErrorNotACrash() throws {
        let whole = try Data(contentsOf: Self.folder.appending(path: "country.mmdb"))
        #expect(throws: MMDBReader.ReadError.self) { try MMDBReader(data: Data("nothing".utf8)) }
        #expect(throws: MMDBReader.ReadError.self) { try MMDBReader(data: whole.suffix(100_000)) }
    }
}
