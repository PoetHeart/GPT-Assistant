import AppKit

final class PetView: NSView {
    var tap: (() -> Void)?
    var dragStarted: (() -> Void)?
    var moved: (() -> Void)?
    private var start = NSPoint.zero
    private var origin = NSPoint.zero
    private var dragging = false
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        start = NSEvent.mouseLocation
        origin = window?.frame.origin ?? .zero
        dragging = false
    }
    override func mouseDragged(with event: NSEvent) {
        let p = NSEvent.mouseLocation
        let dx = p.x - start.x, dy = p.y - start.y
        if !dragging && hypot(dx,dy) > 3 { dragging = true; dragStarted?() }
        if dragging { window?.setFrameOrigin(NSPoint(x: origin.x + dx, y: origin.y + dy)) }
    }
    override func mouseUp(with event: NSEvent) {
        if dragging { moved?() } else { tap?() }
    }
}

func desktopStart() -> Date? {
    NSRunningApplication.runningApplications(withBundleIdentifier: "com.openai.codex").compactMap(\.launchDate).min()
}

let env = ProcessInfo.processInfo.environment
let sessions = (env["CODEX_HOME"].map { URL(fileURLWithPath: $0) } ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")).appendingPathComponent("sessions")

final class Companion: NSObject, NSApplicationDelegate {
    let pet = PetView()
    let stateItem = NSMenuItem()
    let visibility = NSMenuItem()
    var panel: NSPanel!
    var statusItem: NSStatusItem!
    var currentClip = "idle"
    let life = IdleLife()
    let speech = SpeechBubble()
    let gestures = NSMenuItem(title: "闲时小动作", action: nil, keyEquivalent: "")
    let bubbles = NSMenuItem(title: "对话气泡", action: nil, keyEquivalent: "")
    var motion: Motion!
    let watcher = SessionWatcher(root: sessions)
    var login: LoginItem!
    var epoch = 0
    var pausedReasons = Set<String>()
    private var notifications = [(NotificationCenter, NSObjectProtocol)]()

    func observe(_ center: NotificationCenter, _ name: Notification.Name, perform: @escaping (Notification) -> Void) {
        notifications.append((center, center.addObserver(forName: name, object: nil, queue: .main, using: perform)))
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let artwork = CALayer()
        pet.wantsLayer = true
        pet.layer?.addSublayer(artwork)
        do { motion = try Motion(layer: artwork, folder: Bundle.main.resourceURL!.appendingPathComponent("动作")) }
        catch {
            let alert = NSAlert(error: error)
            alert.messageText = "无法载入龙娘动作素材"
            alert.runModal()
            NSApp.terminate(nil)
            return
        }
        let size = NSSize(width: 192, height: 208)
        panel = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isReleasedWhenClosed = false
        pet.frame = NSRect(origin: .zero, size: size)
        artwork.frame = pet.bounds
        motion.resting = { [weak self] in self?.currentClip ?? "idle" }
        UserDefaults.standard.register(defaults: ["idleGestures": true, "dialogueBubbles": true])
        gestures.state = UserDefaults.standard.bool(forKey: "idleGestures") ? .on : .off
        bubbles.state = UserDefaults.standard.bool(forKey: "dialogueBubbles") ? .on : .off
        motion.idleOpportunity = { [weak self] in
            guard let self else { return nil }
            let action = self.gestures.state == .on ? self.life.nextAction() : "idle"
            if self.bubbles.state == .on, let line = self.life.proactiveLine(for: action) {
                self.speech.show(line, above: self.panel)
            }
            return action == "idle" ? nil : action
        }
        pet.tap = { [weak self] in
            guard let self, !self.motion.suspended else { return }
            if self.bubbles.state == .on {
                self.speech.show(self.life.reply(to: self.motion.name), above: self.panel)
            }
            self.motion.play("waving")
        }
        pet.dragStarted = { [weak self] in self?.pause("drag", true) }
        pet.moved = { [weak self] in
            self?.settlePosition()
            self?.pause("drag", false)
        }
        pet.setAccessibilityLabel("GPT 小龙娘")
        panel.contentView = pet
        if let remembered = UserDefaults.standard.string(forKey: "position") {
            panel.setFrameOrigin(NSPointFromString(remembered))
        } else if let screen = NSScreen.main {
            panel.setFrameOrigin(NSPoint(x: screen.visibleFrame.maxX-size.width-12, y: screen.visibleFrame.minY+14))
        }
        settlePosition()
        NotificationCenter.default.addObserver(self, selector: #selector(settlePosition), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "pawprint.fill", accessibilityDescription: "小龙娘")
        statusItem.button?.toolTip = "小龙娘"
        let menu = NSMenu()
        menu.addItem(stateItem)
        stateItem.title = "正在连接 Codex"
        menu.addItem(.separator())
        visibility.target = self
        visibility.action = #selector(toggle)
        visibility.title = "隐藏小龙娘"
        menu.addItem(visibility)
        for item in [gestures, bubbles] {
            item.target = self
            item.action = #selector(toggleLife(_:))
            menu.addItem(item)
        }
        motion.lifeEnabled = gestures.state == .on || bubbles.state == .on
        login = LoginItem()
        login.add(to: menu)
        menu.addItem(.separator())
        let quit = menu.addItem(withTitle: "退出小龙娘", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        statusItem.menu = menu
        pet.menu = menu
        panel.orderFrontRegardless()
        if (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool == true { pausedReasons.insert("lock") }
        motion.suspended = !pausedReasons.isEmpty
        motion.lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        login.firstRun()
        watcher.deliver = { [weak self] activity, epoch in
            guard let self, epoch == self.epoch else { return }
            let previous = self.currentClip
            self.currentClip = activity.clip
            self.stateItem.title = activity.status
            self.statusItem.button?.toolTip = "小龙娘 · " + activity.status
            let moment: IdleLife.WorkMoment?
            if let end = activity.ending {
                self.motion.play(end == .completed ? "jumping" : "failed")
                moment = end == .completed ? .finish : .interruption
            } else {
                if previous != activity.clip { self.motion.play(activity.clip) }
                moment = activity.began ? .start : nil
            }
            if let moment, self.bubbles.state == .on, !self.motion.suspended {
                self.speech.show(self.life.workLine(moment), above: self.panel)
            } else if (previous == "idle") != (activity.clip == "idle") {
                self.speech.hide()
            }
        }
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            observe(ws, name) { [weak self] note in
                guard (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier == "com.openai.codex" else { return }
                self?.reconnect()
            }
        }
        let distributed = DistributedNotificationCenter.default()
        for (center, down, up, reason) in [
            (ws, NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification, "screen"),
            (ws, NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification, "sleep"),
            (ws, NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification, "session"),
            (distributed as NotificationCenter, Notification.Name("com.apple.screenIsLocked"), Notification.Name("com.apple.screenIsUnlocked"), "lock")
        ] {
            observe(center, down) { [weak self] _ in self?.pause(reason, true) }
            observe(center, up) { [weak self] _ in self?.pause(reason, false) }
        }
        observe(.default, .NSProcessInfoPowerStateDidChange) { [weak self] _ in
            self?.motion.lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
        reconnect()
    }

    func pause(_ reason: String, _ value: Bool) {
        if value { pausedReasons.insert(reason) } else { pausedReasons.remove(reason) }
        syncVisibility()
        if reason != "drag" && !value && pausedReasons.isEmpty { reconnect() }
    }

    func syncVisibility() {
        let pause = !panel.isVisible || !pausedReasons.isEmpty
        if pause { speech.hide() }
        if motion.suspended != pause { motion.suspended = pause }
    }

    func reconnect() {
        epoch += 1
        watcher.configure(host: desktopStart(), generation: epoch)
    }

    @objc func settlePosition() {
        guard let screen = NSScreen.screens.max(by: { intersectionArea($0) < intersectionArea($1) }) else { return }
        let f = intersectionArea(screen) > 0 ? screen.visibleFrame : (NSScreen.main ?? screen).visibleFrame
        let w = panel.frame
        let p = NSPoint(x: max(f.minX, min(w.minX, f.maxX-w.width)), y: max(f.minY, min(w.minY, f.maxY-w.height)))
        panel.setFrameOrigin(p)
        UserDefaults.standard.set(NSStringFromPoint(p), forKey: "position")
    }

    private func intersectionArea(_ screen: NSScreen) -> CGFloat {
        let r = panel.frame.intersection(screen.visibleFrame)
        return r.isNull ? 0 : r.width * r.height
    }

    @objc func toggleLife(_ sender: NSMenuItem) {
        sender.state = sender.state == .on ? .off : .on
        UserDefaults.standard.set(sender.state == .on, forKey: sender === gestures ? "idleGestures" : "dialogueBubbles")
        speech.hide()
        motion.lifeEnabled = gestures.state == .on || bubbles.state == .on
    }

    @objc func toggle() {
        if panel.isVisible {
            panel.orderOut(nil)
            syncVisibility()
            visibility.title = "显示小龙娘"
        } else {
            panel.orderFrontRegardless()
            syncVisibility()
            visibility.title = "隐藏小龙娘"
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if panel != nil && !panel.isVisible { toggle() }
        return true
    }


}

let app = NSApplication.shared
let delegate = Companion()
app.setActivationPolicy(.accessory)
app.delegate = delegate
app.run()
