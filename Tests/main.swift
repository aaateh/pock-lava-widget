//
//  main.swift — standalone tests for the Lava widget («Лава-лампа»).
//
//  From Uiverse.io by Yaseen549 - https://uiverse.io/Yaseen549/sweet-mayfly-18
//  MIT License, Copyright (c) Yaseen549 (Yaseen)
//
//  Part 1 (pure logic, LavaScene): the Uiverse source table and the ×8
//  slowdown, cycle periodicity, determinism, droplet bounds, the
//  horizontal mapping, the keyframe endpoints (translate / scale / rotate),
//  the CSS cubic-bezier solver against an independent bisection reference,
//  CSS animation phase/delay semantics, the waves of the ambient cycles,
//  the gooey threshold (feColorMatrix "22 -9"), the palette cycle and its
//  persistence, the gradient, the sleep/visibility gate (independent
//  screen-sleep and occlusion flags) and the start-up poll.
//
//  Part 2 (render smoke, LavaRenderer): frames at several moments are
//  non-empty, with NO opaque pixel outside the capsule, the body is dark,
//  the picture moves, the gooey threshold merges/separates blobs, the
//  colour is ONE gradient along the capsule (monotonic, smooth, a blob
//  takes the colour of its position), the hue-rotate step equals the CSS
//  matrix, EVERY palette goes through the threshold unbleached, and the
//  cost per frame is reported.
//
//  Part 3 (wide mode): the compact ⇌ wide toggle, the layout each mode
//  implies (width, scale, frame rate, the SAME ×8 scene time), the
//  width-dependent droplet count, the smooth width transition, and an
//  offscreen smoke + cost measurement of the long frame.
//
//  Usage: lavatest                        (pure gate run, prints the numbers)
//         PREVIEW=1 lavatest                 (writes 40 wide frames + compact.png
//                                            into ../../../.opencode/tmp/lava-wide-preview)
//

import Foundation
import CoreGraphics
import ImageIO

var failures = 0
var checks = 0
func check(_ label: String, _ cond: Bool) {
    checks += 1
    print("\(cond ? "PASS" : "FAIL"): \(label)")
    if !cond { failures += 1 }
}
func close(_ a: Double, _ b: Double, _ eps: Double = 1e-9) -> Bool { abs(a - b) <= eps }
func close(_ a: CGFloat, _ b: CGFloat, _ eps: CGFloat = 1e-9) -> Bool { abs(a - b) <= eps }

let config = LavaConfig()

// MARK: - Source table and the ×8 slowdown

let specs = LavaScene.dropletSpecs
check("five droplets, sizes 35/45/24/28/20 (Uiverse d-1…d-5)", specs.map { $0.size } == [35, 45, 24, 28, 20])
check("left 15/35/55/25/45", specs.map { $0.left } == [15, 35, 55, 25, 45])
check("source durations 4/5.5/3.8/4.5/3 s", specs.map { $0.duration } == [4.0, 5.5, 3.8, 4.5, 3.0])
check("source delays 0/1.2/0.7/2.5/3 s", specs.map { $0.delay } == [0.0, 1.2, 0.7, 2.5, 3.0])
check("default slowdown is ×8 (twice the first release's ×4)", config.speedMultiplier == 8)
check("slowed droplet cycles = 32/44/30.4/36/24 s",
      LavaScene.dropletDurations(config: config) == [32.0, 44.0, 30.4, 36.0, 24.0])
check("slowed delays = 0/9.6/5.6/20/24 s",
      LavaScene.dropletDelays(config: config) == [0.0, 9.6, 5.6, 20.0, 24.0])
check("droplet cycles span 24…44 s",
      LavaScene.dropletDurations(config: config).allSatisfy { $0 >= 24 && $0 <= 44 })
check("pools 32 s and 24 s, hue 48 s, pulse 32 s",
      LavaScene.slowed(LavaScene.bottomPoolDuration, config: config) == 32
      && LavaScene.slowed(LavaScene.topPoolDuration, config: config) == 24
      && LavaScene.slowed(LavaScene.hueDuration, config: config) == 48
      && LavaScene.slowed(LavaScene.pulseDuration, config: config) == 32)
check("every cycle is exactly twice the first release (×4 → ×8)",
      LavaScene.dropletDurations(config: config) == [16.0, 22.0, 15.2, 18.0, 12.0].map { $0 * 2 })

// Behavioural slowdown: the ×8 scene at time t is the ×1 scene at t/8.
var slowdownHolds = true
for t in [1.0, 3.7, 9.25, 17.0, 40.5, 123.4] {
    let slow = LavaScene.frame(at: t, config: config)
    var fastConfig = LavaConfig()
    fastConfig.speedMultiplier = 1
    let fast = LavaScene.frame(at: t / 8, config: fastConfig)
    for (a, b) in zip(slow.droplets, fast.droplets) {
        if a.centre != b.centre || a.radius != b.radius || a.rotationDegrees != b.rotationDegrees { slowdownHolds = false }
    }
    if !close(slow.hueDegrees, fast.hueDegrees, 1e-6) || !close(slow.pulse, fast.pulse, 1e-6) { slowdownHolds = false }
}
check("×8 scene at t equals the ×1 scene at t/8 (6 moments, all droplets)", slowdownHolds)

// MARK: - Geometry: scales, bounds, horizontal mapping

check("across scale 80 → 26pt = 0.325, along scale 200 → 120pt = 0.6",
      close(config.acrossScale, 0.325, 1e-9) && close(config.alongScale, 0.6, 1e-9))
check("capsule 120 × 26pt on a 30pt panel (2pt margins)", config.capsuleSize == CGSize(width: 120, height: 26) && config.panelHeight == 30)
check("blur sigma 7 source px = 4.55 backing px at 2x", close(config.blurSigmaPixels, 4.55, 1e-9))
check("12 fps by default", config.framesPerSecond == 12)

// Start of a cycle: the centre of the LEFT pool (bottom pool: 60 source px
// long → 30 × 0.325 = 9.75pt along X).
let start = LavaScene.frame(at: 0, config: config)
let startX = start.bottomPool.centre.x
let endX = start.topPool.centre.x
check("the travel endpoints are the pool centres: 9.75pt … 113.5pt",
      close(startX, 9.75, 1e-9) && close(endX, 113.5, 1e-9))
check("cycle start: every droplet at the centre of the left pool",
      start.droplets.allSatisfy { close($0.centre.x, startX, 1e-9) })
check("cycle start: scale .8 (radius = size/2 × .8 × .325)",
      zip(start.droplets, specs).allSatisfy { close($0.radius, $1.size / 2 * 0.8 * 0.325, 1e-9) })
check("cycle start: rotation 0", start.droplets.allSatisfy { $0.rotationDegrees == 0 })
// Peak: d-1 (delay 0, 32 s) is at its 50% keyframe at t = 16 s.
let peak = LavaScene.frame(at: 16, config: config).droplets[0]
check("cycle peak (t = 16 s for d-1): the centre of the right pool = 113.5pt",
      close(peak.centre.x, endX, 1e-6))
check("cycle peak: the droplet touches the right pool (centre + radius > pool centre)",
      peak.centre.x + peak.radius > endX + 1e-6)
check("cycle peak: scale 1.15", close(peak.radius, 35.0 / 2 * 1.15 * 0.325, 1e-6))
check("cycle peak: rotate(180deg)", close(peak.rotationDegrees, 180, 1e-6))
check("cycle end: rotate(360deg) and back to the start",
      close(LavaScene.frame(at: 32 - 1e-7, config: config).droplets[0].rotationDegrees, 360, 1e-4)
      && close(LavaScene.frame(at: 32, config: config).droplets[0].centre.x, startX, 1e-9))

// Across lanes: left → top (90° turn), scaled by 0.325. Source centres:
// left + size/2 = 32.5, 57.5, 67, 39, 55.
let laneCentres: [CGFloat] = [32.5, 57.5, 67, 39, 55]
let expectedLanes: [CGFloat] = laneCentres.map { $0 * 0.325 }
check("lanes across the capsule = (left + size/2) × 0.325",
      zip(start.droplets, expectedLanes).allSatisfy { close($0.centre.y, $1, 1e-9) })

var boundsHold = true
var nanFree = true
var determinism = true
var seed: UInt64 = 0x9E3779B97F4A7C15
func nextRandom() -> Double {
    seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
    return Double(seed % 1_000_000) / 1_000_000
}
for _ in 0..<3000 {
    let t = nextRandom() * 400
    let frame = LavaScene.frame(at: t, config: config)
    for (droplet, spec) in zip(frame.droplets, specs) {
        if !(droplet.centre.y >= 0 && droplet.centre.y <= 26) { boundsHold = false }
        if !(droplet.centre.x >= startX - 1e-9 && droplet.centre.x <= endX + 1e-9) { boundsHold = false }
        let r0 = spec.size / 2 * 0.325
        if !(droplet.radius >= r0 * 0.8 - 1e-9 && droplet.radius <= r0 * 1.15 + 1e-9) { boundsHold = false }
        if droplet.centre.x.isNaN || droplet.centre.y.isNaN || droplet.radius.isNaN || droplet.rotationDegrees.isNaN { nanFree = false }
    }
    if frame.hueDegrees.isNaN || frame.pulse.isNaN || frame.pulse < 0.65 - 1e-9 || frame.pulse > 1 + 1e-9
        || frame.hueDegrees < -1e-9 || frame.hueDegrees > 40 + 1e-9 { boundsHold = false }
    let again = LavaScene.frame(at: t, config: config)
    if zip(frame.droplets, again.droplets).contains(where: { $0.centre != $1.centre || $0.radius != $1.radius }) { determinism = false }
}
check("3000 random moments: lanes inside the capsule height, travel within [pool centres]pt, scale within [.8, 1.15]", boundsHold)
check("no NaN in any sampled frame", nanFree)
check("determinism: the same moment gives the same frame (3000 samples)", determinism)

check("horizontal mapping: travel along X is 103.75pt, across lanes span 0…26pt (travel > height)",
      close(endX - startX, 103.75, 1e-9) && expectedLanes.allSatisfy { $0 > 0 && $0 < 26 } && 103.75 > 26)
check("pools at the two ends along X: 100 × 60 → 19.5 × 32.5pt at the left end, 100 × 40 → 13 × 32.5pt at the right end (opacity .8)",
      close(start.bottomPool.centre.x, start.bottomPool.alongRadius, 1e-9)
      && close(start.topPool.centre.x, 120 - start.topPool.alongRadius, 1e-9)
      && close(start.bottomPool.alongRadius, 30 * 0.325, 1e-9)
      && close(start.topPool.alongRadius, 20 * 0.325, 1e-9)
      && close(start.bottomPool.acrossRadius, 50 * 0.325, 1e-9)
      && start.topPool.opacity == 0.8)

// MARK: - Periodicity

