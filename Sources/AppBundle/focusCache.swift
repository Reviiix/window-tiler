import Common

@MainActor private var lastKnownNativeFocusedWindowId: OpaqueWindowId? = nil

/// The data should flow (from nativeFocused to focused) and
///                      (from nativeFocused to lastKnownNativeFocusedWindowId)
/// Alternative names: takeFocusFromMacOs, syncFocusFromMacOs
@MainActor func updateFocusCache(_ nativeFocused: Window?) {
    if nativeFocused?.parent is MacosPopupWindowsContainer {
        return
    }
    if nativeFocused?.windowId != lastKnownNativeFocusedWindowId {
        // Frame animation patch: only remembered once focusing it worked. A window that has just been restored from
        // the Dock is still with the minimised ones on the first look and can't be focused yet; remembered anyway,
        // it was never tried again, and keyboard commands went to the window that had focus before.
        if nativeFocused?.focusWindow() != false {
            lastKnownNativeFocusedWindowId = nativeFocused?.windowId
        }
    }
    nativeFocused?.macAppUnsafe.lastFocusedNativeWindowOpaqueId = nativeFocused?.windowId
}
