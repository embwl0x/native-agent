import CoreGraphics
import CoreImage
import Foundation
// Blueprint: | `PartFace+ScanCode.swift` | A link as a code a camera reads, drawn as a canvas: black runs on a white plate with its quiet edge, whatever the surface's light |

extension PartFace.Canvas {
    public static func scanCode(_ link: String, label: String, module: Double = 5) -> PartFace.Canvas? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator", parameters: ["inputMessage": Data(link.utf8), "inputCorrectionLevel": "M"]),
              let drawn = filter.outputImage,
              let picture = CIContext().createCGImage(drawn, from: drawn.extent, format: .L8, colorSpace: CGColorSpaceCreateDeviceGray()),
              let cells = picture.dataProvider?.data as Data? else { return nil }
        let quiet = 3.0
        let side = (Double(picture.width) + quiet * 2) * module
        var plate = Item(kind: "rect")
        (plate.x, plate.y, plate.w, plate.h, plate.r) = (0, 0, side, side, module * 2)
        plate.fill = .colour("#FFFFFF")
        plate.label = label
        var items = [plate]
        for row in 0..<picture.height {
            var start: Int?
            for column in 0...picture.width {
                let dark = column < picture.width && cells[cells.startIndex + row * picture.bytesPerRow + column] < 128
                if dark { start = start ?? column; continue }
                guard let from = start else { continue }
                start = nil
                var run = Item(kind: "rect")
                (run.x, run.y) = ((Double(from) + quiet) * module, (Double(row) + quiet) * module)
                (run.w, run.h) = (Double(column - from) * module, module)
                run.fill = .colour("#000000")
                items.append(run)
            }
        }
        return .init(width: side, height: side, items: items)
    }
}
