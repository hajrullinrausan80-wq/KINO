import Foundation
import UIKit
import simd

struct ExtractedLookResult {
    let name: String
    let cubeURL: URL
    let parsedLUT: ParsedCubeLUT
    let swatches: [SIMD3<Float>]
    let thumbnail: UIImage
}

/// Cinema DI Instant Look Match Engine v3.0 ("Укради цвет с кадра" — DaVinci / FilmConvert level)
/// 1. Built directly on Apple's official 65x65x65 `AppleLog2_to_Rec709` mastering LUT (`00_True_Neutral.cube`)
/// 2. Parametric Filmic S-Curve (preserves live camera exposure while matching reference contrast, matte black lift & highlight roll-off)
/// 3. 12-Vector OKLCh Color Harmony (Hue-vs-Hue, Hue-vs-Sat, Hue-vs-Luma + automatic stray-hue muting!)
/// 4. Clean-black-protected 3-Zone OKLab Split Toning (Shadow / Midtone / Highlight color poles)
/// 5. Built-in Skin-Tone Anchor + Subtractive Film Dye Density + Creamy Highlight Desaturation
enum LookMatchGenerator {

    private static let cachedNeutralBaseLUT: ParsedCubeLUT? = {
        if let url = Bundle.main.url(forResource: "00_True_Neutral", withExtension: "cube") {
            return CubeLUTParser.parse(url: url)
        }
        return nil
    }()

    static func generateLook(from image: UIImage, name: String, outputDirectory: URL) -> ExtractedLookResult? {
        guard let cgImage = image.cgImage else { return nil }

        // 1. Downscale reference still to 144x144 sRGB for rich, noise-free DI color analysis
        let sampleW = 144
        let sampleH = 144
        var pixels = [UInt8](repeating: 0, count: sampleW * sampleH * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixels,
            width: sampleW,
            height: sampleH,
            bitsPerComponent: 8,
            bytesPerRow: sampleW * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: sampleW, height: sampleH))

        let totalPixels = sampleW * sampleH
        var refLumas = [Float]()
        refLumas.reserveCapacity(totalPixels)

        // 3-zone OKLab chromaticity accumulators (Shadows / Midtones / Highlights)
        var shAB = SIMD2<Float>(0, 0); var shW: Float = 0
        var mdAB = SIMD2<Float>(0, 0); var mdW: Float = 0
        var hiAB = SIMD2<Float>(0, 0); var hiW: Float = 0

        // 12-vector OKLCh Hue sectors (every 30 deg) for Hue-vs-Hue, Hue-vs-Sat, Hue-vs-Luma & Harmony Muting
        let numSectors = 12
        var secSin = [Float](repeating: 0, count: numSectors)
        var secCos = [Float](repeating: 0, count: numSectors)
        var secChroma = [Float](repeating: 0, count: numSectors)
        var secLuma = [Float](repeating: 0, count: numSectors)
        var secWeight = [Float](repeating: 0, count: numSectors)
        var secPixelCount = [Float](repeating: 0, count: numSectors)

        // 5 tonal buckets for UI palette swatches
        var bucketSum = [SIMD3<Float>](repeating: .zero, count: 5)
        var bucketCount = [Float](repeating: 0, count: 5)
        var globalChromaSum: Float = 0
        var chromaticPixels: Float = 0

