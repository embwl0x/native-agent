import AppKit
import SwiftUI
import Sparkle
import DeskCore
import NativeAgentCore
import NativeAgentShared

// Blueprint: | `UpdateController.swift` | Body Sparkle lifecycle, probes and update requests |


@MainActor
final class UpdateController: NSObject {
    static func releasePageURL(in info: [String: Any]) -> URL? {
        let rawValue = (info["NativeAgentReleasePageURL"] as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: rawValue),
              url.scheme?.lowercased() == "https",
              let host = url.host,
              !host.isEmpty
        else {
            return nil
        }
        return url
    }

    static let shared = UpdateController()

    @Observable
    @MainActor
    final class Status {
        var availableVersion: String? = nil
        var noticeFailure: String? = nil
        var canCheckForUpdates = false
        var automaticChecksEnabled = false
    }

    typealias Unavailability = SoftwareUpdateState.Unavailability

    let status = Status()

    private var updater: SPUUpdater?
    private var userDriver: BodyUpdateUserDriver?
    private var startupFailure: String?
    private var updaterOwner: UUID?
    private final class Probe {
        let done = ScopedWaiter()
        var failure: String?
    }
    private var probe: Probe?
    private var canCheckObservation: NSKeyValueObservation?
    private var automaticChecksObservation: NSKeyValueObservation?
    private let unavailability: Unavailability?
    private let info: [String: Any]
    private var initialization: Task<Void, Never>?
    private var noticeWrite: Task<Void, Never>?

    override init() {
        let info = Bundle.main.infoDictionary ?? [:]
        self.unavailability = SoftwareUpdateState.resolveUnavailability(info: info)
        self.info = info
        super.init()
        initialization = Task { [weak self] in
            guard let self else { return }
            let notice = await SoftwareUpdateState.restoreNotice(
                info: self.info, isNewer: Self.isVersion)
            self.applyNotice(notice)
            self.startUpdater()
        }
    }

