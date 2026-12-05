import AppKit
import ApplicationServices
import CoreFoundation
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `SwiftNativeMacControl+AnchoredAXSnapshot.swift` | Anchored AX snapshots and renderer-ready observation |

extension SwiftNativeMacControl {
    func lookSnapshot(
        limits: MacAXLimits,
        scope: MacLookScope = .page,
        anchorPid: Int32? = nil,
        anchorWindow: MacAXWindowIdentity? = nil,
        completeWindow: Bool = false,
        section: String? = nil,
        context: MacOperationContext
    ) async -> (read: MacAXRead?, seam: [String: JSONValue], anchor: MacAnchoredRead?) {
        let seam: [String: JSONValue] = [
            "chromium_family": .bool(false),
            "enhanced_ax_set": .bool(false),
            "rewalked": .bool(false),
        ]
        // Resolve the app before walking; Chromium’s AXWebArea appears only after activation.
        let pid = anchorPid ?? anchorWindow?.pid ?? accessibilitySource(context: context).frontmostApp()?.processIdentifier
        if PersonOnlyWindows.isOwnProcess(pid) { return (nil, seam, .selfProcess) }
        let app = pid.flatMap { accessibilitySource(context: context).appInfo(pid: $0) }
        let chromium: Bool
        do { chromium = try MacChromiumAccessibility.looksChromium(bundleId: app?.bundleIdentifier, pid: pid) }
        catch { return (nil, seam, .rendererUnavailable(error.localizedDescription)) }
        var rendererEvents: MacAppSourceEvents?
        var observationError: Error?
        defer { rendererEvents?.cancel() }
        let opening = await beginLookSnapshot(limits: limits, scope: scope, pid: pid, anchorWindow: anchorWindow,
            anchored: anchorPid != nil || anchorWindow != nil, completeWindow: completeWindow, section: section,
            chromium: chromium, seam: seam, context: context)
        switch opening {
        case .done(let result): return result
        case .renderer(let pid, let rendererWindow, let seam, let result):
            if scope == .chrome { return result }
            if rendererReady(result, context: context) { return readyLookSnapshot(result, context: context) }
            if context.readDeadline.map({ Date() >= $0 }) == true {
                return unavailableLookSnapshot(result, "time_budget", "partial: budget reached; this is only the accessibility content read so far.")
            }
            if rendererEvents == nil {
                // Renderer notifications may become available only after activation; finish registration and reread to close that race.
                do { rendererEvents = try MacAppSourceEvents(pid: pid, context: context) }
                catch { observationError = error }
            }
            guard let rendererEvents else {
                return unavailableLookSnapshot(result, "observation_unavailable",
                    """
                        The renderer's content could not be awaited because app accessibility notifications are unavailable: \
                        \(observationError?.localizedDescription ?? "no observer").
                        """)
            }
            return await waitForLookRenderer(rendererEvents, result: result, seam: seam, limits: limits, scope: scope,
                pid: pid, rendererWindow: rendererWindow, completeWindow: completeWindow, section: section, context: context)
        }
    }

    private typealias LookSnapshotResult = (read: MacAXRead?, seam: [String: JSONValue], anchor: MacAnchoredRead?)

    private enum LookSnapshotOpening {
        case done(LookSnapshotResult)
        case renderer(pid: Int32, window: MacAXWindowIdentity?, seam: [String: JSONValue], result: LookSnapshotResult)
    }

