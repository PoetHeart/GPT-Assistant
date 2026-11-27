import AppKit
import Vision
import ImageIO
import UniformTypeIdentifiers
import zlib

let fm = FileManager.default
let root = URL(fileURLWithPath: fm.currentDirectoryPath)
let actionsDir = root.appendingPathComponent("素材/动作", isDirectory: true)
let backupDir = root.appendingPathComponent("素材/原始动作", isDirectory: true)
let masterSheetURL = root.appendingPathComponent("素材/spritesheet.png")

func loadRGBA(_ url: URL) throws -> (w: Int, h: Int, data: [UInt8], space: CGColorSpace) {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
          let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
        throw CocoaError(.fileReadCorruptFile)
    }
    let w = img.width, h = img.height
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    var buf = [UInt8](repeating: 0, count: w * h * 4)
    guard let ctx = CGContext(
        data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { throw CocoaError(.coderInvalidValue) }
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
    return (w, h, buf, space)
}

func saveCompressedStraightPNG(straightRGBA: [UInt8], width w: Int, height h: Int, to url: URL) throws {
    let rowBytes = w * 4
    var filtered = [UInt8]()
    filtered.reserveCapacity(h * (rowBytes + 1))

    @inline(__always)
    func paeth(_ a: Int, _ b: Int, _ c: Int) -> Int {
        let p = a + b - c
        let pa = abs(p - a), pb = abs(p - b), pc = abs(p - c)
        if pa <= pb && pa <= pc { return a }
        return pb <= pc ? b : c
    }

    var rowSub = [UInt8](repeating: 0, count: rowBytes)
    var rowUp = [UInt8](repeating: 0, count: rowBytes)
    var rowPaeth = [UInt8](repeating: 0, count: rowBytes)

    for y in 0..<h {
        let cur = y * rowBytes
        let prev = (y - 1) * rowBytes
        var costSub = 0, costUp = 0, costPaeth = 0
        for i in 0..<rowBytes {
            let x = Int(straightRGBA[cur + i])
            let a = i >= 4 ? Int(straightRGBA[cur + i - 4]) : 0
            let b = y > 0 ? Int(straightRGBA[prev + i]) : 0
            let c = (y > 0 && i >= 4) ? Int(straightRGBA[prev + i - 4]) : 0

            let ds = UInt8(truncatingIfNeeded: x - a)
            let du = UInt8(truncatingIfNeeded: x - b)
            let dp = UInt8(truncatingIfNeeded: x - paeth(a, b, c))
            rowSub[i] = ds; rowUp[i] = du; rowPaeth[i] = dp
            costSub += Int(Int8(bitPattern: ds).magnitude)
            costUp += Int(Int8(bitPattern: du).magnitude)
            costPaeth += Int(Int8(bitPattern: dp).magnitude)
        }
        if costPaeth <= costSub && costPaeth <= costUp {
            filtered.append(4); filtered.append(contentsOf: rowPaeth)
        } else if costSub <= costUp {
            filtered.append(1); filtered.append(contentsOf: rowSub)
        } else {
            filtered.append(2); filtered.append(contentsOf: rowUp)
        }
    }

    var compLen = uLongf(compressBound(uLong(filtered.count)))
    var compressed = [UInt8](repeating: 0, count: Int(compLen))
    let rc = filtered.withUnsafeBytes { srcPtr in
        compress2(&compressed, &compLen, srcPtr.bindMemory(to: Bytef.self).baseAddress!, uLong(filtered.count), Z_BEST_COMPRESSION)
    }
    guard rc == Z_OK else { throw CocoaError(.fileWriteUnknown) }
    compressed.removeSubrange(Int(compLen)..<compressed.count)

    var png = Data([137, 80, 78, 71, 13, 10, 26, 10])
    func appendChunk(_ type: String, _ payload: [UInt8]) {
        var lenBE = UInt32(payload.count).bigEndian
        png.append(Data(bytes: &lenBE, count: 4))
        let typeBytes = Array(type.utf8)
        png.append(contentsOf: typeBytes)
        png.append(contentsOf: payload)
        var crc = crc32(0, nil, 0)
        crc = typeBytes.withUnsafeBytes { crc32(crc, $0.bindMemory(to: Bytef.self).baseAddress!, uInt(typeBytes.count)) }
        if !payload.isEmpty {
            crc = payload.withUnsafeBytes { crc32(crc, $0.bindMemory(to: Bytef.self).baseAddress!, uInt(payload.count)) }
        }
        var crcBE = UInt32(crc).bigEndian
        png.append(Data(bytes: &crcBE, count: 4))
    }

    var ihdr = [UInt8]()
    for v in [UInt32(w).bigEndian, UInt32(h).bigEndian] {
        withUnsafeBytes(of: v) { ihdr.append(contentsOf: $0) }
    }
    ihdr.append(contentsOf: [8, 6, 0, 0, 0])
    appendChunk("IHDR", ihdr)
    appendChunk("sRGB", [0])
    appendChunk("IDAT", compressed)
    appendChunk("IEND", [])
    try png.write(to: url)
}

@inline(__always)
func catmullRom(_ xIn: Float) -> Float {
    let x = abs(xIn)
    if x <= 1.0 { return 1.5 * x * x * x - 2.5 * x * x + 1.0 }
    if x < 2.0 { return -0.5 * x * x * x + 2.5 * x * x - 4.0 * x + 2.0 }
    return 0.0
}

func resize2xPlane(_ src: [Float], w: Int, h: Int) -> [Float] {
    let outW = w * 2, outH = h * 2
    var tmp = [Float](repeating: 0, count: outW * h)
    var out = [Float](repeating: 0, count: outW * outH)

    var xIdx = [Int](repeating: 0, count: outW * 4)
    var xWgt = [Float](repeating: 0, count: outW * 4)
    for dx in 0..<outW {
        let sc = (Float(dx) + 0.5) * 0.5 - 0.5
        let base = Int(floor(sc)) - 1
        var sum: Float = 0
        for k in 0..<4 {
            let sx = min(w - 1, max(0, base + k))
            let wt = catmullRom(sc - Float(base + k))
            xIdx[dx * 4 + k] = sx; xWgt[dx * 4 + k] = wt; sum += wt
        }
        for k in 0..<4 { xWgt[dx * 4 + k] /= sum }
    }

    var yIdx = [Int](repeating: 0, count: outH * 4)
    var yWgt = [Float](repeating: 0, count: outH * 4)
    for dy in 0..<outH {
        let sc = (Float(dy) + 0.5) * 0.5 - 0.5
        let base = Int(floor(sc)) - 1
        var sum: Float = 0
        for k in 0..<4 {
            let sy = min(h - 1, max(0, base + k))
            let wt = catmullRom(sc - Float(base + k))
            yIdx[dy * 4 + k] = sy; yWgt[dy * 4 + k] = wt; sum += wt
        }
        for k in 0..<4 { yWgt[dy * 4 + k] /= sum }
    }

    for y in 0..<h {
        let rowOff = y * w, dstOff = y * outW
        for dx in 0..<outW {
            let t = dx * 4
            let v = src[rowOff + xIdx[t]] * xWgt[t]
                  + src[rowOff + xIdx[t + 1]] * xWgt[t + 1]
                  + src[rowOff + xIdx[t + 2]] * xWgt[t + 2]
                  + src[rowOff + xIdx[t + 3]] * xWgt[t + 3]
            tmp[dstOff + dx] = min(255.0, max(0.0, v))
        }
    }

    for dy in 0..<outH {
        let t = dy * 4
        let r0 = yIdx[t] * outW, r1 = yIdx[t + 1] * outW, r2 = yIdx[t + 2] * outW, r3 = yIdx[t + 3] * outW
        let w0 = yWgt[t], w1 = yWgt[t + 1], w2 = yWgt[t + 2], w3 = yWgt[t + 3]
        let dstOff = dy * outW
        for dx in 0..<outW {
            let v = tmp[r0 + dx] * w0 + tmp[r1 + dx] * w1 + tmp[r2 + dx] * w2 + tmp[r3 + dx] * w3
            out[dstOff + dx] = min(255.0, max(0.0, v))
        }
    }
    return out
}

