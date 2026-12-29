// Connects with Network.framework, which can bypass BSD sockets.
import Foundation
import Network

let transport: NWParameters = CommandLine.arguments[1] == "quic" ? NWParameters(quic: .init(alpn: ["h3"])) : .tcp
let connection = NWConnection(host: .init(CommandLine.arguments[2]), port: .init(CommandLine.arguments[3])!, using: transport)
connection.stateUpdateHandler = { state in
    switch state {
    case .ready: print("connected"); exit(0)
    case .waiting(let error), .failed(let error): print(error); exit(1)
    default: break
    }
}
connection.start(queue: .main)
DispatchQueue.main.asyncAfter(deadline: .now() + 10) { print("no answer"); exit(1) }
dispatchMain()