        for i in 0..<totalPixels {
            let idx = i * 4
            let r = Float(pixels[idx]) / 255.0
            let g = Float(pixels[idx + 1]) / 255.0
            let b = Float(pixels[idx + 2]) / 255.0
            let srgb = SIMD3<Float>(r, g, b)

            let lab = srgbToOKLab(srgb)
            let L = lab.x
            let a = lab.y
            let bl = lab.z
            let C = sqrt(a * a + bl * bl)

            refLumas.append(L)
            globalChromaSum += C

            let bIdx = min(4, max(0, Int(L * 5.0)))
            bucketSum[bIdx] += srgb
            bucketCount[bIdx] += 1

            // Chroma-weighted 3-zone split-toning poles (captures the true color cast of shadows/mids/highs!)
            let zW: Float = 0.35 + C * 4.0
            if L > 0.05 && L < 0.36 {
                shAB += SIMD2<Float>(a, bl) * zW; shW += zW
            } else if L >= 0.36 && L < 0.72 {
                mdAB += SIMD2<Float>(a, bl) * zW; mdW += zW
            } else if L >= 0.72 && L < 0.97 {
                hiAB += SIMD2<Float>(a, bl) * zW; hiW += zW
            }

            if C > 0.024 {
                chromaticPixels += 1
                let hueDeg = positiveDegrees(atan2(bl, a) * 180.0 / Float.pi)
                let sector = min(numSectors - 1, Int(hueDeg / 30.0))
                let w = C * C + 0.01
                let rad = hueDeg * Float.pi / 180.0
                secSin[sector] += sin(rad) * w
                secCos[sector] += cos(rad) * w
                secChroma[sector] += C * w
                secLuma[sector] += L * w
                secWeight[sector] += w
                secPixelCount[sector] += 1
            }
        }

        // 2. Parametric Filmic S-Curve (matches contrast, matte black lift & highlight roll-off WITHOUT breaking live exposure!)
        refLumas.sort()
        let p02 = refLumas[max(0, Int(Float(totalPixels) * 0.02))]
        let p15 = refLumas[max(0, Int(Float(totalPixels) * 0.15))]
        let p50 = refLumas[max(0, Int(Float(totalPixels) * 0.50))]
        let p85 = refLumas[min(totalPixels - 1, Int(Float(totalPixels) * 0.85))]
        let p98 = refLumas[min(totalPixels - 1, Int(Float(totalPixels) * 0.98))]

        // Soft film matte black lift (0.00..0.055) & highlight ceiling (0.90..1.00)
        let matteBlackLift = min(max((p02 - 0.03) * 0.52, 0.0), 0.052)
        let highlightCeil = min(max(0.92 + (p98 - 0.86) * 0.55, 0.90), 0.995)
        // Contrast slope derived from p85 - p15 spread (compressed spread = low-con dreamy; wide spread = punchy cinema)
        let refSpread = max(0.22, p85 - p15)
        let filmContrast = min(max(1.0 + (refSpread - 0.48) * 0.72, 0.78), 1.34)
        // Gentle midtone mood bias (clamped so dark movie stills stay moody without turning daytime video pitch black!)
        let midBias = min(max((p50 - 0.50) * 0.24, -0.075), 0.075)

        // 3. 3-Zone OKLab Split-Toning Poles (stronger, cleaner cinema color signature!)
        func clampAB(_ v: SIMD2<Float>, limit: Float) -> SIMD2<Float> {
            let m = simd_length(v)
            if m <= limit || m < 0.0001 { return v }
            return v * (limit / m)
        }
        let shShift = shW > 4.0 ? clampAB((shAB / shW) * 0.92, limit: 0.072) : .zero
        let mdShift = mdW > 4.0 ? clampAB((mdAB / mdW) * 0.68, limit: 0.052) : .zero
        let hiShift = hiW > 4.0 ? clampAB((hiAB / hiW) * 0.85, limit: 0.068) : .zero

        // 4. 12-Vector OKLCh Color Harmony (Hue-vs-Hue, Hue-vs-Sat, Hue-vs-Luma + Stray-Hue Muting!)
        let avgChroma = globalChromaSum / Float(max(1, totalPixels))
        let globalSatScale = min(max(0.74 + (avgChroma - 0.060) * 4.8, 0.52), 1.38)
        let avgSecShare = max(1.0, chromaticPixels / Float(numSectors))

        var hueShiftRad = [Float](repeating: 0, count: numSectors)
        var hueSatMult  = [Float](repeating: 1.0, count: numSectors)
        var hueLumaAdj  = [Float](repeating: 0.0, count: numSectors)

