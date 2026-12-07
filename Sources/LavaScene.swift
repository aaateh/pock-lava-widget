//
//  LavaScene.swift
//  Lava widget for Pock (Touch Bar) — «Лава-лампа»
//
//  From Uiverse.io by Yaseen549 - https://uiverse.io/Yaseen549/sweet-mayfly-18
//  MIT License, Copyright (c) Yaseen549 (Yaseen)
//
//  Pure logic shared between the widget binary and the standalone test:
//  the geometry of the horizontal plasma vial, the slowed-down (×8)
//  antigrav-flow droplet cycles, the pool / hue / pulse cycles, the CSS
//  cubic-bezier timing, the gooey threshold (feColorMatrix alpha row), the
//  wide-mode toggle with its layout (LavaState / LavaLayout) and
//  the sleep/visibility gate. Only Foundation + CoreGraphics — no PockKit,
//  no AppKit, no Core Image — so the test binary builds without the shim.
//
//  Geometry. The source vial is 80 × 200 CSS px, long axis = height. Here
//  the capsule LIES: 120 × 26 pt compact, up to 760 × 26 pt wide, long
//  axis = X (the Touch Bar panel is 30pt, so 2pt margins top/bottom). The
//  vial is turned 90° clockwise:
//  source bottom (the pool) → LEFT end, source top (the small pool) →
//  RIGHT end, source left → TOP. Two scales:
//    • across  (source width 80  → 26pt): sizes of every blob and the
//      cross-axis position — a uniform scale, so the gooey picture keeps
//      the original proportions;
//    • along   (source length 200): the pool-centre span. A droplet starts
//      in the centre of the left pool and travels to the centre of the
//      right pool, whatever the real capsule width is — the old
//      translateY × alongScale mapping stopped ~100pt short in a wide
//      capsule, because the pools are sized by the ACROSS scale.
//
//  Colour. The source paints EVERY blob (droplet or pool) with its own
//  `linear-gradient(180deg, #00ffcc 10%, #0066ff 90%)`, and antigrav-flow
//  rotates the droplet — so each droplet's gradient spins with it. Measured
//  against the reference, that reads as a crooked gradient: the colour runs
//  diagonally or across the capsule (−88°…141°), goes back and forth along
//  the axis (up to 4 turns) and the pools never reach the pure colours. The
//  widget therefore uses ONE smooth linear gradient along the long axis —
//  the same two colours and stops, turned with the vial: blue #0066ff at
//  the pool end (left), cyan #00ffcc at the far end (right) — and every
//  blob takes the colour of its position (LavaGradient).
//
//  A tap on the widget cycles through seven such colour pairs — classic
//  lava-lamp neons (LavaPalettes); the choice is remembered in
//  UserDefaults (LavaPaletteStore) and survives a Pock restart.
//
//  Wide mode. A LONG PRESS (0.6 s) flips compact ⇌ wide: the width
//  constraint (priority 999) grows from 120pt to the WHOLE Pock bar over
//  0.4 s (756pt on this Mac, capped at 760pt) — no hardcoded system inset.
//  The lamp gets the highest visibility priority and the other Pock items
//  the lowest, so the host's NSTouchBarView hides/detaches the ones that no
//  longer fit and gives the lamp the whole bar; the original priorities are
//  restored exactly on compact. The next long press brings them back. The expanded
//  state is persisted (`lava.isWide`): a fresh instance created after Pock
//  rebuilds the bar restores wide instead of silently collapsing, and no
//  timer ever rolls the mode back. The scene clock runs ×8 when compact and
//  ×12 when wide (sceneRate 2/3) and keeps its accumulated seconds across a
//  switch, so nothing jumps. Both modes render at full quality 2x / 12 fps.
//  The droplet set follows the MODE: 5 in the compact capsule, 10 large ones
//  when wide, each in its own local convection orbit with aperiodic fBm noise;
//  contacts merge/split emergently by area and centre of mass.
//

import Foundation
import CoreGraphics

// MARK: - Configuration (every tunable of the widget in one place)

struct LavaConfig {

    /// Slowdown relative to the Uiverse original: ALL cycles (droplets,
    /// pools, hue, pulse) last this many times longer. 8 = twice the first
    /// release (×4): droplets 24…44 s, pools 32 / 24 s, hue 48 s, pulse 32 s.
    var speedMultiplier: Double = 8

    /// Capsule size in points (panel height is 30pt; 2pt margins).
    var capsuleSize = CGSize(width: 120, height: 26)
    /// Panel height of a Pock widget view.
    var panelHeight: CGFloat = 30
    /// Backing-store scale of the rendered frame (Touch Bar is 2x).
    var renderScale: CGFloat = 2

    // MARK: Wide mode (the long lamp)

    /// Width of the compact lamp in points (== capsuleSize.width).
    var compactWidth: CGFloat = 120
    /// MAXIMUM width of the long lamp in points. The real target is
    /// dynamic: the whole Pock bar the host actually gives the item (on this
    /// Mac the bar and window are 756pt, so that is the width), capped at
    /// this maximum. The width constraint has priority 999, so if the bar
    /// has less room the system squeezes the lamp — the renderer follows the
    /// width the view really gets.
    var wideWidth: CGFloat = 760
    /// The long lamp renders at the SAME quality as the compact one: 2x at
    /// 12 fps. The frame is bigger, but the measured cost stays well under
    /// the core budget; the user asked for full quality, not a cheap mode.
    var wideRenderScale: CGFloat = 2
    var wideFramesPerSecond: Double = 12
    /// Motion of the long lamp: ×32, four times the compact slowdown. The
    /// same source table and the same ×8 source slowdown stay; the scene
    /// clock simply runs at a quarter speed while wide (sceneRate 0.25),
    /// so the effective cycles are 96…176 s. The clock freezes the
    /// accumulated seconds on a mode switch — no jump.
    var wideSpeedMultiplier: Double = 12
    /// Which droplet table the scene uses. Compact: the five of the
    /// original (20…45 source px). Wide: ten larger droplets (44…62) in
    /// local convection orbits, with emergent contact merges.
    /// Chosen by the MODE, never interpolated by width — a growing capsule
    /// must not pop droplets in one by one during the transition.
    var dropletProfile: LavaDropletProfile = .compact
    /// The long lamp takes the WHOLE Pock bar, not a region computed from a
    /// hardcoded system inset. The live target is measured from the bar view
    /// the item lives in (756pt on this Mac) and capped at `wideWidth`. The
    /// system Control Strip lives outside the Pock bar window and is never
    /// touched.
    /// The width change is animated with this duration (0.4 s, ease).
    var transitionDuration: TimeInterval = 0.4
    /// A touch held this long is a long press (compact ⇌ wide).
    var longPressDuration: TimeInterval = 0.6

    /// Frame rate of the animation (constant; a slower device just skips).
    var framesPerSecond: Double = 12

    /// gooey filter of the original: feGaussianBlur stdDeviation="7" in
    /// SOURCE pixels, then feColorMatrix alpha row "0 0 0 22 -9".
    var blurSigmaSourcePx: CGFloat = 7
    var gooSlope: Double = 22
    var gooIntercept: Double = -9

