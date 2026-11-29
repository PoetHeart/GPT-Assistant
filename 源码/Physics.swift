import AppKit

enum EdgeSide: String, Equatable {
    case left, right
}

enum SpatialMode: Equatable {
    case ground
    case perched(windowID: Int, offsetFromLeft: CGFloat)
    case edgePeek(EdgeSide)
    case airborne
}

struct WindowCandidate: Equatable {
    let windowID: Int
    let ownerPID: pid_t
    let ownerName: String
    let frame: NSRect // AppKit global coordinates (origin bottom-left of primary screen)
}

struct WindowLedge: Equatable {
    let windowID: Int
    let ownerName: String
    let windowFrame: NSRect
    let visibleSpans: [ClosedRange<CGFloat>]
    var y: CGFloat { windowFrame.maxY }
}

enum DesktopGeometry {
    static func pinnedOrigin(for pet: NSRect, within area: NSRect) -> NSPoint {
        NSPoint(
            x: round(max(area.minX, min(pet.minX, area.maxX - pet.width))),
            y: round(max(area.minY, min(pet.minY, area.maxY - pet.height)))
        )
    }

    static func subtractSpan(_ spans: [ClosedRange<CGFloat>], removing cut: ClosedRange<CGFloat>) -> [ClosedRange<CGFloat>] {
        var result = [ClosedRange<CGFloat>]()
        for span in spans {
            if cut.upperBound <= span.lowerBound || cut.lowerBound >= span.upperBound {
                result.append(span)
            } else {
                if cut.lowerBound > span.lowerBound {
                    result.append(span.lowerBound...cut.lowerBound)
                }
                if cut.upperBound < span.upperBound {
                    result.append(cut.upperBound...span.upperBound)
                }
            }
        }
        return result
    }

    // Extract exposed top titlebar ledges from front-to-back ordered window list, clipping occluded intervals.
    static func visibleLedges(
        from frontToBackWindows: [WindowCandidate],
        ownPID: pid_t,
        within visibleArea: NSRect,
        headroomRequired: CGFloat,
        minSpanWidth: CGFloat
    ) -> [WindowLedge] {
        var occluders = [NSRect]()
        var ledges = [WindowLedge]()
        let maxPerchY = visibleArea.maxY - headroomRequired
        let minPerchY = visibleArea.minY + 36

        for win in frontToBackWindows where win.ownerPID != ownPID {
            let f = win.frame
            guard f.width >= 200, f.height >= 90 else {
                occluders.append(f)
                continue
            }
            let topY = f.maxY
            if topY >= minPerchY && topY <= maxPerchY {
                let left = max(visibleArea.minX + 8, f.minX + 20)
                let right = min(visibleArea.maxX - 8, f.maxX - 20)
                if right - left >= minSpanWidth {
                    var spans: [ClosedRange<CGFloat>] = [left...right]
                    for occ in occluders where occ.minY <= topY - 2 && occ.maxY >= topY + 2 {
                        spans = subtractSpan(spans, removing: occ.minX...occ.maxX)
                        if spans.isEmpty { break }
                    }
                    let valid = spans.filter { ($0.upperBound - $0.lowerBound) >= minSpanWidth }
                    if !valid.isEmpty {
                        ledges.append(WindowLedge(windowID: win.windowID, ownerName: win.ownerName, windowFrame: f, visibleSpans: valid))
                    }
                }
            }
            occluders.append(f)
        }
        return ledges
    }

