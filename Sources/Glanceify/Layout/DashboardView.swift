import AppKit
import SwiftUI
import QuartzCore

/// Hosts the full-screen Liquid Glass detail modal above all widgets, passing events through
/// whenever no detail view is open.
private final class DetailOverlayHostView: NSHostingView<AnyView> {
    nonisolated(unsafe) private var keyMonitor: Any?
    nonisolated(unsafe) private var openObserver: NSObjectProtocol?
    private var pendingHideWork: DispatchWorkItem?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard DetailOverlayStore.shared.isOpen else { return nil }
        return super.hitTest(point)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        if let openObserver {
            NotificationCenter.default.removeObserver(openObserver)
            self.openObserver = nil
        }
        guard window != nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let window = self.window, event.window === window, DetailOverlayStore.shared.isOpen else {
                return event
            }
            if event.keyCode == 53 { // Esc
                DetailOverlayStore.shared.close()
                return nil
            }
            return event
        }
        openObserver = NotificationCenter.default.addObserver(
            forName: DetailOverlayStore.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let isOpenHint = note.object as? Bool
            MainActor.assumeIsolated {
                guard let self else { return }
                let open = isOpenHint ?? DetailOverlayStore.shared.isOpen
                self.pendingHideWork?.cancel()
                self.pendingHideWork = nil
                if open {
                    self.isHidden = false
                    if let window = self.window {
                        window.level = .floating
                        NSApp.activate(ignoringOtherApps: true)
                        window.makeKeyAndOrderFront(nil)
                    }
                } else {
                    if let window = self.window {
                        window.level = DashboardWindow.desktopLevel
                    }
                    let work = DispatchWorkItem { [weak self] in
                        MainActor.assumeIsolated {
                            guard let self, !DetailOverlayStore.shared.isOpen else { return }
                            self.isHidden = true
                        }
                    }
                    self.pendingHideWork = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.16, execute: work)
                }
            }
        }
    }

    deinit {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        if let openObserver { NotificationCenter.default.removeObserver(openObserver) }
    }
}

