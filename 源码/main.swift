import AppKit

final class PetView: NSView {
    var tap: (() -> Void)?
    var dragStarted: (() -> Void)?
    var dragMoved: ((CGFloat, CGFloat, CGFloat) -> Void)?
    var moved: (() -> Void)?
    var hoverEntered: (() -> Void)?
    var shouldEvadeClick: (() -> Bool)?
    private var start = NSPoint.zero
    private var lastX: CGFloat = 0
    private(set) var isDragging = false

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {}
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        hoverEntered?()
    }

    override func mouseDown(with event: NSEvent) {
        if shouldEvadeClick?() == true && !event.modifierFlags.contains(.option) {
            hoverEntered?()
            return
        }
        start = NSEvent.mouseLocation
        lastX = start.x
        isDragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        let p = NSEvent.mouseLocation
        let dx = p.x - start.x, dy = p.y - start.y
        if !isDragging && hypot(dx, dy) > 3 {
            isDragging = true
            dragStarted?()
        }
        if isDragging {
            let stepDX = p.x - lastX
            lastX = p.x
            dragMoved?(dx, dy, stepDX)
        }
    }

    override func mouseUp(with event: NSEvent) {
        if isDragging {
            isDragging = false
            moved?()
        } else if !(shouldEvadeClick?() == true && !event.modifierFlags.contains(.option)) {
            tap?()
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        if shouldEvadeClick?() == true && !event.modifierFlags.contains(.option) {
            hoverEntered?()
            return
        }
        super.rightMouseDown(with: event)
    }
}

func desktopStart() -> Date? {
    NSRunningApplication.runningApplications(withBundleIdentifier: "com.openai.codex").compactMap(\.launchDate).min()
}