// Anime4K-inspired halo-free morphological line thinning (bounded strictly within local 3x3 min/max envelope!)
func thinAnimeLines(r: inout [Float], g: inout [Float], b: inout [Float], w: Int, h: Int, strength: Float) {
    guard strength > 0 else { return }
    let count = w * h
    var lum = [Float](repeating: 0, count: count)
    for i in 0..<count { lum[i] = 0.299 * r[i] + 0.587 * g[i] + 0.114 * b[i] }

    var outR = r, outG = g, outB = b
    for y in 1..<(h - 1) {
        for x in 1..<(w - 1) {
            let idx = y * w + x
            var minL: Float = 255, maxL: Float = 0
            var minI = idx, maxI = idx
            for oy in -1...1 {
                let row = (y + oy) * w
                for ox in -1...1 {
                    let ni = row + x + ox
                    let l = lum[ni]
                    if l < minL { minL = l; minI = ni }
                    if l > maxL { maxL = l; maxI = ni }
                }
            }
            let span = maxL - minL
            if span < 10 { continue }
            let edgeWeight = min(1.0, (span - 10.0) / 26.0) * strength
            let t = (lum[idx] - minL) / span // 0..1 position across local edge ramp
            // Asymmetric S-curve biased slightly toward dark anime line strokes (<0.53) to thin blurry 2x lines back into crisp 1px strokes!
            let s = t * t * (3.0 - 2.0 * t)
            let biased = pow(s, 1.18)
            let targetI = biased < t ? minI : maxI
            let pull = abs(biased - t) * edgeWeight * 1.65
            let k = min(0.75, pull)
            outR[idx] = r[idx] * (1.0 - k) + r[targetI] * k
            outG[idx] = g[idx] * (1.0 - k) + g[targetI] * k
            outB[idx] = b[idx] * (1.0 - k) + b[targetI] * k
        }
    }
    r = outR; g = outG; b = outB
}

// Steepens 2x silhouette alpha ramp without staircase aliasing
func crispAlphaEdge(_ a: inout [Float], w: Int, h: Int, strength: Float) {
    guard strength > 0 else { return }
    var out = a
    for y in 1..<(h - 1) {
        for x in 1..<(w - 1) {
            let idx = y * w + x
            var minA: Float = 255, maxA: Float = 0
            for oy in -1...1 {
                let row = (y + oy) * w
                for ox in -1...1 {
                    let v = a[row + x + ox]
                    if v < minA { minA = v }
                    if v > maxA { maxA = v }
                }
            }
            let span = maxA - minA
            if span < 16 { continue }
            let t = (a[idx] - minA) / span
            let s = t * t * (3.0 - 2.0 * t)
            let tNew = t + (s - t) * strength
            out[idx] = minA + tNew * span
        }
    }
    a = out
}

// AMD FidelityFX Contrast-Adaptive Sharpening (CAS) on luminance: boosts fine detail in eyes/hair/lace with zero overshoot halos!
func applyCAS(r: inout [Float], g: inout [Float], b: inout [Float], w: Int, h: Int, casStrength: Float) {
    guard casStrength > 0 else { return }
    let count = w * h
    var lum = [Float](repeating: 0, count: count)
    for i in 0..<count { lum[i] = 0.299 * r[i] + 0.587 * g[i] + 0.114 * b[i] }

    for y in 1..<(h - 1) {
        let row = y * w
        for x in 1..<(w - 1) {
            let i = row + x
            let c = lum[i]
            let n = lum[i - w], s = lum[i + w], wPx = lum[i - 1], e = lum[i + 1]
            let minL = min(c, min(min(n, s), min(wPx, e)))
            let maxL = max(c, max(max(n, s), max(wPx, e)))
            let headroom = min(minL, 255.0 - maxL)
            let amp = sqrt(min(1.0, max(0.0, headroom / max(1.0, maxL))))
            let wt = -amp * casStrength
            let denom = max(0.25, 1.0 + 4.0 * wt)
            let sharpL = min(255.0, max(0.0, (c + wt * (n + s + wPx + e)) / denom))
            let d = sharpL - c
            r[i] = min(255.0, max(0.0, r[i] + d))
            g[i] = min(255.0, max(0.0, g[i] + d))
            b[i] = min(255.0, max(0.0, b[i] + d))
        }
    }
}

// Convert 1x (192x208) premultiplied cell -> razor-sharp 2x (384x416) premultiplied cell via Anime4K ThinLines + CAS!
func superResolve1xTo2xPre(framePre1x: [UInt8], isAI: Bool) -> [UInt8] {
    let w = 192, h = 208, count = w * h
    let preFloor: UInt8 = isAI ? 14 : 6
    var r1 = [Float](repeating: 0, count: count)
    var g1 = [Float](repeating: 0, count: count)
    var b1 = [Float](repeating: 0, count: count)
    var a1 = [Float](repeating: 0, count: count)
    var solid = [Bool](repeating: false, count: count)

    for i in 0..<count {
        let rawA = framePre1x[i * 4 + 3]
        let cleanA: UInt8 = rawA < preFloor ? 0 : rawA
        a1[i] = Float(cleanA)
        if rawA >= 160 {
            let fa = Float(rawA)
            r1[i] = min(255.0, Float(framePre1x[i * 4 + 0]) * 255.0 / fa)
            g1[i] = min(255.0, Float(framePre1x[i * 4 + 1]) * 255.0 / fa)
            b1[i] = min(255.0, Float(framePre1x[i * 4 + 2]) * 255.0 / fa)
            solid[i] = true
        }
    }

    let dirs = [(-1, 0), (1, 0), (0, -1), (0, 1), (-1, -1), (1, -1), (-1, 1), (1, 1)]
    var filled = solid
    for _ in 0..<6 {
        var nextR = r1, nextG = g1, nextB = b1
        var nextFilled = filled
        for y in 0..<h {
            for x in 0..<w {
                let idx = y * w + x
                if filled[idx] { continue }
                var sr: Float = 0, sg: Float = 0, sb: Float = 0, n: Float = 0
                for (dx, dy) in dirs {
                    let nx = x + dx, ny = y + dy
                    if nx >= 0 && nx < w && ny >= 0 && ny < h && filled[ny * w + nx] {
                        let ni = ny * w + nx
                        sr += r1[ni]; sg += g1[ni]; sb += b1[ni]; n += 1
                    }
                }
                if n > 0 {
                    let er = sr / n, eg = sg / n, eb = sb / n
                    let rawA = framePre1x[idx * 4 + 3]
                    if rawA >= 64 {
                        let fa = Float(rawA)
                        let ur = min(255.0, Float(framePre1x[idx * 4 + 0]) * 255.0 / fa)
                        let ug = min(255.0, Float(framePre1x[idx * 4 + 1]) * 255.0 / fa)
                        let ub = min(255.0, Float(framePre1x[idx * 4 + 2]) * 255.0 / fa)
                        let t = (fa - 64.0) / 96.0
                        nextR[idx] = ur * t + er * (1.0 - t)
                        nextG[idx] = ug * t + eg * (1.0 - t)
                        nextB[idx] = ub * t + eb * (1.0 - t)
                    } else {
                        nextR[idx] = er; nextG[idx] = eg; nextB[idx] = eb
                    }
                    nextFilled[idx] = true
                }
            }
        }
        r1 = nextR; g1 = nextG; b1 = nextB; filled = nextFilled
    }

    let outW = 384, outH = 416, outCount = outW * outH
    var r2 = resize2xPlane(r1, w: w, h: h)
    var g2 = resize2xPlane(g1, w: w, h: h)
    var b2 = resize2xPlane(b1, w: w, h: h)
    var a2 = resize2xPlane(a1, w: w, h: h)

    // Pass 1 & 2: Anime4K iterative line-thinning + FidelityFX CAS micro-contrast enhancement!
    let thinStr: Float = isAI ? 0.55 : 0.40
    thinAnimeLines(r: &r2, g: &g2, b: &b2, w: outW, h: outH, strength: thinStr)
    if isAI {
        thinAnimeLines(r: &r2, g: &g2, b: &b2, w: outW, h: outH, strength: 0.30)
    }
    applyCAS(r: &r2, g: &g2, b: &b2, w: outW, h: outH, casStrength: isAI ? 0.22 : 0.17)
    crispAlphaEdge(&a2, w: outW, h: outH, strength: isAI ? 0.55 : 0.42)

    var outPre = [UInt8](repeating: 0, count: outCount * 4)
    for i in 0..<outCount {
        let ai = Int(a2[i].rounded())
        if ai < 16 { continue }
        let a = UInt8(min(255, ai))
        let sc = Float(a) / 255.0
        outPre[i * 4 + 0] = UInt8(min(Int(a), Int((r2[i] * sc).rounded())))
        outPre[i * 4 + 1] = UInt8(min(Int(a), Int((g2[i] * sc).rounded())))
        outPre[i * 4 + 2] = UInt8(min(Int(a), Int((b2[i] * sc).rounded())))
        outPre[i * 4 + 3] = a
    }
    return outPre
}

