import UIKit

/// A whisper-quiet film-grain texture laid over the whole app. Flat #000 reads
/// as a dead void; a touch of grain (like every premium streaming UI and every
/// graded film) makes the darkness feel like film stock instead of an OLED off
/// state. Generated once with Core Image, tiled, and pinned behind content at
/// very low opacity. Purely decorative and non-interactive.
final class GrainView: UIView {

    private let imageView = UIImageView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        imageView.contentMode = .scaleToFill
        imageView.alpha = 0.05               // barely-there; felt, not seen
        imageView.frame = bounds
        imageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(imageView)
        imageView.image = Self.grainTexture
    }

    required init?(coder: NSCoder) { fatalError() }

    /// One-time generated monochrome noise tile, cached for the process.
    private static let grainTexture: UIImage? = {
        let size = CGSize(width: 220, height: 220)
        guard let noise = CIFilter(name: "CIRandomGenerator")?.outputImage else { return nil }
        // Desaturate so it's luminance noise, not colored static.
        let mono = noise.applyingFilter("CIColorControls", parameters: [
            kCIInputSaturationKey: 0,
            kCIInputContrastKey: 0.7,
            kCIInputBrightnessKey: 0.0
        ])
        let context = CIContext(options: nil)
        guard let cg = context.createCGImage(mono, from: CGRect(origin: .zero, size: size)) else { return nil }
        return UIImage(cgImage: cg)
    }()
}
