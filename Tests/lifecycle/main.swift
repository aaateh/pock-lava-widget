//
//  main.swift — lifecycle test of the Lava widget: the REAL widget
//  object (as compiled for the bundle, linked with the real PockKit) is
//  instantiated the way Pock does (PKWidget.init, its view goes onto a
//  "bar" = an off-screen fixed-width row), then driven through everything
//  the user can do to it: a tap (next palette, persisted), a long press
//  (compact ⇌ wide with the 0.4 s width animation), a bar that has less
//  room than the lamp asks for, screen sleep through the same distributed
//  notifications the live test uses, and REAL mouse events dispatched
//  through the window (mouseDown/mouseUp → the view's own hand tracking;
//  there is not a single gesture recognizer).
//  No Pock, no Touch Bar.
//
//  Linked with objs/LavaWidget.o + the real PockKit / TinyConstraints
//  frameworks (install.sh, step 4b).  Usage: lavacycletest
//

import AppKit
import PockKit

var failures = 0
var checks = 0
func check(_ label: String, _ cond: Bool) {
    checks += 1
    print("\(cond ? "PASS" : "FAIL"): \(label)")
    if !cond { failures += 1 }
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)          // no Dock icon, nothing on screen
let defaults = UserDefaults.standard          // this test process' own domain — wiped at the end
let paletteKey = "lava.paletteIndex"
let wideKey = "lava.isWide"

/// The test writes its palette key into this process' own defaults domain:
/// wipe that domain on every exit (cfprefsd may keep an empty plist —
/// remove the file too).
func cleanup() {
    let domain = Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName
    defaults.synchronize()
    defaults.removePersistentDomain(forName: domain)
    defaults.synchronize()
    try? FileManager.default.removeItem(atPath: NSHomeDirectory() + "/Library/Preferences/\(domain).plist")
}

func spin(_ seconds: TimeInterval) {
    RunLoop.main.run(until: Date().addingTimeInterval(seconds))
}
func post(_ name: String) {
    DistributedNotificationCenter.default().postNotificationName(Notification.Name(name), object: nil, userInfo: nil, deliverImmediately: true)
}

/// A "bar": a frame-based row of a FIXED width inside an off-screen
/// window — like the Touch Bar's function row, the row never grows to fit
/// its content (a plain contentView would). Never ordered front.
final class Bar {
    let window = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: 1200, height: 60), styleMask: [.borderless], backing: .buffered, defer: false)
    let row: NSView
    init(width: CGFloat) {
        row = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 60))   // translatesAutoresizingMaskIntoConstraints = true
        window.contentView!.addSubview(row)
        // AppKit only dispatches events into a window that is on screen.
        // This one sits at (-5000, -5000) and never becomes key: orderBack
        // puts it "on screen" invisibly, so window.sendEvent (section 9)
        // reaches the views and their hand-read mouse events like in Pock.
        window.orderBack(nil)
    }
    /// Puts a widget view on the row at the leading edge (or right after
    /// `after`); `mustFit` adds the bar's "never wider than the row" rule.
    func place(_ view: NSView, after trailing: NSLayoutXAxisAnchor? = nil, mustFit: Bool = false) {
        row.addSubview(view)
        var constraints = [
            (trailing ?? row.leadingAnchor).constraint(equalTo: view.leadingAnchor),
            view.topAnchor.constraint(equalTo: row.topAnchor),
        ]
        if mustFit { constraints.append(view.trailingAnchor.constraint(lessThanOrEqualTo: row.trailingAnchor)) }
        NSLayoutConstraint.activate(constraints)
        row.layoutSubtreeIfNeeded()
    }
}