    private func startUpdater() {
        if unavailability == nil {
            let owner = UUID()
            updaterOwner = owner
            let driver = BodyUpdateUserDriver { [weak self] failure, shutdown in
                guard let self, self.updaterOwner == owner else { return }
                if shutdown { self.stopUpdater(failure: failure) }
                else { self.status.noticeFailure = failure }
            }
            let updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: driver, delegate: self)
            userDriver = driver
            self.updater = updater
            do { try updater.start() }
            catch { stopUpdater(failure: error.localizedDescription); return }
            canCheckObservation = updater.observe(
                \.canCheckForUpdates, options: [.initial, .new]
            ) { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.status.canCheckForUpdates = self.updater?.canCheckForUpdates == true
                }
            }
            status.canCheckForUpdates = updater.canCheckForUpdates
            automaticChecksObservation = updater.observe(
                \.automaticallyChecksForUpdates, options: [.initial, .new]
            ) { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.status.automaticChecksEnabled = self.updater?.automaticallyChecksForUpdates == true
                }
            }
            status.automaticChecksEnabled = updater.automaticallyChecksForUpdates
        }
    }

    private func stopUpdater(failure: String) {
        startupFailure = failure
        status.noticeFailure = failure
        status.canCheckForUpdates = false
        canCheckObservation?.invalidate()
        automaticChecksObservation?.invalidate()
        canCheckObservation = nil
        automaticChecksObservation = nil
        updater = nil
        userDriver = nil
        updaterOwner = nil
    }

    var updatesAreAvailable: Bool { unavailability == nil }

    var canCheckForUpdates: Bool {
        guard updatesAreAvailable else { return false }
        return status.canCheckForUpdates
    }

    var automaticChecksEnabled: Bool { updatesAreAvailable && status.automaticChecksEnabled }

    var settingsFeedSource: SoftwareUpdateSettingsFace.Source {
        .init(availableVersion: status.availableVersion)
    }

    var menuTitle: String {
        if let version = status.availableVersion {
            return "Update Available — \(version)…"
        }
        return updatesAreAvailable ? "Check for updates…" : "About software updates…"
    }

    var settingsDetail: String {
        let detail = Self.settingsDetail(for: unavailability, automaticChecksEnabled: automaticChecksEnabled)
        if let failure = status.noticeFailure { return failure + " " + detail }
        return detail
    }

    static func settingsDetail(for unavailability: Unavailability?, automaticChecksEnabled: Bool) -> String {
        guard let unavailability else {
            return automaticChecksEnabled
                ? "NativeAgent checks the signed release feed automatically. You can also check manually."
                : "Automatic update checks are off. You can still check the signed release feed manually."
        }
        return pageWords(for: unavailability)
    }

    static func pageWords(for unavailability: Unavailability) -> String {
        switch unavailability {
        case .feedNotPublished:
            "This copy has nowhere to look for new versions, so I can't update myself. "
                + "To get a newer version, download the latest release and drag it to Applications."
        case .notConfigured:
            "This copy of me was built from source, so I can't update myself. "
                + "To get a newer version, download the latest release and drag it to Applications."
        }
    }

    func checkForUpdates() {
        Task {
            await initialization?.value
            restartReleasedUpdater()
            showUpdateControl()
        }
    }

    private func restartReleasedUpdater() {
        guard updatesAreAvailable, updater == nil else { return }
        startupFailure = nil
        startUpdater()
    }

    private func showUpdateControl() {
        guard updatesAreAvailable, let updater else {
            presentUnavailableExplanation()
            return
        }
        updater.checkForUpdates()
    }

    func probeForUpdate() async -> (detail: String, refusal: (reason: String, detail: String)?) {
        await initialization?.value
        if let startupFailure { return ("", ("updater_unavailable", startupFailure)) }
        guard updatesAreAvailable, let updater else {
            let reason = unavailability ?? .notConfigured
            return ("", ("updates_unavailable", reason.message + " " + reason.detail))
        }
        guard probe == nil, !updater.sessionInProgress, updater.canCheckForUpdates else {
            return ("", ("check_running", "An update check is already running. Ask again in a minute."))
        }
        let response = Probe()
        probe = response
        updater.checkForUpdateInformation()
        let done = response.done
        await done.park()
        await noticeWrite?.value
        if Task.isCancelled {
            return ("", ("check_cancelled", "Stopped waiting for the update check; Sparkle still owns its result."))
        }
        let failure = response.failure
        if let failure {
            return ("", ("check_failed", "The update check failed: \(failure) Try again later."))
        }
        if let failure = status.noticeFailure {
            return ("", ("notice_unreadable", failure))
        }
        guard let version = status.availableVersion else {
            let installed = info["CFBundleShortVersionString"] as? String ?? "this version"
            return ("NativeAgent is up to date (\(installed)).", nil)
        }
        return ("NativeAgent \(version) is available. Only the user can install it, using \"\(menuTitle)\" in the app menu.", nil)
    }

    func request(_ command: UpdateCommand, presentation: BodyFacePresentation? = nil) async throws -> FaceActReply {
        await initialization?.value
        try Task.checkCancellation()
        switch command {
        case .check, .showAvailableUpdate:
            restartReleasedUpdater()
            if let presentation {
                if let startupFailure { throw PartCallError(code: "updater_start_failed", message: startupFailure) }
                guard updatesAreAvailable, let updater, let userDriver else {
                    throw PartCallError(code: "updates_unavailable", message: settingsDetail)
                }
                if try userDriver.bind(presentation, sessionInProgress: updater.sessionInProgress) {
                    try await userDriver.focus()
                } else {
                    updater.checkForUpdates()
                    try await userDriver.confirmPresentation()
                }
                return .acknowledged
            }
            showUpdateControl()
            return .acknowledged
        }
    }

    func interaction(operation: UUID, action: UpdateInteraction, renderer: UUID) throws -> FaceActReply {
        guard let userDriver else { throw PartCallError(code: "updates_unavailable", message: settingsDetail) }
        try userDriver.interact(operation: operation, action: action, renderer: renderer)
        return .acknowledged
    }

    func disconnect(renderer: UUID?) { userDriver?.disconnect(renderer: renderer) }

    private func presentUnavailableExplanation() {
        if let startupFailure {
            let alert = NSAlert()
            alert.messageText = "Software updates could not start"
            alert.informativeText = startupFailure
            alert.addButton(withTitle: "OK")
            Task { _ = try? await FaceNativePanel.confirm(alert, activate: true) }
            return
        }
        let reason = unavailability ?? .notConfigured
        let rawVersion = (info["CFBundleShortVersionString"] as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let version = rawVersion.isEmpty ? "this version" : rawVersion
        let releaseURL = Self.releasePageURL(in: info)

        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = reason.message
        alert.informativeText = "NativeAgent \(version)\n\n\(Self.pageWords(for: reason))"
        alert.addButton(withTitle: "OK")
        if releaseURL != nil { alert.addButton(withTitle: "Open Releases") }

        Task {
            if try await FaceNativePanel.confirm(alert, activate: true) == .alertSecondButtonReturn, let releaseURL {
                NSWorkspace.shared.open(releaseURL)
            }
        }
    }

    private static func isVersion(_ candidate: String, newerThan installed: String) -> Bool {
        SUStandardVersionComparator.default.compareVersion(
            candidate,
            toVersion: installed
        ) == .orderedDescending
    }

    private func storeNotice(_ offer: (version: String, build: String)?) {
        let previous = noticeWrite
        noticeWrite = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            self.applyNotice(await SoftwareUpdateState.storeNotice(
                offer, info: self.info, isNewer: Self.isVersion))
        }
    }

    private func applyNotice(_ notice: SoftwareUpdateState.NoticeState) {
        switch notice {
        case .available(let version):
            status.availableVersion = version
            status.noticeFailure = nil
        case .absent, .stale:
            status.availableVersion = nil
            status.noticeFailure = nil
        case .unreadable(let failure):
            status.availableVersion = nil
            status.noticeFailure = failure
        }
        if let startupFailure { status.noticeFailure = startupFailure }
    }

}

extension UpdateController: SPUUpdaterDelegate {
    func updater(
        _ updater: SPUUpdater,
        userDidMake choice: SPUUserUpdateChoice,
        forUpdate updateItem: SUAppcastItem,
        state: SPUUserUpdateState
    ) {
        if choice == .skip { storeNotice(nil) }
    }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        storeNotice((item.displayVersionString, item.versionString))
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
        storeNotice(nil)
    }

    func updater(
        _ updater: SPUUpdater,
        didFinishUpdateCycleFor updateCheck: SPUUpdateCheck,
        error: Error?
    ) {
        if updateCheck == .updateInformation, let probe {
            self.probe = nil
            let failure = error as NSError?
            let noUpdate = failure?.domain == SUSparkleErrorDomain && failure?.code == Int(SUError.noUpdateError.rawValue)
            probe.failure = noUpdate ? nil : failure?.localizedDescription
            probe.done.resume()
            return
        }
    }
}
