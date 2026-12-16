import AppKit
import Common
import QuartzCore

// ---------- Frame animation patch: resize stand-in ----------
// A slide that resizes a window asks its app for a new size on every frame, and the app lays its content out again for
// each one: the content jumps from layout to layout while the frame glides, which reads as choppy. Instead a stand-in
// slides from the old frame to the new one, moved by Core Animation (so it keeps to the screen's frames whatever the
// apps or the main thread are doing), while the window waits out of sight. The stand-in is a picture of the window,
// taken as the slide starts, at its own size: cut off at the frame's edges as the frame shrinks, and with the window's
// background colour filling the room as it grows (stretched, the content looked squashed). At the end the window is
// given its new frame once, under the stand-in, which fades out as soon as the window shows at that size: the content
// is laid out once, at the end. Every slide starts slideStartDelay late, so the picture is ready by the time the
// windows beside it set off. Slides that only move a window, new windows growing in, trips
// to another screen and the windows that slide out of the way of a drag are left to FrameAnimator, as before.
// Taking the picture needs Screen Recording permission; without it the stand-in is a plain window-coloured shape.
// `defaults write local.window-tiler ResizeStandIn -bool false` turns it off.

private var isResizeStandInOn: Bool { UserDefaults.standard.object(forKey: "ResizeStandIn") as? Bool ?? true }

private let standInCornerRadius: CGFloat = 12
/// How long the stand-in takes to fade through to the window once it's in place.
private let fadeOutTime: CFTimeInterval = 0.12
/// How long the window may take to show its new frame before the picture goes anyway (an app that won't take it, or
/// one as slow to take it as Fork).
private let landingTimeout: CFTimeInterval = 0.8
/// How long a size must hold, once the window is in place, to count as the one its app has settled on (Terminal snaps
/// to its text grid, so it never shows the tile's size exactly).
private let settledTime: CFTimeInterval = 0.05

@MainActor private var resizeStandIns: [OpaqueWindowId: ResizeStandIn] = [:]
/// The frame each window was last given, whoever slid it there. Only a new one gets a stand-in: one asked for again is
/// a slide FrameAnimator is running (a new window growing in), or a frame the app won't take, which FrameAnimator
/// knows how to keep asking for without sliding every time.
@MainActor private var lastTargets: [OpaqueWindowId: Rect] = [:]
/// One clear window over each screen to draw the stand-ins in.
@MainActor private var overlays: [CGDirectDisplayID: NSWindow] = [:]
@MainActor private var didAskForScreenCapture = false

@MainActor private final class ResizeStandIn {
    let macApp: MacApp
    let windowId: OpaqueWindowId
    let nativeId: UInt32
    let display: CGDirectDisplayID
    let from: Rect
    var target: Rect
    /// When the slide was asked for (CACurrentMediaTime), so it keeps time with the windows that slide beside it.
    var start: CFTimeInterval
    let duration: CFTimeInterval
    /// What slides (with the shadow), and inside it what cuts the picture off at the frame's edges.
    var layer: CALayer? = nil
    var clip: CALayer? = nil
    /// Bumped whenever what's scheduled for this stand-in (its landing) is overtaken.
    var generation = 0
    var isLanding = false

    init(macApp: MacApp, windowId: OpaqueWindowId, nativeId: UInt32, display: CGDirectDisplayID, from: Rect, target: Rect,
         start: CFTimeInterval, duration: CFTimeInterval)
    {
        self.macApp = macApp
        self.windowId = windowId
        self.nativeId = nativeId
        self.display = display
        self.from = from
        self.target = target
        self.start = start
        self.duration = duration
    }
}

