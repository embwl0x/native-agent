import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ResearchClient.swift` | Research transports, configuration root and retained-read state |

public actor ResearchClient {
    let configPath: URL
    let receiptsDir: URL
    let http = URLSessionResearchHTTPClient()
    let docker = SystemDockerPSExecutor()

    public init(dataRoot: URL = PersistenceCore.defaultDataRoot()) {
        let root = dataRoot.standardizedFileURL
        self.receiptsDir = root.appendingPathComponent("research", isDirectory: true)
        self.configPath = receiptsDir.appendingPathComponent("config.json")
    }
}
