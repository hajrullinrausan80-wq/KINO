import Foundation
import Vision
import CoreML
import CoreVideo
import CoreImage
import simd

/// Media-Only Synchronous 512x512 CoreML BiSeNet FaceParsing State (KINO v15.0):
/// - Live camera keeps 0% CPU/GPU/ANE overhead (FaceRetouchTracker.processIfNeeded is a no-op).
/// - In Media Editor (ClipEditorView), `detectSingleFrame` runs synchronously per frame for 0.000px lag!
struct FaceRetouchState {
    var poly01: SIMD4<Float> = .zero
    var poly23: SIMD4<Float> = .zero
    var poly45: SIMD4<Float> = .zero
    var poly67: SIMD4<Float> = .zero
    var poly89: SIMD4<Float> = .zero
    var polyAB: SIMD4<Float> = .zero
    /// When `aiMaskBuffer != nil`: stores upright top-left ROI `(roiLeft, roiTop, roiWidth, roiHeight)` in [0..1].
    var faceBounds: SIMD4<Float> = .zero
    var leftEyeCenterRadii: SIMD4<Float> = .zero
    var rightEyeCenterRadii: SIMD4<Float> = .zero
    var eyeAxes: SIMD4<Float> = SIMD4<Float>(1, 0, 1, 0)
    var mouthCenterRadii: SIMD4<Float> = .zero
    var nostrilCenterRadii: SIMD4<Float> = .zero
    var mouthNostrilAxes: SIMD4<Float> = SIMD4<Float>(1, 0, 1, 0)
    var leftBrowAM: SIMD4<Float> = .zero
    var rightBrowAM: SIMD4<Float> = .zero
    var browTails: SIMD4<Float> = .zero
    /// (rawAspect, feather, normRotationDegrees, hasAIMaskFlag [1.0 = BiSeNet 512x512 active])
    var metrics: SIMD4<Float> = SIMD4<Float>(1.7777778, 0.025, 0.0, 0.0)
    var faceWeight: Float = 0.0
    /// 0 = no face, 2 = CoreML 512x512 BiSeNet AI skin mask active
    var trackingMode: Int = 0
    /// Direct 512x512 CoreML BiSeNet skin probability buffer (255 = skin, 0 = eyes/brows/lashes/lips/glasses/hair/bg)
    var aiMaskBuffer: CVPixelBuffer? = nil
}

/// Lazy, thread-safe CoreML BiSeNet 512x512 FaceParsing engine — loaded ONLY when used inside Media Editor!
private final class MediaFaceParsingModel {
    static let shared = MediaFaceParsingModel()

    private let lock = NSLock()
    private var model: MLModel?
    private var didAttemptLoad = false
    private let ciContext: CIContext = {
        let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        return CIContext(options: [
            .useSoftwareRenderer: false,
            .workingColorSpace: srgb,
            .outputColorSpace: srgb
        ])
    }()

    private func loadModelIfNeeded() -> MLModel? {
        if let m = model { return m }
        if didAttemptLoad { return nil }
        didAttemptLoad = true

        let config = MLModelConfiguration()
        config.computeUnits = .all

        if let compiledURL = Bundle.main.url(forResource: "FaceParsing", withExtension: "mlmodelc"),
           let loaded = try? MLModel(contentsOf: compiledURL, configuration: config) {
            model = loaded
            return loaded
        }
        if let pkgURL = Bundle.main.url(forResource: "FaceParsing", withExtension: "mlpackage"),
           let compiledURL = try? MLModel.compileModel(at: pkgURL),
           let loaded = try? MLModel(contentsOf: compiledURL, configuration: config) {
            model = loaded
            return loaded
        }
        return nil
    }