/// True if the slide to `target` is shown by a stand-in (and so isn't FrameAnimator's to do). Callable from any thread
/// (as MacApp's frame calls are), but only the main thread's layouts are shown this way.
/// `isPlainSlide`: not a new window growing in, nor one sliding out of the way of a drag (those are FrameAnimator's).
func slideWithResizeStandIn(_ macApp: MacApp, _ windowId: OpaqueWindowId, nativeId: UInt32, to target: Rect, duration: CFTimeInterval,
                            isPlainSlide: Bool) -> Bool
{
    guard Thread.isMainThread else { return false }
    nonisolated(unsafe) let macApp = macApp // on the main thread, where it's used throughout
    return MainActor.assumeIsolated {
        // Only a window leaving a tile it was given: a new one (its first tile) is still opening, half drawn, and
        // ignores frames written to it for a moment, so its picture was a grey box and the window itself stayed put.
        let previous = lastTargets.updateValue(target, forKey: windowId)
        let isNewTarget = previous.map { !$0.isNearly(target) } ?? false
        return unsafe slideWithStandIn(macApp, windowId, nativeId: nativeId, to: target, duration: duration,
                                       isNewSlide: isPlainSlide && isNewTarget, leaving: previous)
    }
}

@MainActor
private func slideWithStandIn(_ macApp: MacApp, _ windowId: OpaqueWindowId, nativeId: UInt32, to target: Rect, duration: CFTimeInterval,
                              isNewSlide: Bool, leaving previous: Rect?) -> Bool
{
    if let standIn = resizeStandIns[windowId] {
        // Window Tiler re-applies the layout often; the same target keeps the running slide going.
        if standIn.target.isNearly(target) { return true }
        // Sent somewhere else on the way: on the same screen the picture turns there from where it is (or, still
        // being taken, sets off there).
        if !standIn.isLanding, displayOf(target) == standIn.display, standIn.layer == nil {
            standIn.target = target
            standIn.start = CACurrentMediaTime() + slideStartDelay
            return true
        }
        if !standIn.isLanding, displayOf(target) == standIn.display, let layer = standIn.layer {
            // Already moving: it turns at once, as FrameAnimator's slides do.
            standIn.target = target
            standIn.start = CACurrentMediaTime()
            standIn.generation += 1
            let shown = layer.presentation() ?? layer
            let screen = CGDisplayBounds(standIn.display)
            let now = Rect(topLeftX: shown.position.x + screen.minX, topLeftY: shown.position.y + screen.minY,
                           width: shown.bounds.width, height: shown.bounds.height)
            animate(standIn, from: now, to: target, start: standIn.start, duration: duration)
            scheduleLanding(standIn)
            return true
        }
        finishStandIn(windowId)
        return false
    }
    guard isResizeStandInOn, !isLeftMouseButtonDown,
          isNewSlide,
          NSWorkspace.shared.frontmostApplication?.bundleIdentifier != lockScreenAppBundleId,
          let from = windowServerRect(nativeId),
          // And one that's in that tile: a window that wouldn't take it (Brave won't go narrower than 846) lands at
          // its own size again, and the picture faded into a window of another size, showing both.
          let previous, from.isRoughly(previous),
          abs(from.width - target.width) >= 1 || abs(from.height - target.height) >= 1,
          let display = displayOf(target), displayOf(from) == display,
          from.isMostly(inside: CGDisplayBounds(display)), target.isMostly(inside: CGDisplayBounds(display)),
          isOnScreen(nativeId)
    else { return false }
    let standIn = ResizeStandIn(macApp: macApp, windowId: windowId, nativeId: nativeId, display: display, from: from, target: target,
                                start: CACurrentMediaTime() + slideStartDelay, duration: duration)
    resizeStandIns[windowId] = standIn
    askForScreenCaptureOnce()
    if CGPreflightScreenCaptureAccess(), unsafe captureWindow != nil {
        // A picture takes about 20 ms: off the main thread, ready (usually) by the time the slide starts.
        DispatchQueue.global(qos: .userInteractive).async {
            let image = captureWindowImage(nativeId)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard resizeStandIns[windowId] === standIn else { return }
                    show(standIn, image: image)
                }
            }
        }
    } else {
        show(standIn, image: nil)
    }
    return true
}