// Enhance already-native 2x (384x416) frames (walking-right/left) with gentle line crispness + CAS without 1x round-trip!
func enhanceNative2xPre(framePre2x: [UInt8]) -> [UInt8] {
    let w = 384, h = 416, count = w * h
    var r2 = [Float](repeating: 240, count: count)
    var g2 = [Float](repeating: 236, count: count)
    var b2 = [Float](repeating: 246, count: count)
    var a2 = [Float](repeating: 0, count: count)

    for i in 0..<count {
        let rawA = framePre2x[i * 4 + 3]
        if rawA < 16 { continue }
        a2[i] = Float(rawA)
        let fa = Float(rawA)
        r2[i] = min(255.0, Float(framePre2x[i * 4 + 0]) * 255.0 / fa)
        g2[i] = min(255.0, Float(framePre2x[i * 4 + 1]) * 255.0 / fa)
        b2[i] = min(255.0, Float(framePre2x[i * 4 + 2]) * 255.0 / fa)
    }

    thinAnimeLines(r: &r2, g: &g2, b: &b2, w: w, h: h, strength: 0.32)
    applyCAS(r: &r2, g: &g2, b: &b2, w: w, h: h, casStrength: 0.18)
    crispAlphaEdge(&a2, w: w, h: h, strength: 0.35)

    var outPre = [UInt8](repeating: 0, count: count * 4)
    for i in 0..<count {
        let ai = Int(a2[i].rounded())
        if ai < 16 { continue }
        let a = UInt8(min(255, ai))
        let sc = Float(a) / 255.0
        outPre[i * 4 + 0] = UInt8(min(Int(a), Int((r2[i] * sc).rounded())))
        outPre[i * 4 + 1] = UInt8(min(Int(a), Int((g2[i] * sc).rounded())))
        outPre[i * 4 + 2] = UInt8(min(Int(a), Int((b2[i] * sc).rounded())))
        outPre[i * 4 + 3] = a
    }
    return outPre
}

