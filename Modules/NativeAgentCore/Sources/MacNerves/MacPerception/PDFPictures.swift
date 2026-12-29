import CoreGraphics
import Foundation
// Blueprint: | `PDFPictures.swift` | Painted PDF image bounds and source resolution in the displayed crop, following graphics state and nested forms |

final class PDFPictures {
    struct Picture {
        var rect: CGRect
        var scale: CGFloat
    }

    private struct State {
        var matrix: CGAffineTransform
        var clip: CGRect
    }

    private var state: State
    private var stack: [State] = []
    private var forms = 0
    private var operators = 0
    private(set) var pictures: [Picture] = []
    private(set) var incomplete = false

    init(_ page: CGPDFPage, bounds: CGRect, transform: CGAffineTransform) {
        state = State(matrix: transform, clip: bounds)
        let content = unsafe CGPDFContentStreamCreateWithPage(page)
        defer { unsafe CGPDFContentStreamRelease(content) }
        unsafe scan(content)
    }

    private static func owner(_ info: UnsafeMutableRawPointer?) -> PDFPictures {
        unsafe Unmanaged<PDFPictures>.fromOpaque(info!).takeUnretainedValue()
    }

    private func scan(_ content: CGPDFContentStreamRef) {
        guard let table = unsafe CGPDFOperatorTableCreate() else { incomplete = true; return }
        defer { unsafe CGPDFOperatorTableRelease(table) }
        unsafe CGPDFOperatorTableSetCallback(table, "q") { scanner, info in
            let owner = unsafe PDFPictures.owner(info)
            if unsafe owner.proceed(scanner) { owner.stack.append(owner.state) }
        }
        unsafe CGPDFOperatorTableSetCallback(table, "Q") { scanner, info in
            let owner = unsafe PDFPictures.owner(info)
            guard unsafe owner.proceed(scanner) else { return }
            if let saved = owner.stack.popLast() { owner.state = saved }
            else { owner.incomplete = true }
        }
        unsafe CGPDFOperatorTableSetCallback(table, "cm") { scanner, info in
            let owner = unsafe PDFPictures.owner(info)
            guard unsafe owner.proceed(scanner) else { return }
            var values = [CGFloat](repeating: 0, count: 6)
            for i in values.indices.reversed() {
                guard unsafe CGPDFScannerPopNumber(scanner, &values[i]) else { owner.incomplete = true; return }
            }
            guard values.allSatisfy(\.isFinite) else { owner.incomplete = true; return }
            owner.concatenate(values)
        }
        unsafe CGPDFOperatorTableSetCallback(table, "Do") { scanner, info in
            let owner = unsafe PDFPictures.owner(info)
            guard unsafe owner.proceed(scanner) else { return }
            var name: UnsafePointer<CChar>?
            var stream: CGPDFStreamRef?
            let parent = unsafe CGPDFScannerGetContentStream(scanner)
            guard unsafe CGPDFScannerPopName(scanner, &name), let name = unsafe name,
                  let object = unsafe CGPDFContentStreamGetResource(parent, "XObject", name),
                  unsafe CGPDFObjectGetValue(object, .stream, &stream), let stream,
                  let dict = CGPDFStreamGetDictionary(stream) else { owner.incomplete = true; return }
            var subtype: UnsafePointer<CChar>?
            guard unsafe CGPDFDictionaryGetName(dict, "Subtype", &subtype), let subtype = unsafe subtype else { owner.incomplete = true; return }
            switch unsafe String(cString: subtype) {
            case "Image": owner.image(dict)
            case "Form": unsafe owner.form(stream, dict, parent)
            default: owner.incomplete = true
            }
        }
        unsafe CGPDFOperatorTableSetCallback(table, "EI") { scanner, info in
            let owner = unsafe PDFPictures.owner(info)
            guard unsafe owner.proceed(scanner) else { return }
            var stream: CGPDFStreamRef?
            guard unsafe CGPDFScannerPopStream(scanner, &stream), let stream,
                  let dict = CGPDFStreamGetDictionary(stream) else { owner.incomplete = true; return }
            owner.image(dict)
        }
        let scanner = unsafe CGPDFScannerCreate(content, table, Unmanaged.passUnretained(self).toOpaque())
        defer { unsafe CGPDFScannerRelease(scanner) }
        let complete = unsafe CGPDFScannerScan(scanner)
        if !complete || !stack.isEmpty { incomplete = true }
    }

    private func proceed(_ scanner: CGPDFScannerRef) -> Bool {
        operators += 1
        guard !Task.isCancelled, operators <= 100_000, stack.count < 1024, pictures.count < 2048 else {
            incomplete = true
            unsafe CGPDFScannerStop(scanner)
            return false
        }
        return true
    }

    private func concatenate(_ m: [CGFloat]) {
        let matrix = CGAffineTransform(a: m[0], b: m[1], c: m[2], d: m[3], tx: m[4], ty: m[5])
        state.matrix = matrix.concatenating(state.matrix)
    }

    private func form(_ stream: CGPDFStreamRef, _ dict: CGPDFDictionaryRef, _ parent: CGPDFContentStreamRef) {
        guard forms < 24 else { incomplete = true; return }
        let saved = state, outer = stack
        forms += 1
        stack = []
        defer { state = saved; stack = outer; forms -= 1 }
        func numbers(_ name: String, _ count: Int) -> [CGFloat]? {
            var array: CGPDFArrayRef?
            guard unsafe CGPDFDictionaryGetArray(dict, name, &array), let array else { return nil }
            var values = [CGFloat](repeating: 0, count: count)
            for i in values.indices {
                guard unsafe CGPDFArrayGetNumber(array, i, &values[i]), values[i].isFinite else { incomplete = true; return nil }
            }
            return values
        }
        if let matrix = numbers("Matrix", 6) { concatenate(matrix) }
        guard let box = numbers("BBox", 4) else { incomplete = true; return }
        let rect = CGRect(x: box[0], y: box[1], width: box[2] - box[0], height: box[3] - box[1])
        state.clip = state.clip.intersection(rect.applying(state.matrix))
        guard !state.clip.isEmpty else { return }
        var resources: CGPDFDictionaryRef?
        _ = unsafe CGPDFDictionaryGetDictionary(dict, "Resources", &resources)
        let child = unsafe CGPDFContentStreamCreateWithStream(stream, resources ?? dict, parent)
        defer { unsafe CGPDFContentStreamRelease(child) }
        unsafe scan(child)
    }

    private func image(_ dict: CGPDFDictionaryRef) {
        var width = 0, height = 0
        guard unsafe CGPDFDictionaryGetInteger(dict, "Width", &width) || CGPDFDictionaryGetInteger(dict, "W", &width),
              unsafe CGPDFDictionaryGetInteger(dict, "Height", &height) || CGPDFDictionaryGetInteger(dict, "H", &height),
              width > 0, height > 0 else { incomplete = true; return }
        let m = state.matrix
        let x = hypot(m.a, m.b), y = hypot(m.c, m.d)
        guard x.isFinite, y.isFinite, m.tx.isFinite, m.ty.isFinite, x > 0, y > 0 else { incomplete = true; return }
        let area = CGRect(x: 0, y: 0, width: 1, height: 1).applying(m).intersection(state.clip)
        guard !area.isEmpty else { return }
        let scale = max(CGFloat(width) / x, CGFloat(height) / y)
        guard scale.isFinite, area.minX.isFinite, area.minY.isFinite, area.maxX.isFinite, area.maxY.isFinite else {
            incomplete = true
            return
        }
        pictures.append(Picture(rect: area, scale: scale))
    }
}
