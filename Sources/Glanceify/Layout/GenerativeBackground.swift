import AppKit
import QuartzCore

/// Slow, low-contrast generative layer over the wallpaper: a dot grid that breathes in staggered
/// waves and thin lines that draw and erase themselves, shaped after the active template.
///
/// Motion comes in short episodes with stillness in between. A full-screen layer that animates
/// continuously makes the compositor redraw the whole screen every frame (measured +8 to +12 %
/// GPU here); episodes keep the average near zero at rest. Machine load sets how often they
/// come: every ~45 s when idle, back to back under full load.
final class GenerativeBackground {
    let root = CALayer()
    private let dotGrid = CAReplicatorLayer()
    private let dotRow = CAReplicatorLayer()
    private let dot = CALayer()
    private let lines = CAShapeLayer()
    private var bounds = CGRect.zero
    private var kind = ""
    private var style = ""
    private var fps: Float = 30
    private var reduced = false
    private var paused = false
    private var musicPlaying = false
    private var musicIntensity: Double = 0
    private var musicCadence: Double = 1.0
    private var lastMusicTrackKey: String?
    private let spacing: CGFloat = 54

    init() {
        root.masksToBounds = true
        dot.cornerRadius = 1.5
        dot.bounds = CGRect(x: 0, y: 0, width: 3, height: 3)
        dotRow.addSublayer(dot)
        dotGrid.addSublayer(dotRow)
        root.addSublayer(dotGrid)
        lines.fillColor = nil
        lines.lineWidth = 1
        lines.lineCap = .round
        lines.lineJoin = .round
        root.addSublayer(lines)
    }

    func configure(bounds: CGRect, kind: String, style: String, palette: Palette, fps: Double, reduced: Bool) {
        let dotsNeedRebuild = bounds != self.bounds || style != self.style || reduced != self.reduced
        let linesNeedRebuild = dotsNeedRebuild || kind != self.kind
        let kindChanged = kind != self.kind
        self.bounds = bounds
        self.kind = kind
        self.style = style
        self.fps = Float(fps)
        self.reduced = reduced
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        root.frame = bounds
        dot.backgroundColor = palette.accent.cgColor
        lines.strokeColor = palette.accent.opacity(0.42).cgColor
        dotGrid.isHidden = !(style == "dots" || style == "both")
        lines.isHidden = !(style == "lines" || style == "both")
        CATransaction.commit()
        guard bounds.width > 10 else { return }
        if dotsNeedRebuild {
            buildDots()
        } else {
            ensureDotWaveRunning()
        }
        if linesNeedRebuild {
            buildLines(fade: kindChanged)
        } else {
            ensureLinesMusicPulse()
        }
    }

    private func frameRate() -> CAFrameRateRange {
        let cap = min(fps, 16)
        return CAFrameRateRange(minimum: max(5, cap / 2), maximum: cap, preferred: cap)
    }

    private func musicFrameRate() -> CAFrameRateRange {
        // Keep continuous music motion light on WindowServer compositor GPU.
        CAFrameRateRange(minimum: 6, maximum: 14, preferred: 10)
    }

    private func buildDots() {
        let columns = Int(bounds.width / spacing) + 1
        let rows = Int(bounds.height / spacing) + 1
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dotGrid.frame = bounds
        dotRow.frame = CGRect(x: 0, y: 0, width: bounds.width, height: spacing)
        dot.position = CGPoint(x: spacing / 2, y: spacing / 2)
        dotRow.instanceCount = columns
        dotRow.instanceTransform = CATransform3DMakeTranslation(spacing, 0, 0)
        dotRow.instanceDelay = musicPlaying ? 0.045 : 0.08
        dotGrid.instanceCount = rows
        dotGrid.instanceTransform = CATransform3DMakeTranslation(0, spacing, 0)
        dotGrid.instanceDelay = musicPlaying ? 0.065 : 0.12
        dot.opacity = 0.14
        CATransaction.commit()
        dot.removeAllAnimations()
        ensureDotWaveRunning()
    }