    /// Cross-axis shift of the droplet lanes in points. 0 = the original
    /// layout (the five lanes sit in the lower half, as in the source,
    /// where the droplets hug the right side of the vial); -3.3 centres them.
    var acrossShift: CGFloat = 0

    /// Source vial: 80 wide × 200 long (CSS px).
    static let sourceWidth: CGFloat = 80
    static let sourceLength: CGFloat = 200

    /// Points per source px across the capsule (80 → 26pt): blob sizes.
    var acrossScale: CGFloat { capsuleSize.height / LavaConfig.sourceWidth }
    /// Points per source px along the capsule (200 → 120pt): travel.
    var alongScale: CGFloat { capsuleSize.width / LavaConfig.sourceLength }

    /// Blur sigma in backing-store pixels (7 source px × acrossScale × scale).
    var blurSigmaPixels: CGFloat { blurSigmaSourcePx * acrossScale * renderScale }
}

// MARK: - Colour: palettes and the one gradient along the capsule

/// One neon palette: the two stops of the fluid gradient — `top` at the far
/// (right) end of the capsule, `bottom` at the pool (left) end. The first
/// palette is the source itself (`linear-gradient(180deg, #00ffcc 10%,
/// #0066ff 90%)`, turned with the vial); the rest are the classic
/// lava-lamp colours. Colours are 0…255 per channel.
struct LavaPalette {
    let name: String
    let top: (r: Double, g: Double, b: Double)
    let bottom: (r: Double, g: Double, b: Double)

    init(_ name: String, top: UInt32, bottom: UInt32) {
        self.name = name
        self.top = (Double((top >> 16) & 0xFF), Double((top >> 8) & 0xFF), Double(top & 0xFF))
        self.bottom = (Double((bottom >> 16) & 0xFF), Double((bottom >> 8) & 0xFF), Double(bottom & 0xFF))
    }
}

/// The palette cycle: a tap on the widget moves to the next one.
enum LavaPalettes {

    static let all: [LavaPalette] = [
        LavaPalette("teal", top: 0x00FFCC, bottom: 0x0066FF),      // the source colours
        LavaPalette("red", top: 0xFF2D55, bottom: 0xFF9500),
        LavaPalette("green", top: 0x00E676, bottom: 0x00C853),
        LavaPalette("violet", top: 0xB388FF, bottom: 0x7C4DFF),
        LavaPalette("blue", top: 0x40C4FF, bottom: 0x304FFE),
        LavaPalette("pink", top: 0xFF80AB, bottom: 0xF50057),
        LavaPalette("amber", top: 0xFFD600, bottom: 0xFF6D00),
    ]

    static var count: Int { all.count }

    /// Any integer maps into the cycle: negatives and values past the end
    /// wrap, so a corrupted stored index can never point outside `all`.
    static func normalized(_ index: Int) -> Int {
        let remainder = index % count
        return remainder >= 0 ? remainder : remainder + count
    }

    static func palette(at index: Int) -> LavaPalette {
        all[normalized(index)]
    }

    /// The next palette of the cycle (6 → 0 wraps around).
    static func next(after index: Int) -> Int {
        (normalized(index) + 1) % count
    }
}

/// Remembers the chosen palette in UserDefaults. Inside Pock,
/// `UserDefaults.standard` is Pock's own domain, so the key survives Pock
/// restarts. A missing or unreadable value reads as the first palette.
struct LavaPaletteStore {

    let defaults: UserDefaults
    let key: String

    init(defaults: UserDefaults = .standard, key: String) {
        self.defaults = defaults
        self.key = key
    }

    var index: Int {
        get { LavaPalettes.normalized(defaults.integer(forKey: key)) }
        set { defaults.set(LavaPalettes.normalized(newValue), forKey: key) }
    }

    /// Adopts the value of an older key ONCE, and only when this store has
    /// no value of its own yet (the merged lamp keeps `lava.paletteIndex`;
    /// the removed wide lamp used `lavawide.paletteIndex`). Returns true
    /// when a value was copied.
    @discardableResult
    mutating func migrate(from oldKey: String) -> Bool {
        guard defaults.object(forKey: key) == nil,
              defaults.object(forKey: oldKey) != nil else { return false }
        defaults.set(LavaPalettes.normalized(defaults.integer(forKey: oldKey)), forKey: key)
        return true
    }
}

/// Remembers whether the lamp is expanded in UserDefaults (Pock's own
/// domain), so a fresh widget instance — Pock rebuilds the bar when the
/// screens sleep, the bar is hidden or the panel is recreated — comes back
/// WIDE instead of silently collapsing. `bool(forKey:)` reads a missing key
/// as false, i.e. compact.
struct LavaWideStore {

    let defaults: UserDefaults
    let key: String

    init(defaults: UserDefaults = .standard, key: String = "lava.isWide") {
        self.defaults = defaults
        self.key = key
    }

    var isWide: Bool {
        get { defaults.bool(forKey: key) }
        set { defaults.set(newValue, forKey: key) }
    }
}

/// A view the sibling mask can hide and restore. AppKit's NSView conforms in
/// LavaWidget.swift; the tests use a plain mock, so the save/restore logic is
/// proven without a Touch Bar.
protocol LavaMaskableView: AnyObject {
    var isHidden: Bool { get set }
}

/// Temporarily hides the other Pock widgets while the lamp is wide — a
/// safety net on top of the host's own layout (NSTouchBarView already hides
/// and detaches items that no longer fit when the lamp asks for the whole
/// bar). Every sibling's original `isHidden` is remembered and restored
/// exactly; views originally hidden stay hidden, views that disappear are
/// dropped, and a view that appears while wide is adopted too.
///
/// `hiddenMeansDetached` is for re-scans during wide: the host may already
/// have hidden a newly appeared sibling because of the wide lamp, so that
/// hidden flag is NOT the user's original state — it is restored to visible
/// when the lamp returns compact.
final class LavaSiblingMask {

    private final class Saved {
        weak var view: LavaMaskableView?
        let wasHidden: Bool
        /// True in manual mode: this mask owns the view's visibility and
        /// restores it. False in record-only mode: the host owns it.
        let restorable: Bool
        init(view: LavaMaskableView, wasHidden: Bool, restorable: Bool) {
            self.view = view
            self.wasHidden = wasHidden
            self.restorable = restorable
        }
    }

    private var saved: [ObjectIdentifier: Saved] = [:]

    /// How many sibling views are currently remembered (and hidden).
    var maskedCount: Int { saved.count }

    /// Whether this exact view is currently remembered as masked.
    func isMasked(_ view: LavaMaskableView) -> Bool {
        saved[ObjectIdentifier(view)]?.view === view
    }