        // Find dominant hue direction so minor stray hues gently harmonize toward the film palette
        var domSin: Float = 0, domCos: Float = 0
        for s in 0..<numSectors {
            domSin += secSin[s]
            domCos += secCos[s]
        }
        let domHueDeg = positiveDegrees(atan2(domSin, domCos) * 180.0 / Float.pi)

        for s in 0..<numSectors {
            let centerDeg = Float(s) * 30.0 + 15.0
            let shareRatio = secPixelCount[s] / avgSecShare
            if secWeight[s] > 0.25 && secPixelCount[s] > 10 {
                let meanDeg = positiveDegrees(atan2(secSin[s], secCos[s]) * 180.0 / Float.pi)
                var deltaDeg = meanDeg - centerDeg
                if deltaDeg > 180 { deltaDeg -= 360 }
                if deltaDeg < -180 { deltaDeg += 360 }
                // Stronger, authentic hue separation (up to ±28 deg!)
                let clampedShift = min(max(deltaDeg * 0.82, -28.0), 28.0)
                hueShiftRad[s] = clampedShift * Float.pi / 180.0

                let meanC = secChroma[s] / secWeight[s]
                // Rich cinema palette harmony: boost dominant hues, gently mute sparse stray hues!
                let presenceBoost = min(max(0.72 + shareRatio * 0.28, 0.64), 1.24)
                hueSatMult[s] = min(max((0.68 + meanC * 3.8) * presenceBoost, 0.52), 1.38)

                // Hue-vs-Luma (Film Color Density): if this hue is deep/dark in the movie still, deepen it!
                let meanL = secLuma[s] / secWeight[s]
                hueLumaAdj[s] = min(max((meanL - 0.54) * 0.14, -0.065), 0.045)
            } else {
                // Stray hue absent from the movie still -> gently mute & pull slightly toward film's dominant color harmony!
                var pullDeg = domHueDeg - centerDeg
                if pullDeg > 180 { pullDeg -= 360 }
                if pullDeg < -180 { pullDeg += 360 }
                hueShiftRad[s] = min(max(pullDeg * 0.16, -16.0), 16.0) * Float.pi / 180.0
                hueSatMult[s] = 0.62 // Mutes distracting colors that don't belong to the reference palette!
                hueLumaAdj[s] = -0.02
            }
        }

        // Smooth circularly across adjacent 12 sectors so transitions never band!
        func smoothCircular(_ arr: [Float]) -> [Float] {
            var out = [Float](repeating: 0, count: numSectors)
            for i in 0..<numSectors {
                let prev = arr[(i - 1 + numSectors) % numSectors]
                let curr = arr[i]
                let next = arr[(i + 1) % numSectors]
                out[i] = prev * 0.22 + curr * 0.56 + next * 0.22
            }
            return out
        }
        hueShiftRad = smoothCircular(hueShiftRad)
        hueSatMult  = smoothCircular(hueSatMult)
        hueLumaAdj  = smoothCircular(hueLumaAdj)

        // 5. Extract 5 clean UI palette swatches
        var swatches: [SIMD3<Float>] = []
        let fallbackL: [Float] = [0.14, 0.32, 0.52, 0.72, 0.88]
        for b in 0..<5 {
            if bucketCount[b] > 4 {
                swatches.append(bucketSum[b] / bucketCount[b])
            } else {
                let fl = fallbackL[b]
                swatches.append(SIMD3<Float>(fl, fl, fl))
            }
        }

        // 6. Synthesize 33x33x33 3D .cube LUT built directly on top of Apple's official 65^3 AppleLog2_to_Rec709 LUT!
        let baseLUT = cachedNeutralBaseLUT
        let dim = 33
        let count = dim * dim * dim
        var floatValues = [Float]()
        floatValues.reserveCapacity(count * 4)

        var cubeLines = [String]()
        cubeLines.reserveCapacity(count + 8)
        cubeLines.append("TITLE \"\(name)\"")
        cubeLines.append("LUT_3D_SIZE \(dim)")
        cubeLines.append("DOMAIN_MIN 0.0 0.0 0.0")
        cubeLines.append("DOMAIN_MAX 1.0 1.0 1.0")

