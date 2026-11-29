import AppKit
import QuartzCore
import ImageIO
import Darwin

/// Atlas geometry is expressed in top-left coordinates, independently of screen scale.
struct RigPart: Decodable {
    let role: String
    let file: String
    let rect: [CGFloat]
    let grid: [Int]
    let cells: [Int]?
    // One closed path per clip cycle: x, y (points), rotation (degrees), scale.
    let path: [[CGFloat]]
}

final class RigPlayer {
    private static let highFPSClips: Set<String> = [
        "typing", "walking-left", "walking-right", "running-left", "running-right",
        "jumping", "falling", "landing", "waving", "dangling", "failed"
    ]
    private static let lowFPSClips: Set<String> = [
        "napping", "cheek-rest", "thinking", "thinking-wait", "thinking-review"
    ]
    private static let decodeOptions: CFDictionary = [
        kCGImageSourceShouldCache: false,
        kCGImageSourceShouldCacheImmediately: true
    ] as CFDictionary

    private let folder: URL
    private let catalog: [String: [RigPart]]
    private let stage = CALayer()
    private var layers: [(RigPart, CALayer)] = []
    private var idleCache: [CGImage]?
    private var clip = ""
    private var size = CGSize(width: 164, height: 192)

    init?(host: CALayer, folder: URL) {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("rig.json")),
              let catalog = try? JSONDecoder().decode([String: [RigPart]].self, from: data) else { return nil }
        self.folder = folder
        self.catalog = catalog
        stage.anchorPoint = .zero
        stage.position = .zero
        stage.isGeometryFlipped = !host.isGeometryFlipped
        host.addSublayer(stage)
    }

    func contains(_ name: String) -> Bool { catalog[name] != nil }

    func resize(_ size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        self.size = size
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        stage.bounds = CGRect(x: 0, y: 0, width: 164, height: 192)
        stage.transform = CATransform3DMakeScale(size.width / 164, size.height / 192, 1)
        CATransaction.commit()
    }

    func clear() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (_, layer) in layers {
            layer.removeAllAnimations()
            layer.contents = nil
            layer.removeFromSuperlayer()
        }
        CATransaction.commit()
        layers.removeAll(keepingCapacity: false)
        clip = ""
    }

    func suspend() {
        clear()
        idleCache = nil
        malloc_zone_pressure_relief(nil, 0)
    }

    private func decodePart(_ part: RigPart) -> CGImage? {
        autoreleasepool {
            let url = folder.appendingPathComponent(part.file) as CFURL
            guard let source = CGImageSourceCreateWithURL(url, nil) else { return nil }
            return CGImageSourceCreateImageAtIndex(source, 0, Self.decodeOptions)
        }
    }

    func load(_ name: String) -> Bool {
        if clip == name && !layers.isEmpty { return true }
        guard let parts = catalog[name],
              parts.allSatisfy({
                  $0.rect.count == 4 && $0.grid.count == 2 &&
                  $0.grid.allSatisfy({ g in g > 0 }) &&
                  !$0.path.isEmpty && $0.path.allSatisfy({ p in p.count == 4 })
              }) else { return false }

        let hadNonIdleClip = !clip.isEmpty && clip != "idle"
        // Release previous textures before allocating the next clip's bitmaps.
        clear()
        if hadNonIdleClip {
            malloc_zone_pressure_relief(nil, 0)
        }

        return autoreleasepool {
            let images: [CGImage]
            if name == "idle", let cached = idleCache, cached.count == parts.count {
                images = cached
            } else {
                var decoded: [CGImage] = []
                decoded.reserveCapacity(parts.count)
                for part in parts {
                    guard let image = decodePart(part) else {
                        decoded.removeAll()
                        malloc_zone_pressure_relief(nil, 0)
                        return false
                    }
                    decoded.append(image)
                }
                if name == "idle" { idleCache = decoded }
                images = decoded
            }

            var next: [(RigPart, CALayer)] = []
            next.reserveCapacity(parts.count)
            for (part, image) in zip(parts, images) {
                let r = part.rect, g = part.grid
                let layer = CALayer()
                layer.frame = CGRect(x: r[0], y: r[1], width: r[2], height: r[3])
                layer.contents = image
                layer.contentsRect = tile(mappedCell(0, for: part), g)
                layer.magnificationFilter = .linear
                layer.minificationFilter = .linear
                layer.contentsGravity = .resize
                layer.actions = [
                    "contents": NSNull(),
                    "contentsRect": NSNull(),
                    "bounds": NSNull(),
                    "position": NSNull(),
                    "transform": NSNull()
                ]
                next.append((part, layer))
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layers = next
            for (_, layer) in layers { stage.addSublayer(layer) }
            resize(size)
            CATransaction.commit()
            clip = name
            // Reclaim temporary WebP decoder heap buffers immediately after staging.
            malloc_zone_pressure_relief(nil, 0)
            return true
        }
    }

    private func mappedCell(_ frame: Int, for part: RigPart) -> Int {
        if let cells = part.cells, frame >= 0, frame < cells.count {
            return cells[frame]
        }
        return frame
    }

    private func tile(_ i: Int, _ g: [Int]) -> CGRect {
        let total = g[0] * g[1]
        let index = total <= 1 ? 0 : max(0, min(i, total - 1))
        return CGRect(x: CGFloat(index % g[0]) / CGFloat(g[0]), y: CGFloat(index / g[0]) / CGFloat(g[1]),
                      width: 1 / CGFloat(g[0]), height: 1 / CGFloat(g[1]))
    }

    func stop() {
        for (_, layer) in layers { layer.removeAllAnimations() }
    }

    func restStatic(frame: Int) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (part, layer) in layers {
            layer.removeAllAnimations()
            layer.contentsRect = tile(mappedCell(frame, for: part), part.grid)
            layer.transform = CATransform3DIdentity
        }
        CATransaction.commit()
    }

    private func frameRateRange(for name: String, frameCount: Int) -> CAFrameRateRange {
        if (name == "idle" && frameCount <= 1) || Self.lowFPSClips.contains(name) {
            return CAFrameRateRange(minimum: 10, maximum: 24, preferred: 15)
        }
        if Self.highFPSClips.contains(name) {
            return CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        }
        return CAFrameRateRange(minimum: 20, maximum: 60, preferred: 30)
    }

    func animate(clip name: String = "", frames: [Int], times: [NSNumber], duration: Double, repeats: Bool) {
        guard !frames.isEmpty else { return }
        let activeName = name.isEmpty ? clip : name
        let rateRange = frameRateRange(for: activeName, frameCount: frames.count)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (part, layer) in layers {
            let mapped = frames.map { mappedCell($0, for: part) }
            let lastTile = tile(mapped.last!, part.grid)
            layer.contentsRect = lastTile
            layer.transform = CATransform3DIdentity

            let totalCells = part.grid[0] * part.grid[1]
            let hasCellChanges = totalCells > 1 && Set(mapped).count > 1
            let hasTransformMotion = part.path.contains {
                abs($0[0]) > 1e-4 || abs($0[1]) > 1e-4 || abs($0[2]) > 1e-4 || abs($0[3] - 1) > 1e-4
            }

            var subAnimations: [CAAnimation] = []
            if hasCellChanges {
                let cells = CAKeyframeAnimation(keyPath: "contentsRect")
                cells.values = (mapped + [mapped.last!]).map { NSValue(rect: tile($0, part.grid)) }
                cells.keyTimes = times
                cells.calculationMode = .discrete
                cells.duration = duration
                subAnimations.append(cells)
            }
            if hasTransformMotion {
                let movement = CAKeyframeAnimation(keyPath: "transform")
                movement.values = part.path.map { p in
                    var t = CATransform3DMakeTranslation(p[0], p[1], 0)
                    t = CATransform3DRotate(t, p[2] * .pi / 180, 0, 0, 1)
                    return NSValue(caTransform3D: CATransform3DScale(t, p[3], p[3], 1))
                }
                movement.duration = duration
                subAnimations.append(movement)
            }

            if subAnimations.isEmpty {
                layer.removeAnimation(forKey: "rig")
                continue
            }

            let group = CAAnimationGroup()
            group.animations = subAnimations
            group.duration = duration
            group.repeatCount = repeats ? .infinity : 0
            group.preferredFrameRateRange = rateRange
            layer.add(group, forKey: "rig")
        }
        CATransaction.commit()
    }
}