    /// Closed-loop wave episode across the dot grid: runs as a continuous low-FPS rhythmic
    /// pulse while music plays, or infrequent episodes at rest so idle GPU stays near zero.
    private func ensureDotWaveRunning() {
        guard !paused, !reduced, !AppState.shared.ecoMode, style != "off", !dotGrid.isHidden else {
            dot.removeAnimation(forKey: "wave")
            return
        }
        guard dot.animation(forKey: "wave") == nil else { return }

        if musicPlaying {
            let level = min(max(musicIntensity, 0.18), 1.0)
            let cycle = max(1.15, min(2.6, 2.05 / max(musicCadence, 0.65)))
            let timing = [
                Motion.timing(Motion.easeOut),
                Motion.timing(Motion.easeInOut),
                Motion.timing(Motion.easeOut),
                Motion.timing(Motion.easeInOut),
            ]
            let keyTimes: [NSNumber] = [0, 0.22, 0.50, 0.74, 1]

            let breathe = CAKeyframeAnimation(keyPath: "opacity")
            breathe.values = [0.14, 0.28 + 0.42 * level, 0.18, 0.36 + 0.36 * level, 0.14]
            breathe.keyTimes = keyTimes
            breathe.timingFunctions = timing

            let swell = CAKeyframeAnimation(keyPath: "transform.scale")
            swell.values = [1.0, 1.32 + 0.66 * level, 1.12, 1.46 + 0.70 * level, 1.0]
            swell.keyTimes = keyTimes
            swell.timingFunctions = timing

            let floatY = CAKeyframeAnimation(keyPath: "transform.translation.y")
            floatY.values = [0.0, -(1.8 + 2.4 * level), 0.7, -(2.4 + 2.8 * level), 0.0]
            floatY.keyTimes = keyTimes
            floatY.timingFunctions = timing

            let group = CAAnimationGroup()
            group.animations = [breathe, swell, floatY]
            group.duration = cycle
            group.repeatCount = 1
            group.isRemovedOnCompletion = true
            group.preferredFrameRateRange = musicFrameRate()
            dot.add(group, forKey: "wave")
            return
        }

        let timing = [
            Motion.timing(Motion.easeInOut),
            Motion.timing(Motion.easeInOut),
            Motion.timing(Motion.easeInOut),
        ]
        let breathe = CAKeyframeAnimation(keyPath: "opacity")
        breathe.values = [0.14, 0.56, 0.24, 0.14]
        breathe.keyTimes = [0, 0.38, 0.72, 1]
        breathe.timingFunctions = timing

        let swell = CAKeyframeAnimation(keyPath: "transform.scale")
        swell.values = [1.0, 1.62, 1.16, 1.0]
        swell.keyTimes = [0, 0.38, 0.72, 1]
        swell.timingFunctions = timing

        let floatY = CAKeyframeAnimation(keyPath: "transform.translation.y")
        floatY.values = [0.0, -2.2, 1.2, 0.0]
        floatY.keyTimes = [0, 0.38, 0.72, 1]
        floatY.timingFunctions = timing

        let group = CAAnimationGroup()
        group.animations = [breathe, swell, floatY]
        group.duration = 4.2
        group.repeatCount = 1
        group.isRemovedOnCompletion = true
        group.preferredFrameRateRange = musicFrameRate()
        dot.add(group, forKey: "wave")
    }