    /// Hides every view not in `keeping`; returns how many were changed.
    /// With `applyHiding: false` the states are only RECORDED — the live
    /// Pock bar uses visibility priorities and lets NSTouchBarView hide and
    /// detach the items itself (setting `isHidden` on the containers breaks
    /// that layout: a flexible sibling expands and the lamp is squeezed).
    @discardableResult
    func mask(_ views: [LavaMaskableView], keeping: [LavaMaskableView],
              hiddenMeansDetached: Bool = false, applyHiding: Bool = true) -> Int {
        let keep = Set(keeping.map { ObjectIdentifier($0) })
        var changed = 0
        for view in views {
            let id = ObjectIdentifier(view)
            if keep.contains(id) { continue }
            if let existing = saved[id], existing.view === view { continue }
            // Address reuse after a dealloc: replace the stale record.
            let wasHidden = hiddenMeansDetached ? false : view.isHidden
            if applyHiding && !view.isHidden {
                view.isHidden = true
                changed += 1
            }
            saved[id] = Saved(view: view, wasHidden: wasHidden, restorable: applyHiding)
        }
        return changed
    }

    /// Puts every view this mask owns back to its original state; returns
    /// how many were changed. Record-only entries are just cleared: the host
    /// owns their visibility. Safe with no masked views.
    @discardableResult
    func restore() -> Int {
        var changed = 0
        for (_, item) in saved {
            guard item.restorable, let view = item.view else { continue }
            if view.isHidden != item.wasHidden {
                view.isHidden = item.wasHidden
                changed += 1
            }
        }
        saved.removeAll()
        return changed
    }
}

/// An NSTouchBarItem's visibility priority, abstracted for tests (LavaScene
/// has no AppKit import; NSTouchBarItem conforms in LavaWidget.swift).
protocol LavaPrioritizedItem: AnyObject {
    var priorityValue: Double { get set }
}

/// The LIVE way to make room for the wide lamp: give the lamp the highest
/// visibility priority and the other Pock items the lowest. NSTouchBarView's
/// own layout then hides/detaches the low-priority items and gives the lamp
/// the whole bar; every original priority is restored exactly on compact.
/// (Setting `isHidden` directly on the item containers does NOT work: the
/// host keeps their space and a flexible Dock item expands, squeezing the
/// lamp — measured live.)
final class LavaPriorityMask {

    private final class Saved {
        weak var item: LavaPrioritizedItem?
        let value: Double
        init(item: LavaPrioritizedItem, value: Double) {
            self.item = item
            self.value = value
        }
    }

    private var saved: [ObjectIdentifier: Saved] = [:]

    /// How many items currently have a remembered priority.
    var maskedCount: Int { saved.count }

    /// Gives `lamp` the high priority and every `sibling` the low one.
    @discardableResult
    func apply(lamp: LavaPrioritizedItem, siblings: [LavaPrioritizedItem],
               high: Double = 1000, low: Double = -1000) -> Int {
        var changed = 0
        func save(_ item: LavaPrioritizedItem, _ target: Double) {
            let id = ObjectIdentifier(item)
            if let existing = saved[id], existing.item === item { return }
            saved[id] = Saved(item: item, value: item.priorityValue)
            if item.priorityValue != target {
                item.priorityValue = target
                changed += 1
            }
        }
        save(lamp, high)
        for sibling in siblings { save(sibling, low) }
        return changed
    }

    /// Restores every remembered priority; returns how many were changed.
    @discardableResult
    func restore() -> Int {
        var changed = 0
        for (_, item) in saved {
            guard let priorityItem = item.item else { continue }
            if priorityItem.priorityValue != item.value {
                priorityItem.priorityValue = item.value
                changed += 1
            }
        }
        saved.removeAll()
        return changed
    }
}

/// The fluid colour: a single linear gradient along the long axis with the
/// stops of the source (10 % / 90 %). In the vertical source the ramp runs
/// top → bottom; the vial is turned 90° clockwise, so here it runs from
/// the far end (right, `palette.top`) to the pool end (left, `palette.bottom`).
/// A blob's colour depends on its position only.
enum LavaGradient {

    /// Gradient stops of the source: solid below 10 % and above 90 %.
    static let rampStart: CGFloat = 0.1
    static let rampEnd: CGFloat = 0.9

    /// Position on the ramp, 0 = bottom colour … 1 = top colour, for a
    /// point at `position` (0…1) along the capsule counted from the pool end.
    static func ramp(at position: CGFloat) -> CGFloat {
        guard position > rampStart else { return 0 }
        guard position < rampEnd else { return 1 }
        return (position - rampStart) / (rampEnd - rampStart)
    }

    /// Linear colour (0…255 per channel, not rounded) at `position`.
    static func tone(at position: CGFloat, palette: LavaPalette) -> (r: Double, g: Double, b: Double) {
        let t = Double(ramp(at: position))
        return (palette.bottom.r + (palette.top.r - palette.bottom.r) * t,
                palette.bottom.g + (palette.top.g - palette.bottom.g) * t,
                palette.bottom.b + (palette.top.b - palette.bottom.b) * t)
    }

    /// 8-bit colour at `position`.
    static func colour(at position: CGFloat, palette: LavaPalette) -> (r: UInt8, g: UInt8, b: UInt8) {
        let c = tone(at: position, palette: palette)
        return (UInt8((c.r).rounded()), UInt8((c.g).rounded()), UInt8((c.b).rounded()))
    }
}

// MARK: - Source tables (Uiverse, in SOURCE units; slowed down by speedMultiplier)

/// One droplet of the original: size/left in CSS px, animation length/delay
/// in seconds (antigrav-flow: 0% translateY(20px) scale(.8) rotate(0) →
/// 50% translateY(-170px) scale(1.15) rotate(180deg) → 100% back to start,
/// timing cubic-bezier(.4,.1,.3,1)).
struct LavaDropletSpec {
    let size: CGFloat
    let left: CGFloat
    let duration: TimeInterval
    let delay: TimeInterval
}

/// Keyframes of antigrav-flow, in source units (shared by all droplets).
enum LavaFlow {
    static let startTranslate: CGFloat = 20
    static let peakTranslate: CGFloat = -170
    static let startScale: CGFloat = 0.8
    static let peakScale: CGFloat = 1.15
    static let peakRotation = 180.0     // degrees at 50%, 360° at 100%
    /// antigrav-flow timing function.
    static let timing = LavaBezier(x1: 0.4, y1: 0.1, x2: 0.3, y2: 1.0)
    /// Generic ease-in-out for the ambient cycles (pools, hue, pulse).
    static let easeInOut = LavaBezier(x1: 0.42, y1: 0.0, x2: 0.58, y2: 1.0)
}

// MARK: - CSS cubic-bezier timing

/// CSS cubic-bezier(x1, y1, x2, y2): `value(at: x)` is the eased progress
/// for a linear progress x ∈ [0...1]. Solved per sample (Newton, bisection
/// fallback) — the same curve a browser applies between keyframes.
struct LavaBezier {
    let x1: Double, y1: Double, x2: Double, y2: Double

    private func axis(_ a1: Double, _ a2: Double, _ t: Double) -> Double {
        // 3(1-t)²t·a1 + 3(1-t)t²·a2 + t³
        let u = 1 - t
        return 3 * u * u * t * a1 + 3 * u * t * t * a2 + t * t * t
    }

