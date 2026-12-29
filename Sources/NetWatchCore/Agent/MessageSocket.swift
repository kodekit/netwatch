import Foundation

/// Request and reply messages between the dashboard and the agent, over a Unix socket that only this user can open.
///
/// XPC would need a launchd service, and with it an installation step even for monitoring only.
/// Each message is its length in four bytes, then that many bytes.
public enum MessageSocket {
    public struct Failure: Error, CustomStringConvertible {
        public let action: String
        public let code: Int32
        init(_ action: String) { self.action = action; code = errno }
        public var description: String { "\(action): \(String(cString: strerror(code)))" }
    }

    /// Far above any real message, so that a damaged length cannot exhaust memory.
    static let limit = 256 << 20

    static func open(_ path: String, _ use: (Int32, UnsafePointer<sockaddr>, socklen_t) -> Int32) throws -> Int32 {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else {
            errno = ENAMETOOLONG
            throw Failure("Could not use \(path)")
        }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw Failure("Could not create a socket") }
        _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
        let status = withUnsafePointer(to: address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { use(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard status == 0 else {
            let failure = Failure("Could not open \(path)")
            close(descriptor)
            throw failure
        }
        ignoreBrokenPipe(descriptor)
        return descriptor
    }

    /// Reports a closed connection as an error instead of ending the process.
    static func ignoreBrokenPipe(_ descriptor: Int32) {
        var on: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }

    static func send(_ message: Data, to descriptor: Int32) throws {
        var framed = withUnsafeBytes(of: UInt32(message.count).bigEndian) { Data($0) }
        framed.append(message)
        try framed.withUnsafeBytes { buffer in
            var sent = 0
            while sent < buffer.count {
                let count = write(descriptor, buffer.baseAddress! + sent, buffer.count - sent)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw Failure("Could not send") }
                sent += count
            }
        }
    }

    static func receive(from descriptor: Int32) throws -> Data {
        let length = try read(4, from: descriptor).reduce(0) { $0 << 8 | Int($1) }
        guard length <= limit else {
            errno = EMSGSIZE
            throw Failure("Could not receive")
        }
        return try read(length, from: descriptor)
    }

    private static func read(_ count: Int, from descriptor: Int32) throws -> Data {
        var data = Data(count: count)
        try data.withUnsafeMutableBytes { buffer in
            var received = 0
            while received < count {
                let step = Darwin.read(descriptor, buffer.baseAddress! + received, count - received)
                if step < 0 && errno == EINTR { continue }
                if step == 0 { errno = ECONNRESET }
                guard step > 0 else { throw Failure("Could not receive") }
                received += step
            }
        }
        return data
    }
}

/// The agent's end. Clients are served one thread each; there is normally one, the dashboard.
public final class MessageServer: Sendable {
    public typealias Handler = @Sendable (Data) async -> Data
    private let descriptor: Int32
    private let path: String

    public init(path: String, handler: @escaping Handler) throws {
        self.path = path
        // Left behind if the previous agent was killed.
        unlink(path)
        descriptor = try MessageSocket.open(path, bind)
        chmod(path, 0o600)
        guard listen(descriptor, 4) == 0 else { throw MessageSocket.Failure("Could not listen on \(path)") }
        Self.thread { [descriptor] in
            while true {
                let client = accept(descriptor, nil, nil)
                if client < 0 {
                    if errno == EINTR || errno == ECONNABORTED { continue }
                    return
                }
                _ = fcntl(client, F_SETFD, FD_CLOEXEC)
                Self.thread { Self.serve(client, handler) }
            }
        }
    }

    public func stop() {
        unlink(path)
        close(descriptor)
    }

    private static func serve(_ client: Int32, _ handler: @escaping Handler) {
        defer { close(client) }
        MessageSocket.ignoreBrokenPipe(client)
        var user = uid_t.max, group = gid_t.max
        guard getpeereid(client, &user, &group) == 0, user == getuid() else { return }
        while let request = try? MessageSocket.receive(from: client) {
            let reply = Reply()
            Task {
                reply.data = await handler(request)
                reply.isReady.signal()
            }
            reply.isReady.wait()
            guard (try? MessageSocket.send(reply.data, to: client)) != nil else { return }
        }
    }

    /// Written before `isReady` is signalled and read after, so never at the same time.
    private final class Reply: @unchecked Sendable {
        var data = Data()
        let isReady = DispatchSemaphore(value: 0)
    }

    private static func thread(_ body: @escaping @Sendable () -> Void) {
        let thread = Thread(block: body)
        thread.qualityOfService = .userInitiated
        thread.start()
    }
}

/// The dashboard's end. Sends one request at a time, in order, and connects again by itself.
public final class MessageClient: @unchecked Sendable {
    private let path: String
    private let queue = DispatchQueue(label: "\(Identifiers.app).messages", qos: .userInitiated)
    /// Only used on `queue`.
    private var descriptor: Int32 = -1

    public init(path: String) { self.path = path }
    deinit { if descriptor >= 0 { close(descriptor) } }

    public func request(_ message: Data) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in continuation.resume(with: Result { try exchange(message) }) }
        }
    }

    private func exchange(_ message: Data) throws -> Data {
        if descriptor < 0 {
            descriptor = try MessageSocket.open(path, connect)
            var limit = timeval(tv_sec: 15, tv_usec: 0)
            setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        }
        do {
            try MessageSocket.send(message, to: descriptor)
            return try MessageSocket.receive(from: descriptor)
        } catch {
            close(descriptor)
            descriptor = -1
            throw error
        }
    }
}