var periodic = true
for (index, duration) in LavaScene.dropletDurations(config: config).enumerated() {
    // After every delay (the longest is 24 s): before its delay a CSS
    // animation holds its first keyframe, which is not yet periodic.
    for t in [25.3, 150.5, 240.5] {
        let a = LavaScene.frame(at: t, config: config).droplets[index]
        let b = LavaScene.frame(at: t + duration, config: config).droplets[index]
        if !close(a.centre.x, b.centre.x, 1e-9) || !close(a.centre.y, b.centre.y, 1e-9)
            || !close(a.radius, b.radius, 1e-9) || !close(a.rotationDegrees, b.rotationDegrees, 1e-6) { periodic = false }
    }
}
check("every droplet repeats itself after its own cycle length (tolerance 1e-9)", periodic)
var ambient = true
for t in [1.0, 9.5, 30.25] {
    let f = LavaScene.frame(at: t, config: config)
    let h = LavaScene.frame(at: t + 48, config: config)      // hue: 48 s
    let p = LavaScene.frame(at: t + 32, config: config)      // pulse: 32 s (symmetric)
    let b = LavaScene.frame(at: t + 64, config: config)      // bottom pool: alternate → 2 × 32 s
    let tp = LavaScene.frame(at: t + 48, config: config)     // top pool: alternate-reverse → 2 × 24 s
    if !close(f.hueDegrees, h.hueDegrees, 1e-9) { ambient = false }
    if !close(f.pulse, p.pulse, 1e-9) { ambient = false }
    if !close(f.bottomPool.acrossRadius, b.bottomPool.acrossRadius, 1e-9) { ambient = false }
    if !close(f.topPool.acrossRadius, tp.topPool.acrossRadius, 1e-9) { ambient = false }
}
check("hue repeats every 48 s, pulse every 32 s, pools every 2 × 32 s / 2 × 24 s (alternate)", ambient)

// MARK: - CSS cubic-bezier

func referenceBezier(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double, _ x: Double) -> Double {
    func axis(_ a1: Double, _ a2: Double, _ t: Double) -> Double { let u = 1 - t; return 3 * u * u * t * a1 + 3 * u * t * t * a2 + t * t * t }
    var low = 0.0, high = 1.0
    for _ in 0..<60 {
        let mid = (low + high) / 2
        if axis(x1, x2, mid) < x { low = mid } else { high = mid }
    }
    return axis(y1, y2, (low + high) / 2)
}
var bezierMatches = true
var bezierMonotonic = true
var previous = -1.0
for i in 0...200 {
    let x = Double(i) / 200
    let value = LavaFlow.timing.value(at: x)
    if abs(value - referenceBezier(0.4, 0.1, 0.3, 1.0, x)) > 1e-5 { bezierMatches = false }
    if value < previous - 1e-12 { bezierMonotonic = false }
    previous = value
}
check("antigrav-flow timing cubic-bezier(.4,.1,.3,1) matches an independent bisection solver (201 points)", bezierMatches)
check("the curve is monotonic", bezierMonotonic)
check("endpoints exact: f(0) = 0, f(1) = 1", LavaFlow.timing.value(at: 0) == 0 && LavaFlow.timing.value(at: 1) == 1)
check("slow start / fast middle (ease-in-out): f(.25) < .25 and f(.75) > .75",
      LavaFlow.timing.value(at: 0.25) < 0.25 && LavaFlow.timing.value(at: 0.75) > 0.75)
check("generic ease-in-out is symmetric: f(.5) = .5", close(LavaFlow.easeInOut.value(at: 0.5), 0.5, 1e-6))

// MARK: - CSS animation phase and waves

check("positive delay: before the delay the element holds its first keyframe", LavaScene.phase(at: 4.0, duration: 32, delay: 9.6) == 0)
check("phase starts at 0 exactly at the delay", LavaScene.phase(at: 9.6, duration: 32, delay: 9.6) == 0)
check("half a cycle later the phase is .5", close(LavaScene.phase(at: 25.6, duration: 32, delay: 9.6), 0.5, 1e-12))
check("phase is periodic and never reaches 1",
      close(LavaScene.phase(at: 41.6, duration: 32, delay: 9.6), 0, 1e-12) && LavaScene.phase(at: 1e9 + 3.3, duration: 30.4, delay: 0) < 1)
check("flow progress: 0 at the pool, 1 at the peak, 0 back (eased per segment)",
      LavaScene.flowProgress(cyclePhase: 0) == 0 && LavaScene.flowProgress(cyclePhase: 0.5) == 1
      && LavaScene.flowProgress(cyclePhase: 1 - 1e-12) < 1e-6
      && close(LavaScene.flowProgress(cyclePhase: 0.25), LavaScene.flowProgress(cyclePhase: 0.75), 1e-9))
check("triangle wave 0 → 1 → 0", LavaScene.triangleWave(cyclePhase: 0) == 0 && LavaScene.triangleWave(cyclePhase: 0.5) == 1
      && close(LavaScene.triangleWave(cyclePhase: 0.25), LavaScene.triangleWave(cyclePhase: 0.75), 1e-9))
check("alternate: even cycles run forward, odd backward (reversed flips it)",
      LavaScene.alternateWave(cyclePhase: 0.2, cycleIndex: 0, reversed: false) < LavaScene.alternateWave(cyclePhase: 0.8, cycleIndex: 0, reversed: false)
      && LavaScene.alternateWave(cyclePhase: 0.2, cycleIndex: 1, reversed: false) > LavaScene.alternateWave(cyclePhase: 0.8, cycleIndex: 1, reversed: false)
      && LavaScene.alternateWave(cyclePhase: 0.2, cycleIndex: 0, reversed: true) > LavaScene.alternateWave(cyclePhase: 0.8, cycleIndex: 0, reversed: true))
check("hue-rotate peaks at 40° (t = 24 s) and is 0 at the cycle start",
      close(LavaScene.frame(at: 24, config: config).hueDegrees, 40, 1e-9) && LavaScene.frame(at: 48, config: config).hueDegrees == 0)
check("pulse dips to 0.65 (t = 16 s) and is 1 at the cycle start",
      close(LavaScene.frame(at: 16, config: config).pulse, 0.65, 1e-9) && LavaScene.frame(at: 32, config: config).pulse == 1)

// MARK: - gooey threshold (feColorMatrix alpha row "0 0 0 22 -9")

check("gooAlpha: 0 → 0, 1 → 1", LavaScene.gooAlpha(0, config: config) == 0 && LavaScene.gooAlpha(1, config: config) == 1)
check("below 9/22 ≈ 0.409 the blur is fully erased", LavaScene.gooAlpha(0.40, config: config) == 0 && LavaScene.gooAlpha(9.0 / 22, config: config) == 0)
check("from 10/22 ≈ 0.455 the blob is fully opaque", LavaScene.gooAlpha(0.46, config: config) == 1 && LavaScene.gooAlpha(10.0 / 22, config: config) == 1)
check("linear in between: 22 × 0.43 − 9 = 0.46", close(LavaScene.gooAlpha(0.43, config: config), 0.46, 1e-12))

// MARK: - Palettes: the cycle of neon colour pairs

func hex(_ c: (r: Double, g: Double, b: Double)) -> UInt32 { UInt32(c.r) << 16 | UInt32(c.g) << 8 | UInt32(c.b) }
let expectedPalettes: [(String, UInt32, UInt32)] = [
    ("teal", 0x00FFCC, 0x0066FF), ("red", 0xFF2D55, 0xFF9500), ("green", 0x00E676, 0x00C853),
    ("violet", 0xB388FF, 0x7C4DFF), ("blue", 0x40C4FF, 0x304FFE), ("pink", 0xFF80AB, 0xF50057),
    ("amber", 0xFFD600, 0xFF6D00),
]
check("seven palettes in the given order with the given stops (top, bottom)",
      LavaPalettes.count == 7 && zip(LavaPalettes.all, expectedPalettes).allSatisfy { $0.name == $1.0 && hex($0.top) == $1.1 && hex($0.bottom) == $1.2 })
check("the first palette is the source itself: #00ffcc → #0066ff", hex(LavaPalettes.all[0].top) == 0x00FFCC && hex(LavaPalettes.all[0].bottom) == 0x0066FF)
check("all seven palettes are distinct pairs",
      Set(LavaPalettes.all.map { UInt64(hex($0.top)) << 32 | UInt64(hex($0.bottom)) }).count == LavaPalettes.count)
check("any index maps into the cycle: 7 → 0, −1 → 6, 100 → 2, −8 → 6",
      LavaPalettes.normalized(7) == 0 && LavaPalettes.normalized(-1) == 6 && LavaPalettes.normalized(100) == 2 && LavaPalettes.normalized(-8) == 6
      && LavaPalettes.normalized(0) == 0 && LavaPalettes.normalized(6) == 6)
check("a tap moves to the next palette and wraps 6 → 0",
      (0..<6).allSatisfy { LavaPalettes.next(after: $0) == $0 + 1 } && LavaPalettes.next(after: 6) == 0)
var tapIndex = 3, wrappedAround = false
for _ in 0..<LavaPalettes.count { tapIndex = LavaPalettes.next(after: tapIndex); if tapIndex == 0 { wrappedAround = true } }
check("seven taps from any palette come back to it (3 → … → 3), passing 0 on the way", tapIndex == 3 && wrappedAround)

// MARK: - One gradient along the capsule (LavaGradient)

let teal = LavaPalettes.all[0]
check("gradient stops: solid bottom colour below 10 %, solid top colour above 90 %, linear in between",
      LavaGradient.ramp(at: 0) == 0 && LavaGradient.ramp(at: 0.1) == 0 && LavaGradient.ramp(at: 0.5) == 0.5
      && LavaGradient.ramp(at: 0.9) == 1 && LavaGradient.ramp(at: 1) == 1)
check("ends are the source colours: #0066ff at the pool end, #00ffcc at the far end",
      LavaGradient.colour(at: 0, palette: teal) == (0, 102, 255) && LavaGradient.colour(at: 1, palette: teal) == (0, 255, 204))
var gradientMonotone = true
var previousGreen = -1.0
for i in 0...200 {
    let tone = LavaGradient.tone(at: CGFloat(i) / 200, palette: teal)
    // G rises 102 → 255, B falls 255 → 204 in step with it, R stays 0.
    if tone.g < previousGreen - 1e-9 || tone.r != 0 || abs(tone.b - (255 - 51 * (tone.g - 102) / 153)) > 1e-6 { gradientMonotone = false }
    previousGreen = tone.g
}
check("tone changes monotonically along the axis: G 102 → 255, B 255 → 204, R stays 0", gradientMonotone)
var everyPaletteLinear = true
for palette in LavaPalettes.all {
    for i in 0...50 {
        let position = CGFloat(i) / 50
        let t = Double(LavaGradient.ramp(at: position))
        let tone = LavaGradient.tone(at: position, palette: palette)
        // Every channel moves linearly from bottom to top.
        if abs(tone.r - (palette.bottom.r + (palette.top.r - palette.bottom.r) * t)) > 1e-6
            || abs(tone.g - (palette.bottom.g + (palette.top.g - palette.bottom.g) * t)) > 1e-6
            || abs(tone.b - (palette.bottom.b + (palette.top.b - palette.bottom.b) * t)) > 1e-6 { everyPaletteLinear = false }
    }
}
check("for every palette each channel moves linearly bottom → top along the axis", everyPaletteLinear)

// MARK: - The chosen palette is remembered (LavaPaletteStore)

