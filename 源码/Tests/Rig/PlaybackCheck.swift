import AppKit
import QuartzCore
import Darwin

// Run against Companion in an isolated application bundle. Capture only timing,
// texture coordinates and the process RSS at the live window display callback.
@MainActor final class PlaybackCheck: NSObject {
    let pet: Companion
    private var link: CADisplayLink!
    private var scenario = 0
    private let names = ["typing", "walking-right", "jumping"]
    private var times: [CFTimeInterval] = []
    private var last: CFTimeInterval = 0
    private var start: CFTimeInterval = 0
    private var peak: UInt64 = 0

    init(_ pet: Companion) { self.pet = pet }

    func run() {
        let root = Bundle.main.resourceURL!.appendingPathComponent("动作")
        let data = try! Data(contentsOf: root.appendingPathComponent("clips.json"))
        let clips = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
        precondition(clips.count == 30)
        for name in clips.keys.sorted() {
            pet.motion.play(name)
            precondition(pet.motion.name == name && (pet.pet.layer?.sublayers?.first?.sublayers?.count ?? 0) >= 4)
        }

        func activity(_ clip: String) {
            pet.watcher.deliver?(Activity(clip: clip, count: 1, status: clip), pet.epoch)
            precondition(pet.motion.name == clip)
        }
        activity("thinking")
        let saved = pet.baseOrigin
        activity("typing")
        pet.pet.tap?()
        precondition(pet.motion.name == "typing" && pet.baseOrigin == saved)
        pet.pet.dragStarted?()
        pet.pet.dragMoved?(-20, 12, -20)
        pet.pet.moved?()
        let released = pet.baseOrigin
        activity("thinking-review")
        activity("thinking-wait")
        precondition(pet.baseOrigin == released && !pet.physics.enabled)
        pet.watcher.deliver?(Activity(ending: .completed, status: "idle"), pet.epoch)
        precondition(pet.motion.name == "jumping")
        pet.selectScale(pet.scaleCompact)
        pet.toggle()
        precondition(pet.motion.suspended)
        pet.toggle()
        pet.selectScale(pet.scaleStandard)
        precondition(!pet.motion.suspended && pet.baseOrigin == released)
        let screen = NSScreen.main!
        let area = screen.visibleFrame
        let testWindow = NSWindow(contentRect: CGRect(x: area.midX - 180, y: area.midY - 190, width: 360, height: 180),
                                  styleMask: [.titled], backing: .buffered, defer: false)
        testWindow.title = "小龙娘 · 窗沿测试"
        testWindow.orderFrontRegardless()
        // The fixture window lives in this test process. Include it as a potential support.
        let deadline = Date().addingTimeInterval(2)
        while Date() < deadline {
            if DesktopGeometry.queryOnScreenWindows().contains(where: { $0.windowID == testWindow.windowNumber }) { break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        let spatial = SpatialPhysics()
        var origin = CGPoint(x: testWindow.frame.midX - 96, y: testWindow.frame.maxY - SpatialPhysics.seatOffset)
        guard case .perched(let id, _) = spatial.releaseDrag(baseOrigin: &origin, scale: 1, screen: screen, ownPID: -1),
              id == testWindow.windowNumber else { fatalError("Test window ledge was not acquired") }
        pet.motion.play("perch-dangle")
        precondition(pet.motion.name == "perch-dangle")
        for (x, side) in [(screen.frame.minX, EdgeSide.left), (screen.frame.maxX - 192, EdgeSide.right)] {
            origin = CGPoint(x: x, y: area.midY)
            precondition(spatial.releaseDrag(baseOrigin: &origin, scale: 1, screen: screen, ownPID: -1) == .edgePeek(side))
        }
        spatial.cancelAll()
        testWindow.orderOut(nil)
        pet.pause("screen", true)
        precondition(pet.motion.suspended)
        pet.pause("screen", false)
        precondition(!pet.motion.suspended)
        print("PASS all 30 clip loads, task transitions, tap, drag, scale, hide and resume.")
        print("WINDOW", pet.panel.windowNumber)
        fflush(stdout)
        link = pet.pet.displayLink(target: self, selector: #selector(tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        begin()
    }

    private func begin() {
        pet.motion.resting = { [weak self] in
            guard let self else { return "idle" }
            return names[scenario]
        }
        pet.motion.play(names[scenario])
        last = 0; peak = 0; times = []
        start = CACurrentMediaTime()
    }

    @objc private func tick(_ display: CADisplayLink) {
        let now = CACurrentMediaTime()
        guard now - start >= 0.4 else { return }
        if last > 0 { times.append(now-last) }
        last = now
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info)/MemoryLayout<natural_t>.stride)
        let status = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        if status == KERN_SUCCESS { peak = max(peak, info.resident_size) }
        guard now - start >= 8.4 else { return }
        let sorted=times.sorted()
        let missed = times.reduce(0) { $0 + max(0, Int(($1 * 60).rounded()) - 1) }
        print(String(format: "%@ samples=%d median_ms=%.2f p95_ms=%.2f estimated_missed=%d peak_RSS_MiB=%.1f",
                     names[scenario],times.count,1000*sorted[sorted.count/2],
                     1000*sorted[Int(Double(sorted.count-1)*0.95)],missed,Double(peak)/1048576))
        fflush(stdout)
        scenario += 1
        if scenario == names.count { link.invalidate(); NSApp.terminate(nil) }
        else { begin() }
    }
}
