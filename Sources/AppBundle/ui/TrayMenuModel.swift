import AppKit
import Common

public final class TrayMenuModel: ObservableObject {
    @MainActor public static let shared = TrayMenuModel()

    private init() {}

    @Published var trayText: String = ""
    @Published var trayItems: [TrayItem] = []
    /// Is "layouting" enabled
    @Published var isEnabled: Bool = true
    @Published var workspaces: [WorkspaceViewModel] = []
    @Published var experimentalUISettings: ExperimentalUISettings = ExperimentalUISettings()
    @Published var sponsorshipMessage: String = sponsorshipPrompts.randomElement().orDie()
    @Published var lastReloadConfigContainedWarnings: Bool = false
    @Published var axPermissionStatus: AxPermissionStatus = .waitingWithPrompt {
        didSet { axPermissionStatusPoll?.cancel() }
    }
    /// The wait before the permission is looked at again, cut short when the menu item asks for the prompt.
    var axPermissionStatusPoll: Task<Void, Never>? = nil
}

enum AxPermissionStatus: Equatable {
    case granted
    case waiting
    case waitingWithPrompt
}

@MainActor func updateTrayText() {
    let sortedMonitors = globalSortedMonitorInfos
    let focus = globalFocus
    // Frame animation patch: workspaces aren't used in this setup (each screen keeps the one it has), so the menu bar
    // shows the screens themselves, left to right: "M" for the one with the Dock, the others numbered (screenLabels).
    // There is never an item that isn't a screen, whatever its workspace happens to be called.
    let screens: [(number: String, workspace: Workspace)] = zip(screenLabels(sortedMonitors), sortedMonitors).map { ($0, $1.visibleWorkspace) }
    // Frame animation patch: each is set only if it's different. SwiftUI takes an equal value for a change too, and drew the
    // menu bar item and built its menu again after every refresh.
    let trayText = (activeMode?.takeIf { $0 != mainModeId }?.first.map { "(\($0.uppercased())) " } ?? "") +
        screens
        .map {
            let hasFullscreenWindows = $0.workspace.allLeafWindowsRecursive.contains { $0.isFullscreen }
            let name = hasFullscreenWindows ? "[\($0.number)]" : $0.number
            return ($0.workspace == focus.workspace && screens.count > 1 ? "*" : "") + name
        }
        .joined(separator: " │ ")
    let workspaces = screens.map { screen in
        let apps = screen.workspace.allLeafWindowsRecursive.map { $0.app.name?.takeIf { !$0.isEmpty } }.filterNotNil().toSet()
        let dash = " - "
        let suffix = apps.isEmpty
            ? dash + screen.workspace.workspaceMonitorInfo.name
            : dash + apps.sorted().joinTruncating(separator: ", ", length: 25)
        return WorkspaceViewModel(
            name: screen.number,
            workspaceName: screen.workspace.name,
            suffix: suffix,
            isFocused: focus.workspace == screen.workspace,
            isEffectivelyEmpty: screen.workspace.isEffectivelyEmpty,
            isVisible: true,
            hasFullscreenWindows: screen.workspace.allLeafWindowsRecursive.contains { $0.isFullscreen },
        )
    }
    var items = screens.map {
        TrayItem(
            type: .workspace,
            name: $0.number,
            isActive: $0.workspace == focus.workspace,
            hasFullscreenWindows: $0.workspace.allLeafWindowsRecursive.contains { $0.isFullscreen },
        )
    }
    let mode = activeMode?.takeIf { $0 != mainModeId }?.first.map {
        TrayItem(type: .mode, name: $0.uppercased(), isActive: true, hasFullscreenWindows: false)
    }
    if let mode {
        items.insert(mode, at: 0)
    }
    let model = TrayMenuModel.shared
    if model.trayText != trayText { model.trayText = trayText }
    if model.workspaces != workspaces { model.workspaces = workspaces }
    if model.trayItems != items { model.trayItems = items }
}

struct WorkspaceViewModel: Hashable {
    /// What's shown: the screen's number (frame animation patch).
    let name: String
    /// The workspace on that screen.
    let workspaceName: String
    let suffix: String
    let isFocused: Bool
    let isEffectivelyEmpty: Bool
    let isVisible: Bool
    let hasFullscreenWindows: Bool
}

enum TrayItemType: String, Hashable {
    case mode
    case workspace
}

private let validLetters = "A" ... "Z"

struct TrayItem: Hashable, Identifiable {
    let type: TrayItemType
    let name: String
    let isActive: Bool
    let hasFullscreenWindows: Bool
    var systemImageName: String? {
        // System image type is only valid for numbers 0 to 50 and single capital char workspace name
        switch Int(name) {
            case let number?: if !(0 ... 50).contains(number) { return nil }
            case nil where name.count == 1: if !validLetters.contains(name) { return nil }
            default: return nil
        }
        let lowercasedName = name.lowercased()
        return switch type {
            case .mode: "\(lowercasedName).circle"
            case .workspace where isActive: "\(lowercasedName).square.fill"
            case .workspace: "\(lowercasedName).square"
        }
    }
    var id: String {
        return type.rawValue + name
    }
}
