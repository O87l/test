import Foundation
import UIKit
import CoreMotion
import TelegramUIPreferences

// URGRAM (ambience — snow): falling snow over the whole app window. The
// view is attached to the main window's container view (above the root
// controller and its navigation bars, so snow falls over the chat list,
// inside chats and over the bars), it never intercepts touches
// (isUserInteractionEnabled = false), and it lives inside the app's own
// window — the keyboard and system alerts are separate windows and are
// never covered. Simulation pauses while the app is backgrounded.
//
// URGRAM (build 41): the CAEmitterLayer is gone — the user judged the
// emitter snow «مو حلو» and the intensity row changed nothing he could
// see (build 40 verdict). This is now a real per-flake simulation in the
// spirit of the desktop Snowhush project the user pointed at — physics
// written fresh here (that project is PolyForm Noncommercial; no code
// is copied):
// - Every flake has a DEPTH d = pow(random, 1.6) in (0, 1]. Depth drives
//   size, fall speed, opacity and sway together: radius = 1 + d*2.5 pt,
//   fallSpeed = 28 + d*85 pt/s (±10% per-flake jitter), alpha =
//   0.35 + d*0.65. Near flakes are bigger, faster, more opaque; far
//   flakes smaller, slower, fainter.
// - Flake sprites are SOFT round discs (radial gradient, alpha falling
//   smoothly to the edge, three pre-rendered variants) — no crystal
//   shapes (build 38) and no glow: the discs are tiny (≤7pt across).
// - Motion: per-flake sway (phase, 0.3–0.9 Hz, 4–14pt by depth); a
//   global wind of two slow sines (±12 pt/s) plus gusts (up to ~+35
//   pt/s for 3–7s every ~9–20s, smooth in/out); the existing
//   CMMotionManager steering adds a tilt bias (gravity.x * 60,
//   smoothed) to the horizontal velocity.
// - Intensity is the LIVE-FLAKE CAP, applied the moment it changes:
//   light 130, medium 220, heavy 340 flakes on screen at once
//   (build 44: raised from 70/130/200 — the steps felt too close and
//   too light overall, the user's build-43 verdict).
// - Fallen snow ACCUMULATES as a heightfield along the bottom edge:
//   6pt columns; a landing flake deposits ≈ radius * 0.22 of height;
//   relaxation slumps material sideways past the repose slope
//   (0.8 * columnWidth); the pile is capped at 30pt and melts slowly
//   (~0.25 pt/s per column) while its average exceeds 60% of the cap.
//   The pile is drawn as one smoothed white path (~0.95 alpha).
//   Flakes cannot settle on individual chat rows or buttons (they
//   scroll); the pile forms on the fixed bottom edge — the honest
//   limit, already explained to the user.
// - Build 44: settling SHELVES on fixed chrome. A second heightfield
//   (same columns, cap 10pt, same slump/melt rules) sits on the
//   bottom edge of the navigation bar: its Y is derived at layout
//   time from the view's safe-area top inset (the status-bar height)
//   + the standard 44pt navigation-bar height — no device constants.
//   A falling flake checks the shelf surface in its column before
//   the bottom pile and deposits there while the shelf column is
//   below its cap; a full shelf lets flakes fall through. The bottom
//   pile IS the bottom shelf: at the chat list it forms over the tab
//   bar, inside a chat over the input bar, because the overlay spans
//   the whole window above both. If the safe area is unavailable the
//   shelf is skipped silently and the bottom pile is unaffected.
// - The heightfield resets when snow is toggled off, when intensity
//   changes, and on relaunch (the view is recreated).
//
// What correct looks like (for the frame-by-frame check this repo's
// AGENTS.md asks for — judged from the CI simulator screenshots and the
// user's device, as this workspace has no local simulator): flakes of
// clearly mixed sizes drift down at mixed speeds, nearer ones visibly
// faster; the whole field leans with gusts and with device tilt; a
// white pile with a soft uneven surface grows along the bottom edge
// within a minute and never exceeds ~30pt; switching intensity light →
// heavy roughly triples the flakes on screen immediately.

