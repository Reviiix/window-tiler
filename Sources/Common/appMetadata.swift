public let stableWindowTilerAppId: String = "local.window-tiler"
#if DEBUG
    public let windowTilerAppId: String = "local.window-tiler.debug"
    public let windowTilerAppName: String = "Window Tiler-Debug"
#else
    public let windowTilerAppId: String = stableWindowTilerAppId
    public let windowTilerAppName: String = "Window Tiler"
#endif
