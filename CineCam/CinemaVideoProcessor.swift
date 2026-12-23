import Foundation
import CoreImage
import Metal
import CoreVideo

final class CinemaVideoProcessor {
    let device: MTLDevice?
    let commandQueue: MTLCommandQueue?
    /// Dedicated unmanaged CIContext for live background CAMetalLayer preview
    let ciContext: CIContext
    /// Separate unmanaged CIContext for background AVAssetWriter recording (zero lock contention!)
    let recordingContext: CIContext
    private let noiseSource: CIImage?

    // Cached CIColorCube filters so 33x33x33 3D LUT textures stay resident in GPU VRAM (ZERO per-frame upload!)
    private let cacheLock = NSLock()
    private var previewCubeCache: [String: CIFilter] = [:]
    private var recordingCubeCache: [String: CIFilter] = [:]

    init() {
        let mtlDevice = MTLCreateSystemDefaultDevice()
        self.device = mtlDevice
        self.commandQueue = mtlDevice?.makeCommandQueue()
        self.noiseSource = CIFilter(name: "CIRandomGenerator")?.outputImage
        if let mtlDevice {
            let opts: [CIContextOption: Any] = [
                .workingColorSpace: NSNull(),
                .cacheIntermediates: false,
                .priorityRequestLow: false
            ]
            self.ciContext = CIContext(mtlDevice: mtlDevice, options: opts)
            self.recordingContext = CIContext(mtlDevice: mtlDevice, options: opts)
        } else {
            let opts: [CIContextOption: Any] = [
                .workingColorSpace: NSNull(),
                .cacheIntermediates: false
            ]
            self.ciContext = CIContext(options: opts)
            self.recordingContext = CIContext(options: opts)
        }
    }

    // MARK: - Cine-Log Flat Profile (Fallback ONLY for non-Pro iPhones without hardware Apple Log / Apple Log 2)

    func applyCineLogCurve(to source: CIImage) -> CIImage {
        var out = source
        if let curve = CIFilter(name: "CIToneCurve") {
            curve.setValue(out, forKey: kCIInputImageKey)
            curve.setValue(CIVector(x: 0.0, y: 0.11), forKey: "inputPoint0")
            curve.setValue(CIVector(x: 0.25, y: 0.36), forKey: "inputPoint1")
            curve.setValue(CIVector(x: 0.50, y: 0.55), forKey: "inputPoint2")
            curve.setValue(CIVector(x: 0.75, y: 0.74), forKey: "inputPoint3")
            curve.setValue(CIVector(x: 1.0, y: 0.89), forKey: "inputPoint4")
            if let curved = curve.outputImage {
                out = curved
            }
        }
        return applyColorControls(out, saturation: 0.72, brightness: 0.0, contrast: 0.78)
    }

    // MARK: - GPU-Cached 3D .cube LUT + Adjustable Bloom + Organic 35mm Film Grain

    func applyLook(
        to source: CIImage,
        look: CinemaLook,
        intensity: Float,
        customCube: ParsedCubeLUT?,
        bloomEnabled: Bool = false,
        bloomIntensity: Float = 0.5,
        grainEnabled: Bool = false,
        grainIntensity: Float = 0.4,
        grainSeed: Int = 0,
        forRecording: Bool = false
    ) -> CIImage {
        var result = source
        let clampedIntensity = min(max(intensity, 0.0), 1.0)

        if look.id != "none", clampedIntensity > 0.01, let cube = customCube,
           let cubeFilter = cachedCubeFilter(id: look.id, cube: cube, forRecording: forRecording) {
            cubeFilter.setValue(source, forKey: kCIInputImageKey)
            if let graded = cubeFilter.outputImage {
                result = clampedIntensity < 0.99 ? blend(source: source, target: graded, amount: clampedIntensity) : graded
            }
        }

        let bAmt = min(max(bloomIntensity, 0.0), 1.0)
        if bloomEnabled && bAmt > 0.01, let bloom = CIFilter(name: "CIBloom") {
            bloom.setValue(result, forKey: kCIInputImageKey)
            bloom.setValue(bAmt * 0.95, forKey: kCIInputIntensityKey)
            bloom.setValue(8.0 + bAmt * 16.0, forKey: kCIInputRadiusKey)
            if let out = bloom.outputImage?.cropped(to: result.extent) {
                result = out
            }
        }

        let gAmt = min(max(grainIntensity, 0.0), 1.0)
        if grainEnabled && gAmt > 0.01, let noise = noiseSource {
            result = applyFilmGrain(to: result, noise: noise, intensity: gAmt, seed: grainSeed)
        }

        return result
    }