    private func axisDerivative(_ a1: Double, _ a2: Double, _ t: Double) -> Double {
        // 3(1-t)²·a1 + 6(1-t)t·(a2-a1) + 3t²·(1-a2)
        let u = 1 - t
        return 3 * u * u * a1 + 6 * u * t * (a2 - a1) + 3 * t * t * (1 - a2)
    }

    func value(at x: Double) -> Double {
        guard x > 0 else { return 0 }
        guard x < 1 else { return 1 }
        var t = x
        var solved = false
        for _ in 0..<8 {
            let error = axis(x1, x2, t) - x
            if abs(error) < 1e-7 { solved = true; break }
            let derivative = axisDerivative(x1, x2, t)
            if abs(derivative) < 1e-6 { break }
            t -= error / derivative
            if t < 0 || t > 1 { break }
        }
        if !solved {
            var low = 0.0, high = 1.0
            t = x
            for _ in 0..<24 {
                let current = axis(x1, x2, t)
                if abs(current - x) < 1e-7 { break }
                if current < x { low = t } else { high = t }
                t = (low + high) / 2
            }
        }
        return axis(y1, y2, min(1, max(0, t)))
    }
}

// MARK: - Scene state at a moment in time

/// A droplet at a moment: centre in capsule points (origin top-left of the
/// capsule, y down), radius in points (already includes the keyframe scale),
/// and the keyframe rotation in degrees (0 → 180 → 360 over one cycle) —
/// kept as the record of the source; the fluid is coloured by position
/// (LavaGradient), so the rotation has no visual effect on a round droplet.
struct LavaDropletState {
    let index: Int
    let centre: CGPoint
    let radius: CGFloat
    let rotationDegrees: Double
}

/// A pool (the source's bottom-pool / top-pool): an ellipse, centre in
/// capsule points, radii in points (along = X, across = Y), opacity 0...1.
struct LavaPoolState {
    let centre: CGPoint
    let alongRadius: CGFloat
    let acrossRadius: CGFloat
    let opacity: CGFloat
}

/// Everything the renderer needs for one frame.
struct LavaFrame {
    let droplets: [LavaDropletState]
    /// The big pool at the LEFT end (source: bottom-pool).
    let bottomPool: LavaPoolState
    /// The small pool at the RIGHT end (source: top-pool).
    let topPool: LavaPoolState
    /// CSS hue-rotate of the fluid in degrees (0 → 40 → 0 over the cycle).
    let hueDegrees: Double
    /// Strength of the ::after inset shadows, 0...1 (the vial-pulse cycle).
    let pulse: Double
}

// MARK: - Scene

enum LavaScene {

    /// The five droplets of the original, in order (d-1 … d-5):
    /// size, left, cycle duration and delay — SOURCE seconds.
    /// These are the compact lamp's droplets and the first five of the
    /// wide lamp's: a growing capsule only ADDS droplets, the original
    /// ones never move.
    static let dropletSpecs: [LavaDropletSpec] = [
        LavaDropletSpec(size: 35, left: 15, duration: 4.0, delay: 0.0),
        LavaDropletSpec(size: 45, left: 35, duration: 5.5, delay: 1.2),
        LavaDropletSpec(size: 24, left: 55, duration: 3.8, delay: 0.7),
        LavaDropletSpec(size: 28, left: 25, duration: 4.5, delay: 2.5),
        LavaDropletSpec(size: 20, left: 45, duration: 3.0, delay: 3.0),
    ]

    /// The wide lamp's droplets: TEN large ones (44…62 source px). Sizes are
    /// all distinct; each droplet gets an evenly distributed anchor, its own
    /// horizontal/vertical convection periods and a fixed noise seed. A lane
    /// is `left + size/2` and keeps the source rule `left + size ≤ 80`.
    /// Fixed seed/table (no RNG at runtime); merges are emergent, not by
    /// schedule.
    static let wideSeed: UInt64 = 0x1A7A_2026_1200
    static let wideDropletSpecs: [LavaDropletSpec] = [
        LavaDropletSpec(size: 62, left: 3,    duration: 3.40, delay: 2.1700),
        LavaDropletSpec(size: 60, left: 4,    duration: 3.70, delay: 0.6140),
        LavaDropletSpec(size: 58, left: 7,    duration: 4.00, delay: 2.5600),
        LavaDropletSpec(size: 56, left: 6,    duration: 4.30, delay: 0.3080),
        LavaDropletSpec(size: 54, left: 11,   duration: 4.60, delay: 2.1580),
        LavaDropletSpec(size: 52, left: 9,    duration: 4.90, delay: 4.1100),
        LavaDropletSpec(size: 50, left: 21,   duration: 4.75, delay: 3.3250),
        LavaDropletSpec(size: 48, left: 18,   duration: 4.45, delay: 2.4475),
        LavaDropletSpec(size: 46, left: 23,   duration: 4.15, delay: 1.6600),
        LavaDropletSpec(size: 44, left: 22,   duration: 3.85, delay: 0.9625),
    ]

    /// The droplets of the active profile (compact 5 / wide 12).
    static func dropletSpecs(for config: LavaConfig) -> [LavaDropletSpec] {
        config.dropletProfile.specs
    }

    /// Ambient cycles of the original, SOURCE seconds.
    static let bottomPoolDuration: TimeInterval = 4
    static let topPoolDuration: TimeInterval = 3
    static let hueDuration: TimeInterval = 6
    static let pulseDuration: TimeInterval = 4
    /// fluid-colors: hue-rotate(0deg) → hue-rotate(40deg) → hue-rotate(0deg).
    static let hueAmplitude = 40.0
    /// pool-shift: scaleX(1 → 1.1), translateX(-5px → 5px), source units.
    static let poolScaleAmplitude: CGFloat = 0.1
    static let poolShiftAmplitude: CGFloat = 5
    /// vial-pulse: the inset shadows breathe down to this share and back.
    static let pulseMinimum = 0.65

    /// Rect of the capsule in capsule points (origin 0,0).
    static func capsuleRect(config: LavaConfig) -> CGRect {
        CGRect(origin: .zero, size: config.capsuleSize)
    }

    /// gooey feColorMatrix alpha row: out = clamp(22·a − 9). Fully
    /// transparent below a = 9/22 ≈ 0.409, fully opaque from 10/22 ≈ 0.455.
    static func gooAlpha(_ alpha: Double, config: LavaConfig) -> Double {
        min(1, max(0, config.gooSlope * alpha + config.gooIntercept))
    }

    /// Cycle progress 0..<1 of a CSS animation with a POSITIVE delay:
    /// before the delay the element holds its first keyframe (progress 0),
    /// afterwards the cycle repeats.
    static func phase(at time: TimeInterval, duration: TimeInterval, delay: TimeInterval) -> Double {
        guard time >= delay else { return 0 }
        guard duration > 0 else { return 0 }
        let local = time - delay
        return (local - floor(local / duration) * duration) / duration
    }

    /// Slowed cycle length / delay for the current speedMultiplier.
    static func slowed(_ sourceSeconds: TimeInterval, config: LavaConfig) -> TimeInterval {
        sourceSeconds * config.speedMultiplier
    }

