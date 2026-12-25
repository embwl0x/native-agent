import DeskCore
import Foundation
import NativeAgentShared
// Blueprint: | `PhoneInvite.swift` | The first card's last row while no iPhone is paired: a code that opens the iPhone app's App Store page |

public enum PhoneInvite {
    static func wanted(dataRoot: URL) throws -> Bool {
        try PairedPhoneAuthority.pairedCountChecked(at: dataRoot.appendingPathComponent("paired_phones.json")) == 0
    }

    public static let section: PartFace.Section? = PartFace.Canvas
        .scanCode(ProductLinks.phoneApp, label: "Code that opens NativeAgent in the App Store on an iPhone")
        .map { code in
            PartFace.Section(id: "iphone", title: "Have an iPhone?",
                             footer: "Scan with your iPhone to get NativeAgent. " + NAPairingConfirmation.setup, rows: [],
                             folded: true, block: .init(kind: "canvas", key: "iphone-code", canvas: code))
        }
}