/// Root view of the dashboard window: places one `WidgetHostView` per widget according to the
/// active template and animates between templates as a single continuous move.
final class DashboardView: NSView {
    private var hosts: [WidgetKind: WidgetHostView] = [:]
    private let detailOverlay = DetailOverlayHostView(rootView: AnyView(DetailModalOverlay().ignoresSafeArea()))
    private(set) var template: LayoutTemplate?
    private var lastLayoutSize: CGSize = .zero
    private var noticeLabel: NSTextField?
    let background = GenerativeBackground()
    var safeTop: CGFloat = 0 {
        didSet {
            guard safeTop != oldValue else { return }
            lastLayoutSize = .zero
            needsLayout = true
        }
    }
    var notchRect: CGRect = .zero {
        didSet {
            guard notchRect != oldValue else { return }
            lastLayoutSize = .zero
            needsLayout = true
        }
    }
    private let notchBand = CAGradientLayer()
    /// Whether the pointer is over the visible part of the dashboard (not over a window above it).
    private(set) var pointerInside = false
    var onPointerChange: (() -> Void)?
    private var pointerArea: NSTrackingArea?

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let pointerArea { removeTrackingArea(pointerArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        pointerArea = area
    }

    override func mouseEntered(with event: NSEvent) { setPointerInside(true) }
    override func mouseExited(with event: NSEvent) { setPointerInside(false) }

    private func setPointerInside(_ inside: Bool) {
        guard inside != pointerInside else { return }
        pointerInside = inside
        onPointerChange?()
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.addSublayer(background.root)
        detailOverlay.sizingOptions = []
        detailOverlay.autoresizingMask = []
        detailOverlay.wantsLayer = true
        detailOverlay.layer?.zPosition = 500
        detailOverlay.isHidden = !DetailOverlayStore.shared.isOpen
        addSubview(detailOverlay)
        DetailOverlayStore.resolveWidgetOffset = { [weak self] kind in
            guard let self, let frame = self.hosts[kind]?.frame else { return .zero }
            return CGSize(width: frame.midX - self.bounds.midX, height: frame.midY - self.bounds.midY)
        }
        applyStyle()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func applyStyle() {
        // A light tinted dim over the wallpaper so the cards stand out from it.
        let state = AppState.shared
        layer?.backgroundColor = isRevealed ? .clear : state.palette.background.opacity(state.config.appearance.tintIntensity).cgColor
        hosts.values.forEach { $0.applyStyle() }
        configureBackground()
    }

    private func configureBackground() {
        let state = AppState.shared
        let settings = state.config.appearance.background
        background.configure(
            bounds: bounds, kind: template?.background?.kind ?? "grid", style: settings.style,
            palette: state.palette, fps: settings.fps * (state.ecoMode ? 0.5 : 1), reduced: state.reducedMotion
        )
    }

    func show(_ template: LayoutTemplate, animated: Bool) {
        self.template = template
        lastLayoutSize = bounds.size
        configureBackground()
        let state = AppState.shared
        let areas = LayoutEngine.resolve(
            template, in: bounds, safeTop: safeTop, notchRect: notchRect, pinned: state.config.layout.pinnedWidgets
        )
        let reduced = state.reducedMotion
        let distance = Motion.enterDistance * CGFloat(state.motionIntensity)

        var order = 0
        let enabled = Set(state.config.widgets.enabled)
        for kind in WidgetKind.allCases {
            guard let area = areas[kind], kind == .clock || enabled.contains(kind.rawValue) else {
                if let host = hosts.removeValue(forKey: kind) {
                    if animated { host.exit(distance: distance) } else { host.removeFromSuperview() }
                }
                continue
            }
            let delay = animated && !reduced ? Motion.staggerDelay(order) : 0
            if let host = hosts[kind] {
                if animated && reduced {
                    host.place(area, spring: nil, delay: 0)
                    host.fadeIn()
                } else {
                    host.place(area, spring: animated ? Motion.springSoft : nil, delay: delay)
                }
            } else {
                let host = WidgetHostView(kind: kind)
                addSubview(host, positioned: .below, relativeTo: detailOverlay)
                hosts[kind] = host
                host.place(area, spring: nil, delay: 0)
                if animated && !isRevealed {
                    if reduced { host.fadeIn() } else { host.enter(delay: delay, distance: distance) }
                }
            }
            order += 1
        }
        detailOverlay.frame = bounds
        // `place` puts every card back on screen; while the desktop is revealed they stay out.
        if isRevealed { applyRevealTransforms(animated: false) }
    }

    // MARK: Reveal desktop

    /// Widgets pushed out to the screen corners so the desktop underneath can be clicked,
    /// like macOS does with app windows when you click the wallpaper.
    private(set) var isRevealed = false
    nonisolated(unsafe) private var revealMonitors: [Any] = []
    nonisolated(unsafe) private var appActivationObserver: NSObjectProtocol?
    /// Whether this reveal also sent the app windows away (macOS "Show Desktop").
    private var hidAppWindows = false

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if isRevealed {
            if peekingHost(at: point) != nil {
                setRevealed(false)
                // Bring the app windows back too. Activating the dashboard with this click often
                // makes macOS bring them back by itself, and toggling then would send them away
                // again, so only ask once they have had time to return and have not.
                if hidAppWindows {
                    hidAppWindows = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                        MainActor.assumeIsolated {
                            guard let self, !self.isRevealed, !SystemDesktop.appWindowsOnScreen else { return }
                            SystemDesktop.toggleShowDesktop()
                        }
                    }
                }
            }
            return
        }
        // Only the bare background: a click that a card did not handle can bubble up here.
        guard !DetailOverlayStore.shared.isOpen, !hosts.values.contains(where: { $0.frame.contains(point) }) else {
            super.mouseDown(with: event)
            return
        }
        setRevealed(true)
        // The dashboard covers the wallpaper, so macOS never sees this click: do what it would
        // have done and move the app windows aside as well.
        hidAppWindows = SystemDesktop.appWindowsOnScreen
        if hidAppWindows { SystemDesktop.toggleShowDesktop() }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard isRevealed else { return super.hitTest(point) }
        // Only the corners of the cards still on screen take clicks (they bring the dashboard back).
        let local = superview.map { convert(point, from: $0) } ?? point
        return peekingHost(at: local) != nil ? self : nil
    }

