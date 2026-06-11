import UIKit

/// Brand spinner: the "P." mark inside a rotating accent arc — replaces the
/// stock gray UIActivityIndicator everywhere a premium surface buffers.
final class PrimeSpinner: UIView {

    private let arc = CAShapeLayer()
    private let glow = CAShapeLayer()
    private let logo = UILabel()
    private(set) var isAnimating = false

    override init(frame: CGRect) {
        super.init(frame: frame)

        logo.text = "P."
        logo.font = AppTheme.font(30, weight: .bold)
        logo.textColor = .white
        logo.textAlignment = .center
        logo.translatesAutoresizingMaskIntoConstraints = false
        addSubview(logo)
        NSLayoutConstraint.activate([
            logo.centerXAnchor.constraint(equalTo: centerXAnchor),
            logo.centerYAnchor.constraint(equalTo: centerYAnchor),
            widthAnchor.constraint(equalToConstant: 96),
            heightAnchor.constraint(equalToConstant: 96)
        ])

        for layer in [glow, arc] {
            layer.fillColor = UIColor.clear.cgColor
            layer.lineCap = .round
            self.layer.addSublayer(layer)
        }
        glow.strokeColor = AppTheme.accent.withAlphaComponent(0.25).cgColor
        glow.lineWidth = 9
        arc.strokeColor = AppTheme.accent.cgColor
        arc.lineWidth = 5
        arc.strokeStart = 0
        arc.strokeEnd = 0.28

        alpha = 0
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let path = UIBezierPath(arcCenter: CGPoint(x: bounds.midX, y: bounds.midY),
                                radius: 42, startAngle: 0, endAngle: .pi * 2, clockwise: true)
        arc.path = path.cgPath
        glow.path = path.cgPath
        arc.frame = bounds
        glow.frame = bounds
    }

    func startAnimating() {
        guard !isAnimating else { return }
        isAnimating = true
        isHidden = false
        addAnimations()
        UIView.animate(withDuration: 0.25) { self.alpha = 1 }
    }

    /// Core Animation silently discards animations added while the layer
    /// has no window (and strips them on backgrounding) — the spinner sat
    /// static whenever startAnimating ran before attach. Re-arm on attach.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil, isAnimating { addAnimations() }
    }

    private func addAnimations() {
        guard arc.animation(forKey: "spin") == nil else { return }
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.fromValue = 0
        spin.toValue = CGFloat.pi * 2
        spin.duration = 1.1
        spin.repeatCount = .infinity
        arc.add(spin, forKey: "spin")
        let breathe = CABasicAnimation(keyPath: "opacity")
        breathe.fromValue = 0.5
        breathe.toValue = 1.0
        breathe.duration = 0.8
        breathe.autoreverses = true
        breathe.repeatCount = .infinity
        glow.add(breathe, forKey: "breathe")
    }

    func stopAnimating() {
        guard isAnimating else { return }
        isAnimating = false
        UIView.animate(withDuration: 0.25, animations: { self.alpha = 0 }) { _ in
            if !self.isAnimating {
                self.isHidden = true
                self.arc.removeAllAnimations()
                self.glow.removeAllAnimations()
            }
        }
    }
}
