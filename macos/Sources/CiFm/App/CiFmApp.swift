import AppKit
import CiFmCore
import SwiftUI

@main
struct CiFmMain {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let coordinator = AppCoordinator()
    var notchController: NotchWindowController?
    private var statusItem: NSStatusItem?
    private var settingsWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        coordinator.onRequestOpenSettings = { [weak self] in
            self?.openSettingsWindow()
        }

        let controller = NotchWindowController(coordinator: coordinator)
        self.notchController = controller
        controller.show()

        setupStatusItem()

        Task {
            await coordinator.bootstrap()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        coordinator.shutdown()
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let btn = item.button {
            btn.image = makeMenuBarIcon()
            btn.image?.isTemplate = true
        }
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        self.statusItem = item
    }

    /// Bespoke minimal vinyl-disc glyph rendered as a crisp macOS menu bar template icon.
    private func makeMenuBarIcon() -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { _ in
            let center = NSPoint(x: 9, y: 9)
            NSColor.labelColor.setStroke()

            // Outer vinyl rim
            let outer = NSBezierPath(ovalIn: NSRect(x: 2.6, y: 2.6, width: 12.8, height: 12.8))
            outer.lineWidth = 1.45
            outer.stroke()

            // Two subtle concentric groove arcs
            let groove1 = NSBezierPath()
            groove1.appendArc(withCenter: center, radius: 4.1, startAngle: 20, endAngle: 100)
            groove1.lineWidth = 1.0
            groove1.lineCapStyle = .round
            groove1.stroke()

            let groove2 = NSBezierPath()
            groove2.appendArc(withCenter: center, radius: 4.1, startAngle: 200, endAngle: 280)
            groove2.lineWidth = 1.0
            groove2.lineCapStyle = .round
            groove2.stroke()

            // Center spindle ring
            let spindle = NSBezierPath(ovalIn: NSRect(x: 7.3, y: 7.3, width: 3.4, height: 3.4))
            spindle.lineWidth = 1.3
            spindle.stroke()

            return true
        }
        image.isTemplate = true
        return image
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        if let item = coordinator.currentItem {
            let titleItem = NSMenuItem(
                title: "正在播放：\(item.recommendedTrack.name) - \(item.recommendedTrack.artist)",
                action: nil,
                keyEquivalent: ""
            )
            titleItem.isEnabled = false
            menu.addItem(titleItem)
            menu.addItem(.separator())
        }

        let toggleIsland = NSMenuItem(title: "展开 / 收起灵动岛", action: #selector(toggleIslandAction), keyEquivalent: "")
        toggleIsland.target = self
        menu.addItem(toggleIsland)

        let playPause = NSMenuItem(
            title: coordinator.player.isPlaying ? "暂停" : "播放",
            action: #selector(playPauseAction),
            keyEquivalent: ""
        )
        playPause.target = self
        menu.addItem(playPause)

        let prev = NSMenuItem(title: "上一首", action: #selector(prevAction), keyEquivalent: "")
        prev.target = self
        prev.isEnabled = coordinator.canPlayPrevious
        menu.addItem(prev)

        let next = NSMenuItem(title: "下一首", action: #selector(nextAction), keyEquivalent: "")
        next.target = self
        menu.addItem(next)

        let channelItem = NSMenuItem(title: "电台频道（\(coordinator.settings.radioChannel.displayName)）", action: nil, keyEquivalent: "")
        let channelMenu = NSMenu()
        for mode in RadioChannelMode.allCases {
            let mItem = NSMenuItem(title: mode.displayName, action: #selector(selectChannelAction(_:)), keyEquivalent: "")
            mItem.target = self
            mItem.representedObject = mode.rawValue
            mItem.state = (coordinator.settings.radioChannel == mode) ? .on : .off
            channelMenu.addItem(mItem)
        }
        channelItem.submenu = channelMenu
        menu.addItem(channelItem)

        menu.addItem(.separator())

        let autoSkip = NSMenuItem(
            title: coordinator.settings.autoSkipAIEnabled ? "暂停 AI 自动跳过" : "开启 AI 自动跳过",
            action: #selector(toggleAutoSkipAction),
            keyEquivalent: ""
        )
        autoSkip.target = self
        menu.addItem(autoSkip)

        let accounts = NSMenuItem(title: "账号登录（网易云 / QQ / 汽水）", action: #selector(openAccountsAction), keyEquivalent: "")
        accounts.target = self
        menu.addItem(accounts)

        let settings = NSMenuItem(title: "偏好设置…", action: #selector(openSettingsWindow), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)

        menu.addItem(.separator())

        let quit = NSMenuItem(title: "退出 ci.fm", action: #selector(quitAction), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
    }

    @objc private func toggleIslandAction() {
        notchController?.toggleExpanded()
    }

    @objc private func playPauseAction() {
        coordinator.togglePlayPause()
    }

    @objc private func prevAction() {
        coordinator.playPrevious()
    }

    @objc private func nextAction() {
        coordinator.playNext(reason: .manualSkip)
    }

    @objc private func selectChannelAction(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String,
           let mode = RadioChannelMode(rawValue: raw) {
            coordinator.selectChannel(mode)
        }
    }

    @objc private func toggleAutoSkipAction() {
        coordinator.toggleAutoSkip()
    }

    @objc private func openAccountsAction() {
        coordinator.expandedTab = .accounts
        coordinator.notchState = .expanded
    }

    @objc func openSettingsWindow() {
        if let win = settingsWindow {
            win.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let view = SettingsView(coordinator: coordinator)
        let hosting = NSHostingController(rootView: view)
        let win = NSWindow(contentViewController: hosting)
        win.title = "ci.fm 设置"
        win.styleMask = [.titled, .closable, .miniaturizable]
        win.titlebarAppearsTransparent = true
        win.backgroundColor = NSColor(calibratedWhite: 0.09, alpha: 1.0)
        win.setContentSize(NSSize(width: 680, height: 500))
        win.center()
        win.isReleasedWhenClosed = false
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.settingsWindow = win
    }

    @objc private func quitAction() {
        coordinator.shutdown()
        NSApplication.shared.terminate(nil)
    }
}
