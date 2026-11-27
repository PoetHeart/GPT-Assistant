import AppKit
import QuartzCore
import ImageIO

/// Atlas geometry is expressed in top-left coordinates, independently of screen scale.
struct RigPart: Decodable {
    let role: String
    let file: String
    let rect: [CGFloat]
    let grid: [Int]
    // One closed path per clip cycle: x, y (points), rotation (degrees), scale.
    let path: [[CGFloat]]
}

final class RigPlayer {
    private let folder: URL
    private let catalog: [String: [RigPart]]
    private let stage = CALayer()
    private var layers: [(RigPart, CALayer)] = []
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
        for (_, layer) in layers { layer.removeFromSuperlayer() }
        layers.removeAll()
        clip = ""
    }

    func load(_ name: String) -> Bool {
        if clip == name { return true }
        guard let parts = catalog[name] else { return false }
        var next: [(RigPart, CALayer)] = []
        for part in parts {
            let r = part.rect, g = part.grid
            guard r.count == 4, g.count == 2, g.allSatisfy({ $0 > 0 }), !part.path.isEmpty,
                  part.path.allSatisfy({ $0.count == 4 }),
                  let source = CGImageSourceCreateWithURL(folder.appendingPathComponent(part.file) as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { return false }
            let layer = CALayer()
            layer.frame = CGRect(x: r[0], y: r[1], width: r[2], height: r[3])
            layer.contents = image
            layer.contentsRect = tile(0, g)
            layer.magnificationFilter = .linear
            layer.minificationFilter = .linear
            layer.contentsGravity = .resize
            next.append((part, layer))
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        clear()
        layers = next
        for (_, layer) in layers { stage.addSublayer(layer) }
        resize(size)
        CATransaction.commit()
        clip = name
        return true
    }

    private func tile(_ i: Int, _ g: [Int]) -> CGRect {
        let index = g[0] * g[1] == 1 ? 0 : i
        return CGRect(x: CGFloat(index % g[0]) / CGFloat(g[0]), y: CGFloat(index / g[0]) / CGFloat(g[1]),
                      width: 1 / CGFloat(g[0]), height: 1 / CGFloat(g[1]))
    }

    func stop() {
        for (_, layer) in layers { layer.removeAllAnimations() }
    }

    func animate(frames: [Int], times: [NSNumber], duration: Double, repeats: Bool) {
        for (part, layer) in layers {
            let cells = CAKeyframeAnimation(keyPath: "contentsRect")
            cells.values = (frames + [frames.last!]).map { NSValue(rect: tile($0, part.grid)) }
            cells.keyTimes = times
            cells.calculationMode = .discrete
            let movement = CAKeyframeAnimation(keyPath: "transform")
            movement.values = part.path.map { p in
                var t = CATransform3DMakeTranslation(p[0], p[1], 0)
                t = CATransform3DRotate(t, p[2] * .pi / 180, 0, 0, 1)
                return NSValue(caTransform3D: CATransform3DScale(t, p[3], p[3], 1))
            }
            let group = CAAnimationGroup()
            cells.duration = duration
            movement.duration = duration
            group.animations = [cells, movement]
            group.duration = duration
            group.repeatCount = repeats ? .infinity : 0
            group.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.contentsRect = tile(frames.last!, part.grid)
            CATransaction.commit()
            layer.add(group, forKey: "rig")
        }
    }
}
