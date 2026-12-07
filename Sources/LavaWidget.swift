//
//  LavaWidget.swift
//  Lava widget for Pock (Touch Bar) — «Лава-лампа»
//
//  From Uiverse.io by Yaseen549 - https://uiverse.io/Yaseen549/sweet-mayfly-18
//  MIT License, Copyright (c) Yaseen549 (Yaseen)
//
//  ONE lava lamp: compact it is the familiar 120pt capsule; a LONG PRESS
//  (0.6 s) expands THIS SAME lamp to the whole Pock bar (the bar view is
//  756pt on this Mac, capped at 760) and the host takes the other Pock
//  widget items off the bar (the lamp gets the highest visibility priority,
//  the siblings the lowest; NSTouchBarView itself hides/detaches them, and
//  their original priorities are restored); the next long press brings them back
//  exactly as they were. A TAP switches to the next of seven colour palettes
//  (remembered across Pock restarts, key `lava.paletteIndex`). The expanded
//  state is remembered too (`lava.isWide`): a fresh instance created after
//  Pock rebuilds the bar comes back wide instead of silently collapsing.
//  The scene clock runs ×8 when compact and ×32 when wide, keeping its
//  accumulated seconds across a switch (no jump); only geometry changes —
//  both modes render at full quality 2x / 12 fps, and the droplet set follows
//  the MODE (5 compact, 10 large chaotic convection wide).
//
//  Gestures are read BY HAND and only by hand — no NSClickGestureRecognizer,
//  no NSPressGestureRecognizer. Both were measured to break on the live bar:
//  a click recognizer stays disabled after a long press, and the default
//  `delaysPrimaryMouseButtonEvents` withheld the view's mouseDown for
//  ~0.51 s, so a 0.6 s timer never fired. The root view now reads touches
//  exactly as PockKit's own PKView does (the FIRST touch of the event, its
//  location checked against the view) plus mouseDown/mouseUp:
//    • down           → remember the time, arm a 0.6 s Timer in .common;
//    • up before 0.6  → next palette, immediate re-render;
//    • timer fires    → flash the fluid (hue +60°, 0.3 s) and toggle the
//                       width; the later up changes no palette;
//    • cancel         → forget the touch, no action;
//    • multi-touch    → the first touch wins, the rest are ignored.
//  The width is applied in DIRECT steps from the ticker (the Practice
//  widget's proven way), priority 999; the renderer follows the width the
//  view really has, so a squeezed bar is drawn honestly.
//
//  Pock 0.9 keeps one widget instance per Touch Bar item (and may rebuild
//  the bar), so ALL ticking is module-static: ONE repeating timer for the
//  whole module renders a single frame per tick and hands the same CGImage
//  to every instance's layer. While the screens are asleep OR Pock is not
//  visible (occlusion) the timer is torn down and every instance is hidden
//  with its layer emptied; wake/visibility renders a fresh frame first and
//  re-arms the timer. A fresh instance created DURING sleep starts silent.
//
//  NOTE: unified logging is broken on this machine (nothing is written) —
//  os_log here is for other systems only; never rely on logs for liveness.
//

import Foundation
import AppKit
import CoreGraphics
import QuartzCore
import PockKit
import os

final class LavaWidget: NSObject, PKWidget {

    /// Deprecated by PockKit, still required by the protocol.
    /// The real identifier is the bundle's CFBundleIdentifier (local.pock.lava).
    static var identifier: String = "local.pock.lava"

    private static let widgetLog = OSLog(subsystem: "local.pock.lava", category: "lava")

    var customizationLabel: String = "Лава-лампа"
    var view: NSView!

    // MARK: - UI (per instance)

    private let container = LavaTouchView(frame: NSRect(x: 0, y: 0, width: 0, height: 30))
    /// Layer-hosting view: the pre-rendered frame goes straight into
    /// layer.contents (240 × 60 px at 2x = 120 × 30 pt when compact). It
    /// never hit-tests, so touches and mouse events land on the container.
    private let hostView = LavaHostView(frame: .zero)
    /// Width of the lamp: 120pt compact; when wide, the whole Pock bar
    /// (756pt here, capped at 760). Priority 999, so a space-starved bar
    /// squeezes the item instead of breaking the layout; the renderer always
    /// follows the width the view really gets.
    private var containerWidth: NSLayoutConstraint!
    // MARK: - Long press by hand (the only channel, per instance)

    private var pressTracker = LavaPressTracker(minimumPressDuration: LavaConfig().longPressDuration)
    private var pressTimer: Timer?

    // MARK: - Module-shared state (Pock may hold several instances of the
    // widget; animation, mode and palette must be shared by all of them).

