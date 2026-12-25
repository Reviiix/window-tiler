// testapp <cmdfile> <logfile>: a test app whose windows can be made awkward in the ways real apps are. It is driven by
// lines appended to cmdfile and reports to logfile. Copy the binary under other names to get several "apps".
//   open [w=640 h=420 minw= minh= maxw= maxh= incw= inch= slow=<ms> late=<ms> tabs=1 like=<cgId> hideonclose=1 missmin=<n> dialog=1]
//                      -> logs "open <cgWindowId>". inc*: the size snaps to a grid (Terminal). slow: each resize takes
//                         that long to draw (a heavy app). late: a frame set from outside is only applied
//                         that much later (an app that's slow to get to its messages). tabs: joins the app's tab group.
//                         like: opens exactly on top of that window, as a JetBrains IDE opens a second project.
//                         hideonclose: the red button only hides the window, as Slack's does; 2: hides the whole app,
//                         as Unity Hub's does; 3: and the app is brought forward again 50 ms later, showing it
//                         (a press that started bringing it forward and finished late).
//                         missmin: takes no notice of the first n times it's asked to minimise (a busy Unity editor).
//                         dialog: a small one with only a close button, which macOS won't minimise.
//   close|min|unmin|fs|front <cgId>      close, minimise, un-minimise, toggle native full screen, bring to front
//   tab <cgId>                           open a new window as a tab of that one -> logs "open <newId>"
//   bubble <cgId> [count=5] [ms=500]     a link-preview bubble like a browser's (a 242x22 borderless window that says it's
//                                        a help tag) shown at the bottom left of that window count times, ms each
//   limit <cgId> [minw= minh=]           the smallest size it can go to from now on (100 if left out)
//   out|in <cgId>                        take a window off the screen without closing it, and put it back
//   hide | unhide | quit
//   busy [ms=1000]                       holds the main thread that long, as a busy Unity editor does: accessibility
//                                        gets no answer from it meanwhile
//   child <seconds>                      starts something that goes on running for that long, whether or not the app quits
//   refusequit                           from now on Quit is refused (logs "refused quit"), so the app can be watched
//                                        after Window Tiler has tried to quit it. Hiding and unhiding log "hidden"/"shown".
import AppKit
/// A borderless window that tells accessibility it's a help tag, as a browser's link-preview bubble does.
final class HelpTagWindow: NSWindow {
    override func accessibilityRole() -> NSAccessibility.Role? { .helpTag }
    override func accessibilitySubrole() -> NSAccessibility.Subrole? { .unknown }
}
var bubbleWindow: NSWindow? = nil
let cmdPath = CommandLine.arguments[1], logPath = CommandLine.arguments[2]
FileManager.default.createFile(atPath: cmdPath, contents: nil); FileManager.default.createFile(atPath: logPath, contents: nil)
func log(_ s: String) { let h = FileHandle(forWritingAtPath: logPath)!; h.seekToEndOfFile(); h.write((s + "\n").data(using: .utf8)!); h.closeFile() }