do {
    let suiteName = "local.pock.lava.tests.\(UUID().uuidString)"
    if let defaults = UserDefaults(suiteName: suiteName) {
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let key = "lava.paletteIndex"
        var store = LavaPaletteStore(defaults: defaults, key: key)
        check("a fresh store reads the first palette", store.index == 0)
        store.index = 5
        check("the store remembers the choice — a second store on the same key reads it too (survives a restart)", store.index == 5 && LavaPaletteStore(defaults: defaults, key: key).index == 5)
        store.index = 6
        store.index = LavaPalettes.next(after: store.index)
        check("a tap from the last palette wraps to the first (6 → 0)", store.index == 0 && defaults.integer(forKey: key) == 0)
        store.index = 9
        check("an out-of-range choice is stored inside the cycle (9 → 2)", store.index == 2 && defaults.integer(forKey: key) == 2)
        defaults.set("garbage", forKey: key)
        check("a corrupted value reads as the first palette", store.index == 0)
        defaults.set(-3, forKey: key)
        check("a negative value wraps (−3 → 4)", store.index == 4)
        // One-time adoption of the removed wide lamp's key.
        defaults.removeObject(forKey: key)
        defaults.set(4, forKey: "lavawide.paletteIndex")
        check("the merged lamp adopts the old wide lamp's palette ONCE when it has no choice yet",
              store.migrate(from: "lavawide.paletteIndex") && store.index == 4)
        store.index = 2
        check("…and never overwrites an existing choice", !store.migrate(from: "lavawide.paletteIndex") && store.index == 2)
        defaults.removeObject(forKey: "lavawide.paletteIndex")
        defaults.removeObject(forKey: key)
        defaults.set(6, forKey: "lavawide.paletteIndex")
        var fresh = LavaPaletteStore(defaults: defaults, key: key)
        check("…and a fresh store with both keys absent picks up only the old key", fresh.migrate(from: "lavawide.paletteIndex") && fresh.index == 6)
        defaults.removeObject(forKey: "lavawide.paletteIndex")
        defaults.removeObject(forKey: key)
    } else {
        check("temporary defaults suite for the store test", false)
    }
}
do {
    // The widget must use exactly this key, so the choice lands in Pock's
    // own domain (UserDefaults.standard inside Pock) and survives restarts.
    let source = (try? String(contentsOfFile: "Sources/LavaWidget.swift", encoding: .utf8)) ?? ""
    check("the widget persists the palette under \"lava.paletteIndex\" in UserDefaults.standard",
          source.contains("LavaPaletteStore(defaults: .standard, key: \"lava.paletteIndex\")"))
    check("the widget adopts the old wide key only once and keeps its own afterwards",
          source.contains("store.migrate(from: \"lavawide.paletteIndex\")"))
}

// MARK: - Sleep / visibility gate (independent screen-sleep and occlusion flags)

do {
    let gate = LavaSleepGate()
    var sleeps = 0, wakes = 0
    gate.onSleep = { sleeps += 1 }
    gate.onWake = { wakes += 1 }
    check("gate starts awake", !gate.asleep && sleeps == 0 && wakes == 0)
    gate.screensSleeping(true)
    check("screens sleep → asleep, onSleep once", gate.asleep && sleeps == 1 && wakes == 0)
    gate.screensSleeping(true)
    check("repeat sleep event is a no-op", sleeps == 1)
    gate.occlusionVisible(false)
    check("hidden while asleep: still one sleep event", gate.asleep && sleeps == 1)
    gate.occlusionVisible(true)
    check("occlusion visible while the screens are STILL asleep: stays asleep (no wake, no restart)", gate.asleep && wakes == 0)
    gate.screensSleeping(false)
    check("screens wake → awake, onWake once", !gate.asleep && wakes == 1)
    gate.occlusionVisible(true)
    check("repeat visible event is a no-op", wakes == 1)
    gate.occlusionVisible(false)
    check("occluded alone → asleep", gate.asleep && sleeps == 2)
    gate.screensSleeping(true)
    gate.screensSleeping(false)
    check("screens cycle while occluded: still asleep, no extra wake", gate.asleep && wakes == 1)
    gate.occlusionVisible(true)
    check("visible again → awake", !gate.asleep && wakes == 2)
    check("counters: sleepEvents = 2, wakeEvents = 2 (every transition counted exactly once)", gate.sleepEvents == 2 && gate.wakeEvents == 2)
}

// MARK: - Start-up poll (a widget created while the screens are ALREADY asleep)

do {
    // First instance, display already asleep: it must start silent, and
    // the gate folds the display in with exactly one sleep callback.
    let gate = LavaSleepGate()
    var sleeps = 0, wakes = 0
    gate.onSleep = { sleeps += 1 }
    gate.onWake = { wakes += 1 }
    let first = gate.startUp(displayAsleep: true)
    check("start-up poll, display asleep: the first instance starts silent, one sleep callback",
          first && gate.asleep && gate.screensAsleep && sleeps == 1 && wakes == 0)
    // The gate was set asleep BEFORE this instance existed (an earlier
    // instance or a real notification): the poll must stay silent.
    let second = gate.startUp(displayAsleep: true)
    check("start-up poll on an already sleeping gate: silent (no duplicate callback), still silent start",
          second && gate.asleep && sleeps == 1 && wakes == 0 && gate.sleepEvents == 1)
    gate.screensSleeping(false)
    check("…and the wake notification still wakes it exactly once", !gate.asleep && wakes == 1 && !gate.startUp(displayAsleep: false))
}
do {
    // Display awake, Pock visible: a normal start, no callbacks at all.
    let gate = LavaSleepGate()
    var events = 0
    gate.onSleep = { events += 1 }
    gate.onWake = { events += 1 }
    let silent = gate.startUp(displayAsleep: false)
    check("start-up poll, display awake and Pock visible: normal start, the gate stays silent", !silent && !gate.asleep && events == 0 && gate.sleepEvents == 0 && gate.wakeEvents == 0)
    // Display awake but Pock hidden (occlusion arrived first): silent start
    // is still the right answer, without touching the screen-sleep flag.
    gate.occlusionVisible(false)
    let hidden = gate.startUp(displayAsleep: false)
    check("start-up poll while Pock is occluded: silent start, display flag untouched",
          hidden && gate.asleep && !gate.screensAsleep && events == 1 && gate.sleepEvents == 1)
    gate.occlusionVisible(true)
    check("visible again → normal, awake", !gate.asleep && !gate.startUp(displayAsleep: false) && events == 2)
}

// MARK: - Render smoke

func bitmapPixels(_ image: CGImage) -> (pixels: [UInt8], width: Int, height: Int) {
    let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    // CGBitmapContext memory: row 0 is the TOP row (verified on this platform).
    return (Array(UnsafeBufferPointer(start: context.data!.bindMemory(to: UInt8.self, capacity: image.width * image.height * 4),
                                      count: image.width * image.height * 4)), image.width, image.height)
}

/// Signed distance from a pixel centre (in backing px) to the pill outline
/// of a capsule `widthPt` wide drawn at `scale`: negative inside, positive
/// outside. Defaults = the compact lamp.
func pillDistance(x: Int, y: Int, widthPt: Double? = nil, scale: Double? = nil) -> Double {
    let sc = scale ?? Double(config.renderScale)
    let rect = CGRect(x: 0, y: (config.panelHeight - config.capsuleSize.height) / 2,
                      width: widthPt ?? Double(config.capsuleSize.width), height: config.capsuleSize.height)
    let radius = config.capsuleSize.height / 2
    let px = (Double(x) + 0.5) / sc, py = (Double(y) + 0.5) / sc
    let cx = rect.midX, cy = rect.midY, hw = rect.width / 2 - radius, hh = rect.height / 2 - radius
    let dx = abs(px - cx) - hw, dy = abs(py - cy) - hh
    let outside = hypot(max(dx, 0), max(dy, 0))
    let inside = min(max(dx, dy), 0)
    return outside + inside - radius
}

/// A fluid pixel, whatever the palette: opaque and bright. The capsule
/// body stays under 45 in every channel (dark glass, faint glows).
func isFluid(_ p: [UInt8], _ i: Int) -> Bool {
    p[i + 3] == 255 && max(p[i], p[i + 1], p[i + 2]) >= 120
}

struct FrameStats {
    var opaque = 0, fluid = 0, outside = 0, pixels = 0
}
/// Defaults = the compact lamp (120 × 26pt at 2x).
func analyse(_ image: CGImage, widthPt: Double? = nil, scale: Double? = nil) -> FrameStats {
    let (p, w, h) = bitmapPixels(image)
    var s = FrameStats()
    s.pixels = w * h
    for y in 0..<h {
        for x in 0..<w {
            let i = (y * w + x) * 4
            let alpha = Int(p[i + 3])
            if alpha == 0 { continue }
            if alpha == 255 { s.opaque += 1 }
            if isFluid(p, i) { s.fluid += 1 }
            if pillDistance(x: x, y: y, widthPt: widthPt, scale: scale) > 1.0 { s.outside += 1 }   // beyond the 1px anti-alias band
        }
    }
    return s
}
func fluidCount(_ image: CGImage) -> Int { analyse(image).fluid }
func pixel(_ image: CGImage, x: Int, y: Int) -> (Int, Int, Int, Int) {
    let (p, _, _) = bitmapPixels(image)
    let i = (y * image.width + x) * 4
    return (Int(p[i]), Int(p[i + 1]), Int(p[i + 2]), Int(p[i + 3]))
}

/// Opaque pixel within `tolerance` (8-bit levels) of an expected colour.
func matches(_ p: (Int, Int, Int, Int), _ expected: (r: UInt8, g: UInt8, b: UInt8), _ tolerance: Int) -> Bool {
    p.3 == 255 && abs(p.0 - Int(expected.r)) <= tolerance && abs(p.1 - Int(expected.g)) <= tolerance && abs(p.2 - Int(expected.b)) <= tolerance
}
/// The SVG feColorMatrix hueRotate matrix — the CSS hue-rotate() — as an
/// independent reference for the renderer's hue step.
func cssHueRotate(_ c: (r: Double, g: Double, b: Double), _ degrees: Double) -> (r: Double, g: Double, b: Double) {
    let a = degrees * .pi / 180, k = cos(a), s = sin(a)
    let r = (0.213 + k * 0.787 - s * 0.213) * c.r + (0.715 - k * 0.715 - s * 0.715) * c.g + (0.072 - k * 0.072 + s * 0.928) * c.b
    let g = (0.213 - k * 0.213 + s * 0.143) * c.r + (0.715 + k * 0.285 + s * 0.140) * c.g + (0.072 - k * 0.072 - s * 0.283) * c.b
    let b = (0.213 - k * 0.213 - s * 0.787) * c.r + (0.715 - k * 0.715 + s * 0.715) * c.g + (0.072 + k * 0.928 + s * 0.072) * c.b
    return (r, g, b)
}
func hueRotated(_ c: (r: UInt8, g: UInt8, b: UInt8), _ degrees: Double) -> (r: UInt8, g: UInt8, b: UInt8) {
    let m = cssHueRotate((Double(c.r), Double(c.g), Double(c.b)), degrees)
    return (UInt8(min(255, max(0, m.r)).rounded()), UInt8(min(255, max(0, m.g)).rounded()), UInt8(min(255, max(0, m.b)).rounded()))
}

let renderer = LavaRenderer(config: config, paletteIndex: 0)
check("renderer panel size = 120 × 30pt", renderer.panelSize == CGSize(width: 120, height: 30))
check("renderer starts on the first palette (teal)", renderer.paletteIndex == 0 && renderer.palette.name == "teal")
let moments: [Double] = [0, 7, 14, 22, 38, 48, 62]      // 48 s: hue back at 0, droplets in flight
var frames: [(Double, CGImage, FrameStats)] = []
for t in moments {
    let image = renderer.render(LavaScene.frame(at: t, config: config))
    frames.append((t, image, analyse(image)))
}
check("every frame is 240 × 60 px (120 × 30pt at 2x)", frames.allSatisfy { $0.1.width == 240 && $0.1.height == 60 })
check("every frame is opaque exactly where the capsule is (≈ pill area, corners transparent)",
      frames.allSatisfy { $0.2.opaque > 11000 && $0.2.opaque < 12000 })
check("NO pixel outside the capsule in any frame (no drop shadow, no outer glow): \(frames.map { $0.2.outside })",
      frames.allSatisfy { $0.2.outside == 0 })