func frameLayer(_ widget: PKWidget) -> CALayer? { widget.view.subviews.first?.layer }
func isHidden(_ widget: PKWidget) -> Bool { widget.view.isHidden }
/// The frame on the layer (the renderer always puts a CGImage there).
func image(_ widget: PKWidget) -> CGImage? { frameLayer(widget)?.contents as! CGImage? }
func hasFrame(_ widget: PKWidget) -> Bool { image(widget) != nil }
func frameSize(_ widget: PKWidget) -> CGSize? { image(widget).map { CGSize(width: $0.width, height: $0.height) } }
func width(_ widget: PKWidget) -> CGFloat { widget.view.bounds.width }
/// "Animating" = the frame on the layer changes within 0.3 s.
func isAnimating(_ widget: PKWidget) -> Bool {
    guard let before = image(widget) else { return false }
    spin(0.3)
    return image(widget) !== before
}
func rgb(_ widget: PKWidget, x: Int, y: Int) -> (Int, Int, Int) {
    guard let image = image(widget) else { return (-1, -1, -1) }
    let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    let p = context.data!.bindMemory(to: UInt8.self, capacity: image.width * image.height * 4)
    let i = (y * image.width + x) * 4
    return (Int(p[i]), Int(p[i + 1]), Int(p[i + 2]))
}
/// Calls a static @objc method of the widget class (the gesture actions).
func call(_ name: String) {
    let selector = NSSelectorFromString(name)
    if classObject.responds(to: selector) { _ = classObject.perform(selector) } else { check("widget class responds to \(name)", false) }
}
/// Calls a static @objc test hook returning NSNumber. The test binary links
/// the widget object but does not import its module, so it goes through the
/// class object and selectors.
func lavaNumber(_ name: String, _ a: Any? = nil, _ b: Any? = nil) -> Int {
    let selector = NSSelectorFromString(name)
    guard classObject.responds(to: selector) else {
        check("widget class responds to \(name)", false)
        return -1
    }
    let result = classObject.perform(selector, with: a, with: b)
    return (result?.takeUnretainedValue() as? NSNumber)?.intValue ?? -1
}
func isExpanded() -> Bool { (classObject.value(forKey: "isExpanded") as? Bool) ?? false }
func state(_ widget: PKWidget) -> String {
    "hidden=\(isHidden(widget)) width=\(String(format: "%.1f", width(widget))) frame=\(frameSize(widget).map { "\(Int($0.width))x\(Int($0.height))" } ?? "nil") animating=\(isAnimating(widget))"
}
/// #FF9500 — the pool end of the red palette, before the slow hue cycle moves it.
func isRedPool(_ c: (Int, Int, Int)) -> Bool { abs(c.0 - 255) <= 8 && abs(c.1 - 149) <= 8 && abs(c.2 - 0) <= 8 }
/// The red palette family under any small hue-rotate: red channel high,
/// blue low (orange at the pool end, pink at the far end).
func isRedFamily(_ c: (Int, Int, Int)) -> Bool { c.0 >= 225 && c.2 <= 110 && c.1 >= 40 }

guard let widgetClass = NSClassFromString("Lava.LavaWidget") as? PKWidget.Type else {
    print("FAIL: Lava.LavaWidget class not found in this binary")
    cleanup()
    exit(2)
}
let classObject: AnyObject = (widgetClass as AnyClass) as AnyObject   // the class object: KVC + perform on it
check("the widget class exposes its actions to the ObjC runtime (cyclePalette, toggleWideMode, isExpanded)",
      classObject.responds(to: NSSelectorFromString("cyclePalette"))
      && classObject.responds(to: NSSelectorFromString("toggleWideMode"))
      && classObject.value(forKey: "isExpanded") != nil)

print("--- 1. fresh instance: compact, a frame is ready ---")
defaults.removeObject(forKey: paletteKey)
defaults.removeObject(forKey: wideKey)
var widget: PKWidget? = widgetClass.init()
guard let w = widget else { cleanup(); exit(2) }
spin(0.4)
print("fresh: \(state(w))")
check("customization label", (w as! NSObject).value(forKey: "customizationLabel") as? String == "Лава-лампа")
check("a fresh instance with no stored wide starts compact (constraint 120pt) with a 240 × 60 px frame on its layer",
      width(w) <= 1 && frameSize(w) == CGSize(width: 240, height: 60))
check("the freshly initialised mode is compact and not persisted yet", !isExpanded() && !defaults.bool(forKey: wideKey))

print("--- 2. on the bar: shown and animating at the compact size ---")
var bar = Bar(width: 1004)
bar.place(w.view)
spin(0.5)
print("on the bar: \(state(w))")
check("on the bar: visible, 120pt wide, animating", !isHidden(w) && abs(width(w) - 120) < 0.6 && isAnimating(w))
check("the frame matches the view: 120 × 30pt at 2x = 240 × 60 px", frameSize(w) == CGSize(width: 240, height: 60))
check("layer scale 2x", frameLayer(w)?.contentsScale == 2)

