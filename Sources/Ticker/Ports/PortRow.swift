struct PortRow: Identifiable, Equatable {
    struct ID: Hashable {
        let pid: Int32
        let start: UInt64
        let localAddress: String, localPort: Int
        let remoteAddress: String, remotePort: Int
        let transport: String
    }

    let pid: Int32, start: UInt64, uid: UInt32
    let name: String, path: String
    let localAddress: String, localPort: Int
    let remoteAddress: String, remotePort: Int
    let transport: String, state: String

    var id: ID {
        ID(pid: pid, start: start, localAddress: localAddress, localPort: localPort,
           remoteAddress: remoteAddress, remotePort: remotePort, transport: transport)
    }

    private func endpoint(_ address: String, _ port: Int) -> String {
        let host = address.isEmpty ? "*" : address
        return host.utf8.contains(UInt8(ascii: ":")) ? "[\(host)]:\(port)" : "\(host):\(port)"
    }

    var localEndpoint: String { endpoint(localAddress, localPort) }
    var remoteEndpoint: String { remotePort == 0 ? "—" : endpoint(remoteAddress, remotePort) }
}