    private func linePath() -> CGPath {
        let path = CGMutablePath()
        let w = bounds.width, h = bounds.height
        switch kind {
        case "arc":
            for (rx, ry, inset) in [(0.36, 0.42, 0.14), (0.49, 0.56, 0.01)] {
                path.move(to: CGPoint(x: w * inset, y: h * 0.05))
                path.addCurve(
                    to: CGPoint(x: w * (1 - inset), y: h * 0.05),
                    control1: CGPoint(x: w * (0.5 - rx * 0.62), y: h * (0.05 + ry * 1.32)),
                    control2: CGPoint(x: w * (0.5 + rx * 0.62), y: h * (0.05 + ry * 1.32))
                )
            }
        case "stairs":
            let steps: [(CGFloat, CGFloat)] = [(0.0, 0.36), (0.2, 0.36), (0.2, 0.47), (0.36, 0.47), (0.36, 0.58), (0.64, 0.58), (0.64, 0.47), (0.8, 0.47), (0.8, 0.36), (1.0, 0.36)]
            path.move(to: CGPoint(x: w * steps[0].0, y: h * steps[0].1))
            for step in steps.dropFirst() { path.addLine(to: CGPoint(x: w * step.0, y: h * step.1)) }
        case "diagonals":
            for offset in [0.18, 0.5, 0.82] as [CGFloat] {
                path.move(to: CGPoint(x: w * (offset + 0.05), y: 0))
                path.addLine(to: CGPoint(x: w * (offset - 0.05), y: h))
            }
        default:
            for fraction in [1.0 / 3, 2.0 / 3] as [CGFloat] {
                path.move(to: CGPoint(x: 0, y: h * fraction))
                path.addLine(to: CGPoint(x: w, y: h * fraction))
                path.move(to: CGPoint(x: w * fraction, y: 0))
                path.addLine(to: CGPoint(x: w * fraction, y: h))
            }
        }
        return path
    }

    private func buildLines(fade: Bool) {
        if fade {
            let transition = CATransition()
            transition.type = .fade
            transition.duration = 0.6
            lines.add(transition, forKey: "swap")
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        lines.frame = bounds
        lines.isGeometryFlipped = true
        lines.path = linePath()
        lines.strokeStart = 0
        lines.strokeEnd = 1
        CATransaction.commit()
        lines.removeAnimation(forKey: "draw")
        ensureLinesMusicPulse()
    }

    private func ensureLinesMusicPulse() {
        guard !paused, !reduced, !AppState.shared.ecoMode, style != "off", !lines.isHidden, musicPlaying else {
            lines.removeAnimation(forKey: "musicPulse")
            return
        }
        guard lines.animation(forKey: "musicPulse") == nil else { return }

        let level = min(max(musicIntensity, 0.18), 1.0)
        let keyTimes: [NSNumber] = [0, 0.25, 0.55, 0.80, 1]
        let timing = [
            Motion.timing(Motion.easeOut),
            Motion.timing(Motion.easeInOut),
            Motion.timing(Motion.easeOut),
            Motion.timing(Motion.easeInOut),
        ]

        let pulseAlpha = CAKeyframeAnimation(keyPath: "opacity")
        pulseAlpha.values = [0.55, 0.78 + 0.22 * level, 0.62, 0.85 + 0.15 * level, 0.55]
        pulseAlpha.keyTimes = keyTimes
        pulseAlpha.timingFunctions = timing
        pulseAlpha.duration = 3.2
        pulseAlpha.repeatCount = 1
        pulseAlpha.isRemovedOnCompletion = true
        pulseAlpha.preferredFrameRateRange = musicFrameRate()
        lines.add(pulseAlpha, forKey: "musicPulse")
    }

    /// The lines erase themselves from one end and draw again from the other.
    private func redrawLines() {
        let erase = CABasicAnimation(keyPath: "strokeStart")
        erase.fromValue = 0
        erase.toValue = 1
        erase.duration = 2.2
        erase.timingFunction = Motion.timing(Motion.wipe)
        let draw = CABasicAnimation(keyPath: "strokeEnd")
        draw.fromValue = 0
        draw.toValue = 1
        draw.beginTime = 2.4
        draw.duration = 2.8
        draw.timingFunction = Motion.timing(Motion.wipe)
        // While the new stroke is being drawn the erased one must stay hidden.
        let hold = CABasicAnimation(keyPath: "strokeStart")
        hold.fromValue = 0
        hold.toValue = 0
        hold.beginTime = 2.4
        hold.duration = 2.8
        let group = CAAnimationGroup()
        group.animations = [erase, draw, hold]
        group.duration = 5.2
        group.isRemovedOnCompletion = true
        group.preferredFrameRateRange = frameRate()
        lines.add(group, forKey: "draw")
    }

    // MARK: Episodes

    private var episodeTimer: Timer?
    private var interval = 45.0

    private func scheduleEpisode(after delay: Double) {
        episodeTimer?.invalidate()
        guard !paused, !reduced, style != "off" else { return }
        let timer = Timer(timeInterval: max(delay, 0.5), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.runEpisode() }
        }
        timer.tolerance = delay * 0.1
        RunLoop.main.add(timer, forMode: .common)
        episodeTimer = timer
    }

