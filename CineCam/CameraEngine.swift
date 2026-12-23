import Foundation
import AVFoundation
import CoreImage
import VideoToolbox
import Photos
import UIKit
import Combine
import CoreMotion
import AudioToolbox

/// Separate high-frequency store so Audio VU, Histogram, Waveform, Timecode, and Gyro Level never trigger full ContentView re-layouts
final class LiveTelemetryStore: ObservableObject {
    @Published var timecodeString = "00:00:00:00"
    @Published var audioLevelNormalized: Float = 0.0
    @Published var histogramBins: [Float] = Array(repeating: 0.05, count: 32)
    /// 48-column Luma Waveform (x = min, y = avg, z = max)
    @Published var waveformColumns: [SIMD3<Float>] = Array(repeating: SIMD3<Float>(0.1, 0.3, 0.5), count: 48)
    @Published var horizonRollDegrees: Double = 0.0
    @Published var liveISOText: String = "100"
    @Published var liveShutterText: String = "AUTO"
    @Published var liveWBText: String = "AUTO"
    @Published var liveTintText: String = "AUTO"
}

final class CameraEngine: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate, AVCaptureDataOutputSynchronizerDelegate {
    // MARK: - Capture Session, Telemetry & GPU Processor
    let session = AVCaptureSession()
    let processor = CinemaVideoProcessor()
    let telemetry = LiveTelemetryStore()
    private let metalRecorder = MetalFrameRecorder()
    private let faceTracker = FaceRetouchTracker()
    private let bokehTracker = PersonBokehTracker()

    /// Background CAMetalLayer renderer — called directly on videoQueue (0% main thread overhead!)
    weak var previewRenderer: MetalPreviewUIView?

    private let sessionQueue = DispatchQueue(label: "com.cinecam.session.queue", qos: .userInitiated)
    private let videoQueue = DispatchQueue(label: "com.cinecam.video.queue", qos: .userInteractive)
    private let audioQueue = DispatchQueue(label: "com.cinecam.audio.queue", qos: .userInitiated)
    private let writerQueue = DispatchQueue(label: "com.cinecam.writer.queue", qos: .userInitiated)

    private let videoOutput = AVCaptureVideoDataOutput()
    private let audioOutput = AVCaptureAudioDataOutput()
    private let depthOutput = AVCaptureDepthDataOutput()
    private var dataSynchronizer: AVCaptureDataOutputSynchronizer?
    private let depthStateLock = NSLock()
    private var isHardwareDepthActive: Bool = false
    private var latestDepthMaskBuffer: CVPixelBuffer?
    private var prevDepthMaskBuffer: CVPixelBuffer?
    private var depthMaskPool: [CVPixelBuffer] = []
    private var depthMaskPoolIdx: Int = 0
    private var depthFocalDisparity: Float = 0.0
    private var videoInput: AVCaptureDeviceInput?
    private var audioInput: AVCaptureDeviceInput?
    private var activeDevice: AVCaptureDevice?

    // Preview buffer lock & frame coalescing
    private let previewLock = NSLock()
    private var currentPreviewCIImage: CIImage?
    private var isPreviewDrawScheduled = false
    private var frameCounter: Int = 0
    private var lastAudioUITime: CFTimeInterval = 0

    // AssetWriter state (accessed only on writerQueue)
    private var assetWriter: AVAssetWriter?
    private var videoWriterInput: AVAssetWriterInput?
    private var audioWriterInput: AVAssetWriterInput?
    private var pixelBufferAdaptor: AVAssetWriterInputPixelBufferAdaptor?
    // Companion Dual-Stream REC writer (zero-copy clean 10-bit Log companion file)
    private var rawAssetWriter: AVAssetWriter?
    private var rawVideoWriterInput: AVAssetWriterInput?
    private var rawAudioWriterInput: AVAssetWriterInput?
    private var rawPixelBufferAdaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var currentRawRecordingURL: URL?
    private var writerDualStream = false
    private var isWritingActive = false
    private var isWritingPaused = false
    private var hasStartedWritingSession = false
    private var writerBurnsLUT = false
    private var pauseStartPTS: CMTime?
    private var totalPausedDuration: CMTime = .zero
    private var lastVideoPTS: CMTime = .zero
    private var currentRecordingURL: URL?
    private var pendingWriterCodec: VideoCodecOption = .hevc

    // MARK: - Permissions & Lifecycle
    @Published var isAuthorized = false
    @Published var permissionError: String?
    @Published var isSessionRunning = false
    @Published var statusBanner: String?
    @Published var lastBannerIsClipSaved: Bool = false

    // MARK: - Lenses & Focal Length (0.5x / 1x / 2x / Telephoto)
    @Published var availableBackLenses: [CameraLensOption] = []
    @Published var selectedLens: CameraLensOption?
    @Published var selectedFocalLengthMM: Int = 24
    @Published var telephotoOpticalFactor: CGFloat = 4.0
    @Published var isFrontCamera = false
    @Published var lensApertureText: String = "f/1.8"
    @Published var zoomFactor: CGFloat = 1.0
    @Published var displayZoomFactor: CGFloat = 1.0
    @Published var maxZoomFactor: CGFloat = 6.0
    private var isUsingVirtualBackCamera: Bool = false
    private var virtualWideZoomFactor: CGFloat = 1.0

    var activeLensButtonID: String {
        if isFrontCamera { return "front" }
        if selectedLens?.deviceType == .builtInUltraWideCamera { return "uw" }
        if selectedLens?.deviceType == .builtInTelephotoCamera { return "tele" }
        return (zoomFactor >= 1.8) ? "w2" : "w1"
    }

    var telephotoLabel: String {
        let v = Int(telephotoOpticalFactor.rounded())
        return "\(max(2, v))×"
    }

    var hasUltraWideLens: Bool {
        availableBackLenses.contains { $0.deviceType == .builtInUltraWideCamera }
    }

    var hasTelephotoLens: Bool {
        availableBackLenses.contains { $0.deviceType == .builtInTelephotoCamera }
    }

    var minDisplayZoom: CGFloat {
        (!isFrontCamera && hasUltraWideLens) ? 0.5 : 1.0
    }

    var maxDisplayZoom: CGFloat {
        isFrontCamera ? 3.0 : 8.0
    }

    var displayFocalLengthMM: Int {
        max(12, Int((24.0 * Double(displayZoomFactor)).rounded()))
    }

    // MARK: - Video Format, Codecs & LOG Mode
    @Published var resolution: VideoResolution = .uhd4k
    @Published var frameRate: FrameRateOption = .fps60
    @Published var codec: VideoCodecOption = .hevc
    @Published var colorProfile: ColorProfileOption = .appleLog2
    @Published var isLogModeEnabled: Bool = true
    @Published var isHardwareAppleLogActive: Bool = false
    @Published var activeLogLabel: String = "LOG 2"
    @Published var isTorchOn = false
    @Published var isStabilizationOn = true
    @Published var stabilizationMode: StabilizationModeOption = .standard
    @Published var shutterUnit: ShutterUnitOption = .speed
    @Published var antiFlicker: AntiFlickerOption = .hz50
    @Published var timecodeMode: TimecodeModeOption = .clip
    @Published var audioFormat: AudioFormatOption = .aac
    @Published var saveCopyToPhotos: Bool = true
    @Published var mirrorFrontCamera: Bool = true
    @Published var keepScreenAwake: Bool = true
    @Published var peakingColor: PeakingColorOption = .stone
    @Published var zebraLevel: ZebraLevelOption = .p90

    // MARK: - Additional Pro Cinema Settings (ALL extra toggles strictly OFF on startup!)
    @Published var lockWBOnRecord: Bool = false
    @Published var lockFocusOnRecord: Bool = false
    @Published var volumeButtonRecord: Bool = false
    @Published var ecoPreviewMode: Bool = false
    @Published var screenFlashTally: Bool = false
    @Published var audioLimiterEnabled: Bool = false
    @Published var showWaveform: Bool = false
    @Published var videoBitrate: VideoBitrateOption = .pro85
    @Published var cameraID: String = "A"
    @Published var reelNumber: Int = 1
    @Published var clipLimit: ClipLimitOption = .off
    @Published var lowStorageWarning: Bool = false
    @Published var orientationLock: OrientationLockOption = .auto
    @Published var rigFlip180: Bool = false
    @Published var lensCorrectionEnabled: Bool = false
    @Published var frameGuideOpacity: Double = 0.55
    @Published var centerMarker: CenterMarkerOption = .off
    @Published var audioSampleRate: AudioSampleRateOption = .hz48
    @Published var audioChannels: AudioChannelOption = .mono
    @Published var recordBeepEnabled: Bool = false
    @Published var isFocusPunchInEnabled: Bool = false
    @Published var isSplitViewEnabled: Bool = false
    @Published var isThermalWarning: Bool = false
    @Published var audioLowCutEnabled: Bool = false
    @Published var activeCustomSlot: Int? = nil

    private var hpfPrevIn: Float = 0.0
    private var hpfPrevOut: Float = 0.0
    private var pendingStillCapture: Bool = false
    private let stillCIContext = CIContext(options: [.useSoftwareRenderer: false])

    private var wasAutoWBBeforeRec: Bool = false
    private var wasAutoFocusBeforeRec: Bool = false
    private var volumeObservation: NSKeyValueObservation?
    private var lastVolumeTriggerTime: CFTimeInterval = 0
    private let hiddenLUTsKey = "com.darklight.hidden.luts.v1"
    private let prefsPrefix = "com.truelight.prefs.v8."

    // MARK: - Exposure (Auto / 180° Shutter Priority / Manual / EV Bias)
    @Published var exposureMode: ExposureModeOption = .auto
    @Published var exposureBias: Float = 0.0
    @Published var iso: Float = 100
    @Published var minISO: Float = 50
    @Published var maxISO: Float = 3200
    @Published var shutterDenominator: Double = 60
    @Published var minShutterDenominator: Double = 24
    @Published var maxShutterDenominator: Double = 2000
    @Published var needsNDFilterWarning = false

    // MARK: - White Balance
    @Published var isAutoWhiteBalance = true
    @Published var kelvin: Float = 5600
    @Published var tint: Float = 0

    // MARK: - Focus & Motorized Rack Focus A -> B
    @Published var isAutoFocus = true
    @Published var lensPosition: Float = 0.5
    @Published var focusPointIndicator: CGPoint?
    @Published var focusPointA: Float?
    @Published var focusPointB: Float?
    @Published var rackFocusSpeed: RackFocusSpeed = .medium
    @Published var isRackingFocus = false

    // MARK: - Looks, LUTs, Pro-Mist Bloom, 35mm Halation, Film Grain, Color Polish & Monitoring
    @Published var availableLooks: [CinemaLook] = [CinemaLook.none]
    @Published var selectedLook: CinemaLook = CinemaLook.none
    @Published var isLUTEnabled: Bool = false
    @Published var lookIntensity: Float = 1.0
    @Published var isBloomEnabled: Bool = false
    @Published var bloomIntensity: Float = 0.0
    @Published var isHalationEnabled: Bool = false
    @Published var halationIntensity: Float = 0.0
    @Published var isGrainEnabled: Bool = false
    @Published var grainIntensity: Float = 0.0
    // Physical Print Film Engine (strictly OFF on startup! Single master 0..100% Dehancer Pro 2383 slider)
    @Published var printProfile: PrintFilmProfile = .off
    @Published var printWhitePoint: PrintWhitePoint = .d55
    @Published var printAmount: Float = 0.0
    @Published var printDensity: Float = 0.62
    @Published var printContrast: Float = 0.58
    @Published var filmCompression: Float = 0.0
    @Published var isSkinSmoothEnabled: Bool = false
    @Published var skinSmoothIntensity: Float = 0.0
    @Published var isRednessFixEnabled: Bool = false
    @Published var rednessFixIntensity: Float = 0.0
    @Published var isSkinGuardEnabled: Bool = false
    @Published var skinGuardIntensity: Float = 0.0
    /// 0 = searching, 1 = fallback oval, 2 = 512x512 CoreML BiSeNet AI locked
    @Published var faceTrackingMode: Int = 0
    private var lastPublishedFaceMode: Int = -1
    @Published var studioVoiceEnabled: Bool = false
    // Cinema Optics FX (ALL strictly OFF on startup!)
    @Published var isBokehEnabled: Bool = false
    @Published var bokehIntensity: Float = 0.0
    @Published var isVirtualAnamorphicEnabled: Bool = false
    @Published var virtualAnamorphicIntensity: Float = 0.0
    @Published var anamorphicStreakTint: AnamorphicStreakTint = .gold
    @Published var anamorphicThreshold: Float = 0.35
    // Dual-Stream REC (Graded LUT + Clean 10-bit Log simultaneously, OFF by default)
    @Published var dualStreamRecordEnabled: Bool = false
    // Instant Look Match ("Укради цвет с кадра")
    @Published var pendingExtractedLook: ExtractedLookResult? = nil
    @Published var isExtractingLook: Bool = false
    // Live Color Polish over LUT (single-pass Metal, zero extra cost)
    @Published var colorShadows: Float = 0.0       // -0.5 ... +0.5
    @Published var colorHighlights: Float = 0.0    // -0.5 ... +0.5
    @Published var colorSaturation: Float = 1.0    // 0.5 ... 1.5
    @Published var colorVignette: Float = 0.0      // 0.0 ... 1.0
    /// Default TRUE so recorded video immediately looks identical to the live preview!
    @Published var recordLUTToClip: Bool = true
    /// Optional gentle optical Cinema MTF (softens digital iPhone over-sharpening halos; OFF by default!)
    @Published var cinemaMTFEnabled: Bool = false
    @Published var showFocusPeaking = false
    @Published var showZebras = false
    @Published var showFalseColor = false
    @Published var showHistogram = true
    @Published var showHorizonLevel = false
    @Published var anamorphicDesqueeze: AnamorphicDesqueeze = .off
    @Published var anamorphicStretch: Float = 0.0

    // MARK: - Pro Audio (Mic Input Selection & Gain) & External USB-C SSD Storage
    @Published var availableAudioInputs: [AudioInputChoice] = []
    @Published var selectedAudioInputID: String = "auto"
    @Published var audioGain: Float = 1.0 // 0.2 ... 2.0
    @Published var externalStorageURL: URL?
    @Published var externalStorageName: String?
    private var motionManager = CMMotionManager()
    private var parsedCustomLUTs: [String: ParsedCubeLUT] = [:]
    private let lutCacheLock = NSLock()
    private var latestRequestedLookID: String = "none"
    private var didScheduleLUTPrewarm: Bool = false
    private let lutQueue = DispatchQueue(label: "com.hairullincam.lut.queue", qos: .userInitiated)
    private let lutPrewarmQueue = DispatchQueue(label: "com.hairullincam.lut.prewarm", qos: .utility)

    // MARK: - Recording, Pause, Slate, Self-Timer, Markers & Battery/Storage
    @Published var isRecording = false
    @Published var isPaused = false
    @Published var currentTakeIsFavorite = false
    @Published var currentTakeMarkers = 0
    @Published var slateScene: Int = 1
    @Published var slateTake: Int = 1
    @Published var selfTimer: SelfTimerOption = .off
    @Published var countdownSecondsRemaining: Int = 0
    @Published var batteryPercent: Int = 100
    @Published var freeStorageGBText: String = "—"
    @Published var remainingTimeText: String = "—"
    @Published var savedClips: [RecordedClip] = []
    @Published var lastClipThumbnail: UIImage?
    @Published var lastSavedClip: RecordedClip?

    // MARK: - Timers & Metadata
    private var telemetryTimer: Timer?
    private var rackFocusTimer: Timer?
    private var countdownTimer: Timer?
    private var recordedActiveSeconds: Double = 0
    private var lastTickDate: Date?
    private var currentVideoRotationAngle: CGFloat = 90
    private var telemetryTickCount = 0
    private let favoritesKey = "com.cinecam.favorites.v2"
    private let markersKey = "com.cinecam.markers.v2"

    struct PreviewRenderSnapshot {
        let lookId: String
        let lutEnabled: Bool
        let intensity: Float
        let cube: ParsedCubeLUT?
        let isHardwareAppleLog: Bool
        let isFrontCamera: Bool
        let bloomEnabled: Bool
        let bloomIntensity: Float
        let halationEnabled: Bool
        let halationIntensity: Float
        let grainEnabled: Bool
        let grainIntensity: Float
        let skinSmoothEnabled: Bool
        let skinSmoothIntensity: Float
        let rednessFixEnabled: Bool
        let rednessFixIntensity: Float
        let skinGuardEnabled: Bool
        let skinGuardIntensity: Float
        let faceState: FaceRetouchState
        let bokehEnabled: Bool
        let bokehIntensity: Float
        let virtualAnamorphicEnabled: Bool
        let virtualAnamorphicIntensity: Float
        let anamorphicStreakTintCode: UInt32
    let anamorphicThreshold: Float
        let shadowDenoiseStrength: Float
        let printFilm: PrintFilmUniforms
        let personMaskState: PersonMaskState
        let shadows: Float
        let highlights: Float
        let saturation: Float
        let vignette: Float
        let anamorphicFactor: Float
        let anamorphicOptic: Float
        let peaking: Bool
        let peakingColorCode: UInt32
        let zebras: Bool
        let zebraThreshold: Float
        let falseColor: Bool
        let seed: Int
        let rotationAngle: Int
        let isMirrored: Bool
        let rigFlip180: Bool
        let focusPunchIn: Bool
        let splitView: Bool
    }

    // Thread-safe mirrors read on videoQueue / Metal shader
    private let configLock = NSLock()
    private var snapLook: CinemaLook = CinemaLook.none
    private var snapLUTEnabled: Bool = false
    private var snapIntensity: Float = 1.0
    private var snapBloom: Bool = false
    private var snapBloomIntensity: Float = 0.0
    private var snapHalation: Bool = false
    private var snapHalationIntensity: Float = 0.0
    private var snapGrain: Bool = false
    private var snapGrainIntensity: Float = 0.0
    private var snapSkinSmooth: Bool = false
    private var snapSkinSmoothIntensity: Float = 0.0
    private var snapRednessFix: Bool = false
    private var snapRednessFixIntensity: Float = 0.0
    private var snapSkinGuard: Bool = false
    private var snapSkinGuardIntensity: Float = 0.0
    private var snapShadowDenoise: Float = 0.0
    private var snapStudioVoice: Bool = false
    private var voiceGateEnv: Float = 0.0
    private var voiceHpfPrevIn: Float = 0.0
    private var voiceHpfPrevOut: Float = 0.0
    private var voicePrePrev: Float = 0.0
    private var snapBokeh: Bool = false
    private var snapBokehIntensity: Float = 0.0
    private var snapVirtualAnamorphic: Bool = false
    private var snapVirtualAnamorphicIntensity: Float = 0.0
    private var snapAnamorphicTint: UInt32 = 0
    private var snapAnamorphicThreshold: Float = 0.35
    private var snapPrintFilm: PrintFilmUniforms = PrintFilmUniforms()
    private var snapShadows: Float = 0.0
    private var snapHighlights: Float = 0.0
    private var snapSaturation: Float = 1.0
    private var snapVignette: Float = 0.0
    private var snapAnamorphic: Float = 1.0
    private var snapAnamorphicOptic: Float = 0.0
    private var snapAudioGain: Float = 1.0
    private var snapCustomCube: ParsedCubeLUT?
    private var snapRecordLUT: Bool = true
    private var snapCineLog: Bool = false
    private var snapHardwareAppleLog: Bool = false
    private var lensSwitchHoldUntil: CFAbsoluteTime = 0.0
    private var snapFrontCamera: Bool = false
    private var snapPeaking: Bool = false
    private var snapPeakingColor: UInt32 = 0
    private var snapZebras: Bool = false
    private var snapZebraThreshold: Float = 0.90
    private var snapFalseColor: Bool = false
    private var snapHistogram: Bool = true
    private var snapRotationAngle: Int = 90
    private var snapIsMirrored: Bool = false
    private var snapEcoPreview: Bool = false
    private var snapWaveform: Bool = false
    private var snapRigFlip180: Bool = false
    private var snapAudioLimiter: Bool = false
    private var snapAudioLowCut: Bool = false
    private var snapFocusPunchIn: Bool = false
    private var snapSplitView: Bool = false
    private var snapFPS: Int = 60
    private var previewGrainTick: Int = 0

    func previewRenderSnapshot() -> PreviewRenderSnapshot {
        configLock.lock()
        previewGrainTick &+= 1
        let snap = PreviewRenderSnapshot(
            lookId: snapLook.id,
            lutEnabled: snapLUTEnabled,
            intensity: snapIntensity,
            cube: snapCustomCube,
            isHardwareAppleLog: snapHardwareAppleLog,
            isFrontCamera: snapFrontCamera,
            bloomEnabled: snapBloom,
            bloomIntensity: snapBloomIntensity,
            halationEnabled: snapHalation,
            halationIntensity: snapHalationIntensity,
            grainEnabled: snapGrain,
            grainIntensity: snapGrainIntensity,
            skinSmoothEnabled: snapSkinSmooth,
            skinSmoothIntensity: snapSkinSmoothIntensity,
            rednessFixEnabled: snapRednessFix,
            rednessFixIntensity: snapRednessFixIntensity,
            skinGuardEnabled: snapSkinGuard,
            skinGuardIntensity: snapSkinGuardIntensity,
            faceState: faceTracker.latestState(),
            bokehEnabled: snapBokeh,
            bokehIntensity: snapBokehIntensity,
            virtualAnamorphicEnabled: snapVirtualAnamorphic,
            virtualAnamorphicIntensity: snapVirtualAnamorphicIntensity,
            anamorphicStreakTintCode: snapAnamorphicTint,
            anamorphicThreshold: snapAnamorphicThreshold,
            shadowDenoiseStrength: snapShadowDenoise,
            printFilm: snapPrintFilm,
            personMaskState: snapBokeh ? self.currentBokehMaskState() : PersonMaskState(),
            shadows: snapShadows,
            highlights: snapHighlights,
            saturation: snapSaturation,
            vignette: snapVignette,
            anamorphicFactor: snapAnamorphic,
            anamorphicOptic: snapAnamorphicOptic,
            peaking: snapPeaking,
            peakingColorCode: snapPeakingColor,
            zebras: snapZebras,
            zebraThreshold: snapZebraThreshold,
            falseColor: snapFalseColor,
            seed: previewGrainTick,
            rotationAngle: snapRotationAngle,
            isMirrored: snapIsMirrored,
            rigFlip180: snapRigFlip180,
            focusPunchIn: snapFocusPunchIn,
            splitView: snapSplitView
        )
        configLock.unlock()
        return snap
    }

    override init() {
        super.init()
        UIDevice.current.isBatteryMonitoringEnabled = true
        loadPersistedPreferences()
        loadBundledAndSavedLUTs()
        loadSavedClips()
        updateBatteryAndStorage()
    }

    private var prefsSaveWorkItem: DispatchWorkItem?

