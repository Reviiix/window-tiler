// drag x1 y1 x2 y2 durationMs [holdEndMs]: synthetic left-button drag in global top-left coordinates
import CoreGraphics; import Foundation
let a = CommandLine.arguments.dropFirst().map { Double($0)! }
let (x1, y1, x2, y2, dur) = (a[0], a[1], a[2], a[3], a[4] / 1000); let hold = a.count > 5 ? a[5] / 1000 : 0.1
func post(_ t: CGEventType, _ x: Double, _ y: Double) { CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: CGPoint(x: x, y: y), mouseButton: .left)?.post(tap: .cghidEventTap) }
post(.mouseMoved, x1, y1); usleep(100_000); post(.leftMouseDown, x1, y1); usleep(250_000)
let steps = max(2, Int(dur * 120))
for i in 1...steps { let t = Double(i) / Double(steps); post(.leftMouseDragged, x1 + (x2 - x1) * t, y1 + (y2 - y1) * t); usleep(UInt32(dur / Double(steps) * 1e6)) }
usleep(UInt32(hold * 1e6)); post(.leftMouseUp, x2, y2)
// A release posted just before the process ends is sometimes lost, and the button then stays down for everything that
// asks (Window Tiler holds off new windows and layout while it is): wait for it to land, and post it again if it didn't.
usleep(120_000)
if CGEventSource.buttonState(.combinedSessionState, button: .left) { post(.leftMouseUp, x2, y2); usleep(120_000) }