    func setRevealed(_ revealed: Bool) {
        guard revealed != isRevealed, let layer else { return }
        isRevealed = revealed
        Diagnostics.log("reveal desktop \(revealed)")
        applyRevealTransforms(animated: true)

        let duration = AppState.shared.reducedMotion ? Motion.micro : Motion.page
        let tint = revealed ? CGColor.clear : AppState.shared.palette.background.opacity(AppState.shared.config.appearance.tintIntensity).cgColor
        layer.add(Motion.caBasic("backgroundColor", from: layer.presentation()?.backgroundColor ?? layer.backgroundColor, to: tint, duration: duration, curve: Motion.easeInOut), forKey: "reveal.tint")
        layer.backgroundColor = tint
        for faded in [background.root, notchBand] {
            let opacity: Float = revealed ? 0 : 1
            faded.add(Motion.caBasic("opacity", from: faded.presentation()?.opacity ?? faded.opacity, to: opacity, duration: duration, curve: Motion.easeInOut), forKey: "reveal.opacity")
            faded.opacity = opacity
        }

        revealMonitors.forEach(NSEvent.removeMonitor)
        revealMonitors = []
        if revealed {
            // The window lets clicks through to the desktop except over a card's corner. Hit
            // testing alone cannot do that (the window would still swallow the click), so the
            // window ignores the mouse and the pointer position switches it back on.
            let moved: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged]
            if let global = NSEvent.addGlobalMonitorForEvents(matching: moved, handler: { [weak self] _ in
                MainActor.assumeIsolated { self?.revealPointerMoved() }
            }) { revealMonitors.append(global) }
            if let local = NSEvent.addLocalMonitorForEvents(matching: moved, handler: { [weak self] event in
                self?.revealPointerMoved()
                return event
            }) { revealMonitors.append(local) }
            revealPointerMoved()
            // Switching to an app (Cmd-Tab, opening a file from the desktop) brings its windows
            // back; the widgets follow.
            appActivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
            ) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                let id = app?.bundleIdentifier
                MainActor.assumeIsolated {
                    guard let self, id != "com.apple.finder", id != Bundle.main.bundleIdentifier else { return }
                    self.hidAppWindows = false
                    self.setRevealed(false)
                }
            }
        } else {
            window?.ignoresMouseEvents = false
            if let appActivationObserver { NSWorkspace.shared.notificationCenter.removeObserver(appActivationObserver) }
            appActivationObserver = nil
        }
    }

    private func revealPointerMoved() {
        guard isRevealed, let window else { return }
        let point = convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
        let overCard = peekingHost(at: point) != nil
        if window.ignoresMouseEvents == overCard { window.ignoresMouseEvents = !overCard }
    }

    /// The card whose visible corner is under `point` while revealed.
    private func peekingHost(at point: CGPoint) -> WidgetHostView? {
        hosts.values.first { host in
            let offset = revealOffset(for: host.frame)
            return host.frame.offsetBy(dx: offset.width, dy: offset.height).intersection(bounds).contains(point)
        }
    }

    /// How far a card travels: toward the corner of the quadrant its centre is in, until only a
    /// small corner of it is left on screen.
    private func revealOffset(for frame: CGRect) -> CGSize {
        let peekX = min(max(frame.width * 0.2, 56), 110)
        let peekY = min(max(frame.height * 0.2, 56), 110)
        let dx = frame.midX >= bounds.midX ? bounds.maxX - peekX - frame.minX : bounds.minX + peekX - frame.maxX
        let dy = frame.midY >= bounds.midY ? bounds.maxY - peekY - frame.minY : bounds.minY + peekY - frame.maxY
        return CGSize(width: dx, height: dy)
    }

    private func applyRevealTransforms(animated: Bool) {
        let reduced = AppState.shared.reducedMotion
        for host in hosts.values {
            guard let layer = host.layer else { continue }
            let offset = revealOffset(for: host.frame)
            let target = isRevealed ? CATransform3DMakeTranslation(offset.width, offset.height, 0) : CATransform3DIdentity
            let from = layer.presentation()?.transform ?? layer.transform
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.transform = target
            CATransaction.commit()
            guard animated else { continue }
            let animation: CAAnimation = reduced
                ? Motion.caBasic("transform", from: NSValue(caTransform3D: from), to: NSValue(caTransform3D: target), duration: Motion.micro)
                : Motion.caSpring("transform", from: NSValue(caTransform3D: from), to: NSValue(caTransform3D: target), spec: Motion.springSoft)
            layer.add(animation, forKey: "reveal.travel")
        }
    }

    deinit {
        revealMonitors.forEach(NSEvent.removeMonitor)
        if let appActivationObserver { NSWorkspace.shared.notificationCenter.removeObserver(appActivationObserver) }
    }

    /// Current place of a widget as [x, y, width, height] fractions of the screen.
    func unitRect(for kind: WidgetKind) -> [Double]? {
        guard let frame = hosts[kind]?.frame, bounds.width > 0, bounds.height > 0 else { return nil }
        return [frame.minX / bounds.width, frame.minY / bounds.height, frame.width / bounds.width, frame.height / bounds.height].map { Double($0) }
    }

    /// One-line message for states where nothing can be shown (never placeholder data).
    func showNotice(_ text: String?) {
        guard let text else {
            noticeLabel?.removeFromSuperview()
            noticeLabel = nil
            return
        }
        let label = noticeLabel ?? {
            let created = NSTextField(wrappingLabelWithString: "")
            created.alignment = .center
            created.translatesAutoresizingMaskIntoConstraints = false
            addSubview(created)
            NSLayoutConstraint.activate([
                created.centerXAnchor.constraint(equalTo: centerXAnchor),
                created.centerYAnchor.constraint(equalTo: centerYAnchor),
                created.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, multiplier: 0.7),
            ])
            noticeLabel = created
            return created
        }()
        label.stringValue = text
        label.font = Fonts.ctFont(family: Fonts.textFamily, size: 24, weight: 500, mono: false) as NSFont
        label.textColor = NSColor(cgColor: AppState.shared.palette.muted.cgColor)
    }

    override func layout() {
        super.layout()
        layoutNotchBand()
        detailOverlay.frame = bounds
        if let template, bounds.size != lastLayoutSize, bounds.width > 0 {
            show(template, animated: false)
        }
    }

    /// Black fade behind the menu bar so the notch melts into the dashboard instead of
    /// floating over the wallpaper.
    private func layoutNotchBand() {
        if notchBand.superlayer == nil {
            notchBand.colors = [
                NSColor.black.withAlphaComponent(0.55).cgColor,
                NSColor.black.withAlphaComponent(0).cgColor,
            ]
            notchBand.locations = [0, 1]
            notchBand.startPoint = CGPoint(x: 0.5, y: 0)
            notchBand.endPoint = CGPoint(x: 0.5, y: 1)
            layer?.insertSublayer(notchBand, above: background.root)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        notchBand.isHidden = safeTop <= 0
        notchBand.frame = CGRect(x: 0, y: 0, width: bounds.width, height: safeTop)
        CATransaction.commit()
    }
}