/// Ends a window's stand-in slide at once, with the window in the frame it was heading for (something else is about
/// to be done with the window: hidden, floated, put in full screen).
func finishResizeStandIn(_ windowId: OpaqueWindowId) {
    guard Thread.isMainThread else { return }
    MainActor.assumeIsolated { finishStandIn(windowId) }
}

@MainActor
private func finishStandIn(_ windowId: OpaqueWindowId) {
    guard let standIn = resizeStandIns.removeValue(forKey: windowId) else { return }
    standIn.generation += 1
    if !standIn.isLanding { standIn.macApp.landFromResizeStandIn(windowId, at: standIn.target) }
    remove(standIn)
}

/// The window was moved some other way (hidden in a corner, floated): its next frame is a new one, whatever it is.
func forgetResizeStandInTarget(_ windowId: OpaqueWindowId) {
    guard Thread.isMainThread else { return }
    MainActor.assumeIsolated { _ = lastTargets.removeValue(forKey: windowId) }
}

/// The window has closed: its stand-in goes, and nothing is written to it.
func dropResizeStandIn(_ windowId: OpaqueWindowId) {
    guard Thread.isMainThread else { return }
    MainActor.assumeIsolated { dropStandIn(windowId) }
}

@MainActor
private func dropStandIn(_ windowId: OpaqueWindowId) {
    lastTargets[windowId] = nil
    guard let standIn = resizeStandIns.removeValue(forKey: windowId) else { return }
    standIn.generation += 1
    remove(standIn)
}

@MainActor
private func show(_ standIn: ResizeStandIn, image: CGImage?) {
    guard let overlay = overlay(on: standIn.display) else { return finishStandIn(standIn.windowId) }
    let isDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    let layer = CALayer()
    layer.anchorPoint = .zero
    layer.shadowColor = NSColor.black.cgColor
    layer.shadowOpacity = 0.3
    layer.shadowRadius = 14
    layer.shadowOffset = CGSize(width: 0, height: 6)
    let clip = CALayer()
    clip.anchorPoint = .zero
    clip.position = .zero
    clip.masksToBounds = true
    clip.cornerRadius = standInCornerRadius
    clip.cornerCurve = .continuous
    clip.backgroundColor = image.flatMap(backgroundColour) ?? NSColor(white: isDark ? 0.13 : 0.93, alpha: 1).cgColor
    if let image {
        // At the size the window had: top left in place, the rest cut off or the background beyond it.
        let picture = CALayer()
        picture.anchorPoint = .zero
        picture.position = .zero
        picture.bounds = CGRect(x: 0, y: 0, width: standIn.from.width, height: standIn.from.height)
        picture.contents = image
        picture.contentsGravity = .resize
        picture.contentsScale = overlay.backingScaleFactor
        clip.addSublayer(picture)
    } else {
        clip.borderWidth = 1
        clip.borderColor = NSColor(white: isDark ? 1 : 0, alpha: 0.08).cgColor
    }
    layer.addSublayer(clip)
    // Without actions: a layer that's added fades in by default, and a see-through picture showed the window leaving.
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    overlay.contentView?.layer?.addSublayer(layer)
    CATransaction.commit()
    standIn.layer = layer
    standIn.clip = clip
    animate(standIn, from: standIn.from, to: standIn.target, start: standIn.start, duration: standIn.duration)
    // In front of the window it stands in for, so nothing shows between the picture appearing and the window leaving.
    overlay.order(.above, relativeTo: Int(standIn.nativeId))
    CATransaction.flush()
    let monitor = standIn.target.center.monitorApproximation
    let hideAt: CGPoint = switch optimalHideCorner(of: monitor, among: globalUnsortedMonitorInfos) {
        case .bottomRightCorner: CGPoint(x: monitor.visibleRect.maxX - 1, y: monitor.visibleRect.maxY - 1)
        case .bottomLeftCorner: CGPoint(x: monitor.visibleRect.minX + 1 - standIn.from.width, y: monitor.visibleRect.maxY - 1)
    }
    // A frame later: the stand-in's first frame on screen is waited for (it holds still over the window until its slide
    // starts), so the window is never gone before it shows. Put out of sight straight away, it sometimes was, for a frame.
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.017) {
        MainActor.assumeIsolated {
            guard resizeStandIns[standIn.windowId] === standIn, !standIn.isLanding else { return }
            standIn.macApp.hideUnderResizeStandIn(standIn.windowId, at: hideAt)
        }
    }
    logAnimated("stand-in window=\(standIn.nativeId) \(standIn.from) -> \(standIn.target)\(image == nil ? " (plain)" : "")")
    scheduleLanding(standIn)
}

