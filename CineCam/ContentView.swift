import SwiftUI
import UniformTypeIdentifiers
import PhotosUI

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var engine = CameraEngine()
    @ObservedObject private var l10n = L10n.shared
    @State private var showRecFlashPulse = false
    @State private var lutFlashOpacity: Double = 0.0

    @State private var activeControl: ActiveControl?
    @State private var showZoomPanel = false
    @State private var showProfilesDrawer = false
    @State private var isBypassingLUT = false
    @State private var aspectGuide: AspectGuide = .none
    @State private var gridStyle: GridStyle = .thirds
    @State private var isCleanView = false
    @State private var showMediaSheet = false
    @State private var showSettingsSheet = false
    @State private var showLUTImporter = false
    @State private var showLookMatchPicker = false
    @State private var selectedLookMatchItem: PhotosPickerItem? = nil
    @State private var showSSDPicker = false

    @State private var showTeleprompter = false
    @State private var teleprompterText = L10n.shared.t("teleprompter_default")
    @State private var evSwipeValue: Float? = nil

    var body: some View {
        GeometryReader { geo in
            let isLandscape = (engine.orientationLock == .landscape) || (engine.orientationLock == .auto && geo.size.width > geo.size.height)

            ZStack {
                Color.black.ignoresSafeArea()

                if engine.isAuthorized {
                    // 1. Direct Zero-Copy Metal Shader Viewfinder (100% hardware Apple Log 2 + zero CoreImage lag!)
                    MetalCameraView(
                        engine: engine,
                        onSwipeCleanView: {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                isCleanView.toggle()
                                if isCleanView {
                                    activeControl = nil
                                    showZoomPanel = false
                                    showProfilesDrawer = false
                                }
                            }
                        },
                        onEVSwipeChanged: { val in
                            evSwipeValue = val
                        }
                    )
                    .ignoresSafeArea()

                    // 2. Crisp Grid, Aspect Guides, Live Gyro Horizon Level & Focus Reticle
                    CameraOverlaysView(
                        aspectGuide: aspectGuide,
                        gridStyle: gridStyle,
                        focusPoint: engine.focusPointIndicator,
                        frameGuideOpacity: engine.frameGuideOpacity,
                        centerMarker: engine.centerMarker
                    )
                    .ignoresSafeArea()

                    if engine.showHorizonLevel && !isCleanView {
                        NoirGyroHorizonLevelView(telemetry: engine.telemetry)
                    }

                    // 2a. Floating EV Swipe Readout Pill (calm Warm Graphite, appears only while dragging vertically)
                    if let evVal = evSwipeValue {
                        HStack(spacing: 6) {
                            Image(systemName: "sun.max")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundColor(.noirStone)
                            Text(String(format: "EV %+.1f", evVal))
                                .font(.system(size: 14.5, weight: .semibold).monospacedDigit())
                                .foregroundColor(.noirPaper)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color.noirMattePanel)
                        .clipShape(Capsule())
                        .overlay(Capsule().stroke(Color.noirStone.opacity(0.35), lineWidth: 0.8))
                        .allowsHitTesting(false)
                    }

                    // 2b. Self-Timer Countdown Overlay (tap to cancel)
                    if engine.countdownSecondsRemaining > 0 {
                        ZStack {
                            Color.black.opacity(0.35).ignoresSafeArea()
                            Text("\(engine.countdownSecondsRemaining)")
                                .font(.system(size: 108, weight: .bold).monospacedDigit())
                                .foregroundColor(.noirStone)
                                .shadow(color: .black.opacity(0.65), radius: 18)
                        }
                        .onTapGesture { engine.cancelCountdown() }
                    }

                    // 3. Subtle Matte Crimson Recording Tally Border + Optional Screen Flash Pulse
                    if engine.isRecording {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .stroke(engine.isPaused ? Color.noirStone.opacity(0.65) : Color.noirRec.opacity(0.82), lineWidth: 2.0)
                            .ignoresSafeArea()
                            .allowsHitTesting(false)
                    }
                    if showRecFlashPulse {
                        Color.white.opacity(0.18)
                            .ignoresSafeArea()
                            .allowsHitTesting(false)
                            .transition(.opacity)
                    }
                    RadialGradient(
                        colors: [Color.noirStone.opacity(0.18), Color.noirPaper.opacity(0.08), Color.clear],
                        center: .center,
                        startRadius: 20,
                        endRadius: 520
                    )
                    .opacity(lutFlashOpacity)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)

                    // 4. Adaptive Warm Graphite Interface with smooth Portrait <-> Landscape transition!
                    ZStack {
                        if !isCleanView {
                            if isLandscape {
                                noirLandscapeInterface
                                    .transition(.opacity)
                            } else {
                                noirPortraitInterface
                                    .padding(.top, max(0, 50 - geo.safeAreaInsets.top))
                                    .transition(.opacity)
                            }
                        } else {
                            cleanViewOverlay
                                .transition(.opacity)
                        }
                    }
                    .animation(.easeInOut(duration: 0.28), value: isLandscape)
                    .animation(.easeInOut(duration: 0.18), value: isCleanView)

                    // 6. Floating Toast (pinned cleanly near TOP so it NEVER blocks zoom or lens buttons!)
                    if let banner = engine.statusBanner {
                        VStack {
                            Button {
                                if engine.lastBannerIsClipSaved {
                                    engine.loadSavedClips()
                                    showMediaSheet = true
                                }
                            } label: {
                                HStack(spacing: 6) {
                                    Text(banner)
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundColor(.noirPaper)
                                    if engine.lastBannerIsClipSaved {
                                        Text(l10n.t("open"))
                                            .font(.system(size: 12, weight: .bold))
                                            .foregroundColor(.noirStone)
                                    }
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 7)
                                .background(Color.noirMattePanel)
                                .clipShape(Capsule())
                                .overlay(
                                    Capsule().stroke(Color.noirStone.opacity(0.32), lineWidth: 0.7)
                                )
                            }
                            .allowsHitTesting(engine.lastBannerIsClipSaved)
                            .padding(.top, isLandscape ? 58 : 104)
                            Spacer()
                        }
                        .transition(.opacity)
                        .animation(.easeInOut(duration: 0.16), value: engine.statusBanner)
                    }
                } else {
                    permissionPlaceholder
                }
            }
        }
        .statusBarHidden(true)
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = engine.keepScreenAwake
            engine.start()
        }
        .onChange(of: engine.keepScreenAwake) { _, awake in
            UIApplication.shared.isIdleTimerDisabled = awake
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            engine.stop()
        }
        .onChange(of: scenePhase) { _, newPhase in
            switch newPhase {
            case .background:
                engine.handleEnterBackground()
            case .active:
                engine.handleEnterForeground()
            default:
                break
            }
        }
        .onChange(of: engine.isRecording) { _, _ in
            if engine.screenFlashTally {
                withAnimation(.easeOut(duration: 0.12)) { showRecFlashPulse = true }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
                    withAnimation(.easeIn(duration: 0.2)) { showRecFlashPulse = false }
                }
            }
        }
        .onChange(of: engine.isLUTEnabled) { _, _ in
            lutFlashOpacity = 1.0
            withAnimation(.easeOut(duration: 0.24)) {
                lutFlashOpacity = 0.0
            }
        }
        .sheet(isPresented: $showMediaSheet) {
            NavigationStack {
                ClipsGalleryView(engine: engine)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button(l10n.t("done")) { showMediaSheet = false }
                                .foregroundColor(.noirStone)
                        }
                    }
            }
            .preferredColorScheme(.dark)
        }
        .sheet(isPresented: $showSettingsSheet) {
            NavigationStack {
                SettingsSheetView(
                    engine: engine,
                    aspectGuide: $aspectGuide,
                    gridStyle: $gridStyle,
                    showTeleprompter: $showTeleprompter,
                    onImportLUT: {
                        showSettingsSheet = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                            showLUTImporter = true
                        }
                    },
                    onSelectExternalSSD: {
                        showSettingsSheet = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                            showSSDPicker = true
                        }
                    }
                )
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(l10n.t("done")) { showSettingsSheet = false }
                            .foregroundColor(.noirStone)
                    }
                }
            }
            .preferredColorScheme(.dark)
        }
        .fileImporter(
            isPresented: $showLUTImporter,
            allowedContentTypes: [UTType(filenameExtension: "cube") ?? .data],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let first = urls.first {
                engine.importCubeLUT(from: first)
            }
        }
        .photosPicker(
            isPresented: $showLookMatchPicker,
            selection: $selectedLookMatchItem,
            matching: .images
        )
        .onChange(of: selectedLookMatchItem) { _, newItem in
            guard let newItem else { return }
            selectedLookMatchItem = nil
            Task {
                if let data = try? await newItem.loadTransferable(type: Data.self),
                   let uiImage = UIImage(data: data) {
                    await MainActor.run {
                        engine.extractLookFromImage(uiImage)
                    }
                }
            }
        }
        .overlay(alignment: .center) {
            if let extracted = engine.pendingExtractedLook {
                lookMatchPreviewCard(extracted)
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
            }
        }
        .background(
            Color.clear
                .fileImporter(
                    isPresented: $showSSDPicker,
                    allowedContentTypes: [.folder],
                    allowsMultipleSelection: false
                ) { result in
                    if case .success(let urls) = result, let folder = urls.first {
                        engine.setExternalStorageFolder(folder)
                    }
                }
        )
    }

    // MARK: - PORTRAIT LAYOUT (Authentic Blackmagic Camera Ergonomics × Darklight Matte)

    private var noirPortraitInterface: some View {
        VStack(spacing: 0) {
            // 1. Clean Edge-to-Edge Blackmagic Top Telemetry Bar
            topTelemetryBar

            // 2. Slim Sub-Status Bar: LOG 2 | Dead-Center Single-Line Timer | Quick Monitor Icons
            subStatusRow
                .padding(.top, 4)
                .padding(.horizontal, 12)

            if showTeleprompter {
                TeleprompterOverlayView(scriptText: $teleprompterText, isVisible: $showTeleprompter)
                    .padding(.top, 8)
            }

            Spacer(minLength: 8)

            // Optional Histogram & Luma Waveform cleanly in bottom-left of viewfinder
            if (engine.showHistogram || engine.showWaveform) && activeControl == nil && !showZoomPanel {
                HStack(alignment: .bottom, spacing: 8) {
                    if engine.showWaveform {
                        CineFlowWaveformView(telemetry: engine.telemetry)
                    }
                    if engine.showHistogram {
                        NoirLiveHistogramPill(telemetry: engine.telemetry)
                    }
                    Spacer()
                }
                .padding(.leading, 12)
                .padding(.bottom, 8)
            }

            // 3. Active Control Drawer (LUT scrub with "05" pill / FX / Focus / Zoom / Profiles — REC always visible!)
            if activeControl != nil {
                ManualControlBar(
                    engine: engine,
                    activeControl: $activeControl,
                    onImportLUT: { showLUTImporter = true },
                    onPickLookMatchPhoto: { showLookMatchPicker = true }
                )
                .padding(.bottom, 8)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            } else if showZoomPanel {
                NoirPullOutZoomPanel(
                    engine: engine,
                    onDismiss: {
                        withAnimation(.easeInOut(duration: 0.16)) { showZoomPanel = false }
                    }
                )
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            } else if showProfilesDrawer {
                ProfilesQuickDrawer(
                    engine: engine,
                    onDismiss: {
                        withAnimation(.easeInOut(duration: 0.16)) { showProfilesDrawer = false }
                    }
                )
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }

            // 4. Compact Obsidian Hardware Bottom Dock (exact scale, Leica/ARRI aesthetic!)
            VStack(spacing: 5) {
                compactDockStatusStrip
                    .padding(.horizontal, 14)
                    .padding(.top, 5)

                blackmagicTransportRow
                    .padding(.horizontal, 12)

                blackmagicBottomTabBar
            }
            .background(Color.noirSlate.opacity(0.92))
            .overlay(alignment: .top) {
                Rectangle()
                    .fill(Color.white.opacity(0.10))
                    .frame(height: 0.6)
            }
        }
    }

    // MARK: - LANDSCAPE LAYOUT (Authentic Blackmagic Cinema Horizontal HUD — Top Bar + Centered Single-Line Timer!)

    private var noirLandscapeInterface: some View {
        HStack(spacing: 0) {
            // Left + Center area: Top telemetry bar + dead-center timer + optional drawer
            VStack(spacing: 0) {
                topTelemetryBar

                ZStack {
                    HStack {
                        logTogglePill
                        Spacer()
                        HStack(spacing: 5) {
                            if engine.isThermalWarning {
                                Image(systemName: "flame.fill")
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundColor(.noirRec)
                            }
                            if engine.isRecording {
                                topQuickIcon(icon: "camera.circle", isActive: false) {
                                    engine.captureStillFrame()
                                }
                            } else {
                                topQuickIcon(icon: "rectangle.split.2x1", isActive: engine.isSplitViewEnabled) {
                                    engine.setSplitView(!engine.isSplitViewEnabled)
                                }
                                topQuickIcon(icon: "grid", isActive: gridStyle != .off) {
                                    gridStyle = (gridStyle == .off) ? .thirds : (gridStyle == .thirds ? .crosshair : .off)
                                }
                            }
                        }
                    }

                    NoirTimecodePill(
                        telemetry: engine.telemetry,
                        isRecording: engine.isRecording,
                        isPaused: engine.isPaused,
                        isDualStream: engine.dualStreamRecordEnabled
                    )
                }
                .padding(.top, 6)
                .padding(.horizontal, 12)

                Spacer(minLength: 4)

                if activeControl != nil {
                    ManualControlBar(
                        engine: engine,
                        activeControl: $activeControl,
                        onImportLUT: { showLUTImporter = true },
                        onPickLookMatchPhoto: { showLookMatchPicker = true }
                    )
                    .frame(maxWidth: 500)
                    .padding(.bottom, 8)
                    .transition(.opacity)
                } else if showZoomPanel {
                    NoirPullOutZoomPanel(
                        engine: engine,
                        onDismiss: {
                            withAnimation(.easeInOut(duration: 0.16)) { showZoomPanel = false }
                        }
                    )
                    .frame(maxWidth: 460)
                    .padding(.bottom, 8)
                    .transition(.opacity)
                } else if showProfilesDrawer {
                    ProfilesQuickDrawer(
                        engine: engine,
                        onDismiss: {
                            withAnimation(.easeInOut(duration: 0.16)) { showProfilesDrawer = false }
                        }
                    )
                    .frame(maxWidth: 460)
                    .padding(.bottom, 8)
                    .transition(.opacity)
                }
            }

            // Right Blackmagic Landscape Edge Column: Media/Settings | LUT/Zoom | REC | FX/C1 | Focus/Flip
            VStack(spacing: 8) {
                HStack(spacing: 6) {
                    Button {
                        engine.loadSavedClips()
                        showMediaSheet = true
                    } label: {
                        Image(systemName: "play.rectangle")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundColor(.noirPaper)
                            .frame(width: 40, height: 36)
                            .background(Color.noirMattePanel)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    Button {
                        activeControl = nil
                        showZoomPanel = false
                        showProfilesDrawer = false
                        showSettingsSheet = true
                    } label: {
                        Image(systemName: "gearshape")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundColor(.noirPaper)
                            .frame(width: 40, height: 36)
                            .background(Color.noirMattePanel)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }

                HStack(spacing: 6) {
                    Button {
                        toggleControl(.looks)
                    } label: {
                        Text("LUT")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(activeControl == .looks ? .noirSlate : (engine.isLUTEnabled ? .noirStone : .noirPaper))
                            .frame(width: 40, height: 36)
                            .background(activeControl == .looks ? Color.noirStone : Color.noirMattePanel)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    Button {
                        triggerSelectionHaptic()
                        withAnimation(.easeInOut(duration: 0.15)) {
                            activeControl = nil
                            showProfilesDrawer = false
                            showZoomPanel.toggle()
                        }
                    } label: {
                        Text(String(format: "%.1f×", engine.displayZoomFactor))
                            .font(.system(size: 11, weight: .bold).monospacedDigit())
                            .foregroundColor(showZoomPanel ? .noirSlate : .noirStone)
                            .frame(width: 40, height: 36)
                            .background(showZoomPanel ? Color.noirStone : Color.noirMattePanel)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }

                Spacer(minLength: 2)

                recButtonView

                Spacer(minLength: 2)

                HStack(spacing: 6) {
                    Button {
                        toggleControl(.fx)
                    } label: {
                        Text("FX")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(activeControl == .fx ? .noirSlate : (anyFXActive ? .noirStone : .noirPaper))
                            .frame(width: 40, height: 36)
                            .background(activeControl == .fx ? Color.noirStone : Color.noirMattePanel)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    Button {
                        triggerSelectionHaptic()
                        withAnimation(.easeInOut(duration: 0.15)) {
                            activeControl = nil
                            showZoomPanel = false
                            showProfilesDrawer.toggle()
                        }
                    } label: {
                        Text(engine.activeCustomSlot.map { "C\($0)" } ?? "C1")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(showProfilesDrawer ? .noirSlate : .noirStone)
                            .frame(width: 40, height: 36)
                            .background(showProfilesDrawer ? Color.noirStone : Color.noirMattePanel)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }

                HStack(spacing: 6) {
                    Button {
                        toggleControl(.focus)
                    } label: {
                        Image(systemName: "viewfinder")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundColor(activeControl == .focus ? .noirStone : .noirPaper.opacity(0.85))
                            .frame(width: 40, height: 36)
                            .background(Color.noirMattePanel)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }

                    if engine.isRecording {
                        Button {
                            triggerHaptic(.light)
                            engine.togglePauseRecording()
                        } label: {
                            Image(systemName: engine.isPaused ? "play.fill" : "pause.fill")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundColor(.noirStone)
                                .frame(width: 40, height: 36)
                                .background(Color.noirMattePanel)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                    } else {
                        Button {
                            triggerHaptic(.light)
                            engine.toggleFrontBackCamera()
                        } label: {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundColor(.noirPaper)
                                .frame(width: 40, height: 36)
                                .background(Color.noirMattePanel)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                    }
                }
            }
            .padding(.vertical, 10)
            .padding(.horizontal, 10)
            .background(Color.noirTabBar.opacity(0.90))
        }
    }

    // MARK: - Top Telemetry Bar (FPS | SHUTTER | ISO | WB | TINT | EV)

    private var topTelemetryBar: some View {
        HStack(spacing: 0) {
            telemetryCell(title: "FPS", value: "\(engine.frameRate.rawValue)", control: .fps)
            matteDivider
            telemetryCell(
                title: "SHUTTER",
                value: engine.formattedShutterDisplay,
                control: .shutter
            )
            matteDivider
            telemetryCell(title: "ISO", value: "\(Int(engine.iso))", control: .iso)
            matteDivider
            telemetryCell(
                title: "WB",
                value: engine.isAutoWhiteBalance ? "AUTO" : "\(Int(engine.kelvin))K",
                control: .whiteBalance
            )
            matteDivider
            telemetryCell(
                title: "TINT",
                value: engine.isAutoWhiteBalance ? "AUTO" : String(format: "%+d", Int(engine.tint)),
                control: .tint
            )
            matteDivider
            telemetryCell(title: "EV", value: String(format: "%+.1f", engine.exposureBias), control: .ev)
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 2)
        .background(Color.noirMattePanel.opacity(0.84))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.white.opacity(0.14), lineWidth: 0.75)
        )
        .padding(.horizontal, 8)
        .padding(.top, 2)
        .shadow(color: Color.black.opacity(0.45), radius: 4, x: 0, y: 2)
    }

    private func telemetryCell(title: String, value: String, control: ActiveControl) -> some View {
        let isSelected = (activeControl == control)
        return Button {
            toggleControl(control)
        } label: {
            VStack(spacing: 2) {
                Text(title)
                    .font(.system(size: 9, weight: .medium))
                    .tracking(0.5)
                    .foregroundColor(isSelected ? .noirStone : .noirPaper.opacity(0.58))
                Text(value)
                    .font(.system(size: 15, weight: .medium).monospacedDigit())
                    .foregroundColor(isSelected ? .noirStone : .noirPaper)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .frame(maxWidth: .infinity, minHeight: 42)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.noirStone.opacity(0.18))
                }
            }
        }
        .buttonStyle(.plain)
    }

    private var matteDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.14))
            .frame(width: 0.8, height: 28)
    }

    // MARK: - Sub-Status Row (LOG 2 left | DEAD-CENTER SINGLE-LINE TIMER | Compact Quick Icons right)

    private var subStatusRow: some View {
        ZStack {
            HStack {
                logTogglePill
                Spacer()
                HStack(spacing: 4) {
                    if engine.isThermalWarning {
                        Image(systemName: "flame.fill")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundColor(.noirRec)
                    }
                    if engine.isRecording {
                        topQuickIcon(icon: "camera.circle", isActive: false) {
                            engine.captureStillFrame()
                        }
                    } else {
                        topQuickIcon(icon: "rectangle.split.2x1", isActive: engine.isSplitViewEnabled) {
                            engine.setSplitView(!engine.isSplitViewEnabled)
                        }
                        topQuickIcon(icon: "viewfinder", isActive: activeControl == .focus || !engine.isAutoFocus || engine.isFocusPunchInEnabled) {
                            toggleControl(.focus)
                        }
                        topQuickIcon(icon: "grid", isActive: gridStyle != .off) {
                            gridStyle = (gridStyle == .off) ? .thirds : (gridStyle == .thirds ? .crosshair : .off)
                        }
                    }
                }
            }

            // Strictly centered horizontally at top, single-line (never wraps!)
            NoirTimecodePill(
                telemetry: engine.telemetry,
                isRecording: engine.isRecording,
                isPaused: engine.isPaused,
                isDualStream: engine.dualStreamRecordEnabled
            )
        }
    }

    private func topQuickIcon(icon: String, isActive: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 15.5, weight: .regular))
                .foregroundColor(isActive ? .noirStone : .noirPaper.opacity(0.86))
                .frame(width: 31, height: 31)
                .background(Color.noirMattePanel)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .stroke(isActive ? Color.noirStone.opacity(0.68) : Color.white.opacity(0.14), lineWidth: 0.75)
                )
        }
        .buttonStyle(.plain)
    }

    /// Always 10-bit Apple Log 2 (NO Rec.709 switch!). Tap to preview RAW Log vs Graded LUT.
    private var logTogglePill: some View {
        Button {
            triggerSelectionHaptic()
            isBypassingLUT.toggle()
            engine.setLUTPreviewBypass(isBypassingLUT)
        } label: {
            HStack(spacing: 5) {
                Circle()
                    .fill(isBypassingLUT ? Color.noirRec : Color.noirStone)
                    .frame(width: 5.5, height: 5.5)
                    .shadow(color: (isBypassingLUT ? Color.noirRec : Color.noirStone).opacity(0.65), radius: 2.5)
                Text(isBypassingLUT ? "RAW \(engine.activeLogLabel)" : engine.activeLogLabel)
                    .font(.system(size: 10.5, weight: .bold))
                    .tracking(0.5)
                    .foregroundColor(isBypassingLUT ? .white : .noirPaper)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5.5)
            .background(Color.noirMattePanel)
            .clipShape(Capsule())
            .overlay(
                Capsule().stroke(Color.white.opacity(0.15), lineWidth: 0.75)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Direct Blackmagic Optical Lens Strip (0.5× | 1× | 2× | Tele + Tap Active for Smooth Zoom)

    private var blackmagicLensStrip: some View {
        var presets: [(id: String, label: String, mm: Int)] = []
        if engine.hasUltraWideLens {
            presets.append(("uw", "0.5×", 16))
        }
        presets.append(("w1", "1×", 24))
        presets.append(("w2", "2×", 50))
        if engine.hasTelephotoLens {
            presets.append(("tele", engine.telephotoLabel, 120))
        }

        return HStack(spacing: 6) {
            if !engine.isFrontCamera {
                ForEach(presets, id: \.id) { item in
                    let isSelected = (engine.activeLensButtonID == item.id)
                    Button {
                        triggerSelectionHaptic()
                        if isSelected {
                            withAnimation(.easeInOut(duration: 0.16)) { showZoomPanel = true }
                        } else {
                            engine.selectFocalLength(item.mm)
                        }
                    } label: {
                        Text(isSelected ? String(format: "%.1f×", engine.displayZoomFactor) : item.label)
                            .font(.system(size: 12.5, weight: .bold).monospacedDigit())
                            .foregroundColor(isSelected ? .noirSlate : .noirPaper.opacity(0.88))
                            .frame(minWidth: 40, minHeight: 32)
                            .padding(.horizontal, isSelected ? 6 : 2)
                            .background {
                                if isSelected {
                                    Capsule().fill(Color.noirStone)
                                } else {
                                    Capsule().fill(Color.noirMattePanel)
                                }
                            }
                    }
                    .disabled(engine.isRecording && !isSelected)
                    .opacity((engine.isRecording && !isSelected) ? 0.45 : 1.0)
                }
            } else {
                pullUpZoomHandle
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(Color.noirSlate.opacity(0.55))
        .clipShape(Capsule())
    }

    // MARK: - Right Blackmagic-Clarity Icon Rail (LUT | FX | FOCUS | FALSE | GRID)

    private var rightBlackmagicRail: some View {
        VStack(spacing: 6) {
            bmRailButton(
                icon: "cube",
                label: "LUT",
                isActive: activeControl == .looks || (engine.isLUTEnabled && engine.selectedLook.id != "none")
            ) { toggleControl(.looks) }

            bmRailButton(
                icon: "sparkles",
                label: "FX",
                isActive: activeControl == .fx || anyFXActive
            ) { toggleControl(.fx) }

            bmRailButton(
                icon: "viewfinder",
                label: "FOCUS",
                isActive: activeControl == .focus || !engine.isAutoFocus
            ) { toggleControl(.focus) }

            bmRailButton(
                icon: "thermometer.medium",
                label: "FALSE",
                isActive: engine.showFalseColor
            ) { engine.setMonitoring(falseColor: !engine.showFalseColor) }

            bmRailButton(
                icon: "grid",
                label: "GRID",
                isActive: gridStyle != .off
            ) { gridStyle = (gridStyle == .off) ? .thirds : (gridStyle == .thirds ? .crosshair : .off) }
        }
        .padding(.vertical, 7)
        .padding(.horizontal, 5)
        .background(Color.noirMattePanel)
        .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .stroke(Color.white.opacity(0.14), lineWidth: 0.8)
        )
    }

    private func bmRailButton(icon: String, label: String, isActive: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 18.5, weight: .regular))
                Text(label)
                    .font(.system(size: 8.5, weight: .semibold))
                    .tracking(0.2)
            }
            .foregroundColor(isActive ? .noirStone : .white.opacity(0.84))
            .frame(width: 44, height: 46)
            .background {
                if isActive {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.noirStone.opacity(0.18))
                }
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: - Hidden Pull-Up Zoom Handle (Blackmagic single-button pull-out)

    private var pullUpZoomHandle: some View {
        Button {
            triggerSelectionHaptic()
            withAnimation(.easeInOut(duration: 0.16)) {
                showZoomPanel.toggle()
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: showZoomPanel ? "chevron.down" : "chevron.up")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(.noirStone)
                Text(String(format: "%.1f×", engine.displayZoomFactor))
                    .font(.system(size: 13.5, weight: .bold).monospacedDigit())
                    .foregroundColor(.noirPaper)
                if !engine.isFrontCamera {
                    Text("\(engine.displayFocalLengthMM)mm")
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundColor(.noirStoneMuted)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(Color.noirMattePanel)
            .clipShape(Capsule())
            .overlay(
                Capsule().stroke(Color.noirStone.opacity(0.32), lineWidth: 0.9)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Preset + Hold-to-Compare + FX Row

    private var presetAndFXRow: some View {
        HStack(spacing: 6) {
            HStack(spacing: 2) {
                Button {
                    triggerSelectionHaptic()
                    stepPreset(delta: -1)
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.noirStone)
                        .frame(width: 26, height: 32)
                }

                Button {
                    toggleControl(.looks)
                } label: {
                    let presetName = engine.selectedLook.id != "none"
                        ? engine.selectedLook.name
                        : (engine.availableLooks.first(where: { $0.id != "none" })?.name ?? "LUT")
                    Text(isBypassingLUT ? "RAW \(engine.activeLogLabel)" : presetName)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(isBypassingLUT ? .noirStone : (engine.isLUTEnabled ? .white : .white.opacity(0.55)))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                }

                // Side-by-side OFF | ON LUT toggle right next to the preset selector!
                HStack(spacing: 1) {
                    Button {
                        triggerSelectionHaptic()
                        engine.setLUTEnabled(false)
                    } label: {
                        Text("OFF")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundColor(!engine.isLUTEnabled ? .black : .white.opacity(0.65))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4.5)
                            .background {
                                if !engine.isLUTEnabled { Capsule().fill(Color.white.opacity(0.9)) }
                            }
                    }
                    Button {
                        triggerSelectionHaptic()
                        engine.setLUTEnabled(true)
                    } label: {
                        Text("ON")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundColor(engine.isLUTEnabled ? .black : .white.opacity(0.65))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4.5)
                            .background {
                                if engine.isLUTEnabled { Capsule().fill(Color.noirStone) }
                            }
                    }
                }
                .padding(2)
                .background(Color.white.opacity(0.10))
                .clipShape(Capsule())

                Button {
                    triggerSelectionHaptic()
                    stepPreset(delta: 1)
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.noirStone)
                        .frame(width: 26, height: 32)
                }
            }
            .padding(.horizontal, 4)
            .frame(height: 34)
            .background(Color.noirMattePanel)
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .stroke(Color.noirStone.opacity(0.20), lineWidth: 0.8)
            )

            Button {
                toggleControl(.fx)
            } label: {
                Text(fxBadgeText)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(anyFXActive ? .noirStone : .white.opacity(0.75))
                    .lineLimit(1)
                    .padding(.horizontal, 11)
                    .frame(height: 34)
                    .background(Color.noirMattePanel)
                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .stroke(
                                anyFXActive ? Color.noirStone.opacity(0.55) : Color.noirStone.opacity(0.20),
                                lineWidth: 0.8
                            )
                    )
            }
        }
    }

    private var anyFXActive: Bool {
        engine.isBloomEnabled || engine.isHalationEnabled || engine.isGrainEnabled || engine.anamorphicStretch > 0.005 || engine.isVirtualAnamorphicEnabled || (engine.printProfile != .off && engine.printAmount > 0.005) || engine.filmCompression > 0.005
    }

    private var fxBadgeText: String {
        if anyFXActive {
            var parts: [String] = []
            if engine.anamorphicStretch > 0.005 || engine.isVirtualAnamorphicEnabled { parts.append("A") }
            if engine.isBloomEnabled { parts.append("B") }
            if engine.isHalationEnabled { parts.append("H") }
            if engine.isGrainEnabled { parts.append("G") }
            if engine.printProfile != .off && engine.printAmount > 0.005 { parts.append("P") }
            if engine.filmCompression > 0.005 { parts.append("C") }
            return parts.isEmpty ? "FX" : "FX · " + parts.joined(separator: "+")
        }
        return "FX"
    }

    // MARK: - Blackmagic Transport Row & Shared REC Button

    private var recButtonView: some View {
        Button {
            triggerHaptic(.medium)
            engine.toggleRecording()
        } label: {
            ZStack {
                // Brushed champagne-gold metallic outer bezel ring (exact 64x64 scale!)
                Circle()
                    .stroke(LinearGradient.luxGoldRing, lineWidth: 4.5)
                    .frame(width: 62, height: 62)
                    .shadow(color: Color.noirStone.opacity(0.28), radius: 4, x: 0, y: 1)

                Circle()
                    .stroke(Color.black.opacity(0.55), lineWidth: 1.0)
                    .frame(width: 55, height: 55)

                if engine.isRecording {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(LinearGradient.luxRubyCenter)
                        .frame(width: 26, height: 26)
                        .shadow(color: Color.noirRec.opacity(0.55), radius: 6)
                } else {
                    Circle()
                        .fill(LinearGradient.luxRubyCenter)
                        .frame(width: 48, height: 48)
                        .shadow(color: Color.noirRec.opacity(0.45), radius: 6)
                }
            }
            .animation(.easeInOut(duration: 0.16), value: engine.isRecording)
        }
    }

    /// Compact status header inside bottom dock: mini stereo audio VU left + storage/res/battery right
    private var compactDockStatusStrip: some View {
        HStack(spacing: 8) {
            MiniInlineAudioMeter(telemetry: engine.telemetry)
            Spacer()
            Text("\(engine.freeStorageGBText) · \(engine.resolution.rawValue) \(engine.frameRate.rawValue) · \(engine.batteryPercent)%")
                .font(.system(size: 10, weight: .semibold).monospacedDigit())
                .foregroundColor(.noirStoneMuted)
                .lineLimit(1)
        }
    }

    private var blackmagicTransportRow: some View {
        HStack(spacing: 8) {
            // LEFT OF REC: [ FX ] + [ 1.0x ZOOM ]
            Button {
                toggleControl(.fx)
            } label: {
                ZStack(alignment: .topLeading) {
                    VStack(spacing: 1.5) {
                        Text("FX")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundColor(activeControl == .fx ? .noirSlate : .noirPaper)
                        Text(anyFXActive ? "ON" : "OFF")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundColor(activeControl == .fx ? .noirSlate.opacity(0.8) : (anyFXActive ? .noirTeal : .noirStoneMuted))
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 42)

                    Circle()
                        .fill(anyFXActive ? Color.noirTeal : Color.noirPaper.opacity(0.22))
                        .frame(width: 5, height: 5)
                        .shadow(color: anyFXActive ? Color.noirTeal.opacity(0.75) : .clear, radius: 2.5)
                        .padding(.top, 6)
                        .padding(.leading, 7)
                }
                .background(activeControl == .fx ? Color.noirStone : Color.bmElevated.opacity(0.90))
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .stroke(activeControl == .fx ? Color.noirStone : (anyFXActive ? Color.noirTeal.opacity(0.45) : Color.white.opacity(0.14)), lineWidth: 0.9)
                )
            }
            .buttonStyle(.plain)

            Button {
                triggerSelectionHaptic()
                withAnimation(.easeInOut(duration: 0.16)) {
                    activeControl = nil
                    showProfilesDrawer = false
                    showZoomPanel.toggle()
                }
            } label: {
                VStack(spacing: 1.5) {
                    Text(String(format: "%.1f×", engine.displayZoomFactor))
                        .font(.system(size: 12.5, weight: .bold).monospacedDigit())
                        .foregroundColor(showZoomPanel ? .noirSlate : .noirPaper)
                    Text("ZOOM")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundColor(showZoomPanel ? .noirSlate.opacity(0.8) : .noirStoneMuted)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 42)
                .background(showZoomPanel ? Color.noirStone : Color.bmElevated.opacity(0.90))
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .stroke(
                            showZoomPanel ? Color.noirStone : Color.white.opacity(0.22),
                            style: showZoomPanel ? StrokeStyle(lineWidth: 0.9) : StrokeStyle(lineWidth: 0.8, dash: [2.5, 2.0])
                        )
                )
            }
            .buttonStyle(.plain)

            // CENTER: REC
            recButtonView
                .padding(.horizontal, 4)

            // RIGHT OF REC: [ LUT ] + [ Flip / Pause ]
            Button {
                toggleControl(.looks)
            } label: {
                ZStack(alignment: .topTrailing) {
                    VStack(spacing: 1.5) {
                        Text("LUT")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundColor(activeControl == .looks ? .noirSlate : (engine.isLUTEnabled ? .noirStone : .noirPaper))
                        Text(engine.isLUTEnabled ? "ON" : "OFF")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundColor(activeControl == .looks ? .noirSlate.opacity(0.8) : (engine.isLUTEnabled ? .noirStone.opacity(0.9) : .noirStoneMuted))
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 42)

                    Circle()
                        .fill(engine.isLUTEnabled ? Color.noirStone : Color.noirPaper.opacity(0.22))
                        .frame(width: 5, height: 5)
                        .shadow(color: engine.isLUTEnabled ? Color.noirStone.opacity(0.80) : .clear, radius: 2.5)
                        .padding(.top, 6)
                        .padding(.trailing, 7)
                }
                .background(activeControl == .looks ? Color.noirStone : Color.bmElevated.opacity(0.90))
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .stroke(
                            activeControl == .looks ? Color.noirStone : (engine.isLUTEnabled ? Color.noirStone.opacity(0.62) : Color.white.opacity(0.14)),
                            lineWidth: engine.isLUTEnabled ? 1.0 : 0.9
                        )
                )
                .shadow(color: engine.isLUTEnabled ? Color.noirStone.opacity(0.16) : .clear, radius: 4)
            }
            .buttonStyle(.plain)

            if engine.isRecording {
                Button {
                    triggerHaptic(.light)
                    engine.togglePauseRecording()
                } label: {
                    Image(systemName: engine.isPaused ? "play.fill" : "pause.fill")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundColor(.noirStone)
                        .frame(maxWidth: .infinity)
                        .frame(height: 42)
                        .background(Color.bmElevated.opacity(0.90))
                        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .stroke(Color.noirStone.opacity(0.45), lineWidth: 0.9)
                        )
                }
                .buttonStyle(.plain)
            } else {
                Button {
                    triggerHaptic(.light)
                    engine.toggleFrontBackCamera()
                } label: {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundColor(.noirPaper)
                        .frame(maxWidth: .infinity)
                        .frame(height: 42)
                        .background(Color.bmElevated.opacity(0.90))
                        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .stroke(Color.white.opacity(0.14), lineWidth: 0.9)
                        )
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Signature Blackmagic 4-Tab Bottom Navigation Bar (Camera | Media | Profiles | Settings)

    private var blackmagicBottomTabBar: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(Color.noirStone.opacity(0.22))
                .frame(height: 0.8)

            HStack(spacing: 0) {
                bottomTabButton(icon: "camera", title: l10n.t("tab_camera"), isActive: !showProfilesDrawer && !showMediaSheet && !showSettingsSheet) {
                    withAnimation(.easeInOut(duration: 0.14)) {
                        activeControl = nil
                        showZoomPanel = false
                        showProfilesDrawer = false
                    }
                }

                bottomTabButton(icon: "play.rectangle", title: l10n.t("tab_media"), isActive: showMediaSheet) {
                    engine.loadSavedClips()
                    showMediaSheet = true
                }

                bottomTabButton(icon: "square.stack.3d.up", title: l10n.t("tab_profiles"), isActive: showProfilesDrawer) {
                    triggerSelectionHaptic()
                    withAnimation(.easeInOut(duration: 0.15)) {
                        activeControl = nil
                        showZoomPanel = false
                        showProfilesDrawer.toggle()
                    }
                }

                bottomTabButton(icon: "gearshape", title: l10n.t("tab_settings"), isActive: showSettingsSheet) {
                    activeControl = nil
                    showZoomPanel = false
                    showProfilesDrawer = false
                    showSettingsSheet = true
                }
            }
            .padding(.top, 5)
            .padding(.bottom, 2)
            .background(Color.noirTabBar.opacity(0.84))
        }
    }

    private func bottomTabButton(icon: String, title: String, isActive: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Capsule()
                    .fill(isActive ? Color.noirStone : Color.clear)
                    .frame(width: 30, height: 1.8)
                    .shadow(color: isActive ? Color.noirStone.opacity(0.75) : .clear, radius: 4, y: 1)
                    .padding(.bottom, 1)
                Image(systemName: icon)
                    .font(.system(size: 19, weight: .regular))
                Text(title)
                    .font(.system(size: 10.5, weight: isActive ? .semibold : .regular))
                    .tracking(0.2)
            }
            .foregroundColor(isActive ? .noirStone : .noirPaper.opacity(0.62))
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Helpers

    private func toggleControl(_ control: ActiveControl) {
        triggerSelectionHaptic()
        withAnimation(.easeInOut(duration: 0.15)) {
            showZoomPanel = false
            showProfilesDrawer = false
            activeControl = (activeControl == control) ? nil : control
        }
    }

    private func stepPreset(delta: Int) {
        let looks = engine.availableLooks
        guard !looks.isEmpty else { return }
        if isBypassingLUT {
            isBypassingLUT = false
            engine.setLUTPreviewBypass(false)
        }
        let idx = looks.firstIndex(where: { $0.id == engine.selectedLook.id }) ?? 0
        let next = (idx + delta + looks.count) % looks.count
        engine.selectLook(looks[next])
    }

    private func triggerHaptic(_ style: UIImpactFeedbackGenerator.FeedbackStyle) {
        UIImpactFeedbackGenerator(style: style).impactOccurred()
    }

    private func triggerSelectionHaptic() {
        UISelectionFeedbackGenerator().selectionChanged()
    }

    private var cleanViewOverlay: some View {
        VStack {
            HStack {
                if engine.isRecording {
                    NoirTimecodePill(
                        telemetry: engine.telemetry,
                        isRecording: engine.isRecording,
                        isPaused: engine.isPaused,
                        isDualStream: engine.dualStreamRecordEnabled
                    )
                }
                Spacer()
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) { isCleanView = false }
                } label: {
                    Image(systemName: "eye")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.noirStone)
                        .frame(width: 34, height: 34)
                        .background(Color.noirMattePanel)
                        .clipShape(Circle())
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            Spacer()
        }
    }

    private func lookMatchPreviewCard(_ extracted: ExtractedLookResult) -> some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                Image(uiImage: extracted.thumbnail)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 84, height: 58)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(Color.noirStone.opacity(0.45), lineWidth: 1)
                    )

                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(l10n.t("look_match_ready"))
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundColor(.noirPaper)
                        Spacer()
                        Button {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                engine.dismissPendingExtractedLook()
                            }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundColor(.noirPaper.opacity(0.7))
                                .frame(width: 24, height: 24)
                                .background(Color.white.opacity(0.10))
                                .clipShape(Circle())
                        }
                    }

                    Text("\(extracted.name) · 3D 33×33")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundColor(.noirStoneMuted)

                    HStack(spacing: 7) {
                        ForEach(0..<extracted.swatches.count, id: \.self) { idx in
                            let s = extracted.swatches[idx]
                            Circle()
                                .fill(Color(red: Double(s.x), green: Double(s.y), blue: Double(s.z)))
                                .frame(width: 20, height: 20)
                                .overlay(Circle().stroke(Color.noirPaper.opacity(0.35), lineWidth: 0.8))
                        }
                    }
                }
            }

            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    engine.applyPendingExtractedLook()
                }
            } label: {
                Text(l10n.t("look_match_apply"))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(.noirSlate)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(Color.noirStone)
                    .clipShape(Capsule())
            }
        }
        .padding(14)
        .frame(maxWidth: 320)
        .background(Color.noirSlate.opacity(0.95))
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(Color.noirStone.opacity(0.45), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.55), radius: 20, y: 10)
    }

    private var permissionPlaceholder: some View {
        VStack(spacing: 16) {
            Text("KINO")
                .font(.system(size: 23, weight: .medium))
                .tracking(4.5)
                .foregroundColor(.noirStone)

            Text(engine.permissionError ?? l10n.t("perm_msg"))
                .font(.system(size: 14))
                .foregroundColor(.white.opacity(0.75))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 36)

            Button {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            } label: {
                Text(l10n.t("open_settings"))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.black)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 12)
                    .background(Color.noirStone)
                    .clipShape(Capsule())
            }
        }
    }
}