    private func runEpisode() {
        ensureDotWaveRunning()
        var duration = 1.0
        if !lines.isHidden, lines.animation(forKey: "draw") == nil {
            redrawLines()
            duration = 5.2
        }
        scheduleEpisode(after: duration + interval)
    }

    /// `load` is 0...1 (CPU use); `base` the user's speed setting. Sets how long the background
    /// rests between line redraw episodes while dots stay continuously flowing.
    func setActivity(load: Double, base: Double) {
        let clamped = min(max(load, 0), 1)
        var next = (45 - 35 * clamped) / max(base, 0.1)
        if musicPlaying {
            next = min(next, (AppState.shared.ecoMode ? 36.0 : 18.0) / max(base, 0.1))
        }
        if AppState.shared.ecoMode {
            next = max(next, 30.0)
        }
        let changedALot = abs(next - interval) > interval * 0.3
        interval = next
        if episodeTimer == nil || (changedALot && lines.animation(forKey: "draw") == nil) {
            scheduleEpisode(after: min(interval, 6))
        }
    }

    func setMusicState(playing: Bool, intensity: Double, cadence: Double, trackKey: String?) {
        let clampedIntensity = min(max(intensity, 0), 1)
        let clampedCadence = min(max(cadence, 0.6), 1.6)
        let playingChanged = playing != musicPlaying
        let trackChanged = playing && trackKey != nil && trackKey != lastMusicTrackKey
        let intensityChanged = abs(clampedIntensity - musicIntensity) > 0.10
        let cadenceChanged = abs(clampedCadence - musicCadence) > 0.12

        musicPlaying = playing
        musicIntensity = clampedIntensity
        musicCadence = clampedCadence
        if playing { lastMusicTrackKey = trackKey } else { lastMusicTrackKey = nil }

        guard playingChanged || trackChanged || intensityChanged || cadenceChanged else { return }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dotRow.instanceDelay = musicPlaying ? 0.045 : 0.08
        dotGrid.instanceDelay = musicPlaying ? 0.065 : 0.12
        CATransaction.commit()

        if (playingChanged && playing) || trackChanged {
            dot.removeAnimation(forKey: "wave")
            lines.removeAnimation(forKey: "musicPulse")
            ensureDotWaveRunning()
            ensureLinesMusicPulse()
            if !paused, !reduced, !lines.isHidden, lines.animation(forKey: "draw") == nil {
                redrawLines()
            }
        } else if playingChanged && !playing {
            dot.removeAnimation(forKey: "wave")
            lines.removeAnimation(forKey: "musicPulse")
        }
    }

    func setPaused(_ paused: Bool) {
        guard paused != self.paused else { return }
        self.paused = paused
        if paused {
            episodeTimer?.invalidate()
            episodeTimer = nil
            dot.removeAllAnimations()
            lines.removeAllAnimations()
        } else {
            ensureDotWaveRunning()
            ensureLinesMusicPulse()
            scheduleEpisode(after: 2)
        }
    }
}
