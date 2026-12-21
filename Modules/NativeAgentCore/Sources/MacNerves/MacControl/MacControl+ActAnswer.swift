import ApplicationServices
import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MacControl+ActAnswer.swift` | `MacControl`: `MacActAnswer`, `resolveActAnswer`, `settleActAnswer` (the one readout an exact act names as where its answer arrives: held by native identity before emission, read again at that same element after, and the act's verdict from it) |

extension MacControl {
    struct MacActAnswer {
        let handle: String
        let native: MacAXNativeElementIdentity
        let before: String
        var after: String?
        var press: String?

        func verdict(held: Bool) -> MacActClosedLoop.ActClassification {
            let named = "the readout \(handle)"
            let sent = held ? "Nothing was sent because the act's effect was already held, and" : "The input went out, but"
            guard let after else {
                return .init(status: "acted_unobserved", reason: "answer_unreadable",
                    note: "\(sent) \(named), named as where its answer arrives, could not be read back at the same element.")
            }
            guard MacActClosedLoop.normalizedLabel(after) != MacActClosedLoop.normalizedLabel(before) else {
                return .init(status: "acted_unobserved", reason: "answer_unchanged",
                    note: "\(sent) \(named) did not change. Its reading is in answer.value.")
            }
            return .init(status: "acted", note: "The answer arrived: \(named) changed after the act; its new reading is answer.value.")
        }

        var receipt: JSONValue {
            .object([
                "handle": .string(handle),
                "value": after.flatMap { MacActClosedLoop.receiptText($0) }.map(JSONValue.string) ?? .null,
                "changed": after.map { JSONValue.bool(MacActClosedLoop.normalizedLabel($0) != MacActClosedLoop.normalizedLabel(before)) } ?? .null,
                "press_status": press.map(JSONValue.string) ?? .null,
            ])
        }
    }

    func resolveActAnswer(_ request: MacActRequest, frame: MacLookFrame, identityScoped: MacAXRead, identityPercept: MacLookPercept,
                          context: MacOperationContext) -> MacActGate<MacActAnswer?> {
        guard let wanted = request.answerHandle else { return .admitted(nil) }
        func refuse(_ code: String, _ guidance: String) -> MacActGate<MacActAnswer?> {
            .refused(injectionRefusal(action: "act", error: code, status: 409,
                extra: ["effects": .string("none"), "answer": .string(wanted), "guidance": .string(guidance + " Nothing was acted on.")]))
        }
        guard let recorded = frame.readouts[wanted], recorded.handle == wanted else {
            return refuse("answer_readout_unknown", "after.target names no readout in that look. " + MacFourVerbs.ActAfter.guidance)
        }
        guard let live = identityPercept.readouts.first(where: { $0.handle == wanted && $0.path == recorded.path }),
              live.role == recorded.role, live.handleAmbiguity == nil else {
            return refuse("answer_readout_drifted", "That readout is no longer where the look saw it, or reads like another one. Read the window again.")
        }
        let nodes = identityScoped.snapshot.nodes
        guard !recorded.secret, !MacLookFrame.withheld(live.textJSON),
              let node = nodes.first(where: { $0.path == live.path }),
              Self.textIsReadable(live.text, at: node, in: nodes) else {
            return refuse("answer_readout_unreadable", "That readout's text is withheld or unreadable, so it cannot carry an answer. Name a readable one.")
        }
        guard let source = accessibilitySource(context: context) as? SystemMacAXElementSource,
              let element = node.element.flatMap({ source.element($0) }) else {
            return refuse("answer_identity_unavailable", "That readout's accessibility element could not be held, so its answer could not be read at the same place.")
        }
        return .admitted(MacActAnswer(handle: wanted, native: MacAXNativeElementIdentity(element: element), before: live.text))
    }

    func settleActAnswer(_ loop: MacClosedLoopAct, intrinsic: MacActClosedLoop.ActClassification, held: Bool,
                         context: MacOperationContext) -> MacActClosedLoop.ActClassification {
        guard var answer = loop.answer else { return intrinsic }
        answer.press = intrinsic.status
        answer.after = readActAnswer(answer.native, loop: loop, context: context)
        loop.answer = answer
        return intrinsic.status == "acted_mismatch" ? intrinsic : answer.verdict(held: held)
    }

    private func readActAnswer(_ native: MacAXNativeElementIdentity, loop: MacClosedLoopAct, context: MacOperationContext) -> String? {
        guard let read = loop.read, let percept = loop.postEffect?.percept,
              let source = accessibilitySource(context: context) as? SystemMacAXElementSource,
              let node = read.snapshot.nodes.first(where: { candidate in
                  candidate.element.flatMap({ source.element($0) }).map(MacAXNativeElementIdentity.init(element:)) == native
              }),
              let readout = percept.readouts.first(where: { $0.path == node.path }),
              !MacLookFrame.withheld(readout.textJSON),
              Self.textIsReadable(readout.text, at: node, in: read.snapshot.nodes) else { return nil }
        return readout.text
    }
}