    private static let config = LavaConfig()
    private static var renderer: LavaRenderer?
    private static var sharedTimer: Timer?
    private static let sleepGate = LavaSleepGate()
    private static var instances = NSHashTable<AnyObject>.weakObjects()
    private static var observers: [NSObjectProtocol] = []
    private static var observersInstalled = false
    private static var initLogged = false
    private static var ticksLogged = false
    /// The chosen palette. `UserDefaults.standard` inside Pock is Pock's
    /// own domain, so the key survives Pock restarts. A struct, hence `var`.
    /// The merged widget kept `lava.paletteIndex`; a value left by the old
    /// separate wide lamp (`lavawide.paletteIndex`) is adopted ONCE, only
    /// when the lamp has no choice of its own yet.
    private static var paletteStore: LavaPaletteStore = {
        var store = LavaPaletteStore(defaults: .standard, key: "lava.paletteIndex")
        store.migrate(from: "lavawide.paletteIndex")
        return store
    }()
    /// Whether the lamp is expanded. Persisted in Pock's UserDefaults
    /// (`lava.isWide`), so a fresh instance created when Pock rebuilds the
    /// bar restores the expanded state instead of silently collapsing.
    private static var wideStore = LavaWideStore(defaults: .standard, key: "lava.isWide")
    /// compact or wide — restored from `wideStore` on module load.
    private static var mode = LavaState(isWide: wideStore.isWide)
    /// The other Pock widget items hidden while wide, with their original
    /// states; the host also detaches them by itself, this is the safety net.
    private static let siblingMask = LavaSiblingMask()
    /// The live mechanism: lamp high, siblings low. The host hides/detaches
    /// the low-priority items and restores them when the priorities return.
    private static let priorityMask = LavaPriorityMask()

    /// The width change in progress: the ticker steps the width constraint
    /// from `from` to `to` (at the compact cadence) until it settles.
    private static var transition: (from: CGFloat, to: CGFloat, startedAt: CFTimeInterval)?
    /// Set when the lamp is shrinking: the masked siblings are restored
    /// AFTER the width has settled, so they do not flash while the long lamp
    /// is still on the bar.
    private static var pendingSiblingRestore = false
    /// When the last long press was recognized: the fluid flashes from here.
    private static var flashStartedAt: CFTimeInterval?
    /// Hidden tuning key for the live check: when set to a positive number,
    /// the expansion uses exactly that width and never measures/retries.
    static let wideWidthOverrideKey = "lava.wideWidthOverride"

    override required init() {
        super.init()
        LavaScene.warmWideTimeline()
        setupUI()
        Self.instances.add(self)
        Self.installObserversOnce()
        if !Self.mode.isExpanded { Self.restoreSiblings() }

        // Show a frame at once: the first instance renders synchronously,
        // later instances just take the already rendered one.
        //
        // Start-up poll: a widget created while the screens are ALREADY
        // asleep (Pock rebuilds the touch bar in its sleep) never gets a
        // screensDidSleep notification — ask the display directly and start
        // fully silent (hidden, no timer); wake restores everything.
        if Self.sleepGate.startUp(displayAsleep: CGDisplayIsAsleep(CGMainDisplayID()) != 0) {
            container.isHidden = true
            Self.log("[Lava] starting silent (\(Self.sleepGate.screensAsleep ? "screens asleep" : "Pock hidden"))")
        } else {
            Self.renderFrame(force: true)
            Self.startTicker()
        }
        if !Self.initLogged {
            Self.initLogged = true
            Self.log("[Lava] init: \(Self.instances.count) instance(s), \(Self.sleepGate.asleep ? "asleep/hidden" : "running"), palette \(Self.paletteStore.index)")
        }
    }

    deinit {
        // Pock destroys its widgets when it tears the Touch Bar down (e.g.
        // on screen lock): never leave the last frame on the layer.
        container.isHidden = true
        hostView.layer?.contents = nil
        if Self.mode.isExpanded {
            let others = Self.instances.allObjects.compactMap { $0 as? LavaWidget }.filter { $0 !== self }
            if others.isEmpty { Self.restoreSiblings() }
        } else {
            Self.restoreSiblings()
        }
    }

    // MARK: - UI setup

    private func setupUI() {
        let panelSize = Self.config.panelSize()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.heightAnchor.constraint(equalToConstant: panelSize.height).isActive = true
        containerWidth = container.widthAnchor.constraint(equalToConstant: Self.config.compactWidth)
        containerWidth.priority = NSLayoutConstraint.Priority(999)
        containerWidth.isActive = true

        let layer = CALayer()
        layer.contentsScale = Self.config.renderScale
        layer.contentsGravity = .resize
        layer.isOpaque = false
        hostView.layer = layer
        hostView.wantsLayer = true
        hostView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(hostView)
        NSLayoutConstraint.activate([
            hostView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            hostView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            hostView.topAnchor.constraint(equalTo: container.topAnchor),
            hostView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])

        // THE ONLY gesture channel: the container hands us plain
        // down / up / cancel transitions from its hand-read touches and
        // mouse events. No recognizers — see the header for why.
        container.pointerDown = { [weak self] in self?.pointerWentDown() }
        container.pointerUp = { [weak self] in self?.pointerWentUp() }
        container.pointerCancelled = { [weak self] in self?.pointerCancelled() }
        // Pock may rebuild the bar: a new instance with `lava.isWide` true
        // must re-measure the host and re-apply the sibling priorities as
        // soon as its view is back on the Touch Bar.
        container.windowDidChange = { [weak self] in
            guard self != nil else { return }
            LavaWidget.hostDidChange()
        }
        view = container
    }

    /// Puts a rendered frame on this instance's layer at the frame's scale.
    private func show(_ image: CGImage, scale: CGFloat) {
        if hostView.layer?.contentsScale != scale { hostView.layer?.contentsScale = scale }
        hostView.layer?.contents = image
    }

    /// Empties the layer and hides the view: nothing of this instance can
    /// stay on the bar.
    private func hideAndClear() {
        container.isHidden = true
        hostView.layer?.contents = nil
    }

    // MARK: - The only gesture channel: hand-read pointer events

