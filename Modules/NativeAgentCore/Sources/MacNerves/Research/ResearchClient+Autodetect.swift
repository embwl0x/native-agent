import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ResearchClient+Autodetect.swift` | Checked setup discovery; candidate gaps stay local |

extension ResearchClient {

    public func autodetectSearXNG() async throws -> SearXNGAutodetectResult {
        let expectedConfiguration = try await DurableFiles.withFileLock(configPath) { [configPath] in
            try Self.searchConfigurationBytes(at: configPath)
        }
        let candidates: [SearXNGCandidate] = [
            SearXNGCandidate(source: "common-port", baseURL: "http://127.0.0.1:8888"),
            SearXNGCandidate(source: "common-port", baseURL: "http://127.0.0.1:8080"),
            SearXNGCandidate(source: "common-port", baseURL: "http://localhost:8888"),
            SearXNGCandidate(source: "common-port", baseURL: "http://localhost:8080"),
        ]
        let probes = try await withThrowingTaskGroup(of: (Int, DiscoveryProbe).self) { group in
            for (index, candidate) in candidates.enumerated() {
                group.addTask { (index, try await self.discoveryProbe(candidate)) }
            }
            var results: [(Int, DiscoveryProbe)] = []
            for try await result in group {
                results.append(result)
            }
            return results.sorted { $0.0 < $1.0 }
        }
        try Task.checkCancellation()
        var seed: SearXNGCandidate?
        var gaps: [String] = []
        for (index, probe) in probes {
            switch probe {
            case .reachable: if seed == nil { seed = candidates[index] }
            case .absent: break
            case .failed(let detail): gaps.append(detail)
            }
        }
        if let seed {
            try await persistSearXNGBaseURL(seed.baseURL, mode: .discovered(expectedConfiguration))
            return SearXNGAutodetectResult(found: true, baseURL: seed.baseURL, source: seed.source, error: nil, gaps: gaps)
        }
        try Task.checkCancellation()
        let dockerCandidates = try await dockerSearXNGCandidates()
        var seen = Set(candidates.map { trimTrailingSlash($0.baseURL) })
        for cand in dockerCandidates {
            try Task.checkCancellation()
            let base = trimTrailingSlash(cand.baseURL)
            guard seen.insert(base).inserted else { continue }
            switch try await discoveryProbe(cand) {
            case .reachable:
                try Task.checkCancellation()
                try await persistSearXNGBaseURL(base, mode: .discovered(expectedConfiguration))
                return SearXNGAutodetectResult(found: true, baseURL: base, source: cand.source, error: nil, gaps: gaps)
            case .absent: break
            case .failed(let detail): gaps.append(detail)
            }
        }
        try Task.checkCancellation()
        return SearXNGAutodetectResult(
            found: false, baseURL: nil, source: nil,
            error: gaps.isEmpty ? "No reachable SearXNG instance found" : "Search discovery has unavailable candidates", gaps: gaps
        )
    }

    private enum DiscoveryProbe: Sendable {
        case reachable
        case absent
        case failed(String)
    }

    private func discoveryProbe(_ candidate: SearXNGCandidate) async throws -> DiscoveryProbe {
        do {
            return try await checkSearXNG(base: candidate.baseURL) ? .reachable : .absent
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return .failed("\(candidate.baseURL): \(error.localizedDescription)")
        }
    }

    public func checkSearXNG(base: String, answering: Bool = false, timeout: TimeInterval = 16) async throws -> Bool {
        let trimmed = try Self.normalizedSearXNGBaseURL(base)
        guard let url = makeURL(base: trimmed, path: "/search", query: [("q", "nativeagent"), ("format", "json")]) else {
            throw ResearchClientError.malformedResponse("Invalid SearXNG probe address: \(base)")
        }
        do {
            let response = try await http.getBounded(url: url, timeout: timeout, maxBytes: 512_000)
            guard response.status == 200 else { throw ResearchClientError.httpStatus(response.status) }
            guard !response.truncated else { throw ResearchClientError.malformedResponse("SearXNG probe exceeds 512,000 bytes") }
            let decoded = try ResearchSearchResponse(data: response.body)
            if answering {
                switch decoded.verdict {
                case .enginesFailed:
                    throw ResearchClientError.malformedResponse("SearXNG engines failed: " + decoded.unresponsiveEngines.joined(separator: "; "))
                case .incomplete:
                    throw ResearchClientError.malformedResponse("SearXNG readiness is unknown: " + decoded.gaps.joined(separator: "; "))
                case .answered, .empty: break
                }
            }
            return true
        } catch where Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
            throw CancellationError()
        } catch {
            let failure = ResearchClientError.transportFailure(error, url: url)
            if case .connectionRefused = failure { return false }
            throw failure
        }
    }

    func dockerSearXNGCandidates() async throws -> [SearXNGCandidate] {
        guard let stdout = try await docker.runJSONLines() else { return [] }
        var out: [SearXNGCandidate] = []
        for line in stdout.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            let trimmedLine = line.trimmingCharacters(in: .whitespaces)
            if trimmedLine.isEmpty { continue }
            let parsed = try JSONValue.parse(Data(trimmedLine.utf8))
            guard case .object(let item) = parsed else {
                throw ResearchClientError.malformedResponse("Docker inventory row is not an object")
            }
            let haystackParts: [String] = try ["Image", "Names", "Labels", "Ports"].map { key in
                guard case .string(let value)? = item[key] else {
                    throw ResearchClientError.malformedResponse("Docker inventory row has no string \(key)")
                }
                return value
            }
            let haystack = haystackParts.joined(separator: " ").lowercased()
            if !haystack.contains("searxng") { continue }
            let ports = haystackParts[3]
            for rawPart in ports.split(separator: ",") {
                let part = rawPart.trimmingCharacters(in: .whitespaces)
                if !part.contains("->") { continue }
                let binding = part.components(separatedBy: "->")
                guard binding.count == 2, let left = binding.first,
                      let colonIdx = left.lastIndex(of: ":") else {
                    throw ResearchClientError.malformedResponse("Docker returned an unreadable SearXNG port binding: \(part)")
                }
                guard binding[1] == "8080/tcp" else { continue }
                let portStr = String(left[left.index(after: colonIdx)...])
                guard !portStr.isEmpty, portStr.allSatisfy({ $0.isASCII && $0.isNumber }),
                      let port = Int(portStr), (1...65535).contains(port) else {
                    throw ResearchClientError.malformedResponse("Docker returned an invalid SearXNG host port: \(part)")
                }
                out.append(SearXNGCandidate(source: "docker", baseURL: "http://127.0.0.1:\(port)"))
            }
        }
        return out
    }

    public static func normalizedSearXNGBaseURL(_ value: String) throws -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host,
              !host.isEmpty,
              components.query == nil,
              components.fragment == nil else {
            throw NSError(domain: "NativeAgent.Research", code: -422, userInfo: [
                NSLocalizedDescriptionKey: "Enter a complete http:// or https:// SearXNG base URL without a query or fragment."
            ])
        }

        var normalized = components
        normalized.scheme = scheme
        normalized.host = host.lowercased()
        let path = normalized.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        normalized.path = path.isEmpty ? "" : "/\(path)"
        let base = normalized.string.map { $0.hasSuffix("/") ? String($0.dropLast()) : $0 } ?? ""
        guard !base.isEmpty else {
            throw NSError(domain: "NativeAgent.Research", code: -422, userInfo: [
                NSLocalizedDescriptionKey: "Enter a complete http:// or https:// SearXNG base URL."
            ])
        }
        return base
    }

    @discardableResult
    public func saveSearXNGBaseURL(_ value: String) async throws -> String {
        let normalized = try Self.normalizedSearXNGBaseURL(value)
        try await persistSearXNGBaseURL(normalized)
        return normalized
    }

    private enum SearchConfigurationWrite: Sendable {
        case explicit
        case discovered(Data?)
    }

    private func persistSearXNGBaseURL(_ base: String, mode: SearchConfigurationWrite = .explicit) async throws {
        let work: @Sendable () async throws -> Void = { [configPath] in
            let read = Result { try Self.searchConfigurationBytes(at: configPath) }
            let checked = read.flatMap { bytes in Result { try Self.checkedSearchConfiguration(bytes) } }
            let current = try? checked.get()
            if case .discovered(let expected) = mode, try read.get() != expected,
               current == nil || current != (try? Self.checkedSearchConfiguration(expected)) {
                throw NSError(domain: "NativeAgent.Research", code: -409, userInfo: [
                    NSLocalizedDescriptionKey: "Search settings changed during discovery. Your saved settings were kept."
                ])
            }
            var obj = current ?? [:]
            obj["searxng_base_url"] = .string(base)
            let bytes = try JSONValue.object(obj).serializedData(pretty: true)
            try DurableFiles.writeDataAtomicDurable(bytes, to: configPath, replacingDamaged: current == nil)
        }
        try await DurableFiles.withFileLock(configPath, work)
    }

    nonisolated static func searchConfigurationBytes(at path: URL) throws -> Data? {
        do { return try Data(contentsOf: path) }
        catch let error as CocoaError where error.isFileAbsent { return nil }
    }

    nonisolated static func checkedSearchConfiguration(_ bytes: Data?) throws -> [String: JSONValue] {
        guard let bytes else { return [:] }
        guard case .object(let object) = try JSONValue.parse(bytes),
              object["searxng_base_url"] == nil || object["searxng_base_url"]?.stringValue != nil else {
            throw ResearchClientError.malformedResponse("The search configuration must be an object with a string searxng_base_url when present.")
        }
        return object
    }

}