    /// Cycle durations of the droplets active at the capsule's real width.
    static func dropletDurations(config: LavaConfig) -> [TimeInterval] {
        dropletSpecs(for: config).map { slowed($0.duration, config: config) }
    }

    /// Delays of the droplets active at the capsule's real width.
    static func dropletDelays(config: LavaConfig) -> [TimeInterval] {
        dropletSpecs(for: config).map { slowed($0.delay, config: config) }
    }

    /// antigrav-flow eased progress 0...1: 0 at the pool, 1 at the far
    /// end (50% keyframe), back to 0 — the timing function is applied to
    /// each keyframe segment, exactly as CSS does.
    static func flowProgress(cyclePhase: Double) -> Double {
        let segment = cyclePhase < 0.5 ? cyclePhase * 2 : (1 - cyclePhase) * 2
        return LavaFlow.timing.value(at: min(1, max(0, segment)))
    }

    /// CSS `animation-direction: alternate` (reversed = alternate-reverse):
    /// even cycles run the keyframes forward, odd cycles backward; the
    /// caller passes the cycle index. Eased, result 0...1.
    static func alternateWave(cyclePhase: Double, cycleIndex: Int, reversed: Bool) -> Double {
        let forward = (cycleIndex % 2 == 0) != reversed
        let linear = forward ? cyclePhase : 1 - cyclePhase
        return LavaFlow.easeInOut.value(at: min(1, max(0, linear)))
    }

    /// 0 → 1 → 0 over one cycle (hue-rotate 0→40→0, the vial pulse),
    /// eased on each half; exact 0 at the cycle start, exact 1 at its middle.
    static func triangleWave(cyclePhase: Double) -> Double {
        let half = cyclePhase < 0.5 ? cyclePhase * 2 : (1 - cyclePhase) * 2
        return LavaFlow.easeInOut.value(at: min(1, max(0, half)))
    }

    /// Complete scene at `time` seconds (monotonic clock of the widget).
    /// `hueBoost` is added to the fluid's hue (the long-press flash).
    static func frame(at time: TimeInterval, config: LavaConfig, hueBoost: Double = 0) -> LavaFrame {
        let specs = dropletSpecs(for: config)
        let bottomPool = pool(at: time, config: config, top: false)
        let topPool = pool(at: time, config: config, top: true)
        // The travel is the REAL pool-centre span. The pools are sized by
        // the across scale, so their centres barely move when the capsule
        // grows; the old `translateY × alongScale` mapping stretched the
        // travel with the width and stopped ~100pt short of the right pool.
        let startX = bottomPool.centre.x
        let endX = topPool.centre.x
        let droplets: [LavaDropletState]
        if config.dropletProfile == .wide {
            droplets = wideDroplets(at: time, config: config, startX: startX, endX: endX)
        } else {
            droplets = compactDroplets(at: time, config: config, specs: specs,
                                       startX: startX, endX: endX)
        }
        return LavaFrame(
            droplets: droplets,
            bottomPool: bottomPool,
            topPool: topPool,
            hueDegrees: hueAmplitude * triangleWave(cyclePhase: phase(
                at: time, duration: slowed(hueDuration, config: config), delay: 0)) + hueBoost,
            pulse: 1 - (1 - pulseMinimum) * triangleWave(cyclePhase: phase(
                at: time, duration: slowed(pulseDuration, config: config), delay: 0)))
    }

    /// The compact lamp: the original five droplets, unchanged. Each travels
    /// from the left pool centre to the right one with the source's eased
    /// antigrav-flow, its own cycle/delay, scale and rotation.
    private static func compactDroplets(at time: TimeInterval, config: LavaConfig,
                                        specs: [LavaDropletSpec],
                                        startX: CGFloat, endX: CGFloat) -> [LavaDropletState] {
        var droplets: [LavaDropletState] = []
        droplets.reserveCapacity(specs.count)
        for (index, spec) in specs.enumerated() {
            let duration = slowed(spec.duration, config: config)
            let delay = slowed(spec.delay, config: config)
            let cycle = phase(at: time, duration: duration, delay: delay)
            let eased = flowProgress(cyclePhase: cycle)
            let x = startX + (endX - startX) * eased
            let y = (spec.left + spec.size / 2) * config.acrossScale + config.acrossShift
            let scale = LavaFlow.startScale + (LavaFlow.peakScale - LavaFlow.startScale) * eased
            let radius = spec.size / 2 * scale * config.acrossScale
            let rotation = cycle < 0.5 ? LavaFlow.peakRotation * eased
                                       : 2 * LavaFlow.peakRotation - LavaFlow.peakRotation * eased
            droplets.append(LavaDropletState(
                index: index,
                centre: CGPoint(x: x, y: y),
                radius: radius,
                rotationDegrees: rotation))
        }
        return droplets
    }

    // MARK: - Wide interaction model (deterministic, analytic, fps-independent)

    // MARK: - Wide convection + deterministic noise + emergent merges

    /// Merge latch parameters (SCENE seconds / SOURCE px). They are not a
    /// pair schedule: they only decide how a contact that the moving droplets
    /// actually made evolves. A merge lasts at most `wideMaxHold`, then the
    /// blob splits even if the paths still touch.
    static let wideContactGap: Double = 2.0
    static let wideReleaseGap: Double = 12.0
    static let wideMergeIn: TimeInterval = 0.4
    static let wideSplitTime: TimeInterval = 0.4
    static let wideMaxHold: TimeInterval = 10.0
    static let wideCooldown: TimeInterval = 8.0
    static let wideTimelineDT: TimeInterval = 0.1
    /// 1200 scene s ≈ 30 real min at ×12: no visible repetition in 2–3 min.
    static let wideTimelineSpan: TimeInterval = 1200.0

    private struct LavaWideBase {
        var u: [Double]
        var lane: [Double]
        var radius: [Double]
    }

    private enum LavaWidePhase {
        case merge, hold, split
    }

    private struct LavaWideMergeStep {
        let pair: (Int, Int)?
        let phase: LavaWidePhase?
        let start: Double
    }

    /// Deterministic 64-bit hash, mapped to -1…1. No global period: the
    /// value noise built on it never visibly repeats over the wide window.
    private static func wideNoise(_ n: UInt64, seed: UInt64) -> Double {
        var x = n &* 0x9E3779B97F4A7C15 &+ seed
        x ^= x >> 30
        x &*= 0xBF58476D1CE4E5B9
        x ^= x >> 27
        x &*= 0x94D049BB133111EB
        x ^= x >> 31
        return Double(x & 0xFFFF) / 32767.5 - 1.0
    }

    /// One octave of value noise with smoothstep interpolation.
    private static func wideValueNoise(_ x: Double, seed: UInt64) -> Double {
        let i = floor(x)
        let f = x - i
        let a = wideNoise(UInt64(bitPattern: Int64(i)), seed: seed)
        let b = wideNoise(UInt64(bitPattern: Int64(i + 1)), seed: seed)
        let s = smoothStep(f)
        return a + (b - a) * s
    }