    /// A finger (or the mouse button) went down on this instance: start a
    /// new touch and arm the long-press timer. Additional fingers while the
    /// first one is down never reach here (the view ignores them).
    private func pointerWentDown() {
        pressTimer?.invalidate()
        pressTracker.down(at: CACurrentMediaTime())
        // `.common` modes: the touch may be tracked in NSEventTrackingRunLoopMode
        // (mouse support) — a `.default`-mode timer would not fire until the
        // finger lifts.
        let timer = Timer(timeInterval: Self.config.longPressDuration, repeats: false) { [weak self] _ in
            guard let self = self else { return }
            self.pressTimer = nil
            // Long only when the finger is still down — and once per touch.
            if self.pressTracker.timerFired(at: CACurrentMediaTime()) {
                LavaWidget.longPressRecognized()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        pressTimer = timer
    }

    /// Facts about whether this instance is really visible to the user.
    private func visibilityProbe() -> LavaVisibilityProbe {
        let hasWindow = container.window != nil
        let hidden = container.isHiddenOrHasHiddenAncestor
        let visibleWidth = container.visibleRect.width
        var onScreenWidth: CGFloat = 0
        if let window = container.window {
            let inWindow = container.convert(container.bounds, to: nil)
            let inScreen = window.convertToScreen(inWindow)
            onScreenWidth = inScreen.intersection(window.frame).width
        }
        return LavaVisibilityProbe(hasWindow: hasWindow, hidden: hidden,
                                   visibleWidth: visibleWidth, onScreenWidth: onScreenWidth)
    }

    /// Writes the live geometry of every instance to a temp JSON file — used
    /// by the live check to learn what the host actually did with the lamp.
    private static func writeProbe() {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("lava-probe.json")
        var rows: [[String: Any]] = []
        for case let widget as LavaWidget in instances.allObjects {
            let c = widget.container
            let p = widget.visibilityProbe()
            let inWindow = c.convert(c.bounds, to: nil)
            let inScreen = c.window?.convertToScreen(inWindow) ?? .zero
            var ancestors: [[String: Any]] = []
            var ancestor: NSView? = c
            while let view = ancestor, ancestors.count < 8 {
                ancestors.append([
                    "class": String(describing: type(of: view)),
                    "frame": [Double(view.frame.origin.x), Double(view.frame.origin.y), Double(view.frame.width), Double(view.frame.height)],
                    "bounds": [Double(view.bounds.width), Double(view.bounds.height)],
                ])
                ancestor = view.superview
            }
            var windowInfo: [String: Any] = [:]
            if let window = c.window {
                windowInfo["frame"] = [Double(window.frame.origin.x), Double(window.frame.origin.y), Double(window.frame.width), Double(window.frame.height)]
                windowInfo["contentLayoutRect"] = [Double(window.contentLayoutRect.origin.x), Double(window.contentLayoutRect.origin.y), Double(window.contentLayoutRect.width), Double(window.contentLayoutRect.height)]
                if let content = window.contentView {
                    windowInfo["contentViewFrame"] = [Double(content.frame.origin.x), Double(content.frame.origin.y), Double(content.frame.width), Double(content.frame.height)]
                    windowInfo["contentViewBounds"] = [Double(content.bounds.width), Double(content.bounds.height)]
                    if #available(macOS 11.0, *) {
                        windowInfo["contentViewSafeAreaInsets"] = [Double(content.safeAreaInsets.left), Double(content.safeAreaInsets.top), Double(content.safeAreaInsets.right), Double(content.safeAreaInsets.bottom)]
                    }
                }
            }
            var barInfo: [String: Any] = [:]
            if let bar = barView(for: c) {
                var subs: [[String: Any]] = []
                for v in bar.subviews {
                    subs.append([
                        "class": String(describing: type(of: v)),
                        "frame": [Double(v.frame.origin.x), Double(v.frame.origin.y), Double(v.frame.width), Double(v.frame.height)],
                        "hidden": v.isHidden,
                        "alpha": Double(v.alphaValue),
                        "identifier": itemIdentifier(of: v) ?? "",
                        "isPock": isPockItemContainer(v),
                        "isMine": v === c.superview,
                        "isMasked": siblingMask.isMasked(v),
                    ])
                }
                barInfo = [
                    "class": String(describing: type(of: bar)),
                    "width": Double(bar.bounds.width),
                    "contentWidth": Double(barWidth(of: bar)),
                    "height": Double(bar.bounds.height),
                    "subviews": subs,
                ]
            }
            rows.append([
                "bounds": [Double(c.bounds.width), Double(c.bounds.height)],
                "frameInWindow": [Double(inWindow.origin.x), Double(inWindow.origin.y), Double(inWindow.width), Double(inWindow.height)],
                "frameOnScreen": [Double(inScreen.origin.x), Double(inScreen.origin.y), Double(inScreen.width), Double(inScreen.height)],
                "windowFrame": c.window.map { [Double($0.frame.origin.x), Double($0.frame.origin.y), Double($0.frame.width), Double($0.frame.height)] } ?? [],
                "visibleWidth": Double(p.visibleWidth),
                "onScreenWidth": Double(p.onScreenWidth),
                "hasWindow": p.hasWindow,
                "hidden": p.hidden,
                "isShown": p.isShown,
                "reason": p.reason,
                "ancestors": ancestors,
                "bar": barInfo,
                "window": windowInfo,
            ])
        }
        let host = hostRegion()
        let payload: [String: Any] = [
            "mode": mode.isExpanded ? "wide" : "compact",
            "isWideStored": wideStore.isWide,
            "constraint": Double(appliedWidth()),
            "hostWidth": Double(host.available),
            "hostSource": host.source,
            "hostDetail": [
                "barWidth": Double(host.barWidth),
                "windowWidth": Double(host.windowWidth),
                "barClass": host.barClass,
                "ownItemX": Double(host.ownItemX),
                "siblingCount": host.siblingCount,
            ],
            "maskedSiblings": siblingMask.maskedCount,
            "priorityMasked": priorityMask.maskedCount,
            "wideOverride": wideOverrideWidth().map { Double($0) } ?? 0,
            "instances": rows,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted]) else { return }
        try? data.write(to: file)
        log("[Lava] probe written to \(file.path)")
    }