// MARK: - Rock-Solid Zero-Glitch Pull-Out Zoom & Optical Lens Panel

struct NoirPullOutZoomPanel: View {
    @ObservedObject var engine: CameraEngine
    @ObservedObject private var l10n = L10n.shared
    let onDismiss: () -> Void

    private let opticalPresets: [(label: String, factor: CGFloat, mm: Int)] = [
        ("0.5×", 0.5, 16),
        ("1×",   1.0, 24),
        ("2×",   2.0, 50),
        ("5×",   5.0, 120)
    ]

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text("\(L10n.shared.t("zoom_title")) · \(String(format: "%.1f×", engine.displayZoomFactor)) (\(engine.displayFocalLengthMM) mm)")
                    .font(.system(size: 10.5, weight: .bold))
                    .tracking(0.5)
                    .foregroundColor(.noirStone)

                Spacer()

                Button {
                    engine.setSmoothActiveLensZoom(1.0)
                } label: {
                    Text("1.0×")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(.white.opacity(0.75))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.white.opacity(0.10))
                        .clipShape(Capsule())
                }

                Button(action: onDismiss) {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.noirStone)
                        .frame(width: 24, height: 24)
                        .background(Color.white.opacity(0.10))
                        .clipShape(Circle())
                }
            }

            // Blackmagic-style visual cinema zoom tick-ruler (shows at a glance how far zoomed in or out!)
            BlackmagicZoomRuler(
                value: Binding(
                    get: { Double(min(max(engine.zoomFactor, 1.0), 6.0)) },
                    set: { engine.setSmoothActiveLensZoom(CGFloat($0)) }
                ),
                baseMultiplier: currentBaseMultiplier
            )

            // Physical Apple Log 2 optical lens switcher (disabled only while actively recording)
            if !engine.isFrontCamera {
                HStack(spacing: 8) {
                    ForEach(availableOpticalPresets, id: \.id) { item in
                        let isSelected = (engine.activeLensButtonID == item.id)
                        Button {
                            UISelectionFeedbackGenerator().selectionChanged()
                            engine.selectFocalLength(item.mm)
                        } label: {
                            Text(item.label)
                                .font(.system(size: 11.5, weight: .bold))
                                .foregroundColor(isSelected ? .noirSlate : .noirPaper.opacity(0.85))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 7)
                                .background {
                                    if isSelected {
                                        Capsule().fill(Color.noirStone)
                                    } else {
                                        Capsule().fill(Color.noirPaper.opacity(0.10))
                                    }
                                }
                        }
                        .disabled(engine.isRecording)
                        .opacity(engine.isRecording ? 0.45 : 1.0)
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(Color.noirMattePanel)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.noirStone.opacity(0.28), lineWidth: 0.8)
        )
    }

    private var currentBaseMultiplier: Double {
        if engine.isFrontCamera { return 1.0 }
        if engine.selectedLens?.deviceType == .builtInUltraWideCamera { return 0.5 }
        if engine.selectedLens?.deviceType == .builtInTelephotoCamera { return Double(engine.telephotoOpticalFactor) }
        return 1.0
    }

    private var availableOpticalPresets: [(id: String, label: String, mm: Int)] {
        var list: [(id: String, label: String, mm: Int)] = []
        if engine.hasUltraWideLens { list.append(("uw", "0.5×", 16)) }
        list.append(("w1", "1×", 24))
        list.append(("w2", "2×", 50))
        if engine.hasTelephotoLens { list.append(("tele", engine.telephotoLabel, 120)) }
        return list
    }
}