    func inferSkinMask(pixelBuffer: CVPixelBuffer, rotationAngle: Int) -> FaceRetouchState {
        lock.lock()
        defer { lock.unlock() }

        guard let mlModel = loadModelIfNeeded() else {
            return FaceRetouchState()
        }

        let normAngle = ((rotationAngle % 360) + 360) % 360
        let cgOrient: CGImagePropertyOrientation
        switch normAngle {
        case 90:  cgOrient = .right
        case 180: cgOrient = .down
        case 270: cgOrient = .left
        default:  cgOrient = .up
        }

        // 1. Detect primary face in upright display space (exact match to CIImage.oriented(cgOrient))
        let faceReq = VNDetectFaceRectanglesRequest()
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: cgOrient, options: [:])
        do {
            try handler.perform([faceReq])
        } catch {
            return FaceRetouchState()
        }

        guard let faces = faceReq.results, !faces.isEmpty else {
            return FaceRetouchState()
        }
        guard let bestFace = faces.max(by: { ($0.boundingBox.width * $0.boundingBox.height) < ($1.boundingBox.width * $1.boundingBox.height) }) else {
            return FaceRetouchState()
        }

        let bb = bestFace.boundingBox
        guard bb.width > 0.02, bb.height > 0.02 else {
            return FaceRetouchState()
        }

        // 2. Generously expand ROI to cover forehead, temples, cheeks & chin cleanly
        let padX = bb.width * 0.28
        let padYTop = bb.height * 0.50
        let padYBot = bb.height * 0.22
        let minX = max(0.0, bb.minX - padX)
        let maxX = min(1.0, bb.maxX + padX)
        let minY = max(0.0, bb.minY - padYBot)
        let maxY = min(1.0, bb.maxY + padYTop)
        let roiW = maxX - minX
        let roiH = maxY - minY
        guard roiW > 0.03, roiH > 0.03 else {
            return FaceRetouchState()
        }

        // 3. Crop upright CIImage to ROI & scale cleanly to native 512x512 RGB/BGRA buffer
        let rawCI = CIImage(cvPixelBuffer: pixelBuffer).oriented(cgOrient)
        let ext = rawCI.extent
        guard ext.width > 8, ext.height > 8 else {
            return FaceRetouchState()
        }
        let uprightCI = rawCI.transformed(by: CGAffineTransform(translationX: -ext.origin.x, y: -ext.origin.y))
        let uW = ext.width
        let uH = ext.height

        let cropRect = CGRect(
            x: minX * uW,
            y: minY * uH,
            width: roiW * uW,
            height: roiH * uH
        ).integral
        guard cropRect.width >= 8, cropRect.height >= 8 else {
            return FaceRetouchState()
        }

        let cropped = uprightCI
            .cropped(to: cropRect)
            .transformed(by: CGAffineTransform(translationX: -cropRect.origin.x, y: -cropRect.origin.y))
        let scaleX = 512.0 / cropRect.width
        let scaleY = 512.0 / cropRect.height
        let scaled512 = cropped.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))

        var cropBufOpt: CVPixelBuffer?
        let attrs: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]
        guard CVPixelBufferCreate(
            kCFAllocatorDefault,
            512,
            512,
            kCVPixelFormatType_32BGRA,
            attrs as CFDictionary,
            &cropBufOpt
        ) == kCVReturnSuccess, let cropBuf = cropBufOpt else {
            return FaceRetouchState()
        }

        let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        ciContext.render(scaled512, to: cropBuf, bounds: CGRect(x: 0, y: 0, width: 512, height: 512), colorSpace: srgb)

        // 4. Synchronous Apple Neural Engine BiSeNet 512x512 inference (0.000px lag!)
        guard let provider = try? MLDictionaryFeatureProvider(dictionary: ["image": MLFeatureValue(pixelBuffer: cropBuf)]),
              let output = try? mlModel.prediction(from: provider),
              let maskBuf = output.featureValue(for: "skinMask")?.imageBufferValue else {
            return FaceRetouchState()
        }

        // Convert Vision bottom-left ROI to Metal upright top-left UV [0..1]
        let roiLeft = Float(cropRect.minX / uW)
        let roiTop = Float(1.0 - (cropRect.maxY / uH))
        let roiNormW = Float(cropRect.width / uW)
        let roiNormH = Float(cropRect.height / uH)

        let rawW = Float(max(1, CVPixelBufferGetWidth(pixelBuffer)))
        let rawH = Float(max(1, CVPixelBufferGetHeight(pixelBuffer)))

        var state = FaceRetouchState()
        state.faceBounds = SIMD4<Float>(roiLeft, roiTop, roiNormW, roiNormH)
        state.metrics = SIMD4<Float>(rawW / rawH, 0.025, Float(normAngle), 1.0)
        state.faceWeight = 1.0
        state.trackingMode = 2
        state.aiMaskBuffer = maskBuf
        return state
    }
}

