import AppKit
import SwiftUI

/// Configures the hosting NSWindow once it exists: no visible title, content under the title
/// bar, traffic lights centred in the 50 pt tab bar, and the ⌘W monitor.
struct WindowChrome: NSViewRepresentable {
    let model: AppModel

    func makeNSView(context: Context) -> WindowChromeView {
        let view = WindowChromeView()
        view.model = model
        return view
    }

    func updateNSView(_: WindowChromeView, context _: Context) {}
}

final class WindowChromeView: NSView {
    weak var model: AppModel?
    private var observers: [any NSObjectProtocol] = []
    private var keyMonitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.styleMask.insert(.fullSizeContentView)
        window.isMovableByWindowBackground = false
        window.backgroundColor = NSColor(Palette.chrome)
        window.minSize = NSSize(width: Metrics.minWindowWidth, height: Metrics.minWindowHeight)
        window.appearance = NSAppearance(named: .darkAqua)
        window.tabbingMode = .disallowed
        installObservers(for: window)
        installKeyMonitor()
        positionTrafficLights()
        DispatchQueue.main.async { [weak self] in self?.positionTrafficLights() }
    }

    private func installObservers(for window: NSWindow) {
        guard observers.isEmpty else { return }
        let names: [Notification.Name] = [
            NSWindow.didResizeNotification, NSWindow.didEndLiveResizeNotification,
            NSWindow.didExitFullScreenNotification, NSWindow.didBecomeKeyNotification,
            NSWindow.didResignKeyNotification,
        ]
        for name in names {
            let token = NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.positionTrafficLights() }
            }
            observers.append(token)
        }
    }

    /// Grows the title-bar container to the tab bar height and centres the three buttons on
    /// y = 24 pt. AppKit re-lays them out on resize, so this runs again after each change.
    private func positionTrafficLights() {
        guard let window, !window.styleMask.contains(.fullScreen),
              let close = window.standardWindowButton(.closeButton),
              let container = close.superview?.superview
        else { return }
        let height = Metrics.tabBarHeight
        var frame = container.frame
        frame.size.height = height
        frame.origin.y = window.frame.height - height
        container.frame = frame
        let buttons: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        for (index, type) in buttons.enumerated() {
            guard let button = window.standardWindowButton(type) else { continue }
            let size = button.frame.size
            let centerX = Metrics.trafficLightFirstCenterX + CGFloat(index) * 21
            button.setFrameOrigin(NSPoint(x: centerX - size.width / 2, y: height - Metrics.trafficLightCenterY - size.height / 2))
        }
    }

    /// ⌘W closes the selected session tab; on a home tab it falls through to Close Window.
    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let isEscape = event.keyCode == 53 && flags.isEmpty
            let isCloseTab = flags == .command && event.charactersIgnoringModifiers == "w"
            guard isEscape || isCloseTab else { return event }
            let eventWindow = ObjectIdentifier(event.window ?? NSWindow())
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, let model = self.model, let window = self.window, ObjectIdentifier(window) == eventWindow else { return false }
                return isEscape ? Self.handleEscape(model) : Self.handleCloseTab(model)
            }
            return handled ? nil : event
        }
    }

    /// Escape dismisses, innermost first: modal, in-window menu, then the details panel
    /// (also while a field inside it has focus, as in the reference).
    private static func handleEscape(_ model: AppModel) -> Bool {
        if model.confirm != nil {
            model.confirm = nil
        } else if model.overlay != nil {
            model.overlay = nil
        } else if model.tabs.selection == .vaults, model.isPanelOpen {
            model.closePanel()
        } else {
            return false
        }
        return true
    }

    private static func handleCloseTab(_ model: AppModel) -> Bool {
        guard case let .session(id) = model.tabs.selection else { return false }
        model.closeTab(id)
        return true
    }

    override func removeFromSuperview() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        super.removeFromSuperview()
    }
}
