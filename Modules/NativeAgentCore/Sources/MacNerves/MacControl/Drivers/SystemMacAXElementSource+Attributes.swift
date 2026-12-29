import AppKit
import ApplicationServices
import CoreFoundation
import Darwin
import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `SystemMacAXElementSource+Attributes.swift` | Checked AX attributes, topology, masking and disclosure protection; an element that has no enabled attribute at all is enabled; a web area is read with its address |

extension SystemMacAXElementSource {
    public func settableAttributes(of ref: MacAXElementRef, context: MacOperationContext) -> [String] {
        guard let element = element(ref) else { return [] }
        return [kAXValueAttribute, kAXFocusedAttribute, kAXSelectedAttribute].filter { attribute in
            guard MacAXAttributeRead.prepare(element, context: context) else { return false }
            defer { if context.readDeadline != nil { _ = AXUIElementSetMessagingTimeout(element, 0) } }
            var settable = DarwinBoolean(false)
            return unsafe AXUIElementIsAttributeSettable(element, attribute as CFString, &settable) == .success
                && settable.boolValue
        }
    }
    public func attributes(of ref: MacAXElementRef, context: MacOperationContext) -> MacAXAttributes? {
        do { return try checkedAttributes(of: ref, context: context) }
        catch { MacAXAttributeRead.failed(error, context: context); return nil }
    }
    public func checkedAttributes(of ref: MacAXElementRef, context: MacOperationContext) throws -> MacAXAttributes {
        try MacAXAttributeRead.checked(context: context) { context in
            do { return try readAttributes(of: ref, context: context) }
            catch { MacAXAttributeRead.failed(error, context: context); throw error }
        }
    }
    private static let protectedContentAttribute = NSAccessibility.Attribute.containsProtectedContent.rawValue
    private static let queryPathKeys = [kAXDocumentAttribute, kAXFilenameAttribute, kAXURLAttribute]
    private static let queryProtectionKeys = [protectedContentAttribute] + queryPathKeys
    private static let queryTextKeys = [kAXDescriptionAttribute, "AXLabel", kAXHelpAttribute,
                                        kAXPlaceholderValueAttribute, kAXRoleDescriptionAttribute, kAXIdentifierAttribute]

    private static func checkQueryProtection(_ values: MacAXAttributeRead.Values, role: String,
                                             retainFrameOf element: AXUIElement?, context: MacOperationContext) throws {
        let subrole: String?, protected: Bool?
        do {
            subrole = try MacAXAttributeRead.string(values[kAXSubroleAttribute], attribute: kAXSubroleAttribute)
            protected = try MacAXAttributeRead.boolean(values[protectedContentAttribute], attribute: protectedContentAttribute)
        } catch { throw MacAccessibilityReader.StrictReadCut.protectionUnknown }
        let secureRole = MacActClosedLoop.isSecureField(role: role, subrole: subrole)
        guard secureRole || protected != nil else { throw MacAccessibilityReader.StrictReadCut.protectionUnknown }
        do {
            if let title = try MacAXAttributeRead.string(values[kAXTitleAttribute], attribute: kAXTitleAttribute),
               try MacScreenViewTextRedaction.protectedPath(title, dataRoot: context.dataRoot) {
                throw MacAccessibilityReader.StrictReadCut.protectedContent
            }
            for key in queryPathKeys {
                guard let raw = try values[key] else { continue }
                if let url = raw as? URL {
                    if url.isFileURL, try MacScreenViewTextRedaction.protectedPath(url.absoluteString, dataRoot: context.dataRoot) {
                        throw MacAccessibilityReader.StrictReadCut.protectedContent
                    }
                } else if let text = raw as? String {
                    let path = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if try MacScreenViewTextRedaction.protectedPath(path, dataRoot: context.dataRoot) {
                        throw MacAccessibilityReader.StrictReadCut.protectedContent
                    }
                    if key != kAXURLAttribute, !path.hasPrefix("/"), !path.hasPrefix("~/"), URL(string: path)?.scheme == nil {
                        throw MacAccessibilityReader.StrictReadCut.protectionUnknown
                    }
                } else {
                    throw MacAccessibilityReader.StrictReadCut.protectionUnknown
                }
            }
            guard secureRole || protected == true else { return }
            guard let element else { throw MacAccessibilityReader.StrictReadCut.protectedContent }
            let text = try queryTextKeys.map { try MacAXAttributeRead.string(values[$0], attribute: $0) }
            if try ([role, subrole] + text).compactMap({ $0 }).contains(where: {
                try MacScreenViewTextRedaction.protectedPath($0, dataRoot: context.dataRoot)
            }) {
                throw MacAccessibilityReader.StrictReadCut.protectedContent
            }
            guard values.gaps?.values.isEmpty != false,
                  let frame = try MacAXAttributeRead.checkedFrame(element, context: context), frame.w > 0, frame.h > 0 else {
                throw MacAccessibilityReader.StrictReadCut.protectionUnknown
            }
            var attributes = MacAXAttributes(role: role, frame: frame)
            attributes.queryFields = ["redacted": .bool(true)]
            throw MacAccessibilityReader.StrictReadCut.secureField(attributes)
        } catch let cut as MacAccessibilityReader.StrictReadCut {
            throw cut
        } catch where secureRole || protected == true {
            try Task.checkCancellation()
            throw MacAccessibilityReader.StrictReadCut.protectionUnknown
        }
    }