    private func beginLookSnapshot(
        limits: MacAXLimits, scope: MacLookScope, pid: Int32?, anchorWindow: MacAXWindowIdentity?,
        anchored: Bool, completeWindow: Bool, section: String?, chromium: Bool, seam: [String: JSONValue], context: MacOperationContext
    ) async -> LookSnapshotOpening {
        var seam = seam
        if accessibilitySource(context: context) is SystemMacAXElementSource, let pid {
            do { try await SystemMacAXElementSource.prepareRenderer(pid: pid, context: context) }
            catch {
                seam["renderer_activation"] = .object(MacChromiumAccessibilityState.shared.evidence(pid: pid))
                seam["renderer_wait_note"] = .string(error.localizedDescription)
                return .done((nil, seam, .rendererUnavailable(error.localizedDescription)))
            }
            let evidence = MacChromiumAccessibilityState.shared.evidence(pid: pid)
            seam["renderer_activation"] = context.observationMode == .passive
                ? .object(["status": .string("passive_unchanged")]) : .object(evidence)
            seam["enhanced_ax_set"] = .bool(evidence["status"] == .string("enabled"))
            if chromium {
                seam["chromium_family"] = .bool(true)
                seam["complete_window"] = .bool(true)
            }
        }
        let firstAnchor = anchoredSnapshot(
            limits: limits, pid: pid, window: anchorWindow, complete: completeWindow || chromium, section: section, context: context
        )
        if accessibilitySource(context: context) is SystemMacAXElementSource, let pid, context.observationMode != .passive {
            seam["renderer_activation"] = .object(MacChromiumAccessibilityState.shared.evidence(pid: pid))
        }
        if case .selfProcess = firstAnchor { return .done((nil, seam, firstAnchor)) }
        if case .rendererUnavailable = firstAnchor { return .done((nil, seam, firstAnchor)) }
        let read: MacAXRead? = {
            if case .read(let hit) = firstAnchor { return hit }
            return nil
        }()
        let anchorFailure: MacAnchoredRead? = {
            guard anchored else { return nil }
            if case .read = firstAnchor { return nil }
            return firstAnchor
        }()
        if anchorFailure != nil { return .done((nil, seam, anchorFailure)) }
        // Only live sources have app elements to activate; unavailable sources cannot claim preparation ran.
        guard accessibilitySource(context: context) is SystemMacAXElementSource else {
            return .done(scopeLookSnapshot((read, seam), limits: limits, scope: scope, completeWindow: completeWindow, context: context))
        }
        // Minimized windows may expose empty shells rather than readable content.
        if let read, let source = accessibilitySource(context: context) as? SystemMacAXElementSource,
           let window = source.element(read.root),
           MacAXAttributeRead.copyBool(window, kAXMinimizedAttribute, context: context) == true {
            seam["window_minimized"] = .bool(true)
            return .done((read, seam, nil))
        }
        guard let pid, chromium else {
            return .done(scopeLookSnapshot((read, seam), limits: limits, scope: scope, completeWindow: completeWindow, context: context))
        }
        let rendererWindow = read?.windowIdentity
        let result = scopeLookSnapshot((read, seam), limits: limits, scope: scope, completeWindow: completeWindow, context: context)
        return .renderer(pid: pid, window: rendererWindow, seam: seam, result: result)
    }

    /// Page-first descent works on any source; only enhanced-AX activation requires a live app.
    private func scopeLookSnapshot(
        _ candidate: (read: MacAXRead?, seam: [String: JSONValue]), limits: MacAXLimits, scope: MacLookScope,
        completeWindow: Bool, context: MacOperationContext
    ) -> LookSnapshotResult {
        guard let value = candidate.read else { return (nil, candidate.seam, nil) }
        let outcome: (read: MacAXRead, seam: [String: JSONValue])
        do { outcome = try pageScoped(value, limits: limits, scope: scope, completeWindow: completeWindow, context: context) }
        catch { return (nil, candidate.seam, .rendererUnavailable(error.localizedDescription)) }
        var merged = candidate.seam
        for (key, item) in outcome.seam { merged[key] = item }
        return (outcome.read, merged, nil)
    }

