import AppKit
import Vision
import ImageIO
import UniformTypeIdentifiers

let space = CGColorSpace(name: CGColorSpace.sRGB)!
let artifactDir = "/Users/alec/.gemini/antigravity/brain/e8272a9f-1b9d-41dc-9040-39b944a3f968"
let backupDir = "素材/原始动作"

struct ExtractedCell {
    var w: Int
    var h: Int
    var preRGBA: [UInt8]
    var minX: Int
    var maxX: Int
    var minY: Int
    var maxY: Int
    var headCenterX: Float
}

// Extract all 8 cells from a 4x2 1376x768 sheet on #2E3440 slate, preserving fine translucent steam/butterflies while stripping slate gaps.
func extractGrid4x2(jpgName: String, preserveGlowAndSteam: Bool = false) -> [ExtractedCell] {
    let url = URL(fileURLWithPath: "\(artifactDir)/\(jpgName)")
    let src = CGImageSourceCreateWithURL(url as CFURL, nil)!
    let rawCG = CGImageSourceCreateImageAtIndex(src, 0, nil)!
    let W = rawCG.width, H = rawCG.height
    let cellW = W / 4, cellH = H / 2

    var fullBuf = [UInt8](repeating: 0, count: W * H * 4)
    let ctx = CGContext(data: &fullBuf, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.draw(rawCG, in: CGRect(x: 0, y: 0, width: W, height: H))

    let bgR = Float(fullBuf[0]), bgG = Float(fullBuf[1]), bgB = Float(fullBuf[2])
    var results = [ExtractedCell]()

    for row in 0..<2 {
        for col in 0..<4 {
            var sub = [UInt8](repeating: 0, count: cellW * cellH * 4)
            for y in 0..<cellH {
                let s = ((row * cellH + y) * W + col * cellW) * 4
                sub[(y * cellW * 4)..<((y + 1) * cellW * 4)] = fullBuf[s..<(s + cellW * 4)]
            }
            let subCtx = CGContext(data: &sub, width: cellW, height: cellH, bitsPerComponent: 8, bytesPerRow: cellW * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            let subCG = subCtx.makeImage()!

            let req = VNGenerateForegroundInstanceMaskRequest()
            let handler = VNImageRequestHandler(cgImage: subCG, options: [:])
            try! handler.perform([req])
            let obs = req.results!.first!
            let maskPB = try! obs.generateScaledMaskForImage(forInstances: obs.allInstances, from: handler)
            CVPixelBufferLockBaseAddress(maskPB, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(maskPB, .readOnly) }
            let mw = CVPixelBufferGetWidth(maskPB), mh = CVPixelBufferGetHeight(maskPB)
            let mbpr = CVPixelBufferGetBytesPerRow(maskPB)
            let mbase = CVPixelBufferGetBaseAddress(maskPB)!.assumingMemoryBound(to: UInt8.self)

            var out = [UInt8](repeating: 0, count: cellW * cellH * 4)
            var minX = cellW, maxX = 0, minY = cellH, maxY = 0

            for y in 0..<cellH {
                let my = min(mh - 1, y * mh / cellH)
                let mrow = UnsafeRawPointer(mbase + my * mbpr).assumingMemoryBound(to: Float.self)
                for x in 0..<cellW {
                    let mx = min(mw - 1, x * mw / cellW)
                    let vMask = mrow[mx]
                    let i = y * cellW + x
                    let r0 = Float(sub[i * 4]), g0 = Float(sub[i * 4 + 1]), b0 = Float(sub[i * 4 + 2])
                    let dist = sqrt((r0 - bgR)*(r0 - bgR) + (g0 - bgG)*(g0 - bgG) + (b0 - bgB)*(b0 - bgB))

                    var alphaF = vMask
                    if preserveGlowAndSteam && dist > 26 {
                        // Capture delicate teacup steam wisps & detached glowing butterfly smoothly!
                        let chromaAlpha = min(1.0, (dist - 24.0) / 48.0)
                        alphaF = max(alphaF, chromaAlpha)
                    }
                    if dist < 23 || (dist < 36 && b0 > r0 + 8 && g0 > r0 + 2) {
                        let bgCut: Float = dist < 21 ? 0 : (dist - 21) / 15.0
                        alphaF = min(alphaF, bgCut)
                    }
                    if alphaF < 0.08 { continue }
                    let a = min(1.0, alphaF)

                    var r = r0, g = g0, b = b0
                    if a < 0.96 {
                        let inv = max(0.25, a)
                        r = min(255, max(0, (r0 - bgR * (1 - a)) / inv))
                        g = min(255, max(0, (g0 - bgG * (1 - a)) / inv))
                        b = min(255, max(0, (b0 - bgB * (1 - a)) / inv))
                    }
                    let ab = UInt8((a * 255).rounded())
                    out[i * 4 + 0] = UInt8(min(Int(ab), Int((r * a).rounded())))
                    out[i * 4 + 1] = UInt8(min(Int(ab), Int((g * a).rounded())))
                    out[i * 4 + 2] = UInt8(min(Int(ab), Int((b * a).rounded())))
                    out[i * 4 + 3] = ab

                    // Only use solid character body (vMask > 0.6 && ab > 160) for character height/baseline measurement so floating butterflies/steam never skew scale!
                    if vMask > 0.6 && ab > 160 {
                        if x < minX { minX = x }; if x > maxX { maxX = x }
                        if y < minY { minY = y }; if y > maxY { maxY = y }
                    }
                }
            }

            let chH = max(1, maxY - minY)
            let hy0 = minY + Int(Float(chH) * 0.16)
            let hy1 = minY + Int(Float(chH) * 0.38)
            var headSumX: Float = 0, headCount: Float = 0
            for y in hy0...hy1 {
                for x in minX...maxX {
                    if out[(y * cellW + x) * 4 + 3] > 200 {
                        headSumX += Float(x); headCount += 1
                    }
                }
            }
            let hcx = headCount > 0 ? headSumX / headCount : Float(minX + maxX) * 0.5
            results.append(ExtractedCell(w: cellW, h: cellH, preRGBA: out, minX: minX, maxX: maxX, minY: minY, maxY: maxY, headCenterX: hcx))
        }
    }
    return results
}

// Render selected cells into a native 2x (384x416 per col) strip locked to exact targetHeight2x & bottomMarginFrom416!
func saveNormalized2xStrip(
    cells: [ExtractedCell],
    indices: [Int],
    targetHeight2x: CGFloat = 320.0,
    bottomMargin2x: CGFloat = 16.0,
    targetHeadCenterX2x: CGFloat = 192.0,
    to filename: String
) {
    let cols = indices.count
    let outW = 384 * cols, outH = 416
    var strip = [UInt8](repeating: 0, count: outW * outH * 4)
    let ctx = CGContext(data: &strip, width: outW, height: outH, bitsPerComponent: 8, bytesPerRow: outW * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high

    for (outIdx, srcIdx) in indices.enumerated() {
        var c = cells[srcIdx]
        let cCtx = CGContext(data: &c.preRGBA, width: c.w, height: c.h, bitsPerComponent: 8, bytesPerRow: c.w * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let cImg = cCtx.makeImage()!

        let charH = CGFloat(max(1, c.maxY - c.minY + 1))
        let scale = targetHeight2x / charH
        let drawW = CGFloat(c.w) * scale
        let drawH = CGFloat(c.h) * scale

        let srcBottomMargin = CGFloat(c.h - 1 - c.maxY) * scale
        let dstOriginY = bottomMargin2x - srcBottomMargin
        let dstOriginX = CGFloat(outIdx * 384) + targetHeadCenterX2x - CGFloat(c.headCenterX) * scale

        ctx.saveGState()
        ctx.clip(to: CGRect(x: outIdx * 384, y: 0, width: 384, height: 416))
        ctx.draw(cImg, in: CGRect(x: dstOriginX, y: dstOriginY, width: drawW, height: drawH))
        ctx.restoreGState()
    }

    let outURL = URL(fileURLWithPath: "\(backupDir)/\(filename)")
    let dst = CGImageDestinationCreateWithURL(outURL as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dst, ctx.makeImage()!, nil)
    CGImageDestinationFinalize(dst)
    print("Saved \(filename) (\(outW)x\(outH), \(cols) frames)")
}

// 1. tea (all 8 frames, preserving teacup steam wisps!)
let teaCells = extractGrid4x2(jpgName: "dragon_tea_spritesheet_1795783312820.jpg", preserveGlowAndSteam: true)
saveNormalized2xStrip(cells: teaCells, indices: [0, 1, 2, 3, 4, 5, 6, 7], targetHeadCenterX2x: 190, to: "tea-2x.png")

// 2. butterfly (7 clean frames [0,1,2,4,5,6,7], preserving glowing lavender butterfly!)
let bflyCells = extractGrid4x2(jpgName: "butterfly_sprite_sheet_v2_1795783345457.jpg", preserveGlowAndSteam: true)
saveNormalized2xStrip(cells: bflyCells, indices: [0, 1, 2, 4, 5, 6, 7], targetHeadCenterX2x: 190, to: "butterfly-2x.png")

// 3. cheek-rest (clean front frames [7, 1, 3, 4, 5, 6])
let cheekCells = extractGrid4x2(jpgName: "dragon_cheek_rest_sheet_v2_1795783341130.jpg")
saveNormalized2xStrip(cells: cheekCells, indices: [7, 1, 3, 4, 5, 6], targetHeadCenterX2x: 190, to: "cheek-rest-2x.png")

// 4. yawning (clean frames [0, 1, 2, 4, 5, 6, 7])
let yawnCells = extractGrid4x2(jpgName: "dragon_yawning_spritesheet_v2_1795783345413.jpg")
saveNormalized2xStrip(cells: yawnCells, indices: [0, 1, 2, 4, 5, 6, 7], targetHeadCenterX2x: 190, to: "yawning-2x.png")

// 5. tail-hug (Row 1 [0,1,2,3]) & tail-groom (Row 2 [4,5,6,7])
let tailCells = extractGrid4x2(jpgName: "dragon_tail_sprite_sheet_final_1795783369155.jpg")
saveNormalized2xStrip(cells: tailCells, indices: [0, 1, 2, 3], targetHeadCenterX2x: 190, to: "tail-hug-2x.png")
saveNormalized2xStrip(cells: tailCells, indices: [4, 5, 6, 7], targetHeadCenterX2x: 190, to: "tail-groom-2x.png")

// 6. perch-dangle & perch-read:
// Composite Cell 3's sitting dragon tail behind cells missing the tail, and synthesize right-leg kick by mirroring lower legs (< skirt hem) of Cell 0!
var perchCells = extractGrid4x2(jpgName: "dragon_perch_sheet_1795783318663.jpg")
let tailDonor = perchCells[3]
let cw = tailDonor.w, ch = tailDonor.h

// Composite sitting tail from donor (x - donor.headCenterX > 22 && y > donor.minY + 170) behind cells [0, 1, 2, 4, 6, 7]
for idx in [0, 1, 2, 4, 6, 7] {
    let dxShift = Int((perchCells[idx].headCenterX - tailDonor.headCenterX).rounded())
    let dyShift = perchCells[idx].minY - tailDonor.minY
    for y in max(0, tailDonor.minY + 175)..<ch {
        for x in Int(tailDonor.headCenterX + 18)..<cw {
            let si = (y * cw + x) * 4
            let sa = Int(tailDonor.preRGBA[si + 3])
            if sa == 0 { continue }
            let dx = x + dxShift, dy = y + dyShift
            guard dx >= 0 && dx < cw && dy >= 0 && dy < ch else { continue }
            let di = (dy * cw + dx) * 4
            let da = Int(perchCells[idx].preRGBA[di + 3])
            // Alpha-under compositing: place tail cleanly BEHIND existing foreground skirt/hair!
            if da < 250 {
                let invD = 255 - da
                for c in 0..<3 {
                    perchCells[idx].preRGBA[di + c] = UInt8(min(255, Int(perchCells[idx].preRGBA[di + c]) + (Int(tailDonor.preRGBA[si + c]) * invD) / 255))
                }
                perchCells[idx].preRGBA[di + 3] = UInt8(min(255, da + (sa * invD) / 255))
            }
        }
    }
}

// Create Cell 8 = seamless right-boot kick sitting frame: mirror tail-free original Cell 0 around headCenterX, then composite Cell 3's tail on the right!
let rawPerch0 = extractGrid4x2(jpgName: "dragon_perch_sheet_1795783318663.jpg")[0]
var rightKick = rawPerch0
let pivot0 = rawPerch0.headCenterX
for y in 0..<ch {
    for x in 0..<cw {
        let di = (y * cw + x) * 4
        rightKick.preRGBA[di] = 0; rightKick.preRGBA[di+1] = 0; rightKick.preRGBA[di+2] = 0; rightKick.preRGBA[di+3] = 0
        let sx = Int((2.0 * pivot0 - Float(x)).rounded())
        if sx >= 0 && sx < cw {
            let si = (y * cw + sx) * 4
            for c in 0..<4 { rightKick.preRGBA[di + c] = rawPerch0.preRGBA[si + c] }
        }
    }
}
// Composite sitting dragon tail behind rightKick on the right side just like the other sitting frames!
do {
    let dxShift = Int((rightKick.headCenterX - tailDonor.headCenterX).rounded())
    let dyShift = rightKick.minY - tailDonor.minY
    for y in max(0, tailDonor.minY + 175)..<ch {
        for x in Int(tailDonor.headCenterX + 18)..<cw {
            let si = (y * cw + x) * 4
            let sa = Int(tailDonor.preRGBA[si + 3])
            if sa == 0 { continue }
            let dx = x + dxShift, dy = y + dyShift
            guard dx >= 0 && dx < cw && dy >= 0 && dy < ch else { continue }
            let di = (dy * cw + dx) * 4
            let da = Int(rightKick.preRGBA[di + 3])
            if da < 250 {
                let invD = 255 - da
                for c in 0..<3 {
                    rightKick.preRGBA[di + c] = UInt8(min(255, Int(rightKick.preRGBA[di + c]) + (Int(tailDonor.preRGBA[si + c]) * invD) / 255))
                }
                rightKick.preRGBA[di + 3] = UInt8(min(255, da + (sa * invD) / 255))
            }
        }
    }
}
perchCells.append(rightKick) // index 8!

// Note on sitting vertical placement in 416px tall 2x cell:
// bottomMargin2x = 12 puts dangling boot tips at y_top = 404, and with targetHeight2x = 316, her sitting hip crease lands right at y_top = 360 (28pt from bottom = exact window titlebar ledge.y!)!
saveNormalized2xStrip(cells: perchCells, indices: [3, 0, 1, 8, 3, 2, 1, 8], targetHeight2x: 316, bottomMargin2x: 12, targetHeadCenterX2x: 190, to: "perch-dangle-2x.png")
saveNormalized2xStrip(cells: perchCells, indices: [3, 4, 6, 7, 6, 4], targetHeight2x: 316, bottomMargin2x: 12, targetHeadCenterX2x: 190, to: "perch-read-2x.png")