/// The system's own "Show Desktop" (what clicking the wallpaper or F11 does).
private enum SystemDesktop {
    private typealias SendNotification = @convention(c) (CFString, UnsafeMutableRawPointer?) -> Void
    private static let sendNotification: SendNotification? = {
        guard let handle = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_LAZY),
              let symbol = dlsym(handle, "CoreDockSendNotification") else { return nil }
        return unsafeBitCast(symbol, to: SendNotification.self)
    }()

    /// Moves every app window aside, or brings them back if they already are.
    static func toggleShowDesktop() {
        sendNotification?("com.apple.showdesktop.awake" as CFString, nil)
    }

    /// True when some normal app window is mostly on screen (Show Desktop pushes them to the
    /// edges, almost entirely off screen).
    static var appWindowsOnScreen: Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return false
        }
        var count: UInt32 = 0
        var displays = [CGDirectDisplayID](repeating: 0, count: 16)
        CGGetActiveDisplayList(16, &displays, &count)
        let screens = displays.prefix(Int(count)).map(CGDisplayBounds)
        let ownPID = ProcessInfo.processInfo.processIdentifier
        return list.contains { info in
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  (info[kCGWindowOwnerPID as String] as? Int32) != ownPID,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: dict),
                  frame.width > 80, frame.height > 80 else { return false }
            let visible = screens.reduce(0) { total, screen in
                let part = frame.intersection(screen)
                return total + (part.isNull ? 0 : part.width * part.height)
            }
            return visible > frame.width * frame.height * 0.5
        }
    }
}