// URGRAM (build 41): soft round flake sprites — radial gradients with
// three falloff profiles so neighbouring flakes don't look stamped from
// one mould. Rendered once at 24pt and scaled down by the layer frame
// (flakes are 2–7pt across), which keeps them soft, never orbs: the
// gradient is tight and the discs are small.
private func urgramSnowDiscImage(stops: [(CGFloat, CGFloat)]) -> UIImage? {
    let diameter: CGFloat = 24.0
    let size = CGSize(width: diameter, height: diameter)
    let renderer = UIGraphicsImageRenderer(size: size)
    return renderer.image { context in
        let cgContext = context.cgContext
        let colors = stops.map { UIColor.white.withAlphaComponent($0.1).cgColor } as CFArray
        let locations = stops.map { $0.0 }
        guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: locations) else {
            return
        }
        let center = CGPoint(x: diameter / 2.0, y: diameter / 2.0)
        cgContext.drawRadialGradient(gradient, startCenter: center, startRadius: 0.0, endCenter: center, endRadius: diameter / 2.0, options: [])
    }
}

private let urgramSnowDiscImages: [UIImage?] = [
    urgramSnowDiscImage(stops: [(0.0, 1.0), (0.45, 0.9), (0.75, 0.35), (1.0, 0.0)]),
    urgramSnowDiscImage(stops: [(0.0, 1.0), (0.6, 0.85), (1.0, 0.0)]),
    urgramSnowDiscImage(stops: [(0.0, 0.95), (0.35, 0.7), (0.7, 0.2), (1.0, 0.0)])
]

private struct UrgramFlake {
    var x: CGFloat
    var y: CGFloat
    var radius: CGFloat
    var fallSpeed: CGFloat
    var alpha: CGFloat
    var swayPhase: CGFloat
    var swayRate: CGFloat
    var swayAmount: CGFloat
    var spriteIndex: Int
}

private func urgramMakeFlake(width: CGFloat, startAtTop: Bool, viewHeight: CGFloat) -> UrgramFlake {
    // Depth in (0, 1], biased toward far (small) flakes.
    let depth = CGFloat(pow(Double.random(in: 0.0 ... 1.0), 1.6))
    let radius = 1.0 + depth * 2.5
    let jitter = CGFloat.random(in: 0.9 ... 1.1)
    return UrgramFlake(
        x: CGFloat.random(in: -10.0 ... (width + 10.0)),
        y: startAtTop ? CGFloat.random(in: -30.0 ... -radius) : CGFloat.random(in: -radius ... viewHeight),
        radius: radius,
        fallSpeed: (28.0 + depth * 85.0) * jitter,
        alpha: 0.35 + depth * 0.65,
        swayPhase: CGFloat.random(in: 0.0 ... (2.0 * .pi)),
        swayRate: CGFloat.random(in: 0.3 ... 0.9),
        swayAmount: 4.0 + depth * 10.0,
        spriteIndex: Int.random(in: 0 ... 2)
    )
}

final class UrgramSnowView: UIView {
    // URGRAM (build 44): pool sized to the heavy cap (340) plus margin.
    private static let maxFlakes = 360
    private static let columnWidth: CGFloat = 6.0
    private static let pileCap: CGFloat = 30.0
    private static let shelfCap: CGFloat = 10.0
    private static let repose: CGFloat = 0.8

    private var flakeLayers: [CALayer] = []
    private let pileLayer = CAShapeLayer()
    private var flakes: [UrgramFlake] = []
    private var pileHeights: [CGFloat] = []
    // URGRAM (build 44): the navigation-bar shelf heightfield and the
    // Y of the bar's bottom edge in view coordinates (nil = the shelf
    // position could not be derived, shelf disabled).
    private var shelfHeights: [CGFloat] = []
    private var navShelfY: CGFloat?