        let invDim = 1.0 / Float(dim - 1)
        for bi in 0..<dim {
            let bIn = Float(bi) * invDim
            for gi in 0..<dim {
                let gIn = Float(gi) * invDim
                for ri in 0..<dim {
                    let rIn = Float(ri) * invDim
                    let logIn = SIMD3<Float>(rIn, gIn, bIn)

                    // Step A: Official Apple Log 2 -> Rec.709 (65x65x65) mastering foundation!
                    let neutralRGB: SIMD3<Float>
                    if let baseLUT {
                        neutralRGB = sampleCubeTrilinear(baseLUT, rgb: logIn)
                    } else {
                        neutralRGB = fallbackLog2To709(logIn)
                    }

                    // Step B: Convert to perceptual OKLab
                    let origLab = srgbToOKLab(neutralRGB)
                    let origL = origLab.x
                    let origA = origLab.y
                    let origB = origLab.z
                    let origC = sqrt(origA * origA + origB * origB)
                    let origHueDeg = positiveDegrees(atan2(origB, origA) * 180.0 / Float.pi)

                    // Step C: Parametric Filmic S-Curve (contrast + mood + matte black lift + soft shoulder)
                    let pivoted = (origL - 0.50) * filmContrast + 0.50 + midBias * (4.0 * origL * (1.0 - origL))
                    let clampedL = min(max(pivoted, 0.0), 1.0)
                    // Smooth Hermite S-shoulder so highlights roll off like celluloid film
                    let sHermite = clampedL * clampedL * (3.0 - 2.0 * clampedL)
                    let blendedL = clampedL * 0.72 + sHermite * 0.28
                    var L = matteBlackLift + blendedL * (highlightCeil - matteBlackLift)

                    // Step D: 12-Vector OKLCh Hue-vs-Hue, Hue-vs-Sat & Hue-vs-Luma separation
                    let secPos = origHueDeg / 30.0
                    let s0 = Int(floor(secPos)) % numSectors
                    let s1 = (s0 + 1) % numSectors
                    let frac = secPos - floor(secPos)
                    let smoothF = frac * frac * (3.0 - 2.0 * frac)

                    let hShift = hueShiftRad[s0] * (1.0 - smoothF) + hueShiftRad[s1] * smoothF
                    let hSat   = hueSatMult[s0]  * (1.0 - smoothF) + hueSatMult[s1]  * smoothF
                    let hLuma  = hueLumaAdj[s0]  * (1.0 - smoothF) + hueLumaAdj[s1]  * smoothF

                    let cosH = cos(hShift)
                    let sinH = sin(hShift)
                    let effSat = hSat * globalSatScale
                    var a = (origA * cosH - origB * sinH) * effSat
                    var b = (origA * sinH + origB * cosH) * effSat
                    L = min(max(L + hLuma * smoothstep(0.03, 0.14, origC), 0.0), 1.0)

                    // Step E: Clean-black-protected 3-Zone OKLab Split-Toning (Shadow / Mid / Highlight poles)
                    let blackGuard = smoothstep(0.04, 0.20, L)
                    let whiteGuard = 1.0 - smoothstep(0.84, 0.99, L)
                    let wSh = powf(max(1.0 - L, 0.0), 1.85) * blackGuard
                    let wHi = powf(max(L, 0.0), 1.85) * whiteGuard
                    let wMd = max(0.0, 1.0 - powf(max(1.0 - L, 0.0), 1.85) - powf(max(L, 0.0), 1.85)) * blackGuard
                    a += shShift.x * wSh + mdShift.x * wMd + hiShift.x * wHi
                    b += shShift.y * wSh + mdShift.y * wMd + hiShift.y * wHi

                    // Step F: Built-in Skin-Tone Protection (anchors warm peach 44° skin so faces stay cinematic & healthy!)
                    let skinHueDist = min(abs(origHueDeg - 44.0), 360.0 - abs(origHueDeg - 44.0))
                    let skinHueMask = 1.0 - smoothstep(12.0, 30.0, skinHueDist)
                    let skinChromaMask = smoothstep(0.02, 0.055, origC) * (1.0 - smoothstep(0.14, 0.22, origC))
                    let skinLumaMask = smoothstep(0.24, 0.38, origL) * (1.0 - smoothstep(0.80, 0.92, origL))
                    let skinProtect = skinHueMask * skinChromaMask * skinLumaMask * 0.52
                    a = a * (1.0 - skinProtect) + origA * skinProtect
                    b = b * (1.0 - skinProtect) + origB * skinProtect

                    // Step G: Kodak-style Subtractive Color Density & Creamy Highlight Roll-off Desaturation
                    let newC = sqrt(a * a + b * b)
                    L = max(0.0, L - newC * 0.11 * (1.0 - L))
                    let hiDesat = 1.0 - smoothstep(0.78, 0.98, L) * 0.72
                    a *= hiDesat
                    b *= hiDesat

                    let finalRGB = clamp01(okLabToSRGB(SIMD3<Float>(L, a, b)))
                    floatValues.append(finalRGB.x)
                    floatValues.append(finalRGB.y)
                    floatValues.append(finalRGB.z)
                    floatValues.append(1.0)
                    cubeLines.append(String(format: "%.5f %.5f %.5f", finalRGB.x, finalRGB.y, finalRGB.z))
                }
            }
        }

