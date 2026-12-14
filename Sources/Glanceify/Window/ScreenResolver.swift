import AppKit
import ColorSync

nonisolated struct ScreenInfo {
    let displayID: CGDirectDisplayID
    /// Stable across reboots and re-plugging, unlike the display ID.
    let uuid: String
    let isBuiltin: Bool
    let name: String
}

/// Chooses the screen the dashboard lives on.
enum ScreenResolver {
    static func info(for screen: NSScreen) -> ScreenInfo? {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
        let displayID = CGDirectDisplayID(number.uint32Value)
        var uuid = ""
        if let cfUUID = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue() {
            uuid = CFUUIDCreateString(nil, cfUUID) as String
        }
        return ScreenInfo(
            displayID: displayID,
            uuid: uuid,
            isBuiltin: CGDisplayIsBuiltin(displayID) != 0,
            name: screen.localizedName
        )
    }

    static func allScreens() -> [(screen: NSScreen, info: ScreenInfo)] {
        NSScreen.screens.compactMap { screen in info(for: screen).map { (screen, $0) } }
    }

    /// The configured screen, or nil when the dashboard should stay hidden: the target is not
    /// connected (lid closed, monitor unplugged) or it is the only display and that is not allowed.
    static func target(for display: AppConfig.Display) -> NSScreen? {
        let screens = allScreens()
        let match = display.target == "builtin"
            ? screens.first { $0.info.isBuiltin }
            : screens.first { $0.info.uuid.caseInsensitiveCompare(display.target) == .orderedSame }
        guard let match else { return nil }
        if screens.count == 1 && !display.showWhenOnlyDisplay { return nil }
        return match.screen
    }
}
