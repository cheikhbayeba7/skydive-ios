import CellUseTunnel
import Darwin
import Foundation
import NetworkExtension
import PhoneProbeCore
import Security

/// Remplace le tunnel embarqué lorsque l'app est signée avec un compte Apple
/// gratuit (capacité Network Extensions indisponible). L'app WireGuard fournit
/// le VPN local ; son pair est un relais hébergé par Skydive sur 127.0.0.1.
/// LocalDevVPN reste compatible, car seule la réflexion des paquets est vérifiée.
@MainActor
final class ExternalTunnelController {
    enum Failure: Error { case notActive, keychain }

    private var keys: WireGuardKeys?
    private var relay: WireGuardRelay?

    init() { try? startRelay() }

    private var route: ConnectionRoute? {
        try? ConnectionRoute(mode: .localVPN, peer: TunnelConfiguration.standard.deviceAddress)
    }

    var status: NEVPNStatus {
        guard let route else { return .invalid }
        return VPNRouteCheck.status(for: route) == .tunnel ? .connected : .disconnected
    }

    func connect(displayName: String) async throws {
        try? startRelay()
        // WireGuard relance sa poignée de main toutes les 5 s environ.
        for _ in 0..<4 {
            try Task.checkCancellation()
            if status == .connected { break }
            try await Task.sleep(for: .milliseconds(500))
        }
        guard status == .connected, let echo = EchoProbe() else { throw Failure.notActive }
        for _ in 0..<75 {
            echo.send()
            try await Task.sleep(for: .milliseconds(200))
            if echo.received() { return }
        }
        throw Failure.notActive
    }

    /// Le VPN appartient à WireGuard : rien à arrêter ici.
    func disconnect() {}

    /// Écrit la configuration à importer dans WireGuard.
    func exportConfiguration() throws -> URL {
        try startRelay()
        guard let keys else { throw Failure.keychain }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Skydive.conf")
        try Data(keys.clientConfiguration().utf8).write(to: url, options: [.atomic, .completeFileProtection])
        return url
    }

    private func startRelay() throws {
        if relay == nil {
            let keys = try Self.loadKeys()
            self.keys = keys
            relay = WireGuardRelay(keys: keys)
        }
        relay?.restart()
    }

    private static func loadKeys() throws -> WireGuardKeys {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "Skydive") + ".wireguard",
            kSecAttrAccount as String: "keys"]
        var item: CFTypeRef?
        let found = SecItemCopyMatching(query.merging([kSecReturnData as String: true]) { $1 } as CFDictionary, &item)
        if found == errSecSuccess, let data = item as? Data { return try WireGuardKeys(rawRepresentation: data) }
        // Ne jamais régénérer si le trousseau est seulement verrouillé.
        guard found == errSecItemNotFound else { throw Failure.keychain }
        let keys = WireGuardKeys()
        let added = SecItemAdd(query.merging([
            kSecValueData as String: keys.rawRepresentation,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { $1 } as CFDictionary, nil)
        guard added == errSecSuccess else { throw Failure.keychain }
        return keys
    }
}

/// Envoie un datagramme au pair depuis et vers le même port : un tunnel
/// fonctionnel le renvoie à ce socket. Vérifie donc tout le trajet.
private final class EchoProbe {
    private let descriptor: Int32

    init?() {
        descriptor = socket(AF_INET, SOCK_DGRAM, 0)
        guard descriptor >= 0 else { return nil }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ready = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { raw in
                guard bind(descriptor, raw, length) == 0, getsockname(descriptor, raw, &length) == 0 else { return false }
                pointer.pointee.sin_addr.s_addr = inet_addr(TunnelConfiguration.standard.deviceAddress)
                return Darwin.connect(descriptor, raw, length) == 0
            }
        }
        // En cas d'échec, deinit ferme le descripteur.
        guard ready, fcntl(descriptor, F_SETFL, O_NONBLOCK) == 0 else { return nil }
    }

    func send() { _ = Darwin.send(descriptor, [UInt8(0x53)], 1, 0) }
    func received() -> Bool {
        var byte: UInt8 = 0
        return recv(descriptor, &byte, 1, 0) == 1 && byte == 0x53
    }
    deinit { if descriptor >= 0 { close(descriptor) } }
}