    static func queryOnScreenWindows() -> [WindowCandidate] {
        autoreleasepool {
            let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
            guard primaryHeight > 0,
                  let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
                return []
            }
            var out = [WindowCandidate]()
            out.reserveCapacity(list.count)
            for entry in list {
                guard (entry[kCGWindowLayer as String] as? Int) == 0,
                      let alpha = entry[kCGWindowAlpha as String] as? Double, alpha > 0.15,
                      let wid = entry[kCGWindowNumber as String] as? Int,
                      let pid = entry[kCGWindowOwnerPID as String] as? pid_t,
                      let bounds = entry[kCGWindowBounds as String] as? [String: CGFloat],
                      let qx = bounds["X"], let qy = bounds["Y"],
                      let qw = bounds["Width"], let qh = bounds["Height"],
                      qw > 40, qh > 40 else { continue }
                let owner = (entry[kCGWindowOwnerName as String] as? String) ?? ""
                let appKitRect = NSRect(x: qx, y: primaryHeight - (qy + qh), width: qw, height: qh)
                out.append(WindowCandidate(windowID: wid, ownerPID: pid, ownerName: owner, frame: appKitRect))
            }
            return out
        }
    }

    // Find the highest exposed ledge close to `seatY` whose unoccluded span contains `centerX`.
    static func snapLedge(centerX: CGFloat, seatY: CGFloat, tolerance: CGFloat, ledges: [WindowLedge]) -> WindowLedge? {
        ledges
            .filter { abs($0.y - seatY) <= tolerance && $0.visibleSpans.contains(where: { $0.contains(centerX) }) }
            .min(by: { abs($0.y - seatY) < abs($1.y - seatY) })
    }

    // Swept downward collision check between prevSeatY and nextSeatY.
    static func crossedLedge(centerX: CGFloat, prevSeatY: CGFloat, nextSeatY: CGFloat, ledges: [WindowLedge]) -> WindowLedge? {
        guard nextSeatY <= prevSeatY else { return nil }
        return ledges
            .filter { ledge in
                prevSeatY >= ledge.y - 6 && nextSeatY <= ledge.y &&
                ledge.visibleSpans.contains(where: { $0.contains(centerX) })
            }
            .max(by: { $0.y < $1.y })
    }
}

final class SpatialPhysics {
    // Hip height in the common logical coordinate system.
    static let seatOffset: CGFloat = {
        switch Bundle.main.object(forInfoDictionaryKey: "DragonEdition") as? String {
        case "Q版": return 28
        case "原版": return 92
        default: return 70
        }
    }()
    static let gravity: CGFloat = 1850      // Downward acceleration in pt/s^2
    static let trimMinX: CGFloat = 14       // Left trim offset of unified 164x192 box inside 192x208
    static let trimMaxX: CGFloat = 178      // Right trim edge (14 + 164)

    private(set) var mode: SpatialMode = .ground
    var enabled = true {
        didSet {
            if !enabled {
                stopFall()
                stopPerchWatch()
                if mode != .ground { mode = .ground }
            }
        }
    }

    var onStepPosition: ((NSPoint) -> Void)?
    var onLanded: ((SpatialMode, Bool) -> Void)? // (newMode, fromFall)
    var onSlipFromPerch: (() -> Void)?

    private var fallTimer: Timer?
    private var perchTimer: Timer?
    private var perchInterval: TimeInterval = 0.25
    private var stationaryPerchTicks = 0
    private var vx: CGFloat = 0
    private var vy: CGFloat = 0
    private var lastVelSampleTime: TimeInterval = 0
    private var lastVelSamplePoint: NSPoint = .zero
    private var trackedVelocity: CGPoint = .zero

    func beginDrag(at mousePoint: NSPoint) {
        stopFall()
        stopPerchWatch()
        mode = .airborne
        lastVelSampleTime = ProcessInfo.processInfo.systemUptime
        lastVelSamplePoint = mousePoint
        trackedVelocity = .zero
    }

    func recordDragSample(at mousePoint: NSPoint) {
        let now = ProcessInfo.processInfo.systemUptime
        let dt = now - lastVelSampleTime
        guard dt >= 0.008 else { return }
        let instVX = CGFloat(mousePoint.x - lastVelSamplePoint.x) / CGFloat(dt)
        let instVY = CGFloat(mousePoint.y - lastVelSamplePoint.y) / CGFloat(dt)
        trackedVelocity.x = trackedVelocity.x * 0.55 + instVX * 0.45
        trackedVelocity.y = trackedVelocity.y * 0.55 + instVY * 0.45
        lastVelSampleTime = now
        lastVelSamplePoint = mousePoint
    }

    func isHighAboveSupport(baseOrigin: NSPoint, scale: CGFloat, screen: NSScreen) -> Bool {
        let floorY = screen.visibleFrame.minY
        return baseOrigin.y - floorY > 28 * scale
    }

