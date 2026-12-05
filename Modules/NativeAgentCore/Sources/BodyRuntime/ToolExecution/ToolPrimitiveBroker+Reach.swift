import Darwin
import Dispatch
import SenseCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import Network
import ProviderRouting
// Blueprint: | `ToolPrimitiveBroker+Reach.swift` | Destination and secret admission |

extension ToolPrimitiveBroker {
    /// Resolve the host with two secret stand-ins: secrets may neither select their own destination nor leave unencrypted.
    static func destination(_ args: [String: JSONValue], websocket: Bool = false) throws -> URL {
        if !websocket { try Parts.checkFetchSecretFields(args) }
        let fixedOrigin = "a fixed scheme, host and port; place {{secret:<name>}} only in the path or query"
        if websocket, let raw = args["url"]?.stringValue, let separator = raw.range(of: "://") {
            let scheme = raw[..<separator.lowerBound]
            let authority = raw[separator.upperBound...].prefix { !"/?#".contains($0) }
            let hostPort = authority.lastIndex(of: "@").map { authority[authority.index(after: $0)...] } ?? authority
            guard Keyring.names(in: .string("\(scheme)://\(hostPort)")).isEmpty else {
                throw inputFailure("secret_cannot_alter_host", field: "url", accepted: fixedOrigin)
            }
        }
        let names = Keyring.names(in: .object(args))
        let urls = try ["secret", "other"].map { stand in
            let values = Dictionary(uniqueKeysWithValues: names.map { ($0, stand) })
            if websocket {
                var given = args
                for key in ["url", "headers"] { given[key] = args[key]?.mapStrings { insertingSecrets($0, values, url: key == "url") } }
                return try websocketRequest(given).url!
            }
            return try Parts.fetchRequest(args.mapValues { $0.mapStrings { insertingSecrets($0, values, url: true) } }).url!
        }
        let url = urls[0]
        guard sameOrigin(url, urls[1]) else {
            throw Self.inputFailure(websocket ? "secret_cannot_alter_host" : "secret_in_url_host", field: "url", accepted: fixedOrigin)
        }
        guard names.isEmpty || url.scheme?.lowercased() == "https" || NetworkAddress.loopback(hostName(url)) else {
            let secure = websocket ? "wss" : "https", local = websocket ? "ws" : "http"
            throw Self.inputFailure(websocket ? "secret_requires_tls" : "secret_transport_required", field: "url",
                accepted: "\(secure), or \(local) to admitted loopback on this Mac",
                detail: "Use an \(secure) URL for a secret, or \(local) to admitted loopback on this Mac.")
        }
        return url
    }

    static func literalNetworkReach(_ url: String, websocket: Bool) throws -> PartReachGrant.StaticFlag? {
        let host = hostName(try destination(["url": .string(url)], websocket: websocket))
        if NetworkAddress.loopback(host) { return .networkLocalhost }
        return NetworkAddress.privateNetwork(host) ? nil : .networkPublic
    }

    func requireReach(_ reach: PartReachGrant.StaticFlag, operation: String, fullNetwork: Bool = false) throws {
        guard permissions.contains(.flag(reach)) || fullNetwork && permissions.contains(.flag(.network)) else {
            throw Parts.revisionFailure("undeclared", "Declare reach.capabilities \(reach.rawValue) to call \(operation) in ability \(abilityID).", id: abilityID)
        }
    }

    func inserting(_ args: [String: JSONValue], _ keys: [String], to destination: Keyring.Destination) async throws -> [String: JSONValue] {
        let names = Keyring.names(in: .object(args.filter { keys.contains($0.key) }))
        guard !names.isEmpty else { return args }
        let values = try await Keyring.values(names, to: destination)
        redactor.add(values)
        var given = args
        for key in keys { given[key] = given[key]?.mapStrings { insertingSecrets($0, values, url: key == "url") } }
        return given
    }

    func address(_ host: String, publicOnly: Bool = false, fetch: Bool = false) async throws -> String {
        try Task.checkCancellation()
        guard !closed || fetch else { throw CancellationError() }
        let id = UUID()
        let once = ContinuationOnce<Result<[String], Error>>()
        lookups[id] = (once, fetch)
        defer { lookups.removeValue(forKey: id) }
        DispatchQueue.global(qos: .utility).async {
            guard once.isPending else { return }
            let result: Result<[String], Error>
            do { result = .success(try Self.resolve(host)) }
            catch { result = .failure(error) }
            _ = once.resume(result)
        }
        let addresses = try await once.wait(cancellingWith: .failure(CancellationError())).get()
        try Task.checkCancellation()
        // A run closing ends ordinary lookups, while an admitted fetch still owns its one request.
        guard !closed || fetch else { throw CancellationError() }
        // Loopback resolves only to this Mac; public fetches cannot reach private networks either.
        guard !publicOnly || addresses.allSatisfy({
            !NetworkAddress.loopback($0) && !NetworkAddress.privateNetwork($0) && !NetworkAddress.isIPv4MappedIPv6($0)
        }),
              !NetworkAddress.loopback(host) || addresses.allSatisfy(NetworkAddress.loopback),
              let chosen = addresses.first, permissions.contains(.flag(.network))
            || addresses.allSatisfy({ NetworkAddress.loopback($0) ? permissions.contains(.flag(.networkLocalhost))
                : !NetworkAddress.privateNetwork($0) && permissions.contains(.flag(.networkPublic)) }) else {
            throw denied("The resolved address for \(host) is outside the declared network reach.", """
                Check the host's DNS addresses; use a matching loopback or public host and declare its network reach. The public destination check \
                excludes loopback, private networks and IPv4-mapped IPv6 addresses.
                """)
        }
        return chosen
    }

    private static func resolve(_ host: String) throws -> [String] {
        var hints = addrinfo(); hints.ai_family = AF_UNSPEC; hints.ai_socktype = SOCK_STREAM
        var first: UnsafeMutablePointer<addrinfo>?
        guard unsafe getaddrinfo(host, nil, &hints, &first) == 0, let start = unsafe first else {
            throw SenseFailure(code: "dns_resolution_failed",
                message: "Network host \(host) could not be resolved. Correct the host or repair DNS/network access before connecting.")
        }
        defer { unsafe freeaddrinfo(start) }
        var cursor: UnsafeMutablePointer<addrinfo>? = unsafe start, addresses: [String] = []
        while let at = unsafe cursor {
            var bytes = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if unsafe getnameinfo(at.pointee.ai_addr, at.pointee.ai_addrlen, &bytes, socklen_t(bytes.count), nil, 0, NI_NUMERICHOST) == 0 {
                addresses.append(String(decoding: bytes.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self))
            }
            cursor = unsafe at.pointee.ai_next
        }
        return addresses
    }

    func socketPath(_ args: [String: JSONValue]) throws -> String {
        func resolved(_ path: String) -> String {
            URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL.resolvingSymlinksInPath().path
        }
        let raw = try text(args, "path"), path = resolved(raw), root = resolved(dataRoot.path)
        guard permissions.contains(.flag(.network)), raw.hasPrefix("/") || raw.hasPrefix("~/"), !raw.utf8.contains(0),
              readPaths.contains(where: { resolved($0) == path }), path != root, !path.hasPrefix(root + "/") else {
            throw denied("Socket reach is undeclared or targets NativeAgent's data root.",
                "Declare reach.capabilities network and this exact socket in reach.readPaths; NativeAgent's data root sockets cannot be opened.")
        }
        return path
    }
}
