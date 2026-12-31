import Foundation
import UIKit
import CoreMotion
import AsyncDisplayKit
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
// - Fallen snow ACCUMULATES as a heightfield: 6pt columns; a landing
//   flake deposits ≈ radius * 0.22 of height; relaxation slumps
//   material sideways past the repose slope (0.8 * columnWidth); the
//   pile is capped at 30pt and melts slowly (~0.25 pt/s per column)
//   while its average exceeds 60% of the cap. The pile is drawn as
//   one smoothed white path (~0.95 alpha). Flakes cannot settle on
//   individual chat rows or buttons (they scroll) — the honest
//   limit, already explained to the user.
// - Build 45 (the user's correction of build 44 on device): the
//   navigation-bar shelf is GONE — he never wanted snow piling at
//   the top («ما اريد» up there); by «شريط تنقل» he meant the BOTTOM
//   bars. The pile rests ON TOP of them: its base Y is the top edge
//   of the chat input bar inside a chat/channel, else the top edge
//   of the tab bar.
// - Build 46: the shelf is found by IDENTITY, not geometry. Build
//   45's heuristic accepted ANY wide view in the window's lower
//   half, and on device a settings-page content card matched — the
//   pile formed MID-SCREEN, above the Studio preview (the user's
//   build-49 verdict). Now only the app's real bars qualify: the
//   tab bar (TabBarComponent.View, matched by reflected class name)
//   and the chat input bar (the view whose AsyncDisplayKit node is
//   a ChatTextInputPanelNode / ChatInputPanelNode, matched by the
//   node's reflected class name). Found bars are cached weakly and
//   re-validated cheaply per refresh; if NO real bar is on screen
//   (a pushed settings page, a profile), the pile anchors at the
//   raw screen bottom — never on a content view.
// - Build 47: the shelf is PER-COLUMN. The tab bar is a floating
//   Liquid Glass PILL — narrower than the screen, inset from both
//   edges — and build 46 rested the pile on the pill's top Y across
//   the FULL width, so the pile hung in mid-air left and right of
//   the pill (the user's build-50 screenshot). Now a column rests
//   on the bar's top edge only while its x-range intersects the
//   bar's horizontal span [minX, maxX]; every other column rests
//   on the raw screen bottom, and the pile's drawn base follows
//   that profile (up the step at the pill's right edge, along its
//   top, down the step at its left edge). The chat input bar spans
//   the full width, so behaviour inside chats is unchanged.
// - Build 48 (the user's build-51 verdict): the pile's ENDS at the
//   bar's edges were square — full height right up to the last
//   in-span column, then a vertical drop: white walls at both ends
//   of the floating tab bar and of the chat input bar («زوايا ثلج»
//   — not like real snow). Two fixes, both in this file: (a) an
//   EDGE TAPER — an in-span column's height allowance shrinks
//   smoothly (smoothstep) from the full 30pt cap to ~0 over the
//   26pt nearest the span's edge, enforced at deposit time and
//   again after the slump pass, with clamped excess cascading
//   outward off the bar's end onto the ground pile; (b) the drawn
//   shelf profile is SMOOTHED (smoothedShelfBaseY): within the
//   same 26pt OUTSIDE the span the base eases from the screen
//   bottom up to the bar's top instead of stepping vertically,
//   and both the pile surface and the path's bottom boundary
//   follow that eased profile — no vertical segments anywhere in
//   the path.
// - Build 49 (the user's build-52 verdict, superseding builds 47
//   and 48): «خلي ثلج ينزل بس بنهاية من تحت» — make the snow land
//   ONLY at the very bottom. When the pile rested on the
//   navigation/input bars it never came out right, so bar-top
//   piles are abandoned entirely: barShelvesEnabled is false,
//   deriveBottomShelf always resolves to the screen-bottom
//   fallback across the full width, and the build-48 taper and
//   smoothing reduce to their flat-bottom cases (plain 30pt cap
//   everywhere, smoothed base == the bottom everywhere). The bar
//   machinery stays in the file, unreachable, in case a future
//   order revives it.
// - Build 45: the snow REACTS TO TOUCH. A passive gesture recognizer
//   on the container view (cancelsTouchesInView = false, no delays,
//   simultaneous recognition allowed) feeds touch points into the
//   simulation without ever blocking, delaying or consuming a UI
//   touch: flakes within ~70pt of an active touch get a radial +
//   swirl impulse plus a drag from the touch's own velocity, decaying
//   with a ~0.22s half-life — stirring a finger through the snowfall
//   visibly pushes it around.
// - Build 45 (performance — the user reports settings scrolling
//   stutters and the always-on window-level simulation is the prime
//   suspect): the pile CGPath is rebuilt only when some column has
//   moved ≥0.5pt since the last drawn path (or the shelf Y moved);
//   the per-frame loop mutates a reused scratch buffer instead of
//   allocating a kept-flakes array, and the slump pass no longer
//   allocates neighbour arrays per column.
// - The heightfield resets when snow is toggled off, when intensity
//   changes, and on relaunch (the view is recreated).
//
// What correct looks like (for the frame-by-frame check this repo's
// AGENTS.md asks for — judged from the CI simulator screenshots and the
// user's device, as this workspace has no local simulator): flakes of
// clearly mixed sizes drift down at mixed speeds, nearer ones visibly
// faster; the whole field leans with gusts and with device tilt; a
// white pile with a soft uneven surface grows along the very
// bottom edge of the screen, across the full width, within a
// minute and never exceeds ~30pt (build 49: it never rests on the
// tab bar or the chat input bar — those bars stay clean, flakes
// fall past them and land at the screen's bottom edge); nothing
// accumulates at the top;
// stirring a finger through the snowfall pushes flakes aside and
// they settle back within a second; switching intensity light →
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
    // URGRAM (build 45): touch impulse velocity (pt/s), added on top
    // of the wind/sway/fall motion and decayed every frame.
    var vx: CGFloat = 0.0
    var vy: CGFloat = 0.0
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