    private var intensity: Int = 0
    private var flakeCap: Int = 130
    private var displayLink: CADisplayLink?
    private var lastTimestamp: CFTimeInterval = 0.0
    private var elapsed: CGFloat = 0.0
    private var isSimulationPaused = false

    // Wind gusts: an envelope that swells and fades over 3–7s, then
    // rests 9–20s before the next one.
    private var gustStrength: CGFloat = 0.0
    private var gustStart: CGFloat = -1.0
    private var gustDuration: CGFloat = 0.0
    private var nextGustAt: CGFloat = 6.0

    // URGRAM (snow, tilt-reactive): CoreMotion gravity steers the fall
    // toward the lower side, exponential-smoothed so the drift feels
    // like wind, not jitter.
    private let motionManager = CMMotionManager()
    private var smoothedGravityX: CGFloat = 0.0

    override init(frame: CGRect) {
        super.init(frame: frame)
        self.isUserInteractionEnabled = false
        self.backgroundColor = .clear

        for index in 0 ..< UrgramSnowView.maxFlakes {
            let layer = CALayer()
            layer.contents = urgramSnowDiscImages[index % urgramSnowDiscImages.count]?.cgImage
            layer.isHidden = true
            self.layer.addSublayer(layer)
            self.flakeLayers.append(layer)
        }
        self.pileLayer.fillColor = UIColor.white.withAlphaComponent(0.95).cgColor
        self.layer.addSublayer(self.pileLayer)

        NotificationCenter.default.addObserver(self, selector: #selector(self.applicationDidEnterBackground), name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(self.applicationWillEnterForeground), name: UIApplication.willEnterForegroundNotification, object: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        self.displayLink?.invalidate()
        self.motionManager.stopDeviceMotionUpdates()
    }

    @objc private func applicationDidEnterBackground() {
        self.isSimulationPaused = true
        self.displayLink?.isPaused = true
        self.motionManager.stopDeviceMotionUpdates()
    }

    @objc private func applicationWillEnterForeground() {
        self.isSimulationPaused = false
        self.lastTimestamp = 0.0
        self.displayLink?.isPaused = false
        self.startMotionUpdates()
    }

    private func startMotionUpdates() {
        guard self.motionManager.isDeviceMotionAvailable, !self.motionManager.isDeviceMotionActive else {
            return
        }
        self.motionManager.deviceMotionUpdateInterval = 0.15
        self.motionManager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
            guard let self = self, let gravity = motion?.gravity else {
                return
            }
            let target = CGFloat(max(-1.0, min(1.0, gravity.x)))
            self.smoothedGravityX += (target - self.smoothedGravityX) * 0.35
        }
    }

    func configure(intensity: Int) {
        self.intensity = min(2, max(0, intensity))
        // URGRAM (build 44): denser steps the user can feel — light is
        // the old medium, heavy is close to double the old heavy.
        switch self.intensity {
        case 2:
            self.flakeCap = 340
        case 1:
            self.flakeCap = 220
        default:
            self.flakeCap = 130
        }
        // URGRAM (build 41): intensity changes reset the accumulation
        // (the standing behaviour) and re-seed the field so the new
        // density is visible immediately, all over the screen — not
        // only at the top after a fresh fall.
        self.resetSimulation(seedAcrossScreen: true)
        self.startDisplayLinkIfNeeded()
        self.startMotionUpdates()
    }

    private func resetSimulation(seedAcrossScreen: Bool) {
        self.flakes.removeAll()
        self.resetPile()
        self.elapsed = 0.0
        self.gustStrength = 0.0
        self.gustStart = -1.0
        self.nextGustAt = CGFloat.random(in: 4.0 ... 8.0)
        let size = self.bounds.size
        guard size.width > 1.0, size.height > 1.0 else {
            return
        }
        for _ in 0 ..< self.flakeCap {
            self.flakes.append(urgramMakeFlake(width: size.width, startAtTop: !seedAcrossScreen, viewHeight: size.height))
        }
        self.updatePilePath()
    }