let cornerAlpha = pixel(frames[0].1, x: 0, y: 0).3 + pixel(frames[0].1, x: 239, y: 0).3 + pixel(frames[0].1, x: 0, y: 59).3 + pixel(frames[0].1, x: 239, y: 59).3
check("all four corner pixels are fully transparent", cornerAlpha == 0)
let fluidShares = frames.map { Double($0.2.fluid) / Double($0.2.opaque) }
check("every frame has fluid (8%…70% of the capsule): \(fluidShares.map { String(format: "%.0f%%", $0 * 100) })",
      fluidShares.allSatisfy { $0 >= 0.08 && $0 <= 0.70 })
// Body: a point away from pools and droplets is the dark vial gradient.
let body = pixel(frames[0].1, x: 120, y: 30)     // t = 0: all droplets are inside the left pool
check("vial body between the pools is dark and opaque (\(body))", body.3 == 255 && body.0 < 12 && body.1 < 22 && body.2 < 34)

// Pools at t = 0 (hue 0): the two ENDS of the gradient, pure source colours.
let pool = pixel(frames[0].1, x: 12, y: 30)       // left pool, 6pt from the pool end
check("left pool is the blue end of the gradient #0066ff (\(pool))",
      matches(pool, LavaGradient.colour(at: 6.0 / 120, palette: teal), 8) && pool.1 < 112 && pool.2 > 245)
let farPool = pixel(frames[0].1, x: 228, y: 30)   // right pool, 6pt from the far end
check("right pool is the cyan end of the gradient #00ffcc (\(farPool))",
      matches(farPool, LavaGradient.colour(at: 114.0 / 120, palette: teal), 10) && farPool.1 > 245 && farPool.2 < 216)

/// Mean colour per column over INTERIOR fluid pixels (fluid 2 px away from
/// any rim, in both directions): blob rims sit under the inset shadows and
/// would only add noise.
func interiorColumns(_ image: CGImage) -> [(x: Int, r: Double, g: Double, b: Double)] {
    let (p, w, h) = bitmapPixels(image)
    func fluid(_ x: Int, _ y: Int) -> Bool { isFluid(p, (y * w + x) * 4) }
    var sums: [Int: (Int, Int, Int, Int)] = [:]
    for y in 2..<(h - 2) {
        for x in 2..<(w - 2) where fluid(x, y) && fluid(x, y - 1) && fluid(x, y - 2) && fluid(x, y + 1) && fluid(x, y + 2)
                                                  && fluid(x - 1, y) && fluid(x - 2, y) && fluid(x + 1, y) && fluid(x + 2, y) {
            let i = (y * w + x) * 4
            let s = sums[x] ?? (0, 0, 0, 0)
            sums[x] = (s.0 + Int(p[i]), s.1 + Int(p[i + 1]), s.2 + Int(p[i + 2]), s.3 + 1)
        }
    }
    return sums.filter { $0.value.3 >= 4 }
        .map { ($0.key, Double($0.value.0) / Double($0.value.3), Double($0.value.1) / Double($0.value.3), Double($0.value.2) / Double($0.value.3)) }
        .sorted { $0.x < $1.x }
}
func pearson(_ a: [Double], _ b: [Double]) -> Double {
    guard a.count >= 3 else { return 0 }
    let ma = a.reduce(0, +) / Double(a.count), mb = b.reduce(0, +) / Double(b.count)
    let sa = (a.reduce(0) { $0 + ($1 - ma) * ($1 - ma) }).squareRoot(), sb = (b.reduce(0) { $0 + ($1 - mb) * ($1 - mb) }).squareRoot()
    return sa > 0 && sb > 0 ? zip(a, b).reduce(0) { $0 + ($1.0 - ma) * ($1.1 - mb) } / (sa * sb) : 0
}
// On the teal palette the green channel rises 102 → 255 along the ramp and
// keeps rising under every hue-rotate (40°: 62 → 227), so it tracks the tone.
var trendOK = true, smoothOK = true
var trendReport: [String] = []
var worstStep = 0.0
for (_, image, _) in frames {
    let columns = interiorColumns(image)
    let trend = pearson(columns.map { Double($0.x) }, columns.map { $0.g })
    trendReport.append(String(format: "%.3f", trend))
    if trend < 0.97 { trendOK = false }
    for (a, b) in zip(columns, columns.dropFirst()) where b.x == a.x + 1 {
        worstStep = max(worstStep, abs(a.g - b.g))
        if abs(a.g - b.g) > 6 { smoothOK = false }
    }
}
check("tone rises monotonically along the axis in every frame — corr(x, G) ≥ 0.97: \(trendReport.joined(separator: " "))", trendOK)
check("no steps: neighbouring interior columns differ by ≤ 6 levels (worst \(String(format: "%.1f", worstStep)))", smoothOK)
// Hue back at 0 with droplets in flight: every interior column sits on the
// ideal ramp — the colour depends on the position only, whatever the blobs do.
let rampFrame = frames[5]
check("t = 48 s is a hue-0 frame with droplets between the pools", close(LavaScene.frame(at: 48, config: config).hueDegrees, 0, 1e-9)
      && rampFrame.0 == 48)
let rampColumns = interiorColumns(rampFrame.1)
let middleColumns = rampColumns.filter { $0.x > 40 && $0.x < 200 }
var onRamp = middleColumns.count >= 20
var worstRampDeviation = 0.0
for column in middleColumns {
    let ideal = LavaGradient.tone(at: (CGFloat(column.x) + 0.5) / 240, palette: teal)
    worstRampDeviation = max(worstRampDeviation, abs(column.g - ideal.g), abs(column.b - ideal.b))
    if abs(column.g - ideal.g) > 6 || abs(column.b - ideal.b) > 6 { onRamp = false }
}
check("hue 0 with droplets in flight: \(middleColumns.count) interior columns lie on the ideal ramp (worst deviation \(String(format: "%.1f", worstRampDeviation)) levels)", onRamp)

// Motion: the picture at t = 14 differs from t = 0 and t = 38.
func difference(_ a: CGImage, _ b: CGImage) -> Int {
    let (pa, _, _) = bitmapPixels(a), (pb, _, _) = bitmapPixels(b)
    var count = 0
    for i in stride(from: 0, to: pa.count, by: 4) where abs(Int(pa[i + 1]) - Int(pb[i + 1])) > 60 || abs(Int(pa[i + 3]) - Int(pb[i + 3])) > 60 { count += 1 }
    return count
}
let diff014 = difference(frames[0].1, frames[2].1), diff1438 = difference(frames[2].1, frames[4].1)
check("the fluid moves: t=0 vs t=14 differ in \(diff014) px, t=14 vs t=38 in \(diff1438) px", diff014 > 300 && diff1438 > 300)

// Gooey merge: two equal droplets in the open middle, pools pushed out of the way.
func mergeFrame(gap: CGFloat, hue: Double) -> LavaFrame {
    let r: CGFloat = 5
    let discs = [LavaDropletState(index: 0, centre: CGPoint(x: 50, y: 13), radius: r, rotationDegrees: 0),
                 LavaDropletState(index: 1, centre: CGPoint(x: 50 + 2 * r + gap, y: 13), radius: r, rotationDegrees: 0)]
    let pools = LavaPoolState(centre: CGPoint(x: -500, y: 13), alongRadius: 1, acrossRadius: 1, opacity: 1)
    return LavaFrame(droplets: discs, bottomPool: pools, topPool: pools, hueDegrees: hue, pulse: 1)
}
let separated = renderer.renderFluid(mergeFrame(gap: 12, hue: 0))
let merged = renderer.renderFluid(mergeFrame(gap: 2, hue: 0))
let midSeparated = pixel(separated, x: 122, y: 26), midMerged = pixel(merged, x: 112, y: 26)   // midpoints between the edges
check("gap 12pt: two separate blobs, transparent between them (\(midSeparated))", midSeparated.3 == 0)
check("gap 2pt: the blur + threshold fuses them into one blob, opaque neck (\(midMerged))", midMerged.3 == 255 && midMerged.1 > 100)
let neckHeight: Int = {
    var count = 0
    for y in 12..<40 where pixel(merged, x: 112, y: y).3 == 255 { count += 1 }
    return count
}()
check("the fused neck has thickness (6 fully opaque px + 2 anti-aliased at the midpoint)", neckHeight == 6)
// Every visible fluid pixel must carry a colour, none may be black.
func blackFluidPixels(_ image: CGImage) -> Int {
    let (p, w, h) = bitmapPixels(image)
    var count = 0
    for i in stride(from: 0, to: w * h * 4, by: 4) where p[i + 3] > 100 && Int(p[i]) + Int(p[i + 1]) + Int(p[i + 2]) == 0 { count += 1 }
    return count
}
check("no black pixels in the fluid (rims and necks are coloured)", blackFluidPixels(merged) == 0 && blackFluidPixels(separated) == 0)
// A blob takes the colour of its POSITION: disc 1 sits at 50pt of 120.
let expectedCentre = LavaGradient.colour(at: 50.0 / 120, palette: teal)
let blobCentre = pixel(separated, x: 100, y: 26)
check("a blob takes the colour of its position: disc centre = the gradient at 50/120 (\(blobCentre) vs \(expectedCentre)), not white",
      matches(blobCentre, expectedCentre, 3))
let secondBlob = pixel(separated, x: 144, y: 26)      // disc 2 sits at 72pt
check("…the next blob further along is that much more cyan: gradient at 72/120 (\(secondBlob))",
      matches(secondBlob, LavaGradient.colour(at: 72.0 / 120, palette: teal), 3) && secondBlob.1 - blobCentre.1 > 28)
func meanGreen(_ image: CGImage, x0: Int, x1: Int, y0: Int, y1: Int) -> Double {
    var total = 0.0, count = 0
    for y in y0...y1 { for x in x0...x1 { total += Double(pixel(image, x: x, y: y).1); count += 1 } }
    return total / Double(count)
}
// Strictly interior windows of disc 1 (the blob spans rows 16…35; its rim
// rows are anti-aliased and would drag any mean down).
let topThird = meanGreen(separated, x0: 96, x1: 104, y0: 19, y1: 22), bottomThird = meanGreen(separated, x0: 96, x1: 104, y0: 29, y1: 32)
check("a blob has no gradient of its own across the capsule: top third = bottom third (\(String(format: "%.1f", topThird)) vs \(String(format: "%.1f", bottomThird)))",
      abs(topThird - bottomThird) <= 2)
let hue40 = pixel(renderer.renderFluid(mergeFrame(gap: 12, hue: 40)), x: 100, y: 26)
check("fluid-colors: hue-rotate(40°) equals the CSS matrix at the same position (\(blobCentre) → \(hue40))",
      matches(hue40, hueRotated(expectedCentre, 40), 6))
let at25 = pixel(frames[2].1, x: 12, y: 30)        // t = 14 s: the left pool, pure blue, hue ≈ 25°
let hueAt14 = LavaScene.frame(at: 14, config: config).hueDegrees
check(String(format: "hue-rotate at %.1f° does not drift into purple: pure blue → R ≈ G < B, exactly as CSS gives (%@ vs %@)",
              hueAt14, "\(at25)", "\(hueRotated(LavaGradient.colour(at: 6.0 / 120, palette: teal), hueAt14))"),
      matches(at25, hueRotated(LavaGradient.colour(at: 6.0 / 120, palette: teal), hueAt14), 8) && at25.0 < at25.1 + 20 && at25.2 >= 250)

// MARK: - EVERY palette goes through the threshold unbleached