    /// Three octaves (aperiodic, C1): smooth Brownian wander.
    static func wideFBM(_ x: Double, seed: UInt64) -> Double {
        (wideValueNoise(x, seed: seed)
            + 0.5 * wideValueNoise(x * 2.03 + 1.7, seed: seed &+ 1)
            + 0.25 * wideValueNoise(x * 4.07 + 3.1, seed: seed &+ 2)) / 1.75
    }

    /// Smoothstep 0 → 1 with zero slope at both ends.
    static func smoothStep(_ x: Double) -> Double {
        let t = min(1, max(0, x))
        return t * t * (3 - 2 * t)
    }

    /// Base state of the ten droplets at `time` (SCENE seconds), in
    /// normalized x and SOURCE px across. One convection racetrack:
    /// right along the lower lanes, around the right pool, left along the
    /// upper lanes, around the left pool; the pools are where the droplets
    /// slow and overlap the pool ellipses. Per-droplet phase/u/lane noise is
    /// aperiodic and C1, so the path is a smooth Brownian circulation.
    private static func wideBase(at time: TimeInterval, config: LavaConfig) -> LavaWideBase {
        let specs = wideDropletSpecs
        let n = specs.count
        var base = LavaWideBase(u: [Double](repeating: 0.5, count: n),
                                lane: [Double](repeating: 40, count: n),
                                radius: [Double](repeating: 0, count: n))
        let twoPi = 2 * Double.pi
        for i in specs.indices {
            let spec = specs[i]
            // A full single racetrack packs every blob at the pool turns in
            // a 26pt capsule. Instead each droplet has its own small
            // convection ellipse around an evenly distributed anchor: it
            // drifts forward along one half, back along the other, rises and
            // sinks, while the aperiodic noise makes the path irregular.
            let anchor = 0.08 + 0.84 * Double(i) / Double(max(1, specs.count - 1))
            let periodU = slowed(2.5, config: config) + Double(i) * 0.8
            let periodV = slowed(1.625, config: config) + Double(i) * 0.7
            let phaseU = Double(i) / Double(specs.count)
            let phaseV = (Double(i) * 0.61803398875).truncatingRemainder(dividingBy: 1)
            let seed = wideSeed &+ UInt64(i) &* 0x9E3779B97F4A7C15
            let u0 = anchor + 0.14 * sin(twoPi * (time / periodU + phaseU))
                + 0.040 * wideFBM(time / 17.0 + phaseU * 5.0, seed: seed &+ 8)
                + 0.020 * wideFBM(time / 7.0 + phaseU * 3.0, seed: seed &+ 9)
            let lane0 = 40.0 + 14.0 * sin(twoPi * (time / periodV + phaseV))
                + 3.5 * wideFBM(time / 15.0 + phaseV * 5.0, seed: seed &+ 10)
            let radius = Double(spec.size / 2)
            base.u[i] = min(0.98, max(0.02, u0))
            base.lane[i] = min(80 - radius - 1, max(radius + 1, lane0))
            base.radius[i] = radius
        }
        return base
    }

    /// The closest mutually-nearest pair (edge gap below `contact`), if any.
    /// Only one pair is ever active, so the 10 droplets cannot turn into a
    /// single pile: 9 stay readable while a pair is merged.
    private static func closestMutualPair(_ base: LavaWideBase, contact: Double) -> (Int, Int)? {
        let n = base.u.count
        var gaps = [[Double]](repeating: [Double](repeating: .infinity, count: n), count: n)
        for i in 0..<n {
            for j in (i + 1)..<n {
                let d = hypot((base.u[i] - base.u[j]) * 200.0, base.lane[i] - base.lane[j])
                    - base.radius[i] - base.radius[j]
                gaps[i][j] = d
                gaps[j][i] = d
            }
        }
        var nearest = [Int](repeating: 0, count: n)
        for i in 0..<n {
            var best = Int.max
            var bestGap = Double.infinity
            for j in 0..<n where j != i {
                if gaps[i][j] < bestGap { bestGap = gaps[i][j]; best = j }
            }
            nearest[i] = best
        }
        var chosen: (Double, Int, Int)?
        for i in 0..<n {
            let j = nearest[i]
            guard j != Int.max, nearest[j] == i, i < j else { continue }
            // A merged blob must still fit the 26pt capsule: skip pairs
            // whose combined area would make a circle taller than the vial.
            let mergedRadius = (base.radius[i] * base.radius[i]
                + base.radius[j] * base.radius[j]).squareRoot()
            if gaps[i][j] < contact, mergedRadius <= 39.5,
               chosen == nil || gaps[i][j] < chosen!.0 {
                chosen = (gaps[i][j], i, j)
            }
        }
        guard let pair = chosen else { return nil }
        return (pair.1, pair.2)
    }

    /// Fixed-step deterministic merge latch. It is precomputed over a long
    /// scene window: positions/radii stay a pure function of time, the
    /// unrelated merge state is a lookup (no per-frame state, no fps drift).
    /// A pair is chosen only when the moving droplets really come close;
    /// the merge then holds until the paths separate or `wideMaxHold`.
    private static let wideTimeline: ([LavaWideMergeStep], [Double]) = {
        let dt = wideTimelineDT
        let steps = Int(wideTimelineSpan / dt) + 1
        var timeline = [LavaWideMergeStep](repeating: LavaWideMergeStep(pair: nil, phase: nil, start: 0),
                                           count: steps)
        var events: [Double] = []
        var active: (Int, Int)?
        var phase: LavaWidePhase?
        var phaseStart: Double = 0
        var merge: Double = 0
        var cooldownUntil: Double = 0
        let baseConfig = LavaConfig()
        for step in 0..<steps {
            let t = Double(step) * dt
            let base = wideBase(at: t, config: baseConfig)
            if let pair = active {
                let gap = hypot((base.u[pair.0] - base.u[pair.1]) * 200.0,
                                base.lane[pair.0] - base.lane[pair.1])
                    - base.radius[pair.0] - base.radius[pair.1]
                switch phase! {
                case .merge:
                    merge += dt / wideMergeIn
                    if merge >= 1 { merge = 1; phase = .hold; phaseStart = t }
                case .hold:
                    if gap > wideReleaseGap || t - phaseStart > wideMaxHold {
                        phase = .split
                        phaseStart = t
                        merge = 1
                    }
                case .split:
                    merge -= dt / wideSplitTime
                    if merge <= 0 {
                        merge = 0
                        active = nil
                        phase = nil
                        cooldownUntil = t + wideCooldown
                    }
                }
            }
            if active == nil, t >= cooldownUntil,
               let pair = closestMutualPair(base, contact: wideContactGap) {
                active = pair
                phase = .merge
                phaseStart = t
                merge = 0
                events.append(t)
            }
            timeline[step] = LavaWideMergeStep(pair: active, phase: phase, start: phaseStart)
        }
        return (timeline, events)
    }()

    /// Merge start times over the fixed window (diagnostics/tests).
    static var wideMergeEventTimes: [Double] { wideTimeline.1 }

    /// Build the fixed timeline before the first wide frame, so a long press
    /// never pays the precompute inside the 0.4 s width transition.
    static func warmWideTimeline() {
        _ = wideTimeline
    }

