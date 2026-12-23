import Foundation
import CoreGraphics
import AVFoundation

enum AppTab: String, CaseIterable, Identifiable {
    case camera = "Камера"
    case media = "Медиа"
    case settings = "Настройки"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .camera: return "camera.aperture"
        case .media: return "play.rectangle.on.rectangle"
        case .settings: return "gearshape"
        }
    }
}

enum VideoResolution: String, CaseIterable, Identifiable {
    case hd1080 = "1080p"
    case uhd4k = "4K"

    var id: String { rawValue }

    var dimensions: (width: Int32, height: Int32) {
        switch self {
        case .hd1080: return (1920, 1080)
        case .uhd4k: return (3840, 2160)
        }
    }
}

enum FrameRateOption: Int, CaseIterable, Identifiable {
    case fps24 = 24
    case fps25 = 25
    case fps30 = 30
    case fps48 = 48
    case fps50 = 50
    case fps60 = 60
    case fps120 = 120

    var id: Int { rawValue }
    var label: String { "\(rawValue)" }

    var cinemaShutterDenominator: Double {
        Double(rawValue * 2)
    }
}

enum VideoCodecOption: String, CaseIterable, Identifiable {
    case hevc = "H.265"
    case h264 = "H.264"
    case proResProxy = "ProRes Proxy"
    case proResLT = "ProRes LT"
    case proRes = "ProRes 422"
    case proResHQ = "ProRes HQ"

    var id: String { rawValue }

    var isProRes: Bool {
        switch self {
        case .proResProxy, .proResLT, .proRes, .proResHQ: return true
        default: return false
        }
    }

    var avCodec: AVVideoCodecType {
        switch self {
        case .hevc: return .hevc
        case .h264: return .h264
        case .proResProxy: return .proRes422Proxy
        case .proResLT: return .proRes422LT
        case .proRes: return .proRes422
        case .proResHQ: return .proRes422HQ
        }
    }

    var estimatedBytesPerSecond4K: Double {
        switch self {
        case .hevc: return 10_500_000
        case .h264: return 14_000_000
        case .proResProxy: return 45_000_000
        case .proResLT: return 100_000_000
        case .proRes: return 145_000_000
        case .proResHQ: return 220_000_000
        }
    }
}

enum ColorProfileOption: String, CaseIterable, Identifiable {
    case appleLog2 = "Apple Log 2"
    case appleLog = "Apple Log"
    case hdr10 = "Rec.2020 HLG"
    case displayP3 = "Display P3"
    case rec709 = "Rec.709"

    var id: String { rawValue }

    var isAnyLog: Bool {
        self == .appleLog2 || self == .appleLog
    }

    var shortBadge: String {
        switch self {
        case .appleLog2: return "LOG 2"
        case .appleLog: return "LOG 1"
        case .hdr10: return "HLG"
        case .displayP3: return "P3"
        case .rec709: return "709"
        }
    }
}

enum ExposureModeOption: String, CaseIterable, Identifiable {
    case auto = "AUTO"
    case cinema180 = "180°"
    case manual = "MANUAL"

    var id: String { rawValue }

    var localizedTitle: String {
        switch self {
        case .auto: return "AUTO"
        case .cinema180: return "180°"
        case .manual: return L10n.shared.t("mode_manual")
        }
    }
}

enum AspectGuide: String, CaseIterable, Identifiable {
    case none = "off"
    case cinema239 = "2.39:1"
    case widescreen169 = "16:9"
    case vertical916 = "9:16"
    case square11 = "1:1"

    var id: String { rawValue }

    var localizedTitle: String {
        self == .none ? L10n.shared.t("off") : rawValue
    }

    var aspectRatio: CGFloat? {
        switch self {
        case .none: return nil
        case .cinema239: return 2.39
        case .widescreen169: return 16.0 / 9.0
        case .vertical916: return 9.0 / 16.0
        case .square11: return 1.0
        }
    }

    var showsReelsSafeZones: Bool {
        self == .vertical916
    }
}

enum GridStyle: String, CaseIterable, Identifiable {
    case off = "off"
    case thirds = "thirds"
    case crosshair = "center"

    var id: String { rawValue }

    var localizedTitle: String {
        switch self {
        case .off: return L10n.shared.t("off")
        case .thirds: return L10n.shared.t("grid_thirds")
        case .crosshair: return L10n.shared.t("grid_center")
        }
    }
}

enum ActiveControl: String, Identifiable {
    case looks
    case fx
    case color
    case fps
    case shutter
    case iso
    case whiteBalance
    case tint
    case ev
    case focus

    var id: String { rawValue }
}

enum AnamorphicStreakTint: UInt32, CaseIterable, Identifiable {
    case gold = 0
    case blue = 1
    case neutral = 2

    var id: UInt32 { rawValue }

    var localizedTitle: String {
        switch self {
        case .gold: return L10n.shared.t("tint_gold")
        case .blue: return L10n.shared.t("tint_blue")
        case .neutral: return L10n.shared.t("tint_neutral")
        }
    }
}

