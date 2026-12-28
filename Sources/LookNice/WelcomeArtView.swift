import AppKit

/// The top of a MacBook screen, with the Mirror growing out of the notch.
final class WelcomeArtView: NSView {
    private let wallpaper = CAGradientLayer()
    private let menuBar = CALayer()
    private let notch = CALayer()
    private let mirror = CALayer()
    private let pupils = CALayer()

    private static let notchSize = CGSize(width: 132, height: 24)
    private static let mirrorHeight: CGFloat = 104

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true

        wallpaper.colors = [
            NSColor(srgbRed: 0.40, green: 0.71, blue: 0.73, alpha: 1).cgColor,
            NSColor(srgbRed: 0.09, green: 0.44, blue: 0.38, alpha: 1).cgColor,
            NSColor(srgbRed: 0.06, green: 0.22, blue: 0.19, alpha: 1).cgColor
        ]
        wallpaper.startPoint = CGPoint(x: 0.1, y: 1)
        wallpaper.endPoint = CGPoint(x: 0.9, y: 0)
        layer?.addSublayer(wallpaper)

        menuBar.backgroundColor = NSColor.black.withAlphaComponent(0.22).cgColor
        layer?.addSublayer(menuBar)

        mirror.backgroundColor = NSColor(white: 0.07, alpha: 1).cgColor
        mirror.cornerRadius = 22
        mirror.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        mirror.masksToBounds = true
        mirror.anchorPoint = CGPoint(x: 0.5, y: 1) // hangs from its top edge
        mirror.bounds = CGRect(x: 0, y: 0, width: Self.notchSize.width, height: Self.mirrorHeight)
        layer?.addSublayer(mirror)
        addEyes()

        notch.backgroundColor = NSColor.black.cgColor
        notch.cornerRadius = 8
        notch.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        layer?.addSublayer(notch)

        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// The same pair, in the same proportions, as the app icon.
    private func addEyes() {
        let center = CGPoint(x: Self.notchSize.width / 2, y: 46)
        for side in [CGFloat(-1), 1] {
            let x = center.x + side * 22
            mirror.addSublayer(ellipse(CGRect(x: x - 19, y: center.y - 23, width: 38, height: 46), .white))
            pupils.addSublayer(ellipse(CGRect(x: x - 9.5, y: center.y - 9.5, width: 19, height: 19),
                                       NSColor(srgbRed: 0.075, green: 0.149, blue: 0.196, alpha: 1)))
            pupils.addSublayer(ellipse(CGRect(x: x - 6.5, y: center.y + 1.5, width: 5, height: 5), .white))
        }
        mirror.addSublayer(pupils)
    }

    private func ellipse(_ rect: CGRect, _ color: NSColor) -> CAShapeLayer {
        let shape = CAShapeLayer()
        shape.path = CGPath(ellipseIn: rect, transform: nil)
        shape.fillColor = color.cgColor
        return shape
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        wallpaper.frame = bounds
        menuBar.frame = CGRect(x: 0, y: bounds.maxY - Self.notchSize.height, width: bounds.width, height: Self.notchSize.height)
        notch.frame = CGRect(
            x: bounds.midX - Self.notchSize.width / 2, y: bounds.maxY - Self.notchSize.height,
            width: Self.notchSize.width, height: Self.notchSize.height
        )
        mirror.position = CGPoint(x: bounds.midX, y: notch.frame.minY + 6)
        CATransaction.commit()
    }

    func play() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }

        let grow = CASpringAnimation(keyPath: "bounds.size.height")
        grow.fromValue = 0
        grow.toValue = Self.mirrorHeight
        grow.stiffness = 170
        grow.damping = 19
        grow.duration = grow.settlingDuration
        grow.beginTime = CACurrentMediaTime() + 0.35
        grow.fillMode = .backwards
        mirror.add(grow, forKey: "grow")

        // Straight at you, a guilty glance down at the corner, and back.
        let glance = CAKeyframeAnimation(keyPath: "transform.translation")
        let away = NSValue(size: NSSize(width: 7, height: -10))
        let home = NSValue(size: .zero)
        glance.values = [home, home, away, away, home, home]
        glance.keyTimes = [0, 0.42, 0.46, 0.62, 0.66, 1]
        glance.duration = 5
        glance.repeatCount = .infinity
        glance.beginTime = CACurrentMediaTime() + 1.2
        pupils.add(glance, forKey: "glance")
    }
}