    private func resetPile() {
        let width = self.bounds.width
        let columns = max(1, Int(ceil(width / UrgramSnowView.columnWidth)))
        self.pileHeights = [CGFloat](repeating: 0.0, count: columns)
        self.shelfHeights = [CGFloat](repeating: 0.0, count: columns)
    }

    private func startDisplayLinkIfNeeded() {
        guard self.displayLink == nil else {
            return
        }
        let link = CADisplayLink(target: self, selector: #selector(self.step(displayLink:)))
        link.add(to: .main, forMode: .common)
        link.isPaused = self.isSimulationPaused
        self.displayLink = link
    }

    private func windAt(time: CGFloat) -> CGFloat {
        // Two slow sines sum to a ±12 pt/s wandering wind.
        var wind = 7.0 * sin(time * 0.13) + 5.0 * sin(time * 0.071 + 1.7)
        // Gust envelope: smooth in/out (sin^2 over the gust's life).
        if self.gustStart >= 0.0 {
            let progress = (time - self.gustStart) / self.gustDuration
            if progress >= 1.0 {
                self.gustStart = -1.0
                self.gustStrength = 0.0
                self.nextGustAt = time + CGFloat.random(in: 9.0 ... 20.0)
            } else {
                let envelope = sin(progress * .pi)
                wind += self.gustStrength * envelope * envelope
            }
        } else if time >= self.nextGustAt {
            self.gustStart = time
            self.gustDuration = CGFloat.random(in: 3.0 ... 7.0)
            self.gustStrength = CGFloat.random(in: 18.0 ... 35.0)
        }
        return wind
    }

    @objc private func step(displayLink: CADisplayLink) {
        let timestamp = displayLink.timestamp
        if self.lastTimestamp == 0.0 {
            self.lastTimestamp = timestamp
            return
        }
        var dt = CGFloat(timestamp - self.lastTimestamp)
        self.lastTimestamp = timestamp
        dt = min(dt, 1.0 / 20.0)
        guard dt > 0.0 else {
            return
        }
        self.elapsed += dt
        let size = self.bounds.size
        guard size.width > 1.0, size.height > 1.0, !self.pileHeights.isEmpty else {
            return
        }

        let wind = self.windAt(time: self.elapsed)
        let tiltBias = self.smoothedGravityX * 60.0

        // Spawn to the cap (a few per frame, so a cold start fills in
        // over a second or two rather than popping).
        if self.flakes.count < self.flakeCap {
            let toSpawn = min(self.flakeCap - self.flakes.count, 3)
            for _ in 0 ..< toSpawn {
                self.flakes.append(urgramMakeFlake(width: size.width, startAtTop: true, viewHeight: size.height))
            }
        }

        var kept: [UrgramFlake] = []
        kept.reserveCapacity(self.flakes.count)
        for var flake in self.flakes {
            flake.swayPhase += flake.swayRate * 2.0 * .pi * dt
            flake.x += (wind + tiltBias) * dt
            flake.y += flake.fallSpeed * dt
            let renderX = flake.x + sin(flake.swayPhase) * flake.swayAmount
            let column = min(self.pileHeights.count - 1, max(0, Int(renderX / UrgramSnowView.columnWidth)))
            // URGRAM (build 44): shelf landing first — a flake that
            // was above the navigation bar's bottom edge before this
            // frame's move (fast flakes travel several points a frame
            // and would tunnel through the shelf's landing window)
            // and whose bottom reaches the shelf surface in its
            // column deposits there, while the shelf column is below
            // its cap; a full shelf lets the flake fall through to
            // the bottom pile.
            if let shelfY = self.navShelfY, column < self.shelfHeights.count, self.shelfHeights[column] < UrgramSnowView.shelfCap, flake.y - flake.fallSpeed * dt < shelfY, flake.y + flake.radius >= shelfY - self.shelfHeights[column] {
                self.shelfHeights[column] = min(UrgramSnowView.shelfCap, self.shelfHeights[column] + flake.radius * 0.22)
                continue
            }
            // Landing: the flake reaches the pile surface in its column
            // (or the screen's bottom edge where the pile is still 0).
            let surfaceY = size.height - self.pileHeights[column]
            if flake.y + flake.radius >= surfaceY {
                self.pileHeights[column] = min(UrgramSnowView.pileCap, self.pileHeights[column] + flake.radius * 0.22)
                continue
            }
            if renderX < -24.0 || renderX > size.width + 24.0 {
                continue
            }
            kept.append(flake)
        }
        self.flakes = kept

        self.relaxHeights(&self.pileHeights)
        self.relaxHeights(&self.shelfHeights)
        self.meltHeights(&self.pileHeights, dt: dt, cap: UrgramSnowView.pileCap)
        self.meltHeights(&self.shelfHeights, dt: dt, cap: UrgramSnowView.shelfCap)
        self.updatePilePath()
        self.layoutFlakeLayers()
    }

    // Slump: material flows sideways wherever a column stands more
    // than the repose slope above its neighbour. Two passes a frame
    // keep the surface natural without visible steps. Shared by the
    // bottom pile and the navigation-bar shelf (build 44).
    private func relaxHeights(_ heights: inout [CGFloat]) {
        let limit = UrgramSnowView.repose * UrgramSnowView.columnWidth
        for _ in 0 ..< 2 {
            for index in 0 ..< heights.count {
                for neighbor in [index - 1, index + 1] where neighbor >= 0 && neighbor < heights.count {
                    let diff = heights[index] - heights[neighbor]
                    if diff > limit {
                        let transfer = (diff - limit) * 0.5
                        heights[index] -= transfer
                        heights[neighbor] += transfer
                    }
                }
            }
        }
    }

    private func meltHeights(_ heights: inout [CGFloat], dt: CGFloat, cap: CGFloat) {
        guard !heights.isEmpty else {
            return
        }
        let average = heights.reduce(0.0, +) / CGFloat(heights.count)
        guard average > cap * 0.6 else {
            return
        }
        let melt = 0.25 * dt
        for index in 0 ..< heights.count {
            heights[index] = max(0.0, heights[index] - melt)
        }
    }

    private func updatePilePath() {
        let size = self.bounds.size
        guard size.width > 1.0, size.height > 1.0, !self.pileHeights.isEmpty else {
            self.pileLayer.path = nil
            return
        }
        // Smoothed surface: quadratic curves through column midpoints.
        let path = UIBezierPath()
        let baseY = size.height
        path.move(to: CGPoint(x: 0.0, y: baseY))
        path.addLine(to: CGPoint(x: 0.0, y: baseY - self.pileHeights[0]))
        var previous = CGPoint(x: UrgramSnowView.columnWidth * 0.5, y: baseY - self.pileHeights[0])
        for index in 1 ..< self.pileHeights.count {
            let point = CGPoint(x: CGFloat(index) * UrgramSnowView.columnWidth + UrgramSnowView.columnWidth * 0.5, y: baseY - self.pileHeights[index])
            let midpoint = CGPoint(x: (previous.x + point.x) / 2.0, y: (previous.y + point.y) / 2.0)
            path.addQuadCurve(to: midpoint, controlPoint: previous)
            previous = point
        }
        path.addLine(to: CGPoint(x: size.width, y: baseY - self.pileHeights[self.pileHeights.count - 1]))
        path.addLine(to: CGPoint(x: size.width, y: baseY))
        path.close()
        // URGRAM (build 44): the navigation-bar shelf pile — the same
        // smoothed surface, anchored at the bar's bottom edge and
        // growing UP from it (snow resting on the edge line).
        if let shelfY = self.navShelfY, self.shelfHeights.count == self.pileHeights.count, self.shelfHeights.contains(where: { $0 > 0.05 }) {
            path.move(to: CGPoint(x: 0.0, y: shelfY))
            path.addLine(to: CGPoint(x: 0.0, y: shelfY - self.shelfHeights[0]))
            var previous = CGPoint(x: UrgramSnowView.columnWidth * 0.5, y: shelfY - self.shelfHeights[0])
            for index in 1 ..< self.shelfHeights.count {
                let point = CGPoint(x: CGFloat(index) * UrgramSnowView.columnWidth + UrgramSnowView.columnWidth * 0.5, y: shelfY - self.shelfHeights[index])
                let midpoint = CGPoint(x: (previous.x + point.x) / 2.0, y: (previous.y + point.y) / 2.0)
                path.addQuadCurve(to: midpoint, controlPoint: previous)
                previous = point
            }
            path.addLine(to: CGPoint(x: size.width, y: shelfY - self.shelfHeights[self.shelfHeights.count - 1]))
            path.addLine(to: CGPoint(x: size.width, y: shelfY))
            path.close()
        }
        self.pileLayer.path = path.cgPath
    }

    private func layoutFlakeLayers() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, layer) in self.flakeLayers.enumerated() {
            if index < self.flakes.count {
                let flake = self.flakes[index]
                let renderX = flake.x + sin(flake.swayPhase) * flake.swayAmount
                let diameter = flake.radius * 2.0
                layer.frame = CGRect(x: renderX - flake.radius, y: flake.y - flake.radius, width: diameter, height: diameter)
                layer.opacity = Float(flake.alpha)
                layer.isHidden = false
            } else {
                layer.isHidden = true
            }
        }
        self.pileLayer.frame = self.bounds
        CATransaction.commit()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // A width change (rotation) re-columns the heightfield; the pile
        // resets rather than stretching.
        let columns = max(1, Int(ceil(self.bounds.width / UrgramSnowView.columnWidth)))
        if columns != self.pileHeights.count {
            self.resetPile()
            self.updatePilePath()
        }
        // URGRAM (build 44): derive the navigation-bar shelf — the
        // bar's bottom edge sits at (status-bar height + the standard
        // 44pt bar height); the view fills the window, so its
        // safe-area top inset IS the status-bar height. No inset (or
        // an implausible result) disables the shelf silently.
        let topInset = self.safeAreaInsets.top
        if topInset > 0.0 {
            let candidate = topInset + 44.0
            self.navShelfY = (candidate > 20.0 && candidate < self.bounds.height - 120.0) ? candidate : nil
        } else {
            self.navShelfY = nil
        }
        self.pileLayer.frame = self.bounds
    }
}

// URGRAM (ambience — snow): owns the single snow view and applies
// UrgramSettings changes idempotently (the settings signal fires for every
// Urgram setting, not just the snow ones).
final class UrgramSnowOverlayManager {
    private var snowView: UrgramSnowView?
    private var appliedIntensity: Int = -1

    func apply(settings: UrgramSettings, containerView: UIView?) {
        if !settings.snowEnabled {
            if let snowView = self.snowView {
                snowView.removeFromSuperview()
                self.snowView = nil
                self.appliedIntensity = -1
            }
            return
        }
        guard let containerView = containerView else {
            return
        }
        if let snowView = self.snowView, snowView.superview !== containerView {
            snowView.removeFromSuperview()
            self.snowView = nil
            self.appliedIntensity = -1
        }
        if self.snowView == nil {
            let view = UrgramSnowView()
            view.frame = containerView.bounds
            view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            containerView.addSubview(view)
            self.snowView = view
        }
        if let snowView = self.snowView {
            containerView.bringSubviewToFront(snowView)
            if self.appliedIntensity != Int(settings.snowIntensity) {
                snowView.configure(intensity: Int(settings.snowIntensity))
                self.appliedIntensity = Int(settings.snowIntensity)
            }
        }
    }
}