    /// The finger was lifted: a short touch is a tap (next palette); a
    /// touch that already produced its long press changes nothing.
    private func pointerWentUp() {
        pressTimer?.invalidate()
        pressTimer = nil
        if pressTracker.up(at: CACurrentMediaTime()) {
            LavaWidget.cyclePalette()
        }
    }

    /// The system cancelled the touch (the bar was rebuilt, a gesture was
    /// taken over): forget it without any action.
    private func pointerCancelled() {
        pressTimer?.invalidate()
        pressTimer = nil
        pressTracker.reset()
    }

    // MARK: - Tap = next palette (module-static: a tap on ANY instance
    // switches all of them; the choice is persisted)

    /// Moves to the next palette of the cycle, remembers it and repaints.
    @objc static func cyclePalette() {
        guard !sleepGate.asleep else {
            log("[Lava] tap ignored (asleep)")
            return
        }
        paletteStore.index = LavaPalettes.next(after: paletteStore.index)
        sharedRenderer().setPalette(paletteStore.index)
        renderFrame(force: true)
        log("[Lava] palette → \(sharedRenderer().palette.name)")
    }

    /// The palette in use (module-wide).
    @objc static var paletteIndex: Int { paletteStore.index }

    // MARK: - Long press = compact ⇌ wide (module-static)

    /// True while the lamp is expanded (module-wide).
    @objc static var isExpanded: Bool { mode.isExpanded }

    /// A long press was recognized (by either channel): flash the fluid so
    /// the user sees the touch arrived, then flip the mode.
    @objc static func longPressRecognized() {
        guard !sleepGate.asleep else {
            log("[Lava] long press ignored (asleep)")
            return
        }
        flashStartedAt = CACurrentMediaTime()
        toggleWideMode()
    }

    /// Flips the mode: the width constraint steps from the current width
    /// to the new target over 0.4 s (ease-in-out, driven by the ticker).
    /// The scene clock and its slowdown never change. The expanded state is
    /// written to UserDefaults and the other Pock widget items are hidden
    /// while wide (their original states are restored exactly on compact).
    @objc static func toggleWideMode() {
        guard !sleepGate.asleep else {
            log("[Lava] long press ignored (asleep)")
            return
        }
        let target = mode.toggle()
        wideStore.isWide = (target == .wide)
        if target == .wide {
            // Capture the siblings while the lamp is still compact: the host
            // may hide them itself as soon as the width grows, and that
            // hidden state is not the user's original one. If the bar is
            // collapsed/hidden right now, any hidden sibling is the host's
            // doing — remember it as visible.
            pendingSiblingRestore = false
            maskSiblings(hiddenMeansDetached: !hostIsShown())
        } else {
            // Keep them hidden during the 0.4 s shrink; the tick restores
            // them exactly when the compact width has settled.
            pendingSiblingRestore = true
        }
        let targetWidth = target == .wide ? wideTargetWidth() : config.compactWidth
        transition = (from: appliedWidth(), to: targetWidth, startedAt: CACurrentMediaTime())
        startTicker()        // compact cadence while the width changes
        renderFrame(force: true)
        log("[Lava] mode → \(target == .wide ? "wide" : "compact"), stored \(wideStore.isWide)")
    }

    // MARK: - Shared update loop (ONE repeating timer for all instances)

    /// Frame interval right now: the compact cadence while the width
    /// changes (smooth growth), otherwise the mode's own rate.
    private static var frameInterval: TimeInterval {
        transition != nil ? 1 / config.framesPerSecond
                          : 1 / LavaLayout.framesPerSecond(for: mode.mode, config: config)
    }

    private static func sharedRenderer() -> LavaRenderer {
        if renderer == nil { renderer = LavaRenderer(config: config, paletteIndex: paletteStore.index) }
        return renderer!
    }

