#if CHATTERBOX_RELAY
import Foundation
import CryptoKit
import Security

/// This exists in the background service. The clients of the private runtime socket
/// never receive the authority key, the helper configuration or the gateway secret.
@MainActor
final class DevRelay {
    static let shared = DevRelay()
    private var inputs = [Pipe]()
    private var children = [Process]()
    private var monitor: Task<Void, Never>?
    private var addresses = [String]()
    private var authority: P256.Signing.PrivateKey?
    private var invitations = RelayInvitations()
    private(set) var access = ""
    private(set) var issue: String?

    private struct InternetConfig: Decodable, Equatable {
        let host: String
        let peer: Data

        static func read() -> Self? {
            guard let bytes = try? Data(contentsOf: Flavor.current.internetRelayConfig), bytes.count < 1024,
                  let value = try? JSONDecoder().decode(Self.self, from: bytes),
                  InternetRelay.validHost(value.host),
                  (try? P256.Signing.PublicKey(x963Representation: value.peer)) != nil else { return nil }
            return value
        }
    }

    private let isStudio = ProcessInfo.processInfo.environment[Flavor.current.studioServiceMarker] == "1"
    private var internetConfig: InternetConfig?
    private var internetKey: P256.Signing.PrivateKey?
    var internetRoute: String? {
        guard let config = internetConfig, internetKey != nil else { return nil }
        return InternetRelay.route(host: config.host, studio: isStudio)
    }

    private func prepareInternetKey() throws {
        let key = try identity(account: "internet-gateway")
        try key.publicKey.x963Representation.base64EncodedData().write(to: Flavor.current.internetGatewayPublicKey, options: .atomic)
        internetKey = key
    }

    private func identity(account: String = "authority") throws -> P256.Signing.PrivateKey {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Flavor.current.relayKeychain,
            kSecAttrAccount as String: account,
            kSecUseAuthenticationUI as String: kSecUseAuthenticationUIFail
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query.merging([kSecReturnData as String: true]) { _, b in b } as CFDictionary, &result)
        if status == errSecSuccess, let bytes = result as? Data {
            return try P256.Signing.PrivateKey(rawRepresentation: bytes)
        }
        guard status == errSecItemNotFound else { throw RuntimeFailure("Cannot unlock the local relay identity in Keychain.") }
        let identity = P256.Signing.PrivateKey()
        var create = query
        create.removeValue(forKey: kSecUseAuthenticationUI as String)
        create[kSecValueData as String] = identity.rawRepresentation
        create[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        guard SecItemAdd(create as CFDictionary, nil) == errSecSuccess else {
            throw RuntimeFailure("Couldn’t save the local relay identity to Keychain.")
        }
        return identity
    }

    private func secret() -> String {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0).base64EncodedString() }
    }

    // Only the UI can request a new invitation. Polling never extends its life.
    func status(generate: Bool, cancel: Bool) -> JSON {
        if cancel { invitations.cancel() }
        guard children.count == 2, children.allSatisfy(\.isRunning), let authority else {
            return ["ready": false, "message": .string(issue ?? "Waiting for the local relay…")]
        }
        guard !addresses.isEmpty else { return ["ready":false, "message":"Connect this Mac to a local Wi-Fi or Ethernet network."] }
        if generate { invitations.issue() }
        var result: [String:JSON] = ["ready": true, "message":"Direct and relay connections available on this network."]
        if let invite = invitations.current(hosts: addresses, authority: authority.publicKey) {
            result["invite"] = .string(invite.code)
            result["expires"] = .number(invite.expires.timeIntervalSince1970)
        }
        return .object(result)
    }

    func redeem(_ value: String) -> Bool {
        invitations.redeem(value)
    }

    func start() {
        guard monitor == nil else { return }
        monitor = Task {
            while !Task.isCancelled {
                let current = Array(Set(CompanionServer.addresses.filter(Flavor.localRelayAddress))).sorted()
                let configured = InternetConfig.read()
                if internetConfig != configured || addresses != current || children.count != 2 || !children.allSatisfy(\.isRunning) {
                    closeHelpers()
                    addresses = current
                    internetConfig = configured
                    // A missing or locked internet key must never take down LAN access.
                    if internetKey == nil {
                        do { try prepareInternetKey() }
                        catch { RuntimeHooks.note("Internet relay key unavailable") }
                    }
                    do {
                        if authority == nil { authority = try identity() }
                        guard let authority else { return }
                        let relay = P256.Signing.PrivateKey(), gateway = P256.Signing.PrivateKey()
                        access = secret()
                        try spawn("relay", port: Flavor.current.localRelayPort, key: relay, peer: gateway.publicKey, authority: nil)
                        try spawn("gateway", port: Flavor.current.securePhonePort, key: gateway, peer: relay.publicKey, authority: authority)
                        issue = nil
                    } catch {
                        closeHelpers()
                        issue = "Couldn’t start the local relay. Check the service log and Keychain."
                        RuntimeHooks.note("local relay startup failed: \(error.localizedDescription)")
                    }
                }
                try? await Task.sleep(for: .seconds(4))
            }
        }
    }

    func stop() {
        monitor?.cancel()
        monitor = nil
        closeHelpers()
        authority = nil
        internetKey = nil
        internetConfig = nil
    }

    private func closeHelpers() {
        invitations.cancel()
        access = ""
        for pipe in inputs { try? pipe.fileHandleForWriting.close() }
        inputs.removeAll()
        children.removeAll()
    }

    private func spawn(_ role: String, port: UInt16, key: P256.Signing.PrivateKey,
                       peer: P256.Signing.PublicKey, authority: P256.Signing.PrivateKey?) throws {
        let task = Process(), pipe = Pipe()
        let bin = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().deletingLastPathComponent()
        task.executableURL = bin.appendingPathComponent("Helpers/ChatterboxRelay")
        task.standardInput = pipe
        task.standardOutput = FileHandle.nullDevice
        task.environment = ["GOMAXPROCS": "2"]
        var config: [String:Any] = [
            "Dev":Flavor.current.isDev, "Role":role, "Hosts":["127.0.0.1"] + addresses, "Port":Int(port),
            "Reverse":Int(Flavor.current.relayIngressPort),
            "Key":key.rawRepresentation.base64EncodedString(), "Peer":peer.x963Representation.base64EncodedString()
        ]
        if let authority {
            config["Authority"] = authority.rawRepresentation.base64EncodedString()
            config["Access"] = access
            config["Backend"] = Int(CompanionServer.port)
            if let remote = internetConfig, let internetKey {
                config["Remote"] = [
                    "Host": remote.host,
                    "MacPort": Int(isStudio ? Flavor.current.studioInternetGatewayPort : Flavor.current.internetGatewayPort),
                    "Key": internetKey.rawRepresentation.base64EncodedString(),
                    "Peer": remote.peer.base64EncodedString()
                ] as [String:Any]
            }
        }
        let data = try JSONSerialization.data(withJSONObject: config) + Data([10])
        try task.run()
        inputs.append(pipe)
        children.append(task)
        try pipe.fileHandleForWriting.write(contentsOf: data)
    }
}
#endif
