public let stableAeroSpaceAppId: String = "local.window-tiler"
#if DEBUG
    public let aeroSpaceAppId: String = "local.window-tiler.debug"
    public let aeroSpaceAppName: String = "Window Tiler-Debug"
#else
    public let aeroSpaceAppId: String = stableAeroSpaceAppId
    public let aeroSpaceAppName: String = "Window Tiler"
#endif
