#if canImport(CryptoKit)
import CryptoKit
import Darwin
import Foundation

/// Paire de clés du relais et de l'app WireGuard, générée sur l'appareil.
public struct WireGuardKeys: Sendable {
    public let relay: Curve25519.KeyAgreement.PrivateKey
    public let client: Curve25519.KeyAgreement.PrivateKey

    public init() { relay = .init(); client = .init() }
    public init(rawRepresentation data: Data) throws {
        relay = try .init(rawRepresentation: data.prefix(32))
        client = try .init(rawRepresentation: data.dropFirst(32))
    }
    public var rawRepresentation: Data { relay.rawRepresentation + client.rawRepresentation }

    /// Fichier à importer dans l'app WireGuard. Seule l'adresse du relais y est routée.
    public func clientConfiguration(_ tunnel: TunnelConfiguration = .standard,
                                    port: UInt16 = WireGuardRelay.defaultPort) -> String {
        """
        [Interface]
        PrivateKey = \(client.rawRepresentation.base64EncodedString())
        Address = \(tunnel.interfaceAddress)/32

        [Peer]
        PublicKey = \(relay.publicKey.rawRepresentation.base64EncodedString())
        AllowedIPs = \(tunnel.deviceAddress)/32
        Endpoint = 127.0.0.1:\(port)

        """
    }
}

/// Relais UDP lié à 127.0.0.1 : injoignable depuis le réseau.
/// Tout l'état modifiable est confiné à `queue`.
public final class WireGuardRelay: @unchecked Sendable {
    public static let defaultPort: UInt16 = 51820
    private let queue = DispatchQueue(label: "dev.celluse.wireguard-relay", qos: .userInteractive)
    private let port: UInt16
    private var responder: WireGuardResponder
    private var source: DispatchSourceRead?
    private var restarting = false

    public init(keys: WireGuardKeys, configuration: TunnelConfiguration = .standard,
                port: UInt16 = WireGuardRelay.defaultPort) {
        self.port = port
        responder = WireGuardResponder(privateKey: keys.relay, peer: keys.client.publicKey,
                                       configuration: configuration)
    }

    /// (Re)crée le socket : iOS peut invalider l'ancien pendant une suspension.
    /// Les sessions WireGuard en cours sont conservées.
    public func restart() {
        queue.async {
            guard !self.restarting else { return }
            if let source = self.source {
                self.restarting = true
                self.source = nil
                source.cancel() // Le gestionnaire d'annulation ferme puis rouvre.
            } else { self.open() }
        }
    }

    private func open() {
        let descriptor = socket(AF_INET, SOCK_DGRAM, 0)
        guard descriptor >= 0 else { return }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var buffer: Int32 = 1 << 20
        setsockopt(descriptor, SOL_SOCKET, SO_RCVBUF, &buffer, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(descriptor, SOL_SOCKET, SO_SNDBUF, &buffer, socklen_t(MemoryLayout<Int32>.size))
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, fcntl(descriptor, F_SETFL, O_NONBLOCK) == 0 else { close(descriptor); return }
        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
        source.setEventHandler { [weak self] in self?.drain(descriptor) }
        source.setCancelHandler { [weak self] in
            close(descriptor)
            guard let self, self.restarting else { return }
            self.restarting = false
            self.open()
        }
        self.source = source
        source.resume()
    }

    private func drain(_ descriptor: Int32) {
        guard source != nil else { return }
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            var sender = sockaddr_storage()
            var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
            let count = withUnsafeMutablePointer(to: &sender) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    recvfrom(descriptor, &buffer, buffer.count, 0, $0, &length)
                }
            }
            if count < 0 {
                if errno == EINTR || errno == ECONNREFUSED { continue }
                // Socket invalidé : on s'arrête, `restart()` le recréera.
                if errno != EAGAIN { source?.cancel(); source = nil }
                return
            }
            guard let reply = responder.handle(Array(buffer[0..<count])) else { continue }
            _ = withUnsafePointer(to: &sender) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(descriptor, reply, reply.count, 0, $0, length)
                }
            }
        }
    }

    deinit { source?.cancel() }
}
#endif
