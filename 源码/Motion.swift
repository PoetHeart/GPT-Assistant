import AppKit
import QuartzCore
import ImageIO
import Darwin

private struct ClipSpec: Decodable {
    let box: NSRect
    let introFrames: [Int]
    let introMs: [Int]
    let frames: [Int]
    let ms: [Int]
    let outroFrames: [Int]
    let outroMs: [Int]
    let columns: Int

    private enum CodingKeys: String, CodingKey {
        case box, introFrames, introMs, frames, ms, outroFrames, outroMs
    }

    init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(), let list = try? single.decode([Int].self) {
            box = NSRect(x: 0, y: 0, width: 192, height: 208)
            introFrames = []
            introMs = []
            ms = list
            frames = Array(list.indices)
            outroFrames = []
            outroMs = []
            columns = list.count
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let durations = try c.decode([Int].self, forKey: .ms)
        let f = try c.decodeIfPresent([Int].self, forKey: .frames) ?? Array(durations.indices)
        let inF = try c.decodeIfPresent([Int].self, forKey: .introFrames) ?? []
        let inM = try c.decodeIfPresent([Int].self, forKey: .introMs) ?? []
        let outF = try c.decodeIfPresent([Int].self, forKey: .outroFrames) ?? []
        let outM = try c.decodeIfPresent([Int].self, forKey: .outroMs) ?? []
        let b = try c.decodeIfPresent([CGFloat].self, forKey: .box) ?? [0, 0, 192, 208]
        let allFrames = f + inF + outF
        guard !f.isEmpty, f.count == durations.count,
              inF.count == inM.count, outF.count == outM.count,
              allFrames.allSatisfy({ $0 >= 0 }),
              b.count == 4, b[2] > 0, b[3] > 0 else {
            throw DecodingError.dataCorrupted(DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "Invalid clip specification"))
        }
        box = NSRect(x: b[0], y: b[1], width: b[2], height: b[3])
        introFrames = inF
        introMs = inM
        frames = f
        ms = durations
        outroFrames = outF
        outroMs = outM
        columns = (allFrames.max() ?? 0) + 1
    }
}

final class Motion: NSObject, CAAnimationDelegate {
    private enum Phase: String { case intro, main, outro }
    private static let repeatingClips: Set<String> = [
        "typing", "thinking", "thinking-wait", "thinking-review",
        "running-left", "running-right",
        "walking-left", "walking-right",
        "perch-dangle", "peek-left", "peek-right",
        "dangling", "falling"
    ]
    private static let ambientRests: Set<String> = ["idle", "perch-dangle"]

    private let layer: CALayer
    private let rig: RigPlayer?
    private let folder: URL
    private let clips: [String: ClipSpec]
    private var cachedIdle: CGImage?
    private var loaded = ""
    private var currentPhase: Phase = .main
    private var pauseTimer: Timer?
    private var generation = 0
    private(set) var name = ""
    private(set) var box = NSRect(x: 0, y: 0, width: 192, height: 208)
    var onBoxChange: ((NSRect) -> Void)?
    var viewScale: CGFloat = 1.0
    private var lifeDeadline: TimeInterval?
    var idleOpportunity: (() -> String?)?
    var lifeEnabled = true { didSet { resetIdleSchedule() } }
    func resetIdleSchedule() {
        lifeDeadline = nil
        let r = resting()
        if !suspended && Self.ambientRests.contains(r) { play(r) }
    }
    var resting: () -> String = { "idle" }
    var suspended = false {
        didSet {
            if suspended {
                lifeDeadline = nil
                cancel()
                rig?.suspend()
                layer.contents = nil
                loaded = ""
                malloc_zone_pressure_relief(nil, 0)
            } else {
                play(resting())
            }
        }
    }
    var lowPower = false { didSet { if oldValue != lowPower && !suspended { lifeDeadline = nil; play(resting()) } } }

    init(layer: CALayer, folder: URL) throws {
        self.layer = layer
        self.folder = folder
        rig = RigPlayer(host: layer, folder: folder)
        clips = try JSONDecoder().decode([String: ClipSpec].self, from: Data(contentsOf: folder.appendingPathComponent("clips.json")))
        if let idleSpec = clips["idle"] { box = idleSpec.box }
        super.init()
        layer.contentsGravity = .resize
        layer.magnificationFilter = .linear
        layer.minificationFilter = .linear
        layer.actions = [
            "contents": NSNull(),
            "contentsRect": NSNull(),
            "bounds": NSNull(),
            "position": NSNull(),
            "transform": NSNull()
        ]
    }

    func layout(in size: CGSize) { rig?.resize(size) }

    func hasClip(_ clip: String) -> Bool { clips[clip] != nil }