    private static func checkQueryElement(_ element: AXUIElement, pid: Int32, retainSecureField: Bool = false,
                                         context: MacOperationContext) throws {
        var owner: pid_t = 0
        guard unsafe AXUIElementGetPid(element, &owner) == .success, owner == pid else {
            throw MacAccessibilityReader.StrictReadCut.protectionUnknown
        }
        let keys = [kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute] + queryProtectionKeys
            + (retainSecureField ? queryTextKeys : [])
        let checked = try MacAXAttributeRead.checkedBatch(element, keys, context: context)
        guard let role = try MacAXAttributeRead.string(checked[kAXRoleAttribute], attribute: kAXRoleAttribute) else {
            throw MacAccessibilityReader.StrictReadCut.protectionUnknown
        }
        try checkQueryProtection(checked, role: role, retainFrameOf: retainSecureField ? element : nil, context: context)
    }

    func checkedQueryAttributes(of ref: MacAXElementRef, pid: Int32, context: MacOperationContext) throws -> MacAXAttributes {
        guard let element = element(ref) else { throw MacAccessibilityReader.StrictReadCut.protectionUnknown }
        return try MacAXAttributeRead.node(context: context) { context in
            try Self.checkQueryElement(element, pid: pid, retainSecureField: true, context: context)
            return try readAttributes(of: ref, queryPID: pid, context: context)
        }
    }