    /// Arms the timer — and re-arms it when the needed cadence has changed.
    private static func startTicker() {
        guard !sleepGate.asleep else { return }
        let interval = frameInterval
        if let timer = sharedTimer, abs(timer.timeInterval - interval) < 1e-9 { return }
        stopTicker()
        let timer = Timer(timeInterval: interval, target: LavaWidget.self,
                          selector: #selector(tick), userInfo: nil, repeats: true)
        timer.tolerance = interval / 4
        RunLoop.main.add(timer, forMode: .common)
        sharedTimer = timer
    }

    private static func stopTicker() {
        sharedTimer?.invalidate()
        sharedTimer = nil
    }

    @objc private static func tick() {
        // Every instance is gone (Pock rebuilt the bar without this
        // widget): nothing would ever be shown — stop ticking instead of
        // rendering forever. A fresh instance re-arms the timer in its init.
        guard !instances.allObjects.isEmpty else {
            stopTicker()
            transition = nil
            log("[Lava] no instances left — ticker stopped")
            return
        }
        // The width change: direct steps, exactly like the Practice widget
        // sets its width — a way known to work on a live Touch Bar.
        let now = CACurrentMediaTime()
        if let change = transition {
            let elapsed = now - change.startedAt
            if elapsed >= config.transitionDuration {
                transition = nil
                applyWidth(change.to)
                layoutInstances()
                if pendingSiblingRestore && !mode.isExpanded {
                    restoreSiblings()
                    pendingSiblingRestore = false
                    layoutInstances()
                }
            } else {
                applyWidth(LavaLayout.transitionWidth(from: change.from, to: change.to,
                                                      elapsed: elapsed, duration: config.transitionDuration))
            }
        }
        // No timer-driven rollback: the wide lamp stays wide until the next
        // long press. This only re-applies the measured width and hides
        // siblings that appeared after Pock rebuilt the bar.
        if mode.isExpanded { ensureWideHost() }
        startTicker()            // switches to the mode's cadence once the width has settled
        renderFrame(force: false)
    }

    /// Keeps a wide lamp correct on a live, changing host. It never changes
    /// the mode: if the host shows the item smaller, the renderer simply
    /// follows the width the view really got; the user turns the lamp back
    /// with a long press.
    private static func ensureWideHost() {
        guard mode.isExpanded else { return }
        // A new bar/instance may bring new sibling items; adopt and hide
        // them. The host's own layout already hides them when the lamp asks
        // for the whole bar, so a hidden sibling here is "detached because
        // wide", not the user's original state.
        maskSiblings(hiddenMeansDetached: true)
        guard transition == nil else { return }
        let host = hostRegion()
        guard host.source != "none" else { return }
        let target = wideTargetWidth()
        if abs(appliedWidth() - target) > 0.5 {
            applyWidth(target)
            layoutInstances()
            log("[Lava] wide host changed: width → \(target)pt (\(host.source) \(host.barWidth)pt)")
        }
    }

    /// The live host width: the whole Pock bar the item lives in. The system
    /// Control Strip sits outside that bar window and is never measured or
    /// touched. Falls back to the window width, then to the maximum.
    private static func hostRegion() -> (available: CGFloat, source: String,
                                         barWidth: CGFloat, windowWidth: CGFloat,
                                         barClass: String, ownItemX: CGFloat,
                                         siblingCount: Int) {
        for case let widget as LavaWidget in instances.allObjects {
            guard let window = widget.container.window else { continue }
            let windowWidth = max(window.contentView?.bounds.width ?? 0, window.frame.width)
            if let bar = barView(for: widget.container) {
                let measured = barWidth(of: bar)
                if measured > 1 {
                    let siblings = bar.subviews.filter { isPockItemContainer($0) }.count
                    let ownX = widget.container.superview?.frame.minX ?? 0
                    return (min(config.wideWidth, measured), "bar", measured,
                            windowWidth, String(describing: type(of: bar)), ownX, siblings)
                }
            }
            if windowWidth > 1 {
                return (min(config.wideWidth, windowWidth), "window", 0, windowWidth,
                        "", 0, 0)
            }
        }
        return (config.wideWidth, "none", 0, 0, "", 0, 0)
    }

    /// The Pock CONTENT width of the bar. `NSTouchBarView.contentRect` is the
    /// item area proper: when the system Control Strip is shown the view may
    /// report the full Touch Bar in `bounds` (1004 pt here) while the content
    /// area is 756 pt. Falls back to bounds for a plain test row.
    private static func barWidth(of bar: NSView) -> CGFloat {
        let selector = NSSelectorFromString("contentRect")
        if bar.responds(to: selector),
           let value = bar.value(forKey: "contentRect") as? NSValue {
            let width = value.rectValue.width
            if width > 1 { return width }
        }
        return bar.bounds.width
    }

    /// Whether the host bar is really presented right now (a collapsed Pock
    /// bar has a 0pt window/bar). Used only to decide whether a hidden
    /// sibling is the user's state or the host's.
    private static func hostIsShown() -> Bool {
        guard hostRegion().source != "none" else { return false }
        for case let widget as LavaWidget in instances.allObjects {
            if !widget.container.isHiddenOrHasHiddenAncestor { return true }
        }
        return false
    }

    /// The bar the item lives in. On a live Pock bar the container is inside
    /// an NSTouchBarItemContainerView, whose superview is the NSTouchBarView;
    /// in the offscreen lifecycle test the container sits directly on a plain
    /// row. Both cases are handled.
    private static func barView(for container: NSView) -> NSView? {
        guard let parent = container.superview else { return nil }
        if String(describing: type(of: parent)).contains("ItemContainer") {
            return parent.superview
        }
        return parent
    }

    /// The item of an item container view, if it exposes one.
    private static func itemForContainer(_ view: NSView) -> NSTouchBarItem? {
        guard String(describing: type(of: view)).contains("ItemContainer") else { return nil }
        return view.value(forKey: "touchBarItem") as? NSTouchBarItem
    }

    /// The item identifier of an item container view, if it exposes one.
    private static func itemIdentifier(of view: NSView) -> String? {
        itemForContainer(view)?.identifier.rawValue
    }

    /// True for an item container that belongs to Pock (a widget, Dock,
    /// NowPlaying, …). Anything system-owned or not identifiable is left
    /// alone — the Control Strip is not in this bar anyway.
    static func isPockItemContainer(_ view: NSView) -> Bool {
        guard let identifier = itemIdentifier(of: view) else { return false }
        return identifier.hasPrefix("local.pock.") || identifier.hasPrefix("com.pigigaldi.pock.")
    }

    /// Makes room for the wide lamp the way NSTouchBarView understands:
    /// the lamp item gets the highest visibility priority, every other Pock
    /// item the lowest. The host's own layout then hides/detaches the
    /// low-priority items and gives the lamp the whole bar; original
    /// priorities are restored exactly on compact. The sibling states are
    /// recorded too (diagnostics/tests), but NOT applied with `isHidden`:
    /// measured live, hiding the item containers directly breaks the layout
    /// (a flexible Dock item expands and the lamp is squeezed/hidden).
    static func maskSiblings(hiddenMeansDetached: Bool) {
        var keep: [LavaMaskableView] = []
        var widgets: [LavaWidget] = []
        for case let widget as LavaWidget in instances.allObjects {
            widgets.append(widget)
            keep.append(widget.container)
            if let itemContainer = widget.container.superview {
                keep.append(itemContainer)
            }
        }
        let keepIDs = Set(keep.map { ObjectIdentifier($0) })

        var siblingViews: [LavaMaskableView] = []
        var siblingItems: [NSTouchBarItem] = []
        var seenItems = Set<ObjectIdentifier>()
        var lampItem: NSTouchBarItem?
        for widget in widgets {
            if lampItem == nil, let itemContainer = widget.container.superview {
                lampItem = itemForContainer(itemContainer)
            }
            guard let bar = barView(for: widget.container) else { continue }
            for view in bar.subviews {
                guard view !== widget.container.superview else { continue }
                guard isPockItemContainer(view) else { continue }
                guard !keepIDs.contains(ObjectIdentifier(view)) else { continue }
                siblingViews.append(view)
                if let item = itemForContainer(view),
                   seenItems.insert(ObjectIdentifier(item)).inserted {
                    siblingItems.append(item)
                }
            }
        }

        let recorded = siblingMask.mask(siblingViews, keeping: keep,
                                        hiddenMeansDetached: hiddenMeansDetached,
                                        applyHiding: false)
        var priorityChanged = 0
        if let lampItem = lampItem {
            priorityChanged = priorityMask.apply(lamp: lampItem, siblings: siblingItems)
        }
        if recorded > 0 || priorityChanged > 0 {
            log("[Lava] wide: lamp priority \(String(format: "%.0f", lampItem?.visibilityPriority.rawValue ?? 0)), "
                + "\(siblingItems.count) sibling(s), recorded \(siblingMask.maskedCount), "
                + "priority changes \(priorityChanged)")
            updateBarLayout()
        }
    }

    /// Puts every masked sibling back exactly as it was: priorities are
    /// restored and NSTouchBarView re-attaches the items; any view this
    /// module actually hid (manual test path) is unhidden too.
    @discardableResult
    static func restoreSiblings() -> Int {
        let hidden = siblingMask.restore()
        let priorities = priorityMask.restore()
        if priorities > 0 { updateBarLayout() }
        if hidden > 0 || priorities > 0 {
            log("[Lava] restored \(hidden) hidden view(s), \(priorities) priority item(s)")
        }
        return hidden + priorities
    }

    /// Lets NSTouchBarView re-evaluate its visibility priorities and lay the
    /// items out immediately. The private selector is the one the bar itself
    /// uses; it is guarded, and Pock already uses private Touch Bar APIs.
    private static func updateBarLayout() {
        for case let widget as LavaWidget in instances.allObjects {
            guard let bar = barView(for: widget.container) else { continue }
            let selector = NSSelectorFromString("_updateItemPriorityValues")
            if bar.responds(to: selector) {
                _ = bar.perform(selector)
            }
            bar.needsLayout = true
            bar.layoutSubtreeIfNeeded()
        }
    }

    /// The view moved to another window / onto the bar. A fresh instance
    /// carrying `lava.isWide` uses this to re-measure the host and re-hide
    /// the siblings after Pock rebuilt the panel.
    static func hostDidChange() {
        guard mode.isExpanded else { return }
        // A fresh instance carrying `lava.isWide` may already see siblings
        // hidden by the host (the bar was collapsed when it was created);
        // that hidden flag is not the user's original state, so it is
        // restored to visible on compact.
        maskSiblings(hiddenMeansDetached: true)
        if transition == nil, hostRegion().source != "none" {
            applyWidth(wideTargetWidth())
            layoutInstances()
        }
        startTicker()
        renderFrame(force: true)
    }

    /// Applies the width constraint and lays the bar out immediately, so the
    /// next render uses the width the item really got (a fresh instance's
    /// view may still hold its old bounds for one run-loop turn).
    private static func layoutInstances() {
        for case let widget as LavaWidget in instances.allObjects {
            widget.container.superview?.layoutSubtreeIfNeeded()
            widget.container.layoutSubtreeIfNeeded()
        }
    }

    /// Test hooks: the lifecycle test drives the very same mask with a mock
    /// bar hierarchy and re-reads the persisted mode. Production never calls
    /// these. The @objc wrappers use NSNumber so the test can call them
    /// through the class object (the module is not imported by the test).
    @discardableResult
    static func maskSiblingsForTesting(in bar: NSView, keeping: [NSView],
                                       hiddenMeansDetached: Bool) -> Int {
        let siblings = bar.subviews.filter {
            isPockItemContainer($0) && !keeping.contains($0)
        }
        return siblingMask.mask(siblings, keeping: keeping,
                                hiddenMeansDetached: hiddenMeansDetached)
    }

    @objc(maskSiblingsForTestingInBar:keeping:)
    static func maskSiblingsForTesting(in bar: NSView, keeping: NSView) -> NSNumber {
        NSNumber(value: maskSiblingsForTesting(in: bar, keeping: [keeping], hiddenMeansDetached: false))
    }

    @objc(maskSiblingsAdoptingInBar:keeping:)
    static func maskSiblingsAdoptingForTesting(in bar: NSView, keeping: NSView) -> NSNumber {
        NSNumber(value: maskSiblingsForTesting(in: bar, keeping: [keeping], hiddenMeansDetached: true))
    }

    @objc(isPockItemContainerForTesting:)
    static func isPockItemContainerForTesting(_ view: NSView) -> NSNumber {
        NSNumber(value: isPockItemContainer(view))
    }

    @discardableResult
    static func restoreSiblingsForTesting() -> Int { restoreSiblings() }

    @objc(restoreSiblingsNumberForTesting)
    static func restoreSiblingsNumberForTesting() -> NSNumber {
        NSNumber(value: restoreSiblings())
    }

    static var maskedSiblingCountForTesting: Int { siblingMask.maskedCount }

    @objc(maskedSiblingCountNumberForTesting)
    static func maskedSiblingCountNumberForTesting() -> NSNumber {
        NSNumber(value: siblingMask.maskedCount)
    }

    @objc static func resetModeForTesting() {
        restoreSiblings()
        transition = nil
        pendingSiblingRestore = false
        mode = LavaState(isWide: wideStore.isWide)
        for case let widget as LavaWidget in instances.allObjects {
            widget.containerWidth.constant = config.compactWidth
        }
    }

    /// The width the wide lamp may occupy.
    private static func hostAvailableWidth() -> CGFloat {
        hostRegion().available
    }

    /// The explicit width from the hidden tuning key, if it is set.
    private static func wideOverrideWidth() -> CGFloat? {
        let raw = UserDefaults.standard.integer(forKey: wideWidthOverrideKey)
        guard raw > 0 else { return nil }
        return max(config.compactWidth, min(config.wideWidth, CGFloat(raw)))
    }

    /// The target of a wide expansion: override → exact width; otherwise
    /// the whole host bar width, capped at 760pt. No hardcoded system inset:
    /// the bar view is measured live.
    private static func wideTargetWidth() -> CGFloat {
        if let override = wideOverrideWidth() { return override }
        return LavaLayout.wideWidth(hostWidth: hostAvailableWidth(), config: config)
    }

    /// Scene time in seconds for "now": one clock for both modes, advanced
    /// at the mode's rate (compact ×8 → 1, wide ×32 → 0.25). A mode switch
    /// only changes the pace — the seconds already accumulated stay, so the
    /// fluid never jumps. A sleep/wake gap is rebased, not counted.
    private static var sceneClock = LavaSceneClock()

    private static func sceneTime() -> TimeInterval {
        sceneClock.advance(to: CACurrentMediaTime(),
                           rate: LavaLayout.sceneRate(for: mode.mode, config: config))
    }

    /// The width the constraint currently asks for.
    private static func appliedWidth() -> CGFloat {
        for case let widget as LavaWidget in instances.allObjects {
            return widget.containerWidth.constant
        }
        return mode.isExpanded ? wideTargetWidth() : config.compactWidth
    }

    /// Sets the width constraint of every instance — a plain, direct set.
    private static func applyWidth(_ width: CGFloat) {
        for case let widget as LavaWidget in instances.allObjects where widget.containerWidth.constant != width {
            widget.containerWidth.constant = width
        }
    }

    /// The width the instances really have, rounded to half a point so the
    /// renderer is not rebuilt for sub-pixel jitter. Before the first
    /// layout (bounds still zero) the mode's target stands in.
    private static func currentWidth() -> CGFloat {
        var width: CGFloat = 0
        for case let widget as LavaWidget in instances.allObjects {
            width = max(width, widget.container.bounds.width)
        }
        guard width > 1 else { return mode.isExpanded ? wideTargetWidth() : config.compactWidth }
        return (min(max(width, 1), config.wideWidth) * 2).rounded() / 2
    }

    /// Renders the frame for the current scene time at the current width
    /// and hands it to every instance. `force` renders even when called
    /// twice in a row (init right before the first tick).
    private static func renderFrame(force: Bool) {
        let live = LavaLayout.config(width: currentWidth(), mode: mode.mode, base: config)
        let renderer = sharedRenderer()
        renderer.update(config: live)
        // The long-press flash: hue +60° right after recognition, back in 0.3 s.
        let flash = flashStartedAt.map { LavaFlash.hueBoost(elapsed: CACurrentMediaTime() - $0) } ?? 0
        let image = renderer.render(LavaScene.frame(at: sceneTime(), config: live, hueBoost: flash))
        for case let widget as LavaWidget in instances.allObjects {
            widget.show(image, scale: live.renderScale)
        }
        if !ticksLogged && !force {
            ticksLogged = true
            log("[Lava] ticker live: \(String(format: "%.0f", 1 / frameInterval)) fps, \(instances.count) instance(s)")
        }
    }

    // MARK: - Sleep / visibility awareness (module-wide: screens asleep OR
    // Pock not visible => the shared timer torn down, every instance hidden
    // AND emptied, nothing rendered; wake => a fresh frame, then shown)

    private static func installObserversOnce() {
        guard !observersInstalled else { return }
        observersInstalled = true
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        observers.append(workspaceCenter.addObserver(
            forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main
        ) { _ in sleepGate.screensSleeping(true) })
        observers.append(workspaceCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main
        ) { _ in sleepGate.screensSleeping(false) })
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeOcclusionStateNotification, object: nil, queue: .main
        ) { _ in sleepGate.occlusionVisible(NSApplication.shared.occlusionState.contains(.visible)) })
        /// Live-test channels (local names, nothing in production posts
        /// them): verify the behaviour without a finger or a sleeping display.
        observers.append(DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("local.pock.lava.simSleep"), object: nil, queue: .main
        ) { _ in sleepGate.screensSleeping(true) })
        observers.append(DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("local.pock.lava.simWake"), object: nil, queue: .main
        ) { _ in sleepGate.screensSleeping(false) })
        /// The same action a recognized long press performs (flash + toggle).
        observers.append(DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("local.pock.lava.simToggleWide"), object: nil, queue: .main
        ) { _ in longPressRecognized() })
        /// Facts from the live bar: geometry of every instance and the mode.
        observers.append(DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("local.pock.lava.simProbe"), object: nil, queue: .main
        ) { _ in writeProbe() })

        sleepGate.onSleep = { enterSleep() }
        sleepGate.onWake = { exitSleep() }
    }

    private static func enterSleep() {
        stopTicker()
        for case let widget as LavaWidget in instances.allObjects {
            widget.hideAndClear()
        }
        log("[Lava] asleep/hidden: timer stopped, \(instances.count) instance(s) hidden and emptied")
    }

    private static func exitSleep() {
        // Do not count the sleep gap: continue from the frozen scene second.
        sceneClock.rebase(at: CACurrentMediaTime())
        // A fresh frame FIRST, then unhide: an empty or stale layer is never
        // shown.
        renderFrame(force: true)
        for case let widget as LavaWidget in instances.allObjects {
            widget.container.isHidden = false
        }
        startTicker()
        log("[Lava] awake/visible: instances shown, ticker re-armed")
    }

    /// Unified-log writer; messages keep the [Lava] prefix for easy filtering.
    private static func log(_ message: String) {
        os_log("%{public}@", log: widgetLog, type: .default, message)
    }
}