    /// The single merge active at `time`, if any (diagnostics/tests).
    static func wideActiveMerge(at time: TimeInterval) -> (first: Int, second: Int, strength: Double)? {
        let raw = time.truncatingRemainder(dividingBy: wideTimelineSpan)
        let stateTime = raw >= 0 ? raw : raw + wideTimelineSpan
        let stepIndex = min(wideTimeline.0.count - 1,
                            max(0, Int(floor(stateTime / wideTimelineDT))))
        let state = wideTimeline.0[stepIndex]
        guard let pair = state.pair, let phase = state.phase else { return nil }
        let m: Double
        switch phase {
        case .merge: m = smoothStep((stateTime - state.start) / wideMergeIn)
        case .hold: m = 1
        case .split: m = 1 - smoothStep((stateTime - state.start) / wideSplitTime)
        }
        guard m > 1e-9 else { return nil }
        return (pair.0, pair.1, m)
    }

    /// The twelve wide droplets at a moment: the convection base plus the
    /// merge state from the fixed timeline. Positions/radii are C1-smooth;
    /// a merge conserves area (r₁² + r₂²) and the mass-weighted centre.
    private static func wideDroplets(at time: TimeInterval, config: LavaConfig,
                                     startX: CGFloat, endX: CGFloat) -> [LavaDropletState] {
        let base = wideBase(at: time, config: config)
        var u = base.u
        var lane = base.lane
        var radius = base.radius

        if let merge = wideActiveMerge(at: time) {
            let i = merge.first, j = merge.second
            let m = merge.strength
            let ma = radius[i] * radius[i]
            let mb = radius[j] * radius[j]
            let mass = ma + mb
            let comU = (ma * u[i] + mb * u[j]) / mass
            let comLane = (ma * lane[i] + mb * lane[j]) / mass
            let mergedRadius = sqrt(mass)
            let clampedLane = min(80 - mergedRadius - 1,
                                  max(mergedRadius + 1, comLane))
            u[i] += (comU - u[i]) * m
            u[j] += (comU - u[j]) * m
            lane[i] += (clampedLane - lane[i]) * m
            lane[j] += (clampedLane - lane[j]) * m
            radius[i] = sqrt(ma + m * mb)
            radius[j] = sqrt((1 - m) * mb)
        }

        var droplets: [LavaDropletState] = []
        droplets.reserveCapacity(u.count)
        for index in u.indices {
            let sourceRadius = min(max(radius[index], 0), 40)
            let clampedU = min(1, max(0, u[index]))
            let clampedLane = min(80 - sourceRadius - 1,
                                  max(sourceRadius + 1, lane[index]))
            let x = startX + (endX - startX) * CGFloat(clampedU)
            let y = CGFloat(clampedLane) * config.acrossScale + config.acrossShift
            droplets.append(LavaDropletState(
                index: index,
                centre: CGPoint(x: x, y: y),
                radius: CGFloat(sourceRadius) * config.acrossScale,
                rotationDegrees: 0))
        }
        return droplets
    }

    /// Pool state: an ellipse (100 × 60 source px at the bottom, 100 × 40
    /// at the top), wider than the vial — the renderer clips it to the
    /// capsule, so only the dome shows. pool-shift (scaleX 1 → 1.1,
    /// translateX −5 → 5 source px) is mapped onto the cross axis, as the
    /// 90° turn dictates; the capsule clips it, like the source does.
    private static func pool(at time: TimeInterval, config: LavaConfig, top: Bool) -> LavaPoolState {
        let sourceDuration = top ? topPoolDuration : bottomPoolDuration
        let duration = slowed(sourceDuration, config: config)
        let cycles = max(0, floor(time / duration))
        let phase = (max(0, time) - cycles * duration) / duration
        let wave = alternateWave(cyclePhase: phase, cycleIndex: Int(cycles), reversed: top)
        let sourceWidth: CGFloat = 100
        let sourceLength: CGFloat = top ? 40 : 60
        let acrossRadius = sourceWidth / 2 * config.acrossScale * (1 + poolScaleAmplitude * wave)
        let alongRadius = sourceLength / 2 * config.acrossScale
        let shift = poolShiftAmplitude * (2 * wave - 1) * config.acrossScale
        let acrossCentre = config.capsuleSize.height / 2 + shift
        let x = top ? config.capsuleSize.width - alongRadius : alongRadius
        return LavaPoolState(
            centre: CGPoint(x: x, y: acrossCentre),
            alongRadius: alongRadius,
            acrossRadius: acrossRadius,
            opacity: top ? 0.8 : 1)
    }
}

// MARK: - Droplet profiles (chosen by the MODE, not by the width)

/// The two droplet tables: the original five (compact) and the twelve large
/// interacting ones (wide). The renderer and tests read this through `LavaConfig`, so
/// the set never changes with the intermediate width of a transition.
enum LavaDropletProfile {
    case compact
    case wide

    var specs: [LavaDropletSpec] {
        switch self {
        case .compact: return LavaScene.dropletSpecs
        case .wide: return LavaScene.wideDropletSpecs
        }
    }
}

// MARK: - Scene clock with a variable rate

/// Scene seconds that advance at a mode-dependent rate. A mode switch
/// freezes the accumulated seconds: the next slice is added at the new
/// pace, so the fluid never jumps. A long gap (sleep/wake, a stopped
/// ticker) is clamped to half a second for the same reason.
struct LavaSceneClock {
    private(set) var seconds: TimeInterval = 0
    private var last: TimeInterval?

    mutating func advance(to now: TimeInterval, rate: Double) -> TimeInterval {
        if let last = last {
            let delta = min(max(0, now - last), 0.5)
            seconds += delta * max(0, rate)
        }
        last = now
        return seconds
    }

    /// Starts a fresh slice at `now` without counting the gap (wake).
    mutating func rebase(at now: TimeInterval) {
        last = now
    }
}

// MARK: - Wide mode: the toggle and the layout it implies

/// The two faces of the widget: the small lamp and the long one that
/// takes the whole bar.
enum LavaMode: Equatable {
    case compact
    case wide
}

/// The toggle. A long press flips compact ⇌ wide; the mode is remembered in
/// UserDefaults (`lava.isWide`) so a fresh instance restores it.
struct LavaState: Equatable {
    private(set) var mode: LavaMode = .compact

    init(isWide: Bool = false) {
        mode = isWide ? .wide : .compact
    }

    var isExpanded: Bool { mode == .wide }

    /// Flips the mode and returns the new one.
    @discardableResult
    mutating func toggle() -> LavaMode {
        mode = (mode == .compact) ? .wide : .compact
        return mode
    }
}

enum LavaLayout {

    /// How fast scene time flows in a mode, relative to the compact lamp:
    /// 1 when compact, 0.25 when wide (the wide slowdown is ×32 = 4 × ×8).
    /// The clock applies this rate live; switching modes changes only the
    /// pace, never the accumulated scene seconds.
    static func sceneRate(for mode: LavaMode, config: LavaConfig) -> Double {
        let slowdown = mode == .compact ? config.speedMultiplier : config.wideSpeedMultiplier
        return config.speedMultiplier / slowdown
    }