    private func cancel() {
        rig?.stop()
        generation += 1
        pauseTimer?.invalidate()
        pauseTimer = nil
        layer.removeAnimation(forKey: "motion")
        layer.transform = CATransform3DIdentity
    }

    static func loadSprite(at file: URL, columns: Int, box: NSRect) -> CGImage? {
        autoreleasepool {
            let boxW = Int(box.width.rounded()), boxH = Int(box.height.rounded())
            let opts: CFDictionary = [
                kCGImageSourceShouldCache: false,
                kCGImageSourceShouldCacheImmediately: true
            ] as CFDictionary
            guard columns > 0, boxW > 0, boxH > 0,
                  let src = CGImageSourceCreateWithURL(file as CFURL, nil),
                  let raw = CGImageSourceCreateImageAtIndex(src, 0, opts),
                  raw.height >= boxH, raw.height % boxH == 0 else { return nil }
            let scale = raw.height / boxH
            guard raw.width == boxW * columns * scale else { return nil }
            guard scale == 1 && boxW == 192 && boxH == 208 else { return raw }
            let w = raw.width, h = raw.height
            let space = raw.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
            guard let ctx = CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ), let pixels = ctx.data?.assumingMemoryBound(to: UInt32.self) else { return raw }
            ctx.draw(raw, in: CGRect(x: 0, y: 0, width: w, height: h))
            let bytes = UnsafeMutableRawPointer(pixels).assumingMemoryBound(to: UInt8.self)
            for i in 0..<(w * h) where bytes[i &* 4 &+ 3] < 16 { pixels[i] = 0 }
            return ctx.makeImage() ?? raw
        }
    }

    private func spriteURL(for clip: String) -> URL {
        let webp = folder.appendingPathComponent(clip + ".webp")
        if FileManager.default.fileExists(atPath: webp.path) { return webp }
        return folder.appendingPathComponent(clip + ".png")
    }

    private func loadAndBind(_ clip: String, spec: ClipSpec) -> Bool {
        autoreleasepool {
            if let rig, rig.contains(clip) {
                layer.contents = nil
                guard rig.load(clip) else { return false }
                if box != spec.box { box = spec.box; onBoxChange?(spec.box) }
                loaded = clip
                return true
            }
            rig?.clear()
            if loaded != clip {
                let hadNonIdle = !loaded.isEmpty && loaded != "idle"
                layer.contents = nil
                if hadNonIdle { malloc_zone_pressure_relief(nil, 0) }

                let img: CGImage
                if clip == "idle", let cached = cachedIdle {
                    img = cached
                } else {
                    let file = spriteURL(for: clip)
                    guard let decoded = Self.loadSprite(at: file, columns: spec.columns, box: spec.box) else { return false }
                    if clip == "idle" { cachedIdle = decoded }
                    img = decoded
                    malloc_zone_pressure_relief(nil, 0)
                }
                if box != spec.box {
                    box = spec.box
                    onBoxChange?(spec.box)
                }
                layer.contents = img
                loaded = clip
            } else if box != spec.box {
                box = spec.box
                onBoxChange?(spec.box)
            }
            return true
        }
    }

    func play(_ requestedClip: String) {
        let clip = clips[requestedClip] != nil ? requestedClip : "idle"
        guard !suspended, let spec = clips[clip], !spec.ms.isEmpty else {
            cancel()
            return
        }

        if clip == "idle", loaded != "idle", !loaded.isEmpty, currentPhase != .outro,
           let prevSpec = clips[loaded], !prevSpec.outroFrames.isEmpty {
            cancel()
            name = "idle"
            currentPhase = .outro
            runKeyframes(frames: prevSpec.outroFrames, ms: prevSpec.outroMs, columns: prevSpec.columns, repeating: false, phase: .outro)
            return
        }

        let wasSameActiveClip = (loaded == clip && name == clip && currentPhase != .outro)
        cancel()
        if !Self.ambientRests.contains(clip) { lifeDeadline = nil }
        guard loadAndBind(clip, spec: spec) else { return }
        name = clip

        if clip == "idle" {
            enterIdleRest(spec)
        } else if !spec.introFrames.isEmpty && !wasSameActiveClip {
            currentPhase = .intro
            runKeyframes(frames: spec.introFrames, ms: spec.introMs, columns: spec.columns, repeating: false, phase: .intro)
        } else {
            currentPhase = .main
            animateMain(spec)
            if clip == "perch-dangle" { schedulePerchOpportunityIfNeeded() }
        }
    }

    private func schedulePerchOpportunityIfNeeded() {
        guard lifeEnabled else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if lifeDeadline == nil {
            lifeDeadline = now + Double.random(in: lowPower ? 50...95 : 24...48)
        }
        let delay = max(1.0, (lifeDeadline ?? (now + 30)) - now)
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            guard let self, !self.suspended, self.resting() == "perch-dangle", self.name == "perch-dangle" else { return }
            self.lifeDeadline = nil
            if let action = self.idleOpportunity?() { self.play(action) }
            else { self.schedulePerchOpportunityIfNeeded() }
        }
        timer.tolerance = 0.5
        pauseTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func enterIdleRest(_ spec: ClipSpec) {
        currentPhase = .main
        let unitWidth = 1 / Double(spec.columns)
        layer.contentsRect = CGRect(x: Double(spec.frames[0]) * unitWidth, y: 0, width: unitWidth, height: 1)
        let now = ProcessInfo.processInfo.systemUptime
        if lifeEnabled && lifeDeadline == nil {
            lifeDeadline = now + Double.random(in: lowPower ? 45...90 : 20...45)
        }
        let delay = min(lowPower ? 10.0 : 4.0, max(0, (lifeDeadline ?? .infinity) - now))
        if rig?.contains("idle") == true {
            if lowPower {
                rig?.restStatic(frame: spec.frames[0])
            } else {
                rig?.animate(clip: "idle", frames: [spec.frames[0]], times: [0, 1], duration: 3.2, repeats: true)
            }
        }
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            guard let self, !self.suspended, self.resting() == "idle" else { return }
            if let deadline = self.lifeDeadline, ProcessInfo.processInfo.systemUptime >= deadline {
                self.lifeDeadline = nil
                if let action = self.idleOpportunity?() { self.play(action); return }
            }
            self.animateMain(spec)
        }
        timer.tolerance = 0.3
        pauseTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func animateMain(_ spec: ClipSpec) {
        guard !suspended else { return }
        let repeating = Self.repeatingClips.contains(name)
        runKeyframes(frames: spec.frames, ms: spec.ms, columns: spec.columns, repeating: repeating, phase: .main)
    }

    private func runKeyframes(frames: [Int], ms: [Int], columns: Int, repeating: Bool, phase: Phase) {
        guard !frames.isEmpty, frames.count == ms.count else { return }
        let total = Double(ms.reduce(0, +))
        let duration = total / 1000 * (lowPower && (repeating || name == "idle") ? 1.6 : 1)
        var time = 0.0
        let times = ms.map { stepMs -> NSNumber in
            defer { time += Double(stepMs) }
            return NSNumber(value: time / total)
        } + [1]

        if rig?.contains(loaded) == true {
            rig?.animate(clip: name, frames: frames, times: times, duration: duration, repeats: repeating)
            if repeating {
                layer.removeAnimation(forKey: "motion")
                return
            }
            let completion = CABasicAnimation(keyPath: "opacity")
            completion.fromValue = 1.0
            completion.toValue = 1.0
            completion.duration = duration
            completion.setValue(generation, forKey: "generation")
            completion.setValue(phase.rawValue, forKey: "phase")
            completion.delegate = self
            layer.add(completion, forKey: "motion")
            return
        }

        let unitWidth = 1 / Double(columns)
        layer.contentsRect = CGRect(x: Double(frames[0]) * unitWidth, y: 0, width: unitWidth, height: 1)

        let anim = CAKeyframeAnimation(keyPath: "contentsRect")
        let rects = frames.map { NSValue(rect: NSRect(x: Double($0) * unitWidth, y: 0, width: unitWidth, height: 1)) }
        anim.values = rects + [rects.last!]
        anim.keyTimes = times
        anim.calculationMode = .discrete
        anim.duration = duration
        anim.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 60, preferred: repeating ? 30 : 30)
        if repeating {
            anim.repeatCount = .infinity
        } else {
            anim.setValue(generation, forKey: "generation")
            anim.setValue(phase.rawValue, forKey: "phase")
            anim.delegate = self
        }
        layer.add(anim, forKey: "motion")
    }

    func animationDidStop(_ anim: CAAnimation, finished: Bool) {
        guard finished, !suspended, anim.value(forKey: "generation") as? Int == generation else { return }
        let finishedPhase = (anim.value(forKey: "phase") as? String).flatMap(Phase.init(rawValue:)) ?? .main
        switch finishedPhase {
        case .intro:
            guard let spec = clips[name] else { return }
            currentPhase = .main
            animateMain(spec)
            if name == "perch-dangle" { schedulePerchOpportunityIfNeeded() }
        case .outro:
            let r = resting()
            if r == "idle", let idleSpec = clips["idle"], loadAndBind("idle", spec: idleSpec) {
                name = "idle"
                enterIdleRest(idleSpec)
            } else {
                play(r)
            }
        case .main:
            play(resting())
        }
    }
}