enum AnamorphicDesqueeze: Double, CaseIterable, Identifiable {
    case off = 1.0
    case x133 = 1.33
    case x155 = 1.55

    var id: Double { rawValue }

    var label: String {
        switch self {
        case .off: return "\(L10n.shared.t("off")) (1.0×)"
        case .x133: return "1.33×"
        case .x155: return "1.55×"
        }
    }
}

struct AudioInputChoice: Identifiable, Equatable {
    let id: String
    let name: String
    let portUID: String
    let dataSourceID: NSNumber?
    var isBuiltInMic: Bool = false
    var positionKey: String? = nil
}

enum ShutterUnitOption: String, CaseIterable, Identifiable {
    case speed = "1/48"
    case angle = "180°"
    var id: String { rawValue }
}

enum AntiFlickerOption: Int, CaseIterable, Identifiable {
    case hz50 = 50
    case hz60 = 60
    var id: Int { rawValue }
    var label: String { "\(rawValue) Hz" }
}

enum StabilizationModeOption: String, CaseIterable, Identifiable {
    case off = "Off"
    case standard = "Std"
    case cinematic = "Cine"
    var id: String { rawValue }

    var avMode: AVCaptureVideoStabilizationMode {
        switch self {
        case .off: return .off
        case .standard: return .standard
        case .cinematic: return .cinematic
        }
    }
}

enum TimecodeModeOption: String, CaseIterable, Identifiable {
    case clip = "00:00"
    case timeOfDay = "TOD"
    var id: String { rawValue }
}

enum AudioFormatOption: String, CaseIterable, Identifiable {
    case aac = "AAC 48kHz"
    case pcm = "PCM 24-bit"
    var id: String { rawValue }
}

enum PeakingColorOption: UInt32, CaseIterable, Identifiable {
    case stone = 0
    case red = 1
    case green = 2
    case blue = 3
    var id: UInt32 { rawValue }

    var label: String {
        switch self {
        case .stone: return "Stone"
        case .red: return "Red"
        case .green: return "Green"
        case .blue: return "Blue"
        }
    }
}

enum ZebraLevelOption: Int, CaseIterable, Identifiable {
    case p70 = 70
    case p75 = 75
    case p80 = 80
    case p85 = 85
    case p90 = 90
    case p95 = 95
    var id: Int { rawValue }
    var label: String { "\(rawValue)%" }
    var threshold: Float { Float(rawValue) / 100.0 }
}

enum SelfTimerOption: Int, CaseIterable, Identifiable {
    case off = 0
    case s3 = 3
    case s5 = 5
    case s10 = 10
    var id: Int { rawValue }
    var label: String { rawValue == 0 ? "Off" : "\(rawValue)s" }
}

enum VideoBitrateOption: Int, CaseIterable, Identifiable {
    case low25 = 25
    case eco45 = 45
    case std65 = 65
    case pro85 = 85
    case max100 = 100
    var id: Int { rawValue }
    var label: String { "\(rawValue) Mbps" }
    var bitsPerSecond4K: Int { rawValue * 1_000_000 }
    var bitsPerSecond1080: Int { max(14, rawValue / 2) * 1_000_000 }
}

enum ClipLimitOption: Int, CaseIterable, Identifiable {
    case off = 0
    case m1 = 1
    case m5 = 5
    case m15 = 15
    case m30 = 30
    var id: Int { rawValue }
    var label: String { rawValue == 0 ? "Off" : "\(rawValue)m" }
}

enum OrientationLockOption: String, CaseIterable, Identifiable {
    case auto = "Auto"
    case portrait = "Port"
    case landscape = "Land"
    var id: String { rawValue }
}

enum CenterMarkerOption: String, CaseIterable, Identifiable {
    case off = "Off"
    case cross = "+"
    case dot = "•"
    var id: String { rawValue }
}

enum AudioSampleRateOption: Int, CaseIterable, Identifiable {
    case hz44 = 44100
    case hz48 = 48000
    var id: Int { rawValue }
    var label: String { rawValue == 44100 ? "44.1 kHz" : "48 kHz" }
}

enum AudioChannelOption: Int, CaseIterable, Identifiable {
    case mono = 1
    case stereo = 2
    var id: Int { rawValue }
    var label: String { rawValue == 1 ? "Mono" : "Stereo" }
}

enum RackFocusSpeed: Double, CaseIterable, Identifiable {
    case fast = 1.0
    case medium = 2.0
    case slow = 4.0

    var id: Double { rawValue }
    var label: String { "\(Int(rawValue))s" }
}

struct CameraLensOption: Identifiable, Equatable {
    let id: String
    let label: String
    let deviceType: AVCaptureDevice.DeviceType
    let position: AVCaptureDevice.Position
}

struct WhiteBalancePreset: Identifiable {
    let id: String
    let name: String
    let kelvin: Float
    let icon: String

    var localizedName: String {
        L10n.shared.t("wb_\(id)")
    }

