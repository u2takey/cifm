import AppKit
import Combine
import SwiftUI

final class NotchPanel: NSPanel {
    var onScrollVolume: ((CGFloat) -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func scrollWheel(with event: NSEvent) {
        // When compact, or when holding Option while expanded, adjust playback volume with scroll wheel
        if frame.height < 120 || event.modifierFlags.contains(.option) {
            let delta = event.scrollingDeltaY
            if abs(delta) > 0.2 {
                onScrollVolume?(delta)
                return
            }
        }
        super.scrollWheel(with: event)
    }
}

@MainActor
public final class NotchWindowController {
    private let coordinator: AppCoordinator
    private var panel: NotchPanel?
    private var cancellables: Set<AnyCancellable> = []
    private var globalClickMonitor: Any?
    private var screenChangeObserver: NSObjectProtocol?

    private let compactNotchSize = NSSize(width: 312, height: 50)
    private let compactNoNotchSize = NSSize(width: 268, height: 50)
    private let expandedSize = NSSize(width: 492, height: 504)

    public init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
        setupPanel()
        observeState()
        observeScreenChanges()
        coordinator.onToggleIsland = { [weak self] in
            self?.toggleExpanded()
        }
    }

    deinit {
        if let monitor = globalClickMonitor {
            NSEvent.removeMonitor(monitor)
        }
        if let observer = screenChangeObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    public func show() {
        updateFrame(for: coordinator.notchState, animated: false)
        panel?.orderFrontRegardless()
    }

    public func toggleExpanded() {
        coordinator.notchState = (coordinator.notchState == .compact) ? .expanded : .compact
    }

    private func setupPanel() {
        let initialSize = compactSize(for: targetScreen())
        let rect = NSRect(origin: .zero, size: initialSize)
        let panel = NotchPanel(
            contentRect: rect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isMovableByWindowBackground = false
        panel.hidesOnDeactivate = false
        panel.acceptsMouseMovedEvents = true
        panel.onScrollVolume = { [weak self] delta in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let step = Float(delta > 0 ? 0.04 : -0.04)
                self.coordinator.player.adjustVolume(delta: step)
                let pct = Int(round(self.coordinator.player.volume * 100))
                self.coordinator.statusMessage = "音量 \(pct)%"
            }
        }

        let rootView = NotchRootView(coordinator: coordinator)
        let hosting = NSHostingView(rootView: rootView)
        hosting.frame = rect
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting

        self.panel = panel
        updateFrame(for: .compact, animated: false)
    }

    private func observeState() {
        coordinator.$notchState
            .receive(on: RunLoop.main)
            .sink { [weak self] state in
                self?.updateFrame(for: state, animated: true)
                self?.updateOutsideClickMonitor(isExpanded: state == .expanded)
            }
            .store(in: &cancellables)
    }

    private func observeScreenChanges() {
        screenChangeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.updateFrame(for: self.coordinator.notchState, animated: false)
            }
        }
    }

    private func targetScreen() -> NSScreen? {
        if let notchScreen = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) {
            return notchScreen
        }
        return NSScreen.main ?? NSScreen.screens.first
    }

    private func compactSize(for screen: NSScreen?) -> NSSize {
        guard let screen, screen.safeAreaInsets.top > 0 else {
            return compactNoNotchSize
        }
        return compactNotchSize
    }

    private func updateFrame(for state: NotchState, animated: Bool) {
        guard let panel, let screen = targetScreen() else { return }
        let hasNotch = screen.safeAreaInsets.top > 0
        let size: NSSize
        switch state {
        case .compact:
            size = compactSize(for: screen)
        case .expanded:
            size = expandedSize
        }

        let x = screen.frame.midX - size.width / 2
        let topOffset: CGFloat = hasNotch ? 0 : 4
        let y = screen.frame.maxY - size.height - topOffset
        let frame = NSRect(x: x, y: y, width: size.width, height: size.height)

        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.24
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                panel.animator().setFrame(frame, display: true)
            }
        } else {
            panel.setFrame(frame, display: true)
        }
    }

    private func updateOutsideClickMonitor(isExpanded: Bool) {
        if let monitor = globalClickMonitor {
            NSEvent.removeMonitor(monitor)
            globalClickMonitor = nil
        }
        guard isExpanded else { return }
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let panel = self.panel else { return }
                if !panel.frame.contains(NSEvent.mouseLocation) {
                    self.coordinator.notchState = .compact
                }
            }
        }
    }
}