    /// Debounced UserDefaults write for smooth 120Hz slider dragging (0% main-thread I/O stutter!)
    func scheduleSavePersistedPreferences() {
        prefsSaveWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.savePersistedPreferences()
        }
        prefsSaveWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: item)
    }

    func savePersistedPreferences() {
        let d = UserDefaults.standard
        d.set(resolution.rawValue, forKey: prefsPrefix + "res")
        d.set(frameRate.rawValue, forKey: prefsPrefix + "fps")
        d.set(codec.rawValue, forKey: prefsPrefix + "codec")
        d.set(colorProfile.rawValue, forKey: prefsPrefix + "colorProfile")
        d.set(videoBitrate.rawValue, forKey: prefsPrefix + "bitrate")
        d.set(stabilizationMode.rawValue, forKey: prefsPrefix + "stab")
        d.set(shutterUnit.rawValue, forKey: prefsPrefix + "shutterUnit")
        d.set(antiFlicker.rawValue, forKey: prefsPrefix + "flicker")
        d.set(timecodeMode.rawValue, forKey: prefsPrefix + "tc")
        d.set(audioFormat.rawValue, forKey: prefsPrefix + "audioFmt")
        d.set(audioSampleRate.rawValue, forKey: prefsPrefix + "audioSR")
        d.set(audioChannels.rawValue, forKey: prefsPrefix + "audioCh")
        d.set(saveCopyToPhotos, forKey: prefsPrefix + "savePhotos")
        d.set(mirrorFrontCamera, forKey: prefsPrefix + "mirrorFront")
        d.set(keepScreenAwake, forKey: prefsPrefix + "keepAwake")
        d.set(Int(peakingColor.rawValue), forKey: prefsPrefix + "peakCol")
        d.set(zebraLevel.rawValue, forKey: prefsPrefix + "zebraLvl")
        d.set(cameraID, forKey: prefsPrefix + "camID")
        d.set(reelNumber, forKey: prefsPrefix + "reel")
        d.set(orientationLock.rawValue, forKey: prefsPrefix + "orientLock")
        d.set(frameGuideOpacity, forKey: prefsPrefix + "guideOp")
        d.set(centerMarker.rawValue, forKey: prefsPrefix + "centerMark")
        d.set(dualStreamRecordEnabled, forKey: prefsPrefix + "dualStreamRec")
        d.set(showHistogram, forKey: prefsPrefix + "showHistogram")
        d.set(cinemaMTFEnabled, forKey: prefsPrefix + "cinemaMTF")
        d.set(anamorphicThreshold, forKey: prefsPrefix + "anamorphicThresh")
        d.set(anamorphicStretch, forKey: prefsPrefix + "anamorphicOptic")
        d.set(anamorphicDesqueeze.rawValue, forKey: prefsPrefix + "anamorphicDesqueeze")
        d.set(filmCompression, forKey: prefsPrefix + "filmCompression")
    }

    private func loadPersistedPreferences() {
        let d = UserDefaults.standard
        if let v = d.string(forKey: prefsPrefix + "res"), let opt = VideoResolution(rawValue: v) { resolution = opt }
        let fpsRaw = d.integer(forKey: prefsPrefix + "fps")
        // Always start fresh at 60 fps on launch as requested (user can freely switch 24..120 fps during session)
        frameRate = .fps60
        if d.object(forKey: prefsPrefix + "showHistogram") != nil {
            showHistogram = d.bool(forKey: prefsPrefix + "showHistogram")
        } else {
            showHistogram = true
        }
        if let v = d.string(forKey: prefsPrefix + "codec"), let opt = VideoCodecOption(rawValue: v) { codec = opt }
        if let v = d.string(forKey: prefsPrefix + "colorProfile"), let opt = ColorProfileOption(rawValue: v) {
            colorProfile = opt
            isLogModeEnabled = opt.isAnyLog
            activeLogLabel = opt.shortBadge
        }
        let brRaw = d.integer(forKey: prefsPrefix + "bitrate")
        if brRaw > 0, let opt = VideoBitrateOption(rawValue: brRaw) { videoBitrate = opt }
        if let v = d.string(forKey: prefsPrefix + "stab"), let opt = StabilizationModeOption(rawValue: v) {
            stabilizationMode = opt
            isStabilizationOn = (opt != .off)
        }
        if let v = d.string(forKey: prefsPrefix + "shutterUnit"), let opt = ShutterUnitOption(rawValue: v) { shutterUnit = opt }
        let flRaw = d.integer(forKey: prefsPrefix + "flicker")
        if flRaw > 0, let opt = AntiFlickerOption(rawValue: flRaw) { antiFlicker = opt }
        if let v = d.string(forKey: prefsPrefix + "tc"), let opt = TimecodeModeOption(rawValue: v) { timecodeMode = opt }
        if let v = d.string(forKey: prefsPrefix + "audioFmt"), let opt = AudioFormatOption(rawValue: v) { audioFormat = opt }
        let srRaw = d.integer(forKey: prefsPrefix + "audioSR")
        if srRaw > 0, let opt = AudioSampleRateOption(rawValue: srRaw) { audioSampleRate = opt }
        let chRaw = d.integer(forKey: prefsPrefix + "audioCh")
        if chRaw > 0, let opt = AudioChannelOption(rawValue: chRaw) { audioChannels = opt }
        if d.object(forKey: prefsPrefix + "savePhotos") != nil { saveCopyToPhotos = d.bool(forKey: prefsPrefix + "savePhotos") }
        if d.object(forKey: prefsPrefix + "mirrorFront") != nil { mirrorFrontCamera = d.bool(forKey: prefsPrefix + "mirrorFront") }
        if d.object(forKey: prefsPrefix + "cinemaMTF") != nil { cinemaMTFEnabled = d.bool(forKey: prefsPrefix + "cinemaMTF") }
        if d.object(forKey: prefsPrefix + "anamorphicThresh") != nil {
            anamorphicThreshold = min(max(d.float(forKey: prefsPrefix + "anamorphicThresh"), 0.0), 1.0)
        }
        if d.object(forKey: prefsPrefix + "anamorphicOptic") != nil {
            anamorphicStretch = min(max(d.float(forKey: prefsPrefix + "anamorphicOptic"), 0.0), 1.0)
        }
        let dqRaw = d.double(forKey: prefsPrefix + "anamorphicDesqueeze")
        if dqRaw > 0, let dq = AnamorphicDesqueeze(rawValue: dqRaw) {
            anamorphicDesqueeze = dq
        }
        if d.object(forKey: prefsPrefix + "filmCompression") != nil {
            filmCompression = min(max(d.float(forKey: prefsPrefix + "filmCompression"), 0.0), 1.0)
        }
        if d.object(forKey: prefsPrefix + "keepAwake") != nil { keepScreenAwake = d.bool(forKey: prefsPrefix + "keepAwake") }
        if d.object(forKey: prefsPrefix + "peakCol") != nil, let opt = PeakingColorOption(rawValue: UInt32(d.integer(forKey: prefsPrefix + "peakCol"))) { peakingColor = opt }
        let zbRaw = d.integer(forKey: prefsPrefix + "zebraLvl")
        if zbRaw > 0, let opt = ZebraLevelOption(rawValue: zbRaw) { zebraLevel = opt }
        if let v = d.string(forKey: prefsPrefix + "camID"), !v.isEmpty { cameraID = v }
        let rRaw = d.integer(forKey: prefsPrefix + "reel")
        if rRaw > 0 { reelNumber = rRaw }
        if let v = d.string(forKey: prefsPrefix + "orientLock"), let opt = OrientationLockOption(rawValue: v) { orientationLock = opt }
        let goRaw = d.double(forKey: prefsPrefix + "guideOp")
        if goRaw >= 0.2 { frameGuideOpacity = goRaw }
        if let v = d.string(forKey: prefsPrefix + "centerMark"), let opt = CenterMarkerOption(rawValue: v) { centerMarker = opt }
        if d.object(forKey: prefsPrefix + "dualStreamRec") != nil { dualStreamRecordEnabled = d.bool(forKey: prefsPrefix + "dualStreamRec") }
    }

    deinit {
        telemetryTimer?.invalidate()
        rackFocusTimer?.invalidate()
        countdownTimer?.invalidate()
        volumeObservation?.invalidate()
    }

    // MARK: - Preview Frame Access & Screen-Resolution GPU Pipeline

    func latestPreviewImage() -> CIImage? {
        previewLock.lock()
        let img = currentPreviewCIImage
        previewLock.unlock()
        return img
    }

    /// Runs on MTKView draw() AFTER downscaling to screen resolution (~9x faster than 4K!)
    func renderPreviewPipeline(on screenSizedImage: CIImage) -> CIImage {
        configLock.lock()
        let look = snapLook
        let lutOn = snapLUTEnabled
        let intensity = snapIntensity
        let bloom = snapBloom
        let bloomAmt = snapBloomIntensity
        let grain = snapGrain
        let grainAmt = snapGrainIntensity
        let cube = snapCustomCube
        let cineLog = snapCineLog
        let peaking = snapPeaking
        let zebras = snapZebras
        previewGrainTick &+= 1
        let seed = previewGrainTick
        configLock.unlock()

        let activeLUT = lutOn && look.id != "none" && cube != nil
        if !cineLog && !activeLUT && !bloom && !grain && !peaking && !zebras {
            return screenSizedImage
        }

        var working = cineLog ? processor.applyCineLogCurve(to: screenSizedImage) : screenSizedImage
        if activeLUT || bloom || grain {
            working = processor.applyLook(
                to: working,
                look: activeLUT ? look : .none,
                intensity: intensity,
                customCube: cube,
                bloomEnabled: bloom,
                bloomIntensity: bloomAmt,
                grainEnabled: grain,
                grainIntensity: grainAmt,
                grainSeed: seed
            )
        }
        if !peaking && !zebras {
            return working
        }
        return processor.applyMonitoringOverlays(to: working, focusPeaking: peaking, zebras: zebras)
    }

    private func syncProcessorSnapshot() {
        configLock.lock()
        snapLook = selectedLook
        snapLUTEnabled = isLUTEnabled
        snapIntensity = lookIntensity
        snapBloom = isBloomEnabled
        snapBloomIntensity = bloomIntensity
        snapHalation = isHalationEnabled
        snapHalationIntensity = halationIntensity
        snapGrain = isGrainEnabled
        snapGrainIntensity = grainIntensity
        snapSkinSmooth = false
        snapSkinSmoothIntensity = 0.0
        snapRednessFix = false
        snapRednessFixIntensity = 0.0
        snapSkinGuard = false
        snapSkinGuardIntensity = 0.0
        snapStudioVoice = studioVoiceEnabled
        // Automatic Smart Night Shadow Chroma Denoise: active ONLY in Log mode when ISO >= 400 (0% luma blur, cleans CbCr only!)
        let curISO = max(iso, Float(activeDevice?.iso ?? 0))
        snapShadowDenoise = (isLogModeEnabled && curISO >= 400.0) ? min(1.0, (curISO - 350.0) / 1650.0) : 0.0
        snapBokeh = false
        snapBokehIntensity = 0.0
        snapVirtualAnamorphic = isVirtualAnamorphicEnabled
        snapVirtualAnamorphicIntensity = virtualAnamorphicIntensity
        snapAnamorphicTint = anamorphicStreakTint.rawValue
        snapAnamorphicThreshold = anamorphicThreshold
        snapPrintFilm = PrintFilmUniforms(
            profile: printAmount > 0.005 ? PrintFilmProfile.cinema2383.rawValue : PrintFilmProfile.off.rawValue,
            whitePoint: printWhitePoint.rawValue,
            amount: printAmount,
            density: printDensity,
            contrast: printContrast,
            cinemaMTF: cinemaMTFEnabled ? 1.0 : 0.0,
            filmCompression: filmCompression
        )
        snapShadows = colorShadows
        snapHighlights = colorHighlights
        snapSaturation = colorSaturation
        snapVignette = colorVignette
        snapAnamorphic = Float(anamorphicDesqueeze.rawValue)
        snapAnamorphicOptic = min(max(anamorphicStretch, 0.0), 1.0)
        snapAudioGain = audioGain
        if selectedLook.id == "none" {
            snapCustomCube = nil
        } else {
            lutCacheLock.lock()
            let cachedCube = parsedCustomLUTs[selectedLook.id]
            lutCacheLock.unlock()
            if let cachedCube {
                snapCustomCube = cachedCube
            }
        }
        // If the newly selected LUT is still loading, keep the previous snapCustomCube so preview NEVER flashes gray Log 2!
        snapRecordLUT = recordLUTToClip
        snapCineLog = isLogModeEnabled && !isHardwareAppleLogActive
        snapHardwareAppleLog = isHardwareAppleLogActive
        snapFrontCamera = isFrontCamera
        snapPeaking = showFocusPeaking
        snapPeakingColor = peakingColor.rawValue
        snapZebras = showZebras
        snapZebraThreshold = zebraLevel.threshold
        snapFalseColor = showFalseColor
        snapHistogram = showHistogram
        snapEcoPreview = ecoPreviewMode
        snapWaveform = showWaveform
        snapRigFlip180 = rigFlip180
        snapAudioLimiter = audioLimiterEnabled
        snapAudioLowCut = audioLowCutEnabled
        snapFocusPunchIn = isFocusPunchInEnabled
        snapSplitView = isSplitViewEnabled
        snapFPS = frameRate.rawValue
        configLock.unlock()
    }

    func setFocusPunchIn(_ enabled: Bool) {
        isFocusPunchInEnabled = enabled
        syncProcessorSnapshot()
    }

    func setSplitView(_ enabled: Bool) {
        isSplitViewEnabled = enabled
        syncProcessorSnapshot()
    }

    func setAudioSampleRate(_ rate: AudioSampleRateOption) {
        audioSampleRate = rate
        savePersistedPreferences()
        do {
            try AVAudioSession.sharedInstance().setPreferredSampleRate(Double(rate.rawValue))
        } catch {}
    }

    func setEcoPreviewMode(_ enabled: Bool) {
        ecoPreviewMode = enabled
        syncProcessorSnapshot()
    }

    func setShowWaveform(_ enabled: Bool) {
        showWaveform = enabled
        syncProcessorSnapshot()
    }

    func setRigFlip180(_ enabled: Bool) {
        rigFlip180 = enabled
        syncProcessorSnapshot()
    }

    func setAudioLimiterEnabled(_ enabled: Bool) {
        audioLimiterEnabled = enabled
        syncProcessorSnapshot()
    }

    func setAudioLowCutEnabled(_ enabled: Bool) {
        audioLowCutEnabled = enabled
        syncProcessorSnapshot()
    }

    /// Captures a live high-res graded still frame (with LUT, Bloom, Halation, Skin, Redness) even while recording 4K video!
    func captureStillFrame() {
        configLock.lock()
        pendingStillCapture = true
        configLock.unlock()
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    // MARK: - Custom Camera Profiles C1 / C2 / C3

    func hasCustomPreset(slot: Int) -> Bool {
        UserDefaults.standard.data(forKey: "com.truelight.custom.preset.\(slot)") != nil
    }

    func saveCustomPreset(slot: Int) {
        let preset = CameraCustomPreset(
            resolutionRaw: resolution.rawValue,
            fpsRaw: frameRate.rawValue,
            codecRaw: codec.rawValue,
            bitrateRaw: videoBitrate.rawValue,
            exposureModeRaw: exposureMode.rawValue,
            stabilizationRaw: stabilizationMode.rawValue,
            lookID: selectedLook.id,
            lutEnabled: isLUTEnabled,
            lutIntensity: lookIntensity,
            bloomEnabled: isBloomEnabled,
            bloomIntensity: bloomIntensity,
            halationEnabled: isHalationEnabled,
            halationIntensity: halationIntensity,
            grainEnabled: isGrainEnabled,
            grainIntensity: grainIntensity,
            skinEnabled: isSkinSmoothEnabled,
            skinIntensity: skinSmoothIntensity,
            rednessEnabled: isRednessFixEnabled,
            rednessIntensity: rednessFixIntensity,
            bokehEnabled: isBokehEnabled,
            bokehIntensity: bokehIntensity,
            virtualAnamorphicEnabled: isVirtualAnamorphicEnabled,
            virtualAnamorphicIntensity: virtualAnamorphicIntensity,
            anamorphicStreakTintRaw: anamorphicStreakTint.rawValue,
            anamorphicThreshold: anamorphicThreshold,
            anamorphicStretch: anamorphicStretch,
            printProfileRaw: printProfile.rawValue,
            printWhitePointRaw: printWhitePoint.rawValue,
            printAmount: printAmount,
            printDensity: printDensity,
            printContrast: printContrast,
            filmCompression: filmCompression
        )
        if let data = try? JSONEncoder().encode(preset) {
            UserDefaults.standard.set(data, forKey: "com.truelight.custom.preset.\(slot)")
            activeCustomSlot = slot
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            showBanner("C\(slot) · \(L10n.shared.t("msg_preset_saved"))")
        }
    }

    func loadCustomPreset(slot: Int) {
        guard let data = UserDefaults.standard.data(forKey: "com.truelight.custom.preset.\(slot)"),
              let p = try? JSONDecoder().decode(CameraCustomPreset.self, from: data) else {
            showBanner("C\(slot) · \(L10n.shared.t("msg_preset_empty"))")
            return
        }
        if !isRecording {
            if let r = VideoResolution(rawValue: p.resolutionRaw) { setResolution(r) }
            if let f = FrameRateOption(rawValue: p.fpsRaw) { setFrameRate(f) }
            if let c = VideoCodecOption(rawValue: p.codecRaw) { setCodec(c) }
        }
        if let br = VideoBitrateOption(rawValue: p.bitrateRaw) { videoBitrate = br }
        if let em = ExposureModeOption(rawValue: p.exposureModeRaw) { setExposureMode(em) }
        if let st = StabilizationModeOption(rawValue: p.stabilizationRaw) { setStabilizationMode(st) }
        if let look = availableLooks.first(where: { $0.id == p.lookID }) {
            selectLook(look)
        }
        setLUTEnabled(p.lutEnabled)
        setLookIntensity(p.lutIntensity)
        isBloomEnabled = p.bloomEnabled; bloomIntensity = p.bloomIntensity
        isHalationEnabled = p.halationEnabled; halationIntensity = p.halationIntensity
        isGrainEnabled = p.grainEnabled; grainIntensity = p.grainIntensity
        isSkinSmoothEnabled = p.skinEnabled; skinSmoothIntensity = p.skinIntensity
        isRednessFixEnabled = p.rednessEnabled; rednessFixIntensity = p.rednessIntensity
        isSkinGuardEnabled = false; skinGuardIntensity = 0.0
        isBokehEnabled = false; bokehIntensity = 0.0
        isVirtualAnamorphicEnabled = p.virtualAnamorphicEnabled ?? false; virtualAnamorphicIntensity = p.virtualAnamorphicIntensity ?? 0.0
        if let tRaw = p.anamorphicStreakTintRaw, let t = AnamorphicStreakTint(rawValue: tRaw) { anamorphicStreakTint = t }
        if let th = p.anamorphicThreshold { anamorphicThreshold = min(max(th, 0.0), 1.0) }
        if let st = p.anamorphicStretch {
            // Migrate any legacy v14.0 1.00..1.55 values safely to 0.0..1.0 optical strength
            anamorphicStretch = st > 1.0 ? 0.0 : min(max(st, 0.0), 1.0)
        }
        if let fc = p.filmCompression { filmCompression = min(max(fc, 0.0), 1.0) }
        if let pa = p.printAmount {
            let wasOff = (p.printProfileRaw == PrintFilmProfile.off.rawValue)
            printAmount = wasOff ? 0.0 : min(max(pa, 0.0), 1.0)
            printProfile = printAmount > 0.005 ? .cinema2383 : .off
        }
        if !isBokehEnabled { bokehTracker.reset() }
        activeCustomSlot = slot
        syncProcessorSnapshot()
        savePersistedPreferences()
        UISelectionFeedbackGenerator().selectionChanged()
        showBanner("C\(slot) · \(L10n.shared.t("msg_preset_loaded"))")
    }

    func setLensCorrectionEnabled(_ enabled: Bool) {
        lensCorrectionEnabled = enabled
        sessionQueue.async { [weak self] in
            guard let self, let device = self.activeDevice else { return }
            if device.isGeometricDistortionCorrectionSupported {
                do {
                    try device.lockForConfiguration()
                    device.isGeometricDistortionCorrectionEnabled = enabled
                    device.unlockForConfiguration()
                } catch {}
            }
        }
    }

    private func setupVolumeButtonObserver() {
        volumeObservation?.invalidate()
        let audioSession = AVAudioSession.sharedInstance()
        volumeObservation = audioSession.observe(\.outputVolume, options: [.new, .old]) { [weak self] _, change in
            guard let self,
                  let oldV = change.oldValue,
                  let newV = change.newValue,
                  abs(newV - oldV) > 0.001 else { return }
            DispatchQueue.main.async {
                guard self.volumeButtonRecord else { return }
                let now = CACurrentMediaTime()
                guard now - self.lastVolumeTriggerTime > 0.45 else { return }
                self.lastVolumeTriggerTime = now
                self.toggleRecording()
            }
        }
    }

    // MARK: - Instant Zero-Stutter Background / Foreground Lifecycle

    func handleEnterBackground() {
        if isRecording {
            stopRecording()
        }
        UIApplication.shared.isIdleTimerDisabled = false
        telemetryTimer?.invalidate()
        telemetryTimer = nil
        motionManager.stopDeviceMotionUpdates()
        bokehTracker.reset()
        previewRenderer?.flushCache()
    }

    func handleEnterForeground() {
        guard isAuthorized else { return }
        UIApplication.shared.isIdleTimerDisabled = keepScreenAwake
        startHorizonMotionUpdates()
        startTelemetryTimer()
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if !self.session.isRunning {
                self.session.startRunning()
                DispatchQueue.main.async {
                    self.isSessionRunning = self.session.isRunning
                }
            }
        }
    }

    // MARK: - Lifecycle & Permissions

    func start() {
        // Ensure FX are strictly OFF by default on cold start unless user explicitly enables them
        UIApplication.shared.isIdleTimerDisabled = keepScreenAwake
        syncProcessorSnapshot()
        refreshAudioInputs()
        setupVolumeButtonObserver()
        startHorizonMotionUpdates()
        checkPermissionsAndConfigure()
    }

    func stop() {
        UIApplication.shared.isIdleTimerDisabled = false
        telemetryTimer?.invalidate()
        telemetryTimer = nil
        rackFocusTimer?.invalidate()
        rackFocusTimer = nil
        countdownTimer?.invalidate()
        countdownTimer = nil
        countdownSecondsRemaining = 0
        motionManager.stopDeviceMotionUpdates()
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if self.session.isRunning {
                self.session.stopRunning()
                DispatchQueue.main.async {
                    self.isSessionRunning = false
                }
            }
        }
    }

    private func checkPermissionsAndConfigure() {
        let videoStatus = AVCaptureDevice.authorizationStatus(for: .video)
        let audioStatus = AVCaptureDevice.authorizationStatus(for: .audio)

        Task {
            let videoGranted: Bool
            if videoStatus == .notDetermined {
                videoGranted = await AVCaptureDevice.requestAccess(for: .video)
            } else {
                videoGranted = (videoStatus == .authorized)
            }

            let audioGranted: Bool
            if audioStatus == .notDetermined {
                audioGranted = await AVCaptureDevice.requestAccess(for: .audio)
            } else {
                audioGranted = (audioStatus == .authorized)
            }

            _ = await PHPhotoLibrary.requestAuthorization(for: .addOnly)

            await MainActor.run {
                if videoGranted {
                    self.isAuthorized = true
                    self.permissionError = audioGranted ? nil : L10n.shared.t("perm_mic_off")
                    self.configureSession(includeAudio: audioGranted)
                } else {
                    self.isAuthorized = false
                    self.permissionError = L10n.shared.t("perm_cam_denied")
                }
            }
        }
    }

    private func configureSession(includeAudio: Bool) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.discoverBackLenses()

            self.session.beginConfiguration()
            self.session.sessionPreset = .inputPriority
            // CRITICAL: Prevent AVCaptureSession from silently overriding activeColorSpace back to Rec.709 / P3!
            self.session.automaticallyConfiguresCaptureDeviceForWideColor = false

            // IMPORTANT: Use discrete physical Wide camera as default so hardware 10-bit Apple Log 2 is ALWAYS available!
            // (iOS does not expose Apple Log 2 on virtual Triple/DualWide devices.)
            let initialLens = self.availableBackLenses.first(where: { $0.deviceType == .builtInWideAngleCamera })
                ?? self.availableBackLenses.first

            if let lens = initialLens,
               let device = AVCaptureDevice.default(lens.deviceType, for: .video, position: lens.position) {
                self.attachVideoDevice(device, lensOption: lens)
            } else if let fallback = AVCaptureDevice.default(for: .video) {
                let option = CameraLensOption(id: "default", label: "1x", deviceType: fallback.deviceType, position: fallback.position)
                self.attachVideoDevice(fallback, lensOption: option)
            }

            if includeAudio, let audioDevice = AVCaptureDevice.default(for: .audio) {
                if let audioIn = try? AVCaptureDeviceInput(device: audioDevice),
                   self.session.canAddInput(audioIn) {
                    self.session.addInput(audioIn)
                    self.audioInput = audioIn
                }
            }

            // Setting videoSettings = nil lets AVFoundation deliver native 10-bit x420 for Apple Log 2
            // without throwing NSInvalidArgumentException on unsupported explicit pixel formats!
            self.videoOutput.videoSettings = nil
            self.videoOutput.alwaysDiscardsLateVideoFrames = true
            self.videoOutput.setSampleBufferDelegate(self, queue: self.videoQueue)
            if self.session.canAddOutput(self.videoOutput) {
                self.session.addOutput(self.videoOutput)
            }

            self.audioOutput.setSampleBufferDelegate(self, queue: self.audioQueue)
            if self.session.canAddOutput(self.audioOutput) {
                self.session.addOutput(self.audioOutput)
            }

            self.session.commitConfiguration()

            self.applyCurrentFormatAndFPS()
            self.applyVideoConnectionSettings()
            self.reapplyManualControls()
            self.session.startRunning()

            DispatchQueue.main.async {
                self.isSessionRunning = self.session.isRunning
                self.startTelemetryTimer()
            }
        }
    }

    private func discoverBackLenses() {
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInUltraWideCamera, .builtInWideAngleCamera, .builtInTelephotoCamera],
            mediaType: .video,
            position: .back
        )

        var options: [CameraLensOption] = []
        for device in discovery.devices {
            switch device.deviceType {
            case .builtInUltraWideCamera:
                options.append(CameraLensOption(id: "ultrawide", label: "0.5x", deviceType: .builtInUltraWideCamera, position: .back))
            case .builtInWideAngleCamera:
                options.append(CameraLensOption(id: "wide", label: "1x", deviceType: .builtInWideAngleCamera, position: .back))
            case .builtInTelephotoCamera:
                options.append(CameraLensOption(id: "tele", label: "3x", deviceType: .builtInTelephotoCamera, position: .back))
            default:
                break
            }
        }

        // Detect exact optical telephoto multiplier on this iPhone (e.g. 4x on 17 Pro Max, 5x on 15/16 Pro Max, 3x on 14 Pro)
        var detectedTele: CGFloat = 4.0
        if let triple = AVCaptureDevice.default(.builtInTripleCamera, for: .video, position: .back) {
            let factors = triple.virtualDeviceSwitchOverVideoZoomFactors.map { CGFloat($0.doubleValue) }
            if factors.count >= 2, factors[0] > 0 {
                detectedTele = max(2.0, (factors[1] / factors[0]).rounded())
            }
        }

        let order = ["ultrawide", "wide", "tele"]
        options.sort { (order.firstIndex(of: $0.id) ?? 99) < (order.firstIndex(of: $1.id) ?? 99) }

        DispatchQueue.main.async {
            self.telephotoOpticalFactor = detectedTele
            self.availableBackLenses = options
        }
    }

    private func attachVideoDevice(_ device: AVCaptureDevice, lensOption: CameraLensOption) {
        if let existing = videoInput {
            session.removeInput(existing)
        }
        guard let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else {
            return
        }
        session.addInput(input)
        videoInput = input
        activeDevice = device

        let minISOVal = device.activeFormat.minISO
        let maxISOVal = device.activeFormat.maxISO
        let maxZoom = min(device.activeFormat.videoMaxZoomFactor, 15.0)
        let aperture = device.lensAperture
        let apertureStr = aperture > 0 ? String(format: "f/%.1f", aperture) : "f/1.8"
        let isVirtual = (device.deviceType == .builtInTripleCamera || device.deviceType == .builtInDualWideCamera)
        let wideSwitchFactor: CGFloat = isVirtual ? CGFloat(device.virtualDeviceSwitchOverVideoZoomFactors.first?.doubleValue ?? 2.0) : 1.0
        self.isUsingVirtualBackCamera = isVirtual
        self.virtualWideZoomFactor = wideSwitchFactor

        if isVirtual {
            do {
                try device.lockForConfiguration()
                device.videoZoomFactor = min(wideSwitchFactor, device.activeFormat.videoMaxZoomFactor)
                device.unlockForConfiguration()
            } catch {}
        }

        configLock.lock()
        snapFrontCamera = (device.position == .front)
        if device.position == .front {
            snapHardwareAppleLog = false
        }
        configLock.unlock()

        DispatchQueue.main.async {
            self.selectedLens = lensOption
            self.isFrontCamera = (device.position == .front)
            self.lensApertureText = apertureStr
            self.minISO = minISOVal
            self.maxISO = maxISOVal
            self.zoomFactor = isVirtual ? wideSwitchFactor : 1.0
            if device.position == .front {
                self.displayZoomFactor = 1.0
            } else if isVirtual {
                self.displayZoomFactor = 1.0
            } else if device.deviceType == .builtInUltraWideCamera {
                self.displayZoomFactor = 0.5
            } else if device.deviceType == .builtInTelephotoCamera {
                self.displayZoomFactor = self.telephotoOpticalFactor
            } else {
                self.displayZoomFactor = 1.0
            }
            self.maxZoomFactor = maxZoom
            self.exposureBias = 0.0
            self.isTorchOn = false
        }
    }

    func setOrientationLock(_ lock: OrientationLockOption) {
        orientationLock = lock
        let angle: CGFloat
        switch lock {
        case .portrait:  angle = 90
        case .landscape: angle = 0
        case .auto:
            let curOrient = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.interfaceOrientation ?? .portrait
            switch curOrient {
            case .landscapeLeft: angle = 180
            case .landscapeRight: angle = 0
            case .portraitUpsideDown: angle = 270
            default: angle = 90
            }
        }
        currentVideoRotationAngle = angle
        configLock.lock()
        snapRotationAngle = Int(angle)
        configLock.unlock()
        faceTracker.reset()
        savePersistedPreferences()
    }

    func updateInterfaceOrientation(_ orientation: UIInterfaceOrientation) {
        let angle: CGFloat
        if orientationLock == .portrait {
            angle = 90
        } else if orientationLock == .landscape {
            angle = (orientation == .landscapeLeft) ? 180 : 0
        } else {
            switch orientation {
            case .portrait: angle = 90
            case .portraitUpsideDown: angle = 270
            case .landscapeLeft: angle = 180
            case .landscapeRight: angle = 0
            default: return
            }
        }
        guard angle != currentVideoRotationAngle else { return }
        currentVideoRotationAngle = angle
        configLock.lock()
        snapRotationAngle = Int(angle)
        configLock.unlock()
        faceTracker.reset()
    }

    private func applyVideoConnectionSettings() {
        let isFront = (activeDevice?.position == .front)
        configLock.lock()
        snapIsMirrored = isFront && mirrorFrontCamera
        snapRotationAngle = Int(currentVideoRotationAngle)
        configLock.unlock()

        guard let connection = videoOutput.connection(with: .video) else { return }
        if connection.isVideoRotationAngleSupported(0) {
            connection.videoRotationAngle = 0
        }
        if connection.isVideoMirroringSupported {
            connection.isVideoMirrored = false
        }
        if connection.isVideoStabilizationSupported {
            connection.preferredVideoStabilizationMode = stabilizationMode.avMode
        }
    }

    // MARK: - HairullinCam Bundled & Custom .cube LUTs (Lazy-Parsed for Zero Startup Lag)

    func setLUTEnabled(_ enabled: Bool) {
        if enabled && selectedLook.id == "none", let firstPreset = availableLooks.first(where: { $0.id != "none" }) {
            selectLook(firstPreset)
            return
        }
        isLUTEnabled = enabled
        syncProcessorSnapshot()
    }

    func selectLook(_ look: CinemaLook) {
        selectedLook = look
        lutCacheLock.lock()
        latestRequestedLookID = look.id
        let isAlreadyCached = (parsedCustomLUTs[look.id] != nil)
        lutCacheLock.unlock()
        if look.id == "none" {
            isLUTEnabled = false
            syncProcessorSnapshot()
            return
        }
        isLUTEnabled = true

        // If already parsed & cached (all 21 bundled LUTs are pre-warmed!), activate in 0 ms!
        if isAlreadyCached {
            syncProcessorSnapshot()
            return
        }

        // Lazy-parse on background thread without clearing previous snapCustomCube (zero gray Log flash, zero main.sync!)
        let targetID = look.id
        if let url = look.cubeURL {
            lutQueue.async { [weak self] in
                guard let self else { return }
                self.lutCacheLock.lock()
                let stillLatest = (self.latestRequestedLookID == targetID)
                self.lutCacheLock.unlock()
                guard stillLatest, let parsed = CubeLUTParser.parse(url: url) else { return }
                self.lutCacheLock.lock()
                self.parsedCustomLUTs[targetID] = parsed
                self.lutCacheLock.unlock()
                DispatchQueue.main.async {
                    if self.selectedLook.id == targetID {
                        self.syncProcessorSnapshot()
                    }
                }
            }
        }
    }

    private func prewarmAllBundledLUTs(_ looks: [CinemaLook]) {
        guard !didScheduleLUTPrewarm else { return }
        didScheduleLUTPrewarm = true
        let candidates = looks.filter { $0.id != "none" && $0.cubeURL != nil }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self else { return }
            self.lutPrewarmQueue.async { [weak self] in
                guard let self else { return }
                for look in candidates {
                    guard let url = look.cubeURL else { continue }
                    self.lutCacheLock.lock()
                    let alreadyCached = (self.parsedCustomLUTs[look.id] != nil)
                    self.lutCacheLock.unlock()
                    if alreadyCached { continue }
                    if let parsed = CubeLUTParser.parse(url: url) {
                        self.lutCacheLock.lock()
                        if self.parsedCustomLUTs[look.id] == nil {
                            self.parsedCustomLUTs[look.id] = parsed
                        }
                        self.lutCacheLock.unlock()
                        DispatchQueue.main.async {
                            if self.selectedLook.id == look.id {
                                self.syncProcessorSnapshot()
                            }
                        }
                    }
                }
            }
        }
    }

    func setLookIntensity(_ value: Float) {
        lookIntensity = value
        if value > 0.01 && !isLUTEnabled && selectedLook.id != "none" {
            isLUTEnabled = true
        }
        syncProcessorSnapshot()
    }

    func toggleBloom() {
        isBloomEnabled.toggle()
        syncProcessorSnapshot()
        showBanner(isBloomEnabled ? "Bloom \(L10n.shared.t("on")) (\(Int(bloomIntensity * 100))%)" : "Bloom \(L10n.shared.t("off"))")
    }

    func setBloomEnabled(_ enabled: Bool) {
        isBloomEnabled = enabled
        if enabled && bloomIntensity < 0.05 { bloomIntensity = 0.40 }
        if !enabled { bloomIntensity = 0.0 }
        syncProcessorSnapshot()
    }

    func setBloomIntensity(_ value: Float) {
        bloomIntensity = min(max(value, 0.0), 1.0)
        isBloomEnabled = bloomIntensity > 0.005
        syncProcessorSnapshot()
    }

    func toggleGrain() {
        setGrainEnabled(!isGrainEnabled)
        showBanner(isGrainEnabled ? "Film Grain \(L10n.shared.t("on")) (\(Int(grainIntensity * 100))%)" : "Film Grain \(L10n.shared.t("off"))")
    }

    func setGrainEnabled(_ enabled: Bool) {
        isGrainEnabled = enabled
        if enabled && grainIntensity < 0.05 { grainIntensity = 0.35 }
        if !enabled { grainIntensity = 0.0 }
        syncProcessorSnapshot()
    }

    func setGrainIntensity(_ value: Float) {
        grainIntensity = min(max(value, 0.0), 1.0)
        isGrainEnabled = grainIntensity > 0.005
        syncProcessorSnapshot()
    }

    func setHalationEnabled(_ enabled: Bool) {
        isHalationEnabled = enabled
        if enabled && halationIntensity < 0.05 { halationIntensity = 0.40 }
        if !enabled { halationIntensity = 0.0 }
        syncProcessorSnapshot()
    }

    func setHalationIntensity(_ value: Float) {
        halationIntensity = min(max(value, 0.0), 1.0)
        isHalationEnabled = halationIntensity > 0.005
        syncProcessorSnapshot()
    }

    func setSkinSmoothEnabled(_ enabled: Bool) {
        isSkinSmoothEnabled = enabled
        if enabled && skinSmoothIntensity < 0.05 { skinSmoothIntensity = 0.45 }
        if !enabled { skinSmoothIntensity = 0.0 }
        syncProcessorSnapshot()
    }

    func setSkinSmoothIntensity(_ value: Float) {
        skinSmoothIntensity = min(max(value, 0.0), 1.0)
        isSkinSmoothEnabled = skinSmoothIntensity > 0.005
        syncProcessorSnapshot()
    }

    func setRednessFixEnabled(_ enabled: Bool) {
        isRednessFixEnabled = enabled
        if enabled && rednessFixIntensity < 0.05 { rednessFixIntensity = 0.50 }
        if !enabled { rednessFixIntensity = 0.0 }
        syncProcessorSnapshot()
    }

    func setRednessFixIntensity(_ value: Float) {
        rednessFixIntensity = min(max(value, 0.0), 1.0)
        isRednessFixEnabled = rednessFixIntensity > 0.005
        syncProcessorSnapshot()
    }

    func setSkinGuardEnabled(_ enabled: Bool) {
        isSkinGuardEnabled = enabled
        if enabled && skinGuardIntensity < 0.05 { skinGuardIntensity = 0.65 }
        if !enabled { skinGuardIntensity = 0.0 }
        syncProcessorSnapshot()
    }

    func setSkinGuardIntensity(_ value: Float) {
        skinGuardIntensity = min(max(value, 0.0), 1.0)
        isSkinGuardEnabled = skinGuardIntensity > 0.005
        syncProcessorSnapshot()
    }

    func setStudioVoiceEnabled(_ enabled: Bool) {
        studioVoiceEnabled = enabled
        syncProcessorSnapshot()
    }

    func setBokehEnabled(_ enabled: Bool) {
        // Cinema Bokeh removed in v12.0 for 100% native 60fps 10-bit Apple Log 2 stability
        isBokehEnabled = false
        bokehIntensity = 0.0
        bokehTracker.reset()
        syncProcessorSnapshot()
    }

    func setBokehIntensity(_ value: Float) {
        isBokehEnabled = false
        bokehIntensity = 0.0
        bokehTracker.reset()
        syncProcessorSnapshot()
    }

    private func currentBokehMaskState() -> PersonMaskState {
        depthStateLock.lock()
        let hwActive = isHardwareDepthActive
        let cur = latestDepthMaskBuffer
        let prv = prevDepthMaskBuffer
        depthStateLock.unlock()
        if hwActive && cur != nil {
            return PersonMaskState(maskBuffer: cur, prevMaskBuffer: prv ?? cur, rotationAngle: 0)
        }
        return bokehTracker.latestState()
    }

    private func reconfigureHardwareDepth(enable: Bool) {
        guard !isRecording else { return }
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.configLock.lock()
            self.lensSwitchHoldUntil = CFAbsoluteTimeGetCurrent() + 0.65
            self.configLock.unlock()

            if enable {
                let pos: AVCaptureDevice.Position = self.isFrontCamera ? .front : .back
                let depthDev: AVCaptureDevice?
                if pos == .front {
                    depthDev = AVCaptureDevice.default(.builtInTrueDepthCamera, for: .video, position: .front)
                } else {
                    // Priority 1: Native 1x Wide + hardware LiDAR scanner (ZERO 0.5x zoom jump, rock-solid depth indoors & outdoors!)
                    depthDev = AVCaptureDevice.default(.builtInLiDARDepthCamera, for: .video, position: .back)
                        ?? AVCaptureDevice.default(.builtInDualCamera, for: .video, position: .back)
                        ?? AVCaptureDevice.default(.builtInDualWideCamera, for: .video, position: .back)
                        ?? AVCaptureDevice.default(.builtInTripleCamera, for: .video, position: .back)
                }
                guard let device = depthDev else {
                    self.configLock.lock()
                    self.lensSwitchHoldUntil = 0
                    self.configLock.unlock()
                    return
                }
                // Pick the cleanest 16:9 30fps VIDEO format with hardware depth (NEVER 4:3 12MP still photo format!)
                let allDepthFormats = device.formats.filter { fmt in
                    !fmt.supportedDepthDataFormats.isEmpty &&
                    fmt.videoSupportedFrameRateRanges.contains(where: { $0.maxFrameRate >= 29.5 })
                }
                let video16x9Formats = allDepthFormats.filter { fmt in
                    let d = CMVideoFormatDescriptionGetDimensions(fmt.formatDescription)
                    let aspect = Double(d.width) / max(Double(d.height), 1.0)
                    return abs(aspect - (16.0 / 9.0)) < 0.05 && d.width <= 3840
                }
                let candidateFormats = video16x9Formats.isEmpty ? allDepthFormats : video16x9Formats
                let depthFormats = candidateFormats.sorted { a, b in
                    let da = CMVideoFormatDescriptionGetDimensions(a.formatDescription)
                    let db = CMVideoFormatDescriptionGetDimensions(b.formatDescription)
                    // Prefer crisp 1080p/4K 16:9 video (1920x1080 is buttery smooth & matches iPhone Cinematic Mode!)
                    let aScore = (da.width == 1920) ? 10_000_000 : (Int(da.width) * Int(da.height))
                    let bScore = (db.width == 1920) ? 10_000_000 : (Int(db.width) * Int(db.height))
                    return aScore > bScore
                }
                guard let chosenFormat = depthFormats.first,
                      let bestDepthFmt = chosenFormat.supportedDepthDataFormats.first(where: {
                          CMFormatDescriptionGetMediaSubType($0.formatDescription) == kCVPixelFormatType_DisparityFloat32
                      }) ?? chosenFormat.supportedDepthDataFormats.first else {
                    self.configLock.lock()
                    self.lensSwitchHoldUntil = 0
                    self.configLock.unlock()
                    return
                }

                self.previewRenderer?.flushCache()
                self.session.beginConfiguration()
                if let curIn = self.videoInput { self.session.removeInput(curIn) }
                if let newIn = try? AVCaptureDeviceInput(device: device), self.session.canAddInput(newIn) {
                    self.session.addInput(newIn)
                    self.videoInput = newIn
                    self.activeDevice = device
                }
                if !self.session.outputs.contains(self.depthOutput), self.session.canAddOutput(self.depthOutput) {
                    self.session.addOutput(self.depthOutput)
                }
                self.depthOutput.isFilteringEnabled = true
                self.depthOutput.alwaysDiscardsLateDepthData = true
                if let dConn = self.depthOutput.connection(with: .depthData) {
                    dConn.isEnabled = true
                    if dConn.isVideoRotationAngleSupported(0) {
                        dConn.videoRotationAngle = 0
                    }
                    if dConn.isVideoMirroringSupported {
                        dConn.isVideoMirrored = false
                    }
                }
                do {
                    try device.lockForConfiguration()
                    device.activeFormat = chosenFormat
                    device.activeDepthDataFormat = bestDepthFmt
                    // If fallback DualWide/Triple virtual device was picked, jump past 0.5x UltraWide to 1x Wide!
                    if device.deviceType == .builtInDualWideCamera || device.deviceType == .builtInTripleCamera {
                        let wideFactor = CGFloat(device.virtualDeviceSwitchOverVideoZoomFactors.first?.doubleValue ?? 2.0)
                        device.videoZoomFactor = min(max(wideFactor, 1.0), device.activeFormat.videoMaxZoomFactor)
                    }
                    let d30 = CMTime(value: 1, timescale: 30)
                    device.activeVideoMinFrameDuration = d30
                    device.activeVideoMaxFrameDuration = d30
                    device.unlockForConfiguration()
                } catch {}
                self.videoOutput.videoSettings = nil
                self.applyVideoConnectionSettings()
                self.session.commitConfiguration()

                // Synchronize Video + Hardware Depth frames 1-to-1 on videoQueue (0% lag, 0% mask tearing!)
                let sync = AVCaptureDataOutputSynchronizer(dataOutputs: [self.videoOutput, self.depthOutput])
                sync.setDelegate(self, queue: self.videoQueue)
                self.dataSynchronizer = sync

                self.depthStateLock.lock()
                self.isHardwareDepthActive = true
                self.depthFocalDisparity = 0.0
                self.latestDepthMaskBuffer = nil
                self.prevDepthMaskBuffer = nil
                self.depthStateLock.unlock()

                DispatchQueue.main.async {
                    self.isHardwareAppleLogActive = false
                    self.syncProcessorSnapshot()
                }
                self.configLock.lock()
                self.lensSwitchHoldUntil = CFAbsoluteTimeGetCurrent() + 0.25
                self.configLock.unlock()
            } else {
                self.previewRenderer?.flushCache()
                self.session.beginConfiguration()
                self.dataSynchronizer = nil
                if self.session.outputs.contains(self.depthOutput) {
                    self.session.removeOutput(self.depthOutput)
                }
                self.videoOutput.setSampleBufferDelegate(self, queue: self.videoQueue)
                let pos: AVCaptureDevice.Position = self.isFrontCamera ? .front : .back
                if let restoreDev = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: pos) {
                    let opt = CameraLensOption(id: pos == .front ? "front" : "wide", label: pos == .front ? L10n.shared.t("lens_front") : "1x", deviceType: .builtInWideAngleCamera, position: pos)
                    self.attachVideoDevice(restoreDev, lensOption: opt)
                }
                self.session.commitConfiguration()

                self.depthStateLock.lock()
                self.isHardwareDepthActive = false
                self.latestDepthMaskBuffer = nil
                self.prevDepthMaskBuffer = nil
                self.depthStateLock.unlock()

                self.applyCurrentFormatAndFPS()
                self.reapplyManualControls()
                self.configLock.lock()
                self.lensSwitchHoldUntil = CFAbsoluteTimeGetCurrent() + 0.25
                self.configLock.unlock()
            }
        }
    }

    func dataOutputSynchronizer(_ synchronizer: AVCaptureDataOutputSynchronizer, didOutput synchronizedDataCollection: AVCaptureSynchronizedDataCollection) {
        if let syncedDepth = synchronizedDataCollection.synchronizedData(for: depthOutput) as? AVCaptureSynchronizedDepthData,
           !syncedDepth.depthDataWasDropped {
            if let maskBuf = buildFocusMask(from: syncedDepth.depthData) {
                depthStateLock.lock()
                prevDepthMaskBuffer = latestDepthMaskBuffer
                latestDepthMaskBuffer = maskBuf
                depthStateLock.unlock()
            }
        }
        if let syncedVideo = synchronizedDataCollection.synchronizedData(for: videoOutput) as? AVCaptureSynchronizedSampleBufferData,
           !syncedVideo.sampleBufferWasDropped {
            handleVideoSampleBuffer(syncedVideo.sampleBuffer)
        }
    }

    /// Converts Apple hardware LiDAR/TrueDepth AVDepthData into a smooth 0..1 foreground-focus mask (1=sharp subject, 0=blurred background)
    /// Uses a zero-allocation 3-buffer ring pool + horizontal hole-fill so dark hair & glasses NEVER glitch or blur!
    private func buildFocusMask(from depthData: AVDepthData) -> CVPixelBuffer? {
        let converted = depthData.converting(toDepthDataType: kCVPixelFormatType_DisparityFloat32)
        let src = converted.depthDataMap
        let w = CVPixelBufferGetWidth(src)
        let h = CVPixelBufferGetHeight(src)
        guard w > 4, h > 4 else { return nil }

        // Reuse 3-buffer ring pool (0 per-frame allocations -> zero memory churn & zero stutter!)
        if depthMaskPool.count != 3 || CVPixelBufferGetWidth(depthMaskPool[0]) != w || CVPixelBufferGetHeight(depthMaskPool[0]) != h {
            depthMaskPool.removeAll()
            let attrs: [String: Any] = [
                kCVPixelBufferMetalCompatibilityKey as String: true,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:]
            ]
            for _ in 0..<3 {
                var px: CVPixelBuffer?
                if CVPixelBufferCreate(kCFAllocatorDefault, w, h, kCVPixelFormatType_OneComponent8, attrs as CFDictionary, &px) == kCVReturnSuccess,
                   let buf = px {
                    depthMaskPool.append(buf)
                }
            }
            depthMaskPoolIdx = 0
        }
        guard depthMaskPool.count == 3 else { return nil }
        let dst = depthMaskPool[depthMaskPoolIdx % 3]
        depthMaskPoolIdx &+= 1

        CVPixelBufferLockBaseAddress(src, .readOnly)
        CVPixelBufferLockBaseAddress(dst, [])
        defer {
            CVPixelBufferUnlockBaseAddress(dst, [])
            CVPixelBufferUnlockBaseAddress(src, .readOnly)
        }

        guard let srcBase = CVPixelBufferGetBaseAddress(src),
              let dstBase = CVPixelBufferGetBaseAddress(dst) else { return nil }
        let srcStride = CVPixelBufferGetBytesPerRow(src) / MemoryLayout<Float>.size
        let dstStride = CVPixelBufferGetBytesPerRow(dst)
        let srcPtr = srcBase.assumingMemoryBound(to: Float.self)
        let dstPtr = dstBase.assumingMemoryBound(to: UInt8.self)

        // Measure robust center focal-plane disparity (3x3 patch around frame center)
        var sumD: Float = 0
        var cntD: Int = 0
        let cx = w / 2, cy = h / 2
        let r = max(2, min(w, h) / 14)
        for dy in stride(from: -r, through: r, by: max(1, r / 2)) {
            let row = max(0, min(h - 1, cy + dy)) * srcStride
            for dx in stride(from: -r, through: r, by: max(1, r / 2)) {
                let col = max(0, min(w - 1, cx + dx))
                let v = srcPtr[row + col]
                if v.isFinite && v > 0.01 {
                    sumD += v
                    cntD += 1
                }
            }
        }
        if cntD > 0 {
            let meas = sumD / Float(cntD)
            depthFocalDisparity = (depthFocalDisparity <= 0.01) ? meas : (depthFocalDisparity * 0.86 + meas * 0.14)
        }
        let fDisp = max(depthFocalDisparity, 0.15)
        let dofMargin = max(0.06, fDisp * 0.14)
        let dofSpan = max(0.24, fDisp * 0.45)

        for y in 0..<h {
            let sRow = y * srcStride
            let dRow = y * dstStride
            var lastValidFG: Float = 1.0
            for x in 0..<w {
                let d = srcPtr[sRow + x]
                let fg: Float
                if !d.isFinite || d <= 0.001 {
                    // Carry forward nearest valid neighbor so dark hair, glasses & eyes NEVER get blurred holes!
                    fg = lastValidFG
                } else {
                    let distBehind = max(0.0, fDisp - d)
                    let t = min(max((distBehind - dofMargin) / dofSpan, 0.0), 1.0)
                    let smooth = t * t * (3.0 - 2.0 * t)
                    fg = 1.0 - smooth
                    lastValidFG = fg
                }
                dstPtr[dRow + x] = UInt8(min(max(fg * 255.0, 0.0), 255.0))
            }
        }
        return dst
    }

    func setVirtualAnamorphicEnabled(_ enabled: Bool) {
        isVirtualAnamorphicEnabled = enabled
        if enabled && virtualAnamorphicIntensity < 0.05 { virtualAnamorphicIntensity = 0.50 }
        if !enabled { virtualAnamorphicIntensity = 0.0 }
        syncProcessorSnapshot()
    }

    func setVirtualAnamorphicIntensity(_ value: Float) {
        virtualAnamorphicIntensity = min(max(value, 0.0), 1.0)
        isVirtualAnamorphicEnabled = virtualAnamorphicIntensity > 0.005
        syncProcessorSnapshot()
    }

    func setPrintProfile(_ profile: PrintFilmProfile) {
        printProfile = profile
        switch profile {
        case .cinema2383: printWhitePoint = .d55
        case .emerald3513: printWhitePoint = .d60
        case .linear: printWhitePoint = .d65
        case .off: break
        }
        if profile != .off && printAmount < 0.05 { printAmount = 1.0 }
        syncProcessorSnapshot()
    }

    func setPrintWhitePoint(_ wp: PrintWhitePoint) {
        printWhitePoint = wp
        syncProcessorSnapshot()
    }

    func setPrintAmount(_ value: Float) {
        let clamped = min(max(value, 0.0), 1.0)
        printAmount = clamped
        printProfile = clamped > 0.005 ? .cinema2383 : .off
        syncProcessorSnapshot()
    }

    func setPrintDensity(_ value: Float) {
        printDensity = min(max(value, 0.0), 1.0)
        syncProcessorSnapshot()
    }

    func setPrintContrast(_ value: Float) {
        printContrast = min(max(value, 0.0), 1.0)
        syncProcessorSnapshot()
    }

    func setFilmCompression(_ value: Float) {
        filmCompression = min(max(value, 0.0), 1.0)
        syncProcessorSnapshot()
        scheduleSavePersistedPreferences()
    }

    func setAnamorphicStreakTint(_ tint: AnamorphicStreakTint) {
        anamorphicStreakTint = tint
        syncProcessorSnapshot()
    }

    func setAnamorphicThreshold(_ value: Float) {
        anamorphicThreshold = min(max(value, 0.0), 1.0)
        syncProcessorSnapshot()
        scheduleSavePersistedPreferences()
    }

    func setAnamorphicStretch(_ value: Float) {
        anamorphicStretch = min(max(value, 0.0), 1.0)
        syncProcessorSnapshot()
        scheduleSavePersistedPreferences()
    }

    func setDualStreamRecordEnabled(_ enabled: Bool) {
        dualStreamRecordEnabled = enabled
        savePersistedPreferences()
    }

    /// Instant Look Match ("Укради цвет с кадра"): extracts a real 33x33x33 3D LUT from any photo/movie still
    func extractLookFromImage(_ image: UIImage) {
        guard !isExtractingLook else { return }
        isExtractingLook = true
        let nextIndex = availableLooks.filter { $0.subtitle == "Look Match" || $0.id.contains("LookMatch_") }.count + 1
        let lookName = "\(L10n.shared.t("look_match_prefix")) #\(nextIndex)"
        let outDir = lutsDirectory

        lutQueue.async { [weak self] in
            let extracted = LookMatchGenerator.generateLook(from: image, name: lookName, outputDirectory: outDir)
            DispatchQueue.main.async {
                guard let self else { return }
                self.isExtractingLook = false
                if let extracted {
                    self.pendingExtractedLook = extracted
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                } else {
                    self.showBanner(L10n.shared.t("look_match_failed"))
                }
            }
        }
    }

    func applyPendingExtractedLook() {
        guard let extracted = pendingExtractedLook else { return }
        let id = "custom_\(extracted.cubeURL.lastPathComponent)"
        let look = CinemaLook(
            id: id,
            name: extracted.name,
            subtitle: "Look Match",
            isCustomCube: true,
            cubeURL: extracted.cubeURL
        )
        lutCacheLock.lock()
        parsedCustomLUTs[id] = extracted.parsedLUT
        lutCacheLock.unlock()
        availableLooks.removeAll { $0.id == id }
        availableLooks.append(look)
        selectedLook = look
        isLUTEnabled = true
        lookIntensity = 1.0
        pendingExtractedLook = nil
        syncProcessorSnapshot()
        showBanner("\(L10n.shared.t("look_match_applied")): \(extracted.name)")
    }

    func dismissPendingExtractedLook() {
        if let extracted = pendingExtractedLook {
            try? FileManager.default.removeItem(at: extracted.cubeURL)
        }
        pendingExtractedLook = nil
    }

    func resetAllSettings() {
        isBloomEnabled = false
        bloomIntensity = 0.0
        isHalationEnabled = false
        halationIntensity = 0.0
        isGrainEnabled = false
        grainIntensity = 0.0
        isSkinSmoothEnabled = false
        skinSmoothIntensity = 0.0
        isRednessFixEnabled = false
        rednessFixIntensity = 0.0
        isSkinGuardEnabled = false
        skinGuardIntensity = 0.0
        studioVoiceEnabled = false
        isBokehEnabled = false
        bokehIntensity = 0.0
        printProfile = .off
        printAmount = 0.0
        filmCompression = 0.0
        depthStateLock.lock()
        let wasDepthOn = isHardwareDepthActive
        depthStateLock.unlock()
        if wasDepthOn {
            reconfigureHardwareDepth(enable: false)
        }
        isVirtualAnamorphicEnabled = false
        virtualAnamorphicIntensity = 0.0
        anamorphicStreakTint = .gold
        anamorphicThreshold = 0.35
        anamorphicStretch = 0.0
        audioLowCutEnabled = false
        activeCustomSlot = nil
        faceTracker.reset()
        bokehTracker.reset()
        if let neutral = availableLooks.first(where: { $0.id.lowercased().contains("true_neutral") }) {
            selectLook(neutral)
        } else {
            isLUTEnabled = false
            selectedLook = .none
        }
        lookIntensity = 1.0
        colorShadows = 0.0
        colorHighlights = 0.0
        colorSaturation = 1.0
        colorVignette = 0.0
        showFocusPeaking = false
        showZebras = false
        showFalseColor = false
        showHistogram = false
        showHorizonLevel = false
        motionManager.stopDeviceMotionUpdates()
        anamorphicDesqueeze = .off
        selfTimer = .off
        slateScene = 1
        slateTake = 1
        lockWBOnRecord = false
        lockFocusOnRecord = false
        volumeButtonRecord = false
        ecoPreviewMode = false
        screenFlashTally = false
        audioLimiterEnabled = false
        showWaveform = false
        videoBitrate = .pro85
        cameraID = "A"
        reelNumber = 1
        clipLimit = .off
        lowStorageWarning = false
        orientationLock = .auto
        rigFlip180 = false
        lensCorrectionEnabled = false
        frameGuideOpacity = 0.55
        centerMarker = .off
        audioSampleRate = .hz48
        audioChannels = .mono
        recordBeepEnabled = false
        isFocusPunchInEnabled = false
        isSplitViewEnabled = false
        setKeepScreenAwake(true)
        setExposureMode(.auto)
        setAutoWhiteBalance(true)
        setAutoFocus(true)
        syncProcessorSnapshot()
        savePersistedPreferences()
        showBanner(L10n.shared.t("msg_reset_done"))
    }

    func setColorShadows(_ value: Float) {
        colorShadows = min(max(value, -0.5), 0.5)
        syncProcessorSnapshot()
    }

    func setColorHighlights(_ value: Float) {
        colorHighlights = min(max(value, -0.5), 0.5)
        syncProcessorSnapshot()
    }

    func setColorSaturation(_ value: Float) {
        colorSaturation = min(max(value, 0.5), 1.5)
        syncProcessorSnapshot()
    }

    func setColorVignette(_ value: Float) {
        colorVignette = min(max(value, 0.0), 1.0)
        syncProcessorSnapshot()
    }

    func resetColorPolish() {
        colorShadows = 0.0
        colorHighlights = 0.0
        colorSaturation = 1.0
        colorVignette = 0.0
        syncProcessorSnapshot()
    }

    func setAnamorphicDesqueeze(_ mode: AnamorphicDesqueeze) {
        anamorphicDesqueeze = mode
        syncProcessorSnapshot()
        savePersistedPreferences()
    }

    // MARK: - Live Gyroscope Electronic Horizon Level (20Hz isolated in telemetry)

    private func startHorizonMotionUpdates() {
        guard showHorizonLevel, motionManager.isDeviceMotionAvailable else {
            motionManager.stopDeviceMotionUpdates()
            return
        }
        guard !motionManager.isDeviceMotionActive else { return }
        motionManager.deviceMotionUpdateInterval = 0.05
        motionManager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
            guard let self, let g = motion?.gravity else { return }
            // Roll angle relative to nearest horizontal/vertical axis in degrees (-45...+45)
            let rawDeg = atan2(g.x, -g.y) * 180.0 / .pi
            var tilt = rawDeg
            if abs(g.x) > abs(g.y) {
                // Landscape orientation
                tilt = (g.x > 0 ? (rawDeg - 90.0) : (rawDeg + 90.0))
            }
            let clamped = min(max(tilt, -45.0), 45.0)
            if abs(clamped - self.telemetry.horizonRollDegrees) >= 0.2 {
                self.telemetry.horizonRollDegrees = clamped
            }
        }
    }

    // MARK: - Pro Audio Input Selection (Bottom / Front / Back / External USB-C / Bluetooth) & Gain

    func refreshAudioInputs() {
        let audioSession = AVAudioSession.sharedInstance()
        do {
            try audioSession.setCategory(.playAndRecord, mode: .videoRecording, options: [.allowBluetooth, .defaultToSpeaker])
            try audioSession.setPreferredSampleRate(Double(audioSampleRate.rawValue))
            try audioSession.setActive(true)
        } catch {}

        var list: [AudioInputChoice] = [
            AudioInputChoice(id: "auto", name: L10n.shared.t("mic_auto_sys"), portUID: "", dataSourceID: nil)
        ]

        if let inputs = audioSession.availableInputs {
            for port in inputs {
                let isBuiltIn = (port.portType == .builtInMic)
                if let sources = port.dataSources, !sources.isEmpty {
                    for src in sources {
                        let id = "\(port.uid)_\(src.dataSourceID)"
                        var posKey: String? = nil
                        if let orient = src.orientation {
                            switch orient {
                            case .front:  posKey = "mic_front"
                            case .back:   posKey = "mic_back"
                            case .bottom: posKey = "mic_bottom"
                            case .top:    posKey = "mic_top"
                            default:      break
                            }
                        }
                        if posKey == nil, let loc = src.location {
                            switch loc {
                            case .lower: posKey = "mic_bottom"
                            case .upper: posKey = "mic_top"
                            default:     break
                            }
                        }
                        list.append(AudioInputChoice(
                            id: id,
                            name: "\(port.portName) · \(src.dataSourceName)",
                            portUID: port.uid,
                            dataSourceID: src.dataSourceID,
                            isBuiltInMic: isBuiltIn,
                            positionKey: posKey
                        ))
                    }
                } else {
                    list.append(AudioInputChoice(
                        id: port.uid,
                        name: port.portName,
                        portUID: port.uid,
                        dataSourceID: nil,
                        isBuiltInMic: isBuiltIn,
                        positionKey: nil
                    ))
                }
            }
        }

        DispatchQueue.main.async {
            self.availableAudioInputs = list
        }
    }

    func selectAudioInput(_ choice: AudioInputChoice) {
        selectedAudioInputID = choice.id
        let audioSession = AVAudioSession.sharedInstance()
        do {
            if choice.id == "auto" {
                try audioSession.setPreferredInput(nil)
                showBanner(L10n.shared.t("msg_mic_auto"))
            } else if let port = audioSession.availableInputs?.first(where: { $0.uid == choice.portUID }) {
                try audioSession.setPreferredInput(port)
                if let srcID = choice.dataSourceID,
                   let src = port.dataSources?.first(where: { $0.dataSourceID == srcID }) {
                    try port.setPreferredDataSource(src)
                }
                showBanner("\(L10n.shared.t("msg_mic_set")): \(choice.name)")
            }
        } catch {
            showBanner(L10n.shared.t("msg_mic_fail"))
        }
    }

    func setAudioGain(_ value: Float) {
        let clamped = min(max(value, 0.2), 2.0)
        audioGain = clamped
        syncProcessorSnapshot()
        let audioSession = AVAudioSession.sharedInstance()
        if audioSession.isInputGainSettable {
            // Map 0.2...2.0 -> 0.1...1.0 hardware input gain
            let hwGain = min(max((clamped - 0.2) / 1.8 * 0.9 + 0.1, 0.05), 1.0)
            try? audioSession.setInputGain(hwGain)
        }
    }

    // MARK: - External USB-C SSD / Custom Folder Recording

    func setExternalStorageFolder(_ url: URL) {
        if let prev = externalStorageURL {
            prev.stopAccessingSecurityScopedResource()
        }
        let granted = url.startAccessingSecurityScopedResource()
        if granted {
            externalStorageURL = url
            externalStorageName = url.lastPathComponent
            showBanner("\(L10n.shared.t("msg_ssd_set")): \(url.lastPathComponent)")
        } else {
            showBanner(L10n.shared.t("msg_ssd_denied"))
        }
    }

    func clearExternalStorageFolder() {
        externalStorageURL?.stopAccessingSecurityScopedResource()
        externalStorageURL = nil
        externalStorageName = nil
        showBanner(L10n.shared.t("msg_internal_mem"))
    }

    func setExposureBias(_ ev: Float) {
        let clampedEV = min(max(ev, -2.0), 2.0)
        exposureBias = clampedEV
        sessionQueue.async { [weak self] in
            guard let self, let device = self.activeDevice else { return }
            let target = min(max(clampedEV, device.minExposureTargetBias), device.maxExposureTargetBias)
            do {
                try device.lockForConfiguration()
                if device.exposureMode != .continuousAutoExposure && device.isExposureModeSupported(.continuousAutoExposure) {
                    device.exposureMode = .continuousAutoExposure
                    DispatchQueue.main.async { self.exposureMode = .auto }
                }
                device.setExposureTargetBias(target, completionHandler: nil)
                device.unlockForConfiguration()
            } catch {}
        }
    }

    /// Selects cinema focal length: 16mm (Ultra Wide), 24mm (Wide 1x), 50mm (Wide 2x), 120mm (Telephoto or 4x)
    func selectFocalLength(_ mm: Int) {
        guard !isRecording else {
            showBanner(L10n.shared.t("msg_stop_rec_first"))
            return
        }
        selectedFocalLengthMM = mm
        sessionQueue.async { [weak self] in
            guard let self else { return }
            let ultraWide = self.availableBackLenses.first { $0.deviceType == .builtInUltraWideCamera }
            let wide = self.availableBackLenses.first { $0.deviceType == .builtInWideAngleCamera } ?? self.availableBackLenses.first
            let tele = self.availableBackLenses.first { $0.deviceType == .builtInTelephotoCamera }

            let targetLens: CameraLensOption?
            let targetZoom: CGFloat
            switch mm {
            case 16:
                targetLens = ultraWide ?? wide
                targetZoom = 1.0
            case 24:
                targetLens = wide
                targetZoom = 1.0
            case 50:
                targetLens = wide
                targetZoom = 2.0
            case 120:
                if let tele {
                    targetLens = tele
                    targetZoom = 1.0
                } else {
                    targetLens = wide
                    targetZoom = 4.0
                }
            default:
                targetLens = wide
                targetZoom = 1.0
            }

            guard let lens = targetLens,
                  let device = AVCaptureDevice.default(lens.deviceType, for: .video, position: lens.position) else { return }

            if self.activeDevice?.uniqueID != device.uniqueID {
                self.session.beginConfiguration()
                self.attachVideoDevice(device, lensOption: lens)
                self.session.commitConfiguration()
                self.applyCurrentFormatAndFPS()
                self.applyVideoConnectionSettings()
                self.reapplyManualControls()
            }

            let clampedZoom = max(1.0, min(targetZoom, min(device.activeFormat.videoMaxZoomFactor, 8.0)))
            do {
                try device.lockForConfiguration()
                device.videoZoomFactor = clampedZoom
                device.unlockForConfiguration()
                let newDisplayZoom: CGFloat = {
                    if device.deviceType == .builtInUltraWideCamera { return max(0.5, clampedZoom * 0.5) }
                    if device.deviceType == .builtInTelephotoCamera { return max(2.0, clampedZoom * self.telephotoOpticalFactor) }
                    return clampedZoom
                }()
                DispatchQueue.main.async {
                    self.zoomFactor = clampedZoom
                    self.displayZoomFactor = newDisplayZoom
                }
            } catch {}
        }
    }

    /// Smooth glitch-free digital zoom on the active physical Apple Log 2 lens (1.0x ... 6.0x, works live during recording!)
    func setSmoothActiveLensZoom(_ factor: CGFloat) {
        let clampedInput = max(1.0, min(factor, 6.0))
        zoomFactor = clampedInput
        let baseMult: CGFloat = {
            if isFrontCamera { return 1.0 }
            if selectedLens?.deviceType == .builtInUltraWideCamera { return 0.5 }
            if selectedLens?.deviceType == .builtInTelephotoCamera { return telephotoOpticalFactor }
            return 1.0
        }()
        displayZoomFactor = clampedInput * baseMult

        sessionQueue.async { [weak self] in
            guard let self, let device = self.activeDevice else { return }
            let clamped = max(1.0, min(clampedInput, min(device.activeFormat.videoMaxZoomFactor, 6.0)))
            do {
                try device.lockForConfiguration()
                device.videoZoomFactor = clamped
                device.unlockForConfiguration()
            } catch {}
        }
    }

    /// Temporarily bypass LUT for instant Raw Apple Log 2 vs Graded comparison
    func setLUTPreviewBypass(_ bypass: Bool) {
        configLock.lock()
        snapLUTEnabled = bypass ? false : isLUTEnabled
        configLock.unlock()
    }

    /// Unified smooth zoom slider & lens switcher
    func setUnifiedZoom(_ targetDisplayZoom: CGFloat, allowLensSwitch: Bool = true) {
        setSmoothActiveLensZoom(targetDisplayZoom)
    }

    /// Instant optical lens preset tap (0.5x UltraWide, 1x Wide, 2x Wide, 5x Telephoto — all with hardware Apple Log 2!)
    func selectZoomPreset(_ factor: CGFloat) {
        if factor < 0.9 {
            selectFocalLength(16)
        } else if factor < 1.5 {
            selectFocalLength(24)
        } else if factor < 3.0 {
            selectFocalLength(50)
        } else {
            selectFocalLength(120)
        }
    }

    func setRecordLUTToClip(_ enabled: Bool) {
        recordLUTToClip = enabled
        syncProcessorSnapshot()
    }

    func setCinemaMTF(_ enabled: Bool) {
        cinemaMTFEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: prefsPrefix + "cinemaMTF")
        syncProcessorSnapshot()
    }

    func setMonitoring(peaking: Bool? = nil, zebras: Bool? = nil, falseColor: Bool? = nil, histogram: Bool? = nil, horizonLevel: Bool? = nil) {
        if let peaking { showFocusPeaking = peaking }
        if let zebras { showZebras = zebras }
        if let falseColor { showFalseColor = falseColor }
        if let histogram {
            showHistogram = histogram
            UserDefaults.standard.set(histogram, forKey: prefsPrefix + "showHistogram")
        }
        if let horizonLevel {
            showHorizonLevel = horizonLevel
            if horizonLevel {
                startHorizonMotionUpdates()
            } else {
                motionManager.stopDeviceMotionUpdates()
            }
        }
        syncProcessorSnapshot()
    }

    func importCubeLUT(from url: URL) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }

        let destURL = lutsDirectory.appendingPathComponent(url.lastPathComponent)
        try? FileManager.default.removeItem(at: destURL)
        do {
            try FileManager.default.copyItem(at: url, to: destURL)
            guard let parsed = CubeLUTParser.parse(url: destURL) else {
                try? FileManager.default.removeItem(at: destURL)
                showBanner(L10n.shared.t("msg_lut_invalid"))
                return
            }
            let id = "custom_\(destURL.lastPathComponent)"
            let name = formatLUTDisplayName(destURL.deletingPathExtension().lastPathComponent)
            let look = CinemaLook(id: id, name: name, subtitle: L10n.shared.t("lut_sub_import"), isCustomCube: true, cubeURL: destURL)
            lutCacheLock.lock()
            parsedCustomLUTs[id] = parsed
            lutCacheLock.unlock()
            availableLooks.removeAll { $0.id == id }
            availableLooks.append(look)
            selectedLook = look
            isLUTEnabled = true
            lookIntensity = 1.0
            syncProcessorSnapshot()
            showBanner("\(L10n.shared.t("msg_lut_added")): \(name)")
        } catch {
            showBanner(L10n.shared.t("msg_lut_import_fail"))
        }
    }

    func removeLook(_ look: CinemaLook) {
        guard look.id != "none" else { return }
        if look.id.hasPrefix("custom_"), let url = look.cubeURL {
            try? FileManager.default.removeItem(at: url)
        } else {
            var hidden = Set(UserDefaults.standard.stringArray(forKey: hiddenLUTsKey) ?? [])
            hidden.insert(look.id)
            UserDefaults.standard.set(Array(hidden), forKey: hiddenLUTsKey)
        }
        lutCacheLock.lock()
        parsedCustomLUTs.removeValue(forKey: look.id)
        lutCacheLock.unlock()
        availableLooks.removeAll { $0.id == look.id }
        if selectedLook.id == look.id {
            if let fallback = availableLooks.first(where: { $0.id != "none" }) {
                selectLook(fallback)
            } else {
                selectLook(.none)
            }
        }
        showBanner("\(L10n.shared.t("msg_lut_removed")): \(look.name)")
    }

    func restoreHiddenBundledLUTs() {
        UserDefaults.standard.removeObject(forKey: hiddenLUTsKey)
        loadBundledAndSavedLUTs()
        showBanner(L10n.shared.t("msg_lut_restored"))
    }

    private func loadBundledAndSavedLUTs() {
        var looks: [CinemaLook] = [CinemaLook.none]
        let hiddenIDs = Set(UserDefaults.standard.stringArray(forKey: hiddenLUTsKey) ?? [])

        // 1. Discover the original 20 bundled .cube presets (check root & LUTs subdirectory)
        var bundledURLs: [URL] = []
        if let rootURLs = Bundle.main.urls(forResourcesWithExtension: "cube", subdirectory: nil) {
            bundledURLs.append(contentsOf: rootURLs)
        }
        if let subURLs = Bundle.main.urls(forResourcesWithExtension: "cube", subdirectory: "LUTs") {
            bundledURLs.append(contentsOf: subURLs)
        }

        var seenNames = Set<String>()
        let uniqueBundled = bundledURLs.filter { url in
            let key = url.lastPathComponent
            if seenNames.contains(key) { return false }
            seenNames.insert(key)
            return true
        }.sorted { a, b in
            let ma = Self.bundledPresetMeta(for: a.lastPathComponent)
            let mb = Self.bundledPresetMeta(for: b.lastPathComponent)
            if ma.order != mb.order { return ma.order < mb.order }
            return a.lastPathComponent.localizedStandardCompare(b.lastPathComponent) == .orderedAscending
        }

        for url in uniqueBundled {
            let lookID = "bundle_\(url.lastPathComponent)"
            if hiddenIDs.contains(lookID) { continue }
            let rawName = url.deletingPathExtension().lastPathComponent
            let meta = Self.bundledPresetMeta(for: url.lastPathComponent)
            let display = meta.name.isEmpty ? formatLUTDisplayName(rawName) : meta.name
            let subtitle = meta.order == 0 ? "Apple Log 2 → Rec.709 (65³)" : L10n.shared.t(meta.badgeKey)
            looks.append(CinemaLook(
                id: lookID,
                name: display,
                subtitle: subtitle,
                isCustomCube: true,
                cubeURL: url,
                category: meta.category,
                badgeKey: meta.badgeKey,
                descKey: meta.descKey
            ))
        }

        // 2. Also load any user-imported .cube LUTs from Documents/LUTs
        let fm = FileManager.default
        if let docURLs = try? fm.contentsOfDirectory(at: lutsDirectory, includingPropertiesForKeys: nil) {
            for url in docURLs where url.pathExtension.lowercased() == "cube" {
                let rawName = url.deletingPathExtension().lastPathComponent
                looks.append(CinemaLook(
                    id: "custom_\(url.lastPathComponent)",
                    name: formatLUTDisplayName(rawName),
                    subtitle: L10n.shared.t("lut_sub_custom"),
                    isCustomCube: true,
                    cubeURL: url
                ))
            }
        }

        availableLooks = looks
        // Auto-select clean "True Neutral" Log 2 -> Rec.709 preset by default on startup!
        if let neutral = looks.first(where: { $0.id.lowercased().contains("true_neutral") }) ?? looks.first(where: { $0.id != "none" }) {
            selectLook(neutral)
        }
        // Pre-warm all 21 bundled LUTs in background 0.6s after launch for 0-ms instant preset switching!
        prewarmAllBundledLUTs(looks)
    }

    private static func bundledPresetMeta(for fileName: String) -> (name: String, category: LUTCategory, badgeKey: String, descKey: String, order: Int) {
        switch fileName.lowercased() {
        case "00_true_neutral.cube":
            return ("Velvet", .all, "lut_cat_base", "lut_desc_onyx", 0)
        case "signature_cinema_master.cube":
            return ("Master", .cinema, "lut_cat_cinema", "lut_desc_master", 1)
        case "00_cinema_emerald_film.cube":
            return ("Emerald", .cinema, "lut_cat_cinema", "lut_desc_emerald", 2)
        case "01_daylight_cream.cube":
            return ("Cream", .day, "lut_cat_day", "lut_desc_cream", 3)
        case "02_tokyo_night.cube":
            return ("Tokyo", .night, "lut_cat_night", "lut_desc_tokyo", 4)
        case "03_golden_hour.cube":
            return ("Golden", .day, "lut_cat_day", "lut_desc_golden", 5)
        case "04_silver_cross.cube":
            return ("Silver", .cinema, "lut_cat_cinema", "lut_desc_silver", 6)
        case "05_soft_portrait.cube":
            return ("Velvet", .people, "lut_cat_people", "lut_desc_velvet", 7)
        case "06_retro_90s.cube":
            return ("Retro", .cinema, "lut_cat_cinema", "lut_desc_retro", 8)
        case "07_blockbuster.cube":
            return ("Teal", .cinema, "lut_cat_cinema", "lut_desc_teal", 9)
        case "08_urban_steel.cube":
            return ("Steel", .urban, "lut_cat_urban", "lut_desc_steel", 10)
        case "09_cinema_print.cube":
            return ("Print", .cinema, "lut_cat_cinema", "lut_desc_print", 11)
        case "10_indoor_cafe.cube":
            return ("Cafe", .people, "lut_cat_people", "lut_desc_cafe", 12)
        case "11_emerald_wild.cube":
            return ("Wild", .day, "lut_cat_day", "lut_desc_wild", 13)
        case "12_deep_cobalt.cube":
            return ("Cobalt", .night, "lut_cat_night", "lut_desc_cobalt", 14)
        case "13_warm_dusk.cube":
            return ("Dusk", .day, "lut_cat_day", "lut_desc_dusk", 15)
        case "14_rain_neon.cube":
            return ("Neon", .night, "lut_cat_night", "lut_desc_neon", 16)
        case "15_sun_bleach.cube":
            return ("Bleach", .day, "lut_cat_day", "lut_desc_bleach", 17)
        case "16_moody_forest.cube":
            return ("Forest", .cinema, "lut_cat_cinema", "lut_desc_forest", 18)
        case "17_copper_sunset.cube":
            return ("Copper", .day, "lut_cat_day", "lut_desc_copper", 19)
        case "18_chrome_auto.cube":
            return ("Chrome", .urban, "lut_cat_urban", "lut_desc_chrome", 20)
        default:
            return ("", .cinema, "lut_cat_cinema", "", 99)
        }
    }

    private func formatLUTDisplayName(_ raw: String) -> String {
        var cleaned = raw
            .replacingOccurrences(of: "_FREE", with: "")
            .replacingOccurrences(of: "_", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("00 ") {
            cleaned = String(cleaned.dropFirst(3))
        }
        return cleaned
    }

    // MARK: - Lenses, Format, Codec & Color Profile

    func selectLens(_ lens: CameraLensOption) {
        guard !isRecording else {
            showBanner(L10n.shared.t("msg_stop_rec_first"))
            return
        }
        sessionQueue.async { [weak self] in
            guard let self,
                  let device = AVCaptureDevice.default(lens.deviceType, for: .video, position: lens.position) else { return }
            // Hold last clean frame during lens switch so unconfigured cold sRGB/AWB frames NEVER flash blue!
            self.configLock.lock()
            self.lensSwitchHoldUntil = CFAbsoluteTimeGetCurrent() + 0.70
            self.configLock.unlock()
            self.previewRenderer?.flushCache()
            self.faceTracker.reset()
            self.session.beginConfiguration()
            // Cleanly tear down hardware depth synchronizer before switching discrete lenses so preview NEVER freezes!
            if self.dataSynchronizer != nil || self.session.outputs.contains(self.depthOutput) {
                self.dataSynchronizer = nil
                if self.session.outputs.contains(self.depthOutput) {
                    self.session.removeOutput(self.depthOutput)
                }
                self.videoOutput.setSampleBufferDelegate(self, queue: self.videoQueue)
                self.depthStateLock.lock()
                self.isHardwareDepthActive = false
                self.latestDepthMaskBuffer = nil
                self.prevDepthMaskBuffer = nil
                self.depthStateLock.unlock()
            }
            self.attachVideoDevice(device, lensOption: lens)
            self.session.commitConfiguration()
            self.applyCurrentFormatAndFPS()
            self.reapplyManualControls()
            self.configLock.lock()
            self.lensSwitchHoldUntil = CFAbsoluteTimeGetCurrent() + 0.28
            self.configLock.unlock()
        }
    }

    func toggleFrontBackCamera() {
        guard !isRecording else {
            showBanner(L10n.shared.t("msg_stop_rec_first"))
            return
        }
        sessionQueue.async { [weak self] in
            guard let self else { return }
            let wantFront = !self.isFrontCamera
            let device: AVCaptureDevice?
            let option: CameraLensOption

            if wantFront {
                device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front)
                option = CameraLensOption(id: "front", label: L10n.shared.t("lens_front"), deviceType: .builtInWideAngleCamera, position: .front)
            } else {
                // Discrete Wide camera guarantees hardware Apple Log 2 is restored when returning to back camera
                let backLens = self.availableBackLenses.first(where: { $0.deviceType == .builtInWideAngleCamera })
                    ?? self.availableBackLenses.first
                device = backLens.flatMap { AVCaptureDevice.default($0.deviceType, for: .video, position: .back) }
                option = backLens ?? CameraLensOption(id: "wide", label: "1x", deviceType: .builtInWideAngleCamera, position: .back)
            }

            guard let target = device else { return }
            self.configLock.lock()
            self.lensSwitchHoldUntil = CFAbsoluteTimeGetCurrent() + 0.70
            self.configLock.unlock()
            self.previewRenderer?.flushCache()
            self.faceTracker.reset()
            self.session.beginConfiguration()
            // Cleanly tear down hardware depth synchronizer before flipping cameras so preview NEVER freezes!
            let wasDepthActive = (self.dataSynchronizer != nil || self.session.outputs.contains(self.depthOutput))
            if wasDepthActive {
                self.dataSynchronizer = nil
                if self.session.outputs.contains(self.depthOutput) {
                    self.session.removeOutput(self.depthOutput)
                }
                self.videoOutput.setSampleBufferDelegate(self, queue: self.videoQueue)
                self.depthStateLock.lock()
                self.isHardwareDepthActive = false
                self.latestDepthMaskBuffer = nil
                self.prevDepthMaskBuffer = nil
                self.depthStateLock.unlock()
            }
            self.attachVideoDevice(target, lensOption: option)
            self.session.commitConfiguration()
            self.applyCurrentFormatAndFPS()
            self.reapplyManualControls()
            self.configLock.lock()
            self.lensSwitchHoldUntil = CFAbsoluteTimeGetCurrent() + 0.28
            self.configLock.unlock()
            if wasDepthActive {
                DispatchQueue.main.async {
                    if self.isBokehEnabled {
                        self.reconfigureHardwareDepth(enable: true)
                    }
                }
            }
        }
    }

    func setZoom(_ factor: CGFloat) {
        sessionQueue.async { [weak self] in
            guard let self, let device = self.activeDevice else { return }
            let clamped = max(1.0, min(factor, min(device.activeFormat.videoMaxZoomFactor, 8.0)))
            do {
                try device.lockForConfiguration()
                device.videoZoomFactor = clamped
                device.unlockForConfiguration()
                DispatchQueue.main.async { self.zoomFactor = clamped }
            } catch {}
        }
    }

    func setResolution(_ newResolution: VideoResolution) {
        guard !isRecording else { showBanner(L10n.shared.t("msg_stop_rec_first")); return }
        resolution = newResolution
        savePersistedPreferences()
        updateBatteryAndStorage()
        sessionQueue.async { [weak self] in
            self?.applyCurrentFormatAndFPS()
            self?.reapplyManualControls()
        }
    }

    func setFrameRate(_ newFPS: FrameRateOption) {
        guard !isRecording else { showBanner(L10n.shared.t("msg_stop_rec_first")); return }
        frameRate = newFPS
        savePersistedPreferences()
        if exposureMode == .cinema180 {
            shutterDenominator = newFPS.cinemaShutterDenominator
        }
        sessionQueue.async { [weak self] in
            self?.applyCurrentFormatAndFPS()
            self?.reapplyManualControls()
        }
    }

    func setCodec(_ newCodec: VideoCodecOption) {
        guard !isRecording else { showBanner(L10n.shared.t("msg_stop_rec_first")); return }
        codec = newCodec
        savePersistedPreferences()
        updateBatteryAndStorage()
        showBanner("\(L10n.shared.t("msg_codec_set")): \(newCodec.rawValue)")
    }

    func setLogMode(_ enabled: Bool) {
        guard !isRecording else { showBanner(L10n.shared.t("msg_stop_rec_first")); return }
        isLogModeEnabled = enabled
        colorProfile = enabled ? .appleLog2 : .rec709
        savePersistedPreferences()
        if !enabled {
            isHardwareAppleLogActive = false
            syncProcessorSnapshot()
            showBanner("Rec.709")
        }
        sessionQueue.async { [weak self] in
            self?.applyCurrentFormatAndFPS()
            self?.reapplyManualControls()
        }
    }

    func setColorProfile(_ profile: ColorProfileOption) {
        guard !isRecording else { showBanner(L10n.shared.t("msg_stop_rec_first")); return }
        colorProfile = profile
        isLogModeEnabled = profile.isAnyLog
        activeLogLabel = profile.shortBadge
        savePersistedPreferences()
        if !profile.isAnyLog {
            isHardwareAppleLogActive = false
            syncProcessorSnapshot()
            showBanner(profile.rawValue)
        }
        sessionQueue.async { [weak self] in
            self?.applyCurrentFormatAndFPS()
            self?.reapplyManualControls()
        }
    }

    func setStabilization(_ enabled: Bool) {
        isStabilizationOn = enabled
        stabilizationMode = enabled ? .standard : .off
        sessionQueue.async { [weak self] in
            self?.applyVideoConnectionSettings()
        }
    }

    func setStabilizationMode(_ mode: StabilizationModeOption) {
        stabilizationMode = mode
        isStabilizationOn = (mode != .off)
        sessionQueue.async { [weak self] in
            self?.applyVideoConnectionSettings()
        }
    }

    func setMirrorFrontCamera(_ enabled: Bool) {
        mirrorFrontCamera = enabled
        sessionQueue.async { [weak self] in
            self?.applyVideoConnectionSettings()
        }
    }

    func setKeepScreenAwake(_ enabled: Bool) {
        keepScreenAwake = enabled
        UIApplication.shared.isIdleTimerDisabled = enabled
    }

    func setPeakingColor(_ color: PeakingColorOption) {
        peakingColor = color
        syncProcessorSnapshot()
    }

    func setZebraLevel(_ level: ZebraLevelOption) {
        zebraLevel = level
        syncProcessorSnapshot()
    }

    var formattedShutterDisplay: String {
        if exposureMode == .auto { return "AUTO" }
        if shutterUnit == .angle {
            let angle = (Double(frameRate.rawValue) / max(shutterDenominator, 1.0)) * 360.0
            return "\(Int(angle.rounded()))°"
        }
        return "1/\(Int(shutterDenominator))"
    }

    private func applyCurrentFormatAndFPS() {
        guard let device = activeDevice else { return }
        let targetDims = resolution.dimensions
        let targetFPS = Double(frameRate.rawValue)
        // AVCaptureColorSpace.appleLog2 has rawValue 4 (iOS 26+); safe across Xcode 16 & Xcode 26 SDKs
        let appleLog2Space = AVCaptureColorSpace(rawValue: 4)

        var bestFormat: AVCaptureDevice.Format?
        var chosenLogSpace: AVCaptureColorSpace?

        if colorProfile.isAnyLog {
            let is10BitSubType: (AVCaptureDevice.Format) -> Bool = { format in
                let sub = CMFormatDescriptionGetMediaSubType(format.formatDescription)
                return sub == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange ||
                       sub == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange ||
                       sub == kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange ||
                       sub == kCVPixelFormatType_422YpCbCr10BiPlanarFullRange
            }

            // Pass 1: Hardware Apple Log 2 (when .appleLog2 selected) — sorted by MAXIMUM videoFieldOfView!
            if colorProfile == .appleLog2, let log2 = appleLog2Space {
                let matchingLog2 = device.formats.filter { format in
                    let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
                    return dims.width == targetDims.width &&
                        dims.height == targetDims.height &&
                        format.supportedColorSpaces.contains(log2) &&
                        format.videoSupportedFrameRateRanges.contains { $0.minFrameRate <= targetFPS && targetFPS <= $0.maxFrameRate }
                }.sorted { $0.videoFieldOfView > $1.videoFieldOfView }
                if let pick = matchingLog2.first(where: is10BitSubType) ?? matchingLog2.first {
                    bestFormat = pick
                    chosenLogSpace = log2
                }
            }

            // Pass 2: Hardware Apple Log 1 (when .appleLog selected OR fallback for .appleLog2 on iPhone 15/16 Pro)
            if bestFormat == nil {
                let matchingLog1 = device.formats.filter { format in
                    let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
                    return dims.width == targetDims.width &&
                        dims.height == targetDims.height &&
                        format.supportedColorSpaces.contains(.appleLog) &&
                        format.videoSupportedFrameRateRanges.contains { $0.minFrameRate <= targetFPS && targetFPS <= $0.maxFrameRate }
                }.sorted { $0.videoFieldOfView > $1.videoFieldOfView }
                if let pick = matchingLog1.first(where: is10BitSubType) ?? matchingLog1.first {
                    bestFormat = pick
                    chosenLogSpace = .appleLog
                }
            }

            // Pass 3: Any resolution supporting Apple Log 2 or Apple Log 1 at target FPS
            if bestFormat == nil {
                if colorProfile == .appleLog2, let log2 = appleLog2Space,
                   let pick = device.formats.first(where: {
                       $0.supportedColorSpaces.contains(log2) &&
                       $0.videoSupportedFrameRateRanges.contains { $0.minFrameRate <= targetFPS && targetFPS <= $0.maxFrameRate }
                   }) {
                    bestFormat = pick
                    chosenLogSpace = log2
                } else if let pick = device.formats.first(where: {
                    $0.supportedColorSpaces.contains(.appleLog) &&
                    $0.videoSupportedFrameRateRanges.contains { $0.minFrameRate <= targetFPS && targetFPS <= $0.maxFrameRate }
                }) {
                    bestFormat = pick
                    chosenLogSpace = .appleLog
                }
            }
        } else if colorProfile == .hdr10 {
            bestFormat = device.formats.filter { format in
                let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
                return dims.width == targetDims.width &&
                    dims.height == targetDims.height &&
                    format.supportedColorSpaces.contains(.HLG_BT2020) &&
                    format.videoSupportedFrameRateRanges.contains { $0.minFrameRate <= targetFPS && targetFPS <= $0.maxFrameRate }
            }.sorted { $0.videoFieldOfView > $1.videoFieldOfView }.first
        } else if colorProfile == .displayP3 {
            bestFormat = device.formats.filter { format in
                let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
                return dims.width == targetDims.width &&
                    dims.height == targetDims.height &&
                    format.supportedColorSpaces.contains(.P3_D65) &&
                    format.videoSupportedFrameRateRanges.contains { $0.minFrameRate <= targetFPS && targetFPS <= $0.maxFrameRate }
            }.sorted { $0.videoFieldOfView > $1.videoFieldOfView }.first
        }

        if bestFormat == nil {
            // Prefer fast hardware-binned 420v video formats (CRITICAL for 60fps zero-lag front camera on iPhone 17 Pro Max!)
            let isFastVideo420: (AVCaptureDevice.Format) -> Bool = { format in
                let sub = CMFormatDescriptionGetMediaSubType(format.formatDescription)
                return format.isVideoBinned && (
                    sub == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange ||
                    sub == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
                )
            }
            let exactDimMatches = device.formats.filter { format in
                let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
                return dims.width == targetDims.width && dims.height == targetDims.height &&
                    format.videoSupportedFrameRateRanges.contains { $0.minFrameRate <= targetFPS && targetFPS <= $0.maxFrameRate }
            }
            let hdMatches = device.formats.filter { format in
                let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
                return dims.width == 1920 && dims.height == 1080 &&
                    format.videoSupportedFrameRateRanges.contains { $0.minFrameRate <= targetFPS && targetFPS <= $0.maxFrameRate }
            }
            bestFormat = exactDimMatches.first(where: isFastVideo420)
                ?? exactDimMatches.first
                ?? hdMatches.first(where: isFastVideo420)
                ?? hdMatches.first
                ?? device.formats.first(where: {
                    $0.isVideoBinned && $0.videoSupportedFrameRateRanges.contains { $0.minFrameRate <= targetFPS && targetFPS <= $0.maxFrameRate }
                })
                ?? device.formats.first(where: {
                    $0.videoSupportedFrameRateRanges.contains { $0.minFrameRate <= targetFPS && targetFPS <= $0.maxFrameRate }
                })
        }

        do {
            self.session.beginConfiguration()
            self.session.sessionPreset = .inputPriority
            self.session.automaticallyConfiguresCaptureDeviceForWideColor = false

            try device.lockForConfiguration()
            if let format = bestFormat {
                device.activeFormat = format
            }
            let frameDuration = CMTime(value: 1, timescale: CMTimeScale(frameRate.rawValue))
            device.activeVideoMinFrameDuration = frameDuration
            device.activeVideoMaxFrameDuration = frameDuration

            var activatedHardwareLog = false
            var activatedLog2 = false

            if colorProfile.isAnyLog {
                if let logSpace = chosenLogSpace, device.activeFormat.supportedColorSpaces.contains(logSpace) {
                    device.activeColorSpace = logSpace
                    activatedHardwareLog = true
                    activatedLog2 = (appleLog2Space != nil && logSpace == appleLog2Space)
                } else {
                    device.activeColorSpace = .sRGB
                }
            } else if colorProfile == .hdr10 {
                if device.activeFormat.supportedColorSpaces.contains(.HLG_BT2020) {
                    device.activeColorSpace = .HLG_BT2020
                } else {
                    device.activeColorSpace = .sRGB
                }
            } else if colorProfile == .displayP3 {
                if device.activeFormat.supportedColorSpaces.contains(.P3_D65) {
                    device.activeColorSpace = .P3_D65
                } else {
                    device.activeColorSpace = .sRGB
                }
            } else {
                device.activeColorSpace = .sRGB
            }

            let minISOVal = device.activeFormat.minISO
            let maxISOVal = device.activeFormat.maxISO
            let maxDurationSec = CMTimeGetSeconds(device.activeFormat.maxExposureDuration)
            let minDurationSec = CMTimeGetSeconds(device.activeFormat.minExposureDuration)
            device.unlockForConfiguration()

            // CRITICAL: Request 10-bit 4:2:2 (x422) for ProRes when supported, else 10-bit 4:2:0 (x420) for Apple Log / HDR10
            let want10Bit = activatedHardwareLog || (colorProfile == .hdr10)
            let x422 = kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange
            let x420 = kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            let availFmts = self.videoOutput.availableVideoPixelFormatTypes
            if want10Bit && self.codec.isProRes && availFmts.contains(x422) {
                self.videoOutput.videoSettings = [
                    kCVPixelBufferPixelFormatTypeKey as String: x422
                ]
            } else if want10Bit && availFmts.contains(x420) {
                self.videoOutput.videoSettings = [
                    kCVPixelBufferPixelFormatTypeKey as String: x420
                ]
            } else {
                self.videoOutput.videoSettings = nil
            }

            self.applyVideoConnectionSettings()
            self.session.commitConfiguration()

            // Re-verify activeColorSpace + Auto Exposure brightness lift for Apple Log 2!
            do {
                try device.lockForConfiguration()
                if activatedHardwareLog, let logSpace = chosenLogSpace, device.activeColorSpace != logSpace {
                    if device.activeFormat.supportedColorSpaces.contains(logSpace) {
                        device.activeColorSpace = logSpace
                    }
                }
                if device.isLowLightBoostSupported {
                    device.automaticallyEnablesLowLightBoostWhenAvailable = true
                }
                if self.exposureMode == .auto {
                    if device.isExposureModeSupported(.continuousAutoExposure) {
                        device.exposureMode = .continuousAutoExposure
                    }
                    let targetBias = min(max(self.exposureBias, device.minExposureTargetBias), device.maxExposureTargetBias)
                    device.setExposureTargetBias(targetBias, completionHandler: nil)
                }
                device.unlockForConfiguration()
            } catch {}

            let finalIsLog = activatedHardwareLog && (device.activeColorSpace == chosenLogSpace)
            let finalIsLog2 = finalIsLog && activatedLog2

            DispatchQueue.main.async {
                if self.colorProfile.isAnyLog {
                    if finalIsLog {
                        self.isHardwareAppleLogActive = true
                        self.isLogModeEnabled = true
                        self.activeLogLabel = finalIsLog2 ? "LOG 2" : "LOG 1"
                        self.syncProcessorSnapshot()
                        self.showBanner(finalIsLog2 ? "Apple Log 2 (10-bit)" : "Apple Log (10-bit)")
                    } else {
                        self.isHardwareAppleLogActive = false
                        self.isLogModeEnabled = true
                        self.activeLogLabel = "CINE"
                        self.syncProcessorSnapshot()
                    }
                } else if self.colorProfile == .hdr10 {
                    self.isHardwareAppleLogActive = false
                    self.isLogModeEnabled = false
                    self.activeLogLabel = "HLG"
                    self.syncProcessorSnapshot()
                } else if self.colorProfile == .displayP3 {
                    self.isHardwareAppleLogActive = false
                    self.isLogModeEnabled = false
                    self.activeLogLabel = "P3"
                    self.syncProcessorSnapshot()
                } else {
                    self.isHardwareAppleLogActive = false
                    self.isLogModeEnabled = false
                    self.activeLogLabel = "709"
                    self.syncProcessorSnapshot()
                }
            }

            let minDenom = max(Double(frameRate.rawValue), min(1.0 / max(maxDurationSec, 0.0001), 60.0))
            let maxDenom = min(8000.0, max(1000.0, 1.0 / max(minDurationSec, 0.0001)))

            DispatchQueue.main.async {
                self.minISO = minISOVal
                self.maxISO = maxISOVal
                self.minShutterDenominator = minDenom
                self.maxShutterDenominator = maxDenom
                self.iso = min(max(self.iso, minISOVal), maxISOVal)
                self.shutterDenominator = min(max(self.shutterDenominator, minDenom), maxDenom)
            }
        } catch {
            self.session.commitConfiguration()
            showBanner("\(L10n.shared.t("msg_fmt_fail")) \(resolution.rawValue) \(frameRate.rawValue)fps")
        }
    }

    // MARK: - Exposure (Auto / 180° Shutter Priority / Manual)

    func setExposureMode(_ mode: ExposureModeOption) {
        exposureMode = mode
        if mode == .cinema180 {
            shutterDenominator = frameRate.cinemaShutterDenominator
            showBanner("\(L10n.shared.t("msg_180_auto")) 1/\(Int(shutterDenominator))")
        } else {
            needsNDFilterWarning = false
        }

        sessionQueue.async { [weak self] in
            guard let self, let device = self.activeDevice else { return }
            do {
                try device.lockForConfiguration()
                if mode == .auto {
                    if device.isExposureModeSupported(.continuousAutoExposure) {
                        device.exposureMode = .continuousAutoExposure
                    }
                    let targetBias = min(max(self.exposureBias, device.minExposureTargetBias), device.maxExposureTargetBias)
                    device.setExposureTargetBias(targetBias, completionHandler: nil)
                } else {
                    self.applyCustomExposureLocked(on: device)
                }
                device.unlockForConfiguration()
            } catch {}
        }
    }

    func setManualISO(_ newISO: Float) {
        exposureMode = .manual
        needsNDFilterWarning = false
        iso = newISO
        sessionQueue.async { [weak self] in
            guard let self, let device = self.activeDevice else { return }
            do {
                try device.lockForConfiguration()
                self.applyCustomExposureLocked(on: device)
                device.unlockForConfiguration()
            } catch {}
        }
    }

    func setManualShutter(denominator: Double) {
        exposureMode = .manual
        needsNDFilterWarning = false
        shutterDenominator = denominator
        sessionQueue.async { [weak self] in
            guard let self, let device = self.activeDevice else { return }
            do {
                try device.lockForConfiguration()
                self.applyCustomExposureLocked(on: device)
                device.unlockForConfiguration()
            } catch {}
        }
    }

    private func applyCustomExposureLocked(on device: AVCaptureDevice) {
        guard device.isExposureModeSupported(.custom) else { return }
        let clampedISO = min(max(iso, device.activeFormat.minISO), device.activeFormat.maxISO)
        let requestedSeconds = 1.0 / max(shutterDenominator, 1.0)
        let minSec = CMTimeGetSeconds(device.activeFormat.minExposureDuration)
        let maxSec = min(CMTimeGetSeconds(device.activeFormat.maxExposureDuration), 1.0 / Double(frameRate.rawValue))
        let clampedSec = min(max(requestedSeconds, minSec), max(minSec, maxSec))
        let duration = CMTimeMakeWithSeconds(clampedSec, preferredTimescale: 1_000_000)
        device.setExposureModeCustom(duration: duration, iso: clampedISO, completionHandler: nil)
    }

    // MARK: - White Balance

    func setAutoWhiteBalance(_ auto: Bool) {
        isAutoWhiteBalance = auto
        sessionQueue.async { [weak self] in
            guard let self, let device = self.activeDevice else { return }
            do {
                try device.lockForConfiguration()
                if auto {
                    if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                        device.whiteBalanceMode = .continuousAutoWhiteBalance
                    }
                } else {
                    self.applyCustomWhiteBalanceLocked(on: device)
                }
                device.unlockForConfiguration()
            } catch {}
        }
    }

    func setWhiteBalance(kelvin newKelvin: Float, tint newTint: Float? = nil) {
        isAutoWhiteBalance = false
        kelvin = newKelvin
        if let newTint { tint = newTint }
        sessionQueue.async { [weak self] in
            guard let self, let device = self.activeDevice else { return }
            do {
                try device.lockForConfiguration()
                self.applyCustomWhiteBalanceLocked(on: device)
                device.unlockForConfiguration()
            } catch {}
        }
    }

    private func applyCustomWhiteBalanceLocked(on device: AVCaptureDevice) {
        guard device.isWhiteBalanceModeSupported(.locked) else { return }
        let tempAndTint = AVCaptureDevice.WhiteBalanceTemperatureAndTintValues(temperature: kelvin, tint: tint)
        var gains = device.deviceWhiteBalanceGains(for: tempAndTint)
        let maxGain = device.maxWhiteBalanceGain
        gains.redGain = min(max(gains.redGain, 1.0), maxGain)
        gains.greenGain = min(max(gains.greenGain, 1.0), maxGain)
        gains.blueGain = min(max(gains.blueGain, 1.0), maxGain)
        device.setWhiteBalanceModeLocked(with: gains, completionHandler: nil)
    }

    // MARK: - Focus & Motorized Rack Focus A -> B

    func setAutoFocus(_ auto: Bool) {
        rackFocusTimer?.invalidate()
        isRackingFocus = false
        isAutoFocus = auto
        sessionQueue.async { [weak self] in
            guard let self, let device = self.activeDevice else { return }
            do {
                try device.lockForConfiguration()
                if auto {
                    if device.isFocusModeSupported(.continuousAutoFocus) {
                        device.focusMode = .continuousAutoFocus
                    }
                } else if device.isLockingFocusWithCustomLensPositionSupported {
                    device.setFocusModeLocked(lensPosition: min(max(self.lensPosition, 0.0), 1.0), completionHandler: nil)
                }
                device.unlockForConfiguration()
            } catch {}
        }
    }

    func setManualFocus(_ position: Float) {
        isAutoFocus = false
        lensPosition = position
        sessionQueue.async { [weak self] in
            guard let self, let device = self.activeDevice else { return }
            guard device.isLockingFocusWithCustomLensPositionSupported else { return }
            let clamped = min(max(position, 0.0), 1.0)
            do {
                try device.lockForConfiguration()
                device.setFocusModeLocked(lensPosition: clamped, completionHandler: nil)
                device.unlockForConfiguration()
            } catch {}
        }
    }

    func setFocusPointA() {
        focusPointA = lensPosition
        showBanner("\(L10n.shared.t("msg_focus_a")): \(Int(lensPosition * 100))%")
    }

    func setFocusPointB() {
        focusPointB = lensPosition
        showBanner("\(L10n.shared.t("msg_focus_b")): \(Int(lensPosition * 100))%")
    }

    func runRackFocus(toPointB: Bool) {
        guard let target = toPointB ? focusPointB : focusPointA else {
            showBanner(toPointB ? L10n.shared.t("msg_set_b_first") : L10n.shared.t("msg_set_a_first"))
            return
        }
        rackFocusTimer?.invalidate()
        isAutoFocus = false
        isRackingFocus = true

        let startPos = lensPosition
        let duration = rackFocusSpeed.rawValue
        let startTime = CACurrentMediaTime()

        rackFocusTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            let elapsed = CACurrentMediaTime() - startTime
            let progress = min(1.0, elapsed / duration)
            let eased = progress * progress * (3.0 - 2.0 * progress)
            let current = startPos + (target - startPos) * Float(eased)
            self.setManualFocus(current)

            if progress >= 1.0 {
                timer.invalidate()
                self.isRackingFocus = false
            }
        }
    }

    func focusAt(devicePoint: CGPoint, viewPoint: CGPoint) {
        rackFocusTimer?.invalidate()
        isRackingFocus = false

        DispatchQueue.main.async {
            self.focusPointIndicator = viewPoint
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            if self?.focusPointIndicator == viewPoint {
                self?.focusPointIndicator = nil
            }
        }

        sessionQueue.async { [weak self] in
            guard let self, let device = self.activeDevice else { return }
            do {
                try device.lockForConfiguration()
                if device.isFocusPointOfInterestSupported && device.isFocusModeSupported(.autoFocus) {
                    device.focusPointOfInterest = devicePoint
                    device.focusMode = .autoFocus
                    DispatchQueue.main.async { self.isAutoFocus = true }
                }
                if self.exposureMode == .auto && device.isExposurePointOfInterestSupported && device.isExposureModeSupported(.continuousAutoExposure) {
                    device.exposurePointOfInterest = devicePoint
                    device.exposureMode = .continuousAutoExposure
                }
                device.unlockForConfiguration()
            } catch {}
        }
    }

    func toggleTorch() {
        sessionQueue.async { [weak self] in
            guard let self, let device = self.activeDevice, device.hasTorch else { return }
            do {
                try device.lockForConfiguration()
                let nextState = (device.torchMode == .off)
                device.torchMode = nextState ? .on : .off
                device.unlockForConfiguration()
                DispatchQueue.main.async { self.isTorchOn = nextState }
            } catch {}
        }
    }

    private func reapplyManualControls() {
        guard let device = activeDevice else { return }
        do {
            try device.lockForConfiguration()
            if exposureMode != .auto {
                applyCustomExposureLocked(on: device)
            }
            if !isAutoWhiteBalance {
                applyCustomWhiteBalanceLocked(on: device)
            }
            if !isAutoFocus && device.isLockingFocusWithCustomLensPositionSupported {
                device.setFocusModeLocked(lensPosition: min(max(lensPosition, 0.0), 1.0), completionHandler: nil)
            }
            device.unlockForConfiguration()
        } catch {}
    }

    // MARK: - Recording with True Pause / Resume & Markers

    func toggleRecording() {
        if isRecording {
            stopRecording()
        } else if countdownSecondsRemaining > 0 {
            cancelCountdown()
        } else if selfTimer != .off {
            startCountdown(seconds: selfTimer.rawValue)
        } else {
            startRecording()
        }
    }

    private func startCountdown(seconds: Int) {
        countdownTimer?.invalidate()
        countdownSecondsRemaining = seconds
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        countdownTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            if self.countdownSecondsRemaining > 1 {
                self.countdownSecondsRemaining -= 1
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            } else {
                timer.invalidate()
                self.countdownTimer = nil
                self.countdownSecondsRemaining = 0
                self.startRecording()
            }
        }
    }

    func cancelCountdown() {
        countdownTimer?.invalidate()
        countdownTimer = nil
        countdownSecondsRemaining = 0
    }

    func togglePauseRecording() {
        guard isRecording else { return }
        writerQueue.async { [weak self] in
            guard let self, self.isWritingActive else { return }
            if !self.isWritingPaused {
                self.isWritingPaused = true
                self.pauseStartPTS = self.lastVideoPTS
                DispatchQueue.main.async {
                    self.isPaused = true
                    self.showBanner(L10n.shared.t("msg_rec_paused"))
                }
            } else {
                self.isWritingPaused = false
                DispatchQueue.main.async {
                    self.isPaused = false
                    self.lastTickDate = Date()
                    self.showBanner(L10n.shared.t("msg_rec_resumed"))
                }
            }
        }
    }

    func toggleFavoriteCurrentTake() {
        currentTakeIsFavorite.toggle()
        showBanner(currentTakeIsFavorite ? L10n.shared.t("msg_take_fav") : L10n.shared.t("msg_take_unfav"))
    }

    func addMomentMarker() {
        guard isRecording else { return }
        currentTakeMarkers += 1
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        showBanner("\(L10n.shared.t("msg_marker")) #\(currentTakeMarkers) · \(telemetry.timecodeString)")
    }

    private func startRecording() {
        if recordBeepEnabled {
            AudioServicesPlaySystemSound(1113)
        }
        // Optional Pro Locks: Lock WB / Focus on Record
        if lockWBOnRecord && isAutoWhiteBalance {
            wasAutoWBBeforeRec = true
            setAutoWhiteBalance(false)
        } else {
            wasAutoWBBeforeRec = false
        }
        if lockFocusOnRecord && isAutoFocus {
            wasAutoFocusBeforeRec = true
            setAutoFocus(false)
        } else {
            wasAutoFocusBeforeRec = false
        }

        let outputURL = makeNewClipURL()
        let selectedCodec = codec
        let usesCineLog = isLogModeEnabled && !isHardwareAppleLogActive
        lutCacheLock.lock()
        let selectedCubeReady = (parsedCustomLUTs[selectedLook.id] != nil)
        lutCacheLock.unlock()
        let hasActiveLUT = isLUTEnabled && selectedLook.id != "none" && selectedCubeReady && lookIntensity > 0.01
        let hasColorPolish = abs(colorShadows) > 0.01 || abs(colorHighlights) > 0.01 || abs(colorSaturation - 1.0) > 0.01 || colorVignette > 0.01
        let burnsLUT = usesCineLog || isBloomEnabled || isHalationEnabled || isGrainEnabled || isVirtualAnamorphicEnabled || anamorphicStretch > 0.005 || printAmount > 0.005 || filmCompression > 0.005 || hasColorPolish || (recordLUTToClip && hasActiveLUT)
        let wantDualStream = dualStreamRecordEnabled && burnsLUT
        let rawCompanionURL: URL? = wantDualStream
            ? outputURL.deletingLastPathComponent().appendingPathComponent("\(outputURL.deletingPathExtension().lastPathComponent)_LOG.mov")
            : nil

        writerQueue.async { [weak self] in
            guard let self, !self.isWritingActive else { return }
            self.currentRecordingURL = outputURL
            self.currentRawRecordingURL = rawCompanionURL
            self.assetWriter = nil
            self.videoWriterInput = nil
            self.audioWriterInput = nil
            self.pixelBufferAdaptor = nil
            self.rawAssetWriter = nil
            self.rawVideoWriterInput = nil
            self.rawAudioWriterInput = nil
            self.rawPixelBufferAdaptor = nil
            self.hasStartedWritingSession = false
            self.isWritingPaused = false
            self.pauseStartPTS = nil
            self.totalPausedDuration = .zero
            self.lastVideoPTS = .zero
            self.pendingWriterCodec = selectedCodec
            self.writerBurnsLUT = burnsLUT
            self.writerDualStream = wantDualStream
            self.isWritingActive = true

            DispatchQueue.main.async {
                self.isRecording = true
                self.isPaused = false
                self.currentTakeIsFavorite = false
                self.currentTakeMarkers = 0
                self.recordedActiveSeconds = 0
                self.lastTickDate = Date()
                self.telemetry.timecodeString = "00:00:00:00"
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            }
        }
    }

    private func setupAssetWriterIfNeeded(width: Int, height: Int, sourcePixelFormat: OSType, startTime: CMTime) -> Bool {
        guard assetWriter == nil, let url = currentRecordingURL else { return assetWriter != nil }

        do {
            let writer = try AVAssetWriter(outputURL: url, fileType: .mov)

            var videoSettings: [String: Any] = [
                AVVideoCodecKey: pendingWriterCodec.avCodec,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height
            ]

            let is10BitSource = (sourcePixelFormat == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange ||
                                 sourcePixelFormat == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange ||
                                 sourcePixelFormat == kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange ||
                                 sourcePixelFormat == kCVPixelFormatType_422YpCbCr10BiPlanarFullRange)
            // Thermal-optimized 10-bit recording pipeline:
            // - Raw Log (!writerBurnsLUT): 100% zero-copy 10-bit hardware YUV HEVC Main10 (0% GPU!)
            // - Graded Rec.709 H.265: true 10-bit packed ARGB2101010LE (33 MB/frame = same cool thermal as 32BGRA, 1B colors!)
            // - Graded Rec.709 H.264: fast 32BGRA
            // - Graded ProRes 422 / HQ: full 16-bit half-float (64RGBAHalf) studio mastering
            let use16BitMetalTarget = writerBurnsLUT && pendingWriterCodec.isProRes
            let use10BitPackedTarget = writerBurnsLUT && pendingWriterCodec == .hevc

            // Explicit color tags matching active Color Space so Photos & DaVinci render exact contrast/gamma!
            if writerBurnsLUT {
                videoSettings[AVVideoColorPropertiesKey] = [
                    AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                    AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                    AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
                ]
            } else if colorProfile == .hdr10 {
                videoSettings[AVVideoColorPropertiesKey] = [
                    AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
                    AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_2100_HLG,
                    AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020
                ]
            } else if colorProfile.isAnyLog && isHardwareAppleLogActive {
                // Tag raw 10-bit Apple Log 2 / Log 1 with BT.2020 so ClipEditorView & DaVinci ALWAYS detect LOG 2!
                videoSettings[AVVideoColorPropertiesKey] = [
                    AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
                    AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                    AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020
                ]
            } else if colorProfile == .displayP3 {
                videoSettings[AVVideoColorPropertiesKey] = [
                    AVVideoColorPrimariesKey: AVVideoColorPrimaries_P3_D65,
                    AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                    AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
                ]
            }

            if !pendingWriterCodec.isProRes {
                let bitrate = (width >= 3000 || height >= 3000) ? videoBitrate.bitsPerSecond4K : videoBitrate.bitsPerSecond1080
                var compressionProps: [String: Any] = [
                    AVVideoAverageBitRateKey: bitrate,
                    AVVideoExpectedSourceFrameRateKey: frameRate.rawValue
                ]
                // True 10-bit HEVC Main10 for raw Apple Log 2/HLG AND 10-bit packed LUT-graded recordings!
                if pendingWriterCodec == .hevc && (use16BitMetalTarget || use10BitPackedTarget || (!writerBurnsLUT && is10BitSource)) {
                    compressionProps[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main10_AutoLevel as String
                }
                videoSettings[AVVideoCompressionPropertiesKey] = compressionProps
            }

            let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
            vInput.expectsMediaDataInRealTime = true
            configLock.lock()
            let recAngle = snapRotationAngle
            let recMirrored = snapIsMirrored
            let recRigFlip = snapRigFlip180
            configLock.unlock()
            var tx: CGAffineTransform
            switch recAngle {
            case 90:  tx = CGAffineTransform(rotationAngle: .pi / 2)
            case 180: tx = CGAffineTransform(rotationAngle: .pi)
            case 270: tx = CGAffineTransform(rotationAngle: -.pi / 2)
            default:  tx = .identity
            }
            if recRigFlip {
                tx = tx.rotated(by: .pi)
            }
            if recMirrored {
                tx = tx.scaledBy(x: -1.0, y: 1.0)
            }
            vInput.transform = tx

            let pixelFormat: OSType = writerBurnsLUT
                ? (use16BitMetalTarget ? kCVPixelFormatType_64RGBAHalf : (use10BitPackedTarget ? kCVPixelFormatType_ARGB2101010LEPacked : kCVPixelFormatType_32BGRA))
                : sourcePixelFormat
            let sourceAttrs: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: pixelFormat,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferMetalCompatibilityKey as String: true,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:]
            ]
            let adaptor = AVAssetWriterInputPixelBufferAdaptor(
                assetWriterInput: vInput,
                sourcePixelBufferAttributes: sourceAttrs
            )

            if writer.canAdd(vInput) {
                writer.add(vInput)
            }

            let sr = audioSampleRate.rawValue
            let ch = audioChannels.rawValue
            let audioSettings: [String: Any]
            if audioFormat == .pcm {
                audioSettings = [
                    AVFormatIDKey: kAudioFormatLinearPCM,
                    AVSampleRateKey: sr,
                    AVNumberOfChannelsKey: ch,
                    AVLinearPCMBitDepthKey: 24,
                    AVLinearPCMIsFloatKey: false,
                    AVLinearPCMIsBigEndianKey: false,
                    AVLinearPCMIsNonInterleaved: false
                ]
            } else {
                audioSettings = [
                    AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVNumberOfChannelsKey: ch,
                    AVSampleRateKey: sr,
                    AVEncoderBitRateKey: ch == 2 ? 320000 : 256000
                ]
            }
            let aInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            aInput.expectsMediaDataInRealTime = true
            if writer.canAdd(aInput) {
                writer.add(aInput)
            }

            guard writer.startWriting() else { return false }
            writer.startSession(atSourceTime: startTime)

            self.assetWriter = writer
            self.videoWriterInput = vInput
            self.audioWriterInput = aInput
            self.pixelBufferAdaptor = adaptor

            // Optional Dual-Stream REC: zero-copy clean 10-bit Log companion AVAssetWriter!
            if self.writerDualStream, let rawURL = self.currentRawRecordingURL {
                do {
                    let rawWriter = try AVAssetWriter(outputURL: rawURL, fileType: .mov)
                    var rawVideoSettings: [String: Any] = [
                        AVVideoCodecKey: pendingWriterCodec.avCodec,
                        AVVideoWidthKey: width,
                        AVVideoHeightKey: height
                    ]
                    if colorProfile == .hdr10 {
                        rawVideoSettings[AVVideoColorPropertiesKey] = [
                            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
                            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_2100_HLG,
                            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020
                        ]
                    } else if colorProfile.isAnyLog && isHardwareAppleLogActive {
                        rawVideoSettings[AVVideoColorPropertiesKey] = [
                            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
                            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020
                        ]
                    } else if colorProfile == .displayP3 {
                        rawVideoSettings[AVVideoColorPropertiesKey] = [
                            AVVideoColorPrimariesKey: AVVideoColorPrimaries_P3_D65,
                            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
                        ]
                    }
                    if !pendingWriterCodec.isProRes {
                        let bitrate = (width >= 3000 || height >= 3000) ? videoBitrate.bitsPerSecond4K : videoBitrate.bitsPerSecond1080
                        var comp: [String: Any] = [
                            AVVideoAverageBitRateKey: bitrate,
                            AVVideoExpectedSourceFrameRateKey: frameRate.rawValue
                        ]
                        if pendingWriterCodec == .hevc && is10BitSource {
                            comp[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main10_AutoLevel as String
                        }
                        rawVideoSettings[AVVideoCompressionPropertiesKey] = comp
                    }
                    let rawVInput = AVAssetWriterInput(mediaType: .video, outputSettings: rawVideoSettings)
                    rawVInput.expectsMediaDataInRealTime = true
                    rawVInput.transform = tx
                    let rawAdaptor = AVAssetWriterInputPixelBufferAdaptor(
                        assetWriterInput: rawVInput,
                        sourcePixelBufferAttributes: [
                            kCVPixelBufferPixelFormatTypeKey as String: sourcePixelFormat,
                            kCVPixelBufferWidthKey as String: width,
                            kCVPixelBufferHeightKey as String: height,
                            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
                        ]
                    )
                    if rawWriter.canAdd(rawVInput) { rawWriter.add(rawVInput) }
                    let rawAInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
                    rawAInput.expectsMediaDataInRealTime = true
                    if rawWriter.canAdd(rawAInput) { rawWriter.add(rawAInput) }
                    if rawWriter.startWriting() {
                        rawWriter.startSession(atSourceTime: startTime)
                        self.rawAssetWriter = rawWriter
                        self.rawVideoWriterInput = rawVInput
                        self.rawAudioWriterInput = rawAInput
                        self.rawPixelBufferAdaptor = rawAdaptor
                    }
                } catch {
                    self.rawAssetWriter = nil
                }
            }

            self.hasStartedWritingSession = true
            return true
        } catch {
            return false
        }
    }

    private func stopRecording() {
        let fav = currentTakeIsFavorite
        let markers = currentTakeMarkers

        writerQueue.async { [weak self] in
            guard let self, self.isWritingActive else { return }
            self.isWritingActive = false
            self.isWritingPaused = false

            guard let writer = self.assetWriter, let url = self.currentRecordingURL, writer.status == .writing else {
                self.assetWriter = nil
                self.videoWriterInput = nil
                self.audioWriterInput = nil
                self.pixelBufferAdaptor = nil
                self.rawAssetWriter = nil
                self.rawVideoWriterInput = nil
                self.rawAudioWriterInput = nil
                self.rawPixelBufferAdaptor = nil
                self.currentRawRecordingURL = nil
                DispatchQueue.main.async {
                    if self.recordBeepEnabled {
                        AudioServicesPlaySystemSound(1114)
                    }
                    self.isRecording = false
                    self.isPaused = false
                    self.telemetry.timecodeString = "00:00:00:00"
                }
                return
            }

            // Drain any in-flight async GPU frames before marking AVAssetWriter finished!
            self.metalRecorder.drainPendingFrames()

            let rawWriter = self.rawAssetWriter
            let rawURL = self.currentRawRecordingURL

            self.videoWriterInput?.markAsFinished()
            self.audioWriterInput?.markAsFinished()
            self.rawVideoWriterInput?.markAsFinished()
            self.rawAudioWriterInput?.markAsFinished()

            let finishGroup = DispatchGroup()
            var mainStatus: AVAssetWriter.Status = .unknown
            var rawSavedURL: URL? = nil

            finishGroup.enter()
            writer.finishWriting {
                mainStatus = writer.status
                finishGroup.leave()
            }

            if let rawWriter, rawWriter.status == .writing, let rawURL {
                finishGroup.enter()
                rawWriter.finishWriting {
                    if rawWriter.status == .completed {
                        rawSavedURL = rawURL
                    }
                    finishGroup.leave()
                }
            }

            finishGroup.notify(queue: .main) { [weak self] in
                guard let self else { return }
                self.writerQueue.async {
                    self.assetWriter = nil
                    self.videoWriterInput = nil
                    self.audioWriterInput = nil
                    self.pixelBufferAdaptor = nil
                    self.rawAssetWriter = nil
                    self.rawVideoWriterInput = nil
                    self.rawAudioWriterInput = nil
                    self.rawPixelBufferAdaptor = nil
                    self.currentRawRecordingURL = nil
                }

                if self.recordBeepEnabled {
                    AudioServicesPlaySystemSound(1114)
                }
                self.isRecording = false
                self.isPaused = false
                self.telemetry.timecodeString = "00:00:00:00"
                if self.wasAutoWBBeforeRec {
                    self.wasAutoWBBeforeRec = false
                    self.setAutoWhiteBalance(true)
                }
                if self.wasAutoFocusBeforeRec {
                    self.wasAutoFocusBeforeRec = false
                    self.setAutoFocus(true)
                }
                UIImpactFeedbackGenerator(style: .light).impactOccurred()

                guard mainStatus == .completed else {
                    if let rawSavedURL {
                        try? FileManager.default.removeItem(at: rawSavedURL)
                    }
                    self.showBanner(L10n.shared.t("msg_save_error"))
                    return
                }

                if fav { self.setClipFavorite(fileName: url.lastPathComponent, isFavorite: true) }
                if markers > 0 { self.setClipMarkers(fileName: url.lastPathComponent, count: markers) }
                self.slateTake += 1

                self.loadSavedClips()
                self.updateBatteryAndStorage()

                let isDual = (rawSavedURL != nil)
                let savedMsg = isDual ? L10n.shared.t("msg_saved_dual") : L10n.shared.t("msg_saved_photos")

                if self.saveCopyToPhotos {
                    PHPhotoLibrary.requestAuthorization(for: .addOnly) { authStatus in
                        guard authStatus == .authorized || authStatus == .limited else {
                            DispatchQueue.main.async {
                                self.showBanner(isDual ? L10n.shared.t("msg_saved_dual") : L10n.shared.t("msg_saved_media"))
                            }
                            return
                        }
                        PHPhotoLibrary.shared().performChanges({
                            PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
                            if let rawSavedURL {
                                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: rawSavedURL)
                            }
                        }) { success, _ in
                            DispatchQueue.main.async {
                                if success {
                                    self.showBanner(savedMsg, isClipSaved: true)
                                } else {
                                    self.showBanner(L10n.shared.t("msg_saved_media"), isClipSaved: true)
                                }
                            }
                        }
                    }
                } else {
                    self.showBanner(isDual ? L10n.shared.t("msg_saved_dual") : (self.externalStorageName != nil ? L10n.shared.t("msg_saved_ssd") : L10n.shared.t("msg_saved_media")), isClipSaved: true)
                }
            }
        }
    }

    // MARK: - Live Sample Buffer Processing (Zero-Latency Pipeline)

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        if output === videoOutput {
            handleVideoSampleBuffer(sampleBuffer)
        } else if output === audioOutput {
            handleAudioSampleBuffer(sampleBuffer)
        }
    }

    private func handleVideoSampleBuffer(_ sampleBuffer: CMSampleBuffer) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let rawPTS = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)

        // 1. Direct zero-copy Metal Shader preview on videoQueue (with optional Eco 30fps preview mode)
        frameCounter += 1
        configLock.lock()
        let holdUntil = lensSwitchHoldUntil
        if holdUntil > 0 && CFAbsoluteTimeGetCurrent() < holdUntil {
            configLock.unlock()
            return
        }
        let eco = snapEcoPreview
        let wantHistogram = snapHistogram
        let wantWaveform = snapWaveform
        let look = snapLook
        let lutOn = snapLUTEnabled
        let intensity = snapIntensity
        let bloom = snapBloom
        let bloomAmt = snapBloomIntensity
        let halation = snapHalation
        let halationAmt = snapHalationIntensity
        let grain = snapGrain
        let grainAmt = snapGrainIntensity
        let skinSmooth = snapSkinSmooth
        let skinAmt = snapSkinSmoothIntensity
        let rednessFix = snapRednessFix
        let rednessAmt = snapRednessFixIntensity
        let skinGuard = snapSkinGuard
        let skinGuardAmt = snapSkinGuardIntensity
        let bokehOn = snapBokeh
        let bokehAmt = snapBokehIntensity
        let anamorphicOn = snapVirtualAnamorphic
        let anamorphicAmt = snapVirtualAnamorphicIntensity
        let anamorphicTint = snapAnamorphicTint
        let anamorphicThresh = snapAnamorphicThreshold
        let anamorphicStretchNow = snapAnamorphicOptic
        let shadowDenoise = snapShadowDenoise
        let printFilmNow = snapPrintFilm
        let frontNow = snapFrontCamera
        let rotAngle = snapRotationAngle
        let mirroredNow = snapIsMirrored
        let rigFlipNow = snapRigFlip180
        let wantStill = pendingStillCapture
        if wantStill { pendingStillCapture = false }
        let shd = snapShadows
        let hlt = snapHighlights
        let sat = snapSaturation
        let vig = snapVignette
        let cube = snapCustomCube
        let cineLog = snapCineLog
        let hwAppleLog = snapHardwareAppleLog
        let recLUT = snapRecordLUT
        let activeFPS = snapFPS
        let currentSeed = frameCounter
        configLock.unlock()

        // Face Retouch AI disabled (0% CPU/GPU/ANE overhead)
        let currentFaceState = FaceRetouchState()

        // Cinema Bokeh: prefer glitch-free Apple hardware Depth Map when active, fallback to Vision only if hardware depth unavailable
        let thermalState = ProcessInfo.processInfo.thermalState
        let isHot = (thermalState == .serious || thermalState == .critical)
        let isWarm = (thermalState == .fair || isHot)
        depthStateLock.lock()
        let hwDepthOn = isHardwareDepthActive
        depthStateLock.unlock()
        if bokehOn && !hwDepthOn {
            let bokehStep = isHot ? 2 : 1
            bokehTracker.processIfNeeded(pixelBuffer: pixelBuffer, active: true, rotationAngle: rotAngle, frameStep: bokehStep)
        }
        let currentPersonMask = bokehOn ? currentBokehMaskState() : PersonMaskState()

        // Zero-Tracker GPU IIR Optical Anamorphic Engine: 0% jumping, 0% latency, 0% CPU locks on videoQueue!
        if wantStill {
            let stillBuf = pixelBuffer
            writerQueue.async { [weak self] in
                self?.saveStillFrameAsync(
                    sourceBuffer: stillBuf,
                    lookId: look.id,
                    applyLUT: lutOn && look.id != "none" && cube != nil && intensity > 0.01,
                    lutIntensity: intensity,
                    cube: cube,
                    isHardwareAppleLog: hwAppleLog,
                    cineLog: cineLog,
                    bloomEnabled: bloom,
                    bloomIntensity: bloomAmt,
                    halationEnabled: halation,
                    halationIntensity: halationAmt,
                    grainEnabled: grain,
                    grainIntensity: grainAmt,
                    skinSmoothEnabled: skinSmooth,
                    skinSmoothIntensity: skinAmt,
                    rednessFixEnabled: rednessFix,
                    rednessFixIntensity: rednessAmt,
                    skinGuardEnabled: skinGuard,
                    skinGuardIntensity: skinGuardAmt,
                    faceState: currentFaceState,
                    bokehEnabled: bokehOn,
                    bokehIntensity: bokehAmt,
                    virtualAnamorphicEnabled: anamorphicOn,
                    virtualAnamorphicIntensity: anamorphicAmt,
                    anamorphicStreakTintCode: anamorphicTint,
                    anamorphicThreshold: anamorphicThresh,
                    anamorphicStretch: anamorphicStretchNow,
                    shadowDenoiseStrength: shadowDenoise,
                    printFilm: printFilmNow,
                    personMaskState: currentPersonMask,
                    shadows: shd,
                    highlights: hlt,
                    saturation: sat,
                    vignette: vig,
                    frameSeed: currentSeed,
                    rotationAngle: rotAngle,
                    isMirrored: mirroredNow,
                    rigFlip180: rigFlipNow
                )
            }
        }

        // Adaptive Thermal & Recording Preview Throttle:
        // During 4K recording (at 60fps or with active FX) or when device warms up, throttle preview-only refresh
        // while keeping the recorded 4K video file at 100% full frame rate & full quality!
        let throttlePreview = eco || isHot || (isWritingActive && (activeFPS >= 60 || isWarm))
        if !throttlePreview || (frameCounter % 2 == 0) {
            self.previewRenderer?.renderPixelBufferOnBackground(pixelBuffer, engine: self)
        }

        if wantHistogram && !isHot && frameCounter % 6 == 0 {
            let bins = processor.computeFastHistogram(from: pixelBuffer)
            DispatchQueue.main.async { [weak self] in
                self?.telemetry.histogramBins = bins
            }
        }

        if wantWaveform && !isHot && frameCounter % 5 == 0 {
            let cols = computeFastLumaWaveform(from: pixelBuffer)
            DispatchQueue.main.async { [weak self] in
                self?.telemetry.waveformColumns = cols
            }
        }

        // 3. Write frame if actively recording (ZERO CoreImage overhead when idle!)
        guard isWritingActive else { return }

        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let pixelFmt = CVPixelBufferGetPixelFormatType(pixelBuffer)

        writerQueue.async { [weak self] in
            guard let self, self.isWritingActive else { return }
            if self.isWritingPaused { return }

            if let pausedAt = self.pauseStartPTS {
                let delta = CMTimeSubtract(rawPTS, pausedAt)
                if delta.isValid && CMTimeGetSeconds(delta) > 0 {
                    self.totalPausedDuration = CMTimeAdd(self.totalPausedDuration, delta)
                }
                self.pauseStartPTS = nil
            }

            let adjustedPTS = CMTimeSubtract(rawPTS, self.totalPausedDuration)
            self.lastVideoPTS = rawPTS

            if !self.hasStartedWritingSession {
                guard self.setupAssetWriterIfNeeded(width: width, height: height, sourcePixelFormat: pixelFmt, startTime: adjustedPTS) else { return }
            }

            guard let vInput = self.videoWriterInput,
                  let adaptor = self.pixelBufferAdaptor,
                  vInput.isReadyForMoreMediaData else { return }

            if self.writerBurnsLUT, let pool = adaptor.pixelBufferPool {
                var outBuffer: CVPixelBuffer?
                if CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &outBuffer) == kCVReturnSuccess,
                   let targetBuffer = outBuffer {
                    let shouldApplyLUT = recLUT && lutOn && look.id != "none" && cube != nil && intensity > 0.01
                    // Non-blocking async GPU Metal recording: zero CPU/GPU stall at 4K 60fps!
                    _ = self.metalRecorder.render(
                        sourceBuffer: pixelBuffer,
                        into: targetBuffer,
                        lookId: look.id,
                        applyLUT: shouldApplyLUT,
                        lutIntensity: intensity,
                        cube: cube,
                        isHardwareAppleLog: hwAppleLog,
                        cineLog: cineLog,
                        bloomEnabled: bloom,
                        bloomIntensity: bloomAmt,
                        halationEnabled: halation,
                        halationIntensity: halationAmt,
                        grainEnabled: grain,
                        grainIntensity: grainAmt,
                        skinSmoothEnabled: skinSmooth,
                        skinSmoothIntensity: skinAmt,
                        rednessFixEnabled: rednessFix,
                        rednessFixIntensity: rednessAmt,
                        skinGuardEnabled: skinGuard,
                        skinGuardIntensity: skinGuardAmt,
                        faceState: currentFaceState,
                        bokehEnabled: bokehOn,
                        bokehIntensity: bokehAmt,
                        virtualAnamorphicEnabled: anamorphicOn,
                        virtualAnamorphicIntensity: anamorphicAmt,
                        anamorphicStreakTintCode: anamorphicTint,
                        anamorphicThreshold: anamorphicThresh,
                        anamorphicStretch: anamorphicStretchNow,
                        shadowDenoiseStrength: shadowDenoise,
                        printFilm: printFilmNow,
                        personMaskState: currentPersonMask,
                        rotationAngle: rotAngle,
                        shadows: shd,
                        highlights: hlt,
                        saturation: sat,
                        vignette: vig,
                        frameSeed: currentSeed,
                        asyncCompletion: { [weak self] ok in
                            guard ok, let self else { return }
                            self.writerQueue.async {
                                guard self.isWritingActive,
                                      let activeVIn = self.videoWriterInput,
                                      let activeAdp = self.pixelBufferAdaptor,
                                      activeVIn.isReadyForMoreMediaData else { return }
                                activeAdp.append(targetBuffer, withPresentationTime: adjustedPTS)
                            }
                        }
                    )
                }
                // Dual-Stream REC: simultaneously write untouched zero-copy 10-bit Log frame!
                if let rawVIn = self.rawVideoWriterInput,
                   let rawAdp = self.rawPixelBufferAdaptor,
                   rawVIn.isReadyForMoreMediaData {
                    rawAdp.append(pixelBuffer, withPresentationTime: adjustedPTS)
                }
            } else {
                // Zero-copy direct YUV hardware encode
                adaptor.append(pixelBuffer, withPresentationTime: adjustedPTS)
            }
        }
    }

    private func handleAudioSampleBuffer(_ sampleBuffer: CMSampleBuffer) {
        // 0. Real-time PCM DSP Gain, 80 Hz Low-Cut Wind Filter & -3 dB Soft-Clipping Limiter (in-place when enabled!)
        configLock.lock()
        let gain = snapAudioGain
        let limiterOn = snapAudioLimiter
        let lowCutOn = snapAudioLowCut
        let voiceOn = snapStudioVoice
        configLock.unlock()
        if abs(gain - 1.0) > 0.02 || limiterOn || lowCutOn || voiceOn {
            applyAudioDSP(to: sampleBuffer, gain: gain, limiter: limiterOn, lowCut: lowCutOn, studioVoice: voiceOn)
        }

        // 1. Throttled audio VU meter (~12 Hz max, isolated inside LiveTelemetryStore)
        let now = CACurrentMediaTime()
        if now - lastAudioUITime >= 0.08 {
            lastAudioUITime = now
            if let level = computeAudioLevel(from: sampleBuffer) {
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.telemetry.audioLevelNormalized = self.telemetry.audioLevelNormalized * 0.5 + level * 0.5
                }
            }
        }

        // 2. Append audio to AssetWriter when recording
        guard isWritingActive else { return }
        writerQueue.async { [weak self] in
            guard let self,
                  self.isWritingActive,
                  !self.isWritingPaused,
                  self.hasStartedWritingSession,
                  self.pauseStartPTS == nil,
                  let aInput = self.audioWriterInput,
                  aInput.isReadyForMoreMediaData else { return }

            if self.totalPausedDuration == .zero {
                aInput.append(sampleBuffer)
                if let rawA = self.rawAudioWriterInput, rawA.isReadyForMoreMediaData {
                    rawA.append(sampleBuffer)
                }
            } else if let adjusted = self.offsetSampleBuffer(sampleBuffer, by: self.totalPausedDuration) {
                aInput.append(adjusted)
                if let rawA = self.rawAudioWriterInput, rawA.isReadyForMoreMediaData {
                    rawA.append(adjusted)
                }
            }
        }
    }

    private func applyAudioDSP(to sampleBuffer: CMSampleBuffer, gain: Float, limiter: Bool, lowCut: Bool, studioVoice: Bool) {
        guard let fmtDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(fmtDesc) else { return }
        let asbd = asbdPtr.pointee
        let isFloat32 = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0 && asbd.mBitsPerChannel == 32
        let isInt16 = (asbd.mFormatFlags & kAudioFormatFlagIsSignedInteger) != 0 && asbd.mBitsPerChannel == 16
        guard isFloat32 || isInt16 else { return }

        var blockBuffer: CMBlockBuffer?
        var audioBufferList = AudioBufferList()
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: &audioBufferList,
            bufferListSize: MemoryLayout<AudioBufferList>.size,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard status == noErr, let data = audioBufferList.mBuffers.mData else { return }
        let byteSize = Int(audioBufferList.mBuffers.mDataByteSize)
        let ceiling: Float = 0.707 // -3 dB soft-clip knee
        let sr = Float(max(asbd.mSampleRate, 16000.0))
        let rc: Float = 1.0 / (2.0 * Float.pi * 80.0)
        let dt: Float = 1.0 / sr
        let hpfAlpha: Float = rc / (rc + dt)

        if isFloat32 {
            let sampleCount = byteSize / MemoryLayout<Float>.size
            guard sampleCount > 0 else { return }
            let samples = data.bindMemory(to: Float.self, capacity: sampleCount)
            for i in 0..<sampleCount {
                var v = samples[i]
                if lowCut {
                    let y = hpfAlpha * (hpfPrevOut + v - hpfPrevIn)
                    hpfPrevIn = v
                    hpfPrevOut = y
                    v = y
                }
                if studioVoice {
                    // Studio Clean Voice: 120 Hz room-rumble cut + gentle noise gate + crisp vocal presence lift
                    let vAlpha: Float = 0.982
                    let vy = vAlpha * (voiceHpfPrevOut + v - voiceHpfPrevIn)
                    voiceHpfPrevIn = v
                    voiceHpfPrevOut = vy
                    // Subtle vocal presence emphasis (~2.5 kHz)
                    let crisp = vy + (vy - voicePrePrev) * 0.22
                    voicePrePrev = vy
                    // Smooth -46 dBFS noise gate so quiet background room hiss drops cleanly
                    let absV = abs(crisp)
                    voiceGateEnv = voiceGateEnv * 0.992 + absV * 0.008
                    let gateGain: Float = voiceGateEnv < 0.005 ? max(0.18, voiceGateEnv / 0.005) : 1.0
                    v = crisp * gateGain * 1.15
                }
                v *= gain
                if limiter {
                    if v > ceiling {
                        v = ceiling + (1.0 - ceiling) * tanhf((v - ceiling) / (1.0 - ceiling))
                    } else if v < -ceiling {
                        v = -ceiling - (1.0 - ceiling) * tanhf((-v - ceiling) / (1.0 - ceiling))
                    }
                }
                samples[i] = min(max(v, -1.0), 1.0)
            }
        } else {
            let sampleCount = byteSize / MemoryLayout<Int16>.size
            guard sampleCount > 0 else { return }
            let samples = data.bindMemory(to: Int16.self, capacity: sampleCount)
            let maxScale: Float = 32767.0
            for i in 0..<sampleCount {
                var v = Float(samples[i]) / maxScale
                if lowCut {
                    let y = hpfAlpha * (hpfPrevOut + v - hpfPrevIn)
                    hpfPrevIn = v
                    hpfPrevOut = y
                    v = y
                }
                if studioVoice {
                    // Studio Clean Voice: 120 Hz room-rumble cut + gentle noise gate + crisp vocal presence lift
                    let vAlpha: Float = 0.982
                    let vy = vAlpha * (voiceHpfPrevOut + v - voiceHpfPrevIn)
                    voiceHpfPrevIn = v
                    voiceHpfPrevOut = vy
                    // Subtle vocal presence emphasis (~2.5 kHz)
                    let crisp = vy + (vy - voicePrePrev) * 0.22
                    voicePrePrev = vy
                    // Smooth -46 dBFS noise gate so quiet background room hiss drops cleanly
                    let absV = abs(crisp)
                    voiceGateEnv = voiceGateEnv * 0.992 + absV * 0.008
                    let gateGain: Float = voiceGateEnv < 0.005 ? max(0.18, voiceGateEnv / 0.005) : 1.0
                    v = crisp * gateGain * 1.15
                }
                v *= gain
                if limiter {
                    if v > ceiling {
                        v = ceiling + (1.0 - ceiling) * tanhf((v - ceiling) / (1.0 - ceiling))
                    } else if v < -ceiling {
                        v = -ceiling - (1.0 - ceiling) * tanhf((-v - ceiling) / (1.0 - ceiling))
                    }
                }
                let clamped = min(max(v, -1.0), 1.0)
                samples[i] = Int16((clamped * maxScale).rounded())
            }
        }
    }

    private func saveStillFrameAsync(
        sourceBuffer: CVPixelBuffer,
        lookId: String,
        applyLUT: Bool,
        lutIntensity: Float,
        cube: ParsedCubeLUT?,
        isHardwareAppleLog: Bool,
        cineLog: Bool,
        bloomEnabled: Bool,
        bloomIntensity: Float,
        halationEnabled: Bool,
        halationIntensity: Float,
        grainEnabled: Bool,
        grainIntensity: Float,
        skinSmoothEnabled: Bool,
        skinSmoothIntensity: Float,
        rednessFixEnabled: Bool,
        rednessFixIntensity: Float,
        skinGuardEnabled: Bool,
        skinGuardIntensity: Float,
        faceState: FaceRetouchState,
        bokehEnabled: Bool,
        bokehIntensity: Float,
        virtualAnamorphicEnabled: Bool,
        virtualAnamorphicIntensity: Float,
        anamorphicStreakTintCode: UInt32,
        anamorphicThreshold: Float = 0.35,
        anamorphicStretch: Float = 0.0,
        shadowDenoiseStrength: Float,
        printFilm: PrintFilmUniforms,
        personMaskState: PersonMaskState,
        shadows: Float,
        highlights: Float,
        saturation: Float,
        vignette: Float,
        frameSeed: Int,
        rotationAngle: Int,
        isMirrored: Bool,
        rigFlip180: Bool
    ) {
        let w = CVPixelBufferGetWidth(sourceBuffer)
        let h = CVPixelBufferGetHeight(sourceBuffer)
        var targetOpt: CVPixelBuffer?
        let attrs: [String: Any] = [
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]
        guard CVPixelBufferCreate(kCFAllocatorDefault, w, h, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &targetOpt) == kCVReturnSuccess,
              let targetBuffer = targetOpt else { return }

        let ok = metalRecorder.render(
            sourceBuffer: sourceBuffer,
            into: targetBuffer,
            lookId: lookId,
            applyLUT: applyLUT,
            lutIntensity: lutIntensity,
            cube: cube,
            isHardwareAppleLog: isHardwareAppleLog,
            cineLog: cineLog,
            bloomEnabled: bloomEnabled,
            bloomIntensity: bloomIntensity,
            halationEnabled: halationEnabled,
            halationIntensity: halationIntensity,
            grainEnabled: grainEnabled,
            grainIntensity: grainIntensity,
            skinSmoothEnabled: skinSmoothEnabled,
            skinSmoothIntensity: skinSmoothIntensity,
            rednessFixEnabled: rednessFixEnabled,
            rednessFixIntensity: rednessFixIntensity,
            skinGuardEnabled: skinGuardEnabled,
            skinGuardIntensity: skinGuardIntensity,
            faceState: faceState,
            bokehEnabled: bokehEnabled,
            bokehIntensity: bokehIntensity,
            virtualAnamorphicEnabled: virtualAnamorphicEnabled,
            virtualAnamorphicIntensity: virtualAnamorphicIntensity,
            anamorphicStreakTintCode: anamorphicStreakTintCode,
            anamorphicThreshold: anamorphicThreshold,
            anamorphicStretch: anamorphicStretch,
            shadowDenoiseStrength: shadowDenoiseStrength,
            printFilm: printFilm,
            personMaskState: personMaskState,
            rotationAngle: rotationAngle,
            shadows: shadows,
            highlights: highlights,
            saturation: saturation,
            vignette: vignette,
            frameSeed: frameSeed
        )
        guard ok else { return }

        let effectiveAngle = (rotationAngle + (rigFlip180 ? 180 : 0)) % 360
        let uiOrient: UIImage.Orientation
        switch effectiveAngle {
        case 90:  uiOrient = isMirrored ? .leftMirrored : .right
        case 180: uiOrient = isMirrored ? .downMirrored : .down
        case 270: uiOrient = isMirrored ? .rightMirrored : .left
        default:  uiOrient = isMirrored ? .upMirrored : .up
        }

        let ci = CIImage(cvPixelBuffer: targetBuffer)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self, let cg = self.stillCIContext.createCGImage(ci, from: ci.extent) else { return }
            let img = UIImage(cgImage: cg, scale: 1.0, orientation: uiOrient)
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
                guard status == .authorized || status == .limited else {
                    self.showBanner(L10n.shared.t("msg_no_photo_access"))
                    return
                }
                PHPhotoLibrary.shared().performChanges({
                    PHAssetChangeRequest.creationRequestForAsset(from: img)
                }) { success, _ in
                    if success { self.showBanner(L10n.shared.t("msg_still_saved")) }
                }
            }
        }
    }

    /// Ultra-fast 48-column Luma Waveform from raw Y-plane (0.15ms CPU, zero GPU stall!)
    private func computeFastLumaWaveform(from pixelBuffer: CVPixelBuffer) -> [SIMD3<Float>] {
        let colCount = 48
        var result = Array(repeating: SIMD3<Float>(0.1, 0.3, 0.5), count: colCount)
        guard CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess else { return result }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        guard let base = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0) else { return result }
        let w = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
        let h = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
        let bpr = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
        guard w > colCount, h > 16 else { return result }

        let fmt = CVPixelBufferGetPixelFormatType(pixelBuffer)
        let is10Bit = (fmt == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange ||
                       fmt == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange ||
                       fmt == kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange ||
                       fmt == kCVPixelFormatType_422YpCbCr10BiPlanarFullRange)
        let rowStep = max(1, h / 24)

        for c in 0..<colCount {
            let x = (c * w) / colCount
            var minV: Float = 1.0
            var maxV: Float = 0.0
            var sumV: Float = 0.0
            var n: Float = 0
            for y in stride(from: 0, to: h, by: rowStep) {
                let norm: Float
                if is10Bit {
                    let rowPtr = base.advanced(by: y * bpr).assumingMemoryBound(to: UInt16.self)
                    norm = Float(rowPtr[x]) / 65535.0
                } else {
                    let rowPtr = base.advanced(by: y * bpr).assumingMemoryBound(to: UInt8.self)
                    norm = Float(rowPtr[x]) / 255.0
                }
                if norm < minV { minV = norm }
                if norm > maxV { maxV = norm }
                sumV += norm
                n += 1
            }
            if n > 0 {
                result[c] = SIMD3<Float>(minV, sumV / n, maxV)
            }
        }
        return result
    }

    private func offsetSampleBuffer(_ sampleBuffer: CMSampleBuffer, by offset: CMTime) -> CMSampleBuffer? {
        var count: CMItemCount = 0
        CMSampleBufferGetSampleTimingInfoArray(sampleBuffer, entryCount: 0, arrayToFill: nil, entriesNeededOut: &count)
        guard count > 0 else { return nil }

        var timingInfo = [CMSampleTimingInfo](repeating: CMSampleTimingInfo(), count: count)
        CMSampleBufferGetSampleTimingInfoArray(sampleBuffer, entryCount: count, arrayToFill: &timingInfo, entriesNeededOut: &count)

        for i in 0..<count {
            timingInfo[i].decodeTimeStamp = CMTimeSubtract(timingInfo[i].decodeTimeStamp, offset)
            timingInfo[i].presentationTimeStamp = CMTimeSubtract(timingInfo[i].presentationTimeStamp, offset)
        }

        var outBuffer: CMSampleBuffer?
        let status = CMSampleBufferCreateCopyWithNewTiming(
            allocator: kCFAllocatorDefault,
            sampleBuffer: sampleBuffer,
            sampleTimingEntryCount: count,
            sampleTimingArray: &timingInfo,
            sampleBufferOut: &outBuffer
        )
        return status == noErr ? outBuffer : nil
    }

    private func computeAudioLevel(from sampleBuffer: CMSampleBuffer) -> Float? {
        guard let fmtDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(fmtDesc) else { return nil }
        let asbd = asbdPtr.pointee
        let isFloat32 = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0 && asbd.mBitsPerChannel == 32

        var blockBuffer: CMBlockBuffer?
        var audioBufferList = AudioBufferList()
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: &audioBufferList,
            bufferListSize: MemoryLayout<AudioBufferList>.size,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard status == noErr, let data = audioBufferList.mBuffers.mData else { return nil }
        let byteSize = Int(audioBufferList.mBuffers.mDataByteSize)

        var sumSquares: Double = 0
        var n = 0
        if isFloat32 {
            let sampleCount = byteSize / MemoryLayout<Float>.size
            guard sampleCount > 0 else { return nil }
            let samples = data.bindMemory(to: Float.self, capacity: sampleCount)
            let step = max(1, sampleCount / 128)
            for i in stride(from: 0, to: sampleCount, by: step) {
                let v = Double(samples[i])
                sumSquares += v * v
                n += 1
            }
        } else {
            let sampleCount = byteSize / MemoryLayout<Int16>.size
            guard sampleCount > 0 else { return nil }
            let samples = data.bindMemory(to: Int16.self, capacity: sampleCount)
            let step = max(1, sampleCount / 128)
            for i in stride(from: 0, to: sampleCount, by: step) {
                let v = Double(samples[i]) / Double(Int16.max)
                sumSquares += v * v
                n += 1
            }
        }
        guard n > 0 else { return nil }
        let rms = sqrt(sumSquares / Double(n))
        let db = 20.0 * log10(max(rms, 0.00001))
        return Float(max(0.0, min(1.0, (db + 55.0) / 55.0)))
    }

    // MARK: - Telemetry, Smooth 180° Auto-ISO, Battery & Storage

    private func startTelemetryTimer() {
        telemetryTimer?.invalidate()
        telemetryTimer = Timer.scheduledTimer(withTimeInterval: 0.125, repeats: true) { [weak self] _ in
            self?.updateTelemetry()
        }
    }

    private func updateTelemetry() {
        telemetryTickCount += 1

        // 1. Live Timecode (Clip duration OR Time of Day — isolated in LiveTelemetryStore)
        if timecodeMode == .timeOfDay {
            let comps = Calendar.current.dateComponents([.hour, .minute, .second, .nanosecond], from: Date())
            let h = comps.hour ?? 0
            let m = comps.minute ?? 0
            let s = comps.second ?? 0
            let f = Int((Double(comps.nanosecond ?? 0) / 1_000_000_000.0) * Double(frameRate.rawValue))
            telemetry.timecodeString = String(format: "%02d:%02d:%02d:%02d", h, m, s, f)
        } else if isRecording && !isPaused {
            let now = Date()
            if let last = lastTickDate {
                recordedActiveSeconds += now.timeIntervalSince(last)
            }
            lastTickDate = now
            let elapsed = recordedActiveSeconds
            let hours = Int(elapsed) / 3600
            let mins = (Int(elapsed) % 3600) / 60
            let secs = Int(elapsed) % 60
            let frames = Int((elapsed - floor(elapsed)) * Double(frameRate.rawValue))
            telemetry.timecodeString = String(format: "%02d:%02d:%02d:%02d", hours, mins, secs, frames)
            if clipLimit != .off && elapsed >= Double(clipLimit.rawValue * 60) {
                stopRecording()
                showBanner("\(L10n.shared.t("msg_clip_limit_hit")) (\(clipLimit.label))")
            }
        }

        // 2. Battery & storage every ~6 seconds
        if telemetryTickCount % 48 == 0 {
            updateBatteryAndStorage()
        }

        // 3. Only poll device exposure/WB/focus every ~500ms (2 Hz) and only publish if value actually changed!
        guard telemetryTickCount % 4 == 0, let device = activeDevice else { return }

        if exposureMode == .cinema180 {
            let offset = device.exposureTargetOffset
            if abs(offset) > 0.25 {
                let targetISO = iso * pow(2.0, -offset * 0.35)
                let clamped = min(max(targetISO, device.activeFormat.minISO), device.activeFormat.maxISO)
                if abs(clamped - iso) >= 3 {
                    iso = clamped
                }
                let needND = (clamped <= device.activeFormat.minISO * 1.05 && offset > 0.65)
                if needsNDFilterWarning != needND { needsNDFilterWarning = needND }
                sessionQueue.async { [weak self] in
                    guard let self, let dev = self.activeDevice else { return }
                    do {
                        try dev.lockForConfiguration()
                        self.applyCustomExposureLocked(on: dev)
                        dev.unlockForConfiguration()
                    } catch {}
                }
            } else if needsNDFilterWarning {
                needsNDFilterWarning = false
            }
        } else if exposureMode == .auto {
            let newISO = device.iso
            if abs(newISO - iso) >= 5 { iso = newISO }
            let sec = CMTimeGetSeconds(device.exposureDuration)
            if sec > 0 && sec.isFinite {
                let denom = max(1.0, (1.0 / sec).rounded())
                if abs(denom - shutterDenominator) >= 2 { shutterDenominator = denom }
            }
            if needsNDFilterWarning { needsNDFilterWarning = false }
        }

        if isAutoWhiteBalance {
            let gains = device.deviceWhiteBalanceGains
            let maxGain = device.maxWhiteBalanceGain
            if gains.redGain >= 1.0 && gains.redGain <= maxGain &&
               gains.greenGain >= 1.0 && gains.greenGain <= maxGain &&
               gains.blueGain >= 1.0 && gains.blueGain <= maxGain {
                let tt = device.temperatureAndTintValues(for: gains)
                let k = min(max(tt.temperature, 2000), 10000)
                if abs(k - kelvin) >= 60 { kelvin = k }
                let t = min(max(tt.tint, -100), 100)
                if abs(t - tint) >= 2 { tint = t }
            }
        }

        if isAutoFocus {
            let lp = device.lensPosition
            if abs(lp - lensPosition) >= 0.02 { lensPosition = lp }
        }
    }

    private func updateBatteryAndStorage() {
        let level = UIDevice.current.batteryLevel
        let pct = level >= 0 ? Int((level * 100).rounded()) : 100
        if batteryPercent != pct { batteryPercent = pct }

        // Monitor thermal state so user gets early warning during long 4K 60fps shoots
        let therm = ProcessInfo.processInfo.thermalState
        let hot = (therm == .serious || therm == .critical)
        if isThermalWarning != hot {
            isThermalWarning = hot
            if hot { showBanner(L10n.shared.t("msg_thermal_warn")) }
        }

        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        if let values = try? docs.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let freeBytes = values.volumeAvailableCapacityForImportantUsage {
            let gb = Int(Double(freeBytes) / 1_000_000_000.0)
            let gbText = "\(max(0, gb))GB"
            if freeStorageGBText != gbText { freeStorageGBText = gbText }
            // Hard disk-full protection (<500 MB) so active clip is safely saved before disk runs out!
            if isRecording && freeBytes < 500_000_000 {
                stopRecording()
                showBanner(L10n.shared.t("msg_disk_full"))
            } else if lowStorageWarning && gb < 5 {
                showBanner("\(L10n.shared.t("msg_low_space")): \(max(0, gb)) GB")
            }

            let bytesPerSec: Double
            if codec.isProRes {
                bytesPerSec = (resolution == .uhd4k) ? codec.estimatedBytesPerSecond4K : (codec.estimatedBytesPerSecond4K * 0.4)
            } else {
                let bps = (resolution == .uhd4k) ? videoBitrate.bitsPerSecond4K : videoBitrate.bitsPerSecond1080
                bytesPerSec = max(1_000_000, Double(bps) / 8.0)
            }
            let seconds = Double(freeBytes) / bytesPerSec
            let mins = Int(seconds / 60)
            let text = mins >= 60 ? "\(mins / 60)h \(mins % 60)m" : "\(max(0, mins))m"
            if remainingTimeText != text { remainingTimeText = text }
        }
    }

    // MARK: - Storage & Clips Metadata

    private var clipsDirectory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("Clips", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private var lutsDirectory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("LUTs", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private func makeNewClipURL() -> URL {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        let reelPrefix = String(format: "%@%03d_S%02d_T%02d", cameraID, reelNumber, slateScene, slateTake)
        let fileName = "\(reelPrefix)_KINO_\(formatter.string(from: Date())).mov"
        if let extDir = externalStorageURL {
            return extDir.appendingPathComponent(fileName)
        }
        return clipsDirectory.appendingPathComponent(fileName)
    }

    func toggleClipFavorite(_ clip: RecordedClip) {
        setClipFavorite(fileName: clip.fileName, isFavorite: !clip.isFavorite)
        loadSavedClips()
    }

    private func setClipFavorite(fileName: String, isFavorite: Bool) {
        var set = Set(UserDefaults.standard.stringArray(forKey: favoritesKey) ?? [])
        if isFavorite { set.insert(fileName) } else { set.remove(fileName) }
        UserDefaults.standard.set(Array(set), forKey: favoritesKey)
    }

    private func setClipMarkers(fileName: String, count: Int) {
        var dict = (UserDefaults.standard.dictionary(forKey: markersKey) as? [String: Int]) ?? [:]
        dict[fileName] = count
        UserDefaults.standard.set(dict, forKey: markersKey)
    }

    func loadSavedClips() {
        let dir = clipsDirectory
        let favSet = Set(UserDefaults.standard.stringArray(forKey: favoritesKey) ?? [])
        let markerDict = (UserDefaults.standard.dictionary(forKey: markersKey) as? [String: Int]) ?? [:]

        Task.detached { [weak self] in
            let fm = FileManager.default
            guard let urls = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.creationDateKey, .fileSizeKey],
                options: [.skipsHiddenFiles]
            ) else { return }

            let movURLs = urls.filter { $0.pathExtension.lowercased() == "mov" || $0.pathExtension.lowercased() == "mp4" }
            var loaded: [RecordedClip] = []

            for url in movURLs {
                let values = try? url.resourceValues(forKeys: [.creationDateKey, .fileSizeKey])
                let created = values?.creationDate ?? Date()
                let size = Int64(values?.fileSize ?? 0)
                let asset = AVURLAsset(url: url)
                let durationTime = try? await asset.load(.duration)
                let durationSec = durationTime.map { CMTimeGetSeconds($0) } ?? 0
                let name = url.lastPathComponent
                var metaBadge = ""
                if let tracks = try? await asset.loadTracks(withMediaType: .video), let vt = tracks.first {
                    let nat = (try? await vt.load(.naturalSize)) ?? .zero
                    let fps = (try? await vt.load(.nominalFrameRate)) ?? 0
                    let longEdge = max(nat.width, nat.height)
                    let resStr = longEdge >= 3000 ? "4K" : (longEdge >= 1800 ? "1080p" : "\(Int(longEdge))p")
                    let fpsStr = fps > 0 ? "\(Int(fps.rounded()))fps" : ""
                    metaBadge = fpsStr.isEmpty ? resStr : "\(resStr) · \(fpsStr)"
                }

                loaded.append(RecordedClip(
                    id: name,
                    url: url,
                    fileName: name,
                    createdAt: created,
                    durationSeconds: durationSec.isFinite ? durationSec : 0,
                    fileSizeBytes: size,
                    isFavorite: favSet.contains(name),
                    markerCount: markerDict[name] ?? 0,
                    metadataBadge: metaBadge
                ))
            }

            loaded.sort { $0.createdAt > $1.createdAt }
            var newestThumb: UIImage?
            if let newest = loaded.first {
                let asset = AVURLAsset(url: newest.url)
                let gen = AVAssetImageGenerator(asset: asset)
                gen.appliesPreferredTrackTransform = true
                gen.maximumSize = CGSize(width: 160, height: 160)
                if let cg = try? await gen.image(at: .zero).image {
                    newestThumb = UIImage(cgImage: cg)
                }
            }

            let finalThumb = newestThumb
            await MainActor.run {
                self?.savedClips = loaded
                self?.lastSavedClip = loaded.first
                self?.lastClipThumbnail = finalThumb
            }
        }
    }

    func parsedCube(for look: CinemaLook) -> ParsedCubeLUT? {
        guard look.id != "none" else { return nil }
        lutCacheLock.lock()
        let cached = parsedCustomLUTs[look.id]
        lutCacheLock.unlock()
        if let cached { return cached }
        if let url = look.cubeURL, let parsed = CubeLUTParser.parse(url: url) {
            lutCacheLock.lock()
            self.parsedCustomLUTs[look.id] = parsed
            lutCacheLock.unlock()
            return parsed
        }
        return nil
    }

    func clipsDirectoryURL() -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let dir = docs.appendingPathComponent("CineClips", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func deleteClip(_ clip: RecordedClip) {
        try? FileManager.default.removeItem(at: clip.url)
        // Also clean up companion _LOG.mov if Dual-Stream was used
        let base = clip.url.deletingPathExtension().lastPathComponent
        let logURL = clip.url.deletingLastPathComponent().appendingPathComponent("\(base)_LOG.mov")
        if FileManager.default.fileExists(atPath: logURL.path) {
            try? FileManager.default.removeItem(at: logURL)
        }
        setClipFavorite(fileName: clip.fileName, isFavorite: false)
        DispatchQueue.main.async {
            self.savedClips.removeAll { $0.id == clip.id }
        }
        loadSavedClips()
        updateBatteryAndStorage()
    }

    func showBanner(_ message: String, isClipSaved: Bool = false) {
        DispatchQueue.main.async {
            self.lastBannerIsClipSaved = isClipSaved
            self.statusBanner = message
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) { [weak self] in
                if self?.statusBanner == message {
                    self?.statusBanner = nil
                    self?.lastBannerIsClipSaved = false
                }
            }
        }
    }
}
