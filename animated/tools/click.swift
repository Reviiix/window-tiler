// click x y | key <keycode>: synthetic left click or key press
import CoreGraphics; import Foundation
let a = CommandLine.arguments
if a[1] == "key" { let k = CGKeyCode(UInt16(a[2])!); CGEvent(keyboardEventSource: nil, virtualKey: k, keyDown: true)?.post(tap: .cghidEventTap); usleep(40_000); CGEvent(keyboardEventSource: nil, virtualKey: k, keyDown: false)?.post(tap: .cghidEventTap); exit(0) }
let p = CGPoint(x: Double(a[1])!, y: Double(a[2])!)
func post(_ t: CGEventType) { CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap) }
post(.mouseMoved); usleep(80_000); post(.leftMouseDown); usleep(60_000); post(.leftMouseUp)
// (See drag.swift: a release posted just before the process ends can be lost.)
usleep(120_000)
if CGEventSource.buttonState(.combinedSessionState, button: .left) { post(.leftMouseUp); usleep(120_000) }