print("--- 3. tap = next palette, remembered ---")
let tealPool = rgb(w, x: 12, y: 30)
call("cyclePalette")
spin(0.15)
let redPool = rgb(w, x: 12, y: 30)
print("pool pixel before \(tealPool) → after \(redPool); stored index \(defaults.integer(forKey: paletteKey))")
check("a tap switches the fluid to the next palette: pool end #FF9500 (255,149,0) instead of #0066ff",
      isRedPool(redPool) && tealPool.2 > 245 && tealPool.0 < 20)
check("the choice is persisted under lava.paletteIndex (index 1)", defaults.integer(forKey: paletteKey) == 1)
check("the animation keeps running after a tap", isAnimating(w))

print("--- 4. long press = wide: the width animates 120 → 760pt over 0.4 s ---")
call("toggleWideMode")
spin(0.2)
let midWidth = width(w)
print("0.2 s into the transition: width \(String(format: "%.1f", midWidth))")
check("mid-transition the view is between the two widths (animated, not a jump)", midWidth > 121 && midWidth < 759)
spin(0.8)
print("wide: \(state(w))")
check("wide: 760pt wide", abs(width(w) - 760) < 0.6)
check("wide: the frame is 1520 × 60 px (760 × 30pt at 2x) and the layer scale is 2", frameSize(w) == CGSize(width: 1520, height: 60) && frameLayer(w)?.contentsScale == 2)
check("wide: the mode is reported as expanded", isExpanded())
check("wide: the mode is persisted under lava.isWide", defaults.bool(forKey: wideKey))
check("wide: still animating", isAnimating(w))
check("wide: the frame carries the red palette from the pool end to the far end, 760pt apart", isRedFamily(rgb(w, x: 12, y: 30)) && isRedFamily(rgb(w, x: 1508, y: 30)))

print("--- 5. long press again = back to compact ---")
call("toggleWideMode")
spin(1.0)
print("compact again: \(state(w))")
check("back to compact: 120pt wide, 240 × 60 px frame at 2x", abs(width(w) - 120) < 0.6 && frameSize(w) == CGSize(width: 240, height: 60) && frameLayer(w)?.contentsScale == 2)
check("back to compact: the mode is not expanded and lava.isWide is false", !isExpanded() && !defaults.bool(forKey: wideKey))
check("back to compact: still animating", isAnimating(w))

print("--- 6. sleep and wake while wide ---")
call("toggleWideMode")
spin(1.0)
post("local.pock.lava.simSleep")
spin(0.25)
print("asleep while wide: hidden=\(isHidden(w)) frame=\(hasFrame(w))")
check("simSleep while wide: hidden with NO frame on the layer", isHidden(w) && !hasFrame(w))
spin(0.6)
check("…stays hidden and empty", isHidden(w) && !hasFrame(w))
post("local.pock.lava.simWake")
spin(0.6)
print("awake again: \(state(w))")
check("simWake: shown again at the same width (760pt), animating", !isHidden(w) && abs(width(w) - 760) < 0.6 && isAnimating(w))
let poolAfterWake = rgb(w, x: 9, y: 22)
print("pool after wake \(poolAfterWake), stored palette \(defaults.integer(forKey: paletteKey))")
// The stored index is the exact fact; the pixel check only proves the fluid
// is still warm (the slow hue cycle legitimately moves the pool colour).
let warmAfterWake = poolAfterWake.0 >= 180 && poolAfterWake.1 >= 40 && poolAfterWake.2 <= 120
check("…and the palette survived the sleep (stored index 1, still a red-family pool)",
      defaults.integer(forKey: paletteKey) == 1 && warmAfterWake)

print("--- 7. a bar with less room: the lamp is squeezed and the frame follows ---")
w.view.removeFromSuperview()
spin(0.1)
bar = Bar(width: 414)
bar.place(w.view, mustFit: true)
spin(0.8)
let squeezed = width(w)
let squeezedFrame = frameSize(w)
print("squeezed: width \(String(format: "%.1f", squeezed)) frame \(squeezedFrame.map { "\(Int($0.width))x\(Int($0.height))" } ?? "nil")")
check("in a 414pt bar the wide lamp is squeezed (width < 760) and not hidden",
      squeezed > 1 && squeezed < 760 && !isHidden(w))
check("…and the frame matches the width it really got (× 2 at 2x)",
      squeezedFrame.map { abs($0.width - (squeezed * 2).rounded()) <= 2 && $0.height == 60 } ?? false)