/// When the picture reaches the tile, the window is put there under it; the picture goes once the window shows.
@MainActor
private func scheduleLanding(_ standIn: ResizeStandIn) {
    let generation = standIn.generation
    let delay = max(0, standIn.start + standIn.duration - CACurrentMediaTime())
    DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
        MainActor.assumeIsolated {
            guard resizeStandIns[standIn.windowId] === standIn, standIn.generation == generation else { return }
            standIn.isLanding = true
            standIn.macApp.landFromResizeStandIn(standIn.windowId, at: standIn.target)
            waitForLanding(standIn, since: CACurrentMediaTime(), lastSize: nil, sizeSince: CACurrentMediaTime())
        }
    }
}

@MainActor
private func waitForLanding(_ standIn: ResizeStandIn, since landedAt: CFTimeInterval, lastSize: CGSize?, sizeSince: CFTimeInterval) {
    guard resizeStandIns[standIn.windowId] === standIn else { return }
    let now = CACurrentMediaTime()
    let shown = windowServerRect(standIn.nativeId)
    var sizeSince = sizeSince
    if let shown, lastSize.map({ abs($0.width - shown.width) >= 1 || abs($0.height - shown.height) >= 1 }) ?? true { sizeSince = now }
    let target = standIn.target
    let isInPlace = shown.map { abs($0.topLeftX - target.topLeftX) <= 1 && abs($0.topLeftY - target.topLeftY) <= 1 } ?? false
    let hasSize = shown.map { abs($0.width - target.width) <= 1 && abs($0.height - target.height) <= 1 } ?? false
    // A size that has held for a moment counts only if it's about the tile's (Terminal rounds to whole lines and
    // columns). An app that's slow to apply sizes (Fork) holds the old one for a while: taken for settled, the picture
    // went with the window still at its old size, poking off the screen or leaving the desktop showing beside it.
    let hasRoughSize = shown.map { abs($0.width - target.width) <= 24 && abs($0.height - target.height) <= 24 } ?? false
    let isDone = shown == nil || isInPlace && (hasSize || hasRoughSize && now - sizeSince >= settledTime) || now - landedAt >= landingTimeout
    if isDone {
        resizeStandIns[standIn.windowId] = nil
        logAnimated("stand-in window=\(standIn.nativeId) done after \(Int((now - landedAt) * 1000)) ms: shown \(shown.map { "\($0)" } ?? "gone"), tile \(target)")
        // Fading a picture into a window of another size (one that didn't take its tile) shows both at once: it goes
        // in one step instead.
        if hasSize { fadeOut(standIn) } else { remove(standIn) }
        return
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.004) {
        MainActor.assumeIsolated { waitForLanding(standIn, since: landedAt, lastSize: shown?.size, sizeSince: sizeSince) }
    }
}

/// The window is in place under the stand-in: it fades through to the window rather than vanishing in one frame.
@MainActor
private func fadeOut(_ standIn: ResizeStandIn) {
    guard let layer = standIn.layer else { return remove(standIn) }
    CATransaction.begin()
    CATransaction.setCompletionBlock {
        MainActor.assumeIsolated { remove(standIn) }
    }
    let fade = CABasicAnimation(keyPath: "opacity")
    fade.fromValue = 1
    fade.toValue = 0
    fade.duration = fadeOutTime
    fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
    layer.opacity = 0
    layer.add(fade, forKey: "fade")
    CATransaction.commit()
}