        // 7. Save standard .cube file permanently
        try? FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let safeFileName = "LookMatch_\(Int(Date().timeIntervalSince1970)).cube"
        let outURL = outputDirectory.appendingPathComponent(safeFileName)
        let cubeText = cubeLines.joined(separator: "\n") + "\n"
        do {
            try cubeText.write(to: outURL, atomically: true, encoding: .utf8)
        } catch {
            return nil
        }

        let rawData = floatValues.withUnsafeBufferPointer { Data(buffer: $0) }
        let parsed = ParsedCubeLUT(dimension: dim, data: rawData, isRGBA8: false)
        let thumb = makeThumbnail(from: image, maxSide: 220)
        return ExtractedLookResult(name: name, cubeURL: outURL, parsedLUT: parsed, swatches: swatches, thumbnail: thumb)
    }

    // MARK: - Trilinear Sampler for Official 65x65x65 AppleLog2_to_Rec709 Base LUT

    private static func sampleCubeTrilinear(_ lut: ParsedCubeLUT, rgb: SIMD3<Float>) -> SIMD3<Float> {
        let dim = lut.dimension
        let maxIdx = Float(dim - 1)
        let fx = min(max(rgb.x, 0), 1) * maxIdx
        let fy = min(max(rgb.y, 0), 1) * maxIdx
        let fz = min(max(rgb.z, 0), 1) * maxIdx

        let x0 = min(dim - 1, Int(fx)); let x1 = min(dim - 1, x0 + 1); let tx = fx - Float(x0)
        let y0 = min(dim - 1, Int(fy)); let y1 = min(dim - 1, y0 + 1); let ty = fy - Float(y0)
        let z0 = min(dim - 1, Int(fz)); let z1 = min(dim - 1, z0 + 1); let tz = fz - Float(z0)

        return lut.data.withUnsafeBytes { raw -> SIMD3<Float> in
            let floats = raw.bindMemory(to: Float.self)
            @inline(__always) func at(_ x: Int, _ y: Int, _ z: Int) -> SIMD3<Float> {
                let idx = ((z * dim + y) * dim + x) * 4
                return SIMD3<Float>(floats[idx], floats[idx + 1], floats[idx + 2])
            }
            let c000 = at(x0, y0, z0); let c100 = at(x1, y0, z0)
            let c010 = at(x0, y1, z0); let c110 = at(x1, y1, z0)
            let c001 = at(x0, y0, z1); let c101 = at(x1, y0, z1)
            let c011 = at(x0, y1, z1); let c111 = at(x1, y1, z1)

            let c00 = c000 + (c100 - c000) * tx
            let c10 = c010 + (c110 - c010) * tx
            let c01 = c001 + (c101 - c001) * tx
            let c11 = c011 + (c111 - c011) * tx
            let c0  = c00  + (c10  - c00)  * ty
            let c1  = c01  + (c11  - c01)  * ty
            return clamp01(c0 + (c1 - c0) * tz)
        }
    }

    // MARK: - Perceptual OKLab Color Space Conversions

    @inline(__always)
    private static func srgbToLinear(_ c: Float) -> Float {
        c <= 0.04045 ? (c / 12.92) : powf((c + 0.055) / 1.055, 2.4)
    }

    @inline(__always)
    private static func linearToSRGB(_ c: Float) -> Float {
        let clamped = min(max(c, 0.0), 1.0)
        return clamped <= 0.0031308 ? (clamped * 12.92) : (1.055 * powf(clamped, 1.0 / 2.4) - 0.055)
    }

    @inline(__always)
    private static func srgbToOKLab(_ srgb: SIMD3<Float>) -> SIMD3<Float> {
        let r = srgbToLinear(srgb.x)
        let g = srgbToLinear(srgb.y)
        let b = srgbToLinear(srgb.z)

        let l = 0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b
        let m = 0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b
        let s = 0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b

        let l_ = cbrtf(max(l, 0))
        let m_ = cbrtf(max(m, 0))
        let s_ = cbrtf(max(s, 0))

        return SIMD3<Float>(
            0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_,
            1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_,
            0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_
        )
    }

    @inline(__always)
    private static func okLabToSRGB(_ lab: SIMD3<Float>) -> SIMD3<Float> {
        let L = lab.x, a = lab.y, b = lab.z
        let l_ = L + 0.3963377774 * a + 0.2158037573 * b
        let m_ = L - 0.1055613458 * a - 0.0638541728 * b
        let s_ = L - 0.0894841775 * a - 1.2914855480 * b

        let l = l_ * l_ * l_
        let m = m_ * m_ * m_
        let s = s_ * s_ * s_

        let r = +4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s
        let g = -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s
        let bl = -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s
        return SIMD3<Float>(linearToSRGB(r), linearToSRGB(g), linearToSRGB(bl))
    }

    // MARK: - Math Utilities

    @inline(__always)
    private static func smoothstep(_ edge0: Float, _ edge1: Float, _ x: Float) -> Float {
        let t = min(max((x - edge0) / max(edge1 - edge0, 0.0001), 0.0), 1.0)
        return t * t * (3.0 - 2.0 * t)
    }

    @inline(__always)
    private static func positiveDegrees(_ deg: Float) -> Float {
        let m = deg.truncatingRemainder(dividingBy: 360.0)
        return m < 0 ? (m + 360.0) : m
    }

    @inline(__always)
    private static func fallbackLog2To709(_ logRGB: SIMD3<Float>) -> SIMD3<Float> {
        let pivoted = (logRGB - SIMD3<Float>(repeating: 0.42)) * 1.48 + SIMD3<Float>(repeating: 0.45)
        let clamped = clamp01(pivoted)
        let sCurve = clamped * clamped * (SIMD3<Float>(repeating: 3.0) - clamped * 2.0)
        let toned = clamped * 0.58 + sCurve * 0.42
        let luma = 0.2126 * toned.x + 0.7152 * toned.y + 0.0722 * toned.z
        return clamp01(SIMD3<Float>(repeating: luma) + (toned - SIMD3<Float>(repeating: luma)) * 1.28)
    }

    @inline(__always)
    private static func clamp01(_ v: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3<Float>(min(max(v.x, 0), 1), min(max(v.y, 0), 1), min(max(v.z, 0), 1))
    }

    private static func makeThumbnail(from image: UIImage, maxSide: CGFloat) -> UIImage {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return image }
        let scale = min(maxSide / max(size.width, size.height), 1.0)
        let newSize = CGSize(width: max(1, size.width * scale), height: max(1, size.height * scale))
        let renderer = UIGraphicsImageRenderer(size: newSize)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: newSize))
        }
    }
}