    private func cachedCubeFilter(id: String, cube: ParsedCubeLUT, forRecording: Bool) -> CIFilter? {
        cacheLock.lock()
        defer { cacheLock.unlock() }

        if forRecording {
            if let existing = recordingCubeCache[id] { return existing }
            guard let f = CIFilter(name: "CIColorCube") else { return nil }
            f.setValue(cube.dimension, forKey: "inputCubeDimension")
            f.setValue(cube.data, forKey: "inputCubeData")
            recordingCubeCache[id] = f
            return f
        } else {
            if let existing = previewCubeCache[id] { return existing }
            guard let f = CIFilter(name: "CIColorCube") else { return nil }
            f.setValue(cube.dimension, forKey: "inputCubeDimension")
            f.setValue(cube.data, forKey: "inputCubeData")
            previewCubeCache[id] = f
            return f
        }
    }

    private func applyFilmGrain(to image: CIImage, noise: CIImage, intensity: Float, seed: Int) -> CIImage {
        let dx = CGFloat((seed * 73) % 512)
        let dy = CGFloat((seed * 137) % 512)
        let grainScale: CGFloat = 1.35
        let shiftedNoise = noise
            .transformed(by: CGAffineTransform(translationX: dx, y: dy).scaledBy(x: grainScale, y: grainScale))
            .cropped(to: image.extent)

        let alpha = CGFloat(intensity * 0.28)
        let monoGrain = applyMatrix(
            shiftedNoise,
            r: CIVector(x: 0.33, y: 0.33, z: 0.34, w: 0),
            g: CIVector(x: 0.33, y: 0.33, z: 0.34, w: 0),
            b: CIVector(x: 0.33, y: 0.33, z: 0.34, w: 0),
            bias: CIVector(x: 0, y: 0, z: 0, w: 0)
        )

        guard let alphaFilter = CIFilter(name: "CIColorMatrix") else { return image }
        alphaFilter.setValue(monoGrain, forKey: kCIInputImageKey)
        alphaFilter.setValue(CIVector(x: 0, y: 0, z: 0, w: alpha), forKey: "inputAVector")
        guard let softGrain = alphaFilter.outputImage,
              let blendFilter = CIFilter(name: "CISoftLightBlendMode") else { return image }

        blendFilter.setValue(softGrain, forKey: kCIInputImageKey)
        blendFilter.setValue(image, forKey: kCIInputBackgroundImageKey)
        return (blendFilter.outputImage ?? image).cropped(to: image.extent)
    }

    // MARK: - Preview-Only Monitoring Overlays (Focus Peaking & Zebras)

    func applyMonitoringOverlays(
        to image: CIImage,
        focusPeaking: Bool,
        zebras: Bool
    ) -> CIImage {
        var result = image
        if focusPeaking {
            result = overlayFocusPeaking(on: result)
        }
        if zebras {
            result = overlayZebras(on: result)
        }
        return result
    }

    private func overlayFocusPeaking(on image: CIImage) -> CIImage {
        guard let edges = CIFilter(name: "CIEdges") else { return image }
        edges.setValue(image, forKey: kCIInputImageKey)
        edges.setValue(4.2, forKey: kCIInputIntensityKey)
        guard let edgeImg = edges.outputImage else { return image }

        let tinted = applyMatrix(
            edgeImg,
            r: CIVector(x: 0.0, y: 0.0, z: 0.0, w: 0.0),
            g: CIVector(x: 0.65, y: 0.95, z: 0.35, w: 0.0),
            b: CIVector(x: 0.0, y: 0.15, z: 0.0, w: 0.0),
            bias: CIVector(x: 0.0, y: -0.35, z: 0.0, w: 0.0)
        )

        guard let add = CIFilter(name: "CIAdditionCompositing") else { return image }
        add.setValue(tinted, forKey: kCIInputImageKey)
        add.setValue(image, forKey: kCIInputBackgroundImageKey)
        return (add.outputImage ?? image).cropped(to: image.extent)
    }

