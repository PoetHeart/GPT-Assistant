import AppKit
import QuartzCore
import ImageIO

final class Motion: NSObject, CAAnimationDelegate {
    private let layer: CALayer
    private let folder: URL
    private let timings: [String: [Int]]
    private var loaded = ""
    private var pauseTimer: Timer?
    private var generation = 0
    private(set) var name = ""
    var resting: () -> String = { "idle" }
    var suspended = false { didSet { if suspended { cancel() } else { play(resting()) } } }
    var lowPower = false { didSet { if oldValue != lowPower && !suspended { play(resting()) } } }

    init(layer: CALayer, folder: URL) throws {
        self.layer = layer
        self.folder = folder
        timings = try JSONDecoder().decode([String: [Int]].self, from: Data(contentsOf: folder.appendingPathComponent("clips.json")))
        super.init()
        layer.contentsGravity = .resize
        layer.magnificationFilter = .linear
        layer.minificationFilter = .linear
        layer.actions = ["contents": NSNull(), "contentsRect": NSNull(), "bounds": NSNull(), "position": NSNull()]
    }

    private func cancel() {
        generation += 1
        pauseTimer?.invalidate()
        pauseTimer = nil
        layer.removeAnimation(forKey: "motion")
    }

    func play(_ clip: String) {
        cancel()
        guard !suspended, let ms = timings[clip], !ms.isEmpty else { return }
        if loaded != clip {
            let file = folder.appendingPathComponent(clip + ".png")
            guard let src = CGImageSourceCreateWithURL(file as CFURL, nil),
                  let img = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
                  img.width == 192 * ms.count, img.height == 208 else { return }
            layer.contents = img
            loaded = clip
        }
        name = clip
        let first = CGRect(x: 0, y: 0, width: 1 / Double(ms.count), height: 1)
        layer.contentsRect = first
        if clip == "idle" {
            // Leave a static layer between short idle gestures.
            let timer = Timer(timeInterval: lowPower ? 10 : 4, repeats: false) { [weak self] _ in self?.animate(ms) }
            timer.tolerance = 0.5
            pauseTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        } else { animate(ms) }
    }

    private func animate(_ ms: [Int]) {
        guard !suspended else { return }
        let repeating = ["typing", "waiting", "review"].contains(name)
        let animation = CAKeyframeAnimation(keyPath: "contentsRect")
        let total = Double(ms.reduce(0,+))
        var time = 0.0
        let times = ms.map { duration -> NSNumber in
            defer { time += Double(duration) }
            return NSNumber(value: time / total)
        }
        let width = 1 / Double(ms.count)
        let rects = ms.indices.map { NSValue(rect: NSRect(x: Double($0)*width, y: 0, width: width, height: 1)) }
        animation.values = rects + [rects.last!]
        animation.keyTimes = times + [1]
        animation.calculationMode = .discrete
        animation.duration = total/1000 * (lowPower && (repeating || name == "idle") ? 1.6 : 1)
        if repeating { animation.repeatCount = .infinity }
        else {
            animation.setValue(generation, forKey: "generation")
            animation.delegate = self
        }
        layer.add(animation, forKey: "motion")
    }

    func animationDidStop(_ anim: CAAnimation, finished: Bool) {
        guard finished, !suspended, anim.value(forKey: "generation") as? Int == generation else { return }
        play(resting())
    }
}