    private func rendererReady(_ inspected: LookSnapshotResult, context: MacOperationContext) -> Bool {
        guard let read = inspected.read else { return false }
        let areas = read.snapshot.nodes.filter { $0.attributes.role == "AXWebArea" }
        // Native Chromium windows have no renderer to await.
        guard !areas.isEmpty else { return true }
        // Each renderer owns readiness; a ready sidebar cannot certify a hollow sibling, and loaded blank documents remain valid.
        guard let source = accessibilitySource(context: context) as? SystemMacAXElementSource else { return false }
        return areas.allSatisfy { area in
            if read.snapshot.nodes.contains(where: { node in
                node.path.count > area.path.count && node.path.starts(with: area.path)
                    && [node.attributes.title, node.attributes.value].contains {
                        !($0?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                    }
            }) { return true }
            guard let ref = area.element else { return false }
            let state: (loaded: Bool?, busy: Bool?) = MacAXExecutionLane.sync {
                guard let element = source.element(ref) else { return (nil, nil) }
                return (MacAXAttributeRead.copyBool(element, "AXLoaded", context: context),
                        MacAXAttributeRead.copyBool(element, kAXElementBusyAttribute, context: context))
            }
            return state.loaded == true && state.busy != true
        }
    }

    // Track renderer-local growth by live identity, excluding chrome, loading titles and rearrangements; sibling shrinkage cannot hide growth.
    private func rendererContent(
        _ inspected: LookSnapshotResult, context: MacOperationContext
    ) -> [(element: AXUIElement, nodes: Int, textBytes: Int)] {
        guard let read = inspected.read,
              let source = accessibilitySource(context: context) as? SystemMacAXElementSource else { return [] }
        let areas = read.snapshot.nodes.filter { $0.attributes.role == "AXWebArea" }
        var content: [(element: AXUIElement, nodes: Int, textBytes: Int)] = []
        for area in areas {
            guard let ref = area.element,
                  let element = MacAXExecutionLane.sync({ source.element(ref) }) else { continue }
            let descendants = read.snapshot.nodes.filter {
                $0.path.count > area.path.count && $0.path.starts(with: area.path)
            }
            let textBytes = descendants.reduce(0) { total, node in
                total + (node.attributes.title?.trimmingCharacters(in: .whitespacesAndNewlines).utf8.count ?? 0)
                    + (node.attributes.value?.trimmingCharacters(in: .whitespacesAndNewlines).utf8.count ?? 0)
            }
            content.append((element, descendants.count, textBytes))
        }
        return content
    }

    // Readiness and returned pages need the same complete window walk, not shallow counts of empty groups.
    private func readyLookSnapshot(_ ready: LookSnapshotResult, context: MacOperationContext) -> LookSnapshotResult {
        guard let read = ready.read else { return ready }
        if !MacChromiumAccessibility.hasWebArea(read.snapshot) {
            // No observed renderer is not proof of a loaded document; report shell boundaries while leaving native windows immediate.
            var native = ready
            native.seam["enhanced_ax_content"] = .string("no_renderer_tree")
            if context.observationMode == .passive, native.seam["enhanced_ax_set"] != .bool(true) {
                native.seam["renderer_wait_note"] = .string(
                    "raw view · passive observation · Renderer accessibility is not enabled; observation waits for the app's exposed content.")
            }
            return native
        }
        var settled = ready
        settled.seam["enhanced_ax_content"] = .string("available")
        if settled.seam["scope_reason"] == .string("enhanced_ax_pending") {
            settled.seam.removeValue(forKey: "scope_reason")
            settled.seam.removeValue(forKey: "scope_note")
        }
        return settled
    }

    private func unavailableLookSnapshot(_ result: LookSnapshotResult, _ status: String, _ note: String) -> LookSnapshotResult {
        var reported = result
        reported.seam["renderer_wait"] = .string(status)
        reported.seam["enhanced_ax_content"] = .string(status)
        reported.seam["scope_reason"] = .string("enhanced_ax_" + status)
        reported.seam["scope_note"] = .string(note)
        reported.seam["renderer_wait_note"] = .string("raw view · accessibility · " + note)
        return reported
    }

    private func waitForLookRenderer(
        _ rendererEvents: MacAppSourceEvents, result: LookSnapshotResult, seam: [String: JSONValue],
        limits: MacAXLimits, scope: MacLookScope, pid: Int32, rendererWindow: MacAXWindowIdentity?,
        completeWindow: Bool, section: String?, context: MacOperationContext
    ) async -> LookSnapshotResult {
        var result = result
        var previousContent = rendererContent(result, context: context)
        rendererEvents.watchContentStall(seconds: MacChromiumAccessibility.rendererStallSeconds, context: context)
        return await withTaskCancellationHandler {
            do {
                // Registration yields; its immediate reread closes the install race before callbacks or stall expiry drive further reads.
                for try await _ in rendererEvents.stream {
                    try Task.checkCancellation()
                    result.seam["ax_watch_coverage"] = rendererEvents.coverage
                    if context.readDeadline.map({ Date() >= $0 }) == true {
                        return unavailableLookSnapshot(result, "time_budget", "partial: budget reached; this is only the accessibility content read so far.")
                    }
                    let changedAnchor = anchoredSnapshot(
                        limits: limits, pid: pid, window: rendererWindow, complete: true, section: section, context: context
                    )
                    guard case .read(let changed) = changedAnchor else { return (nil, seam, changedAnchor) }
                    result = scopeLookSnapshot((changed, seam), limits: limits, scope: scope, completeWindow: completeWindow, context: context)
                    result.seam["ax_watch_coverage"] = rendererEvents.coverage
                    if rendererReady(result, context: context) { return readyLookSnapshot(result, context: context) }
                    let content = rendererContent(result, context: context)
                    let grew = MacAXExecutionLane.sync {
                        content.contains { current in
                            guard let previous = previousContent.first(where: { CFEqual($0.element, current.element) }) else {
                                return current.nodes > 0 || current.textBytes > 0
                            }
                            return current.nodes > previous.nodes || current.textBytes > previous.textBytes
                        }
                    }
                    previousContent = content
                    if grew {
                        rendererEvents.noteContentGrowth()
                    }
                    if rendererEvents.contentStalled {
                        return unavailableLookSnapshot(result, "stalled",
                            """
                                The renderer did not expose ready content and its accessibility subtree gained no nodes or text for \
                                \(Int(MacChromiumAccessibility.rendererStallSeconds)) seconds. This is its current accessibility tree.
                                """)
                    }
                }
                throw CancellationError()
            } catch is CancellationError {
                return unavailableLookSnapshot(result, "cancelled", "The renderer read was cancelled before ready content arrived. This is its current accessibility tree.")
            } catch {
                return unavailableLookSnapshot(result, "observation_unavailable",
                    """
                        The renderer's accessibility observation stopped before ready content arrived: \(error.localizedDescription). This is its current \
                        accessibility tree.
                        """)
            }
        } onCancel: {
            rendererEvents.cancel()
        }
    }
}
