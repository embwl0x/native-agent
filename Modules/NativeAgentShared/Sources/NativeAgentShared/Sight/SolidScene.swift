import CoreGraphics
import Foundation
import ModelIO
import SceneKit
import SceneKit.ModelIO
import simd
// Blueprint: | `SolidScene.swift` | `SolidScene`: a 3D file stood on a table that turns, whole in sight from a little above, its own lights and cameras left out and lit evenly, the same for the agent's four sides, the chat and the phone |

public final class SolidScene {
    public static let types: Set = ["usdz", "usd", "usda", "usdc", "obj", "stl", "ply", "dae", "scn"]
    public static let size = CGSize(width: 1200, height: 900)
    static let sides: [(turned: Double, name: String)] = [(0, "front"), (90, "right"), (180, "back"), (270, "left")]

    public let scene = SCNScene()
    public let camera = SCNNode()
    private let table = SCNNode()

    public init(_ file: URL) throws {
        let type = file.pathExtension.lowercased(), loaded: SCNScene
        if ["stl", "ply"].contains(type) {
            let asset = MDLAsset(url: file)
            guard asset.count > 0 else { throw PartCallError(code: "model_unreadable", message: "This 3D file holds nothing I can read.") }
            loaded = SCNScene(mdlAsset: asset)
        } else { loaded = try SCNScene(url: file) }
        let model = SCNNode()
        for node in loaded.rootNode.childNodes { model.addChildNode(node) }
        unsafe model.enumerateHierarchy { node, _ in (node.light, node.camera) = (nil, nil) }
        if type == "stl" { model.simdOrientation = simd_quatf(angle: -.pi / 2, axis: [1, 0, 0]) }
        let upright = SCNNode()
        upright.addChildNode(model)
        let bounds = upright.boundingBox, low = SIMD3<Float>(bounds.min), high = SIMD3<Float>(bounds.max)
        let reach = simd_length(high - low) / 2
        guard reach.isFinite, reach > 0 else { throw PartCallError(code: "model_empty", message: "This 3D file has no shape to look at.") }
        upright.simdPosition = -(low + high) / 2
        table.addChildNode(upright)
        scene.rootNode.addChildNode(table)
        let lens = SCNCamera(), away = reach / sin(.pi / 12) * 1.02
        lens.fieldOfView = 30
        lens.zNear = Double(max(away - reach * 1.2, away * 0.01))
        lens.zFar = Double(away + reach * 1.2)
        camera.camera = lens
        camera.simdPosition = [0, away * sin(.pi / 10), away * cos(.pi / 10)]
        camera.simdLook(at: .zero)
        scene.rootNode.addChildNode(camera)
        scene.lightingEnvironment.contents = CGColor(gray: 0.85, alpha: 1)
        scene.background.contents = CGColor(gray: 0.93, alpha: 1)
    }

    public func turn(to degrees: Double, tilted: Double = 0) {
        let turned = simd_quatf(angle: Float(-degrees * .pi / 180), axis: [0, 1, 0])
        table.simdOrientation = simd_quatf(angle: Float(tilted * .pi / 180), axis: [1, 0, 0]) * turned
    }
}