    private func readAttributes(of ref: MacAXElementRef, masking: Bool = false, queryPID: Int32? = nil,
                                context: MacOperationContext) throws -> MacAXAttributes {
        guard let element = element(ref) else {
            throw MacAccessibilityReader.NativeReadFailure(detail: "Accessibility element reference is unavailable.")
        }
        return try MacAXAttributeRead.collectingAttributeGaps(context: context) { gaps, context in
            var keys = [kAXRoleAttribute, kAXEnabledAttribute] + MacAXAttributeRead.labelAttributes
                + [kAXValueAttribute] + (masking ? [] : [kAXSelectedAttribute, kAXSelectedTextRangeAttribute, "AXARIALive",
                    kAXIdentifierAttribute, kAXMenuItemCmdCharAttribute, kAXMenuItemCmdModifiersAttribute, kAXHiddenAttribute, kAXMenuItemPrimaryUIElementAttribute])
            if queryPID != nil { keys += [kAXFocusedAttribute] + Self.queryProtectionKeys }
            let metadata = try MacAXAttributeRead.checkedBatch(element, keys, context: context, gaps: gaps)
            guard let role = try MacAXAttributeRead.string(metadata[kAXRoleAttribute], attribute: kAXRoleAttribute) else {
                throw MacAccessibilityReader.NativeReadFailure(detail: "The element exposes no AXRole (unsupported or no value).")
            }
            let checkRelated: ((AXUIElement, MacOperationContext) throws -> Void)? = queryPID.map { pid in
                { try Self.checkQueryElement($0, pid: pid, context: $1) }
            }
            if queryPID != nil { try Self.checkQueryProtection(metadata, role: role, retainFrameOf: element, context: context) }
            let names = try MacAXAttributeRead.readLabel(element, role: role, values: metadata, context: context,
                prepare: prepareForRead, checkRelated: checkRelated)
            let needsRange = !masking && MacAXAttributeRead.placeholderRoles.contains(role)
            let rawValue = try MacAXAttributeRead.valueReadable(role: role, context: context) ? metadata[kAXValueAttribute] : nil
            let content = metadata
            let liveSetting = try !masking && role == "AXGroup" ? MacAXAttributeRead.string(metadata["AXARIALive"], attribute: "AXARIALive") : nil
            let textValue = (rawValue as? String).flatMap { $0.isEmpty ? nil : $0 }
            let state = MacAXAttributeRead.valueState(rawValue, role: role)
            let value = role == "AXHeading" ? textValue : state == nil ? rawValue.flatMap(Self.stringifiedValue) : nil
            let enabled = try MacAXAttributeRead.boolean(metadata[kAXEnabledAttribute], attribute: kAXEnabledAttribute)
                ?? (metadata.unsupported(kAXEnabledAttribute) ? true : nil)
            let actions = try MacAXAttributeRead.observationActions(element, context: context)
            if masking {
                return MacAXAttributes(role: role, subrole: names.subrole, title: names.identity, value: value, enabled: enabled, frame: names.frame,
                                       actions: actions.names, actionsUnreadable: actions.unreadable, attributeGaps: gaps.values)
            }
            let isHiddenMenuItem = try hiddenMenuItem(element, role: role, metadata: metadata)
            let menuCommandKey: String? = try role == "AXMenuItem" ? {
                let identifier = try MacAXAttributeRead.string(metadata[kAXIdentifierAttribute], attribute: kAXIdentifierAttribute) ?? ""
                let key = try MacAXAttributeRead.string(metadata[kAXMenuItemCmdCharAttribute], attribute: kAXMenuItemCmdCharAttribute) ?? ""
                if key.isEmpty { return identifier.isEmpty ? nil : identifier }
                guard let modifiers = try metadata[kAXMenuItemCmdModifiersAttribute] as? NSNumber else {
                    return nil
                }
                return identifier + "|" + key + "|" + modifiers.stringValue
            }() : nil
            let list = MacAXAttributeRead.listReading(element, role: role, context: context)
            var attributes = MacAXAttributes(
                role: role,
                subrole: names.subrole,
                title: names.identity,
                value: value,
                enabled: enabled,
                selected: try MacAXAttributeRead.boolean(metadata[kAXSelectedAttribute], attribute: kAXSelectedAttribute),
                frame: names.frame,
                actions: actions.names,
                actionsUnreadable: actions.unreadable,
                placeholder: MacAXAttributeRead.placeholderRoles.contains(role)
                    ? names.placeholder : nil,
                selectionRange: try needsRange ? MacAXAttributeRead.textRange(content[kAXSelectedTextRangeAttribute]) : nil,
                state: state,
                liveRegion: (liveSetting.map { $0 != "off" } ?? false)
                    || ["AXApplicationStatus", "AXApplicationAlert"].contains(
                        names.subrole ?? role),
                valueIsHelp: textValue.map { $0 == names.help } ?? false,
                titleIsHelp: names.identity != names.display,
                displayTitle: names.display,
                listSummary: list.summary,
                isHiddenMenuItem: isHiddenMenuItem,
                menuCommandKey: menuCommandKey,
                attributeGaps: gaps.values,
                labelUnreadable: names.unreadable
            )
            attributes.listRead = list.children
            if role == "AXWebArea", queryPID == nil {
                attributes.address = MacWindowPage.address(try? MacAXAttributeRead.checkedRaw(element, kAXURLAttribute, context: context))
            }
            if queryPID != nil {
                var fields: [String: JSONValue] = [:]
                for (key, attribute) in [("description", kAXDescriptionAttribute), ("help", kAXHelpAttribute),
                                         ("identifier", kAXIdentifierAttribute), ("placeholder", kAXPlaceholderValueAttribute)] {
                    fields[key] = try MacAXAttributeRead.string(metadata[attribute], attribute: attribute).map(JSONValue.string)
                }
                fields["focused"] = try MacAXAttributeRead.boolean(metadata[kAXFocusedAttribute], attribute: kAXFocusedAttribute).map(JSONValue.bool)
                if names.identity != names.caption { fields["title"] = names.identity.map(JSONValue.string) }
                let roleDescription = try MacAXAttributeRead.string(metadata[kAXRoleDescriptionAttribute], attribute: kAXRoleDescriptionAttribute)
                let text = [names.identity, names.display, names.caption, attributes.value, attributes.role, attributes.subrole]
                    + fields.values.map(\.stringValue)
                guard gaps.values.isEmpty, !names.unreadable else { throw MacAccessibilityReader.StrictReadCut.protectionUnknown }
                guard try text.compactMap({ $0 }).allSatisfy({ try !MacScreenViewTextRedaction.protectedPath($0, dataRoot: context.dataRoot) }),
                    !MacScreenViewTextRedaction.strictSecretField(attributes,
                    fieldHints: [roleDescription, fields["identifier"]?.stringValue, names.caption]) else {
                    throw MacAccessibilityReader.StrictReadCut.protectedContent
                }
                attributes.queryFields = fields
            }
            return attributes
        }
    }
    package func topologyAttributes(of ref: MacAXElementRef, context: MacOperationContext) -> MacAXAttributes? {
        try? checkedTopologyAttributes(of: ref, context: context)
    }
    package func checkedTopologyAttributes(of ref: MacAXElementRef, context: MacOperationContext) throws -> MacAXAttributes {
        try MacAXAttributeRead.node(context: context) { context in try readTopologyAttributes(of: ref, context: context) }
    }
    private func readTopologyAttributes(of ref: MacAXElementRef, context: MacOperationContext) throws -> MacAXAttributes {
        guard let element = element(ref) else {
            throw MacAccessibilityReader.NativeReadFailure(detail: "The native AX element reference is unavailable.")
        }
        let metadata = try MacAXAttributeRead.checkedBatch(element, [kAXRoleAttribute, kAXSubroleAttribute, kAXHiddenAttribute, kAXMenuItemPrimaryUIElementAttribute], context: context)
        guard let role = try MacAXAttributeRead.string(metadata[kAXRoleAttribute], attribute: kAXRoleAttribute) else {
            throw MacAccessibilityReader.NativeReadFailure(detail: "The element exposes no AXRole (unsupported or no value).")
        }
        return MacAXAttributes(role: role, subrole: try MacAXAttributeRead.string(metadata[kAXSubroleAttribute], attribute: kAXSubroleAttribute),
            isHiddenMenuItem: try hiddenMenuItem(element, role: role, metadata: metadata))
    }
    private func hiddenMenuItem(_ element: AXUIElement, role: String, metadata: MacAXAttributeRead.Values) throws -> Bool {
        guard role == "AXMenuItem" || role == "AXMenuBarItem" else { return false }
        let primary = try role == "AXMenuItem" ? metadata[kAXMenuItemPrimaryUIElementAttribute] : nil
        if let primary, CFGetTypeID(primary) != AXUIElementGetTypeID() {
            throw MacAccessibilityReader.NativeReadFailure(detail: "Accessibility \(kAXMenuItemPrimaryUIElementAttribute) returned a non-element value.")
        }
        return try MacAXAttributeRead.boolean(metadata[kAXHiddenAttribute], attribute: kAXHiddenAttribute) == true
            || primary.map { !CFEqual($0, element) } == true
    }
    public func checkedMaskingAttributes(of ref: MacAXElementRef, context: MacOperationContext) throws -> MacAXAttributes {
        try MacAXAttributeRead.checked(context: context) { context in
            do { return try readAttributes(of: ref, masking: true, context: context) }
            catch {
                let failure = MacAccessibilityReader.NativeReadFailure(
                    detail: "Secret masking element \(ref.id): \(error.localizedDescription)")
                MacAXAttributeRead.failed(failure, context: context)
                throw failure
            }
        }
    }
}