// URGRAM (build 45): passive touch observer for the snow. A gesture
// recognizer that never leaves the .possible state, cancels nothing
// and delays nothing: it only REPORTS touch points (with a velocity
// estimate) to the snow view. Attached to the container view (the
// snow view itself is interaction-disabled), with simultaneous
// recognition allowed so it never competes with the app's own
// recognizers.
private final class UrgramSnowTouchObserver: UIGestureRecognizer, UIGestureRecognizerDelegate {
    var onTouch: ((ObjectIdentifier, CGPoint, CGPoint, Bool) -> Void)?
    private var lastPoints: [ObjectIdentifier: (point: CGPoint, time: CFTimeInterval)] = [:]

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        self.cancelsTouchesInView = false
        self.delaysTouchesBegan = false
        self.delaysTouchesEnded = false
        self.delegate = self
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        return true
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        guard let view = self.view else {
            return
        }
        let now = CACurrentMediaTime()
        for touch in touches {
            let id = ObjectIdentifier(touch)
            let location = touch.location(in: view)
            self.lastPoints[id] = (location, now)
            self.onTouch?(id, location, .zero, false)
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesMoved(touches, with: event)
        guard let view = self.view else {
            return
        }
        let now = CACurrentMediaTime()
        for touch in touches {
            let id = ObjectIdentifier(touch)
            let location = touch.location(in: view)
            var velocity = CGPoint.zero
            if let last = self.lastPoints[id] {
                let dt = CGFloat(max(0.001, now - last.time))
                velocity = CGPoint(x: (location.x - last.point.x) / dt, y: (location.y - last.point.y) / dt)
            }
            self.lastPoints[id] = (location, now)
            self.onTouch?(id, location, velocity, false)
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesEnded(touches, with: event)
        for touch in touches {
            let id = ObjectIdentifier(touch)
            self.lastPoints[id] = nil
            self.onTouch?(id, .zero, .zero, true)
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesCancelled(touches, with: event)
        for touch in touches {
            let id = ObjectIdentifier(touch)
            self.lastPoints[id] = nil
            self.onTouch?(id, .zero, .zero, true)
        }
    }

    override func reset() {
        super.reset()
        self.lastPoints.removeAll()
    }
}

final class UrgramSnowView: UIView {
    // URGRAM (build 44): pool sized to the heavy cap (340) plus margin.
    private static let maxFlakes = 360
    private static let columnWidth: CGFloat = 6.0
    private static let pileCap: CGFloat = 30.0
    private static let repose: CGFloat = 0.8
    // URGRAM (build 48): width of the rounded end zone at each edge
    // of the bar's span — the pile's height allowance tapers to ~0
    // over this distance inside the span, and the drawn shelf base
    // eases between the bar's top and the screen bottom over the
    // same distance outside it.
    private static let taperWidth: CGFloat = 26.0
    // URGRAM (build 49): user order — the pile accumulates ONLY at
    // the very bottom of the screen. On-bar piles (the build 46–48
    // identity-matched bar shelves with their per-column spans and
    // tapered ends) never came out right on device, so bar shelves
    // are DISABLED: deriveBottomShelf always resolves to the
    // screen-bottom fallback (full width), and no code path can
    // produce a raised shelf while this is false. The bar-matching
    // machinery is kept intact below; flip this to true to restore
    // the build 47/48 behaviour.
    private static let barShelvesEnabled: Bool = false

    private var flakeLayers: [CALayer] = []
    private let pileLayer = CAShapeLayer()
    private var flakes: [UrgramFlake] = []
    // URGRAM (build 45): reused scratch buffer for the per-frame
    // kept-flakes pass — no per-frame allocation in steady state.
    private var flakeScratch: [UrgramFlake] = []
    private var pileHeights: [CGFloat] = []
    // URGRAM (build 45): the bottom shelf — the Y (view coordinates)
    // of the top edge of the bottom bar the pile rests on (the chat
    // input bar inside a chat/channel, else the tab bar), derived
    // from the window hierarchy; falls back to the view's bottom
    // edge. The build-44 navigation-bar shelf is removed entirely.
    // URGRAM (build 47): the shelf also carries the bar's horizontal
    // span — the floating tab-bar pill is inset from the screen
    // edges, and only columns intersecting [minX, maxX] rest on the
    // bar; the rest fall to the screen bottom (see shelfBaseY).
    // With no bar, the span is the full width and the Y is the
    // view's bottom edge, which reduces to the old behaviour.
    private var bottomShelfY: CGFloat = 0.0
    private var bottomShelfMinX: CGFloat = 0.0
    private var bottomShelfMaxX: CGFloat = 0.0
    private var lastShelfRefresh: CGFloat = -1.0
    // URGRAM (build 45): pile-path cache — the path is rebuilt only
    // when a column moved ≥0.5pt since the last drawn snapshot or
    // the shelf Y moved with it.
    // URGRAM (build 47): the snapshot also covers the shelf span.
    private var drawnPileHeights: [CGFloat] = []
    private var drawnShelfY: CGFloat = -1.0
    private var drawnShelfMinX: CGFloat = -1.0
    private var drawnShelfMaxX: CGFloat = -1.0
    // URGRAM (build 45): live touch points fed by the passive
    // observer, keyed by touch identity.
    private var activeTouches: [ObjectIdentifier: (point: CGPoint, velocity: CGPoint, updatedAt: CGFloat)] = [:]
    // URGRAM (build 46, G): flat snapshot of the active touches,
    // rebuilt by the observer callback whenever the set changes
    // (touch events are rare), so the per-frame simulation loop
    // never iterates the dictionary.
    private var touchSnapshot: [(point: CGPoint, velocity: CGPoint)] = []
    private var touchObserver: UrgramSnowTouchObserver?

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

    // URGRAM (build 45): the passive touch observer lives on the
    // container view (this view never receives touches itself). The
    // manager always frames this view at the container's bounds, so
    // container coordinates == this view's coordinates.
    override func didMoveToSuperview() {
        super.didMoveToSuperview()
        if let observer = self.touchObserver {
            observer.view?.removeGestureRecognizer(observer)
            self.touchObserver = nil
        }
        self.activeTouches.removeAll()
        guard let superview = self.superview else {
            return
        }
        let observer = UrgramSnowTouchObserver(target: nil, action: nil)
        observer.onTouch = { [weak self] id, point, velocity, ended in
            guard let self = self else {
                return
            }
            if ended {
                self.activeTouches[id] = nil
            } else {
                self.activeTouches[id] = (point, velocity, self.elapsed)
            }
            self.touchSnapshot = self.activeTouches.values.map { (point: $0.point, velocity: $0.velocity) }
        }
        superview.addGestureRecognizer(observer)
        self.touchObserver = observer
    }

    // URGRAM (build 46): the bottom shelf is found by IDENTITY, not
    // geometry (see the header note). The two real bars:
    // - tab bar: TabBarComponent.View — the component view hosted by
    //   TabBarControllerNode (`self.tabBarView.view as?
    //   TabBarComponent.View`, TabBarContollerNode.swift). Its
    //   reflected class name is
    //   "TabBarComponent.TabBarComponent.View" (module + nesting).
    // - chat input bar: the view whose AsyncDisplayKit node is a
    //   ChatTextInputPanelNode (the concrete message input panel) or
    //   its base class ChatInputPanelNode — matched on the NODE's
    //   reflected class name, because the node's view is a generic
    //   _ASDisplayView whose own class name identifies nothing.
    // TelegramUI's BUILD does not depend on the TabBarComponent
    // module, so both matches are by name, not by type.
    private weak var cachedTabBarView: UIView?
    private weak var cachedInputPanelView: UIView?
    private var shelfWalkCooldownUntil: CFTimeInterval = 0.0

    // Validity guard for an already-identified bar (identity decided
    // the match; this only rejects a bar that has left the window,
    // been hidden, or collapsed): in this window, visible, sanely
    // sized, bottom edge at the window's bottom band.
    // URGRAM (build 47): returns the bar's full rect, not just its
    // top Y — the pile needs the horizontal span too (per-column
    // shelf).
    private func urgramShelfRect(forBar view: UIView) -> CGRect? {
        guard view.window === self.window, !view.isHidden, view.alpha >= 0.05 else {
            return nil
        }
        let rect = view.convert(view.bounds, to: self)
        guard rect.width >= self.bounds.width * 0.5, rect.height >= 30.0, rect.height <= 160.0, rect.maxY <= self.bounds.height + 2.0, rect.maxY >= self.bounds.height - 220.0 else {
            return nil
        }
        return rect
    }

    private func setShelf(rect: CGRect) {
        self.bottomShelfY = rect.minY
        self.bottomShelfMinX = rect.minX
        self.bottomShelfMaxX = rect.maxX
    }

    private func setShelfFallback() {
        self.bottomShelfY = self.bounds.height
        self.bottomShelfMinX = 0.0
        self.bottomShelfMaxX = self.bounds.width
    }

    // URGRAM (build 47): the pile base for a column at x — the bar's
    // top edge while x intersects the bar's span, the raw screen
    // bottom everywhere else. O(1): two comparisons against the
    // span cached at the last shelf re-validation.
    private func shelfBaseY(forX x: CGFloat, height: CGFloat) -> CGFloat {
        guard self.bottomShelfY > 0.0 else {
            return height
        }
        if self.bottomShelfMaxX > self.bottomShelfMinX, x >= self.bottomShelfMinX, x <= self.bottomShelfMaxX {
            return min(self.bottomShelfY, height)
        }
        return height
    }

    // URGRAM (build 48): the DRAWN shelf base — shelfBaseY with its
    // vertical steps at the span edges eased into smooth slopes.
    // Within taperWidth OUTSIDE the span, the base rises from the
    // screen bottom to the bar's top along a smoothstep (and falls
    // symmetrically past the far edge); inside the span and far
    // outside it, it is exactly shelfBaseY. Both the pile surface
    // and the path's bottom boundary are drawn against this
    // profile, so the filled pile has no vertical segment at the
    // bar's ends: the surface descends along the taper slope and
    // the skirt of snow against the bar's end thins smoothly down
    // to the ground. (The simulation's landing check keeps using
    // the un-eased shelfBaseY plus the taper-capped heights — see
    // pileAllowance.)
    private func smoothedShelfBaseY(forX x: CGFloat, height: CGFloat, width: CGFloat) -> CGFloat {
        let raw = self.shelfBaseY(forX: x, height: height)
        guard self.bottomShelfY > 0.0 else {
            return raw
        }
        let shelfY = min(self.bottomShelfY, height)
        guard shelfY < height else {
            return raw
        }
        let spanMinX = min(max(self.bottomShelfMinX, 0.0), width)
        let spanMaxX = min(max(self.bottomShelfMaxX, 0.0), width)
        guard spanMaxX > spanMinX else {
            return raw
        }
        if x < spanMinX {
            let distance = spanMinX - x
            if distance < UrgramSnowView.taperWidth {
                let t = 1.0 - distance / UrgramSnowView.taperWidth
                let s = t * t * (3.0 - 2.0 * t)
                return height + (shelfY - height) * s
            }
        } else if x > spanMaxX {
            let distance = x - spanMaxX
            if distance < UrgramSnowView.taperWidth {
                let t = 1.0 - distance / UrgramSnowView.taperWidth
                let s = t * t * (3.0 - 2.0 * t)
                return height + (shelfY - height) * s
            }
        }
        return raw
    }

    // URGRAM (build 48): the maximum pile height allowed in the
    // column whose centre is x — the EDGE TAPER. Inside the bar's
    // span, the allowance falls from the full pile cap to ~0 over
    // the taperWidth nearest either span edge, following a
    // smoothstep so the mound's end is rounded, not a cliff.
    // Outside the span (the ground pile beside the bar) — and
    // whenever no real bar shelf is active (the screen-bottom
    // fallback puts the shelf AT the bottom, so there is no edge
    // to taper at) — the allowance is the plain cap, exactly the
    // pre-48 behaviour.
    private func pileAllowance(forColumnCenterX x: CGFloat, height: CGFloat) -> CGFloat {
        guard self.bottomShelfY > 0.0, self.bottomShelfY < height, self.bottomShelfMaxX > self.bottomShelfMinX else {
            return UrgramSnowView.pileCap
        }
        guard x >= self.bottomShelfMinX, x <= self.bottomShelfMaxX else {
            return UrgramSnowView.pileCap
        }
        let edgeDistance = min(x - self.bottomShelfMinX, self.bottomShelfMaxX - x)
        if edgeDistance >= UrgramSnowView.taperWidth {
            return UrgramSnowView.pileCap
        }
        let t = max(0.0, edgeDistance) / UrgramSnowView.taperWidth
        let s = t * t * (3.0 - 2.0 * t)
        return UrgramSnowView.pileCap * s
    }

    private func deriveBottomShelf() {
        // URGRAM (build 49): bar shelves are disabled by user order
        // (see barShelvesEnabled) — the pile rests ONLY at the very
        // bottom of the screen, so derivation always resolves to
        // the fallback state (shelf Y = the view's bottom edge,
        // span = full width), exactly the state the no-bar path has
        // always produced. setShelf(rect:) — the only writer of a
        // raised shelf — is unreachable while the switch is off.
        if !UrgramSnowView.barShelvesEnabled {
            self.setShelfFallback()
            return
        }
        guard let window = self.window, self.bounds.width > 1.0, self.bounds.height > 1.0 else {
            self.setShelfFallback()
            return
        }
        // Steady state: re-validate the cached bars in O(1). The
        // input bar wins when present (inside a chat it is the bar
        // the user's eye is on; the tab bar is hidden there anyway).
        if let inputPanel = self.cachedInputPanelView, let rect = self.urgramShelfRect(forBar: inputPanel) {
            self.setShelf(rect: rect)
            return
        }
        if let tabBar = self.cachedTabBarView, let rect = self.urgramShelfRect(forBar: tabBar) {
            self.setShelf(rect: rect)
            return
        }
        // No valid cached bar: walk the window hierarchy ONCE to
        // (re)discover the real bars by class identity. A fruitless
        // walk (a bar-less page) is not retried for a second, so
        // sitting on such a page costs no repeated full walks.
        let now = CACurrentMediaTime()
        guard now >= self.shelfWalkCooldownUntil else {
            self.setShelfFallback()
            return
        }
        var foundTabBar: UIView?
        var foundInputPanel: UIView?
        func walk(_ view: UIView) {
            if view === self {
                return
            }
            if view.isHidden || view.alpha < 0.05 {
                return
            }
            if foundTabBar == nil, String(reflecting: type(of: view)).hasSuffix("TabBarComponent.View") {
                foundTabBar = view
            }
            if foundInputPanel == nil, let node = view.asyncdisplaykit_node {
                let nodeName = String(reflecting: type(of: node))
                if nodeName.hasSuffix("ChatTextInputPanelNode") || nodeName.hasSuffix("ChatInputPanelNode") {
                    foundInputPanel = view
                }
            }
            if foundTabBar != nil && foundInputPanel != nil {
                return
            }
            for subview in view.subviews {
                walk(subview)
            }
        }
        walk(window)
        self.cachedTabBarView = foundTabBar
        self.cachedInputPanelView = foundInputPanel
        if let inputPanel = foundInputPanel, let rect = self.urgramShelfRect(forBar: inputPanel) {
            self.setShelf(rect: rect)
            return
        }
        if let tabBar = foundTabBar, let rect = self.urgramShelfRect(forBar: tabBar) {
            self.setShelf(rect: rect)
            return
        }
        self.shelfWalkCooldownUntil = now + 1.0
        self.setShelfFallback()
    }

    private func refreshBottomShelf() {
        self.deriveBottomShelf()
        self.lastShelfRefresh = self.elapsed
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
        // Invalidate the drawn-path snapshot so the cleared pile is
        // redrawn on the next pass.
        self.drawnPileHeights = []
        self.drawnShelfY = -1.0
        self.drawnShelfMinX = -1.0
        self.drawnShelfMaxX = -1.0
    }

    private func startDisplayLinkIfNeeded() {
        guard self.displayLink == nil else {
            return
        }
        let link = CADisplayLink(target: self, selector: #selector(self.step(displayLink:)))
        // URGRAM (build 46, G): ProMotion. The app already opts in —
        // CADisableMinimumFrameDurationOnPhone is <true/> in the
        // Info.plist fragment (Telegram/BUILD) and the Display
        // framework's list links already request up to 120Hz — but
        // this private link never asked for a rate, so the snow
        // stepped at the link's default cadence. Request the
        // device's maximum; the step's dt already comes from the
        // link's real timestamps, so a 120Hz cadence needs no other
        // change (no fixed-step judder).
        if #available(iOS 15.0, *) {
            let maxRate = Float(UIScreen.main.maximumFramesPerSecond)
            if maxRate > 60.0 {
                link.preferredFrameRateRange = CAFrameRateRange(minimum: 30.0, maximum: maxRate, preferred: maxRate)
            }
        }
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

        // URGRAM (build 45): keep the bottom shelf glued to the real
        // bars — re-derived a few times a second so entering/leaving
        // a chat moves the pile from the tab bar to the input bar
        // and back. (Build 46: the re-derivation is a cached-bar
        // re-validation in the steady state — see deriveBottomShelf.)
        // URGRAM (build 49): with bar shelves disabled the refresh
        // simply re-stamps the screen-bottom fallback, keeping the
        // pile's base glued to the bottom edge across bounds changes.
        if self.lastShelfRefresh < 0.0 || self.elapsed - self.lastShelfRefresh >= 0.25 {
            self.refreshBottomShelf()
        }

        let wind = self.windAt(time: self.elapsed)
        let tiltBias = self.smoothedGravityX * 60.0
        // URGRAM (build 46, G): the touch snapshot maintained by the
        // observer callback — no per-frame dictionary access.
        let touches = self.touchSnapshot
        // Touch impulse decay: ~0.22s half-life.
        let velocityDecay = CGFloat(pow(0.5, Double(dt) / 0.22))

        // Spawn to the cap (a few per frame, so a cold start fills in
        // over a second or two rather than popping).
        if self.flakes.count < self.flakeCap {
            let toSpawn = min(self.flakeCap - self.flakes.count, 3)
            for _ in 0 ..< toSpawn {
                self.flakes.append(urgramMakeFlake(width: size.width, startAtTop: true, viewHeight: size.height))
            }
        }

        // URGRAM (build 45): kept flakes go into the reused scratch
        // buffer (capacity kept) instead of a fresh array per frame.
        self.flakeScratch.removeAll(keepingCapacity: true)
        for var flake in self.flakes {
            flake.swayPhase += flake.swayRate * 2.0 * .pi * dt
            // URGRAM (build 45): touch interaction — flakes within
            // ~70pt of an active touch are pushed radially away from
            // it, swirled around it, and dragged along with the
            // touch's own velocity.
            if !touches.isEmpty {
                let centerX = flake.x + sin(flake.swayPhase) * flake.swayAmount
                for touch in touches {
                    let dx = centerX - touch.point.x
                    let dy = flake.y - touch.point.y
                    let distance = hypot(dx, dy)
                    if distance < 70.0, distance > 0.01 {
                        let falloff = 1.0 - distance / 70.0
                        let radial = 900.0 * falloff / distance
                        flake.vx += (dx * radial - dy * radial * 0.45 + touch.velocity.x * 1.6 * falloff) * dt
                        flake.vy += (dy * radial + dx * radial * 0.45 + touch.velocity.y * 1.6 * falloff) * dt
                    }
                }
                flake.vx = max(-500.0, min(500.0, flake.vx))
                flake.vy = max(-500.0, min(500.0, flake.vy))
            }
            flake.vx *= velocityDecay
            flake.vy *= velocityDecay
            flake.x += (wind + tiltBias + flake.vx) * dt
            flake.y += (flake.fallSpeed + flake.vy) * dt
            let renderX = flake.x + sin(flake.swayPhase) * flake.swayAmount
            let column = min(self.pileHeights.count - 1, max(0, Int(renderX / UrgramSnowView.columnWidth)))
            // Landing: the flake reaches the pile surface in its
            // column — the pile rests on the bottom shelf (the top
            // edge of the input bar / tab bar), or on the screen's
            // bottom edge where no bar was found.
            // URGRAM (build 47): the shelf is per-column — over the
            // floating tab-bar pill's span the surface is the pill's
            // top; outside the span it is the screen bottom, so
            // flakes beside the pill fall all the way down instead
            // of landing on air.
            let columnCenterX = CGFloat(column) * UrgramSnowView.columnWidth + UrgramSnowView.columnWidth * 0.5
            let surfaceY = self.shelfBaseY(forX: columnCenterX, height: size.height) - self.pileHeights[column]
            if flake.y + flake.radius >= surfaceY {
                // URGRAM (build 48): the deposit is capped by the
                // column's taper allowance (pileAllowance), not
                // just the pile cap — heights are taper-capped at
                // every write (here, and in enforceTaper after the
                // slump pass), so the landing surface computed
                // above (base minus height) IS the tapered surface
                // a flake visually lands on, in the taper zone too.
                self.pileHeights[column] = min(self.pileAllowance(forColumnCenterX: columnCenterX, height: size.height), self.pileHeights[column] + flake.radius * 0.22)
                continue
            }
            if renderX < -24.0 || renderX > size.width + 24.0 {
                continue
            }
            self.flakeScratch.append(flake)
        }
        swap(&self.flakes, &self.flakeScratch)

        self.relaxHeights(&self.pileHeights)
        self.meltHeights(&self.pileHeights, dt: dt, cap: UrgramSnowView.pileCap)
        // URGRAM (build 48): the slump pass can push a taper-zone
        // column back above its allowance (it moves raw heights,
        // blind to the taper) — re-apply the taper caps before
        // drawing, cascading the excess off the bar's ends.
        self.enforceTaper(height: size.height)
        self.updatePilePath()
        self.layoutFlakeLayers()
    }

    // Slump: material flows sideways wherever a column stands more
    // than the repose slope above its neighbour. Two passes a frame
    // keep the surface natural without visible steps.
    // URGRAM (build 45): the neighbour pairs are spelled out — the
    // old `[index - 1, index + 1]` literal allocated two arrays per
    // column per pass in the frame callback.
    private func relaxHeights(_ heights: inout [CGFloat]) {
        let limit = UrgramSnowView.repose * UrgramSnowView.columnWidth
        for _ in 0 ..< 2 {
            for index in 0 ..< heights.count {
                if index > 0 {
                    let neighbor = index - 1
                    let diff = heights[index] - heights[neighbor]
                    if diff > limit {
                        let transfer = (diff - limit) * 0.5
                        heights[index] -= transfer
                        heights[neighbor] += transfer
                    }
                }
                if index + 1 < heights.count {
                    let neighbor = index + 1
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

    // URGRAM (build 48): enforce the edge taper (pileAllowance) on
    // the settled heightfield, once per step after slump and melt.
    // Taper columns are processed innermost-first on each side,
    // and a clamped column's excess is handed to the next column
    // outward — so surplus snow slides along the taper and off the
    // bar's end onto the ground pile (whose own height is still
    // capped at the plain pile cap when it receives) instead of
    // vanishing; only snow pushed past that ground cap, or off a
    // screen edge on a full-width bar, is removed. The midpoint
    // split keeps the two sides disjoint even on a bar narrower
    // than two taper widths.
    private func enforceTaper(height: CGFloat) {
        guard self.bottomShelfY > 0.0, self.bottomShelfY < height, self.bottomShelfMaxX > self.bottomShelfMinX, self.pileHeights.count > 1 else {
            return
        }
        let spanMinX = self.bottomShelfMinX
        let spanMaxX = self.bottomShelfMaxX
        let midX = (spanMinX + spanMaxX) * 0.5
        let taper = UrgramSnowView.taperWidth
        let count = self.pileHeights.count
        // Left end, innermost first (descending index), so each
        // clamped column's excess lands on a column that is either
        // processed later in this same pass (and clamps by its own,
        // smaller allowance) or is the first ground column past the
        // edge (capped at the plain pile cap on receipt).
        for index in (0 ..< count).reversed() {
            let centerX = CGFloat(index) * UrgramSnowView.columnWidth + UrgramSnowView.columnWidth * 0.5
            guard centerX >= spanMinX, centerX < spanMinX + taper, centerX <= midX else {
                continue
            }
            let allowance = self.pileAllowance(forColumnCenterX: centerX, height: height)
            if self.pileHeights[index] > allowance {
                let excess = self.pileHeights[index] - allowance
                self.pileHeights[index] = allowance
                if index > 0 {
                    self.pileHeights[index - 1] += excess
                    if centerX - UrgramSnowView.columnWidth < spanMinX {
                        self.pileHeights[index - 1] = min(UrgramSnowView.pileCap, self.pileHeights[index - 1])
                    }
                }
            }
        }
        // Right end, innermost first (ascending index) — mirror of
        // the left pass.
        for index in 0 ..< count {
            let centerX = CGFloat(index) * UrgramSnowView.columnWidth + UrgramSnowView.columnWidth * 0.5
            guard centerX <= spanMaxX, centerX > spanMaxX - taper, centerX > midX else {
                continue
            }
            let allowance = self.pileAllowance(forColumnCenterX: centerX, height: height)
            if self.pileHeights[index] > allowance {
                let excess = self.pileHeights[index] - allowance
                self.pileHeights[index] = allowance
                if index + 1 < count {
                    self.pileHeights[index + 1] += excess
                    if centerX + UrgramSnowView.columnWidth > spanMaxX {
                        self.pileHeights[index + 1] = min(UrgramSnowView.pileCap, self.pileHeights[index + 1])
                    }
                }
            }
        }
    }

    private func updatePilePath() {
        let size = self.bounds.size
        guard size.width > 1.0, size.height > 1.0, !self.pileHeights.isEmpty else {
            self.pileLayer.path = nil
            self.drawnPileHeights = []
            self.drawnShelfY = -1.0
            self.drawnShelfMinX = -1.0
            self.drawnShelfMaxX = -1.0
            return
        }
        // URGRAM (build 45): rebuilding the smoothed path every frame
        // was pure waste — the surface moves by fractions of a point.
        // Skip unless some column moved ≥0.5pt since the last drawn
        // snapshot or the shelf Y moved with it; deposits accumulate
        // against the snapshot, so the redraw fires exactly when the
        // change becomes visible.
        // URGRAM (build 47): the snapshot comparison also covers the
        // shelf span — the pill appearing/disappearing redraws the
        // pile's base profile even when no column moved.
        if self.drawnPileHeights.count == self.pileHeights.count, abs(self.drawnShelfY - self.bottomShelfY) < 0.5, abs(self.drawnShelfMinX - self.bottomShelfMinX) < 0.5, abs(self.drawnShelfMaxX - self.bottomShelfMaxX) < 0.5 {
            var moved = false
            for index in 0 ..< self.pileHeights.count {
                if abs(self.pileHeights[index] - self.drawnPileHeights[index]) >= 0.5 {
                    moved = true
                    break
                }
            }
            if !moved {
                return
            }
        }
        // Smoothed surface: quadratic curves through column midpoints.
        // URGRAM (build 45): the pile's base is the bottom shelf — it
        // sits ON the bar's top edge and grows up from it; with the
        // screen-bottom fallback baseY == size.height, as before.
        // URGRAM (build 47): every column's surface point now stands
        // on ITS OWN base (shelfBaseY): the bar's top over the bar's
        // span, the screen bottom outside it — and the path's bottom
        // boundary traces that same profile instead of one straight
        // line (see the trace below).
        // URGRAM (build 48): both the surface points and the bottom
        // boundary now stand on the SMOOTHED base
        // (smoothedShelfBaseY), whose span-edge steps are eased
        // slopes — combined with the taper-capped heights, the
        // pile's silhouette has no vertical segment at the bar's
        // ends.
        let height = size.height
        func surfacePoint(_ index: Int) -> CGPoint {
            let centerX = CGFloat(index) * UrgramSnowView.columnWidth + UrgramSnowView.columnWidth * 0.5
            return CGPoint(x: centerX, y: self.smoothedShelfBaseY(forX: centerX, height: height, width: size.width) - self.pileHeights[index])
        }
        let path = UIBezierPath()
        let leftBaseY = self.smoothedShelfBaseY(forX: 0.0, height: height, width: size.width)
        path.move(to: CGPoint(x: 0.0, y: leftBaseY))
        path.addLine(to: CGPoint(x: 0.0, y: leftBaseY - self.pileHeights[0]))
        var previous = surfacePoint(0)
        for index in 1 ..< self.pileHeights.count {
            let point = surfacePoint(index)
            let midpoint = CGPoint(x: (previous.x + point.x) / 2.0, y: (previous.y + point.y) / 2.0)
            path.addQuadCurve(to: midpoint, controlPoint: previous)
            previous = point
        }
        let rightBaseY = self.smoothedShelfBaseY(forX: size.width, height: height, width: size.width)
        path.addLine(to: CGPoint(x: size.width, y: rightBaseY - self.pileHeights[self.pileHeights.count - 1]))
        // Bottom boundary, traced right-to-left along the smoothed
        // shelf profile, sampled at every column centre: from the
        // right edge along the screen bottom, up the eased slope at
        // the bar's right end, along the bar's top, down the eased
        // slope at its left end, and back along the screen bottom.
        // The points are built left-to-right and walked in reverse.
        // No bar — or a full-width bar — yields a single straight
        // base line, exactly the pre-47 path.
        var bottomPoints: [CGPoint] = [CGPoint(x: 0.0, y: leftBaseY)]
        for index in 0 ..< self.pileHeights.count {
            let centerX = CGFloat(index) * UrgramSnowView.columnWidth + UrgramSnowView.columnWidth * 0.5
            bottomPoints.append(CGPoint(x: centerX, y: self.smoothedShelfBaseY(forX: centerX, height: height, width: size.width)))
        }
        bottomPoints.append(CGPoint(x: size.width, y: rightBaseY))
        for point in bottomPoints.reversed() {
            path.addLine(to: point)
        }
        path.close()
        self.pileLayer.path = path.cgPath
        self.drawnPileHeights = self.pileHeights
        self.drawnShelfY = self.bottomShelfY
        self.drawnShelfMinX = self.bottomShelfMinX
        self.drawnShelfMaxX = self.bottomShelfMaxX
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
        // URGRAM (build 45): layout changes (rotation, window resize)
        // re-derive the bottom shelf immediately; the simulation also
        // refreshes it a few times a second for navigation changes.
        if self.window != nil {
            self.refreshBottomShelf()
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
        // URGRAM: the snowfall switch alone controls the overlay.
        // Holiday look must not keep snow falling after it is turned off.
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