    func releaseDrag(
        baseOrigin: inout NSPoint,
        scale: CGFloat,
        screen: NSScreen,
        ownPID: pid_t
    ) -> SpatialMode {
        stopFall()
        stopPerchWatch()

        let fullScreen = screen.frame
        let visible = screen.visibleFrame
        let logicalW = 192 * scale
        let logicalH = 208 * scale

        guard enabled else {
            let pet = NSRect(origin: baseOrigin, size: NSSize(width: logicalW, height: logicalH))
            baseOrigin = DesktopGeometry.pinnedOrigin(for: pet, within: visible)
            mode = .ground
            return mode
        }

        // 1. Screen left/right bezel peek-a-boo snap!
        let panelLeft = baseOrigin.x + Self.trimMinX * scale
        let panelRight = baseOrigin.x + Self.trimMaxX * scale
        if panelLeft <= fullScreen.minX + 26 * scale {
            baseOrigin.x = round(fullScreen.minX - Self.trimMinX * scale)
            baseOrigin.y = round(max(visible.minY + 12, min(baseOrigin.y, visible.maxY - logicalH)))
            mode = .edgePeek(.left)
            return mode
        }
        if panelRight >= fullScreen.maxX - 26 * scale {
            baseOrigin.x = round(fullScreen.maxX - Self.trimMaxX * scale)
            baseOrigin.y = round(max(visible.minY + 12, min(baseOrigin.y, visible.maxY - logicalH)))
            mode = .edgePeek(.right)
            return mode
        }

        let centerX = baseOrigin.x + 96 * scale
        let seatY = baseOrigin.y + Self.seatOffset * scale
        let windows = DesktopGeometry.queryOnScreenWindows()
        let ledges = DesktopGeometry.visibleLedges(
            from: windows, ownPID: ownPID, within: visible,
            headroomRequired: 148 * scale, minSpanWidth: 52 * scale
        )

        // Check freshness of release velocity (if user held mouse still for >0.12s before releasing, zero throw velocity)
        let idleBeforeRelease = ProcessInfo.processInfo.systemUptime - lastVelSampleTime > 0.12
        let releaseVX = idleBeforeRelease ? 0 : max(-380, min(380, trackedVelocity.x * 0.55))
        let releaseVY = idleBeforeRelease ? 0 : max(-500, min(420, trackedVelocity.y * 0.45))

        // 2. Direct snap onto nearby window titlebar ledge when gently placed
        if abs(releaseVY) < 180,
           let ledge = DesktopGeometry.snapLedge(centerX: centerX, seatY: seatY, tolerance: 24 * scale, ledges: ledges) {
            baseOrigin.x = round(max(visible.minX, min(baseOrigin.x, visible.maxX - logicalW)))
            baseOrigin.y = round(ledge.y - Self.seatOffset * scale)
            let offset = (baseOrigin.x + 96 * scale) - ledge.windowFrame.minX
            mode = .perched(windowID: ledge.windowID, offsetFromLeft: offset)
            startPerchWatch(scale: scale, ownPID: ownPID)
            return mode
        }

        // 3. Already resting at desktop floor
        if baseOrigin.y <= visible.minY + 6 && releaseVY <= 40 {
            baseOrigin.x = round(max(visible.minX, min(baseOrigin.x, visible.maxX - logicalW)))
            baseOrigin.y = round(visible.minY)
            mode = .ground
            return mode
        }

        // 4. Airborne -> start gravity drop!
        mode = .airborne
        startFall(from: baseOrigin, initialVX: releaseVX, initialVY: releaseVY, scale: scale, screen: screen, ownPID: ownPID)
        return mode
    }

    func startFall(
        from startOrigin: NSPoint,
        initialVX: CGFloat = 0,
        initialVY: CGFloat = 0,
        scale: CGFloat,
        screen: NSScreen,
        ownPID: pid_t
    ) {
        stopFall()
        stopPerchWatch()
        mode = .airborne
        vx = initialVX
        vy = initialVY

        let visible = screen.visibleFrame
        let logicalW = 192 * scale
        let logicalH = 208 * scale
        let ledges = DesktopGeometry.visibleLedges(
            from: DesktopGeometry.queryOnScreenWindows(),
            ownPID: ownPID, within: visible,
            headroomRequired: 148 * scale, minSpanWidth: 52 * scale
        )

        var pos = startOrigin
        var lastTick = ProcessInfo.processInfo.systemUptime

        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] t in
            guard let self else { t.invalidate(); return }
            let now = ProcessInfo.processInfo.systemUptime
            let dt = CGFloat(min(0.05, max(0.004, now - lastTick)))
            lastTick = now

            let prevSeatY = pos.y + Self.seatOffset * scale
            self.vy -= Self.gravity * dt
            self.vx *= pow(0.30, dt)

            var nextX = pos.x + self.vx * dt
            var nextY = pos.y + self.vy * dt
            if nextX < visible.minX { nextX = visible.minX; self.vx = -self.vx * 0.25 }
            if nextX > visible.maxX - logicalW { nextX = visible.maxX - logicalW; self.vx = -self.vx * 0.25 }
            if nextY > visible.maxY - logicalH { nextY = visible.maxY - logicalH; self.vy = min(0, self.vy) }