/// Straight horizontal Blackmagic-style zoom slider with ruler ticks & circular thumb (1x ... 6x on active lens)
private struct BlackmagicZoomRuler: View {
    @Binding var value: Double
    let baseMultiplier: Double
    @State private var lastTickInt: Int = 1

    private let minVal: Double = 1.0
    private let maxVal: Double = 6.0
    private let tickCount: Int = 25

    var body: some View {
        VStack(spacing: 4) {
            GeometryReader { geo in
                let w = max(geo.size.width, 1)
                let pad: CGFloat = 10
                let trackW = max(1, w - pad * 2)
                let norm = min(max((value - minVal) / (maxVal - minVal), 0), 1)
                let thumbX = pad + trackW * CGFloat(norm)

                ZStack(alignment: .leading) {
                    // Straight linear base track
                    Capsule()
                        .fill(Color.noirPaper.opacity(0.18))
                        .frame(height: 4)
                        .padding(.horizontal, pad)

                    // Straight active champagne progress line
                    Capsule()
                        .fill(Color.noirStone)
                        .frame(width: max(4, thumbX - pad), height: 4)
                        .padding(.leading, pad)

                    // Precision vertical ruler ticks below the straight line
                    HStack(spacing: 0) {
                        ForEach(0...tickCount, id: \.self) { i in
                            let isMajor = (i % 5 == 0)
                            let frac = Double(i) / Double(tickCount)
                            let active = frac <= norm + 0.005
                            Rectangle()
                                .fill(active ? Color.noirStone : Color.noirPaper.opacity(isMajor ? 0.42 : 0.20))
                                .frame(width: isMajor ? 1.5 : 1.0, height: isMajor ? 10 : 6)
                            if i < tickCount {
                                Spacer(minLength: 0)
                            }
                        }
                    }
                    .padding(.horizontal, pad)
                    .offset(y: 11)

                    // Circular warm champagne thumb with dark center dot
                    ZStack {
                        Circle()
                            .fill(Color.noirStone)
                            .frame(width: 20, height: 20)
                            .shadow(color: Color.noirStone.opacity(0.45), radius: 4)
                        Circle()
                            .fill(Color.noirSlate)
                            .frame(width: 8, height: 8)
                    }
                    .offset(x: thumbX - 10)
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { drag in
                            let ratio = min(max(Double((drag.location.x - pad) / trackW), 0.0), 1.0)
                            let nextVal = minVal + ratio * (maxVal - minVal)
                            value = nextVal
                            let whole = Int(nextVal.rounded())
                            if whole != lastTickInt {
                                lastTickInt = whole
                                UISelectionFeedbackGenerator().selectionChanged()
                            }
                        }
                )
            }
            .frame(height: 32)

            // Scale labels below the straight slider
            HStack {
                ForEach([1.0, 2.0, 3.0, 4.0, 5.0, 6.0], id: \.self) { step in
                    let shown = step * baseMultiplier
                    Text(shown < 1.0 ? String(format: "%.1f×", shown) : "\(Int(shown.rounded()))×")
                        .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                        .foregroundColor(.noirPaper.opacity(0.55))
                    if step < 6.0 { Spacer() }
                }
            }
            .padding(.horizontal, 6)
        }
    }
}

