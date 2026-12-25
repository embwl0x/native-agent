import Foundation
// Blueprint: | `PartFace+Still.swift` | A face at rest, `stilled`, built by naming what it carries: its words, numbers, charts, compositions and canvas as they were drawn, its links, a control or form field as its value in words (never a secret field's, nor a protected form's), a chart line at its value without its grip (a secret-bound line omitted), a mark in a handle where its control put it and the handle gone (a secret-named one where it was drawn), a leaf as the words that say what it shows, every name kept, and a source as where it comes from and the version drawn; so no call, read, argument, ask, bind, motion, address or file grant is on it; `resting`, one whose pictures stay open, for a face still on screen; and `sourced`, a saved still with each source's facts made again from its own origin alone |

extension PartFace {
    public func stilled(secret: (String) -> Bool = { _ in false }) -> PartFace {
        var still = PartFace(title: title, line: line, tone: tone, sections: sections.map { $0.stilled(secret) }, columns: columns)
        still.named = named
        return still
    }

    static let redacted = "[REDACTED]"

    public var resting: PartFace {
        stilled().seeing(drawnSources.mapValues(\.rested), page: "", liveElsewhere: 0)
    }

    public var drawnSources: [String: Seen] {
        var drawn: [String: Seen] = [:]
        for block in sections.compactMap(\.block) {
            if let view = block.view {
                if let src = view.src { drawn[src] = view.seen }
                if let poster = view.poster { drawn[poster] = view.posterSeen }
            }
            for item in block.canvas?.flat ?? [] {
                if let src = item.src { drawn[src] = item.seen }
            }
        }
        return drawn
    }

    public func sourced() -> PartFace {
        let drawn = drawnSources
        return seeing(Dictionary(uniqueKeysWithValues: sources.map { src in
            (src, drawn[src]?.sourced(from: src) ?? .undrawn(src))
        }), page: "", liveElsewhere: 0)
    }
}

extension PartFace.Seen {
    public static func undrawn(_ src: String) -> Self { .refusing(src, "it was not drawn while this view was live") }

    public var rested: Self {
        guard live else { return self }
        return Self(medium: medium, name: name, refused: "it was open while the view was live" + (url.map { ", at " + $0 } ?? ""))
    }

    func stilled() -> Self { Self(medium: medium, name: name, piece: piece, version: version, refused: rested.refused) }

    func sourced(from src: String) -> Self {
        if let refused { return Self(medium: medium, name: name, refused: refused) }
        switch PartFace.Viewport.origin(src) {
        case .failure(let refusal): return .refusing(src, refusal.words)
        case .success(.file(let path)):
            return Self(medium: PartFace.Viewport.medium(of: path, remote: false), name: name, version: version).stilled()
        case .success(.remote): return Self(medium: "still", name: name)
        case .success(.piece(let ref, _)): return Self(medium: "piece", name: name, piece: ref, version: version)
        }
    }
}

extension PartFace.Section {
    func stilled(_ secret: (String) -> Bool) -> Self {
        let form = block?.kind == "form" ? block : nil
        let fields = (form?.fields ?? []).filter { $0.kind != "secret" }.map { field -> PartFace.Row in
            var row = PartFace.Row(id: (form?.key ?? id) + "." + field.id, title: field.label, value: form?.protected == true ? nil
                : field.stillWords.map { secret(form?.key ?? id) || secret(field.id) ? PartFace.redacted : $0 })
            row.about = form?.about
            return row
        }
        var still = Self(id: id, title: title, style: style, footer: footer, rows: form == nil ? rows.map { $0.stilled(secret) } : fields, folded: folded,
                         block: form == nil ? block?.stilled(secret) : nil, beside: beside, filled: filled, foldContext: foldContext, span: span)
        still.named = named
        return still
    }
}

extension PartFace.Row {
    func stilled(_ secret: (String) -> Bool) -> Self {
        let links = (actions ?? []).compactMap { action in
            action.call == nil ? action.open.map { PartFace.Action(id: action.id, label: action.label, role: action.role, open: $0) } : nil
        }
        var still = Self(id: id, title: title, detail: detail, value: value ?? control?.stillWords.map { secret(id) ? PartFace.redacted : $0 }, at: at, symbol: symbol, tone: tone, open: open,
                         actions: links.isEmpty ? nil : links, rows: rows?.map { $0.stilled(secret) }, inline: inline,
                         expands: rows == nil ? nil : expands, meter: meter)
        (still.about, still.named, still.onlyMarks) = (about, named, onlyMarks)
        return still
    }
}