@MainActor
private func remove(_ standIn: ResizeStandIn) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    standIn.layer?.removeFromSuperlayer()
    CATransaction.commit()
    standIn.layer = nil
    standIn.clip = nil
    if let overlay = overlays[standIn.display], overlay.contentView?.layer?.sublayers?.isEmpty ?? true {
        overlay.orderOut(nil)
    }
}

/// Slides the stand-in from `from` to `to` (global top-left coordinates), keeping to the ease-out of FrameAnimator's
/// slides and to its start time.
@MainActor
private func animate(_ standIn: ResizeStandIn, from: Rect, to: Rect, start: CFTimeInterval, duration: CFTimeInterval) {
    guard let layer = standIn.layer, let clip = standIn.clip else { return }
    let screen = CGDisplayBounds(standIn.display)
    func origin(_ rect: Rect) -> CGPoint { CGPoint(x: rect.topLeftX - screen.minX, y: rect.topLeftY - screen.minY) }
    func bounds(_ rect: Rect) -> CGRect { CGRect(x: 0, y: 0, width: rect.width, height: rect.height) }
    func shadowPath(_ rect: Rect) -> CGPath {
        unsafe CGPath(roundedRect: bounds(rect), cornerWidth: standInCornerRadius, cornerHeight: standInCornerRadius, transform: nil)
    }
    func slide(_ animations: [CAAnimation]) -> CAAnimationGroup {
        let group = CAAnimationGroup()
        group.animations = animations
        group.duration = duration
        group.beginTime = layer.convertTime(start, from: nil)
        group.fillMode = .backwards // until it starts, where it was
        group.timingFunction = CAMediaTimingFunction(controlPoints: 0.33, 1, 0.68, 1) // ease-out cubic, like the slides
        return group
    }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer.removeAnimation(forKey: "slide")
    clip.removeAnimation(forKey: "slide")
    layer.position = origin(to)
    layer.bounds = bounds(to)
    layer.shadowPath = shadowPath(to)
    clip.bounds = bounds(to)
    layer.add(slide([
        basicAnimation("position", from: NSValue(point: origin(from))),
        basicAnimation("bounds", from: NSValue(rect: bounds(from))),
        basicAnimation("shadowPath", from: shadowPath(from)),
    ]), forKey: "slide")
    clip.add(slide([basicAnimation("bounds", from: NSValue(rect: bounds(from)))]), forKey: "slide")
    CATransaction.commit()
}

private func basicAnimation(_ keyPath: String, from: Any) -> CABasicAnimation {
    let animation = CABasicAnimation(keyPath: keyPath)
    animation.fromValue = from
    return animation
}

/// Top-left coordinates, like the window frames. The view has to be flipped, not only its layer: AppKit sets the layer's
/// isGeometryFlipped back to what the view says once it's on screen, and from a screen's second slide on the stand-ins
/// were placed from the bottom up (39 points low on the laptop, where the Dock takes more room than the menu bar).
private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

@MainActor
private func overlay(on display: CGDirectDisplayID) -> NSWindow? {
    guard let mainScreenHeight = NSScreen.screens.first?.frame.height else { return nil }
    let bounds = CGDisplayBounds(display)
    let frame = NSRect(x: bounds.minX, y: mainScreenHeight - bounds.maxY, width: bounds.width, height: bounds.height)
    if let overlay = overlays[display] {
        if overlay.frame != frame { overlay.setFrame(frame, display: false) }
        return overlay
    }
    let overlay = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
    overlay.isReleasedWhenClosed = false
    overlay.isOpaque = false
    overlay.backgroundColor = .clear
    overlay.hasShadow = false
    overlay.ignoresMouseEvents = true
    overlay.level = .normal
    overlay.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
    let view = FlippedView(frame: NSRect(origin: .zero, size: frame.size))
    view.autoresizingMask = [.width, .height]
    view.layer = CALayer()
    view.wantsLayer = true
    view.layer?.isGeometryFlipped = true
    overlay.contentView = view
    overlays[display] = overlay
    return overlay
}