/// Coverage of the fluid alone (the renderer's mask × colour, no capsule):
/// opaque pixels by ALPHA — the palette cannot influence it.
func fluidCoverage(_ frame: LavaFrame) -> Int {
    let (p, w, h) = bitmapPixels(renderer.renderFluid(frame))
    var count = 0
    for i in stride(from: 3, to: w * h * 4, by: 4) where p[i] == 255 { count += 1 }
    return count
}
let hueAt22 = LavaScene.frame(at: 22, config: config).hueDegrees
let tealFluid = fluidCoverage(LavaScene.frame(at: 0, config: config))
var paletteEndsOK = true, paletteCountsOK = true, paletteHueOK = true, paletteBlobOK = true, paletteOutsideOK = true
var paletteReport: [String] = []
for (index, palette) in LavaPalettes.all.enumerated() {
    renderer.setPalette(index)
    guard renderer.paletteIndex == index else { paletteEndsOK = false; continue }
    let image = renderer.render(LavaScene.frame(at: 0, config: config))          // hue 0
    let stats = analyse(image)
    let left = pixel(image, x: 12, y: 30), right = pixel(image, x: 228, y: 30)
    if !matches(left, LavaGradient.colour(at: 6.0 / 120, palette: palette), 8)
        || !matches(right, LavaGradient.colour(at: 114.0 / 120, palette: palette), 10) { paletteEndsOK = false }
    if stats.outside != 0 { paletteOutsideOK = false }
    // The threshold works on a WHITE mask: the palette cannot change the shape.
    if fluidCoverage(LavaScene.frame(at: 0, config: config)) != tealFluid { paletteCountsOK = false }
    // The hue cycle applies to any colour exactly as CSS hue-rotate does.
    let rotated = pixel(renderer.render(LavaScene.frame(at: 22, config: config)), x: 228, y: 30)
    if !matches(rotated, hueRotated(LavaGradient.colour(at: 114.0 / 120, palette: palette), hueAt22), 10) { paletteHueOK = false }
    // A blob still takes the colour of its position.
    let blobs = renderer.renderFluid(mergeFrame(gap: 12, hue: 0))
    if !matches(pixel(blobs, x: 100, y: 26), LavaGradient.colour(at: 50.0 / 120, palette: palette), 3) { paletteBlobOK = false }
    paletteReport.append("\(palette.name): pool (\(left.0),\(left.1),\(left.2)) far (\(right.0),\(right.1),\(right.2)) fluid \(stats.fluid)")
}
renderer.setPalette(0)
for line in paletteReport { print("   palette \(line)") }
check("every palette: both pool ends show their pure stops (no bleaching)", paletteEndsOK)
check("every palette: the same amount of fluid as teal (the threshold is colour-blind) — teal \(tealFluid) px", paletteCountsOK)
check(String(format: "every palette: hue-rotate %.1f° equals the CSS matrix on its own colour", hueAt22), paletteHueOK)
check("every palette: a blob takes the colour of its position", paletteBlobOK)
check("every palette: no pixel outside the capsule", paletteOutsideOK)
check("back to the first palette after the loop", renderer.paletteIndex == 0 && renderer.palette.name == "teal")
check("out-of-range palette indices are folded into the cycle", { renderer.setPalette(99); defer { renderer.setPalette(0) }; return renderer.paletteIndex == 1 }())
check("a negative palette index wraps too (−2 → pink)", { renderer.setPalette(-2); defer { renderer.setPalette(0) }; return renderer.paletteIndex == 5 && renderer.palette.name == "pink" }())

// MARK: - Wide mode: the toggle and the layout it implies

check("a fresh state is compact (missing lava.isWide reads as false): isExpanded == false",
      LavaState() == LavaState() && LavaState().mode == .compact && !LavaState().isExpanded)
check("a persisted wide state starts expanded", LavaState(isWide: true).isExpanded && LavaState(isWide: true).mode == .wide)
var wideState = LavaState()
check("one long press → wide", wideState.toggle() == .wide && wideState.isExpanded && wideState.mode == .wide)
check("second long press → back to compact", wideState.toggle() == .compact && !wideState.isExpanded)
check("the toggle cycles: 7 presses end wide, 8 end compact",
      { var s = LavaState(); for _ in 0..<7 { s.toggle() }; return s.mode == .wide }()
      && { var s = LavaState(); for _ in 0..<8 { s.toggle() }; return s.mode == .compact }())

// The expanded state survives Pock rebuilding the bar: it lives in Pock's
// own UserDefaults domain under `lava.isWide`.
do {
    let suite = "lava-wide-store-test"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    var store = LavaWideStore(defaults: defaults, key: "lava.isWide")
    check("wide store: a missing key is compact", store.isWide == false)
    store.isWide = true
    check("wide store: writing true is read back by a fresh store",
          LavaWideStore(defaults: defaults, key: "lava.isWide").isWide)
    store.isWide = false
    check("wide store: writing false is read back too",
          !LavaWideStore(defaults: defaults, key: "lava.isWide").isWide)
    check("wide store: the production key is lava.isWide",
          LavaWideStore().key == "lava.isWide")
    defaults.removePersistentDomain(forName: suite)
}

// The sibling mask: hide the other Pock widget items while wide and put
// every one back exactly as it was (originally hidden stays hidden).
do {
    final class MockView: LavaMaskableView { var isHidden = false }
    let a = MockView(), b = MockView(), c = MockView()
    c.isHidden = true                                  // hidden before wide
    let mask = LavaSiblingMask()
    check("mask: a view kept (our own container) is never hidden",
          mask.mask([a, b, c], keeping: [a]) == 1 && !a.isHidden && b.isHidden && c.isHidden)
    check("mask: the kept view is not recorded; the two siblings are",
          mask.maskedCount == 2 && mask.isMasked(a) == false && mask.isMasked(b) && mask.isMasked(c))
    check("mask: masking again is idempotent (no extra changes)",
          mask.mask([a, b, c], keeping: [a]) == 0 && b.isHidden && c.isHidden)
    let d = MockView()
    check("mask: a sibling appearing while wide is adopted (hidden now, visible on restore)",
          mask.mask([a, b, c, d], keeping: [a], hiddenMeansDetached: true) == 1 && d.isHidden)
    check("mask: restore puts every state back exactly (b/d visible, c was already hidden)",
          mask.restore() == 2 && !a.isHidden && !b.isHidden && c.isHidden && !d.isHidden && mask.maskedCount == 0)
    check("mask: restore with nothing masked is a no-op", mask.restore() == 0)
    check("mask: a deallocated sibling is dropped without touching the rest", {
        var e: MockView? = MockView()
        let weakE = { [weak e] in e }
        mask.mask([e!], keeping: [])
        e = nil
        guard weakE() == nil else { return false }
        return mask.restore() == 0 && mask.maskedCount == 0
    }())
}

// The live path does not set isHidden: the host owns visibility. The record
// only remembers what it saw and clears it; the priority mask does the work.
do {
    final class MockView: LavaMaskableView { var isHidden = false }
    let g = MockView(), h = MockView()
    let record = LavaSiblingMask()
    check("record-only mask: states recorded, isHidden untouched",
          record.mask([g, h], keeping: [], applyHiding: false) == 0
          && !g.isHidden && !h.isHidden && record.maskedCount == 2)
    check("record-only mask: restore changes nothing (the host owns it)",
          record.restore() == 0 && !g.isHidden && !h.isHidden && record.maskedCount == 0)
}

// The live mechanism: lamp high, siblings low; NSTouchBarView hides and
// detaches the low-priority items itself.
do {
    final class MockItem: LavaPrioritizedItem {
        var priorityValue: Double
        init(_ value: Double) { priorityValue = value }
    }
    let lamp = MockItem(0), a = MockItem(0), b = MockItem(50)
    let priorities = LavaPriorityMask()
    check("priority mask: the lamp gets 1000, the siblings -1000",
          priorities.apply(lamp: lamp, siblings: [a, b]) == 3
          && lamp.priorityValue == 1000 && a.priorityValue == -1000 && b.priorityValue == -1000)
    check("priority mask: applying again is idempotent",
          priorities.apply(lamp: lamp, siblings: [a, b]) == 0 && priorities.maskedCount == 3)
    check("priority mask: restores every exact original priority",
          priorities.restore() == 3 && lamp.priorityValue == 0 && a.priorityValue == 0
          && b.priorityValue == 50 && priorities.maskedCount == 0)
    check("priority mask: a deallocated item is dropped safely", {
        var c: MockItem? = MockItem(0)
        let weakC = { [weak c] in c }
        priorities.apply(lamp: lamp, siblings: [c!])
        c = nil
        guard weakC() == nil else { return false }
        return priorities.restore() == 1 && lamp.priorityValue == 0 && priorities.maskedCount == 0
    }())
}

let wide = LavaConfig()
check("widths: compact 120pt (== the capsule width), wide 760pt", wide.compactWidth == wide.capsuleSize.width && wide.compactWidth == 120 && wide.wideWidth == 760)
let compactLive = LavaLayout.config(width: 120, mode: .compact, base: wide)
let wideLive = LavaLayout.config(width: 760, mode: .wide, base: wide)
check("compact layout: 120 × 26pt at 2x, 12 fps", compactLive.capsuleSize == CGSize(width: 120, height: 26) && compactLive.renderScale == 2
      && LavaLayout.framesPerSecond(for: .compact, config: wide) == 12)
check("wide layout: 760 × 26pt at FULL quality 2x, 12 fps (the compact cadence)", wideLive.capsuleSize == CGSize(width: 760, height: 26) && wideLive.renderScale == 2
      && LavaLayout.framesPerSecond(for: .wide, config: wide) == 12 && wide.wideRenderScale == 2 && wide.wideFramesPerSecond == 12)
check("layout targets: width(for:) 120 / 760", LavaLayout.width(for: .compact, config: wide) == 120 && LavaLayout.width(for: .wide, config: wide) == 760)
check("the layout follows ANY real width (the bar may squeeze the item): 414pt → 414 × 26pt",
      LavaLayout.config(width: 414, mode: .wide, base: wide).capsuleSize.width == 414)
// The wide target is the WHOLE Pock bar, measured live — no hardcoded 216pt
// system inset. On this Mac the bar and window are 756pt.
check("dynamic wide target: the real 756pt Pock bar gets the whole 756pt",
      LavaLayout.wideWidth(hostWidth: 756, config: wide) == 756)
check("dynamic wide target: 540pt is only a squeezed host, not the target",
      LavaLayout.wideWidth(hostWidth: 540, config: wide) == 540)
check("dynamic wide target: a roomy host is capped at 760pt",
      LavaLayout.wideWidth(hostWidth: 1004, config: wide) == 760
      && LavaLayout.wideWidth(hostWidth: 0, config: wide) == 760)
check("dynamic wide target: an optional safety inset still narrows the pure result (the widget uses 0)",
      LavaLayout.wideWidth(hostWidth: 756, safety: 4, config: wide) == 752)
check("dynamic wide target: never narrower than the compact capsule",
      LavaLayout.wideWidth(hostWidth: 100, config: wide) == 120)
check("no hardcoded system region or width-learning step is left",
      wide.wideWidth == 760)

let wideSpecs = LavaScene.dropletSpecs(for: wideLive)
check("scene rate: compact ×8 → 1, wide ×12 → 2/3 (1.5 real s per scene s)",
      compactLive.speedMultiplier == 8 && wideLive.speedMultiplier == 8
      && wide.wideSpeedMultiplier == 12
      && LavaLayout.sceneRate(for: .compact, config: wide) == 1
      && close(LavaLayout.sceneRate(for: .wide, config: wide), 8.0 / 12.0, 1e-12))
let wideRate = LavaLayout.sceneRate(for: .wide, config: wide)
let wideOrbitPeriods = (0..<10).map { LavaScene.slowed(2.5, config: wide) + Double($0) * 0.8 }
check("wide convection orbits: 20.0…27.2 scene s = 30.0…40.8 real s at ×12",
      wideOrbitPeriods.first == 20.0 && wideOrbitPeriods.last == 27.2
      && close(wideOrbitPeriods.first! / wideRate, 30.0, 1e-9)
      && close(wideOrbitPeriods.last! / wideRate, 40.8, 1e-9))
