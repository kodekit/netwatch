import Foundation
import Security

/// Works out which app a process belongs to from its code signature.
///
/// A helper inside an app bundle is attributed to that app only when both carry the same signer,
/// so an unrelated program cannot gain an app's rules by being placed in its folder.
public final class AppResolver: @unchecked Sendable {
    private struct CacheKey: Hashable { var pid: Int32; var path: String }
    private struct Signature { var identifier: String; var team: String?; var isApple: Bool }

    private let lock = NSLock()
    private var cache: [CacheKey: AppIdentity] = [:]
    /// Latest identity per process name, for processes that exit before their path can be read.
    private var latestByName: [String: AppIdentity] = [:]
    private let cacheLimit = 1_024

    public init() {}

    /// Identity for a process seen by the monitor. Based on the file on disk, which is enough for display.
    public func identity(pid: Int32, fallbackName: String) -> AppIdentity {
        guard let path = Self.executablePath(pid: pid) else {
            return lock.withLock { latestByName[fallbackName] }
                ?? AppIdentity(key: "name:\(fallbackName)", name: fallbackName, path: "")
        }
        let identity = cached(CacheKey(pid: pid, path: path)) {
            Self.identity(path: path, signature: Self.signature(path: path))
        }
        lock.withLock { latestByName[fallbackName] = identity }
        return identity
    }

    /// Identity for a process the firewall decides about. The running process itself is validated, so its key can be trusted.
    public func validatedIdentity(pid: Int32) -> AppIdentity {
        guard pid > 0 else { return .unknown }
        guard let path = Self.executablePath(pid: pid) else { return Self.unverified(pid: pid) }
        // Process ids are reused, so the start time is part of the key.
        var info = proc_bsdinfo()
        proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size))
        return cached(CacheKey(pid: pid, path: "\(info.pbi_start_tvsec).\(info.pbi_start_tvusec):\(path)")) {
            Self.identity(path: path, signature: Self.signature(pid: pid))
        }
    }

    private func cached(_ key: CacheKey, make: () -> AppIdentity) -> AppIdentity {
        if let hit = lock.withLock({ cache[key] }) { return hit }
        let identity = make()
        lock.withLock {
            if cache.count >= cacheLimit { cache.removeAll(keepingCapacity: true); latestByName.removeAll() }
            cache[key] = identity
        }
        return identity
    }

    // MARK: - Identity

    private static func identity(path: String, signature: Signature?) -> AppIdentity {
        let executable = URL(filePath: path)
        guard let signature else {
            let bundle = outermostBundle(containing: path)
            return AppIdentity(key: "path:\(path)", name: displayName(bundle: bundle, executable: executable),
                               path: bundle ?? path, bundleID: bundle.flatMap(bundleID))
        }
        if let bundle = outermostBundle(containing: path), let owner = Self.signature(path: bundle),
           owner.isApple == signature.isApple, owner.team == signature.team {
            return AppIdentity(key: key(for: owner), name: displayName(bundle: bundle, executable: executable),
                               path: bundle, bundleID: bundleID(bundle))
        }
        return AppIdentity(key: key(for: signature), name: executable.lastPathComponent, path: path,
                           bundleID: signature.identifier, isSystemService: signature.isApple)
    }

    private static func key(for signature: Signature) -> String {
        "\(signature.isApple ? "apple" : signature.team ?? "")/\(signature.identifier)"
    }

    /// `/Applications/A.app/Contents/Frameworks/B.app/Contents/MacOS/B` belongs to `A.app`.
    static func outermostBundle(containing path: String) -> String? {
        guard let range = path.range(of: ".app/") else { return nil }
        return String(path[..<path.index(before: range.upperBound)])
    }

    private static func displayName(bundle: String?, executable: URL) -> String {
        bundle.map { URL(filePath: $0).deletingPathExtension().lastPathComponent } ?? executable.lastPathComponent
    }

    private static func bundleID(_ bundle: String) -> String? {
        Bundle(path: bundle)?.bundleIdentifier
    }

    private static func executablePath(pid: Int32) -> String? {
        var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? String(decoding: buffer.prefix(Int(length)), as: UTF8.self) : nil
    }

    /// A program whose file was moved or deleted while it runs, for example by its own updater.
    /// Nothing proves its name, so a rule for it never applies to the program it claims to be.
    private static func unverified(pid: Int32) -> AppIdentity {
        var buffer = [UInt8](repeating: 0, count: 2 * Int(MAXCOMLEN) + 1)
        let length = proc_name(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return .unknown }
        let name = String(decoding: buffer.prefix(Int(length)), as: UTF8.self)
        return AppIdentity(key: "unverified:\(name)", name: "\(name) (unverified)", path: "")
    }

    // MARK: - Code signing

    /// Never changes after creation; Core Foundation types are not marked Sendable.
    private nonisolated(unsafe) static let appleRequirement: SecRequirement? = {
        var requirement: SecRequirement?
        SecRequirementCreateWithString("anchor apple" as CFString, [], &requirement)
        return requirement
    }()

    private static func signature(path: String) -> Signature? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(URL(filePath: path) as CFURL, [], &code) == errSecSuccess,
              let code else { return nil }
        // Hashing every resource of a large app is far too slow here; checking the signature itself is enough.
        let flags = SecCSFlags(rawValue: kSecCSDoNotValidateExecutable | kSecCSDoNotValidateResources)
        let isApple = SecStaticCodeCheckValidity(code, flags, appleRequirement) == errSecSuccess
        return signature(of: code, isApple: isApple)
    }

    private static func signature(pid: Int32) -> Signature? {
        var process: SecCode?
        let attributes = [kSecGuestAttributePid: pid] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &process) == errSecSuccess, let process,
              SecCodeCheckValidity(process, [], nil) == errSecSuccess else { return nil }
        var code: SecStaticCode?
        guard SecCodeCopyStaticCode(process, [], &code) == errSecSuccess, let code else { return nil }
        let isApple = SecCodeCheckValidity(process, [], appleRequirement) == errSecSuccess
        return signature(of: code, isApple: isApple)
    }

    /// Returns nil for unsigned and ad-hoc signed code, whose identifier proves nothing.
    private static func signature(of code: SecStaticCode, isApple: Bool) -> Signature? {
        var information: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(code, flags, &information) == errSecSuccess,
              let details = information as? [CFString: Any],
              let identifier = details[kSecCodeInfoIdentifier] as? String else { return nil }
        let team = details[kSecCodeInfoTeamIdentifier] as? String
        guard isApple || team != nil else { return nil }
        return Signature(identifier: identifier, team: isApple ? nil : team, isApple: isApple)
    }
}
