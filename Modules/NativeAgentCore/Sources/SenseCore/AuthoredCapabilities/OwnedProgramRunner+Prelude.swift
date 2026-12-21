// Blueprint: | `OwnedProgramRunner+Prelude.swift` | Host primitive namespaces, file primitives, named host door actions and the action `app.past` reads |
extension OwnedProgramRunner {
    public static let hostPrimitiveNamespaces: Set<String> = ["files", "network", "program", "apps", "model", "ax"]
    public static let layeredHostPrimitives: Set<String> = ["network.websocket.open", "network.websocket.send", "network.websocket.receive",
        "network.websocket.close", "fetch.sse.open", "fetch.sse.next", "fetch.sse.close"]
    public static let hostFilePrimitives: Set<String> = ["files.query", "files.mime", "files.names"]
    public static let hostDoorActions: Set<String> = [
        "calendar.upcoming", "calendar.create", "calendar.modify", "calendar.delete",
        "reminders.query", "reminders.create", "reminders.update", "reminders.delete",
        "contacts.search", "contacts.save"
    ]
    public static let pastCallsAction = "trace.calls"
}