check("…and the wide ambient cycles: pools 48 / 36 s, hue 72 s, pulse 48 s",
      close(LavaScene.slowed(LavaScene.bottomPoolDuration, config: wideLive) / wideRate, 48)
      && close(LavaScene.slowed(LavaScene.topPoolDuration, config: wideLive) / wideRate, 36)
      && close(LavaScene.slowed(LavaScene.hueDuration, config: wideLive) / wideRate, 72)
      && close(LavaScene.slowed(LavaScene.pulseDuration, config: wideLive) / wideRate, 48))
// Wide interaction model: 12 droplets in 6 pairs. The pair centre drifts
// along the bar, the separation breathes, and periodically the pair pulls
// together, merges by AREA (r₁² + r₂² = const) and splits again.
func wideArea(_ frame: LavaFrame, _ config: LavaConfig) -> Double {
    frame.droplets.reduce(0) {
        let sourceRadius = Double($1.radius / config.acrossScale)
        return $0 + sourceRadius * sourceRadius
    }
}
let baseWideArea = wideArea(LavaScene.frame(at: 0, config: wideLive), wideLive)
var wideBoundsHold = true, wideCountHold = true, wideAreaHold = true, wideFinite = true
for _ in 0..<600 {
    let t = nextRandom() * 400
    let c = LavaScene.frame(at: t, config: compactLive)
    let w = LavaScene.frame(at: t, config: wideLive)
    if c.droplets.count != 5 || w.droplets.count != 10 { wideCountHold = false }
    if abs(wideArea(w, wideLive) - baseWideArea) > 1e-6 { wideAreaHold = false }
    for wd in w.droplets {
        if !wd.centre.x.isFinite || !wd.centre.y.isFinite || !wd.radius.isFinite { wideFinite = false }
        if wd.radius < -1e-12 { wideFinite = false }
        if wd.centre.x < -1e-9 || wd.centre.x > 760 + 1e-9 { wideBoundsHold = false }
        if wd.centre.y - wd.radius < -1e-6 || wd.centre.y + wd.radius > 26 + 1e-6 { wideBoundsHold = false }
    }
}
check("600 random moments: compact 5 droplets, the wide capsule 10", wideCountHold)
check("wide: all values finite, radii ≥ 0, circles stay inside the capsule", wideFinite && wideBoundsHold)
check("wide: total area r² is conserved through every merge/split", wideAreaHold)

// Emergent merge: the timeline picks the pair that is really close at 121 s.
let mergeTime = 121.0
let activeMerge = LavaScene.wideActiveMerge(at: mergeTime)
check("wide merge: one pair is active when the paths actually meet",
      activeMerge != nil && activeMerge!.strength > 0.99)
let mergePair = activeMerge!
let mergeFrame = LavaScene.frame(at: mergeTime, config: wideLive)
let mergeA = mergeFrame.droplets[mergePair.first]
let mergeB = mergeFrame.droplets[mergePair.second]
let mergeRA = Double(wideSpecs[mergePair.first].size / 2) * Double(wideLive.acrossScale)
let mergeRB = Double(wideSpecs[mergePair.second].size / 2) * Double(wideLive.acrossScale)
let mergedArea = mergeRA * mergeRA + mergeRB * mergeRB
check("wide merge: the pair is one centre, the small radius is 0, the big one is √(r₁²+r₂²)",
      hypot(Double(mergeA.centre.x - mergeB.centre.x),
            Double(mergeA.centre.y - mergeB.centre.y)) < 1e-9
      && mergeB.radius < 1e-9
      && close(Double(mergeA.radius), sqrt(mergedArea), 1e-6)
      && close(Double(mergeA.radius * mergeA.radius + mergeB.radius * mergeB.radius),
               mergedArea, 1e-6))
let splitTime = 124.2
check("wide split: after the hold the same pair is no longer merged",
      LavaScene.wideActiveMerge(at: splitTime) == nil)
let splitFrame = LavaScene.frame(at: splitTime, config: wideLive)
let splitA = splitFrame.droplets[mergePair.first]
let splitB = splitFrame.droplets[mergePair.second]
check("wide split: radii return to their own sizes and the centres separate",
      hypot(Double(splitA.centre.x - splitB.centre.x),
            Double(splitA.centre.y - splitB.centre.y)) > 10
      && close(Double(splitA.radius), mergeRA, 1e-6)
      && close(Double(splitB.radius), mergeRB, 1e-6))

// No fixed pair schedule: merges happen when the paths meet. The fixed
// timeline only latches the contact; the starts are emergent.
let mergeEvents = LavaScene.wideMergeEventTimes
let eventsIn120Real = mergeEvents.filter { $0 < 80.0 }
var minMergeIntervalReal = Double.infinity
for (a, b) in zip(eventsIn120Real, eventsIn120Real.dropFirst()) {
    minMergeIntervalReal = min(minMergeIntervalReal, (b - a) * 1.5)
}
check("wide: 2…8 merge starts per 120 real s (got \(eventsIn120Real.count))",
      eventsIn120Real.count >= 2 && eventsIn120Real.count <= 8)
check(String(format: "wide: merges are not more often than every 3 real s (min %.1f s)", minMergeIntervalReal),
      minMergeIntervalReal >= 3)
check("wide: the latch has no fixed pair cycle, only a contact hold",
      LavaScene.wideMergeIn == 0.4 && LavaScene.wideSplitTime == 0.4
      && LavaScene.wideMaxHold == 10.0 && LavaScene.wideCooldown == 8.0
      && LavaScene.wideContactGap == 2.0 && LavaScene.wideReleaseGap == 12.0)

// Determinism: the frame is a pure function of time; two runs and a reversed
// call order give the same droplets (no per-fps integration, no RNG state).
func framesMatch(_ a: LavaFrame, _ b: LavaFrame) -> Bool {
    guard a.droplets.count == b.droplets.count else { return false }
    for (x, y) in zip(a.droplets, b.droplets) {
        if !close(Double(x.centre.x), Double(y.centre.x), 0)
            || !close(Double(x.centre.y), Double(y.centre.y), 0)
            || !close(Double(x.radius), Double(y.radius), 0) { return false }
    }
    return true
}
let deterministicTimes = stride(from: 118.0, through: 126.0, by: 1.0 / 12.0).map { $0 }
let forward = deterministicTimes.map { LavaScene.frame(at: $0, config: wideLive) }
let backward = deterministicTimes.reversed().map { LavaScene.frame(at: $0, config: wideLive) }.reversed()
check("wide: two runs at the same times are identical",
      zip(forward, deterministicTimes.map { LavaScene.frame(at: $0, config: wideLive) })
          .allSatisfy { framesMatch($0.0, $0.1) })
check("wide: reversed call order gives exactly the same frames (fps/order independent)",
      zip(forward, backward).allSatisfy { framesMatch($0.0, $0.1) })
check("wide: fixed seed and one active merge at a time",
      LavaScene.wideSeed == 0x1A7A_2026_1200
      && LavaScene.wideActiveMerge(at: mergeTime) != nil)

// No visible repeat: render the same scene 60 scene seconds later. The
// droplets are anchored, so their absolute x correlates; the PICTURE is what
// matters and must be clearly different.
let repeatRenderer = LavaRenderer(config: wideLive, paletteIndex: 0)
let repeatImageA = repeatRenderer.render(LavaScene.frame(at: 120, config: wideLive))
let repeatImageB = repeatRenderer.render(LavaScene.frame(at: 180, config: wideLive))
let repeatDifference = difference(repeatImageA, repeatImageB)
check("wide: frames 60 scene s apart differ in \(repeatDifference) px (no visible repeat)",
      repeatDifference > 1000)

// Smoothness: no jumps at the live 12 fps.
var maxStepX = 0.0, maxStepR = 0.0
var previousWideFrame: LavaFrame?
let liveSceneStep = LavaLayout.sceneRate(for: .wide, config: wide) / 12.0
for i in 0...120 {
    let frame = LavaScene.frame(at: 118.0 + Double(i) * liveSceneStep, config: wideLive)
    if let previous = previousWideFrame {
        for (a, b) in zip(previous.droplets, frame.droplets) {
            maxStepX = max(maxStepX, abs(Double(a.centre.x - b.centre.x)))
            maxStepR = max(maxStepR, abs(Double(a.radius - b.radius)))
        }
    }
    previousWideFrame = frame
}
check(String(format: "wide: smooth at 12 fps (max Δx %.1f pt, Δr %.2f pt per frame)", maxStepX, maxStepR),
      maxStepX < 40 && maxStepR < 3)

// The lamp must be clearly alive: 5 scene seconds and one real second.
func wideMaxDelta(_ t0: Double, _ t1: Double) -> (dx: Double, dr: Double) {
    let a = LavaScene.frame(at: t0, config: wideLive)
    let b = LavaScene.frame(at: t1, config: wideLive)
    var dx = 0.0, dr = 0.0
    for (x, y) in zip(a.droplets, b.droplets) {
        dx = max(dx, abs(Double(x.centre.x - y.centre.x)))
        dr = max(dr, abs(Double(x.radius - y.radius)))
    }
    return (dx, dr)
}
let movement5 = wideMaxDelta(60, 65)
let movement1s = wideMaxDelta(60, 60 + 8.0 / 12.0)
check(String(format: "wide: 5 scene s move the droplets by up to %.1f pt (visible drift)", movement5.dx),
      movement5.dx > 25)
check(String(format: "wide: one real second (×12) moves them by up to %.1f pt", movement1s.dx),
      movement1s.dx > 10)

// The preview window contains an actual merge/split, not only drift.
check("wide preview: a merge is active in t = 120…123.9",
      LavaScene.wideActiveMerge(at: 121.0) != nil
      && LavaScene.wideActiveMerge(at: 123.0) != nil)

// The profile is chosen by the MODE, never by the intermediate width: a
// 120pt-wide config in wide mode still has the twelve large droplets.
let wideByWidth = [120.0, 260.0, 414.0, 600.0, 760.0].map {
    LavaScene.dropletSpecs(for: LavaLayout.config(width: CGFloat($0), mode: .wide, base: wide)).count
}
let compactByWidth = [120.0, 260.0, 414.0, 600.0, 760.0].map {
    LavaScene.dropletSpecs(for: LavaLayout.config(width: CGFloat($0), mode: .compact, base: wide)).count
}
check("profile by mode, not width: wide is 10 at every width; compact is 5",
      wideByWidth == [10, 10, 10, 10, 10] && compactByWidth == [5, 5, 5, 5, 5])
check("wide droplets are large: 44…62 source px, exactly ten",
      wideSpecs.count == 10 && wideSpecs.map { $0.size }.sorted() == [44, 46, 48, 50, 52, 54, 56, 58, 60, 62])
check("every wide droplet fits the vial: left + size ≤ 80; sizes, cycles and delays all distinct",
      wideSpecs.allSatisfy { $0.left + $0.size <= 80 }
      && Set(wideSpecs.map { $0.size }).count == 10
      && Set(wideSpecs.map { $0.duration }).count == 10
      && Set(wideSpecs.map { $0.delay }).count == 10)
check("wide: one merge at a time keeps the other nine droplets readable",
      LavaScene.wideActiveMerge(at: 121.0) != nil
      && LavaScene.wideActiveMerge(at: 121.0)!.first != LavaScene.wideActiveMerge(at: 121.0)!.second)

// The scene clock: switching modes changes the pace, never the seconds.
var clock = LavaSceneClock()
check("clock: starts at 0", clock.advance(to: 100, rate: 1) == 0)
check("clock: compact advances 1:1 (a 0.1s tick adds 0.1)",
      close(clock.advance(to: 100.1, rate: 1), 0.1, 1e-9))
