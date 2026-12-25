import CoreGraphics
import Foundation
// Blueprint: | `PaperSize.swift` | `PaperSize`: the paper people print on where this Mac is, US Letter or A4, in points |

public enum PaperSize {
    private static let letterRegions: Set = ["US", "CA", "MX", "PH", "CL", "CO", "CR", "GT", "NI", "PA", "PR", "SV", "BZ", "VE"]

    public static var ours: CGSize {
        letterRegions.contains(Locale.current.region?.identifier ?? "") ? CGSize(width: 612, height: 792) : CGSize(width: 595, height: 842)
    }
}