final class SlowView: NSView {
    var slowMs = 0; var label = ""
    override func draw(_ dirtyRect: NSRect) {
        if slowMs > 0 { usleep(UInt32(slowMs * 1000)) }
        NSColor.windowBackgroundColor.setFill(); bounds.fill()
        (window?.backgroundColor ?? .gray).withAlphaComponent(0.85).setFill(); bounds.insetBy(dx: 6, dy: 6).fill()
        let text = "\(label)  \(Int(bounds.width))x\(Int(bounds.height))" as NSString
        text.draw(at: NSPoint(x: 14, y: bounds.height - 30), withAttributes: [.font: NSFont.boldSystemFont(ofSize: 15), .foregroundColor: NSColor.white])
    }
}
final class LateWindow: NSWindow {
    var lateMs = 0; private var isApplyingLate = false
    // The red button only hides the window, as Electron apps (Slack) and Fork do.
    var hidesOnClose = false
    var hidesAppOnClose = false, comesBackOnClose = false
    // How many times being asked to minimise is missed, as by a busy Unity editor.
    var missedMinimises = 0
    override func miniaturize(_ sender: Any?) {
        if missedMinimises > 0 { missedMinimises -= 1; return }
        super.miniaturize(sender)
    }
    // The red button calls close() straight away (not performClose), so that's where it's caught.
    override func close() {
        if hidesAppOnClose {
            NSApp.hide(nil)
            if comesBackOnClose { DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { NSApp.activate(ignoringOtherApps: true) } }
        } else if hidesOnClose { orderOut(nil) } else { super.close() }
    }
    // A frame set through accessibility arrives here. "late" windows put it off, like a busy Chromium window.
    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        if lateMs > 0 && !isApplyingLate && !inLiveResize && isVisible {
            // What was asked for is worked out now and done later, on top of whatever the frame is by then, the way an
            // app that's slow to get to its messages does it (a late size doesn't bring the old position back).
            let now = frame
            let moves = abs(frameRect.minX - now.minX) > 0.5 || abs(frameRect.maxY - now.maxY) > 0.5
            let resizes = abs(frameRect.width - now.width) > 0.5 || abs(frameRect.height - now.height) > 0.5
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(lateMs)) { [weak self] in self?.applyLate(frameRect, moves, resizes) }
            return
        }
        super.setFrame(frameRect, display: flag)
    }
    private func applyLate(_ asked: NSRect, _ moves: Bool, _ resizes: Bool) {
        var f = frame
        if resizes { let top = f.maxY; f.size = asked.size; f.origin.y = top - asked.height }
        if moves { f.origin = NSPoint(x: asked.minX, y: asked.maxY - f.height) }
        isApplyingLate = true; super.setFrame(f, display: true); isApplyingLate = false
    }
}
final class Delegate: NSObject, NSApplicationDelegate {
    var windows: [NSWindow] = []; var offset: UInt64 = 0; var n = 0
    let colors: [NSColor] = [.systemRed, .systemGreen, .systemBlue, .systemOrange, .systemPurple, .systemTeal, .systemPink, .systemBrown]
    var refusesQuit = false
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if refusesQuit { log("refused quit"); return .terminateCancel }
        return .terminateNow
    }
    func applicationDidHide(_ notification: Notification) { log("hidden") }
    func applicationDidUnhide(_ notification: Notification) { log("shown") }
    func applicationDidFinishLaunching(_ note: Notification) {
        // ⌘W closes the front window, as in any app with a File menu.
        let menu = NSMenu(), item = NSMenuItem(), file = NSMenu(title: "File")
        file.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        item.submenu = file; menu.addItem(item); NSApp.mainMenu = menu
        Timer.scheduledTimer(withTimeInterval: 0.01, repeats: true) { [weak self] _ in self?.poll() }
        log("ready \(ProcessInfo.processInfo.processIdentifier)")
    }
    func find(_ p: [Substring]) -> NSWindow? { p.dropFirst().first.flatMap { Int($0) }.flatMap { id in windows.first { $0.windowNumber == id } } }
    func make(_ o: [String: Int]) -> NSWindow {
        let w = LateWindow(contentRect: NSRect(x: 300 + (n % 8) * 30, y: 300 - (n % 8) * 30, width: o["w"] ?? 640, height: o["h"] ?? 420),
                           styleMask: o["dialog"] == 1 ? [.titled, .closable] : [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false; w.title = "\(ProcessInfo.processInfo.processName) \(n)"; w.backgroundColor = colors[n % colors.count]
        w.lateMs = o["late"] ?? 0
        w.hidesOnClose = o["hideonclose"] == 1
        w.missedMinimises = o["missmin"] ?? 0
        w.hidesAppOnClose = (o["hideonclose"] ?? 0) >= 2
        w.comesBackOnClose = o["hideonclose"] == 3
        w.tabbingMode = o["tabs"] == 1 ? .preferred : .disallowed
        if o["tabs"] == 1 { w.tabbingIdentifier = "testapp" }
        if o["minw"] != nil || o["minh"] != nil { w.contentMinSize = NSSize(width: o["minw"] ?? 100, height: o["minh"] ?? 100) }
        if o["maxw"] != nil || o["maxh"] != nil { w.contentMaxSize = NSSize(width: o["maxw"] ?? 10000, height: o["maxh"] ?? 10000) }
        if o["incw"] != nil || o["inch"] != nil { w.contentResizeIncrements = NSSize(width: o["incw"] ?? 1, height: o["inch"] ?? 1) }
        let v = SlowView(frame: .zero); v.slowMs = o["slow"] ?? 0
        v.label = w.title + o.filter { $0.key != "w" && $0.key != "h" }.sorted { $0.key < $1.key }.map { " \($0.key)=\($0.value)" }.joined()
        w.contentView = v; n += 1
        if let id = o["like"], let other = windows.first(where: { $0.windowNumber == id }) { w.setFrame(other.frame, display: false) }
        windows.append(w)
        return w
    }
    func poll() {
        guard let h = FileHandle(forReadingAtPath: cmdPath) else { return }
        h.seek(toFileOffset: offset); let data = h.readDataToEndOfFile(); h.closeFile()
        guard !data.isEmpty, let text = String(data: data, encoding: .utf8), text.hasSuffix("\n") else { return }
        offset += UInt64(data.count)
        for line in text.split(separator: "\n") {
            let p = line.split(separator: " ")
            var o: [String: Int] = [:]
            for kv in p.dropFirst() { let s = kv.split(separator: "="); if s.count == 2, let v = Int(s[1]) { o[String(s[0])] = v } }
            switch p.first {
                case "open":
                    let w = make(o); w.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true); log("open \(w.windowNumber)")
                case "tab":
                    guard let host = find(p) else { log("fail tab"); break }
                    let w = make(["tabs": 1]); host.addTabbedWindow(w, ordered: .above); w.makeKeyAndOrderFront(nil); log("open \(w.windowNumber)")
                case "close":
                    if let w = find(p) { let id = w.windowNumber; w.close(); windows.removeAll { $0 === w }; log("closed \(id)") }
                case "limit": find(p)?.contentMinSize = NSSize(width: o["minw"] ?? 100, height: o["minh"] ?? 100); log("did limit")
                case "min": find(p)?.miniaturize(nil); log("did min")
                case "unmin": find(p)?.deminiaturize(nil); log("did unmin")
                case "fs": find(p)?.toggleFullScreen(nil); log("did fs")
                case "front": find(p)?.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true); log("did front")
                case "bubble":
                    if let host = find(p) {
                        let parts = line.split(separator: " ").map(String.init)
                        let count = parts.count > 2 ? Int(parts[2]) ?? 5 : 5, ms = parts.count > 3 ? Int(parts[3]) ?? 500 : 500
                        let bubble = bubbleWindow ?? HelpTagWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
                        bubbleWindow = bubble; bubble.isReleasedWhenClosed = false; bubble.backgroundColor = .darkGray
                        bubble.setFrame(NSRect(x: host.frame.minX + 4, y: host.frame.minY + 4, width: 242, height: 22), display: true)
                        log("bubble \(bubble.windowNumber)")
                        for i in 0..<count {
                            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(i * ms * 2)) { bubble.orderFront(nil) }
                            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(i * ms * 2 + ms)) { bubble.orderOut(nil) }
                        }
                    }
                case "out": find(p)?.orderOut(nil); log("did out")
                case "in": find(p)?.orderFront(nil); log("did in")
                case "hide": NSApp.hide(nil); log("did hide")
                case "unhide": NSApp.unhide(nil); NSApp.activate(ignoringOtherApps: true); log("did unhide")
                case "busy": usleep(UInt32((p.dropFirst().first.flatMap { Int($0) } ?? 1000) * 1000)); log("was busy")
                case "child":
                    let child = Process(); child.executableURL = URL(fileURLWithPath: "/bin/sleep")
                    child.arguments = [String(p.last ?? "10")]; try? child.run(); log("did child")
                case "refusequit": refusesQuit = true; log("did refusequit")
                case "quit": refusesQuit = false; NSApp.terminate(nil)
                default: break
            }
        }
    }
}
let app = NSApplication.shared; app.setActivationPolicy(.regular)
let d = Delegate(); app.delegate = d; app.run()
