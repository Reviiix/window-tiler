// click x y [count] | key <keycode>: synthetic left click (a double-click with count 2) or key press
import CoreGraphics; import Foundation
let a = CommandLine.arguments
if a[1] == "key" { let k = CGKeyCode(UInt16(a[2])!); CGEvent(keyboardEventSource: nil, virtualKey: k, keyDown: true)?.post(tap: .cghidEventTap); usleep(40_000); CGEvent(keyboardEventSource: nil, virtualKey: k, keyDown: false)?.post(tap: .cghidEventTap); exit(0) }
let p = CGPoint(x: Double(a[1])!, y: Double(a[2])!)
func post(_ t: CGEventType) { CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap) }
let count = a.count > 3 ? Int(a[3])! : 1
func post(_ t: CGEventType, clickState: Int) {
    let e = CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: p, mouseButton: .left)
    e?.setIntegerValueField(.mouseEventClickState, value: Int64(clickState)); e?.post(tap: .cghidEventTap)
}
post(.mouseMoved); usleep(80_000)
for i in 1...count { post(.leftMouseDown, clickState: i); usleep(50_000); post(.leftMouseUp, clickState: i); if i < count { usleep(90_000) } }
// (See drag.swift: a release posted just before the process ends can be lost.)
usleep(120_000)
if CGEventSource.buttonState(.combinedSessionState, button: .left) { post(.leftMouseUp); usleep(120_000) }
