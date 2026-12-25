import AppKit
import Common

// ---------- Frame animation patch: a video in a window of its own ----------
// The Windowed extension for Brave and Chrome turns a page's full screen button into one that moves the tab to a bare
// window: a title bar and the video, no tabs or address bar. Alone on its screen, such a window is as near to full
// screen as a window gets, so it's given the whole of it, without the gaps round the edge. Beside another window it has
// the usual gaps.

extension Workspace {
    @MainActor
    var isVideoAlone: Bool { rootTilingContainer.allInhabitedLeafWindowsRecursive.singleOrNil()?.isVideoWindow == true }

    /// The room for its tiles: the screen without the outer gaps, or all of it for a video window that's alone there.
    @MainActor
    var tilingRect: Rect { isVideoAlone ? workspaceMonitorInfo.visibleRect : workspaceMonitorInfo.visibleRectPaddedByOuterGaps }
}

extension AXUIElement {
    /// Whether this Brave or Chrome window is a bare one showing a web page. nil if it can't be told yet: its page has no
    /// address so far, or the browser didn't answer in time. A window stays what it was opened as, so once is enough.
    func isBareWebWindow() -> Bool? {
        let (title, address) = getMultiple(Ax.titleElementAttr, Ax.documentAttr)
        guard case .succ(let address) = address else { return nil }
        if case .timeout = title { return nil }
        // The toolbar is only looked for if the rest fits: it takes a question for each element round the page.
        guard AppBundle.isBareWebWindow(hasTitleElement: title.valueOrNil != nil, address: address, hasToolbar: false) else { return false }
        return hasToolbar().map { !$0 }
    }

    /// Whether the browser shows any controls of its own round the page. nil if it didn't answer in time.
    private func hasToolbar(depth: Int = 0) -> Bool? {
        guard depth < 9 else { return false }
        let children = getIndividual(Ax.childrenAttr)
        if case .timeout = children { return nil }
        for child in children.valueOrNil ?? [] {
            let role = child.getIndividual(Ax.roleAttr)
            if case .timeout = role { return nil }
            switch role.valueOrNil {
                case kAXToolbarRole, kAXTextFieldRole: return true
                case "AXWebArea": continue // the page itself
                default:
                    let found = child.hasToolbar(depth: depth + 1)
                    if found != false { return found }
            }
        }
        return false
    }
}

/// A browser window with tabs, or an installed web app's, draws its own title bar, so it has no title element. One that
/// a page opened (to sign in) has one, but an address bar too. An extension's own window (a password manager's) shows a
/// page of the extension, not of the web.
func isBareWebWindow(hasTitleElement: Bool, address: String, hasToolbar: Bool) -> Bool {
    hasTitleElement && !hasToolbar && (address.hasPrefix("https://") || address.hasPrefix("http://"))
}