// Run single-source optical-flow Catmull-Rom displacement warp AT FULL 2X (384x416) + post-warp CAS restore!
func makeFlowCG2x(_ preRGBA: [UInt8], w: Int = 384, h: Int = 416) -> CGImage {
    var solid = [UInt8](repeating: 0, count: w * h * 4)
    for i in 0..<(w * h) {
        let a = Int(preRGBA[i * 4 + 3])
        solid[i * 4 + 0] = UInt8(min(255, Int(preRGBA[i * 4 + 0]) + (235 * (255 - a)) / 255))
        solid[i * 4 + 1] = UInt8(min(255, Int(preRGBA[i * 4 + 1]) + (232 * (255 - a)) / 255))
        solid[i * 4 + 2] = UInt8(min(255, Int(preRGBA[i * 4 + 2]) + (242 * (255 - a)) / 255))
        solid[i * 4 + 3] = 255
    }
    let ctx = CGContext(data: &solid, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    return ctx.makeImage()!
}

func warpSingle2x(source: [UInt8], toward target: [UInt8], amount: Float) -> [UInt8] {
    let w = 384, h = 416
    let req = VNGenerateOpticalFlowRequest(targetedCGImage: makeFlowCG2x(target), options: [:])
    req.computationAccuracy = .veryHigh
    req.outputPixelFormat = kCVPixelFormatType_TwoComponent32Float
    try! VNImageRequestHandler(cgImage: makeFlowCG2x(source), options: [:]).perform([req])
    let pb = req.results!.first!.pixelBuffer
    CVPixelBufferLockBaseAddress(pb, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
    let pw = CVPixelBufferGetWidth(pb), ph = CVPixelBufferGetHeight(pb), bpr = CVPixelBufferGetBytesPerRow(pb)
    let base = CVPixelBufferGetBaseAddress(pb)!.assumingMemoryBound(to: UInt8.self)

    var fxField = [Float](repeating: 0, count: w * h)
    var fyField = [Float](repeating: 0, count: w * h)
    for y in 0..<h {
        let py = min(ph - 1, y * ph / h)
        let rowPtr = UnsafeRawPointer(base + py * bpr).assumingMemoryBound(to: Float.self)
        for x in 0..<w {
            let px = min(pw - 1, x * pw / w)
            fxField[y * w + x] = rowPtr[px * 2]
            fyField[y * w + x] = rowPtr[px * 2 + 1]
        }
    }

    // Separable 17x17 box smooth at 2x (equivalent to 9x9 at 1x) — 10x faster via separable pass!
    var sxTmp = [Float](repeating: 0, count: w * h)
    var syTmp = [Float](repeating: 0, count: w * h)
    var sxSmooth = [Float](repeating: 0, count: w * h)
    var sySmooth = [Float](repeating: 0, count: w * h)
    let rad = 8
    for y in 0..<h {
        let row = y * w
        for x in 0..<w {
            var vx: Float = 0, vy: Float = 0
            for ox in -rad...rad {
                let nx = min(w - 1, max(0, x + ox))
                vx += fxField[row + nx]; vy += fyField[row + nx]
            }
            sxTmp[row + x] = vx / Float(2 * rad + 1)
            syTmp[row + x] = vy / Float(2 * rad + 1)
        }
    }
    for y in 0..<h {
        for x in 0..<w {
            var vx: Float = 0, vy: Float = 0
            for oy in -rad...rad {
                let ny = min(h - 1, max(0, y + oy))
                vx += sxTmp[ny * w + x]; vy += syTmp[ny * w + x]
            }
            sxSmooth[y * w + x] = vx / Float(2 * rad + 1)
            sySmooth[y * w + x] = vy / Float(2 * rad + 1)
        }
    }

    let count = w * h
    var r2 = [Float](repeating: 240, count: count)
    var g2 = [Float](repeating: 236, count: count)
    var b2 = [Float](repeating: 246, count: count)
    var a2 = [Float](repeating: 0, count: count)

    for y in 0..<h {
        for x in 0..<w {
            let i = y * w + x
            let fx = Float(x) - amount * sxSmooth[i]
            let fy = Float(y) - amount * sySmooth[i]
            let bx = Int(floor(fx)) - 1, by = Int(floor(fy)) - 1
            var c0: Float = 0, c1: Float = 0, c2: Float = 0, c3: Float = 0
            for ky in 0..<4 {
                let wy = catmullRom(fy - Float(by + ky))
                let iy = min(h - 1, max(0, by + ky))
                for kx in 0..<4 {
                    let wt = wy * catmullRom(fx - Float(bx + kx))
                    let ix = min(w - 1, max(0, bx + kx))
                    let idx = (iy * w + ix) * 4
                    c0 += Float(source[idx]) * wt
                    c1 += Float(source[idx + 1]) * wt
                    c2 += Float(source[idx + 2]) * wt
                    c3 += Float(source[idx + 3]) * wt
                }
            }
            let av = min(255.0, max(0.0, c3))
            if av >= 16.0 {
                a2[i] = av
                r2[i] = min(255.0, max(0.0, c0 * 255.0 / av))
                g2[i] = min(255.0, max(0.0, c1 * 255.0 / av))
                b2[i] = min(255.0, max(0.0, c2 * 255.0 / av))
            }
        }
    }

    // Light post-warp CAS restores any Catmull-Rom resampling softness so warped transitions match keyframe sharpness!
    applyCAS(r: &r2, g: &g2, b: &b2, w: w, h: h, casStrength: 0.16)

    var outPre = [UInt8](repeating: 0, count: count * 4)
    for i in 0..<count {
        let ai = Int(a2[i].rounded())
        if ai < 16 { continue }
        let a = UInt8(min(255, ai))
        let sc = Float(a) / 255.0
        outPre[i * 4 + 0] = UInt8(min(Int(a), Int((r2[i] * sc).rounded())))
        outPre[i * 4 + 1] = UInt8(min(Int(a), Int((g2[i] * sc).rounded())))
        outPre[i * 4 + 2] = UInt8(min(Int(a), Int((b2[i] * sc).rounded())))
        outPre[i * 4 + 3] = a
    }
    return outPre
}

// Convert 2x premultiplied cell -> full-8-bit lossless straight RGBA for clean PNG encoding
func preToStraight8(_ pre: [UInt8]) -> [UInt8] {
    let count = pre.count / 4
    var out = [UInt8](repeating: 0, count: pre.count)
    for i in 0..<count {
        let a = pre[i * 4 + 3]
        if a < 16 { continue }
        let ia = Int(a)
        out[i * 4 + 0] = UInt8(min(255, (Int(pre[i * 4 + 0]) * 255 + ia / 2) / ia))
        out[i * 4 + 1] = UInt8(min(255, (Int(pre[i * 4 + 1]) * 255 + ia / 2) / ia))
        out[i * 4 + 2] = UInt8(min(255, (Int(pre[i * 4 + 2]) * 255 + ia / 2) / ia))
        out[i * 4 + 3] = a
    }
    return out
}

let master = try loadRGBA(masterSheetURL)
func extractMaster2x(row: Int, col: Int) -> [UInt8] {
    var cell1x = [UInt8](repeating: 0, count: 192 * 208 * 4)
    for y in 0..<208 {
        for x in 0..<192 {
            let si = ((row * 208 + y) * master.w + (col * 192 + x)) * 4
            let di = (y * 192 + x) * 4
            for c in 0..<4 { cell1x[di + c] = master.data[si + c] }
        }
    }
    return superResolve1xTo2xPre(framePre1x: cell1x, isAI: false)
}

func loadAndSuperResolve2x(_ name: String, isAI: Bool) throws -> [[UInt8]] {
    let sheet = try loadRGBA(backupDir.appendingPathComponent("\(name).png"))
    precondition(sheet.h == 208 && sheet.w % 192 == 0)
    let cols = sheet.w / 192
    return (0..<cols).map { f in
        var cell1x = [UInt8](repeating: 0, count: 192 * 208 * 4)
        for y in 0..<208 {
            let s = (y * sheet.w + f * 192) * 4
            cell1x[(y * 192 * 4)..<((y + 1) * 192 * 4)] = sheet.data[s..<(s + 192 * 4)]
        }
        return superResolve1xTo2xPre(framePre1x: cell1x, isAI: isAI)
    }
}

func loadNative2xFrames(_ name: String) throws -> [[UInt8]] {
    let sheet = try loadRGBA(backupDir.appendingPathComponent("\(name).png"))
    precondition(sheet.h == 416 && sheet.w % 384 == 0)
    let cols = sheet.w / 384
    return (0..<cols).map { f in
        var cell2x = [UInt8](repeating: 0, count: 384 * 416 * 4)
        for y in 0..<416 {
            let s = (y * sheet.w + f * 384) * 4
            cell2x[(y * 384 * 4)..<((y + 1) * 384 * 4)] = sheet.data[s..<(s + 384 * 4)]
        }
        return enhanceNative2xPre(framePre2x: cell2x)
    }
}

struct BuiltClip {
    let name: String
    let cells2x: [[UInt8]]
    let introFrames: [Int]?
    let introMs: [Int]?
    let frames: [Int]
    let ms: [Int]
    let outroFrames: [Int]?
    let outroMs: [Int]?
}

let idleF = try loadAndSuperResolve2x("idle", isAI: false)
let idle0 = idleF[0]
let wavF = try loadAndSuperResolve2x("waving", isAI: false)
let jmpF = try loadAndSuperResolve2x("jumping", isAI: false)
let failF = try loadAndSuperResolve2x("failed", isAI: false)
let typF = try loadAndSuperResolve2x("typing", isAI: true)
let waitF = try loadAndSuperResolve2x("waiting", isAI: false)
let revF = try loadAndSuperResolve2x("review", isAI: false)
let readF = try loadAndSuperResolve2x("reading", isAI: true)
let strF = try loadAndSuperResolve2x("stretching", isAI: true)
let napF = try loadAndSuperResolve2x("napping", isAI: true)
let runRF = try loadAndSuperResolve2x("running-right", isAI: false)
let runLF = try loadAndSuperResolve2x("running-left", isAI: false)
let walkRF = try loadNative2xFrames("walking-right-2x") // 4 native high-res 2x keyframes!
let walkLF = try loadNative2xFrames("walking-left-2x")  // 4 native high-res 2x keyframes!
let teaF = try loadNative2xFrames("tea-2x")             // 8 native high-res 2x frames!
let bflyF = try loadNative2xFrames("butterfly-2x")      // 7 native high-res 2x frames!
let cheekF = try loadNative2xFrames("cheek-rest-2x")    // 6 native high-res 2x frames!
let yawnF = try loadNative2xFrames("yawning-2x")        // 7 native high-res 2x frames!
let tailHugF = try loadNative2xFrames("tail-hug-2x")    // 4 native high-res 2x frames!
let tailGroomF = try loadNative2xFrames("tail-groom-2x")// 4 native high-res 2x frames!
let perchDangleF = try loadNative2xFrames("perch-dangle-2x") // 8 sitting leg-swing frames!
let perchReadF = try loadNative2xFrames("perch-read-2x")     // 6 sitting reading frames!

// Bicubic rigid transform helper on 384x416 2x cell for crisp bezel-peek & collar-pendulum poses
func transformCell2x(_ src: [UInt8], pivotX: Float, pivotY: Float, deg: Float, shiftX: Float, shiftY: Float) -> [UInt8] {
    let w = 384, h = 416
    let rad = deg * .pi / 180.0
    let cosA = cos(rad), sinA = sin(rad)
    var out = [UInt8](repeating: 0, count: w * h * 4)
    for y in 0..<h {
        for x in 0..<w {
            // Forward: xOut = pivotX + shiftX + dx*cosA - dy*sinA, yOut = pivotY + shiftY + dx*sinA + dy*cosA
            // Inverse lookup in src:
            let ux = Float(x) - (pivotX + shiftX)
            let uy = Float(y) - (pivotY + shiftY)
            let sx = pivotX + ux * cosA + uy * sinA
            let sy = pivotY - ux * sinA + uy * cosA
            if sx < -1 || sx > Float(w) || sy < -1 || sy > Float(h) { continue }
            let bx = Int(floor(sx)) - 1, by = Int(floor(sy)) - 1
            var c0: Float = 0, c1: Float = 0, c2: Float = 0, c3: Float = 0
            for ky in 0..<4 {
                let wy = catmullRom(sy - Float(by + ky))
                let iy = by + ky
                if iy < 0 || iy >= h { continue }
                for kx in 0..<4 {
                    let ix = bx + kx
                    if ix < 0 || ix >= w { continue }
                    let wt = wy * catmullRom(sx - Float(ix))
                    let idx = (iy * w + ix) * 4
                    c0 += Float(src[idx]) * wt
                    c1 += Float(src[idx + 1]) * wt
                    c2 += Float(src[idx + 2]) * wt
                    c3 += Float(src[idx + 3]) * wt
                }
            }
            let ai = min(255, max(0, Int(c3.rounded())))
            if ai < 16 { continue }
            let di = (y * w + x) * 4
            out[di] = UInt8(min(ai, max(0, Int(c0.rounded()))))
            out[di + 1] = UInt8(min(ai, max(0, Int(c1.rounded()))))
            out[di + 2] = UInt8(min(ai, max(0, Int(c2.rounded()))))
            out[di + 3] = UInt8(ai)
        }
    }
    return out
}

func mirrorCell2x(_ src: [UInt8]) -> [UInt8] {
    let w = 384, h = 416
    var out = [UInt8](repeating: 0, count: w * h * 4)
    for y in 0..<h {
        for x in 0..<w {
            let si = (y * w + x) * 4
            let di = (y * w + (w - 1 - x)) * 4
            for c in 0..<4 { out[di + c] = src[si + c] }
        }
    }
    return out
}

let handRaiseMid = extractMaster2x(row: 7, col: 0)
let turnRightPose = extractMaster2x(row: 9, col: 4)
let turnLeftPose = extractMaster2x(row: 10, col: 4)

var built = [BuiltClip]()

// 1. idle
do {
    let bridge5to0 = warpSingle2x(source: idleF[5], toward: idle0, amount: 0.45)
    built.append(BuiltClip(
        name: "idle", cells2x: idleF + [bridge5to0],
        introFrames: nil, introMs: nil,
        frames: [0, 1, 2, 3, 4, 5, 6],
        ms: [240, 85, 80, 110, 100, 200, 90],
        outroFrames: nil, outroMs: nil
    ))
}

// 2. waving
do {
    let c0 = warpSingle2x(source: idle0, toward: wavF[3], amount: 0.35)
    let c1 = warpSingle2x(source: wavF[3], toward: idle0, amount: 0.35)
    let c2 = wavF[3]
    let c3 = warpSingle2x(source: wavF[1], toward: wavF[3], amount: 0.42)
    let c4 = wavF[1]
    let c5 = warpSingle2x(source: wavF[1], toward: wavF[2], amount: 0.48)
    let c6 = wavF[2]
    let c7 = wavF[0]
    built.append(BuiltClip(
        name: "waving", cells2x: [c0, c1, c2, c3, c4, c5, c6, c7],
        introFrames: nil, introMs: nil,
        frames: [0, 1, 2, 3, 4, 5, 6, 5, 4, 5, 6, 5, 4, 3, 2, 7, 1, 0],
        ms: [50, 55, 60, 55, 75, 55, 95, 55, 75, 55, 95, 55, 65, 55, 60, 55, 55, 50],
        outroFrames: nil, outroMs: nil
    ))
}

// 3. jumping
do {
    let cells = [
        warpSingle2x(source: idle0, toward: jmpF[0], amount: 0.45),
        jmpF[0],
        warpSingle2x(source: jmpF[0], toward: jmpF[1], amount: 0.45),
        jmpF[1],
        warpSingle2x(source: jmpF[1], toward: jmpF[2], amount: 0.45),
        jmpF[2],
        warpSingle2x(source: jmpF[3], toward: jmpF[2], amount: 0.45),
        jmpF[3],
        warpSingle2x(source: jmpF[4], toward: jmpF[3], amount: 0.45),
        jmpF[4],
        warpSingle2x(source: jmpF[4], toward: idle0, amount: 0.45)
    ]
    built.append(BuiltClip(
        name: "jumping", cells2x: cells,
        introFrames: nil, introMs: nil,
        frames: [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10],
        ms: [55, 70, 55, 65, 60, 160, 60, 65, 55, 120, 65],
        outroFrames: nil, outroMs: nil
    ))
}

// 4. failed
do {
    let eIn = warpSingle2x(source: idle0, toward: failF[0], amount: 0.45)
    let b01 = warpSingle2x(source: failF[0], toward: failF[1], amount: 0.45)
    let eOut = warpSingle2x(source: failF[7], toward: idle0, amount: 0.45)
    built.append(BuiltClip(
        name: "failed", cells2x: failF + [eIn, b01, eOut],
        introFrames: nil, introMs: nil,
        frames: [8, 0, 9, 1, 2, 3, 4, 5, 6, 7, 10],
        ms: [60, 95, 65, 115, 130, 145, 155, 135, 120, 160, 70],
        outroFrames: nil, outroMs: nil
    ))
}

// 5. typing
do {
    let tIn1 = warpSingle2x(source: idle0, toward: typF[0], amount: 0.36)
    let tIn2 = warpSingle2x(source: typF[0], toward: idle0, amount: 0.34)
    built.append(BuiltClip(
        name: "typing", cells2x: typF + [tIn1, tIn2],
        introFrames: [8, 9], introMs: [55, 55],
        frames: [0, 1, 2, 3, 4, 5, 6, 7],
        ms: [85, 65, 75, 80, 65, 80, 65, 85],
        outroFrames: [9, 8], outroMs: [55, 55]
    ))
}

// 6. waiting
do {
    let wIn2 = warpSingle2x(source: waitF[0], toward: handRaiseMid, amount: 0.40)
    built.append(BuiltClip(
        name: "waiting", cells2x: waitF + [handRaiseMid, wIn2],
        introFrames: [6, 7], introMs: [60, 60],
        frames: [0, 1, 2, 3, 4, 5],
        ms: [150, 140, 150, 140, 150, 240],
        outroFrames: [7, 6], outroMs: [60, 60]
    ))
}

// 7. review
do {
    let rIn = warpSingle2x(source: idle0, toward: revF[0], amount: 0.45)
    built.append(BuiltClip(
        name: "review", cells2x: revF + [rIn],
        introFrames: [6], introMs: [65],
        frames: [0, 1, 2, 3, 4, 5],
        ms: [150, 140, 150, 140, 150, 250],
        outroFrames: [6], outroMs: [65]
    ))
}

// 8. reading
do {
    let rdIn = warpSingle2x(source: idle0, toward: readF[0], amount: 0.45)
    let rd01 = warpSingle2x(source: readF[0], toward: readF[1], amount: 0.45)
    let rd67 = warpSingle2x(source: readF[7], toward: readF[6], amount: 0.45)
    let rdOut = warpSingle2x(source: readF[7], toward: idle0, amount: 0.45)
    built.append(BuiltClip(
        name: "reading", cells2x: readF + [rdIn, rd01, rd67, rdOut],
        introFrames: nil, introMs: nil,
        frames: [8, 0, 9, 1, 2, 3, 4, 5, 6, 10, 7, 11],
        ms: [70, 160, 85, 240, 360, 620, 440, 540, 240, 85, 150, 70],
        outroFrames: nil, outroMs: nil
    ))
}

// 9. stretching
do {
    let stIn = warpSingle2x(source: idle0, toward: strF[0], amount: 0.45)
    let st23 = warpSingle2x(source: strF[2], toward: strF[3], amount: 0.45)
    let st34 = warpSingle2x(source: strF[3], toward: strF[4], amount: 0.44)
    let st45 = warpSingle2x(source: strF[4], toward: strF[5], amount: 0.45)
    let st56 = warpSingle2x(source: strF[6], toward: strF[5], amount: 0.44)
    let stOut = warpSingle2x(source: strF[7], toward: idle0, amount: 0.45)
    built.append(BuiltClip(
        name: "stretching", cells2x: strF + [stIn, st23, st34, st45, st56, stOut],
        introFrames: nil, introMs: nil,
        frames: [8, 0, 1, 2, 9, 3, 10, 4, 11, 5, 12, 6, 7, 13],
        ms: [65, 140, 190, 180, 90, 190, 95, 520, 110, 440, 95, 220, 160, 65],
        outroFrames: nil, outroMs: nil
    ))
}

// 10. napping
do {
    let npIn = warpSingle2x(source: idle0, toward: napF[0], amount: 0.45)
    let np01 = warpSingle2x(source: napF[0], toward: napF[1], amount: 0.45)
    let np12 = warpSingle2x(source: napF[1], toward: napF[2], amount: 0.45)
    let np23 = warpSingle2x(source: napF[2], toward: napF[3], amount: 0.45)
    let np78 = warpSingle2x(source: napF[8], toward: napF[7], amount: 0.45)
    let np89 = warpSingle2x(source: napF[9], toward: napF[8], amount: 0.45)
    let npOut = warpSingle2x(source: napF[9], toward: idle0, amount: 0.45)
    built.append(BuiltClip(
        name: "napping", cells2x: napF + [npIn, np01, np12, np23, np78, np89, npOut],
        introFrames: nil, introMs: nil,
        frames: [10, 0, 11, 1, 12, 2, 13, 3, 4, 5, 4, 5, 6, 7, 14, 8, 15, 9, 16],
        ms: [65, 150, 85, 190, 95, 240, 95, 380, 920, 920, 920, 820, 340, 220, 95, 160, 85, 140, 65],
        outroFrames: nil, outroMs: nil
    ))
}

// 11. running-right
do {
    let rrIn2 = warpSingle2x(source: runRF[0], toward: turnRightPose, amount: 0.38)
    built.append(BuiltClip(
        name: "running-right", cells2x: runRF + [turnRightPose, rrIn2],
        introFrames: [8, 9], introMs: [55, 55],
        frames: [0, 1, 2, 3, 4, 5, 6, 7],
        ms: [80, 80, 80, 80, 80, 80, 80, 90],
        outroFrames: [9, 8], outroMs: [55, 55]
    ))
}

// 12. running-left
do {
    let rlIn2 = warpSingle2x(source: runLF[0], toward: turnLeftPose, amount: 0.38)
    built.append(BuiltClip(
        name: "running-left", cells2x: runLF + [turnLeftPose, rlIn2],
        introFrames: [8, 9], introMs: [55, 55],
        frames: [0, 1, 2, 3, 4, 5, 6, 7],
        ms: [80, 80, 80, 80, 80, 80, 80, 90],
        outroFrames: [9, 8], outroMs: [55, 55]
    ))
}

// 13. walking-right (directly from native 2x supersampled keyframes [0:pass0, 1:wide1, 2:pass2, 3:wide2]!)
do {
    let p0 = walkRF[0], w1 = walkRF[1], p2 = walkRF[2], w3 = walkRF[3]
    let m01 = warpSingle2x(source: p0, toward: w1, amount: 0.48)
    let m12 = warpSingle2x(source: p2, toward: w1, amount: 0.45)
    let m23 = warpSingle2x(source: p2, toward: w3, amount: 0.48)
    let m30 = warpSingle2x(source: p0, toward: w3, amount: 0.45)
    let wrIn2 = warpSingle2x(source: p0, toward: turnRightPose, amount: 0.38)
    built.append(BuiltClip(
        name: "walking-right", cells2x: [p0, m01, w1, m12, p2, m23, w3, m30, turnRightPose, wrIn2],
        introFrames: [8, 9], introMs: [65, 65],
        frames: [0, 1, 2, 3, 4, 5, 6, 7],
        ms: [110, 100, 125, 100, 110, 100, 125, 100],
        outroFrames: [9, 8], outroMs: [65, 65]
    ))
}

// 14. walking-left (directly from native 2x supersampled keyframes!)
do {
    let p0 = walkLF[0], w1 = walkLF[1], p2 = walkLF[2], w3 = walkLF[3]
    let m01 = warpSingle2x(source: p0, toward: w1, amount: 0.48)
    let m12 = warpSingle2x(source: p2, toward: w1, amount: 0.45)
    let m23 = warpSingle2x(source: p2, toward: w3, amount: 0.48)
    let m30 = warpSingle2x(source: p0, toward: w3, amount: 0.45)
    let wlIn2 = warpSingle2x(source: p0, toward: turnLeftPose, amount: 0.38)
    built.append(BuiltClip(
        name: "walking-left", cells2x: [p0, m01, w1, m12, p2, m23, w3, m30, turnLeftPose, wlIn2],
        introFrames: [8, 9], introMs: [65, 65],
        frames: [0, 1, 2, 3, 4, 5, 6, 7],
        ms: [110, 100, 125, 100, 110, 100, 125, 100],
        outroFrames: [9, 8], outroMs: [65, 65]
    ))
}

// 15. tea (捧杯喝桂花茶 — 8 native 2x frames + smooth entry/exit bridges)
do {
    let eIn = warpSingle2x(source: idle0, toward: teaF[0], amount: 0.45)
    let eOut = warpSingle2x(source: teaF[7], toward: idle0, amount: 0.45)
    let cells = teaF + [eIn, eOut] // 0..7, 8, 9
    built.append(BuiltClip(
        name: "tea", cells2x: cells,
        introFrames: nil, introMs: nil,
        frames: [8, 0, 1, 2, 3, 4, 3, 4, 5, 6, 7, 9],
        ms: [75, 220, 320, 420, 480, 520, 380, 460, 420, 360, 220, 75],
        outroFrames: nil, outroMs: nil
    ))
}

// 16. butterfly (伸爪扑小蝴蝶 — 7 native 2x frames + smooth bridges)
do {
    let eIn = warpSingle2x(source: idle0, toward: bflyF[0], amount: 0.45)
    let b23 = warpSingle2x(source: bflyF[2], toward: bflyF[3], amount: 0.45)
    let eOut = warpSingle2x(source: bflyF[6], toward: idle0, amount: 0.45)
    let cells = bflyF + [eIn, b23, eOut] // 0..6, 7, 8, 9
    built.append(BuiltClip(
        name: "butterfly", cells2x: cells,
        introFrames: nil, introMs: nil,
        frames: [7, 0, 1, 2, 8, 3, 4, 5, 6, 9],
        ms: [75, 260, 340, 320, 110, 380, 460, 380, 300, 75],
        outroFrames: nil, outroMs: nil
    ))
}

// 17. cheek-rest (趴桌托腮看你 — 6 native 2x frames + smooth gaze/blink cycle)
do {
    let eIn = warpSingle2x(source: idle0, toward: cheekF[0], amount: 0.45)
    let b01 = warpSingle2x(source: cheekF[0], toward: cheekF[1], amount: 0.45)
    let cells = cheekF + [eIn, b01] // 0..5, 6, 7
    built.append(BuiltClip(
        name: "cheek-rest", cells2x: cells,
        introFrames: nil, introMs: nil,
        frames: [6, 0, 7, 1, 2, 3, 4, 5, 4, 1, 7, 0, 6],
        ms: [70, 160, 90, 560, 140, 480, 620, 580, 480, 420, 90, 150, 70],
        outroFrames: nil, outroMs: nil
    ))
}

// Keep the same seated silhouette through work, review and waiting.
// Join the cheek-rest upper body to the crossed legs at the waist of the dress.
let seatedExpressions = [1, 2, 4].map { index -> [UInt8] in
    var cell = perchDangleF[3]
    let upper = cheekF[index]
    for y in 0..<272 {
        for x in 0..<384 {
            // Keep the outside wings from the seated drawing; taper the join
            // from below the sleeves to above the tips of the wings.
            let distance = min(1.0, max(0.0, Double(abs(x - 192) - 46) / 66))
            let join = 272.0 - 78.0 * distance
            let weight = min(1.0, max(0.0, (join - Double(y)) / 20))
            let pixel = (y * 384 + x) * 4
            for channel in pixel..<(pixel + 4) {
                cell[channel] = UInt8((Double(upper[channel]) * weight
                    + Double(cell[channel]) * (1 - weight)).rounded())
            }
        }
    }
    return cell
}
for (name, expressions, durations) in [
    ("thinking", [0, 1], [2200, 210]),
    ("thinking-review", [0, 2, 0, 1], [650, 700, 520, 150]),
    ("thinking-wait", [2, 1], [3100, 160])
] {
    built.append(BuiltClip(
        name: name, cells2x: expressions.map { seatedExpressions[$0] },
        introFrames: nil, introMs: nil, frames: Array(expressions.indices), ms: durations,
        outroFrames: nil, outroMs: nil
    ))
}

// 18. yawning (困倦揉眼打哈欠 — 7 native 2x frames + smooth sleepy bridges)
do {
    let eIn = warpSingle2x(source: idle0, toward: yawnF[0], amount: 0.45)
    let b12 = warpSingle2x(source: yawnF[1], toward: yawnF[2], amount: 0.45)
    let eOut = warpSingle2x(source: yawnF[6], toward: idle0, amount: 0.45)
    let cells = yawnF + [eIn, b12, eOut] // 0..6, 7, 8, 9
    built.append(BuiltClip(
        name: "yawning", cells2x: cells,
        introFrames: nil, introMs: nil,
        frames: [7, 0, 1, 8, 2, 3, 4, 5, 6, 9],
        ms: [75, 240, 320, 110, 680, 420, 380, 320, 220, 75],
        outroFrames: nil, outroMs: nil
    ))
}

// 19. tail-hug (委屈/害羞抱尾巴 — 4 native 2x frames + gentle rocking bridges)
do {
    let eIn = warpSingle2x(source: idle0, toward: tailHugF[0], amount: 0.45)
    let b01 = warpSingle2x(source: tailHugF[0], toward: tailHugF[1], amount: 0.45)
    let b12 = warpSingle2x(source: tailHugF[1], toward: tailHugF[2], amount: 0.45)
    let cells = tailHugF + [eIn, b01, b12] // 0..3, 4, 5, 6
    built.append(BuiltClip(
        name: "tail-hug", cells2x: cells,
        introFrames: nil, introMs: nil,
        frames: [4, 0, 5, 1, 6, 2, 3, 2, 6, 1, 5, 0, 4],
        ms: [75, 200, 100, 540, 110, 580, 520, 460, 110, 360, 95, 180, 75],
        outroFrames: nil, outroMs: nil
    ))
}

// 20. tail-groom (整理龙尾鳞片 — 4 native 2x frames + patting loop)
do {
    let eIn = warpSingle2x(source: idle0, toward: tailGroomF[0], amount: 0.45)
    let b12 = warpSingle2x(source: tailGroomF[1], toward: tailGroomF[2], amount: 0.45)
    let cells = tailGroomF + [eIn, b12] // 0..3, 4, 5
    built.append(BuiltClip(
        name: "tail-groom", cells2x: cells,
        introFrames: nil, introMs: nil,
        frames: [4, 0, 1, 5, 2, 5, 1, 5, 2, 3, 0, 4],
        ms: [75, 220, 260, 100, 320, 100, 260, 100, 340, 480, 190, 75],
        outroFrames: nil, outroMs: nil
    ))
}

// 21. perch-dangle (坐窗顶栏晃腿 — seamless alternating left/right leg-swing loop!)
do {
    // perchDangleF: [0:neutral, 1:leftKick, 2:neutral, 3:rightKick, 4:neutral, 5:happyLeftKick, 6:neutral, 7:rightKick]
    let m01 = warpSingle2x(source: perchDangleF[0], toward: perchDangleF[1], amount: 0.48)
    let m23 = warpSingle2x(source: perchDangleF[2], toward: perchDangleF[3], amount: 0.48)
    let m45 = warpSingle2x(source: perchDangleF[4], toward: perchDangleF[5], amount: 0.48)
    let cells = perchDangleF + [m01, m23, m45] // 0..7, 8, 9, 10
    built.append(BuiltClip(
        name: "perch-dangle", cells2x: cells,
        introFrames: nil, introMs: nil,
        frames: [0, 8, 1, 8, 2, 9, 3, 9, 4, 10, 5, 10, 6, 9, 7, 9],
        ms: [240, 110, 280, 110, 220, 110, 280, 110, 240, 110, 300, 110, 220, 110, 280, 110],
        outroFrames: nil, outroMs: nil
    ))
}

// 22. perch-read (坐窗顶栏看书 — 6 seated reading frames + page-turn bridges)
do {
    let b01 = warpSingle2x(source: perchReadF[0], toward: perchReadF[1], amount: 0.45)
    let b23 = warpSingle2x(source: perchReadF[2], toward: perchReadF[3], amount: 0.45)
    let cells = perchReadF + [b01, b23] // 0..5, 6, 7
    built.append(BuiltClip(
        name: "perch-read", cells2x: cells,
        introFrames: nil, introMs: nil,
        frames: [0, 6, 1, 2, 7, 3, 7, 4, 5, 6, 0],
        ms: [180, 95, 360, 520, 110, 640, 110, 520, 340, 95, 180],
        outroFrames: nil, outroMs: nil
    ))
}

// 23 & 24. peek-left & peek-right (扒左/右屏幕边框探头偷看 — leaning out 26° from physical screen bezel x2=28 / x2=355!)
do {
    // Pivot near left bezel so lower body tucks off-screen (< x2=28) while head, horn, purple eyes & waving paw peek into screen!
    let px: Float = 192, py: Float = 300
    let shiftBase: Float = -172
    let pIn  = transformCell2x(idleF[0], pivotX: px, pivotY: py, deg: 20, shiftX: shiftBase - 18, shiftY: 8)
    let p0   = transformCell2x(idleF[0], pivotX: px, pivotY: py, deg: 26, shiftX: shiftBase, shiftY: 8)
    let pOut = transformCell2x(idleF[1], pivotX: px, pivotY: py, deg: 28, shiftX: shiftBase + 8, shiftY: 8)
    let pHalf = transformCell2x(idleF[2], pivotX: px, pivotY: py, deg: 26, shiftX: shiftBase + 4, shiftY: 8)
    let pBlink = transformCell2x(idleF[3], pivotX: px, pivotY: py, deg: 26, shiftX: shiftBase + 4, shiftY: 8)
    let pWave1 = transformCell2x(wavF[1], pivotX: px, pivotY: py, deg: 27, shiftX: shiftBase + 6, shiftY: 8)
    let pWave2 = transformCell2x(wavF[2], pivotX: px, pivotY: py, deg: 27, shiftX: shiftBase + 6, shiftY: 8)

    let leftCells = [p0, pOut, pHalf, pBlink, pWave1, pWave2, pIn] // 0..6
    let rightCells = leftCells.map(mirrorCell2x)

    let peekSeq = [0, 1, 2, 3, 2, 1, 4, 5, 4, 1, 0]
    let peekMs  = [480, 420, 90, 110, 90, 380, 140, 160, 140, 360, 480]

    built.append(BuiltClip(
        name: "peek-left", cells2x: leftCells,
        introFrames: [6], introMs: [80],
        frames: peekSeq, ms: peekMs,
        outroFrames: [6], outroMs: [80]
    ))
    built.append(BuiltClip(
        name: "peek-right", cells2x: rightCells,
        introFrames: [6], introMs: [80],
        frames: peekSeq, ms: peekMs,
        outroFrames: [6], outroMs: [80]
    ))
}

// 25. dangling (拎起悬空左右轻晃 — collar-pivoted gentle pendulum sway on airborne sprite)
do {
    let d0 = transformCell2x(jmpF[1], pivotX: 192, pivotY: 96, deg: 0, shiftX: 0, shiftY: 4)
    let dL1 = transformCell2x(jmpF[1], pivotX: 192, pivotY: 96, deg: -2.2, shiftX: 0, shiftY: 4)
    let dL2 = transformCell2x(jmpF[3], pivotX: 192, pivotY: 96, deg: -4.0, shiftX: 0, shiftY: 4)
    let dR1 = transformCell2x(jmpF[1], pivotX: 192, pivotY: 96, deg: 2.2, shiftX: 0, shiftY: 4)
    let dR2 = transformCell2x(jmpF[3], pivotX: 192, pivotY: 96, deg: 4.0, shiftX: 0, shiftY: 4)
    built.append(BuiltClip(
        name: "dangling", cells2x: [d0, dL1, dL2, dR1, dR2],
        introFrames: nil, introMs: nil,
        frames: [0, 1, 2, 1, 0, 3, 4, 3],
        ms: [90, 95, 130, 95, 90, 95, 130, 95],
        outroFrames: nil, outroMs: nil
    ))
}

// 26. falling (重力下落发丝裙摆微扬)
do {
    let f0 = jmpF[3]
    let f1 = warpSingle2x(source: jmpF[3], toward: jmpF[2], amount: 0.35)
    let f2 = warpSingle2x(source: jmpF[1], toward: jmpF[3], amount: 0.45)
    built.append(BuiltClip(
        name: "falling", cells2x: [f0, f1, f2],
        introFrames: nil, introMs: nil,
        frames: [0, 1, 0, 2],
        ms: [75, 80, 75, 80],
        outroFrames: nil, outroMs: nil
    ))
}

// 27. landing (触地微蹲缓冲回弹)
do {
    let l0 = jmpF[3]
    let l1 = warpSingle2x(source: jmpF[0], toward: jmpF[3], amount: 0.38)
    let l2 = jmpF[0] // bent-knee crouch absorb!
    let l3 = warpSingle2x(source: jmpF[0], toward: idle0, amount: 0.45)
    let l4 = warpSingle2x(source: idle0, toward: jmpF[0], amount: 0.25)
    built.append(BuiltClip(
        name: "landing", cells2x: [l0, l1, l2, l3, l4, idle0],
        introFrames: nil, introMs: nil,
        frames: [0, 1, 2, 3, 4, 5],
        ms: [40, 45, 85, 55, 50, 45],
        outroFrames: nil, outroMs: nil
    ))
}

let unifiedBoxMinX = 14
let unifiedBoxMinYTop = 13
let unifiedBoxW = 164
let unifiedBoxH = 192
let unifiedBoxYBottom = 208 - (unifiedBoxMinYTop + unifiedBoxH) // 3
let cropX2 = unifiedBoxMinX * 2
let cropYTop2 = unifiedBoxMinYTop * 2
let cropW2 = unifiedBoxW * 2
let cropH2 = unifiedBoxH * 2
let boxStr = "[\(unifiedBoxMinX), \(unifiedBoxYBottom), \(unifiedBoxW), \(unifiedBoxH)]"

func measureSharpness2x(_ straight: [UInt8], w: Int, h: Int) -> Double {
    var sum = 0.0, count = 0
    for y in 1..<(h - 1) {
        for x in 1..<(w - 1) {
            let i = (y * w + x) * 4
            if straight[i + 3] > 200 {
                let l = 0.299 * Double(straight[i]) + 0.587 * Double(straight[i+1]) + 0.114 * Double(straight[i+2])
                let lr = 0.299 * Double(straight[i+4]) + 0.587 * Double(straight[i+5]) + 0.114 * Double(straight[i+6])
                let ld = 0.299 * Double(straight[i+w*4]) + 0.587 * Double(straight[i+w*4+1]) + 0.114 * Double(straight[i+w*4+2])
                sum += abs(l - lr) + abs(l - ld)
                count += 1
            }
        }
    }
    return sum / Double(max(1, count))
}

var jsonEntries = [String]()
for b in built {
    let cols = b.cells2x.count
    let outW = cropW2 * cols, outH = cropH2
    var outSheet = [UInt8](repeating: 0, count: outW * outH * 4)

    for (f, cellPre) in b.cells2x.enumerated() {
        let straight = preToStraight8(cellPre)
        for y in 0..<cropH2 {
            let srcStart = ((cropYTop2 + y) * 384 + cropX2) * 4
            let dstStart = (y * outW + f * cropW2) * 4
            outSheet[dstStart..<(dstStart + cropW2 * 4)] = straight[srcStart..<(srcStart + cropW2 * 4)]
        }
    }

    let outURL = actionsDir.appendingPathComponent("\(b.name).png")
    try saveCompressedStraightPNG(straightRGBA: outSheet, width: outW, height: outH, to: outURL)

    let sharp = measureSharpness2x(outSheet, w: outW, h: outH)
    var fields = [
        "    \"box\": \(boxStr)",
        "    \"frames\": [\(b.frames.map(String.init).joined(separator: ", "))]",
        "    \"ms\": [\(b.ms.map(String.init).joined(separator: ", "))]"
    ]
    if let inf = b.introFrames, let inm = b.introMs {
        fields.append("    \"introFrames\": [\(inf.map(String.init).joined(separator: ", "))]")
        fields.append("    \"introMs\": [\(inm.map(String.init).joined(separator: ", "))]")
    }
    if let outf = b.outroFrames, let outm = b.outroMs {
        fields.append("    \"outroFrames\": [\(outf.map(String.init).joined(separator: ", "))]")
        fields.append("    \"outroMs\": [\(outm.map(String.init).joined(separator: ", "))]")
    }
    jsonEntries.append("  \"\(b.name)\": {\n" + fields.joined(separator: ",\n") + "\n  }")
    print(String(format: "Enhanced 2x %13@ -> %4dx%3d (2x edge gradient: %.1f)", b.name, outW, outH, sharp))
}

let jsonText = "{\n" + jsonEntries.joined(separator: ",\n") + "\n}\n"
try Data(jsonText.utf8).write(to: actionsDir.appendingPathComponent("clips.json"))