            let centerX = nextX + 96 * scale
            let nextSeatY = nextY + Self.seatOffset * scale

            // Check window titlebar landing first
            if self.vy <= 0,
               let hitLedge = DesktopGeometry.crossedLedge(centerX: centerX, prevSeatY: prevSeatY, nextSeatY: nextSeatY, ledges: ledges) {
                let landed = NSPoint(x: round(nextX), y: round(hitLedge.y - Self.seatOffset * scale))
                self.stopFall()
                let offset = (landed.x + 96 * scale) - hitLedge.windowFrame.minX
                self.mode = .perched(windowID: hitLedge.windowID, offsetFromLeft: offset)
                self.onStepPosition?(landed)
                self.startPerchWatch(scale: scale, ownPID: ownPID)
                self.onLanded?(self.mode, true)
                return
            }

            // Check desktop floor landing
            if nextY <= visible.minY {
                let landed = NSPoint(x: round(nextX), y: round(visible.minY))
                self.stopFall()
                self.mode = .ground
                self.onStepPosition?(landed)
                self.onLanded?(.ground, true)
                return
            }

            pos = NSPoint(x: round(nextX), y: round(nextY))
            self.onStepPosition?(pos)
        }
        timer.tolerance = 0.003
        fallTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func checkPerchValidity(currentOrigin: NSPoint, scale: CGFloat, screen: NSScreen, ownPID: pid_t) {
        guard case let .perched(targetWID, offsetFromLeft) = mode else {
            stopPerchWatch()
            return
        }
        guard enabled else {
            stopPerchWatch()
            mode = .ground
            return
        }
        let visible = screen.visibleFrame
        let windows = DesktopGeometry.queryOnScreenWindows()
        let ledges = DesktopGeometry.visibleLedges(
            from: windows, ownPID: ownPID, within: visible,
            headroomRequired: 148 * scale, minSpanWidth: 52 * scale
        )
        guard let ledge = ledges.first(where: { $0.windowID == targetWID }) else {
            // Window closed, minimized, hidden, or its titlebar got covered -> slip and fall!
            stopPerchWatch()
            onSlipFromPerch?()
            startFall(from: currentOrigin, scale: scale, screen: screen, ownPID: ownPID)
            return
        }

        // Follow the perched window if the user moved or resized it!
        let desiredCenterX = ledge.windowFrame.minX + offsetFromLeft
        guard ledge.visibleSpans.contains(where: { $0.contains(desiredCenterX) }) else {
            // Perched spot got covered by another window or shrunk past her feet -> slip and fall!
            stopPerchWatch()
            onSlipFromPerch?()
            startFall(from: currentOrigin, scale: scale, screen: screen, ownPID: ownPID)
            return
        }

        let logicalW = 192 * scale
        let newOrigin = NSPoint(
            x: round(max(visible.minX, min(desiredCenterX - 96 * scale, visible.maxX - logicalW))),
            y: round(ledge.y - Self.seatOffset * scale)
        )
        if abs(newOrigin.x - currentOrigin.x) >= 1 || abs(newOrigin.y - currentOrigin.y) >= 1 {
            stationaryPerchTicks = 0
            if perchInterval > 0.2 { schedulePerchTimer(interval: 0.2, tolerance: 0.05) }
            onStepPosition?(newOrigin)
        } else {
            stationaryPerchTicks += 1
            if stationaryPerchTicks >= 8 && perchInterval < 0.55 {
                schedulePerchTimer(interval: 0.6, tolerance: 0.2)
            }
        }
    }

    private func schedulePerchTimer(interval: TimeInterval, tolerance: TimeInterval) {
        perchTimer?.invalidate()
        perchInterval = interval
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            self?.onPerchTick?()
        }
        timer.tolerance = tolerance
        perchTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func startPerchWatch(scale: CGFloat, ownPID: pid_t) {
        stationaryPerchTicks = 0
        schedulePerchTimer(interval: 0.25, tolerance: 0.08)
    }

    var onPerchTick: (() -> Void)?

    func stopFall() {
        fallTimer?.invalidate()
        fallTimer = nil
    }

    func stopPerchWatch() {
        perchTimer?.invalidate()
        perchTimer = nil
        stationaryPerchTicks = 0
    }

    func cancelAll() {
        stopFall()
        stopPerchWatch()
    }
}
