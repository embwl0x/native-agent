import SwiftUI
import NativeAgentShared
// Blueprint: | `KnowledgeGraphRows.swift` | Knowledge map colors for the shared entity-kind vocabulary: one muted family, clear of the teal, green and amber that carry status |

enum KGGraphPalette {
    static func color(_ kind: String) -> Color {
        switch kind {
        case "person": Color.adaptive(dark: 0x7FA6F0, light: 0x2B5CB0)
        case "organization": Color.adaptive(dark: 0xA79CF2, light: 0x5340B4)
        case "project": Color.adaptive(dark: 0xD08BD6, light: 0x87308C)
        case "concept": Color.adaptive(dark: 0xEC92AA, light: 0x9E2F4E)
        case "place": Color.adaptive(dark: 0xD6C072, light: 0x6E5A10)
        case "event": Color.adaptive(dark: 0xC9A086, light: 0x76492E)
        case "tool": Color.adaptive(dark: 0x9EA4AC, light: 0x5A6068)
        case "fact": Color.adaptive(dark: 0xB7AFCB, light: 0x5D5570)
        default: NativeAgentShell.secondary
        }
    }
}