check("…still animating", isAnimating(w))

print("--- 8. back in a wide bar, then asleep + off the bar + wake ---")
w.view.removeFromSuperview()
spin(0.1)
bar = Bar(width: 1004)
bar.place(w.view)
spin(0.8)
check("back in a roomy bar: the lamp takes its full 760pt again", abs(width(w) - 760) < 0.6 && frameSize(w) == CGSize(width: 1520, height: 60))
post("local.pock.lava.simSleep")
spin(0.2)
w.view.removeFromSuperview()
spin(0.1)
post("local.pock.lava.simWake")
spin(0.6)
check("wake while the view is on no bar: a fresh frame is prepared in advance (nothing is shown off the bar)", !isHidden(w) && hasFrame(w))
bar.place(w.view)
spin(0.8)
check("back on the bar while still wide: 760pt, 1520 × 60 px, animating", abs(width(w) - 760) < 0.6 && frameSize(w) == CGSize(width: 1520, height: 60) && isAnimating(w))

print("--- 8b. sticky wide: no timer ever collapses it ---")
spin(2.0)
check("wide survives 2 s of ticks (no auto-rollback at 0.6 s or later)",
      isExpanded() && abs(width(w) - 760) < 0.6 && frameSize(w) == CGSize(width: 1520, height: 60)
      && defaults.bool(forKey: wideKey))

print("--- 8c. a 756pt Pock bar: the whole bar, not 540pt ---")
w.view.removeFromSuperview()
spin(0.1)
bar = Bar(width: 756)
bar.place(w.view)
spin(0.8)
print("756 bar: \(state(w))")
check("in a 756pt bar the wide lamp takes the whole 756pt", abs(width(w) - 756) < 0.6)
check("…and the frame matches 756pt at 2x = 1512 × 60 px",
      frameSize(w) == CGSize(width: 1512, height: 60) && frameLayer(w)?.contentsScale == 2)
check("…the mode stays wide across the host-width change", isExpanded() && defaults.bool(forKey: wideKey))
w.view.removeFromSuperview()
spin(0.1)
bar = Bar(width: 1004)
bar.place(w.view)
spin(0.8)
check("back in a 1004pt bar the lamp returns to the 760pt cap", abs(width(w) - 760) < 0.6)

print("--- 8d. sibling mask on a mock Pock bar: hide/restore exactly ---")
// A mock hierarchy with the same shape as the live bar: item containers as
// siblings, only the Pock identifiers are ours to hide; a system item and a
// plain view must never be touched.
final class MockItemContainerView: NSView {
    @objc var touchBarItem: NSTouchBarItem?
}
final class MockPlainView: NSView {}
let mockBar = NSView(frame: NSRect(x: 0, y: 0, width: 756, height: 30))
let ourItem = MockItemContainerView()
ourItem.touchBarItem = NSCustomTouchBarItem(identifier: NSTouchBarItem.Identifier("local.pock.lava"))
let practiceItem = MockItemContainerView()
practiceItem.touchBarItem = NSCustomTouchBarItem(identifier: NSTouchBarItem.Identifier("local.pock.practice"))
let statsItem = MockItemContainerView()
statsItem.touchBarItem = NSCustomTouchBarItem(identifier: NSTouchBarItem.Identifier("local.pock.stats"))
let systemItem = MockItemContainerView()
systemItem.touchBarItem = NSCustomTouchBarItem(identifier: NSTouchBarItem.Identifier("com.apple.controlstrip"))
let plainView = MockPlainView()
for v in [ourItem, practiceItem, statsItem, systemItem, plainView] { mockBar.addSubview(v) }
statsItem.isHidden = true                           // hidden before wide
_ = lavaNumber("restoreSiblingsNumberForTesting")    // start clean
check("mask: only Pock item containers are recognised",
      lavaNumber("isPockItemContainerForTesting:", practiceItem) != 0
      && lavaNumber("isPockItemContainerForTesting:", statsItem) != 0
      && lavaNumber("isPockItemContainerForTesting:", systemItem) == 0
      && lavaNumber("isPockItemContainerForTesting:", plainView) == 0)
check("mask: the Pock siblings are hidden, our own item/system/plain are not",
      lavaNumber("maskSiblingsForTestingInBar:keeping:", mockBar, ourItem) == 1
      && practiceItem.isHidden && statsItem.isHidden && !ourItem.isHidden && !systemItem.isHidden && !plainView.isHidden)
