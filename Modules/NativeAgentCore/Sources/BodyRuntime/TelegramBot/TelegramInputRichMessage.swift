import Foundation
import PersistenceCore
// Blueprint: | `TelegramInputRichMessage.swift` | Typed rich Telegram input, blocks, table cells and attachments. |

public indirect enum TelegramInputRichBlock: Sendable, Equatable {
    case paragraph(String)
    case heading(text: String, size: Int)
    case preformatted(text: String, language: String?)
    case table([[TelegramInputRichTableCell]])
    case details(summary: String, blocks: [TelegramInputRichBlock])

    var jsonValue: JSONValue {
        switch self {
        case .paragraph(let text):
            return .object(["type": .string("paragraph"), "text": .string(text)])
        case .heading(let text, let size):
            return .object([
                "type": .string("heading"),
                "text": .string(text),
                "size": .int(Int64(min(6, max(1, size)))),
            ])
        case .preformatted(let text, let language):
            var value: [String: JSONValue] = [
                "type": .string("pre"),
                "text": .string(text),
            ]
            if let language, !language.isEmpty {
                value["language"] = .string(language)
            }
            return .object(value)
        case .table(let rows):
            return .object([
                "type": .string("table"),
                "cells": .array(rows.map { .array($0.map(\.jsonValue)) }),
                "is_bordered": .bool(true),
                "is_striped": .bool(true),
            ])
        case .details(let summary, let blocks):
            return .object([
                "type": .string("details"),
                "summary": .string(summary),
                "blocks": .array(blocks.map(\.jsonValue)),
            ])
        }
    }
}

public struct TelegramInputRichTableCell: Sendable, Equatable {
    public let text: String
    public let isHeader: Bool

    public init(text: String, isHeader: Bool) {
        self.text = text
        self.isHeader = isHeader
    }

    var jsonValue: JSONValue {
        var value: [String: JSONValue] = [
            "text": .string(text),
            "align": .string("left"),
            "valign": .string("top"),
        ]
        if isHeader { value["is_header"] = .bool(true) }
        return .object(value)
    }
}

public struct TelegramInputRichMessage: Sendable, Equatable {
    public let blocks: [TelegramInputRichBlock]

    public init(blocks: [TelegramInputRichBlock]) {
        self.blocks = blocks
    }

    var jsonValue: JSONValue {
        .object(["blocks": .array(blocks.map(\.jsonValue))])
    }
}
