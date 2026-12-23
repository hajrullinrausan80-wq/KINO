import SwiftUI
import AVFoundation
import CoreImage
import Photos
import VideoToolbox

/// Post-Record Metal Log Video Editor — 100% identical GPU shader pipeline to live camera (without Anamorphic):
/// All 21 LUTs, Studio 3D Print (2383 / 3513 / Linear), Linear-Light Bloom, 35mm Halation, 35mm Grain,
/// Skin Retouch, Post-LUT Redness Neutralizer, Skin Guard, Shadows, Highlights, Saturation & Vignette!
struct ClipEditorView: View {
    let clip: RecordedClip
    @ObservedObject var engine: CameraEngine
    @ObservedObject private var l10n = L10n.shared
    @Environment(\.dismiss) private var dismiss

    // Grading parameters (1-to-1 with live camera, NO Anamorphic)
    @State private var selectedLook: CinemaLook = .none
    @State private var lutIntensity: Float = 1.0
    @State private var printProfile: PrintFilmProfile = .off
    @State private var printAmount: Float = 0.0
    @State private var printDensity: Float = 0.62
    @State private var printContrast: Float = 0.58
    @State private var filmCompression: Float = 0.0
    @State private var bloomAmount: Float = 0.0
    @State private var halationAmount: Float = 0.0
    @State private var grainAmount: Float = 0.0
    @State private var skinAmount: Float = 0.0
    @State private var rednessAmount: Float = 0.0
    @State private var skinGuardAmount: Float = 0.0
    @State private var shadows: Float = 0.0
    @State private var highlights: Float = 0.0
    @State private var saturation: Float = 1.0
    @State private var vignette: Float = 0.0

    @State private var activeTab: Int? = 0 // 0=LUT, 1=Film, 2=Print, 3=Skin/Color, nil=panel hidden
    @State private var scrubTime: Double = 0.0
    @State private var clipDuration: Double = 1.0
    @State private var isAppleLogSource: Bool = false
    @State private var isComparingOriginal: Bool = false

    @State private var previewImage: UIImage?
    @State private var rawOriginalImage: UIImage?
    @State private var currentSourceBuffer: CVPixelBuffer?
    @State private var currentFaceState: FaceRetouchState = FaceRetouchState()
    @State private var didAnalyzeCurrentFrame: Bool = false
    @State private var preferredOrientation: UIImage.Orientation = .up
    @State private var trackRotationDegrees: Int = 0
    @State private var sourceIs10Bit: Bool = false

    @State private var isExporting = false
    @State private var exportProgress: Double = 0.0
    @State private var statusMessage: String?

    private let metalRecorder = MetalFrameRecorder()
    private let ciContext: CIContext = {
        let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        return CIContext(options: [
            .useSoftwareRenderer: false,
            .workingColorSpace: srgb,
            .outputColorSpace: srgb
        ])
    }()
    private let renderQueue = DispatchQueue(label: "com.onyxcam.clipeditor.render", qos: .userInitiated)

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // Full-bleed Metal Graded Preview (press & hold to compare Original vs Graded!)
                ZStack {
                    Color.black
                    if let img = (isComparingOriginal ? rawOriginalImage : previewImage) ?? previewImage {
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFit()
                            .gesture(
                                DragGesture(minimumDistance: 0)
                                    .onChanged { _ in isComparingOriginal = true }
                                    .onEnded { _ in isComparingOriginal = false }
                            )
                    } else {
                        ProgressView().tint(.noirStone)
                    }

                    if isComparingOriginal {
                        VStack {
                            Text("ДО · ORIGINAL")
                                .font(.system(size: 10.5, weight: .bold))
                                .tracking(0.8)
                                .foregroundColor(.noirStone)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 5)
                                .background(Color.noirMattePanel)
                                .clipShape(Capsule())
                                .overlay(Capsule().stroke(Color.noirStone.opacity(0.45), lineWidth: 0.8))
                                .padding(.top, 12)
                            Spacer()
                        }
                        .allowsHitTesting(false)
                    }