check("mask: the count includes the newly hidden and the already-hidden sibling",
      lavaNumber("maskedSiblingCountNumberForTesting") == 2)
let batteryItem = MockItemContainerView()
batteryItem.touchBarItem = NSCustomTouchBarItem(identifier: NSTouchBarItem.Identifier("local.pock.batterydate"))
batteryItem.isHidden = true                         // the host already detached it because of wide
mockBar.addSubview(batteryItem)
_ = lavaNumber("maskSiblingsAdoptingInBar:keeping:", mockBar, ourItem)
check("mask: a sibling appearing while wide is adopted too",
      lavaNumber("maskedSiblingCountNumberForTesting") == 3)
check("mask: restore shows practice and the adopted battery, keeps stats hidden, leaves system/plain alone",
      lavaNumber("restoreSiblingsNumberForTesting") == 2
      && !practiceItem.isHidden && !batteryItem.isHidden && statsItem.isHidden
      && !ourItem.isHidden && !systemItem.isHidden && !plainView.isHidden
      && lavaNumber("maskedSiblingCountNumberForTesting") == 0)

print("--- 9. REAL event dispatch: synthetic mouseDown/mouseUp through window.sendEvent ---")
// The widget view sits in `bar`; events are dispatched the way a window does
// it: hit-test → the container (the layer subview declines hit-testing) →
// the widget's own touchesBegan/mouseDown tracking. There are NO gesture
// recognizers anywhere — the manual channel is the only one.
func mouse(_ type: NSEvent.EventType, on view: NSView) {
    let point = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
    let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                   timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: bar.window.windowNumber,
                                   context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!
    bar.window.sendEvent(event)
}
if isExpanded() { call("toggleWideMode") }          // the previous sections leave the lamp wide
spin(1.0)
w.view.removeFromSuperview()
spin(0.1)
bar = Bar(width: 1004)
bar.place(w.view)
spin(0.6)
let paletteBefore = defaults.integer(forKey: paletteKey)
print("before the gestures: \(state(w)) palette \(paletteBefore)")
check("before the gestures: compact and visible", !isExpanded() && !isHidden(w) && abs(width(w) - 120) < 0.6)
check("no gesture recognizers are installed at all", w.view.gestureRecognizers.isEmpty)

// A. A quick click is a tap: next palette, no mode change.
mouse(.leftMouseDown, on: w.view)
spin(0.1)
mouse(.leftMouseUp, on: w.view)
spin(0.3)
print("after the quick click: palette \(defaults.integer(forKey: paletteKey)), expanded \(isExpanded())")
check("quick click (down, 0.1 s, up): the palette switched", defaults.integer(forKey: paletteKey) == (paletteBefore + 1) % 7)
check("…and the mode did not change", !isExpanded())

// B. A long press: exactly one toggle, a visible flash, and the lift is not a tap.
let colourBeforePress = rgb(w, x: 12, y: 30)
let indexBeforePress = defaults.integer(forKey: paletteKey)
mouse(.leftMouseDown, on: w.view)
spin(0.3)
check("0.3 s into the press: nothing yet (below 0.6 s)", !isExpanded())
spin(0.37)                                            // ~0.67 s: the timer fired
let colourDuringFlash = rgb(w, x: 12, y: 30)
print("0.67 s into the press: expanded \(isExpanded()), pool before \(colourBeforePress) during \(colourDuringFlash)")
check("0.67 s into the press: recognized — the mode is wide", isExpanded())
check("…and the fluid FLASHES (hue +60°: the pool colour differs from before the press)",
      abs(colourDuringFlash.0 - colourBeforePress.0) + abs(colourDuringFlash.1 - colourBeforePress.1) + abs(colourDuringFlash.2 - colourBeforePress.2) > 20)
mouse(.leftMouseUp, on: w.view)
spin(0.9)
print("after the long press: \(state(w))")
check("after a long press: still wide — one touch = one toggle (the timer did not double)",
      isExpanded() && abs(width(w) - 760) < 0.6 && frameSize(w) == CGSize(width: 1520, height: 60))
check("…the finger lifting is not a tap (palette unchanged)", defaults.integer(forKey: paletteKey) == indexBeforePress)