let env = ProcessInfo.processInfo.environment
let sessions = (env["CODEX_HOME"].map { URL(fileURLWithPath: $0) } ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")).appendingPathComponent("sessions")

final class Companion: NSObject, NSApplicationDelegate {
    static let baseSize = NSSize(width: 192, height: 208)
    let displayName = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "小龙娘"
    let pet = PetView()
    let stateItem = NSMenuItem()
    let visibility = NSMenuItem()
    let scaleStandard = NSMenuItem(title: "标准 (100%)", action: nil, keyEquivalent: "")
    let scaleCompact = NSMenuItem(title: "小巧 (75%)", action: nil, keyEquivalent: "")
    let physicsItem = NSMenuItem(title: "桌面重力与爬窗", action: nil, keyEquivalent: "")
    let focusItem = NSMenuItem(title: "专注防遮挡", action: nil, keyEquivalent: "")
    let gestures = NSMenuItem(title: "闲时小动作", action: nil, keyEquivalent: "")
    let bubbles = NSMenuItem(title: "对话气泡", action: nil, keyEquivalent: "")
    var panel: NSPanel!
    var statusItem: NSStatusItem!
    var currentClip = "idle"
    let life = IdleLife()
    let speech = SpeechBubble()
    let physics = SpatialPhysics()
    var motion: Motion!
    let watcher = SessionWatcher(root: sessions)
    var login: LoginItem!
    var epoch = 0
    var pausedReasons = Set<String>()
    let edition = Bundle.main.object(forInfoDictionaryKey: "DragonEdition") as? String
    var standardScale: CGFloat { edition == "原版" ? 1.5 : 1 }
    var petScale: CGFloat = 1.0
    var baseOrigin = NSPoint.zero
    private var dragOrigin = NSPoint.zero
    private var dragDirectionAccumulator: CGFloat = 0
    private var homeX: CGFloat = 0
    private var strollTimer: Timer?
    private var strollCycle = 0
    private var focusTimer: Timer?
    private var lastPeekHoverTime: TimeInterval = 0
    private var notifications = [(NotificationCenter, NSObjectProtocol)]()

    var logicalSize: NSSize {
        NSSize(width: Self.baseSize.width * petScale, height: Self.baseSize.height * petScale)
    }

    var logicalFrame: NSRect {
        NSRect(origin: baseOrigin, size: logicalSize)
    }

    private var activeScreen: NSScreen {
        NSScreen.screens.max(by: { intersectionArea($0) < intersectionArea($1) }) ?? NSScreen.main ?? NSScreen.screens[0]
    }

    private func spatialRestingClip() -> String {
        if currentClip != "idle" { return currentClip }
        switch physics.mode {
        case .ground:
            return "idle"
        case .perched:
            return motion.hasClip("perch-dangle") ? "perch-dangle" : "idle"
        case .edgePeek(.left):
            return motion.hasClip("peek-left") ? "peek-left" : "idle"
        case .edgePeek(.right):
            return motion.hasClip("peek-right") ? "peek-right" : "idle"
        case .airborne:
            return motion.hasClip("falling") ? "falling" : "idle"
        }
    }

    func observe(_ center: NotificationCenter, _ name: Notification.Name, perform: @escaping (Notification) -> Void) {
        notifications.append((center, center.addObserver(forName: name, object: nil, queue: .main, using: perform)))
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        UserDefaults.standard.register(defaults: [
            "idleGestures": true,
            "dialogueBubbles": true,
            "focusPassThrough": false,
            "gravityOnRelease": false,
            "petScale": 1.0
        ])
        let savedScale = UserDefaults.standard.double(forKey: "petScale")
        petScale = standardScale * (abs(savedScale - 0.75) < 0.01 ? 0.75 : 1.0)

        panel = NSPanel(contentRect: NSRect(origin: .zero, size: logicalSize), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isReleasedWhenClosed = false
        pet.frame = NSRect(origin: .zero, size: logicalSize)
        pet.wantsLayer = true
        panel.contentView = pet

        do {
            guard let artwork = pet.layer else { throw CocoaError(.coderInvalidValue) }
            motion = try Motion(layer: artwork, folder: Bundle.main.resourceURL!.appendingPathComponent("动作"))
        } catch {
            let alert = NSAlert(error: error)
            alert.messageText = "无法载入龙娘动作素材"
            alert.runModal()
            NSApp.terminate(nil)
            return
        }
        motion.viewScale = petScale
        motion.onBoxChange = { [weak self] _ in self?.syncPanelFrame() }
        motion.resting = { [weak self] in self?.spatialRestingClip() ?? "idle" }

        gestures.state = UserDefaults.standard.bool(forKey: "idleGestures") ? .on : .off
        bubbles.state = UserDefaults.standard.bool(forKey: "dialogueBubbles") ? .on : .off
        focusItem.state = UserDefaults.standard.bool(forKey: "focusPassThrough") ? .on : .off
        physicsItem.state = UserDefaults.standard.bool(forKey: "gravityOnRelease") ? .on : .off
        physics.enabled = physicsItem.state == .on

        physicsItem.toolTip = "默认松手即固定。勾选后可下落、坐窗沿或贴边探头。"
        focusItem.toolTip = "开启后鼠标移入自动半透明穿透；按住 Option 键可点击或拖动小龙娘"
        syncScaleMenuState()

        physics.onStepPosition = { [weak self] pos in
            guard let self else { return }
            self.baseOrigin = pos
            self.syncPanelFrame()
        }
        physics.onPerchTick = { [weak self] in
            guard let self else { return }
            self.physics.checkPerchValidity(
                currentOrigin: self.baseOrigin,
                scale: self.petScale,
                screen: self.activeScreen,
                ownPID: ProcessInfo.processInfo.processIdentifier
            )
        }
        physics.onSlipFromPerch = { [weak self] in
            guard let self else { return }
            if self.bubbles.state == .on, !self.panel.ignoresMouseEvents,
               let line = self.life.spatialLine(.slipped) {
                self.speech.show(line, above: self.panel, petFrame: self.logicalFrame)
            }
            if !self.motion.suspended && self.currentClip == "idle" {
                self.motion.play(self.motion.hasClip("falling") ? "falling" : "idle")
            }
        }
        physics.onLanded = { [weak self] mode, fromFall in
            guard let self else { return }
            self.homeX = self.baseOrigin.x
            UserDefaults.standard.set(NSStringFromPoint(self.baseOrigin), forKey: "position")
            if !self.motion.suspended {
                if self.currentClip == "idle" && fromFall && self.motion.hasClip("landing") {
                    self.motion.play("landing")
                } else {
                    self.motion.play(self.spatialRestingClip())
                }
            }
            if self.bubbles.state == .on, !self.panel.ignoresMouseEvents {
                let moment: IdleLife.SpatialMoment = {
                    if case .perched = mode { return .perched }
                    return .landed
                }()
                if let line = self.life.spatialLine(moment) {
                    self.speech.show(line, above: self.panel, petFrame: self.logicalFrame)
                }
            }
            self.evaluateFocusPassThrough()
        }

        motion.idleOpportunity = { [weak self] in
            guard let self else { return nil }
            guard self.gestures.state == .on else {
                if self.bubbles.state == .on, let line = self.life.proactiveLine(for: "idle") {
                    self.speech.show(line, above: self.panel, petFrame: self.logicalFrame)
                }
                return nil
            }
            switch self.physics.mode {
            case .perched:
                let action = self.life.nextPerchAction()
                if self.bubbles.state == .on, let line = self.life.proactiveLine(for: action) {
                    self.speech.show(line, above: self.panel, petFrame: self.logicalFrame)
                }
                return action == "perch-dangle" ? nil : (self.motion.hasClip(action) ? action : nil)
            case .edgePeek, .airborne:
                return nil
            case .ground:
                self.strollCycle += 1
                if !self.motion.lowPower && self.strollCycle % 4 == 0, let walkClip = self.startStroll() {
                    return walkClip
                }
                let candidate = self.life.nextGroundAction()
                let action = self.motion.hasClip(candidate) ? candidate : self.life.nextAction()
                if self.bubbles.state == .on, let line = self.life.proactiveLine(for: action) {
                    self.speech.show(line, above: self.panel, petFrame: self.logicalFrame)
                }
                return action == "idle" ? nil : action
            }
        }

        pet.shouldEvadeClick = { [weak self] in self?.focusItem.state == .on }
        pet.hoverEntered = { [weak self] in
            guard let self else { return }
            self.evaluateFocusPassThrough()
            // Cute peek-a-boo reaction when hovering over her while peeking at screen edge!
            if self.focusItem.state == .off, case .edgePeek = self.physics.mode, !self.pet.isDragging {
                let now = ProcessInfo.processInfo.systemUptime
                if now - self.lastPeekHoverTime > 12 {
                    self.lastPeekHoverTime = now
                    if self.bubbles.state == .on, let line = self.life.spatialLine(.peeked) {
                        self.speech.show(line, above: self.panel, petFrame: self.logicalFrame)
                    }
                }
            }
        }
        pet.tap = { [weak self] in
            guard let self, !self.motion.suspended else { return }
            self.stopStroll()
            let activeAction = self.motion.name
            if self.bubbles.state == .on {
                self.speech.show(self.life.reply(to: activeAction), above: self.panel, petFrame: self.logicalFrame)
            }
            guard self.currentClip == "idle" else { return }
            switch self.physics.mode {
            case .edgePeek(.left):
                self.motion.play("peek-left")
            case .edgePeek(.right):
                self.motion.play("peek-right")
            case .perched:
                self.motion.play(self.motion.hasClip("perch-dangle") ? "perch-dangle" : "waving")
            case .ground:
                self.motion.play("waving")
            case .airborne:
                break
            }
        }
        pet.dragStarted = { [weak self] in
            guard let self else { return }
            self.stopStroll()
            self.physics.beginDrag(at: NSEvent.mouseLocation)
            self.dragOrigin = self.baseOrigin
            self.dragDirectionAccumulator = 0
            self.pause("drag", true)
        }
        pet.dragMoved = { [weak self] dx, dy, stepDX in
            guard let self else { return }
            self.physics.recordDragSample(at: NSEvent.mouseLocation)
            self.baseOrigin = NSPoint(x: round(self.dragOrigin.x + dx), y: round(self.dragOrigin.y + dy))
            self.syncPanelFrame()
            guard self.currentClip == "idle" else { return }
            let screen = self.activeScreen
            if self.physics.enabled && self.physics.isHighAboveSupport(baseOrigin: self.baseOrigin, scale: self.petScale, screen: screen),
               self.motion.hasClip("dangling") {
                if self.motion.name != "dangling" { self.motion.play("dangling") }
            } else {
                self.dragDirectionAccumulator = self.dragDirectionAccumulator * 0.6 + stepDX
                if self.dragDirectionAccumulator > 2.0, self.motion.name != "running-right" {
                    self.motion.play("running-right")
                } else if self.dragDirectionAccumulator < -2.0, self.motion.name != "running-left" {
                    self.motion.play("running-left")
                }
            }
        }
        pet.moved = { [weak self] in
            guard let self else { return }
            self.pause("drag", false)
            let screen = self.activeScreen
            let landedMode = self.physics.releaseDrag(
                baseOrigin: &self.baseOrigin,
                scale: self.petScale,
                screen: screen,
                ownPID: ProcessInfo.processInfo.processIdentifier
            )
            self.syncPanelFrame()
            if landedMode == .ground { self.homeX = self.baseOrigin.x }
            if landedMode != .airborne {
                UserDefaults.standard.set(NSStringFromPoint(self.baseOrigin), forKey: "position")
            }
            if self.currentClip == "idle" {
                self.motion.play(self.spatialRestingClip())
                if self.bubbles.state == .on {
                    let moment: IdleLife.SpatialMoment?
                    switch landedMode {
                    case .edgePeek: moment = .peeked
                    case .perched: moment = .perched
                    default: moment = nil
                    }
                    if let moment, let line = self.life.spatialLine(moment) {
                        self.speech.show(line, above: self.panel, petFrame: self.logicalFrame)
                    }
                }
            }
            self.evaluateFocusPassThrough()
        }
        pet.setAccessibilityLabel(displayName)

        if let remembered = UserDefaults.standard.string(forKey: "position") {
            baseOrigin = NSPointFromString(remembered)
        } else if let screen = NSScreen.main {
            baseOrigin = NSPoint(x: screen.visibleFrame.maxX - logicalSize.width - 12, y: screen.visibleFrame.midY - logicalSize.height / 2)
        }
        settlePosition()
        if physics.enabled {
            // Settle cleanly onto floor or edge/perch on startup without unexpected drop
            let screen = activeScreen
            _ = physics.releaseDrag(baseOrigin: &baseOrigin, scale: petScale, screen: screen, ownPID: ProcessInfo.processInfo.processIdentifier)
            syncPanelFrame()
        }
        homeX = baseOrigin.x

        NotificationCenter.default.addObserver(self, selector: #selector(handleScreenChange), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "pawprint.fill", accessibilityDescription: displayName)
        statusItem.button?.toolTip = displayName

        let menu = NSMenu()
        menu.addItem(stateItem)
        stateItem.title = "正在连接 Codex"
        menu.addItem(.separator())
        visibility.target = self
        visibility.action = #selector(toggle)
        visibility.title = "隐藏" + displayName
        menu.addItem(visibility)

        let sizeMenuItem = NSMenuItem(title: "尺寸", action: nil, keyEquivalent: "")
        let sizeSubmenu = NSMenu(title: "尺寸")
        scaleStandard.tag = 100
        scaleCompact.tag = 75
        for sItem in [scaleStandard, scaleCompact] {
            sItem.target = self
            sItem.action = #selector(selectScale(_:))
            sizeSubmenu.addItem(sItem)
        }
        sizeMenuItem.submenu = sizeSubmenu
        menu.addItem(sizeMenuItem)

        physicsItem.target = self
        physicsItem.action = #selector(togglePhysics(_:))
        menu.addItem(physicsItem)

        focusItem.target = self
        focusItem.action = #selector(toggleFocus(_:))
        menu.addItem(focusItem)

        for item in [gestures, bubbles] {
            item.target = self
            item.action = #selector(toggleLife(_:))
            menu.addItem(item)
        }
        motion.lifeEnabled = gestures.state == .on || bubbles.state == .on
        login = LoginItem()
        login.add(to: menu)
        menu.addItem(.separator())
        let quit = menu.addItem(withTitle: "退出" + displayName, action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        statusItem.menu = menu
        pet.menu = menu

        if (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool == true { pausedReasons.insert("lock") }
        motion.lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        motion.suspended = !pausedReasons.isEmpty
        syncPanelFrame()
        panel.orderFrontRegardless()
        evaluateFocusPassThrough()
        // The existing login-item preference belongs to the fleet edition.
        if edition == "舰装版" {
            login.firstRun()
        }

        watcher.deliver = { [weak self] activity, epoch in
            guard let self, epoch == self.epoch else { return }
            let previous = self.currentClip
            self.currentClip = activity.clip
            self.stateItem.title = activity.status
            self.statusItem.button?.toolTip = self.displayName + " · " + activity.status
            if activity.clip != "idle" || activity.ending != nil { self.stopStroll() }
            let moment: IdleLife.WorkMoment?
            if let end = activity.ending {
                if self.physics.mode == .ground {
                    self.motion.play(end == .completed ? "jumping" : "failed")
                } else {
                    self.motion.play(self.spatialRestingClip())
                }
                moment = end == .completed ? .finish : .interruption
            } else {
                if previous != activity.clip {
                    self.motion.play(self.spatialRestingClip())
                }
                moment = activity.began ? .start : nil
            }
            if let moment, self.bubbles.state == .on, !self.motion.suspended, !self.panel.ignoresMouseEvents {
                self.speech.show(self.life.workLine(moment), above: self.panel, petFrame: self.logicalFrame)
            } else if (previous == "idle") != (activity.clip == "idle") {
                self.speech.hide()
            }
        }
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            observe(ws, name) { [weak self] note in
                if (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier == "com.openai.codex" {
                    self?.reconnect()
                }
                self?.recheckPerchSoon()
            }
        }
        for name in [NSWorkspace.didHideApplicationNotification, NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification] {
            observe(ws, name) { [weak self] _ in self?.recheckPerchSoon() }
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

    private func recheckPerchSoon() {
        guard case .perched = physics.mode else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            guard let self else { return }
            self.physics.checkPerchValidity(
                currentOrigin: self.baseOrigin,
                scale: self.petScale,
                screen: self.activeScreen,
                ownPID: ProcessInfo.processInfo.processIdentifier
            )
        }
    }

    func syncPanelFrame() {
        guard panel != nil else { return }
        let b = motion?.box ?? NSRect(origin: .zero, size: Self.baseSize)
        let rect = NSRect(
            x: round(baseOrigin.x + b.minX * petScale),
            y: round(baseOrigin.y + b.minY * petScale),
            width: max(1, round(b.width * petScale)),
            height: max(1, round(b.height * petScale))
        )
        if pet.frame.size != rect.size { pet.frame = NSRect(origin: .zero, size: rect.size) }
        if panel.frame != rect { panel.setFrame(rect, display: false) }
        motion?.layout(in: rect.size)
    }

    private func startStroll() -> String? {
        guard physics.enabled, strollTimer == nil, !pet.isDragging, physics.mode == .ground,
              pausedReasons.isEmpty, panel.isVisible else { return nil }
        let area = activeScreen.visibleFrame
        let width = logicalSize.width
        let tether = 90 * petScale
        let minAllowed = max(area.minX, homeX - tether)
        let maxAllowed = min(area.maxX - width, homeX + tether)
        guard maxAllowed - minAllowed >= 36 * petScale else { return nil }

        let step = CGFloat.random(in: (44 * petScale)...(82 * petScale))
        let goRight = Bool.random()
        var targetX: CGFloat
        if goRight && baseOrigin.x + step <= maxAllowed {
            targetX = baseOrigin.x + step
        } else if !goRight && baseOrigin.x - step >= minAllowed {
            targetX = baseOrigin.x - step
        } else if maxAllowed - baseOrigin.x >= baseOrigin.x - minAllowed {
            targetX = min(maxAllowed, baseOrigin.x + step)
        } else {
            targetX = max(minAllowed, baseOrigin.x - step)
        }
        targetX = round(targetX)
        let distance = targetX - baseOrigin.x
        guard abs(distance) >= 24 * petScale else { return nil }

        let clip = distance > 0 ? "walking-right" : "walking-left"
        let startX = baseOrigin.x
        let duration = TimeInterval(abs(distance) / (26 * petScale))
        let startTime = ProcessInfo.processInfo.systemUptime

        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] t in
            guard let self else { t.invalidate(); return }
            let elapsed = ProcessInfo.processInfo.systemUptime - startTime
            if elapsed >= duration {
                self.baseOrigin.x = targetX
                self.syncPanelFrame()
                UserDefaults.standard.set(NSStringFromPoint(self.baseOrigin), forKey: "position")
                self.stopStroll()
                if self.currentClip == "idle" && !self.motion.suspended {
                    self.motion.play(self.spatialRestingClip())
                }
                return
            }
            let u = CGFloat(elapsed / duration)
            let eased = u * u * (3 - 2 * u)
            self.baseOrigin.x = round(startX + distance * eased)
            self.syncPanelFrame()
        }
        timer.tolerance = 0.008
        strollTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        return clip
    }

    private func stopStroll() {
        strollTimer?.invalidate()
        strollTimer = nil
    }

    private func evaluateFocusPassThrough() {
        guard panel != nil else { return }
        guard focusItem.state == .on, panel.isVisible else {
            stopFocusWatch(restoreSolid: true)
            return
        }
        if pet.isDragging {
            if panel.ignoresMouseEvents { panel.ignoresMouseEvents = false }
            if panel.alphaValue < 1 { panel.alphaValue = 1 }
            startFocusWatchIfNeeded()
            return
        }
        let hoverBox = logicalFrame.insetBy(dx: -10, dy: -10)
        guard hoverBox.contains(NSEvent.mouseLocation) else {
            stopFocusWatch(restoreSolid: true)
            return
        }
        if NSEvent.modifierFlags.contains(.option) {
            if panel.ignoresMouseEvents { panel.ignoresMouseEvents = false }
            if panel.alphaValue < 1 { panel.animator().alphaValue = 1.0 }
        } else {
            speech.hide()
            if !panel.ignoresMouseEvents { panel.ignoresMouseEvents = true }
            if panel.alphaValue > 0.3 { panel.animator().alphaValue = 0.25 }
        }
        startFocusWatchIfNeeded()
    }

    private func startFocusWatchIfNeeded() {
        guard focusTimer == nil else { return }
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            self?.evaluateFocusPassThrough()
        }
        timer.tolerance = 0.03
        focusTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func stopFocusWatch(restoreSolid: Bool) {
        focusTimer?.invalidate()
        focusTimer = nil
        if restoreSolid, panel != nil {
            if panel.ignoresMouseEvents { panel.ignoresMouseEvents = false }
            if panel.alphaValue < 1 {
                if panel.isVisible { panel.animator().alphaValue = 1.0 }
                else { panel.alphaValue = 1.0 }
            }
        }
    }

    func pause(_ reason: String, _ value: Bool) {
        if value { pausedReasons.insert(reason) } else { pausedReasons.remove(reason) }
        if value && reason != "drag" {
            stopStroll()
            physics.stopFall()
        }
        syncVisibility()
        if reason != "drag" && !value && pausedReasons.isEmpty { reconnect() }
    }

    func syncVisibility() {
        if !panel.isVisible || !pausedReasons.isEmpty { speech.hide() }
        let suspendMotion = !panel.isVisible || !pausedReasons.subtracting(["drag"]).isEmpty
        if motion.suspended != suspendMotion { motion.suspended = suspendMotion }
    }

    func reconnect() {
        epoch += 1
        watcher.configure(host: desktopStart(), generation: epoch)
    }

    @objc func handleScreenChange() {
        stopStroll()
        physics.cancelAll()
        settlePosition()
        homeX = baseOrigin.x
    }

    @objc func settlePosition() {
        let screen = activeScreen
        let f = intersectionArea(screen) > 0 ? screen.visibleFrame : (NSScreen.main ?? screen).visibleFrame
        let w = logicalFrame
        if case let .edgePeek(side) = physics.mode {
            let full = screen.frame
            baseOrigin.x = round(side == .left ? (full.minX - SpatialPhysics.trimMinX * petScale) : (full.maxX - SpatialPhysics.trimMaxX * petScale))
            baseOrigin.y = round(max(f.minY + 12, min(w.minY, f.maxY - w.height)))
        } else {
            baseOrigin = DesktopGeometry.pinnedOrigin(for: w, within: f)
        }
        syncPanelFrame()
        UserDefaults.standard.set(NSStringFromPoint(baseOrigin), forKey: "position")
    }

    private func intersectionArea(_ screen: NSScreen) -> CGFloat {
        let r = logicalFrame.intersection(screen.frame)
        return r.isNull ? 0 : r.width * r.height
    }

    private func syncScaleMenuState() {
        scaleStandard.state = petScale == standardScale ? .on : .off
        scaleCompact.state = petScale == standardScale * 0.75 ? .on : .off
    }

    @objc func selectScale(_ sender: NSMenuItem) {
        let preference: CGFloat = sender.tag == 75 ? 0.75 : 1
        let newScale = standardScale * preference
        guard newScale != petScale else { return }
        stopStroll()
        speech.hide()
        let bottomCenterX = baseOrigin.x + Self.baseSize.width * petScale * 0.5
        petScale = newScale
        if physics.enabled { baseOrigin.x = round(bottomCenterX - Self.baseSize.width * petScale * 0.5) }
        UserDefaults.standard.set(Double(preference), forKey: "petScale")
        syncScaleMenuState()
        motion.viewScale = petScale
        settlePosition()
        if case .perched = physics.mode {
            physics.checkPerchValidity(currentOrigin: baseOrigin, scale: petScale, screen: activeScreen, ownPID: ProcessInfo.processInfo.processIdentifier)
        }
        homeX = baseOrigin.x
    }

    @objc func togglePhysics(_ sender: NSMenuItem) {
        sender.state = sender.state == .on ? .off : .on
        let on = sender.state == .on
        UserDefaults.standard.set(on, forKey: "gravityOnRelease")
        stopStroll()
        physics.enabled = on
        if on {
            _ = physics.releaseDrag(
                baseOrigin: &baseOrigin,
                scale: petScale,
                screen: activeScreen,
                ownPID: ProcessInfo.processInfo.processIdentifier
            )
            syncPanelFrame()
            if !motion.suspended {
                motion.play(spatialRestingClip())
            }
        } else {
            settlePosition()
            if !motion.suspended { motion.play(spatialRestingClip()) }
        }
    }

    @objc func toggleFocus(_ sender: NSMenuItem) {
        sender.state = sender.state == .on ? .off : .on
        UserDefaults.standard.set(sender.state == .on, forKey: "focusPassThrough")
        evaluateFocusPassThrough()
    }

    @objc func toggleLife(_ sender: NSMenuItem) {
        sender.state = sender.state == .on ? .off : .on
        UserDefaults.standard.set(sender.state == .on, forKey: sender === gestures ? "idleGestures" : "dialogueBubbles")
        if sender === gestures && sender.state == .off { stopStroll() }
        speech.hide()
        motion.lifeEnabled = gestures.state == .on || bubbles.state == .on
    }

    @objc func toggle() {
        stopStroll()
        if panel.isVisible {
            physics.stopFall()
            stopFocusWatch(restoreSolid: true)
            panel.orderOut(nil)
            syncVisibility()
            visibility.title = "显示" + displayName
        } else {
            syncPanelFrame()
            panel.orderFrontRegardless()
            syncVisibility()
            evaluateFocusPassThrough()
            visibility.title = "隐藏" + displayName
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