extension PartFace.Block {
    func stilled(_ secret: (String) -> Bool) -> Self {
        if kind == "leaf" {
            var still = Self(key: key, text: leafWords)
            still.about = about
            return still
        }
        var still = Self(kind: kind, key: key, text: text ?? (kind == "document" ? "Its text was read live and is not kept here." : nil),
                         format: format, language: language, copy: copy, alt: alt, chart: chart?.stilled(secret), canvas: canvas?.stilled(secret),
                         stat: stat?.stilled(), gauge: gauge?.stilled(), table: table?.stilled(), timeline: timeline?.stilled(),
                         view: view?.stilled())
        still.unresolved = unresolved
        still.about = about
        return still
    }
}

extension PartFace.Control {
    var stillWords: String? {
        if let on { return on ? "On" : "Off" }
        if let options { return options.first { $0.id == selected }?.label }
        return text ?? number.map { $0.value.formatted() } ?? date
    }
}

extension PartFace.FormField {
    var stillWords: String? {
        switch value {
        case .string(let text)?: options?.first { $0.id == text }?.label ?? text
        case .bool(let on)?: on ? "On" : "Off"
        case .int(let number)?: number.formatted()
        case .double(let number)?: number.formatted()
        case .array?, .object?, .null?, nil: nil
        }
    }
}

extension PartFace.Chart {
    func stilled(_ secret: (String) -> Bool) -> Self {
        var still = Self(mark: mark, x: x, y: y, series: series.map { Series(name: $0.name, points: $0.points, ink: $0.ink, about: $0.about) }, grid: grid,
                         legend: legend, ticks: ticks, references: references, stack: stack, highlight: highlight, link: link,
                         multiples: multiples)
        still.references = references?.compactMap { reference in
            if let row = reference.control, secret(row) { return nil }
            var fixed = reference
            fixed.control = nil
            fixed.grip = nil
            return fixed
        }
        still.stale = stale
        return still
    }
}

extension PartFace.Stat {
    func stilled() -> Self {
        Self(label: label, value: value, unit: unit, delta: delta, since: since, digits: digits, trace: trace, tone: tone, better: better,
             stale: stale)
    }
}

extension PartFace.Gauge {
    func stilled() -> Self {
        Self(label: label, value: value, min: min, max: low == nil ? nil : max, unit: unit, digits: digits, warn: warn, critical: critical,
             lowIsBad: lowIsBad, target: target, form: form, zones: zones, stale: stale)
    }
}

extension PartFace.StatusTable {
    func stilled() -> Self {
        Self(columns: columns, rows: rows?.map { row in
            var still = Row(label: row.label, value: row.value, status: row.status, stale: row.stale)
            (still.about, still.named) = (row.about, row.named)
            return still
        }, stale: stale)
    }
}

extension PartFace.Timeline {
    func stilled() -> Self { Self(events: events, stale: stale) }
}

extension PartFace.Viewport {
    func stilled() -> Self {
        var still = Self()
        (still.src, still.fit, still.aspect, still.height, still.r) = (src, fit, aspect, height, r)
        (still.caption, still.alt, still.poster, still.stale) = (caption, alt, poster, stale)
        (still.seen, still.posterSeen) = (seen?.stilled(), posterSeen?.stilled())
        return still
    }
}

extension PartFace.Canvas {
    func stilled(_ secret: (String) -> Bool) -> Self {
        Self(width: width, height: height, items: items.map { $0.stilled(secret) }, stretch: stretch)
    }
}

extension PartFace.Canvas.Item {
    func stilled(_ secret: (String) -> Bool) -> Self {
        var still = Self(kind: kind)
        (still.x, still.y, still.w, still.h, still.r) = (x, y, w, h, r)
        (still.x1, still.y1, still.x2, still.y2) = (x1, y1, x2, y2)
        (still.cx, still.cy, still.from, still.to) = (cx, cy, from, to)
        (still.points, still.closed, still.smooth, still.round) = (points, closed, smooth, round)
        (still.fill, still.stroke, still.color, still.line, still.dash) = (fill, stroke, color, line, dash)
        (still.text, still.size, still.weight, still.anchor, still.mono) = (text, size, weight, anchor, mono)
        (still.design, still.tracking, still.leading, still.width, still.fit, still.lines) = (design, tracking, leading, width, fit, lines)
        (still.name, still.label, still.id, still.opacity, still.blend) = (name, label, id, opacity, blend)
        (still.about, still.named) = (about, named)
        (still.scale, still.rotate, still.clip) = (scale, rotate, clip)
        (still.glow, still.shadow, still.blur) = (glow, shadow, blur)
        (still.src, still.seen) = (src, seen?.stilled())
        still.items = items?.map { $0.stilled(secret) }
        return handle.flatMap { secret($0.control) ? nil : $0.settled(still) } ?? still
    }
}