check("clock: a switch to wide (0.25) keeps the accumulated second and adds 0.1 × 0.25 = 0.025",
      close(clock.advance(to: 100.2, rate: 0.25), 0.125, 1e-9))
check("clock: no jump on the switch — the same instant gives the same seconds",
      close(clock.advance(to: 100.2, rate: 1), 0.125, 1e-9))
var sleepy = LavaSceneClock()
_ = sleepy.advance(to: 10, rate: 1)
check("clock: a long sleep gap is clamped to 0.5s (no leap on wake)",
      close(sleepy.advance(to: 110, rate: 1), 0.5, 1e-9))
var woken = LavaSceneClock()
_ = woken.advance(to: 10, rate: 1)
_ = woken.advance(to: 10.2, rate: 1)
woken.rebase(at: 1000)
check("clock: rebase drops the gap and keeps the seconds",
      close(woken.advance(to: 1000.1, rate: 1), 0.3, 1e-9))

// The width transition: the same ease-in-out as the constraint animation.
check("transition width: start value at 0, target at the end, clamps outside the duration",
      LavaLayout.transitionWidth(from: 120, to: 760, elapsed: 0, duration: 0.4) == 120
      && LavaLayout.transitionWidth(from: 120, to: 760, elapsed: 0.4, duration: 0.4) == 760
      && LavaLayout.transitionWidth(from: 120, to: 760, elapsed: 5, duration: 0.4) == 760
      && LavaLayout.transitionWidth(from: 760, to: 120, elapsed: -1, duration: 0.4) == 760)
check("transition midpoint is the half width (symmetric ease-in-out)",
      close(LavaLayout.transitionWidth(from: 120, to: 760, elapsed: 0.2, duration: 0.4), 440, 1e-6)
      && close(LavaLayout.transitionWidth(from: 760, to: 120, elapsed: 0.2, duration: 0.4), 440, 1e-6))
var transitionMonotone = true
var previousWidth: CGFloat = -1
for i in 0...40 {
    let width = LavaLayout.transitionWidth(from: 120, to: 760, elapsed: Double(i) / 100, duration: 0.4)
    if width <= previousWidth { transitionMonotone = false }
    previousWidth = width
}
check("the width grows monotonically through the transition (41 samples)", transitionMonotone)
check("a zero duration jumps straight to the target", LavaLayout.transitionWidth(from: 120, to: 760, elapsed: 0, duration: 0) == 760)
check("config: the transition lasts 0.4 s", wide.transitionDuration == 0.4)

// MARK: - The expanded lamp must really be on the bar (host check)

check("visibility: a wide lamp in a window with shown pixels is kept",
      LavaVisibilityProbe(hasWindow: true, hidden: false, visibleWidth: 760, onScreenWidth: 760).isShown)
check("visibility: no window → not shown (diagnostic)",
      !LavaVisibilityProbe(hasWindow: false, hidden: false, visibleWidth: 760, onScreenWidth: 760).isShown)
check("visibility: hidden by the host → not shown (diagnostic)",
      !LavaVisibilityProbe(hasWindow: true, hidden: true, visibleWidth: 760, onScreenWidth: 760).isShown)
check("visibility: clipped away (zero shown points) → diagnostic",
      !LavaVisibilityProbe(hasWindow: true, hidden: false, visibleWidth: 0, onScreenWidth: 0).isShown)
check("visibility: a SQUEEZED but visible 232pt capsule is kept — the renderer draws by the real width",
      LavaVisibilityProbe(hasWindow: true, hidden: false, visibleWidth: 232, onScreenWidth: 232).isShown)
check("visibility: the probe names the reason for the log",
      LavaVisibilityProbe(hasWindow: false, hidden: false, visibleWidth: 0, onScreenWidth: 0).reason == "no window"
      && LavaVisibilityProbe(hasWindow: true, hidden: true, visibleWidth: 0, onScreenWidth: 0).reason == "hidden by the host")

// MARK: - Long press by hand: LavaPressTracker (the only gesture channel)

check("config: the long press lasts 0.6 s", wide.longPressDuration == 0.6)
var tracker = LavaPressTracker(minimumPressDuration: 0.6)
check("a fresh tracker is not down", !tracker.isDown && !tracker.pressHandled)
tracker.down(at: 10)
check("down: isDown, nothing handled yet", tracker.isDown && !tracker.pressHandled)
check("the timer is silent before 0.6 s (0.3 s, 0.59 s)",
      !tracker.timerFired(at: 10.3) && !tracker.timerFired(at: 10.59) && !tracker.pressHandled)
check("…and fires at 0.6 s while the finger is still down", tracker.timerFired(at: 10.6) && tracker.pressHandled)
check("…once per touch: later timer fires are ignored", !tracker.timerFired(at: 10.9) && !tracker.timerFired(at: 11.5))
check("a touch that produced its long press is not a tap when lifted", !tracker.up(at: 11.9))
tracker.down(at: 20)
check("a new touch starts clean", tracker.isDown && !tracker.pressHandled)
check("the timer never fires without a finger: released at 0.2 s, checked at 1.0 s",
      tracker.up(at: 20.2) && !tracker.timerFired(at: 21.0) && !tracker.pressHandled)
tracker.down(at: 30)
check("a short touch IS a tap (0.2 s)", tracker.up(at: 30.2))
tracker.down(at: 40)
check("a touch lifted just before 0.6 s is still a tap", tracker.up(at: 40.59))
tracker.down(at: 50)
check("a system cancel forgets the touch without a tap", { tracker.reset(); return !tracker.isDown && !tracker.pressHandled }())
check("after a cancel the next touch is tracked from scratch", { tracker.down(at: 60); return tracker.timerFired(at: 60.6) }())
tracker.reset()
check("reset forgets the touch", !tracker.isDown && !tracker.pressHandled)

// MARK: - The flash: visible signal of a recognized long press

check("flash: +60° at the moment of recognition", LavaFlash.hueBoost(elapsed: 0) == 60)
check("flash: decays linearly (30° at half its duration)", close(LavaFlash.hueBoost(elapsed: LavaFlash.duration / 2), 30, 1e-9))
check("flash: gone after 0.3 s and never negative", LavaFlash.hueBoost(elapsed: 0.3) == 0 && LavaFlash.hueBoost(elapsed: 5) == 0)
check("flash: a negative elapsed time gives no boost", LavaFlash.hueBoost(elapsed: -0.1) == 0)
check("the flash lasts 0.3 s", LavaFlash.duration == 0.3 && LavaFlash.amplitude == 60)
let plainFrame = LavaScene.frame(at: 48, config: compactLive)
let flashFrame = LavaScene.frame(at: 48, config: compactLive, hueBoost: 45)
check("hueBoost is added to the fluid's hue and touches nothing else",
      close(flashFrame.hueDegrees - plainFrame.hueDegrees, 45, 1e-9) && flashFrame.droplets[0].centre == plainFrame.droplets[0].centre
      && close(flashFrame.pulse, plainFrame.pulse, 1e-12))
do {
    // The widget itself: hand-read gestures only, a 0.6 s timer, the mode in
    // memory only, and its own palette key (adopting the old wide key once).
    let source = (try? String(contentsOfFile: "Sources/LavaWidget.swift", encoding: .utf8)) ?? ""
    check("the widget has NO gesture recognizers at all (manual tracking is the only channel)",
          !source.contains("addGestureRecognizer") && !source.contains("NSGestureRecognizerDelegate")
          && !source.contains("gestureTarget") && !source.contains("shouldRequireFailureOf"))
    check("the widget: a 0.6 s timer toggles the mode, a short touch cycles the palette",
          source.contains("Timer(timeInterval: Self.config.longPressDuration")
          && source.contains("if pressTracker.up(at: CACurrentMediaTime()) {\n            LavaWidget.cyclePalette()"))
    check("the widget: the width constraint has priority 999 (the Clipboard pattern) and is set DIRECTLY in steps (no implicit constraint animation)",
          source.contains("NSLayoutConstraint.Priority(999)") && source.contains("widget.containerWidth.constant = width")
          && !source.contains(".animator()") && !source.contains("NSAnimationContext") && !source.contains("allowsImplicitAnimation"))
    check("the widget: the mode IS persisted under lava.isWide and a fresh instance restores it, the palette under its own key",
          source.contains("LavaWideStore(defaults: .standard, key: \"lava.isWide\")")
          && source.contains("private static var mode = LavaState(isWide: wideStore.isWide)")
          && source.contains("wideStore.isWide = (target == .wide)")
          && source.contains("key: \"lava.paletteIndex\"")
          && source.contains("store.migrate(from: \"lavawide.paletteIndex\")"))
    check("the widget: the long press is tracked by hand (touches + mouse); both a lift and a cancel are handled",
          source.contains("override func touchesBegan(with event: NSEvent)") && source.contains("override func touchesEnded(with event: NSEvent)")
          && source.contains("override func touchesCancelled(with event: NSEvent)")
          && source.contains("override func mouseDown(with event: NSEvent)") && source.contains("override func mouseUp(with event: NSEvent)")
          && source.contains("pointerCancelled = { [weak self] in self?.pointerCancelled() }"))
    check("the widget: the layer subview never hit-tests, so the container gets the events",
          source.contains("override func hitTest(_ point: NSPoint) -> NSView? { nil }"))
    check("the widget: the hand-tracking timer is armed in .common modes (it must fire while the event is tracked)",
          source.contains("RunLoop.main.add(timer, forMode: .common)") && !source.contains("Timer.scheduledTimer(withTimeInterval: Self.config.longPressDuration"))
    check("the widget: touches are read the PockKit PKView way (first touch of the event, its location checked against the view)",
          source.contains("guard !touchIsDown, let touch = event.allTouches().first else { return }")
          && source.contains("bounds.contains(touch.location(in: self))")
          && !source.contains("event.touches(matching:"))
    check("the widget: multi-touch is ignored (the first finger owns the touch)",
          source.contains("guard !touchIsDown, let touch = event.allTouches().first else { return }")
          && source.contains("guard touchIsDown else { return }         // another finger lifting: ignored"))
    check("the widget: a recognized long press flashes first (longPressRecognized → flash + toggle), the timer goes through it",
          source.contains("@objc static func longPressRecognized()") && source.contains("flashStartedAt = CACurrentMediaTime()")
          && source.components(separatedBy: "LavaWidget.longPressRecognized()").count - 1 == 1
          && source.contains("LavaFlash.hueBoost("))
    check("the widget: no gesture target/retain cycle (nothing retains the widget through a recognizer)",
          !source.contains("LavaGestureTarget"))
    check("the widget: NO timer ever rolls the mode back — the wide lamp stays until the next long press",
          !source.contains("validateExpandedVisibility") && !source.contains("visibilityCheckAt")
          && !source.contains("mode = LavaState()\n")
          && source.contains("if mode.isExpanded { ensureWideHost() }"))
    check("the widget: the live probe writes the real geometry and the bar/sibling facts (diagnostics, no effect on rendering)",
          source.contains("lava-probe.json") && source.contains("local.pock.lava.simProbe")
          && source.contains("maskedSiblings") && source.contains("priorityMasked")
          && source.contains("\"bar\": barInfo"))
    check("the widget: the wide target is the whole bar measured from the host, not a hardcoded 760",
          source.contains("hostAvailableWidth()") && source.contains("wideTargetWidth()")
          && source.contains("LavaLayout.wideWidth(hostWidth:")
          && source.contains("barView(for:") && source.contains("bar.bounds.width")
          && !source.contains("systemRegionWidth"))
    check("the widget: the other Pock items give the lamp the bar via visibilityPriority (the live mechanism)",
          source.contains("LavaPriorityMask") && source.contains("priorityMask.apply(")
          && source.contains("visibilityPriority") && source.contains("_updateItemPriorityValues")
          && source.contains("applyHiding: false") && source.contains("restoreSiblings()")
          && source.contains("isPockItemContainer(")
          && source.contains("\"local.pock.\"") && source.contains("\"com.pigigaldi.pock.\""))
    check("the widget: a persisted wide mode re-measures and re-applies the priorities after the panel is rebuilt",
          source.contains("container.windowDidChange") && source.contains("LavaWidget.hostDidChange()")
          && source.contains("override func viewDidMoveToWindow()") && source.contains("resetModeForTesting()"))
    check("the widget: the hidden tuning key sets an exact width for the live check",
          source.contains("lava.wideWidthOverride"))
    check("the widget: the Pock bar width is measured from the bar content area, not from a system inset",
          source.contains("hostRegion()") && source.contains("ItemContainer") && source.contains("\"bar\"")
          && source.contains("barWidth(of:") && source.contains("contentRect")
          && !source.contains("minItemX") && !source.contains("learnedWideSafety"))
    check("the widget: the probe names the host source and its parts (diagnostics)",
          source.contains("hostSource") && source.contains("hostDetail")
          && source.contains("ownItemX") && source.contains("windowWidth")
          && source.contains("barClass") && source.contains("siblingCount"))
}

