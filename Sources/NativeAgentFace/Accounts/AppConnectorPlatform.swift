import Foundation
import AppKit
import SwiftUI
import NativeAgentShared
import os
// Blueprint: | `AppConnectorPlatform.swift` | Protected account windows requested by the body, each showing its name, that it is being protected and Cancel from its first frame; an account's window is titled with its name and hugs its sheet |

@MainActor enum ProviderSetupWindow {
    private static let windows = ProtectedSetupWindows()
    static func closeAll() { windows.closeAll() }
    static func show(provider: String, operation: UUID, appModel: AppModel) async throws -> NSWindow {
        let name = appModel.accountName(provider)
        return try await windows.show(provider, size: NSSize(width: ShellSheetSize.setup.ideal.width, height: ShellSheetSize.form.minimum.height),
            style: [.titled, .closable, .resizable, .fullSizeContentView],
            title: name + " · Protected entry", name: name, identifier: .init(operation.uuidString)) { window in
            let controller = NSHostingController(rootView: ProviderConfigSheet(providerID: provider) { [weak window] in
                if let window { windows.close(provider, matching: window) }
            }.protectedSetupRoom(hugging: true).environment(appModel))
            controller.sizingOptions = [.minSize, .intrinsicContentSize, .maxSize]
            return controller
        }
    }
}

extension AppModel {
    func accountName(_ provider: String) -> String { providerAccount(provider)?.shownName ?? "Account" }

    func providerAccount(_ provider: String) -> ProviderInfo? {
        face.slot(.settings).select("providers.account.\(provider)", as: SettingsFace.self) {
            $0?.providers.snapshot?.providers.first { $0.provider_id == provider }
        }
    }
}

@MainActor enum GrokSecureSetupWindow {
    static let name = "Routine credentials"
    private static let windows = ProtectedSetupWindows()
    static func closeAll() { windows.closeAll() }
    static func close(contact: String) { windows.close(contact) }
    static func show(contact: String, operation: UUID, appModel: AppModel) async throws -> NSWindow {
        try await windows.show(contact, size: NSSize(width: 520, height: 360), style: [.titled, .closable, .resizable, .fullSizeContentView],
            title: name, name: name) { _ in
            NSHostingController(rootView: GrokSecureSetupCard(contact: contact, operation: operation).padding(NativeAgentSpacing.pageInset)
                .protectedSetupRoom().environment(appModel))
        }
    }
}

private extension View {
    func protectedSetupRoom(hugging: Bool = false) -> some View {
        frame(maxWidth: .infinity, maxHeight: hugging ? nil : CGFloat.infinity, alignment: .topLeading)
            .background { ShellSheet() }
            .tint(NativeAgentShell.text)
    }
}

@MainActor private final class ProtectedSetupWindows {
    @MainActor private final class Host {
        let controller: NSWindowController
        var opening: Task<Void, Never>?
        var waiters: [UUID: (continuation: CheckedContinuation<Host, Error>, cancelled: OSAllocatedUnfairLock<Bool>)] = [:]

        init(_ window: NSWindow) { controller = NSWindowController(window: window) }

        func finish(_ result: Result<Host, Error>) {
            for waiter in waiters.values { waiter.continuation.resume(with: result) }
            waiters.removeAll()
        }
    }
    private var hosts: [String: Host] = [:]

    func closeAll() {
        let shown = hosts.values
        hosts.removeAll()
        for host in shown { close(host) }
    }

    func close(_ key: String, matching window: NSWindow? = nil) {
        guard let host = hosts[key], window == nil || host.controller.window === window else { return }
        hosts.removeValue(forKey: key)
        close(host)
    }

    private func close(_ host: Host) {
        host.opening?.cancel()
        host.controller.close()
        host.controller.contentViewController = nil
        host.finish(.failure(CancellationError()))
    }

    func show(_ key: String, size: NSSize, style: NSWindow.StyleMask, title: String, name: String,
              identifier: NSUserInterfaceItemIdentifier? = nil,
              content: @escaping @MainActor (NSWindow) -> NSViewController) async throws -> NSWindow {
        try Task.checkCancellation()
        if let host = hosts[key], host.opening == nil, let window = host.controller.window, window.isVisible {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
            try await RendererProtection.shared.hold(window: window)
            return try confirmed(window, key: key)
        }
        let request = UUID()
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            let host: Host = try await withCheckedThrowingContinuation { continuation in
                let waiter = (continuation, cancelled)
                if let host = hosts[key], host.opening != nil { host.waiters[request] = waiter; return }
                close(key)
                let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: style, backing: .buffered, defer: false)
                window.identifier = identifier
                window.title = title
                window.titlebarAppearsTransparent = true
                window.titlebarSeparatorStyle = .none
                let host = Host(window)
                hosts[key] = host
                host.waiters[request] = waiter
                window.isReleasedWhenClosed = false
                let room = NSHostingController(rootView: ProtectingRoom(name: name) { [weak self, weak window] in
                    if let window { self?.close(key, matching: window) }
                }.protectedSetupRoom())
                room.sizingOptions = []
                window.contentViewController = room
                window.setContentSize(size)
                window.center()
                window.makeKeyAndOrderFront(nil)
                NSApp.activate()
                host.opening = Task {
                    defer { host.opening = nil }
                    do {
                        try await RendererProtection.shared.hold(window: window)
                        _ = try confirmed(window, key: key)
                        guard host.waiters.values.contains(where: { !$0.cancelled.withLock { $0 } }) else { throw CancellationError() }
                        window.contentViewController = content(window)
                        host.controller.showWindow(nil)
                        NSApp.activate()
                        host.finish(.success(host))
                    } catch {
                        host.finish(.failure(error))
                        close(key, matching: window)
                    }
                }
            }
            guard let window = host.controller.window else { throw CancellationError() }
            return try confirmed(window, key: key)
        } onCancel: {
            cancelled.withLock { $0 = true }
            Task { @MainActor in
                guard let host = hosts[key], let waiter = host.waiters.removeValue(forKey: request) else { return }
                if host.waiters.isEmpty { close(key) }
                waiter.continuation.resume(throwing: CancellationError())
            }
        }
    }

    private func confirmed(_ window: NSWindow, key: String) throws -> NSWindow {
        try Task.checkCancellation()
        guard hosts[key]?.controller.window === window, window.isVisible else { throw CancellationError() }
        return window
    }
}
