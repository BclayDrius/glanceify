import SwiftUI
import QuartzCore

/// Port of the CRM motion system (`baratisimo-crm/src/ui/motion/{tokens,fx,animate,flip,press}.ts`).
/// Same curves, springs and durations; only position, scale, opacity, clipping and filters animate.
nonisolated struct SpringSpec: Sendable, Equatable {
    var stiffness: Double
    var damping: Double
    var mass: Double = 1
}

nonisolated struct BezierSpec: Sendable, Equatable {
    var x1: Double, y1: Double, x2: Double, y2: Double
}

enum Motion {
    // Curves (tokens.ts)
    nonisolated static let easeOut = BezierSpec(x1: 0.16, y1: 1, x2: 0.3, y2: 1)
    nonisolated static let easeInOut = BezierSpec(x1: 0.65, y1: 0, x2: 0.35, y2: 1)
    nonisolated static let wipe = BezierSpec(x1: 0.25, y1: 0, x2: 0, y2: 1)

    // Springs (tokens.ts, fx.ts)
    nonisolated static let springSoft = SpringSpec(stiffness: 260, damping: 30)
    nonisolated static let springSnappy = SpringSpec(stiffness: 420, damping: 28)
    nonisolated static let springTight = SpringSpec(stiffness: 620, damping: 42)
    nonisolated static let springPop = SpringSpec(stiffness: 700, damping: 22)
    nonisolated static let springPress = SpringSpec(stiffness: 420, damping: 32, mass: 0.6)

    // Durations in seconds (tokens.ts, fx.ts)
    nonisolated static let micro = 0.15
    nonisolated static let short = 0.2
    nonisolated static let page = 0.28
    nonisolated static let entrance = 0.4

    // Stagger: 40 ms between elements, capped at 8.
    nonisolated static let staggerStep = 0.04
    nonisolated static let staggerCap = 8
    nonisolated static func staggerDelay(_ index: Int) -> Double {
        Double(min(max(index, 0), staggerCap)) * staggerStep
    }

    /// Standard entrance: fade plus 8 pt upwards (animate.ts `enterUp`).
    nonisolated static let enterDistance: CGFloat = 8
    /// Value-change bounce start scale (fx.ts `bump`).
    nonisolated static let bumpScale: CGFloat = 0.86

    // Press (tokens.ts PRESS / PRESS_SCALE)
    nonisolated static let pressMinDuration = 0.12
    nonisolated static let pressScaleXS: CGFloat = 0.9
    nonisolated static let pressScaleSM: CGFloat = 0.94
    nonisolated static let pressScaleMD: CGFloat = 0.965

    // MARK: SwiftUI

    static func curve(_ bezier: BezierSpec, duration: Double) -> Animation {
        .timingCurve(bezier.x1, bezier.y1, bezier.x2, bezier.y2, duration: duration)
    }

    /// Interpolating springs are additive, so an interrupted animation continues from what is on screen.
    static func spring(_ spec: SpringSpec) -> Animation {
        .interpolatingSpring(mass: spec.mass, stiffness: spec.stiffness, damping: spec.damping, initialVelocity: 0)
    }

    /// Fade used for every change when motion is reduced.
    static var reducedFade: Animation { .linear(duration: micro) }

    // MARK: Core Animation

    static func timing(_ bezier: BezierSpec) -> CAMediaTimingFunction {
        CAMediaTimingFunction(controlPoints: Float(bezier.x1), Float(bezier.y1), Float(bezier.x2), Float(bezier.y2))
    }

    static func caSpring(_ keyPath: String, from: Any?, to: Any?, spec: SpringSpec, delay: Double = 0) -> CASpringAnimation {
        let animation = CASpringAnimation(keyPath: keyPath)
        animation.mass = spec.mass
        animation.stiffness = spec.stiffness
        animation.damping = spec.damping
        animation.fromValue = from
        animation.toValue = to
        animation.duration = animation.settlingDuration
        if delay > 0 {
            animation.beginTime = CACurrentMediaTime() + delay
            animation.fillMode = .backwards
        }
        return animation
    }

    static func caBasic(_ keyPath: String, from: Any?, to: Any?, duration: Double,
                        curve: BezierSpec = Motion.easeOut, delay: Double = 0) -> CABasicAnimation {
        let animation = CABasicAnimation(keyPath: keyPath)
        animation.fromValue = from
        animation.toValue = to
        animation.duration = duration
        animation.timingFunction = timing(curve)
        if delay > 0 {
            animation.beginTime = CACurrentMediaTime() + delay
            animation.fillMode = .backwards
        }
        return animation
    }
}