    /// The width constraint's target in a mode (the WIDE one is only the
    /// maximum; the live target comes from `wideWidth(hostWidth:)`).
    static func width(for mode: LavaMode, config: LavaConfig) -> CGFloat {
        mode == .compact ? config.compactWidth : config.wideWidth
    }

    /// The real wide target: the host's app region minus a learned safety
    /// inset, clamped to the configured maximum and never below compact.
    /// `hostWidth <= 1` means "not measured yet" — the maximum stands in.
    static func wideWidth(hostWidth: CGFloat, safety: CGFloat = 0, config: LavaConfig) -> CGFloat {
        let available = hostWidth > 1 ? hostWidth : config.wideWidth
        return max(config.compactWidth, min(config.wideWidth, available - max(0, safety)))
    }

    /// Settings for the scene and the renderer at a given real width:
    /// geometry follows the width, the scale and the droplet set follow the
    /// mode (5 compact / 12 wide), and the ×8 source slowdown is shared — the
    /// extra wide slowdown comes from the scene clock (sceneRate 0.25).
    static func config(width: CGFloat, mode: LavaMode, base config: LavaConfig) -> LavaConfig {
        var result = config
        result.capsuleSize = CGSize(width: max(1, width), height: config.capsuleSize.height)
        result.renderScale = mode == .compact ? config.renderScale : config.wideRenderScale
        result.speedMultiplier = config.speedMultiplier
        result.dropletProfile = mode == .compact ? .compact : .wide
        return result
    }

    /// Frame rate of the ticker in a mode.
    static func framesPerSecond(for mode: LavaMode, config: LavaConfig) -> Double {
        mode == .compact ? config.framesPerSecond : config.wideFramesPerSecond
    }

    /// Width during the transition: the same ease-in-out as the constraint
    /// animation, so a width computed here matches what the layout shows.
    static func transitionWidth(from: CGFloat, to: CGFloat, elapsed: TimeInterval, duration: TimeInterval) -> CGFloat {
        guard duration > 0 else { return to }
        let progress = min(1, max(0, elapsed / duration))
        return from + (to - from) * CGFloat(LavaFlow.easeInOut.value(at: progress))
    }
}

/// Visible signal that a long press was accepted: the fluid's hue is
/// boosted by 60° at the moment of recognition and glides back within
/// 0.3 s. The user sees the flash even if the bar refuses to grow.
enum LavaFlash {
    static let amplitude = 60.0
    static let duration = 0.3

    /// Hue boost in degrees `elapsed` seconds after the recognition.
    static func hueBoost(elapsed: TimeInterval) -> Double {
        guard elapsed >= 0, elapsed < duration else { return 0 }
        return amplitude * (1 - elapsed / duration)
    }
}

/// Whether the expanded lamp is really on the bar. DIAGNOSTICS ONLY: the
/// probe reports a hidden/clipped wide view, but the mode is never rolled
/// back by a timer — the lamp stays wide until the next long press. The
/// host's own layout squeezes a space-starved item, and the renderer draws
/// by the width the view really got, so a squeezed view is legitimate.
struct LavaVisibilityProbe: Equatable {
    let hasWindow: Bool
    let hidden: Bool
    let visibleWidth: CGFloat
    let onScreenWidth: CGFloat

    /// At least one point of the view is inside the window and not hidden.
    var isShown: Bool {
        hasWindow && !hidden && max(visibleWidth, onScreenWidth) >= 1
    }

    /// Facts for the log and the live probe file.
    var reason: String {
        if !hasWindow { return "no window" }
        if hidden { return "hidden by the host" }
        if max(visibleWidth, onScreenWidth) < 1 { return "clipped away (visible \(visibleWidth) pt, on screen \(onScreenWidth) pt)" }
        return "visible \(max(visibleWidth, onScreenWidth)) pt"
    }
}

/// One touch on the widget, tracked by hand — the ONLY detection channel
/// for the long press (Pock's own widgets read `touchesBegan`/`touchesEnded`
/// the same way). The press is "long" when the finger is STILL down 0.6 s
/// after it went down; the tracker also decides whether the lift is a tap,
/// so one touch yields exactly one action.
struct LavaPressTracker: Equatable {

    let minimumPressDuration: TimeInterval
    /// A finger or the mouse button is on the widget.
    private(set) var isDown = false
    private(set) var downAt: TimeInterval = 0
    /// True once this touch has produced its long press.
    private(set) var pressHandled = false

    init(minimumPressDuration: TimeInterval) {
        self.minimumPressDuration = minimumPressDuration
    }

    /// A new touch starts.
    mutating func down(at now: TimeInterval) {
        isDown = true
        downAt = now
        pressHandled = false
    }

    /// The timer channel: true when the long press is due right now —
    /// the finger is down and the minimum duration has passed. Once per touch.
    mutating func timerFired(at now: TimeInterval) -> Bool {
        guard isDown, !pressHandled, now - downAt >= minimumPressDuration - 1e-9 else { return false }   // 1e-9: floating point at the boundary
        pressHandled = true
        return true
    }

    /// The finger was lifted or cancelled. Returns true when this was a
    /// short touch — a tap: the caller switches the palette right here.
    mutating func up(at now: TimeInterval) -> Bool {
        let short = isDown && !pressHandled && now - downAt < minimumPressDuration - 1e-9
        isDown = false
        return short
    }

    /// The gesture is over: forget this touch.
    mutating func reset() {
        isDown = false
        pressHandled = false
    }
}

// MARK: - Sleep / visibility gate

/// Folds the two independent "do not animate" causes — screens asleep and
/// Pock not visible (occlusion) — into exactly-once sleep/wake callbacks.
/// The flags are independent on purpose: an occlusion event while the
/// screens are asleep must NOT restart a 12 fps renderer.
final class LavaSleepGate {

    private(set) var screensAsleep = false
    private(set) var occluded = false
    /// True while either cause is active: nothing ticks, everything hidden.
    var asleep: Bool { screensAsleep || occluded }

    private(set) var sleepEvents = 0
    private(set) var wakeEvents = 0

    var onSleep: (() -> Void)?
    var onWake: (() -> Void)?

    func screensSleeping(_ sleeping: Bool) {
        transition { screensAsleep = sleeping }
    }

    func occlusionVisible(_ visible: Bool) {
        transition { occluded = !visible }
    }

    /// Start-up poll of a fresh widget instance. A widget created while the
    /// screens are ALREADY asleep never receives screensDidSleep — so the
    /// instance asks the display directly (`displayAsleep`) and folds the
    /// answer into the gate. Returns true = start fully silent (hidden, no
    /// timer). Silent when the gate sleeps already: no duplicate callback.
    func startUp(displayAsleep: Bool) -> Bool {
        if displayAsleep { screensSleeping(true) }
        return asleep
    }

    private func transition(_ change: () -> Void) {
        let before = asleep
        change()
        let after = asleep
        if !before && after {
            sleepEvents += 1
            onSleep?()
        } else if before && !after {
            wakeEvents += 1
            onWake?()
        }
    }
}
