import DeskCore
import Foundation
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ConversationPanes+Keep.swift` | The user's Keep, refused by the one eligibility the lever and the pane's words use too (a failing face, or a resolved face that shows any source, binds included; only a live pane admits one): the pane becomes a part of the same id through the ability save and keep doors with the tap's authority (a fixed face its packet with its current values and only the reads its compositions' binds name, so those binds stay live while seen and a face that binds none keeps no reads; code the same face(input) and reads, its controls and reads declaration in the notebook, live while seen), and the kept page opens where the pane was |

extension ConversationPanes {
    static let partCode = """
        function run(input) {
            if (input.pane_packet && typeof input.pane_packet === "object") {
                host.state.set(input.pane_packet);
                return {status: "ok", effects: "occurred"};
            }
            const packet = host.state.get();
            if (!packet || typeof packet !== "object" || !packet.face || !Array.isArray(packet.face.sections))
                throw new Error("This page holds no packet.");
            let changed = false;
            const visit = (rows) => {
                for (const row of Array.isArray(rows) ? rows : []) {
                    if (!row || typeof row !== "object") continue;
                    const control = row.control;
                    if (row.id === input.pane_row && control && typeof control === "object") {
                        if ("on" in control) control.on = input.value === true;
                        else if ("options" in control) control.selected = String(input.value);
                        else if ("text" in control) control.text = String(input.value);
                        else if (control.number && typeof control.number === "object") control.number.value = Number(input.value);
                        else if ("date" in control) control.date = String(input.value);
                        changed = true;
                    }
                    visit(row.rows);
                }
            };
            for (const section of packet.face.sections) {
                if (!section || typeof section !== "object") continue;
                if (typeof input.pane_row === "string") visit(section.rows);
                const block = section.block;
                if (typeof input.pane_form === "string" && block && block.key === input.pane_form && Array.isArray(block.fields)) {
                    for (const field of block.fields) {
                        if (!field || field.id === "pane_form" || !Object.prototype.hasOwnProperty.call(input, field.id)) continue;
                        field.value = input[field.id];
                        changed = true;
                    }
                }
            }
            if (!changed) return {status: "ok", effects: "none"};
            host.state.set(packet);
            return {status: "ok", effects: "occurred"};
        }

        function face(input) {
            return input.face;
        }
        """

    static func livePartCode(_ code: String) -> String {
        """
        function face(input) {
            if (!paneFace) throw new Error("The pane's code defines no function face(input).");
            const drawn = paneFace(input);
            if (!drawn || typeof drawn !== "object" || !Array.isArray(drawn.sections)) return drawn;
            if (typeof input.title === "string" && typeof drawn.title !== "string") drawn.title = input.title;
            const controls = input.controls && typeof input.controls === "object" ? input.controls : {};
            const held = (key) => Object.prototype.hasOwnProperty.call(controls, key);
            const visit = (rows) => {
                for (const row of Array.isArray(rows) ? rows : []) {
                    if (!row || typeof row !== "object") continue;
                    const control = row.control;
                    if (control && typeof control === "object" && held(row.id)) {
                        const value = controls[row.id];
                        if ("on" in control) control.on = value === true;
                        else if ("options" in control) control.selected = String(value);
                        else if ("text" in control) control.text = String(value);
                        else if (control.number && typeof control.number === "object") control.number.value = Number(value);
                        else if ("date" in control) control.date = String(value);
                    }
                    visit(row.rows);
                }
            };
            for (const section of drawn.sections) {
                if (!section || typeof section !== "object") continue;
                visit(section.rows);
                const block = section.block;
                const values = block && typeof block.key === "string" && held(block.key) ? controls[block.key] : null;
                if (values && typeof values === "object" && Array.isArray(block.fields)) {
                    for (const field of block.fields) {
                        if (field && Object.prototype.hasOwnProperty.call(values, field.id)) field.value = values[field.id];
                    }
                }
            }
            return drawn;
        }

        function run(input) {
            if (input.pane_packet && typeof input.pane_packet === "object") {
                host.state.set(input.pane_packet);
                return {status: "ok", effects: "occurred"};
            }
            const packet = host.state.get();
            if (!packet || typeof packet !== "object") throw new Error("This page holds no packet.");
            const controls = packet.controls && typeof packet.controls === "object" ? packet.controls : {};
            if (typeof input.pane_row === "string") controls[input.pane_row] = input.value;
            else if (typeof input.pane_form === "string") {
                const values = {};
                for (const key of Object.keys(input)) if (key !== "pane_form") values[key] = input[key];
                controls[input.pane_form] = values;
            } else return {status: "ok", effects: "none"};
            packet.controls = controls;
            host.state.set(packet);
            return {status: "ok", effects: "occurred"};
        }

        const paneShown = face;
        const paneFace = (function () {
        \(code)
        ;return typeof face === "function" && face !== paneShown ? face : null;
        })();
        """
    }

    func keep(_ pane: Pane, tap: PartFaces.Tap, engine: NativeAgentEngine) async throws -> FaceActOutcome {
        if let unkept = Self.unkept(pane) {
            throw PartCallError(code: unkept.code, message: "This pane is not kept: " + unkept.why + "; it stays a pane. Nothing was kept.")
        }
        let tools = engine.tools
        let code: String
        if case .code(let source) = pane.face { code = Self.livePartCode(source) } else { code = Self.partCode }
        let save = PartFace.Call("ability.save", [
            "id": .string(pane.id), "name": .string(pane.title),
            "description": .string("The page \u{201C}\(pane.title)\u{201D}, kept from a pane in a conversation."),
            "code": .string(code),
            "face": .object(["page": .string(pane.id), "projection": .bool(true)]),
            "reach": .object(["capabilities": .array([])]),
            "create_only": .bool(true),
        ])
        let saved = try await tools.personTap(save, tap)
        guard saved.failure == nil, saved.accepted else { return saved }
        guard let record = try await tools.listAuthored().first(where: { $0.id == pane.id }) else {
            throw PartCallError(code: "keep_unconfirmed", message: "\(pane.title) was saved, but reading it back did not find it.")
        }
        if record.status != "active" || record.candidateDigest != nil {
            var args: [String: PartFace.Value] = ["id": .string(pane.id)]
            if let digest = record.reviewedKeepDigest { args["version"] = .string(digest) }
            let kept = try await tools.personTap(.init("ability.keep", args), tap)
            guard kept.failure == nil, kept.accepted else { return kept }
        }
        let still = current(pane.session, pane.id).flatMap { $0.instanceID == pane.instanceID ? $0 : nil }
        let held = still ?? pane
        let keyed = Self.keyed(held.packet, action: "authored." + pane.id)
        let packet: JSONValue
        if case .code = held.face {
            var notebook: [String: JSONValue] = ["controls": .object(held.controls), "reads": LiveFaces.Read.json(held.reads),
                                                 "title": .string(pane.title)]
            notebook["keys"] = keyed.objectValue?["keys"]
            packet = .object(notebook)
        } else {
            let named = (try? PartFace.decode(held.packet.objectValue?["face"] ?? .null))?.boundReads ?? []
            let used = held.reads.filter { named.contains($0.key) }
            if !used.isEmpty, case .object(var fixed) = Self.titled(keyed, pane.title) {
                fixed["reads"] = LiveFaces.Read.json(used)
                packet = .object(fixed)
            } else { packet = Self.titled(keyed, pane.title) }
        }
        let filled = try await tools.personTap(.init("authored." + pane.id, ["pane_packet": PartFace.Value(packet)]), tap)
        guard filled.failure == nil, filled.accepted else { return filled }
        await engine.pages.ownPages()
        await engine.pages.refresh(page: pane.id)
        forgetKept { $0.key == pane.key && $0.closed != nil }
        guard current(pane.session, pane.id)?.instanceID == pane.instanceID else {
            return FaceActOutcome(words: "Kept as the page \u{201C}\(pane.title)\u{201D}, as it was when you tapped Keep; the pane was shown again since and stays open.",
                                  effects: .known, accepted: true)
        }
        await retire(pane.key, remembering: false)
        return FaceActOutcome(words: "Kept as the page \u{201C}\(pane.title)\u{201D}.", effects: .known, accepted: true)
    }
}