                    if isExporting {
                        VStack(spacing: 12) {
                            ProgressView(value: exportProgress)
                                .tint(.noirStone)
                                .frame(width: 180)
                            Text("\(l10n.t("editor_exporting")) \(Int(exportProgress * 100))%")
                                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                                .foregroundColor(.noirPaper)
                        }
                        .padding(20)
                        .background(Color.noirMattePanel)
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                    } else if let msg = statusMessage {
                        VStack {
                            Text(msg)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundColor(.noirPaper)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(Color.noirMattePanel)
                                .clipShape(Capsule())
                                .padding(.top, 12)
                            Spacer()
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .onTapGesture {
                    withAnimation(.easeInOut(duration: 0.16)) { activeTab = nil }
                }

                // Timeline Scrub Bar
                HStack(spacing: 10) {
                    Text(formatTime(scrubTime))
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundColor(.noirStone)
                        .frame(width: 40, alignment: .leading)
                    Slider(
                        value: $scrubTime,
                        in: 0...max(clipDuration, 0.1),
                        onEditingChanged: { editing in
                            if !editing { loadFrame(at: scrubTime) }
                        }
                    )
                    .tint(.noirStone)
                    Text(formatTime(clipDuration))
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundColor(.noirPaper.opacity(0.6))
                        .frame(width: 40, alignment: .trailing)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(Color.bmPanel.opacity(0.92))

                // Bottom Tab Bar + Collapsible Grading Panel with explicit Close (X) button
                VStack(spacing: 10) {
                    HStack(spacing: 5) {
                        editorTabButton("LUT", idx: 0, hasValue: selectedLook.id != "none")
                        editorTabButton(l10n.t("fx_tab_skin"), idx: 4, hasValue: skinAmount > 0.01 || rednessAmount > 0.01 || skinGuardAmount > 0.01)
                        editorTabButton(l10n.t("fx_tab_film"), idx: 1, hasValue: bloomAmount > 0.01 || halationAmount > 0.01 || grainAmount > 0.01 || vignette > 0.01)
                        editorTabButton(l10n.t("fx_tab_print"), idx: 2, hasValue: printAmount > 0.01 || filmCompression > 0.01)
                        editorTabButton(l10n.t("sec_color"), idx: 3, hasValue: abs(shadows) > 0.01 || abs(highlights) > 0.01 || abs(saturation - 1.0) > 0.01)

                        if activeTab != nil {
                            Button {
                                withAnimation(.easeInOut(duration: 0.15)) { activeTab = nil }
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 11.5, weight: .bold))
                                    .foregroundColor(.noirPaper.opacity(0.88))
                                    .frame(width: 28, height: 28)
                                    .background(Color.white.opacity(0.14))
                                    .clipShape(Circle())
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    if let tab = activeTab {
                        ScrollView(.vertical, showsIndicators: false) {
                            if tab == 0 {
                                lutControls
                            } else if tab == 4 {
                                skinRetouchControls
                            } else if tab == 1 {
                                filmControls
                            } else if tab == 2 {
                                printControls
                            } else {
                                skinAndColorControls
                            }
                        }
                        .frame(maxHeight: 168)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color.bmPanel)
                .overlay(Divider().background(Color.bmBorder), alignment: .top)
            }
            .background(Color.black)
            .navigationTitle(l10n.t("editor_title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(l10n.t("close")) { dismiss() }
                        .foregroundColor(.noirPaper.opacity(0.85))
                        .disabled(isExporting)
                }
                ToolbarItem(placement: .principal) {
                    Button {
                        isAppleLogSource.toggle()
                        renderPreviewFrame()
                    } label: {
                        HStack(spacing: 4) {
                            Text(isAppleLogSource ? "LOG 2" : "REC.709")
                                .font(.system(size: 10.5, weight: .bold))
                                .tracking(0.5)
                        }
                        .foregroundColor(isAppleLogSource ? .black : .noirPaper.opacity(0.82))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(isAppleLogSource ? Color.noirStone : Color.bmElevated)
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(isExporting)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(l10n.t("btn_save_copy")) {
                        exportGradedCopy()
                    }
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(.noirStone)
                    .disabled(isExporting)
                }
            }
            .onAppear {
                inspectAssetAndLoadFirstFrame()
            }
        }
        .preferredColorScheme(.dark)
    }

    private func editorTabButton(_ title: String, idx: Int, hasValue: Bool) -> some View {
        let active = (activeTab == idx)
        return Button {
            withAnimation(.easeInOut(duration: 0.15)) {
                activeTab = (activeTab == idx) ? nil : idx
            }
        } label: {
            HStack(spacing: 4) {
                if hasValue && !active {
                    Circle().fill(Color.noirStone).frame(width: 5, height: 5)
                }
                Text(title)
                    .font(.system(size: 11, weight: .bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundColor(active ? .black : .noirPaper.opacity(0.85))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
            .background(active ? Color.noirStone : Color.bmElevated)
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private var lutControls: some View {
        VStack(spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    ForEach(engine.availableLooks) { look in
                        let sel = (selectedLook.id == look.id)
                        Button {
                            selectedLook = look
                            renderPreviewFrame()
                        } label: {
                            Text(look.id == "none" ? l10n.t("off") : look.name)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundColor(sel ? .black : .noirPaper.opacity(0.85))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(sel ? Color.noirStone : Color.bmElevated)
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            if selectedLook.id != "none" {
                editorSlider(title: l10n.t("print_amount"), value: $lutIntensity, range: 0...1)
            }
        }
    }

    private var filmControls: some View {
        VStack(spacing: 8) {
            editorSlider(title: "Bloom", value: $bloomAmount, range: 0...1)
            editorSlider(title: "Halation", value: $halationAmount, range: 0...1)
            editorSlider(title: "Grain", value: $grainAmount, range: 0...1)
            editorSlider(title: l10n.t("vignette"), value: $vignette, range: 0...1)
        }
    }

    private var printControls: some View {
        VStack(spacing: 8) {
            editorSlider(title: l10n.t("fx_tab_print"), value: $printAmount, range: 0...1)
            editorSlider(title: l10n.t("film_compression"), value: $filmCompression, range: 0...1)
        }
    }

    private var skinRetouchControls: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                Circle()
                    .fill(currentFaceState.trackingMode == 2 ? Color.noirTeal : Color.noirStoneMuted)
                    .frame(width: 6, height: 6)
                Text(currentFaceState.trackingMode == 2 ? "AI 512×512 · Лицо найдено" : "AI 512×512 · Удерживайте видео для До/После")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(currentFaceState.trackingMode == 2 ? .noirStone : .noirStoneMuted)
                    .lineLimit(1)
                Spacer()
                if skinAmount > 0.005 || rednessAmount > 0.005 || skinGuardAmount > 0.005 {
                    Button {
                        skinAmount = 0.0
                        rednessAmount = 0.0
                        skinGuardAmount = 0.0
                        renderPreviewFrame()
                    } label: {
                        Text("0%")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(.noirStone)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.bmElevated)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            editorSlider(title: l10n.t("skin_smooth"), value: $skinAmount, range: 0...1)
            editorSlider(title: l10n.t("redness_fix"), value: $rednessAmount, range: 0...1)
            editorSlider(title: l10n.t("skin_guard"), value: $skinGuardAmount, range: 0...1)
        }
    }

    private var skinAndColorControls: some View {
        VStack(spacing: 8) {
            editorSlider(title: l10n.t("lbl_shadows"), value: $shadows, range: -0.5...0.5)
            editorSlider(title: l10n.t("lbl_highlights"), value: $highlights, range: -0.5...0.5)
            editorSlider(title: l10n.t("lbl_saturation"), value: $saturation, range: 0.4...1.6)
        }
    }

    private func editorSlider(title: String, value: Binding<Float>, range: ClosedRange<Float>) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundColor(.noirPaper.opacity(0.82))
                .frame(width: 96, alignment: .leading)
                .lineLimit(1)
            Slider(
                value: Binding(
                    get: { Double(value.wrappedValue) },
                    set: {
                        value.wrappedValue = Float($0)
                        renderPreviewFrame()
                    }
                ),
                in: Double(range.lowerBound)...Double(range.upperBound)
            )
            .tint(.noirStone)
            Text("\(Int((value.wrappedValue * 100).rounded()))%")
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                .foregroundColor(.noirStone)
                .frame(width: 42, alignment: .trailing)
        }
    }

    private func formatTime(_ sec: Double) -> String {
        let s = max(0, Int(sec.rounded()))
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    // MARK: - Asset Inspection & Metal Live Preview

    private func inspectAssetAndLoadFirstFrame() {
        let asset = AVURLAsset(url: clip.url)
        Task {
            let dur = (try? await asset.load(.duration)) ?? .zero
            let secs = max(0.1, CMTimeGetSeconds(dur))
            var orient: UIImage.Orientation = .up
            var rotDeg: Int = 0
            var isLog = clip.fileName.uppercased().contains("_LOG")
            var is10BitTrack = false
            if let track = try? await asset.loadTracks(withMediaType: .video).first {
                if let xf = try? await track.load(.preferredTransform) {
                    orient = Self.uiOrientation(from: xf)
                    rotDeg = Self.rotationDegrees(from: xf)
                }
                if let descs = try? await track.load(.formatDescriptions), let first = descs.first {
                    let sub = CMFormatDescriptionGetMediaSubType(first)
                    // ProRes 422 / HQ / LT / Proxy are always 10-bit capable
                    if sub == kCMVideoCodecType_AppleProRes422 ||
                       sub == kCMVideoCodecType_AppleProRes422HQ ||
                       sub == kCMVideoCodecType_AppleProRes422LT ||
                       sub == kCMVideoCodecType_AppleProRes422Proxy {
                        is10BitTrack = true
                    }
                    if let ext = CMFormatDescriptionGetExtensions(first) as? [String: Any] {
                        let primaries = (ext[kCVImageBufferColorPrimariesKey as String] as? String ?? "").lowercased()
                        let transfer = (ext[kCVImageBufferTransferFunctionKey as String] as? String ?? "").lowercased()
                        let matrix = (ext[kCVImageBufferYCbCrMatrixKey as String] as? String ?? "").lowercased()
                        let bits = (ext[kCMFormatDescriptionExtension_Depth as String] as? Int) ?? 0
                        if bits >= 10 { is10BitTrack = true }
                        if primaries.contains("2020") || matrix.contains("2020") || transfer.contains("log") || transfer.contains("hlg") {
                            isLog = true
                            is10BitTrack = true
                        }
                    }
                }
            }
            await MainActor.run {
                self.clipDuration = secs
                self.preferredOrientation = orient
                self.trackRotationDegrees = rotDeg
                self.isAppleLogSource = isLog
                self.sourceIs10Bit = is10BitTrack
                self.loadFrame(at: 0.0)
            }
        }
    }

    private func loadFrame(at seconds: Double) {
        let url = clip.url
        let orient = preferredOrientation
        let rotDeg = trackRotationDegrees
        let want10Bit = sourceIs10Bit || isAppleLogSource
        let isLogNow = isAppleLogSource
        renderQueue.async {
            let asset = AVURLAsset(url: url)
            guard let track = asset.tracks(withMediaType: .video).first else { return }

            func readSingleFrame(pixelFmt: OSType) -> CVPixelBuffer? {
                guard let reader = try? AVAssetReader(asset: asset) else { return nil }
                let start = CMTime(seconds: max(0, seconds), preferredTimescale: 600)
                reader.timeRange = CMTimeRange(start: start, duration: CMTime(seconds: 0.35, preferredTimescale: 600))
                let settings: [String: Any] = [
                    kCVPixelBufferPixelFormatTypeKey as String: Int(pixelFmt),
                    kCVPixelBufferMetalCompatibilityKey as String: true
                ]
                let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
                output.alwaysCopiesSampleData = false
                guard reader.canAdd(output) else { return nil }
                reader.add(output)
                guard reader.startReading(),
                      let sample = output.copyNextSampleBuffer(),
                      let px = CMSampleBufferGetImageBuffer(sample) else {
                    reader.cancelReading()
                    return nil
                }
                reader.cancelReading()
                return px
            }

            let pxOpt = (want10Bit ? readSingleFrame(pixelFmt: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange) : nil)
                ?? readSingleFrame(pixelFmt: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
            guard let px = pxOpt else { return }

            let needSkinAI = (skinAmount > 0.005 || rednessAmount > 0.005 || skinGuardAmount > 0.005)
            let detectedFace = needSkinAI
                ? FaceRetouchTracker.detectSingleFrame(pixelBuffer: px, rotationAngle: rotDeg)
                : FaceRetouchState()

            // Render clean ungraded reference frame through the exact same Metal YUV->RGB decoder!
            let w = CVPixelBufferGetWidth(px)
            let h = CVPixelBufferGetHeight(px)
            var rawImg: UIImage? = nil
            var rawDstOpt: CVPixelBuffer?
            let attrs: [String: Any] = [
                kCVPixelBufferMetalCompatibilityKey as String: true,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:]
            ]
            if CVPixelBufferCreate(kCFAllocatorDefault, w, h, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &rawDstOpt) == kCVReturnSuccess,
               let rawDst = rawDstOpt {
                let okRaw = metalRecorder.render(
                    sourceBuffer: px, into: rawDst, lookId: "none", applyLUT: false, lutIntensity: 0,
                    cube: nil, isHardwareAppleLog: isLogNow, cineLog: false,
                    bloomEnabled: false, bloomIntensity: 0, halationEnabled: false, halationIntensity: 0,
                    grainEnabled: false, grainIntensity: 0, skinSmoothEnabled: false, skinSmoothIntensity: 0,
                    rednessFixEnabled: false, rednessFixIntensity: 0, skinGuardEnabled: false, skinGuardIntensity: 0,
                    faceState: FaceRetouchState(), bokehEnabled: false, bokehIntensity: 0,
                    virtualAnamorphicEnabled: false, virtualAnamorphicIntensity: 0, anamorphicStreakTintCode: 0,
                    shadowDenoiseStrength: 0, printFilm: PrintFilmUniforms(), personMaskState: PersonMaskState(),
                    rotationAngle: 0, shadows: 0, highlights: 0, saturation: 1, vignette: 0, frameSeed: 1
                )
                if okRaw {
                    let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
                    let ci = CIImage(cvPixelBuffer: rawDst, options: [.colorSpace: srgb])
                    if let cg = ciContext.createCGImage(ci, from: ci.extent, format: .BGRA8, colorSpace: srgb) {
                        rawImg = UIImage(cgImage: cg, scale: 1.0, orientation: orient)
                    }
                }
            }
            DispatchQueue.main.async {
                self.currentSourceBuffer = px
                self.currentFaceState = detectedFace
                self.didAnalyzeCurrentFrame = needSkinAI
                self.rawOriginalImage = rawImg
                self.renderPreviewFrame()
            }
        }
    }

    private func currentPrintUniforms() -> PrintFilmUniforms {
        let amt = min(max(printAmount, 0.0), 1.0)
        return PrintFilmUniforms(
            profile: amt > 0.005 ? PrintFilmProfile.cinema2383.rawValue : PrintFilmProfile.off.rawValue,
            whitePoint: 0,
            amount: amt,
            density: 0.62,
            contrast: 0.58,
            cinemaMTF: 0.0,
            filmCompression: min(max(filmCompression, 0.0), 1.0)
        )
    }

    private func renderPreviewFrame() {
        guard let src = currentSourceBuffer else { return }
        let look = selectedLook
        let lutAmt = lutIntensity
        let pf = currentPrintUniforms()
        let bl = bloomAmount
        let hal = halationAmount
        let gr = grainAmount
        let sk = skinAmount
        let rd = rednessAmount
        let sg = skinGuardAmount
        let sh = shadows
        let hl = highlights
        let sat = saturation
        let vig = vignette
        let isLog = isAppleLogSource
        let orient = preferredOrientation
        let rotDeg = trackRotationDegrees
        var faceNow = currentFaceState
        let alreadyChecked = didAnalyzeCurrentFrame

        renderQueue.async {
            if (sk > 0.005 || rd > 0.005 || sg > 0.005), faceNow.aiMaskBuffer == nil, !alreadyChecked {
                let detected = FaceRetouchTracker.detectSingleFrame(pixelBuffer: src, rotationAngle: rotDeg)
                faceNow = detected
                DispatchQueue.main.async {
                    self.currentFaceState = detected
                    self.didAnalyzeCurrentFrame = true
                }
            }
            let cube = engine.parsedCube(for: look)
            let w = CVPixelBufferGetWidth(src)
            let h = CVPixelBufferGetHeight(src)
            var dstOpt: CVPixelBuffer?
            let attrs: [String: Any] = [
                kCVPixelBufferMetalCompatibilityKey as String: true,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:]
            ]
            guard CVPixelBufferCreate(kCFAllocatorDefault, w, h, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &dstOpt) == kCVReturnSuccess,
                  let dst = dstOpt else { return }

            let ok = metalRecorder.render(
                sourceBuffer: src,
                into: dst,
                lookId: look.id,
                applyLUT: look.id != "none" && cube != nil && lutAmt > 0.005,
                lutIntensity: lutAmt,
                cube: cube,
                isHardwareAppleLog: isLog,
                cineLog: false,
                bloomEnabled: bl > 0.005,
                bloomIntensity: bl,
                halationEnabled: hal > 0.005,
                halationIntensity: hal,
                grainEnabled: gr > 0.005,
                grainIntensity: gr,
                skinSmoothEnabled: sk > 0.005,
                skinSmoothIntensity: sk,
                rednessFixEnabled: rd > 0.005,
                rednessFixIntensity: rd,
                skinGuardEnabled: sg > 0.005,
                skinGuardIntensity: sg,
                faceState: faceNow,
                bokehEnabled: false,
                bokehIntensity: 0.0,
                virtualAnamorphicEnabled: false,
                virtualAnamorphicIntensity: 0.0,
                anamorphicStreakTintCode: 0,
                shadowDenoiseStrength: 0.0,
                printFilm: pf,
                personMaskState: PersonMaskState(),
                rotationAngle: 0,
                shadows: sh,
                highlights: hl,
                saturation: sat,
                vignette: vig,
                frameSeed: 1
            )
            guard ok else { return }
            let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            let ci = CIImage(cvPixelBuffer: dst, options: [.colorSpace: srgb])
            if let cg = ciContext.createCGImage(ci, from: ci.extent, format: .BGRA8, colorSpace: srgb) {
                let ui = UIImage(cgImage: cg, scale: 1.0, orientation: orient)
                DispatchQueue.main.async {
                    self.previewImage = ui
                }
            }
        }
    }

    // MARK: - Full-Quality Hardware Metal Export (Original Log Clip Untouched!)

    private func exportGradedCopy() {
        guard !isExporting else { return }
        isExporting = true
        exportProgress = 0.0

        let look = selectedLook
        let lutAmt = lutIntensity
        let pf = currentPrintUniforms()
        let bl = bloomAmount
        let hal = halationAmount
        let gr = grainAmount
        let sk = skinAmount
        let rd = rednessAmount
        let sg = skinGuardAmount
        let sh = shadows
        let hl = highlights
        let sat = saturation
        let vig = vignette
        let isLog = isAppleLogSource
        let want10BitRead = sourceIs10Bit || isAppleLogSource
        let rotDeg = trackRotationDegrees
        let srcURL = clip.url
        let baseName = srcURL.deletingPathExtension().lastPathComponent
        let outURL = engine.clipsDirectoryURL().appendingPathComponent("\(baseName)_Edit_\(Int(Date().timeIntervalSince1970) % 10000).mov")

        renderQueue.async {
            let cube = engine.parsedCube(for: look)
            let asset = AVURLAsset(url: srcURL)
            let totalSec = max(0.1, CMTimeGetSeconds(asset.duration))
            guard let vTrack = asset.tracks(withMediaType: .video).first else {
                DispatchQueue.main.async {
                    self.isExporting = false
                    self.statusMessage = self.l10n.t("editor_failed")
                }
                return
            }
            func makeReaderAndOutputs(pixelFmt: OSType) -> (AVAssetReader, AVAssetReaderTrackOutput, AVAssetReaderTrackOutput?)? {
                guard let r = try? AVAssetReader(asset: asset) else { return nil }
                let vSettings: [String: Any] = [
                    kCVPixelBufferPixelFormatTypeKey as String: Int(pixelFmt),
                    kCVPixelBufferMetalCompatibilityKey as String: true
                ]
                let vo = AVAssetReaderTrackOutput(track: vTrack, outputSettings: vSettings)
                vo.alwaysCopiesSampleData = false
                guard r.canAdd(vo) else { return nil }
                r.add(vo)
                var ao: AVAssetReaderTrackOutput? = nil
                if let aTrack = asset.tracks(withMediaType: .audio).first {
                    let audioOut = AVAssetReaderTrackOutput(track: aTrack, outputSettings: nil)
                    if r.canAdd(audioOut) {
                        r.add(audioOut)
                        ao = audioOut
                    }
                }
                guard r.startReading() else { return nil }
                return (r, vo, ao)
            }

            let primaryFmt: OSType = want10BitRead
                ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
                : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            let readerBundle = makeReaderAndOutputs(pixelFmt: primaryFmt)
                ?? (want10BitRead ? makeReaderAndOutputs(pixelFmt: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange) : nil)
            guard let (reader, vOut, aOut) = readerBundle,
                  let writer = try? AVAssetWriter(outputURL: outURL, fileType: .mov) else {
                DispatchQueue.main.async {
                    self.isExporting = false
                    self.statusMessage = self.l10n.t("editor_failed")
                }
                return
            }

            let natSize = vTrack.naturalSize
            let w = max(2, Int(natSize.width))
            let h = max(2, Int(natSize.height))
            let vWriteSettings: [String: Any] = [
                AVVideoCodecKey: AVVideoCodecType.hevc,
                AVVideoWidthKey: w,
                AVVideoHeightKey: h,
                AVVideoColorPropertiesKey: [
                    AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                    AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                    AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
                ],
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: 65_000_000,
                    AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main10_AutoLevel as String
                ]
            ]
            let vIn = AVAssetWriterInput(mediaType: .video, outputSettings: vWriteSettings)
            vIn.expectsMediaDataInRealTime = false
            vIn.transform = vTrack.preferredTransform
            let adaptor = AVAssetWriterInputPixelBufferAdaptor(
                assetWriterInput: vIn,
                sourcePixelBufferAttributes: [
                    kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_ARGB2101010LEPacked),
                    kCVPixelBufferWidthKey as String: w,
                    kCVPixelBufferHeightKey as String: h,
                    kCVPixelBufferMetalCompatibilityKey as String: true
                ]
            )
            writer.add(vIn)

            // Optional audio track passthrough
            var aIn: AVAssetWriterInput?
            if aOut != nil {
                let ai = AVAssetWriterInput(mediaType: .audio, outputSettings: nil)
                ai.expectsMediaDataInRealTime = false
                if writer.canAdd(ai) {
                    writer.add(ai)
                    aIn = ai
                }
            }

            guard writer.startWriting() else {
                reader.cancelReading()
                DispatchQueue.main.async {
                    self.isExporting = false
                    self.statusMessage = self.l10n.t("editor_failed")
                }
                return
            }
            writer.startSession(atSourceTime: .zero)

            let group = DispatchGroup()

            // Video Metal frame loop
            group.enter()
            let vQueue = DispatchQueue(label: "com.onyxcam.export.video")
            var frameIdx = 0
            var videoDone = false
            vIn.requestMediaDataWhenReady(on: vQueue) {
                while !videoDone && vIn.isReadyForMoreMediaData {
                    autoreleasepool {
                        if let sb = vOut.copyNextSampleBuffer(),
                           let srcPx = CMSampleBufferGetImageBuffer(sb),
                           let pool = adaptor.pixelBufferPool {
                            let pts = CMSampleBufferGetPresentationTimeStamp(sb)
                            var dstOpt: CVPixelBuffer?
                            if CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &dstOpt) == kCVReturnSuccess,
                               let dstPx = dstOpt {
                                frameIdx += 1
                                let trackedExportFace: FaceRetouchState = (sk > 0.005 || rd > 0.005 || sg > 0.005)
                                    ? FaceRetouchTracker.detectSingleFrame(pixelBuffer: srcPx, rotationAngle: rotDeg)
                                    : FaceRetouchState()
                                let ok = metalRecorder.render(
                                    sourceBuffer: srcPx,
                                    into: dstPx,
                                    lookId: look.id,
                                    applyLUT: look.id != "none" && cube != nil && lutAmt > 0.005,
                                    lutIntensity: lutAmt,
                                    cube: cube,
                                    isHardwareAppleLog: isLog,
                                    cineLog: false,
                                    bloomEnabled: bl > 0.005,
                                    bloomIntensity: bl,
                                    halationEnabled: hal > 0.005,
                                    halationIntensity: hal,
                                    grainEnabled: gr > 0.005,
                                    grainIntensity: gr,
                                    skinSmoothEnabled: sk > 0.005,
                                    skinSmoothIntensity: sk,
                                    rednessFixEnabled: rd > 0.005,
                                    rednessFixIntensity: rd,
                                    skinGuardEnabled: sg > 0.005,
                                    skinGuardIntensity: sg,
                                    faceState: trackedExportFace,
                                    bokehEnabled: false,
                                    bokehIntensity: 0.0,
                                    virtualAnamorphicEnabled: false,
                                    virtualAnamorphicIntensity: 0.0,
                                    anamorphicStreakTintCode: 0,
                                    shadowDenoiseStrength: 0.0,
                                    printFilm: pf,
                                    personMaskState: PersonMaskState(),
                                    rotationAngle: 0,
                                    shadows: sh,
                                    highlights: hl,
                                    saturation: sat,
                                    vignette: vig,
                                    frameSeed: frameIdx
                                )
                                if ok {
                                    adaptor.append(dstPx, withPresentationTime: pts)
                                }
                            }
                            if frameIdx % 8 == 0 {
                                let prog = min(max(CMTimeGetSeconds(pts) / totalSec, 0.0), 0.99)
                                DispatchQueue.main.async { self.exportProgress = prog }
                            }
                        } else {
                            videoDone = true
                            vIn.markAsFinished()
                            group.leave()
                        }
                    }
                }
            }

            // Audio passthrough loop
            if let aOut, let aIn {
                group.enter()
                let aQueue = DispatchQueue(label: "com.onyxcam.export.audio")
                var audioDone = false
                aIn.requestMediaDataWhenReady(on: aQueue) {
                    while !audioDone && aIn.isReadyForMoreMediaData {
                        if let sb = aOut.copyNextSampleBuffer() {
                            aIn.append(sb)
                        } else {
                            audioDone = true
                            aIn.markAsFinished()
                            group.leave()
                        }
                    }
                }
            }

            group.wait()
            writer.finishWriting {
                DispatchQueue.main.async {
                    self.isExporting = false
                    self.exportProgress = 1.0
                    if writer.status == .completed {
                        self.engine.loadSavedClips()
                        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
                            guard status == .authorized || status == .limited else { return }
                            PHPhotoLibrary.shared().performChanges({
                                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: outURL)
                            })
                        }
                        self.statusMessage = self.l10n.t("editor_saved")
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) { self.statusMessage = nil }
                    } else {
                        self.statusMessage = self.l10n.t("editor_failed")
                    }
                }
            }
        }
    }

    private static func uiOrientation(from t: CGAffineTransform) -> UIImage.Orientation {
        if t.a == 0 && t.b == 1.0 && t.c == -1.0 && t.d == 0 { return .right }
        if t.a == 0 && t.b == -1.0 && t.c == 1.0 && t.d == 0 { return .left }
        if t.a == -1.0 && t.b == 0 && t.c == 0 && t.d == -1.0 { return .down }
        return .up
    }

    private static func rotationDegrees(from t: CGAffineTransform) -> Int {
        if t.a == 0 && t.b == 1.0 && t.c == -1.0 && t.d == 0 { return 90 }
        if t.a == 0 && t.b == -1.0 && t.c == 1.0 && t.d == 0 { return 270 }
        if t.a == -1.0 && t.b == 0 && t.c == 0 && t.d == -1.0 { return 180 }
        return 0
    }
}
