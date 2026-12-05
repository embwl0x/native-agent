import Foundation
// Blueprint: | `ProviderHTTP.swift` | Shared provider URLSession configuration |

/// Request and resource completion belong to URLSession, without an application clock.
public enum ProviderHTTP {
    public static let session: URLSession = makeSession()

    public static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = .infinity
        config.timeoutIntervalForResource = .infinity
        // NetworkSense owns reachability waits; URLSession must report a failed connection instead of holding an unsent task.
        config.waitsForConnectivity = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        return URLSession(configuration: config)
    }
}