final class FaceRetouchTracker {
    /// Live camera no-op (0% CPU/GPU/ANE overhead during shooting!)
    func latestState() -> FaceRetouchState { FaceRetouchState() }
    func reset() {}
    func processIfNeeded(pixelBuffer: CVPixelBuffer, active: Bool, rotationAngle: Int, isFrontCamera: Bool = false) {}

    /// Synchronous Media-Editor 512x512 CoreML BiSeNet per-frame skin segmentation (used ONLY in ClipEditorView!)
    static func detectSingleFrame(pixelBuffer: CVPixelBuffer, rotationAngle: Int = 0, isFrontCamera: Bool = false) -> FaceRetouchState {
        MediaFaceParsingModel.shared.inferSkinMask(pixelBuffer: pixelBuffer, rotationAngle: rotationAngle)
    }
}

/// Zero-lag Neural Engine Person Segmentation Tracker for Real-Time 4K Apple Log 2 Optical Bokeh!
struct PersonMaskState {
    var maskBuffer: CVPixelBuffer?
    var prevMaskBuffer: CVPixelBuffer?
    var rotationAngle: Int = 90
}

final class PersonBokehTracker {
    private let visionQueue = DispatchQueue(label: "com.kino.vision.bokeh", qos: .userInitiated)
    private let stateLock = NSLock()
    private var currentState = PersonMaskState()
    private var isBusy = false
    private var frameTick: Int = 0
    private lazy var segRequest: VNGeneratePersonSegmentationRequest = {
        let req = VNGeneratePersonSegmentationRequest()
        req.qualityLevel = .fast
        req.outputPixelFormat = kCVPixelFormatType_OneComponent8
        return req
    }()

    func latestState() -> PersonMaskState {
        stateLock.lock()
        let s = currentState
        stateLock.unlock()
        return s
    }

    func reset() {
        stateLock.lock()
        currentState = PersonMaskState()
        stateLock.unlock()
    }

    func processIfNeeded(pixelBuffer: CVPixelBuffer, active: Bool, rotationAngle: Int, frameStep: Int = 2) {
        guard active else {
            stateLock.lock()
            if currentState.maskBuffer != nil || currentState.prevMaskBuffer != nil {
                currentState = PersonMaskState()
            }
            stateLock.unlock()
            return
        }

        frameTick &+= 1
        guard frameTick % max(1, frameStep) == 0 else { return }

        stateLock.lock()
        if isBusy {
            stateLock.unlock()
            return
        }
        isBusy = true
        stateLock.unlock()

        let retainedBuffer = pixelBuffer
        let normAngle = ((rotationAngle % 360) + 360) % 360
        let cgOrient: CGImagePropertyOrientation
        switch normAngle {
        case 90:  cgOrient = .right
        case 180: cgOrient = .down
        case 270: cgOrient = .left
        default:  cgOrient = .up
        }

        visionQueue.async { [weak self] in
            guard let self else { return }
            defer {
                self.stateLock.lock()
                self.isBusy = false
                self.stateLock.unlock()
            }

            let handler = VNImageRequestHandler(cvPixelBuffer: retainedBuffer, orientation: cgOrient, options: [:])
            do {
                try handler.perform([self.segRequest])
            } catch {
                return
            }

            if let maskPix = self.segRequest.results?.first?.pixelBuffer {
                self.stateLock.lock()
                let prev = self.currentState.maskBuffer ?? maskPix
                self.currentState = PersonMaskState(maskBuffer: maskPix, prevMaskBuffer: prev, rotationAngle: normAngle)
                self.stateLock.unlock()
            }
        }
    }
}