/// Quick Profiles Drawer (3rd bottom tab: C1 / C2 / C3 + 5 Color Spaces in 1 tap!)
private struct ProfilesQuickDrawer: View {
    @ObservedObject var engine: CameraEngine
    @ObservedObject private var l10n = L10n.shared
    let onDismiss: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text(L10n.shared.t("hdr_custom_presets"))
                    .font(.system(size: 10.5, weight: .bold))
                    .tracking(0.5)
                    .foregroundColor(.noirStone)
                Spacer()
                Button(action: onDismiss) {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.noirStone)
                        .frame(width: 24, height: 24)
                        .background(Color.noirPaper.opacity(0.10))
                        .clipShape(Circle())
                }
            }

            HStack(spacing: 8) {
                ForEach([1, 2, 3], id: \.self) { slot in
                    let saved = engine.hasCustomPreset(slot: slot)
                    let active = (engine.activeCustomSlot == slot)
                    Text("C\(slot)")
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundColor(active ? .noirSlate : (saved ? .noirPaper : .noirPaper.opacity(0.48)))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(active ? Color.noirStone : Color.noirPaper.opacity(0.10))
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(saved ? Color.noirStone.opacity(0.45) : Color.clear, lineWidth: 0.8)
                        )
                        .onTapGesture { engine.loadCustomPreset(slot: slot) }
                        .onLongPressGesture(minimumDuration: 0.45) { engine.saveCustomPreset(slot: slot) }
                }
            }

            // Quick 5 Color Spaces row
            HStack(spacing: 6) {
                ForEach(ColorProfileOption.allCases) { profile in
                    let sel = (engine.colorProfile == profile)
                    Button {
                        UISelectionFeedbackGenerator().selectionChanged()
                        engine.setColorProfile(profile)
                    } label: {
                        Text(profile.shortBadge)
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundColor(sel ? .noirSlate : .noirPaper.opacity(0.82))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(sel ? Color.noirStone : Color.noirPaper.opacity(0.09))
                            .clipShape(Capsule())
                    }
                    .disabled(engine.isRecording)
                    .opacity(engine.isRecording ? 0.45 : 1.0)
                }
            }

            Text(L10n.shared.t("preset_save_hint"))
                .font(.system(size: 10))
                .foregroundColor(.noirStoneMuted)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(Color.noirMattePanel)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.noirStone.opacity(0.28), lineWidth: 0.8)
        )
    }
}