    static let all: [WhiteBalancePreset] = [
        WhiteBalancePreset(id: "tungsten", name: "Tungsten", kelvin: 3200, icon: "lightbulb.fill"),
        WhiteBalancePreset(id: "fluorescent", name: "Office", kelvin: 4300, icon: "lamp.desk.fill"),
        WhiteBalancePreset(id: "daylight", name: "Daylight", kelvin: 5600, icon: "sun.max.fill"),
        WhiteBalancePreset(id: "cloudy", name: "Cloudy", kelvin: 6500, icon: "cloud.fill")
    ]
}

enum LUTCategory: String, CaseIterable, Identifiable {
    case all
    case people
    case day
    case night
    case cinema
    case urban

    var id: String { rawValue }
    var l10nKey: String { "lut_cat_\(rawValue)" }
}

struct CinemaLook: Identifiable, Equatable {
    let id: String
    let name: String
    let subtitle: String
    let isCustomCube: Bool
    let cubeURL: URL?
    var category: LUTCategory = .cinema
    var badgeKey: String = "lut_cat_cinema"
    var descKey: String = ""

    static let none = CinemaLook(
        id: "none",
        name: "Off",
        subtitle: "Clean",
        isCustomCube: false,
        cubeURL: nil
    )

    static let builtIn: [CinemaLook] = [.none]
}

enum PrintFilmProfile: UInt32, CaseIterable, Identifiable {
    case off = 0
    case cinema2383 = 1
    case emerald3513 = 2
    case linear = 3
    var id: UInt32 { rawValue }

    var label: String {
        switch self {
        case .off: return L10n.shared.t("off")
        case .cinema2383: return "2383"
        case .emerald3513: return "3513"
        case .linear: return L10n.shared.t("print_linear")
        }
    }
}

enum PrintWhitePoint: UInt32, CaseIterable, Identifiable {
    case d55 = 0
    case d60 = 1
    case d65 = 2
    var id: UInt32 { rawValue }

    var label: String {
        switch self {
        case .d55: return "D55"
        case .d60: return "D60"
        case .d65: return "D65"
        }
    }
}

/// Exact 32-byte 16-byte-aligned Print Film Engine uniforms passed as buffer(3) to BOTH preview & recording shaders!
struct PrintFilmUniforms {
    var profile: UInt32 = 0          // 0..3   (0=Off, 1=2383, 2=3513, 3=Linear)
    var whitePoint: UInt32 = 0       // 4..7   (reserved)
    var amount: Float = 0.0          // 8..11  (0.0..1.0 mix)
    var density: Float = 0.72        // 12..15 (0.0..1.0 subtractive CMY color density)
    var contrast: Float = 0.65       // 16..19 (0.0..1.0 densitometric S-curve tonal contrast)
    var cinemaMTF: Float = 0.0       // 20..23 (0.0=Off, 1.0=Gentle optical MTF anti-oversharpen)
    var filmCompression: Float = 0.0 // 24..27 (0.0..1.0 Dehancer Film Compression)
    var _pad2: Float = 0             // 28..31
}

struct CameraCustomPreset: Codable, Equatable {
    var resolutionRaw: String
    var fpsRaw: Int
    var codecRaw: String
    var bitrateRaw: Int
    var exposureModeRaw: String
    var stabilizationRaw: String
    var lookID: String
    var lutEnabled: Bool
    var lutIntensity: Float
    var bloomEnabled: Bool
    var bloomIntensity: Float
    var halationEnabled: Bool
    var halationIntensity: Float
    var grainEnabled: Bool
    var grainIntensity: Float
    var skinEnabled: Bool
    var skinIntensity: Float
    var rednessEnabled: Bool
    var rednessIntensity: Float
    var bokehEnabled: Bool?
    var bokehIntensity: Float?
    var virtualAnamorphicEnabled: Bool?
    var virtualAnamorphicIntensity: Float?
    var anamorphicStreakTintRaw: UInt32?
    var anamorphicThreshold: Float?
    var anamorphicStretch: Float?
    var printProfileRaw: UInt32?
    var printWhitePointRaw: UInt32?
    var printAmount: Float?
    var printDensity: Float?
    var printContrast: Float?
    var filmCompression: Float?
}

struct RecordedClip: Identifiable, Equatable {
    let id: String
    let url: URL
    let fileName: String
    let createdAt: Date
    let durationSeconds: Double
    let fileSizeBytes: Int64
    var isFavorite: Bool
    var markerCount: Int
    var metadataBadge: String = ""

    var formattedDuration: String {
        let total = max(0, Int(durationSeconds.rounded()))
        let mins = total / 60
        let secs = total % 60
        return String(format: "%02d:%02d", mins, secs)
    }

    var formattedSize: String {
        let mb = Double(fileSizeBytes) / (1024.0 * 1024.0)
        if mb >= 1000 {
            return String(format: "%.2f GB", mb / 1024.0)
        }
        return String(format: "%.1f MB", mb)
    }
}