    private func overlayZebras(on image: CIImage) -> CIImage {
        let mask = applyMatrix(
            image,
            r: CIVector(x: 6.0, y: 6.0, z: 6.0, w: 0),
            g: CIVector(x: 6.0, y: 6.0, z: 6.0, w: 0),
            b: CIVector(x: 6.0, y: 6.0, z: 6.0, w: 0),
            bias: CIVector(x: -16.4, y: -16.4, z: -16.4, w: 0)
        )

        guard let stripes = CIFilter(name: "CIStripesGenerator") else { return image }
        stripes.setValue(CIColor(red: 1.0, green: 0.15, blue: 0.15, alpha: 0.85), forKey: "inputColor0")
        stripes.setValue(CIColor(red: 0.0, green: 0.0, blue: 0.0, alpha: 0.0), forKey: "inputColor1")
        stripes.setValue(8.0, forKey: "inputWidth")
        stripes.setValue(1.0, forKey: "inputSharpness")
        guard let stripeImg = stripes.outputImage?
            .transformed(by: CGAffineTransform(rotationAngle: .pi / 4.0))
            .cropped(to: image.extent) else { return image }

        guard let blendFilter = CIFilter(name: "CIBlendWithMask") else { return image }
        blendFilter.setValue(stripeImg, forKey: kCIInputImageKey)
        blendFilter.setValue(image, forKey: kCIInputBackgroundImageKey)
        blendFilter.setValue(mask, forKey: kCIInputMaskImageKey)
        return (blendFilter.outputImage ?? image).cropped(to: image.extent)
    }

    // MARK: - Ultra-Fast Zero-GPU-Stall Y-Plane Histogram

    func computeFastHistogram(from pixelBuffer: CVPixelBuffer, binCount: Int = 32) -> [Float] {
        guard CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess else {
            return Array(repeating: 0.05, count: binCount)
        }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        var counts = [Int](repeating: 0, count: binCount)
        let formatType = CVPixelBufferGetPixelFormatType(pixelBuffer)
        let is10Bit = (formatType == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange ||
                       formatType == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange)

        if CVPixelBufferIsPlanar(pixelBuffer), let base = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0) {
            let width = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
            let height = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
            let bytesPerRow = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
            let stepY = max(1, height / 36)
            let stepX = max(1, width / 64)

            if is10Bit {
                let rowStride = bytesPerRow / 2
                let ptr = base.assumingMemoryBound(to: UInt16.self)
                for y in stride(from: 0, to: height, by: stepY) {
                    let rowOffset = y * rowStride
                    for x in stride(from: 0, to: width, by: stepX) {
                        let luma16 = Int(ptr[rowOffset + x])
                        let bin = min(binCount - 1, (luma16 * binCount) >> 16)
                        counts[bin] += 1
                    }
                }
            } else {
                let ptr = base.assumingMemoryBound(to: UInt8.self)
                for y in stride(from: 0, to: height, by: stepY) {
                    let rowOffset = y * bytesPerRow
                    for x in stride(from: 0, to: width, by: stepX) {
                        let luma = Int(ptr[rowOffset + x])
                        let bin = min(binCount - 1, (luma * binCount) >> 8)
                        counts[bin] += 1
                    }
                }
            }
        }

        let maxCount = Float(max(counts.max() ?? 1, 1))
        return counts.map { Float($0) / maxCount }
    }

    // MARK: - CoreImage Filter Helpers

    private func blend(source: CIImage, target: CIImage, amount: Float) -> CIImage {
        guard let filter = CIFilter(name: "CIDissolveTransition") else { return target }
        filter.setValue(source, forKey: kCIInputImageKey)
        filter.setValue(target, forKey: kCIInputTargetImageKey)
        filter.setValue(amount, forKey: kCIInputTimeKey)
        return filter.outputImage ?? target
    }

    private func applyColorControls(_ image: CIImage, saturation: Float, brightness: Float, contrast: Float) -> CIImage {
        guard let f = CIFilter(name: "CIColorControls") else { return image }
        f.setValue(image, forKey: kCIInputImageKey)
        f.setValue(saturation, forKey: kCIInputSaturationKey)
        f.setValue(brightness, forKey: kCIInputBrightnessKey)
        f.setValue(contrast, forKey: kCIInputContrastKey)
        return f.outputImage ?? image
    }

    private func applyMatrix(_ image: CIImage, r: CIVector, g: CIVector, b: CIVector, bias: CIVector) -> CIImage {
        guard let f = CIFilter(name: "CIColorMatrix") else { return image }
        f.setValue(image, forKey: kCIInputImageKey)
        f.setValue(r, forKey: "inputRVector")
        f.setValue(g, forKey: "inputGVector")
        f.setValue(b, forKey: "inputBVector")
        f.setValue(bias, forKey: "inputBiasVector")
        return f.outputImage ?? image
    }
}