/// Ultra-slim inline audio VU meter for the bottom dock header strip
private struct MiniInlineAudioMeter: View {
    @ObservedObject var telemetry: LiveTelemetryStore
    private let segments = 12

    var body: some View {
        HStack(spacing: 2.5) {
            ForEach(0..<segments, id: \.self) { idx in
                let threshold = Float(idx + 1) / Float(segments)
                let active = telemetry.audioLevelNormalized >= threshold - 0.04
                let col: Color = {
                    guard active else { return Color.noirPaper.opacity(0.12) }
                    if idx >= 10 { return .noirRec }
                    if idx >= 7 { return .noirStone }
                    return .noirTeal
                }()
                RoundedRectangle(cornerRadius: 1)
                    .fill(col)
                    .frame(width: 6, height: 5)
            }
        }
    }
}

// MARK: - Isolated High-Frequency Subviews (Zero Parent Re-Layouts!)

private struct NoirTimecodePill: View {
    @ObservedObject var telemetry: LiveTelemetryStore
    let isRecording: Bool
    let isPaused: Bool
    var isDualStream: Bool = false

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(isRecording ? (isPaused ? Color.noirStone : Color.noirRec) : Color.noirRec.opacity(0.75))
                .frame(width: isRecording ? 8 : 6.5, height: isRecording ? 8 : 6.5)

            Text(telemetry.timecodeString)
                .font(.system(size: isRecording ? 16.5 : 15, weight: .semibold).monospacedDigit())
                .foregroundColor(isRecording ? .noirStone : .noirPaper)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)

            if isDualStream {
                Text("DUAL")
                    .font(.system(size: 9, weight: .bold))
                    .tracking(0.4)
                    .foregroundColor(.noirPaper)
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 2)
                    .background(Color.noirStone.opacity(0.32))
                    .clipShape(Capsule())
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 6)
        .background(Color.noirSlate.opacity(0.76))
        .clipShape(Capsule())
        .overlay(
            Capsule().stroke(isRecording ? Color.noirRec.opacity(0.65) : Color.noirPaper.opacity(0.16), lineWidth: 0.8)
        )
        .fixedSize(horizontal: true, vertical: false)
    }
}

private struct NoirAudioMeterContainer: View {
    @ObservedObject var telemetry: LiveTelemetryStore

    var body: some View {
        HorizontalAudioMeterView(level: telemetry.audioLevelNormalized)
    }
}

private struct NoirLiveHistogramPill: View {
    @ObservedObject var telemetry: LiveTelemetryStore

    var body: some View {
        HistogramView(bins: telemetry.histogramBins)
    }
}
