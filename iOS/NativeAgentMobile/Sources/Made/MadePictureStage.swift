import NativeAgentShared
import SwiftUI
import UIKit
// Blueprint: | `MadePictureStage.swift` | A made picture filling the phone: fitted whole, zoomed by a pinch or a double tap where it was tapped, an area of it held by a press and a drag (`SpotHold`), where the next version opens, until a tap lets it go; one that can't be drawn said |

struct MadePictureStage: View {
    let file: URL
    let title: String
    let holding: SpotHolding?
    @State private var undrawn = false

    var body: some View {
        if undrawn { Text("This picture can\u{2019}t be drawn here.").font(.footnote).foregroundStyle(AlivePalette.secondary).padding() }
        else { MadePictureView(file: file, title: title, holding: holding) { undrawn = true } }
    }
}

private struct MadePictureView: UIViewRepresentable {
    let file: URL
    let title: String
    let holding: SpotHolding?
    let undrawn: @MainActor () -> Void

    func makeUIView(context: Context) -> MadePictureScroll { MadePictureScroll(file, undrawn: undrawn) }
    func updateUIView(_ view: MadePictureScroll, context: Context) { view.hold(holding, title: title) }
    static func dismantleUIView(_ view: MadePictureScroll, coordinator: ()) { view.end() }
}

final class MadePictureScroll: UIScrollView, UIScrollViewDelegate {
    private let picture = UIImageView()
    private var grip: SpotHold?
    private var reading: Task<Void, Never>?
    private var fitted = CGSize.zero
    private var atSpot = false

    init(_ file: URL, undrawn: @escaping @MainActor () -> Void) {
        super.init(frame: .zero)
        delegate = self
        maximumZoomScale = 8
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        picture.isAccessibilityElement = true
        picture.accessibilityTraits = .image
        addSubview(picture)
        let grip = SpotHold(on: self, canvas: picture)
        grip.room = { [weak picture] in picture?.bounds ?? .zero }
        grip.zoom = { [weak self] in self?.zoomScale ?? 1 }
        self.grip = grip
        let twice = UITapGestureRecognizer(target: self, action: #selector(tappedTwice)), once = UITapGestureRecognizer(target: self, action: #selector(tapped))
        twice.numberOfTapsRequired = 2
        once.require(toFail: twice)
        addGestureRecognizer(twice)
        addGestureRecognizer(once)
        reading = Task { [weak self] in
            let image = await Self.read(file)
            guard !Task.isCancelled, let self else { return }
            guard let image else { return undrawn() }
            picture.image = image
            fitted = .zero
            setNeedsLayout()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("A picture is opened in code.") }

    @concurrent private static func read(_ file: URL) async -> UIImage? {
        guard let image = UIImage(contentsOfFile: file.path) else { return nil }
        return await image.byPreparingForDisplay() ?? image
    }

    func hold(_ holding: SpotHolding?, title: String) {
        picture.accessibilityLabel = title
        grip?.take(holding)
    }

    func end() { reading?.cancel() }

    override func layoutSubviews() {
        super.layoutSubviews()
        fit()
        centre()
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { picture }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centre()
        grip?.redraw()
    }

    private func fit() {
        guard let size = picture.image?.size, size.width > 0, size.height > 0, bounds.width > 0, bounds.height > 0, fitted != bounds.size else { return }
        fitted = bounds.size
        zoomScale = 1
        let scale = min(bounds.width / size.width, bounds.height / size.height)
        picture.frame = CGRect(x: 0, y: 0, width: size.width * scale, height: size.height * scale)
        contentSize = picture.frame.size
        grip?.redraw()
        guard !atSpot else { return }
        atSpot = true
        guard let grip, let spot = grip.spot else { return }
        let area = grip.rect(of: spot)
        zoom(to: area.insetBy(dx: -area.width * 0.3, dy: -area.height * 0.3), animated: false)
        grip.redraw()
    }

    private func centre() {
        contentInset = UIEdgeInsets(top: max(0, (bounds.height - contentSize.height) / 2), left: max(0, (bounds.width - contentSize.width) / 2), bottom: 0, right: 0)
    }

    @objc private func tapped() { grip?.letGo() }

    @objc private func tappedTwice(_ tap: UITapGestureRecognizer) {
        let calm = UIAccessibility.isReduceMotionEnabled
        guard zoomScale <= 1.001 else { return setZoomScale(1, animated: !calm) }
        let at = tap.location(in: picture), side = CGSize(width: bounds.width / 2.5, height: bounds.height / 2.5)
        zoom(to: CGRect(x: at.x - side.width / 2, y: at.y - side.height / 2, width: side.width, height: side.height), animated: !calm)
    }
}