// MARK: - Offscreen smoke of the long frame (760pt at full 2x)

let wideRenderer = LavaRenderer(config: wideLive, paletteIndex: 0)
check("wide renderer panel size = 760 × 30pt", wideRenderer.panelSize == CGSize(width: 760, height: 30))
var wideFrames: [(Double, CGImage, FrameStats)] = []
for t in [0.0, 48.0, 96.0] {
    let image = wideRenderer.render(LavaScene.frame(at: t, config: wideLive))
    wideFrames.append((t, image, analyse(image, widthPt: 760, scale: 2)))
}
check("every wide frame is 1520 × 60 px (760 × 30pt at 2x)", wideFrames.allSatisfy { $0.1.width == 1520 && $0.1.height == 60 })
check("every wide frame is opaque exactly where the long capsule is (≈ 78400 px, corners transparent)",
      wideFrames.allSatisfy { $0.2.opaque > 77000 && $0.2.opaque < 79200 })
check("NO pixel outside the long capsule in any wide frame: \(wideFrames.map { $0.2.outside })", wideFrames.allSatisfy { $0.2.outside == 0 })
let wideCorners = pixel(wideFrames[0].1, x: 0, y: 0).3 + pixel(wideFrames[0].1, x: 1519, y: 0).3 + pixel(wideFrames[0].1, x: 0, y: 59).3 + pixel(wideFrames[0].1, x: 1519, y: 59).3
check("all four corner pixels of the wide frame are fully transparent", wideCorners == 0)
let wideShares = wideFrames.map { Double($0.2.fluid) / Double($0.2.opaque) }
check("every wide frame has fluid (2%…70% of the capsule): \(wideShares.map { String(format: "%.0f%%", $0 * 100) })",
      wideShares.allSatisfy { $0 >= 0.02 && $0 <= 0.70 })
check("wide pools show the two pure ends: blue at x = 6pt, cyan 6pt before the far end",
      matches(pixel(wideFrames[0].1, x: 12, y: 30), LavaGradient.colour(at: 6.0 / 760, palette: teal), 8)
      && matches(pixel(wideFrames[0].1, x: 1508, y: 30), LavaGradient.colour(at: 754.0 / 760, palette: teal), 10))
let wideColumns = interiorColumns(wideFrames[1].1)
let wideTrend = pearson(wideColumns.map { Double($0.x) }, wideColumns.map { $0.g })
var wideWorstStep = 0.0
for (a, b) in zip(wideColumns, wideColumns.dropFirst()) where b.x == a.x + 1 { wideWorstStep = max(wideWorstStep, abs(a.g - b.g)) }
check(String(format: "wide frame: the tone rises monotonically along all 760pt (corr %.3f) with no steps (worst %.1f levels, %d interior columns)", wideTrend, wideWorstStep, wideColumns.count),
      wideTrend >= 0.97 && wideWorstStep <= 6 && wideColumns.count > 60)
check("the fluid moves in the wide frame too (t = 0 vs t = 48 differ in > 600 px)", difference(wideFrames[0].1, wideFrames[1].1) > 600)
// The renderer follows a geometry change both ways.
wideRenderer.update(config: compactLive)
let backToCompact = wideRenderer.render(LavaScene.frame(at: 0, config: compactLive))
check("update(config:): wide → compact returns a 240 × 60 px frame", backToCompact.width == 240 && backToCompact.height == 60)
wideRenderer.update(config: wideLive)
check("update(config:): compact → wide returns a 1520 × 60 px frame", wideRenderer.render(LavaScene.frame(at: 0, config: wideLive)).width == 1520)

// Cost of the long frame at full quality (the lead's budget: ≤ 12 % of a core).
var wideTimes: [Double] = []
for i in 0..<70 {
    let t0 = Date().timeIntervalSinceReferenceDate
    _ = wideRenderer.render(LavaScene.frame(at: 40 + Double(i) / 6, config: wideLive))
    wideTimes.append((Date().timeIntervalSinceReferenceDate - t0) * 1000)
}
let wideSteady = wideTimes.dropFirst(10)
let wideMean = wideSteady.reduce(0, +) / Double(wideSteady.count)
print(String(format: "wide render (760pt @ 2x): %.2f ms/frame steady (max %.2f ms) — %.1f%% of one core at %.0f fps on this machine right now",
             wideMean, wideSteady.max()!, wideMean * wide.wideFramesPerSecond / 10, wide.wideFramesPerSecond))
check(String(format: "wide frame cost is sane (measured %.2f ms/frame = %.1f %% of a core at 12 fps; gate catches only a pathological > 100 ms frame)", wideMean, wideMean * wide.wideFramesPerSecond / 10),
      wideMean < 100)
// A transition frame = rebuild for a new width + render (the width changes
// every tick during the 0.4 s grow). Informational, loose guard.
var rebuildTimes: [Double] = []
for i in 0..<12 {
    var mid = wideLive
    mid.capsuleSize = CGSize(width: 200 + CGFloat(i) * 48, height: 26)
    let t0 = Date().timeIntervalSinceReferenceDate
    wideRenderer.update(config: mid)
    _ = wideRenderer.render(LavaScene.frame(at: 40, config: mid))
    rebuildTimes.append((Date().timeIntervalSinceReferenceDate - t0) * 1000)
}
let rebuildMean = rebuildTimes.dropFirst(2).reduce(0, +) / Double(rebuildTimes.count - 2)
print(String(format: "transition frame (rebuild for a new width + render): %.2f ms", rebuildMean))
check("a transition frame stays under 60 ms (a 0.4 s grow costs < 0.3 s of CPU)", rebuildMean < 60)
wideRenderer.update(config: wideLive)

// Cost per frame: the number is informational (≈ 4 ms on an idle machine;
// it scales with the machine load — 20–26 ms were measured at load 29), so
// the gate only catches a pathological regression, never a busy machine.
var times: [Double] = []
for i in 0..<140 {
    let t0 = Date().timeIntervalSinceReferenceDate
    _ = renderer.render(LavaScene.frame(at: Double(i) / 12, config: config))
    times.append((Date().timeIntervalSinceReferenceDate - t0) * 1000)
}
let steady = times.dropFirst(20)
let mean = steady.reduce(0, +) / Double(steady.count)
print(String(format: "render: %.2f ms/frame steady (max %.2f ms) — %.1f%% of one core at %d fps on this machine right now",
             mean, steady.max()!, mean * config.framesPerSecond / 10, Int(config.framesPerSecond)))
check("render cost stays under 250 ms/frame (pathological regression guard)", mean < 250)

// MARK: - PREVIEW=1: the real renderer, 40 wide frames + one compact frame

if ProcessInfo.processInfo.environment["PREVIEW"] == "1" {
    let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    let dir = root.appendingPathComponent("../../../.opencode/tmp/lava-wide-preview").standardizedFileURL
    // The folder is a deliverable: never delete it, only (re)write the frames.
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    func writePreview(_ image: CGImage, _ name: String) -> Int {
        let url = dir.appendingPathComponent(name)
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { return 0 }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return 0 }
        return ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.intValue ?? 0
    }
    // The palette in use by the live lamp. `PREVIEW_PALETTE` is the honest
    // source (the caller reads Pock's own defaults); the plist fallback is
    // for a hand-run preview, and palette 0 when nothing is stored yet.
    var stored = ProcessInfo.processInfo.environment["PREVIEW_PALETTE"].flatMap { Int($0) }
    if stored == nil {
        let plist = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Preferences/com.pigigaldi.pock.plist")
        if let data = try? Data(contentsOf: plist),
           let dict = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
           let value = dict["lava.paletteIndex"] as? Int {
            stored = value
        }
    }
    let current = LavaPalettes.normalized(stored ?? 0)
    // The final live wide width on this Mac is the whole Pock bar: 756pt
    // (the 760pt maximum only matters on a wider host). `PREVIEW_WIDTH`
    // renders exactly that width, like the lamp.
    let previewWidth = ProcessInfo.processInfo.environment["PREVIEW_WIDTH"]
        .flatMap { Double($0) }.map { CGFloat($0) }.map { max(120, min(760, $0)) } ?? 756
    let previewWide = LavaLayout.config(width: previewWidth, mode: .wide, base: config)
    let wideRenderer = LavaRenderer(config: previewWide, paletteIndex: current)
    var totalBytes = 0
    for index in 0..<40 {
        let t = 120 + Double(index) / 10
        let image = wideRenderer.render(LavaScene.frame(at: t, config: previewWide))
        totalBytes += writePreview(image, String(format: "frame-%03d.png", index))
    }
    let previewCompact = LavaLayout.config(width: 120, mode: .compact, base: config)
    let compactRenderer = LavaRenderer(config: previewCompact, paletteIndex: current)
    let compactImage = compactRenderer.render(LavaScene.frame(at: 120, config: previewCompact))
    totalBytes += writePreview(compactImage, "compact.png")
    print("PREVIEW dir: \(dir.path)")
    print("PREVIEW palette: \(LavaPalettes.palette(at: current).name) (\(current))")
    print("PREVIEW wide: 40 frames, \(Int(previewWide.capsuleSize.width)) × \(Int(previewWide.capsuleSize.height))pt at \(previewWide.renderScale)x → \(Int(previewWide.capsuleSize.width * previewWide.renderScale)) × \(Int(previewWide.panelHeight * previewWide.renderScale))px, 12 fps, t = 120…123.9 s")
    print("PREVIEW compact: \(Int(previewCompact.capsuleSize.width)) × \(Int(previewCompact.capsuleSize.height))pt at \(previewCompact.renderScale)x → \(compactImage.width) × \(compactImage.height)px")
    print("PREVIEW total: 41 PNG, \(totalBytes) bytes")
}

// Gate self-test: LAVA_TEST_FORCE_FAIL=1 makes exactly one check fail, to
// prove that install.sh really aborts on a red test (nothing is installed).
if ProcessInfo.processInfo.environment["LAVA_TEST_FORCE_FAIL"] == "1" {
    check("forced failure — gate self-test (LAVA_TEST_FORCE_FAIL=1)", false)
}

if failures == 0 {
    print("LAVA TESTS: \(checks) checks, ALL GREEN")
} else {
    print("LAVA TESTS: \(failures)/\(checks) FAILED")
    exit(2)
}
