// Blueprint: | `JobDoorLive.swift` | Live registry and release of active job runs. |

actor JobDoorLive {
    private var runs: [String: JobDoorRun] = [:]

    func hold(_ key: String, _ run: JobDoorRun) { runs[key] = run }

    func release(_ key: String, _ run: JobDoorRun) { if runs[key] === run { runs.removeValue(forKey: key) } }

    func stop(_ key: String) async { await runs[key]?.stop() }
}
