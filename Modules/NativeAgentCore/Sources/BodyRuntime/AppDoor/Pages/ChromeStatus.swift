import PersistenceCore
// Blueprint: | `ChromeStatus.swift` | `ChromeStatus`: the agent's Chrome tabs and how its extension is connected; `ChromeReloaded`: one reload of that extension |

struct ChromeStatus: DoorAnswer {
    let tabs: [BrowserTab]?
    let note: String?
    let connectionNote: String?
    let extensionConnected: Bool?
    let connected: Bool?
    let connection: String?
    let statusNote: String?
    let message: String?
    let folder: String?
    let next: JSONValue?
    let chromeControlEnabled: Bool?
    let released: [ReleasedTab]?
    let releasedNote: String?
    let downSide: String?
    let tabMemoryError: JSONValue?
    let authorityError: String?
    let dryRun: Bool?
    let chromeRunning: Bool?
    let appListenerUp: Bool?
    let appListenerError: String?
    let relayConnected: Bool?
    let handshakeResult: String?
    let handshakeAt: String?
    let lastHandshakeResult: String?
    let lastHandshakeAt: String?
    let lastHandshakeReason: String?
    let extensionRunningVersion: String?
    let extensionShippedVersion: String?
    let extensionFilesVersion: String?
    let extensionVersionLastSeen: String?
    let extensionVersionNote: String?
    let extensionVersionCheckError: String?
    let extensionRunningCode: String?
    let extensionFilesCode: String?
    let extensionCodeMatchesFolder: Bool?
    let extensionPath: String?
    let extensionReload: JSONValue?
    let extensionReloadLastSeen: JSONValue?
    let extensionReloadIsCurrent: Bool?
    let extensionLastSeenAt: String?
    let extensionConnectedSinceRuntimeStart: Bool?
    let relayRefusalCurrent: Bool?
    let relayRefusalCheck: String?
    let relayRefusalOsStatus: Int64?
    let relayRefusalReason: String?
    let lastRelayRefusalReason: String?
    let lastRelayRefusalAt: String?
    let relayRefusalStorageError: String?
    let lastExtensionError: String?
    let lastExtensionErrorAt: String?
    let diagnosticStorageError: String?
    let runtimeStartedAt: String?
    let listenerStartedAt: String?
    let relayLastConnectedAt: String?
    let provenance: String?

    init(_ told: BrowserSaid) {
        tabs = told.rows("tabs")?.compactMap { BrowserTab($0) }
        note = told.text("note")
        connectionNote = told.text("connection_note")
        extensionConnected = told.flag("extension_connected")
        connected = told.flag("connected")
        connection = told.text("connection")
        statusNote = told.text("status_note")
        message = told.text("message")
        folder = told.text("folder")
        next = told["next"]
        chromeControlEnabled = told.flag("chrome_control_enabled")
        released = told.rows("released")?.compactMap { ReleasedTab($0) }
        releasedNote = told.text("released_note")
        downSide = told.text("down_side")
        tabMemoryError = told["tab_memory_error"]
        authorityError = told.text("authority_error")
        dryRun = told.flag("dry_run")
        chromeRunning = told.flag("chrome_running")
        appListenerUp = told.flag("app_listener_up")
        appListenerError = told.text("app_listener_error")
        relayConnected = told.flag("relay_connected")
        handshakeResult = told.text("handshake_result")
        handshakeAt = told.text("handshake_at")
        lastHandshakeResult = told.text("last_handshake_result")
        lastHandshakeAt = told.text("last_handshake_at")
        lastHandshakeReason = told.text("last_handshake_reason")
        extensionRunningVersion = told.text("extension_running_version")
        extensionShippedVersion = told.text("extension_shipped_version")
        extensionFilesVersion = told.text("extension_files_version")
        extensionVersionLastSeen = told.text("extension_version_last_seen")
        extensionVersionNote = told.text("extension_version_note")
        extensionVersionCheckError = told.text("extension_version_check_error")
        extensionRunningCode = told.text("extension_running_code")
        extensionFilesCode = told.text("extension_files_code")
        extensionCodeMatchesFolder = told.flag("extension_code_matches_folder")
        extensionPath = told.text("extension_path")
        extensionReload = told["extension_reload"]
        extensionReloadLastSeen = told["extension_reload_last_seen"]
        extensionReloadIsCurrent = told.flag("extension_reload_is_current")
        extensionLastSeenAt = told.text("extension_last_seen_at")
        extensionConnectedSinceRuntimeStart = told.flag("extension_connected_since_runtime_start")
        relayRefusalCurrent = told.flag("relay_refusal_current")
        relayRefusalCheck = told.text("relay_refusal_check")
        relayRefusalOsStatus = told.whole("relay_refusal_os_status")
        relayRefusalReason = told.text("relay_refusal_reason")
        lastRelayRefusalReason = told.text("last_relay_refusal_reason")
        lastRelayRefusalAt = told.text("last_relay_refusal_at")
        relayRefusalStorageError = told.text("relay_refusal_storage_error")
        lastExtensionError = told.text("last_extension_error")
        lastExtensionErrorAt = told.text("last_extension_error_at")
        diagnosticStorageError = told.text("diagnostic_storage_error")
        runtimeStartedAt = told.text("runtime_started_at")
        listenerStartedAt = told.text("listener_started_at")
        relayLastConnectedAt = told.text("relay_last_connected_at")
        provenance = told.text("provenance")
    }
}

struct ChromeReloaded: DoorAnswer {
    let beforeVersion: String?
    let afterVersion: String?
    let runningVersion: String?
    let shippedVersion: String?
    let beforeCode: String?
    let afterCode: String?
    let runningCode: String?
    let folderCode: String?
    let extensionPath: String?
    let attempts: Int64?
    let startedAt: String?
    let completedAt: String?
    let dispatched: Bool?
    let frontAppChanged: Bool?
    let focusChanged: Bool?
    let provenance: String?

    init(_ told: BrowserSaid) {
        beforeVersion = told.text("before_version")
        afterVersion = told.text("after_version")
        runningVersion = told.text("running_version")
        shippedVersion = told.text("shipped_version")
        beforeCode = told.text("before_code")
        afterCode = told.text("after_code")
        runningCode = told.text("running_code")
        folderCode = told.text("folder_code")
        extensionPath = told.text("extension_path")
        attempts = told.whole("attempts")
        startedAt = told.text("started_at")
        completedAt = told.text("completed_at")
        dispatched = told.flag("dispatched")
        frontAppChanged = told.flag("front_app_changed")
        focusChanged = told.flag("focus_changed")
        provenance = told.text("provenance")
    }
}