// C. A tap AFTER the expansion still works: next palette, still wide.
let indexAfterExpand = defaults.integer(forKey: paletteKey)
mouse(.leftMouseDown, on: w.view)
spin(0.1)
mouse(.leftMouseUp, on: w.view)
spin(0.3)
check("tap after the expansion: the palette switched again",
      defaults.integer(forKey: paletteKey) == (indexAfterExpand + 1) % 7)
check("…and the lamp stayed wide", isExpanded() && abs(width(w) - 760) < 0.6)

// D. A second long press: back to compact, palette unchanged.
let indexBeforeReturn = defaults.integer(forKey: paletteKey)
mouse(.leftMouseDown, on: w.view)
spin(0.75)
mouse(.leftMouseUp, on: w.view)
spin(0.9)
check("a second long press: back to compact, palette unchanged",
      !isExpanded() && abs(width(w) - 120) < 0.6 && defaults.integer(forKey: paletteKey) == indexBeforeReturn)
check("back to compact: the frame is 240 × 60 px at 2x again", frameSize(w) == CGSize(width: 240, height: 60) && frameLayer(w)?.contentsScale == 2)

// E. A tap after the return still works.
let indexAfterReturn = defaults.integer(forKey: paletteKey)
mouse(.leftMouseDown, on: w.view)
spin(0.1)
mouse(.leftMouseUp, on: w.view)
spin(0.3)
check("tap after the return: the palette switched again",
      defaults.integer(forKey: paletteKey) == (indexAfterReturn + 1) % 7 && !isExpanded())

print("--- 10. Pock tears the bar down: the widget object dies while its view is still displayed ---")
call("toggleWideMode")                 // back to compact for this part
spin(1.0)
// Weak reference typed by the protocol itself: an `AnyObject` weak would
// point at the existential box, not at the widget.
weak var orphanWidget: PKWidget?
var orphanView: NSView?
var orphanLayer: CALayer?
// Inside an autorelease pool, as inside one of Pock's event-loop cycles:
// references autoreleased during init die with the pool.
autoreleasepool {
    var second: PKWidget? = widgetClass.init()
    guard let w2 = second else { cleanup(); exit(2) }
    bar.place(w2.view, after: w.view.trailingAnchor)
    spin(0.5)
    orphanView = w2.view
    orphanLayer = frameLayer(w2)
    check("a second instance on the bar: visible with a frame", !isHidden(w2) && hasFrame(w2))
    orphanWidget = second
    second = nil                        // Pock: flushWidgetItems() → item → widget released
}
// The deinit lands one run-loop cycle later.
for _ in 0..<4 where orphanWidget != nil { spin(0.25) }
check("no retain cycle: the widget object is deallocated as soon as Pock releases it (no recognizer retains it)", orphanWidget == nil)
check("deinit with the view still on the bar: the view is hidden and its layer empty",
      orphanView?.isHidden == true && orphanLayer?.contents == nil)

w.view.removeFromSuperview()
spin(0.15)
widget = nil

print("--- 11. a persisted wide mode comes back on a fresh instance ---")
defaults.set(true, forKey: wideKey)
call("resetModeForTesting")
var restoredWidget: PKWidget? = widgetClass.init()
guard let rw = restoredWidget else { cleanup(); exit(2) }
bar = Bar(width: 756)
bar.place(rw.view)
spin(1.0)
print("restored wide: \(state(rw))")
check("a fresh instance with lava.isWide=true starts wide on the bar: the whole 756pt",
      isExpanded() && abs(width(rw) - 756) < 0.6)
check("…and renders the full 756pt wide frame at 2x (1512 × 60 px)",
      frameSize(rw) == CGSize(width: 1512, height: 60) && frameLayer(rw)?.contentsScale == 2)
call("toggleWideMode")
spin(1.0)
check("a long press returns it to compact and clears lava.isWide",
      !isExpanded() && abs(width(rw) - 120) < 0.6 && !defaults.bool(forKey: wideKey))
rw.view.removeFromSuperview()
spin(0.2)
restoredWidget = nil

if failures == 0 {
    cleanup()                           // success path: wipe this test's defaults domain too
    print("LAVA LIFECYCLE TESTS: \(checks) checks, ALL GREEN")
} else {
    print("LAVA LIFECYCLE TESTS: \(failures)/\(checks) FAILED")
    cleanup()
    exit(2)
}