/// Asks for Screen Recording permission the first time a stand-in is needed (macOS asks only once; after that it's
/// granted in System Settings).
@MainActor
private func askForScreenCaptureOnce() {
    if didAskForScreenCapture { return }
    didAskForScreenCapture = true
    if !CGPreflightScreenCaptureAccess() { _ = CGRequestScreenCaptureAccess() }
}

@MainActor
private func displayOf(_ rect: Rect) -> CGDirectDisplayID? {
    var id: CGDirectDisplayID = 0
    var count: UInt32 = 0
    return unsafe CGGetDisplaysWithPoint(rect.center.asCGPoint, 1, &id, &count) == .success && count > 0 ? id : nil
}

@MainActor
private func isOnScreen(_ id: UInt32) -> Bool {
    let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]]
    return (info?.first?[kCGWindowIsOnscreen as String] as? Bool) == true
}

// Private window server calls: a picture of one window, as its app last drew it (what yabai's animations use). About
// 20 ms, against 150 ms for ScreenCaptureKit, which also has to list every window first.
@_silgen_name("CGSMainConnectionID") private func CGSMainConnectionID() -> Int32
private typealias CaptureWindowList = @convention(c) (Int32, UnsafeMutablePointer<UInt32>, Int32, UInt32) -> Unmanaged<CFArray>?
private let captureWindow: CaptureWindowList? = {
    guard let handle = unsafe dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
          let symbol = unsafe dlsym(handle, "SLSHWCaptureWindowList")
    else { return nil }
    return unsafe unsafeBitCast(symbol, to: CaptureWindowList.self)
}()

private func captureWindowImage(_ id: UInt32) -> CGImage? {
    guard let capture = unsafe captureWindow else { return nil }
    var id = id
    let ignoreGlobalClipShape: UInt32 = 1 << 11, bestResolution: UInt32 = 1 << 8
    let images = unsafe capture(CGSMainConnectionID(), &id, 1, ignoreGlobalClipShape | bestResolution)?.takeRetainedValue() as? [CGImage]
    return images?.first
}

private extension Rect {
    /// Where a tile put it: in place, and about its size (Terminal rounds its size to whole lines and columns).
    func isRoughly(_ tile: Rect) -> Bool {
        abs(topLeftX - tile.topLeftX) <= 8 && abs(topLeftY - tile.topLeftY) <= 8 &&
            abs(width - tile.width) <= 24 && abs(height - tile.height) <= 24
    }

    func isNearly(_ other: Rect) -> Bool {
        abs(topLeftX - other.topLeftX) < 1 && abs(topLeftY - other.topLeftY) < 1 &&
            abs(width - other.width) < 1 && abs(height - other.height) < 1
    }

    func isMostly(inside bounds: CGRect) -> Bool {
        let overlap = bounds.intersection(CGRect(x: topLeftX, y: topLeftY, width: width, height: height))
        return !overlap.isNull && overlap.width * overlap.height >= 0.9 * width * height
    }
}

/// The colour along a picture's right edge, a little in from it: usually the window's background, which fills the room
/// the picture doesn't reach while the window grows. nil if it can't be read.
private func backgroundColour(of image: CGImage) -> CGColor? {
    let inset = min(image.width / 4, 12)
    let strip = CGRect(x: image.width - inset - 1, y: image.height / 4, width: 1, height: max(1, image.height / 2))
    guard let column = image.cropping(to: strip) else { return nil }
    var pixel: [UInt8] = [0, 0, 0, 0]
    let drawn: Bool = pixel.withUnsafeMutableBytes { bytes in
        guard let context = unsafe CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return false }
        context.interpolationQuality = .medium
        context.draw(column, in: CGRect(x: 0, y: 0, width: 1, height: 1)) // averages the strip
        return true
    }
    guard drawn, pixel[3] > 0 else { return nil }
    let alpha = CGFloat(pixel[3]) / 255
    return CGColor(red: CGFloat(pixel[0]) / 255 / alpha, green: CGFloat(pixel[1]) / 255 / alpha, blue: CGFloat(pixel[2]) / 255 / alpha, alpha: 1)
}
