extension MonitorInfo {
    @MainActor
    var visibleRectPaddedByOuterGaps: Rect {
        let topLeft = visibleRect.topLeftCorner
        let gaps = ResolvedGaps(gaps: config.gaps, monitor: self)
        return Rect(
            topLeftX: topLeft.x + gaps.outer.left.toDouble(),
            topLeftY: topLeft.y + gaps.outer.top.toDouble(),
            width: visibleRect.width - gaps.outer.left.toDouble() - gaps.outer.right.toDouble(),
            height: visibleRect.height - gaps.outer.top.toDouble() - gaps.outer.bottom.toDouble(),
        )
    }

    var monitorId_oneBased: Int? {
        let sorted = globalSortedMonitorInfos
        let origin = self.rect.topLeftCorner
        return sorted.firstIndex { $0.rect.topLeftCorner == origin }.map { $0 + 1 }
    }

    /// Whether the Dock is showing on this screen: its usable room stops short of its bottom, left or right edge (the
    /// menu bar only takes the top; a hidden Dock still keeps a few points).
    var hasDock: Bool {
        visibleRect.maxY < rect.maxY - 0.5 || visibleRect.minX > rect.minX + 0.5 || visibleRect.maxX < rect.maxX - 0.5
    }
}

/// What the menu bar and the Dock badges call each of `sorted` (globalSortedMonitorInfos), in that order: "M" for the
/// screen with the Dock, where new windows open, and the others numbered 1, 2... left to right without it, so three
/// screens with the Dock on the middle one are "1", "M", "2". With the Dock out of sight on every screen (a macOS full
/// screen Space), the main screen is "M". (The command line still numbers every screen by position: `focus-monitor 2`.)
func screenLabels(_ sorted: [MonitorInfo]) -> [String] {
    let dock = sorted.firstIndex(where: \.hasDock) ?? sorted.firstIndex(where: \.isMain)
    var next = 0
    return sorted.indices.map { index in
        if index == dock { return "M" }
        next += 1
        return String(next)
    }
}