/// The widget's root view. Reads touches (the Touch Bar) and mouse events
/// (mouse support) BY HAND and reports down / up / cancel to the widget —
/// the only gesture channel. Pock's own widgets (PockKit PKView) read their
/// touches the same way; there is not a single gesture recognizer here.
private final class LavaTouchView: NSView {
    var pointerDown: (() -> Void)?
    var pointerUp: (() -> Void)?
    var pointerCancelled: (() -> Void)?
    /// Called when the view moves to another window (or off the bar): the
    /// widget re-measures the host and re-applies a persisted wide mode.
    var windowDidChange: (() -> Void)?

    private var touchIsDown = false
    private var mouseIsDown = false
    private var wasDown = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        windowDidChange?()
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        windowDidChange?()
    }

    // PockKit's own PKView reads the FIRST touch of the event and checks
    // that it landed on the view. `touches(matching:in:)` is not reliable on
    // the Touch Bar (PKView avoids it too) — a begin it missed would mean no
    // hand-tracked timer at all, i.e. the long press silently doing nothing.
    // Once a touch is tracked, further fingers (multi-touch) are ignored.

    override func touchesBegan(with event: NSEvent) {
        super.touchesBegan(with: event)
        guard !touchIsDown, let touch = event.allTouches().first else { return }
        if bounds.contains(touch.location(in: self)) {
            touchIsDown = true
            settle()
        }
    }

    override func touchesEnded(with event: NSEvent) {
        super.touchesEnded(with: event)
        guard touchIsDown else { return }         // another finger lifting: ignored
        touchIsDown = false
        settle()               // the lift counts wherever the finger ended up
    }

    override func touchesCancelled(with event: NSEvent) {
        super.touchesCancelled(with: event)
        guard touchIsDown else { return }
        touchIsDown = false
        settle(cancelled: !mouseIsDown)
    }

    override func mouseDown(with event: NSEvent) {
        guard !mouseIsDown else { return }
        mouseIsDown = true
        settle()
    }

    override func mouseUp(with event: NSEvent) {
        guard mouseIsDown else { return }
        mouseIsDown = false
        settle()
    }

    /// A pointer is "down" while any direct touch or the mouse button is on
    /// the widget; only the transitions are reported. A system cancel is
    /// not a tap: the widget forgets the touch without switching anything.
    private func settle(cancelled: Bool = false) {
        let down = touchIsDown || mouseIsDown
        if down && !wasDown {
            wasDown = true
            pointerDown?()
        } else if !down && wasDown {
            wasDown = false
            if cancelled { pointerCancelled?() } else { pointerUp?() }
        }
    }
}

/// The layer-hosting subview. It covers the whole widget, so it would be
/// the hit-test target for every touch; it declines, and the container —
/// with the hand-read touches — gets the events.
private final class LavaHostView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The mask only needs `isHidden`; every AppKit view already has it.
extension NSView: LavaMaskableView {}

/// The priority mask works with a plain Double; this is the bridge to the
/// real NSTouchBarItem priority (the same values the bar's layout uses).
extension NSTouchBarItem: LavaPrioritizedItem {
    var priorityValue: Double {
        get { Double(visibilityPriority.rawValue) }
        set { visibilityPriority = NSTouchBarItem.Priority(rawValue: Float(newValue)) }
    }
}

private extension LavaConfig {
    /// Panel size of the widget view: compact width × the full 30pt panel.
    func panelSize() -> CGSize {
        CGSize(width: compactWidth, height: panelHeight)
    }
}
