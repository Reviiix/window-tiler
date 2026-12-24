// click x y [count] [cmd] | key <keycode> [cmd]: synthetic left click (a double-click with count 2, a command-click with cmd) or key press (with ⌘).
// With CLICK_AWAY set, the mouse is moved away the moment the button is let go, as a hand on its way elsewhere does.
import CoreGraphics; import Foundation
let a = CommandLine.arguments
if a[1] == "key" { 
    let k = CGKeyCode(UInt16(a[2])!), flags: CGEventFlags = a.count > 3 && a[3] == "cmd" ? .maskCommand : []
    for down in [true, false] {
        let e = CGEvent(keyboardEventSource: nil, virtualKey: k, keyDown: down); if !flags.isEmpty { e?.flags = flags }
        e?.post(tap: .cghidEventTap); usleep(40_000)
    }
    exit(0)
}
let p = CGPoint(x: Double(a[1])!, y: Double(a[2])!)
func post(_ t: CGEventType) { CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap) }
let count = a.count > 3 ? Int(a[3])! : 1
// With cmd, the command key is held down around the clicks as a hand would, not only flagged on them: what the click
// sets off may look at the keys held at the time.
let cmd = a.count > 4 && a[4] == "cmd"
func commandKey(_ down: Bool) {
    let e = CGEvent(keyboardEventSource: nil, virtualKey: 55, keyDown: down); e?.flags = down ? .maskCommand : []; e?.post(tap: .cghidEventTap)
}
func post(_ t: CGEventType, clickState: Int) {
    let e = CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: p, mouseButton: .left)
    if cmd { e?.flags = .maskCommand }
    e?.setIntegerValueField(.mouseEventClickState, value: Int64(clickState)); e?.post(tap: .cghidEventTap)
}
post(.mouseMoved); usleep(80_000)
if cmd { commandKey(true); usleep(60_000) }
for i in 1...count { post(.leftMouseDown, clickState: i); usleep(50_000); post(.leftMouseUp, clickState: i); if i < count { usleep(90_000) } }
if ProcessInfo.processInfo.environment["CLICK_AWAY"] != nil {
    for i in 1...6 { CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: p.x + Double(i * 40), y: p.y + Double(i * 30)), mouseButton: .left)?.post(tap: .cghidEventTap) }
}
if cmd { usleep(150_000); commandKey(false) }
// (See drag.swift: a release posted just before the process ends can be lost.)
usleep(120_000)
if CGEventSource.buttonState(.combinedSessionState, button: .left) { post(.leftMouseUp); usleep(120_000) }
