import CoreGraphics

/// One animated number: position, velocity and where it is headed. The Mirror's
/// whole geometry is five of these, so a drag, a crop change and a hover reveal
/// can all be in flight at once without fighting over the window frame.
struct SpringAxis {
    private(set) var value: CGFloat
    private(set) var target: CGFloat
    private var velocity: CGFloat = 0

    let stiffness: CGFloat
    let damping: CGFloat

    init(_ value: CGFloat, stiffness: CGFloat = 300, damping: CGFloat) {
        self.value = value
        self.target = value
        self.stiffness = stiffness
        self.damping = damping
    }

    var isSettled: Bool { abs(value - target) < 0.25 && abs(velocity) < 1 }

    /// Head for a new target, keeping any momentum already built up.
    mutating func aim(at newTarget: CGFloat) { target = newTarget }

    /// Go there now, with no motion.
    mutating func snap(to newValue: CGFloat) {
        value = newValue
        target = newValue
        velocity = 0
    }

    mutating func step(_ dt: CGFloat) {
        velocity += (stiffness * (target - value) - damping * velocity) * dt
        value += velocity * dt
    }

    /// Cursor-following: close a fixed share of the gap each tick. Laggier and
    /// stickier than the spring, and never overshoots the pointer.
    mutating func follow(_ newTarget: CGFloat, factor: CGFloat) {
        target = newTarget
        value += (newTarget - value) * factor
        velocity = 0
    }
}
