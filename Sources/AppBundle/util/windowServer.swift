import CoreGraphics

// ---------- Frame animation patch: a window server connection of Window Tiler's own for questions ----------
// Asking the window server about windows on the connection every app has (CGSMainConnectionID, and the public
// CGWindowList calls, which always use it) first waits for Window Tiler's own drawing to reach the window server,
// holding the connection while it waits. Asked off the main thread while the main thread draws (a stand-in sliding,
// a Dock badge moving), the two held each other up for half a second, with every animation and badge stuck. Questions
// asked on a connection of their own don't wait for any drawing, from any thread. (The public CGWindowList calls
// can't be pointed at it: off the main thread, use these instead.)

/// A second connection to the window server, for questions only. The main one if it can't be had.
let windowServerConnection: Int32 = {
    var cid: Int32 = 0
    return unsafe CGSNewConnection(0, &cid) == 0 && cid != 0 ? cid : CGSMainConnectionID()
}()

/// Where the window server has a window right now, without asking its app (about 15 microseconds; a write to the app
/// is milliseconds and makes it lay out again). nil if the window is gone.
func windowServerRect(_ id: UInt32) -> Rect? {
    var bounds = CGRect.zero
    guard unsafe CGSGetWindowBounds(windowServerConnection, id, &bounds) == 0, bounds.width > 0, bounds.height > 0 else { return nil }
    return Rect(topLeftX: bounds.minX, topLeftY: bounds.minY, width: bounds.width, height: bounds.height)
}

/// A window's level (CGWindowList's kCGWindowLayer): 0 for an ordinary window. nil if the window is gone.
func windowServerLevel(_ id: UInt32) -> Int? {
    var level: Int32 = 0
    return unsafe CGSGetWindowLevel(windowServerConnection, id, &level) == 0 ? Int(level) : nil
}

/// Whether a window is ordered in, as CGWindowList's on-screen windows are: not minimised, closed or hidden by its app
/// (it may still be on a Space that isn't showing). nil if the window server won't say.
func isWindowServerOrderedIn(_ id: UInt32) -> Bool? {
    var isOrderedIn: UInt8 = 0
    return unsafe CGSWindowIsOrderedIn(windowServerConnection, id, &isOrderedIn) == 0 ? isOrderedIn != 0 : nil
}

/// The Spaces a window is on: none for a background tab of a macOS tab group.
func windowServerSpaces(_ id: UInt32) -> [Int] {
    unsafe (CGSCopySpacesForWindows(windowServerConnection, 7, [id] as CFArray)?.takeRetainedValue() as? [Int]) ?? []
}

/// The Space each display is showing (one for all of them unless "Displays have separate Spaces" is on).
func windowServerShownSpaces() -> Set<Int> {
    let managed = unsafe (CGSCopyManagedDisplaySpaces(windowServerConnection)?.takeRetainedValue() as? [[String: Any]]) ?? []
    let shown = Set(managed.compactMap { ($0["Current Space"] as? [String: Any])?["id64"] as? Int })
    return shown.isEmpty ? [CGSGetActiveSpace(windowServerConnection)] : shown
}

@_silgen_name("CGSMainConnectionID") private func CGSMainConnectionID() -> Int32
@_silgen_name("CGSNewConnection") private func CGSNewConnection(_ zero: Int32, _ cid: UnsafeMutablePointer<Int32>) -> Int32
@_silgen_name("CGSGetActiveSpace") private func CGSGetActiveSpace(_ cid: Int32) -> Int
@_silgen_name("CGSCopyManagedDisplaySpaces") private func CGSCopyManagedDisplaySpaces(_ cid: Int32) -> Unmanaged<CFArray>?
@_silgen_name("CGSCopySpacesForWindows") private func CGSCopySpacesForWindows(_ cid: Int32, _ mask: Int32, _ wids: CFArray) -> Unmanaged<CFArray>?
@_silgen_name("CGSGetWindowBounds") private func CGSGetWindowBounds(_ cid: Int32, _ wid: UInt32, _ rect: UnsafeMutablePointer<CGRect>) -> Int32
@_silgen_name("CGSGetWindowLevel") private func CGSGetWindowLevel(_ cid: Int32, _ wid: UInt32, _ level: UnsafeMutablePointer<Int32>) -> Int32
@_silgen_name("CGSWindowIsOrderedIn") private func CGSWindowIsOrderedIn(_ cid: Int32, _ wid: UInt32, _ isOrderedIn: UnsafeMutablePointer<UInt8>) -> Int32
