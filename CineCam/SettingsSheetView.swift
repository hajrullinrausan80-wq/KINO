import SwiftUI

struct SettingsSheetView: View {
    @ObservedObject var engine: CameraEngine
    @ObservedObject private var l10n = L10n.shared
    @State private var selectedLUTCategory: LUTCategory = .all
    @Binding var aspectGuide: AspectGuide
    @Binding var gridStyle: GridStyle
    @Binding var showTeleprompter: Bool
    let onImportLUT: () -> Void
    let onSelectExternalSSD: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                userGuideBannerLink
                recordSettings
                proAssistantsSettings
                colorAndLUTSettings
                monitorSettings
                audioSettings
                languageAndAboutSettings
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 16)
        }
        .background(Color.bmBackground)
        .navigationTitle(l10n.t("tab_settings"))
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear {
            engine.savePersistedPreferences()
        }
    }

    private var userGuideBannerLink: some View {
        NavigationLink(destination: UserGuideView()) {
            HStack(spacing: 12) {
                Image(systemName: "book.pages.fill")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundColor(.noirSlate)
                    .frame(width: 40, height: 40)
                    .background(Color.noirStone)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    Text(l10n.t("guide_title"))
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundColor(.noirPaper)
                    Text(l10n.t("guide_subtitle"))
                        .font(.system(size: 12))
                        .foregroundColor(.noirPaper.opacity(0.62))
                        .lineLimit(2)
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.noirStone)
            }
            .padding(12)
            .background(Color.bmPanel)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Color.noirStone.opacity(0.32), lineWidth: 0.9)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - 1b. 6 New Pro Assistants (ALL strictly OFF on startup!)

    private var proAssistantsSettings: some View {
        settingsCard(title: l10n.t("hdr_pro_assist")) {
            VStack(spacing: 10) {
                Toggle(l10n.t("lbl_lock_wb_rec"), isOn: $engine.lockWBOnRecord)
                    .tint(.noirStone)
                Toggle(l10n.t("lbl_lock_focus_rec"), isOn: $engine.lockFocusOnRecord)
                    .tint(.noirStone)
                Toggle(l10n.t("lbl_vol_rec"), isOn: $engine.volumeButtonRecord)
                    .tint(.noirStone)
                Toggle(l10n.t("lbl_eco_preview"), isOn: Binding(
                    get: { engine.ecoPreviewMode },
                    set: { engine.setEcoPreviewMode($0) }
                ))
                .tint(.noirStone)
                Toggle(l10n.t("lbl_flash_tally"), isOn: $engine.screenFlashTally)
                    .tint(.noirStone)
                Toggle(l10n.t("lbl_audio_limiter"), isOn: Binding(
                    get: { engine.audioLimiterEnabled },
                    set: { engine.setAudioLimiterEnabled($0) }
                ))
                .tint(.noirStone)
                Toggle(l10n.t("lbl_low_storage_warn"), isOn: $engine.lowStorageWarning)
                    .tint(.noirStone)
                Toggle(l10n.t("lbl_rig_flip"), isOn: Binding(
                    get: { engine.rigFlip180 },
                    set: { engine.setRigFlip180($0) }
                ))
                .tint(.noirStone)
                Toggle(l10n.t("lbl_lens_corr"), isOn: Binding(
                    get: { engine.lensCorrectionEnabled },
                    set: { engine.setLensCorrectionEnabled($0) }
                ))
                .tint(.noirStone)
                Toggle(l10n.t("lbl_rec_beep"), isOn: $engine.recordBeepEnabled)
                    .tint(.noirStone)
            }
            .font(.system(size: 13.5, weight: .medium))
        }
    }

    // MARK: - 1. Record Settings (Blackmagic Pro)

    private var recordSettings: some View {
        VStack(spacing: 12) {
            settingsCard(title: l10n.t("hdr_resolution")) {
                VStack(spacing: 10) {
                    Picker("Resolution", selection: Binding(
                        get: { engine.resolution },
                        set: { engine.setResolution($0) }
                    )) {
                        ForEach(VideoResolution.allCases) { res in
                            Text(res.rawValue).tag(res)
                        }
                    }
                    .pickerStyle(.segmented)

                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                        ForEach(FrameRateOption.allCases) { fps in
                            let selected = (engine.frameRate == fps)
                            Button {
                                engine.setFrameRate(fps)
                            } label: {
                                Text("\(fps.rawValue) fps")
                                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                                    .foregroundColor(selected ? .black : .white.opacity(0.82))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 8)
                                    .background(selected ? Color.noirStone : Color.bmElevated)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                            }
                        }
                    }

                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                        ForEach(VideoCodecOption.allCases) { codec in
                            let selected = (engine.codec == codec)
                            Button {
                                engine.setCodec(codec)
                            } label: {
                                Text(codec.rawValue)
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundColor(selected ? .noirSlate : .noirPaper.opacity(0.85))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 8)
                                    .background(selected ? Color.noirStone : Color.bmElevated)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                            }
                        }
                    }

                    if !engine.codec.isProRes {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(l10n.t("lbl_bitrate"))
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundColor(.noirPaper.opacity(0.75))
                            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                                ForEach(VideoBitrateOption.allCases) { br in
                                    let selected = (engine.videoBitrate == br)
                                    Button {
                                        engine.videoBitrate = br
                                        engine.savePersistedPreferences()
                                    } label: {
                                        Text(br.label)
                                            .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                                            .foregroundColor(selected ? .noirSlate : .noirPaper.opacity(0.85))
                                            .frame(maxWidth: .infinity)
                                            .padding(.vertical, 7)
                                            .background(selected ? Color.noirStone : Color.bmElevated)
                                            .clipShape(RoundedRectangle(cornerRadius: 8))
                                    }
                                }
                            }
                        }
                    }

                    HStack {
                        Text(l10n.t("lbl_clip_limit"))
                            .font(.system(size: 13.5, weight: .medium))
                        Spacer()
                        Picker("", selection: $engine.clipLimit) {
                            ForEach(ClipLimitOption.allCases) { lim in
                                Text(lim.label).tag(lim)
                            }
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 215)
                    }

                    HStack {
                        Text(l10n.t("lbl_orient_lock"))
                            .font(.system(size: 13.5, weight: .medium))
                        Spacer()
                        Picker("", selection: Binding(
                            get: { engine.orientationLock },
                            set: { engine.setOrientationLock($0) }
                        )) {
                            ForEach(OrientationLockOption.allCases) { o in
                                Text(l10n.t(o == .auto ? "orient_auto" : (o == .portrait ? "orient_port" : "orient_land"))).tag(o)
                            }
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 205)
                    }

                    Divider().background(Color.noirPaper.opacity(0.10))

                    Toggle(isOn: Binding(
                        get: { engine.dualStreamRecordEnabled },
                        set: { engine.setDualStreamRecordEnabled($0) }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(l10n.t("dual_stream_title"))
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundColor(.noirPaper)
                            Text(l10n.t("dual_stream_desc"))
                                .font(.system(size: 11.5))
                                .foregroundColor(.noirStoneMuted)
                        }
                    }
                    .tint(.noirStone)
                }
            }

            settingsCard(title: l10n.t("hdr_custom_presets")) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        ForEach([1, 2, 3], id: \.self) { slot in
                            let saved = engine.hasCustomPreset(slot: slot)
                            let active = (engine.activeCustomSlot == slot)
                            Text("C\(slot)")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundColor(active ? .noirSlate : (saved ? .noirPaper : .noirPaper.opacity(0.45)))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(active ? Color.noirStone : Color.bmElevated)
                                .clipShape(RoundedRectangle(cornerRadius: 9))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 9)
                                        .stroke(saved ? Color.noirStone.opacity(0.45) : Color.bmBorder, lineWidth: 0.8)
                                )
                                .onTapGesture {
                                    engine.loadCustomPreset(slot: slot)
                                }
                                .onLongPressGesture(minimumDuration: 0.45) {
                                    engine.saveCustomPreset(slot: slot)
                                }
                        }
                    }
                    Text(l10n.t("preset_save_hint"))
                        .font(.system(size: 11))
                        .foregroundColor(.noirPaper.opacity(0.55))
                }
            }

            settingsCard(title: l10n.t("hdr_shutter_stab")) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(l10n.t("lbl_shutter_unit"))
                            .font(.system(size: 13.5, weight: .medium))
                        Spacer()
                        Picker("", selection: $engine.shutterUnit) {
                            ForEach(ShutterUnitOption.allCases) { unit in
                                Text(unit.rawValue).tag(unit)
                            }
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 136)
                    }

                    HStack {
                        Text(l10n.t("lbl_flicker"))
                            .font(.system(size: 13.5, weight: .medium))
                        Spacer()
                        Picker("", selection: $engine.antiFlicker) {
                            ForEach(AntiFlickerOption.allCases) { hz in
                                Text(hz.label).tag(hz)
                            }
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 136)
                    }

                    HStack {
                        Text(l10n.t("lbl_stab"))
                            .font(.system(size: 13.5, weight: .medium))
                        Spacer()
                        Picker("", selection: Binding(
                            get: { engine.stabilizationMode },
                            set: { engine.setStabilizationMode($0) }
                        )) {
                            ForEach(StabilizationModeOption.allCases) { mode in
                                Text(mode.rawValue).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 165)
                    }
                }
            }

            settingsCard(title: l10n.t("hdr_timecode_save")) {
                VStack(spacing: 10) {
                    HStack {
                        Text(l10n.t("lbl_timecode"))
                            .font(.system(size: 13.5, weight: .medium))
                        Spacer()
                        Picker("", selection: $engine.timecodeMode) {
                            ForEach(TimecodeModeOption.allCases) { tc in
                                Text(tc.rawValue).tag(tc)
                            }
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 136)
                    }

                    Toggle(l10n.t("lbl_save_photos"), isOn: $engine.saveCopyToPhotos)
                        .tint(.noirStone)
                        .font(.system(size: 13.5, weight: .medium))

                    Toggle(l10n.t("lbl_mirror_front"), isOn: Binding(
                        get: { engine.mirrorFrontCamera },
                        set: { engine.setMirrorFrontCamera($0) }
                    ))
                    .tint(.noirStone)
                    .font(.system(size: 13.5, weight: .medium))

                    Toggle(l10n.t("lbl_keep_awake"), isOn: Binding(
                        get: { engine.keepScreenAwake },
                        set: { engine.setKeepScreenAwake($0) }
                    ))
                    .tint(.noirStone)
                    .font(.system(size: 13.5, weight: .medium))
                }
            }

            settingsCard(title: l10n.t("hdr_slate_timer")) {
                VStack(spacing: 10) {
                    HStack {
                        Text(l10n.t("lbl_self_timer"))
                            .font(.system(size: 13.5, weight: .medium))
                        Spacer()
                        Picker("", selection: $engine.selfTimer) {
                            ForEach(SelfTimerOption.allCases) { opt in
                                Text(opt.label).tag(opt)
                            }
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 195)
                    }

                    HStack {
                        Text(l10n.t("lbl_cam_id"))
                            .font(.system(size: 13.5, weight: .medium))
                        Spacer()
                        Picker("", selection: $engine.cameraID) {
                            ForEach(["A", "B", "C"], id: \.self) { cid in
                                Text("Cam \(cid)").tag(cid)
                            }
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 185)
                    }

                    Stepper(value: $engine.reelNumber, in: 1...999) {
                        HStack {
                            Text(l10n.t("lbl_reel"))
                                .font(.system(size: 13.5, weight: .medium))
                            Spacer()
                            Text(String(format: "R%03d", engine.reelNumber))
                                .font(.system(size: 13.5, weight: .semibold).monospacedDigit())
                                .foregroundColor(.noirStone)
                        }
                    }

                    Stepper(value: $engine.slateScene, in: 1...99) {
                        HStack {
                            Text(l10n.t("lbl_scene"))
                                .font(.system(size: 13.5, weight: .medium))
                            Spacer()
                            Text(String(format: "S%02d", engine.slateScene))
                                .font(.system(size: 13.5, weight: .bold).monospacedDigit())
                                .foregroundColor(.noirStone)
                        }
                    }

                    Stepper(value: $engine.slateTake, in: 1...99) {
                        HStack {
                            Text(l10n.t("lbl_take"))
                                .font(.system(size: 13.5, weight: .medium))
                            Spacer()
                            Text(String(format: "T%02d", engine.slateTake))
                                .font(.system(size: 13.5, weight: .bold).monospacedDigit())
                                .foregroundColor(.noirStone)
                        }
                    }
                }
            }

            settingsCard(title: l10n.t("hdr_storage")) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(engine.externalStorageName != nil ? "SSD: \(engine.externalStorageName!)" : l10n.t("lbl_internal_storage"))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(engine.externalStorageName != nil ? .noirStone : .white)
                        Spacer()
                        Text("\(engine.freeStorageGBText) · ~\(engine.remainingTimeText)")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(.white.opacity(0.65))
                    }

                    HStack(spacing: 8) {
                        Button(action: onSelectExternalSSD) {
                            Label(l10n.t("lbl_pick_ssd"), systemImage: "externaldrive.badge.plus")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundColor(.noirStone)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 9)
                                .background(Color.noirStone.opacity(0.14))
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                        }

                        if engine.externalStorageName != nil {
                            Button(l10n.t("reset")) {
                                engine.clearExternalStorageFolder()
                            }
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(.noirRec)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(Color.noirRec.opacity(0.14))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }
            }
        }
    }

    // MARK: - 2. Color & LUT Presets

    private var colorAndLUTSettings: some View {
        VStack(spacing: 12) {
            settingsCard(title: "COLOR SPACE") {
                VStack(alignment: .leading, spacing: 10) {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                        ForEach(ColorProfileOption.allCases) { profile in
                            let selected = (engine.colorProfile == profile)
                            Button {
                                engine.setColorProfile(profile)
                            } label: {
                                Text(profile.rawValue)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundColor(selected ? .noirSlate : .noirPaper.opacity(0.88))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 8.5)
                                    .background(selected ? Color.noirStone : Color.bmElevated)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                            }
                        }
                    }

                    Toggle(l10n.t("record_with_lut"), isOn: Binding(
                        get: { engine.recordLUTToClip },
                        set: { engine.setRecordLUTToClip($0) }
                    ))
                    .tint(.noirStone)
                    .font(.system(size: 13.5, weight: .medium))

                    VStack(alignment: .leading, spacing: 3) {
                        Toggle(l10n.t("cinema_mtf"), isOn: Binding(
                            get: { engine.cinemaMTFEnabled },
                            set: { engine.setCinemaMTF($0) }
                        ))
                        .tint(.noirStone)
                        .font(.system(size: 13.5, weight: .medium))

                        Text(l10n.t("cinema_mtf_desc"))
                            .font(.system(size: 11))
                            .foregroundColor(.noirPaper.opacity(0.45))
                    }
                }
            }

            settingsCard(title: l10n.t("lut_title")) {
                VStack(spacing: 10) {
                    Toggle("LUT ON / OFF", isOn: Binding(
                        get: { engine.isLUTEnabled },
                        set: { engine.setLUTEnabled($0) }
                    ))
                    .tint(.noirStone)
                    .font(.system(size: 13.5, weight: .semibold))

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(LUTCategory.allCases) { cat in
                                let active = (selectedLUTCategory == cat)
                                Button {
                                    selectedLUTCategory = cat
                                } label: {
                                    Text(l10n.t(cat.l10nKey))
                                        .font(.system(size: 11, weight: .bold))
                                        .foregroundColor(active ? .noirSlate : .noirPaper.opacity(0.72))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5.5)
                                        .background(active ? Color.noirStone : Color.bmElevated)
                                        .clipShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    VStack(spacing: 6) {
                        let filteredLooks = engine.availableLooks.filter { look in
                            guard look.id != "none" else { return false }
                            if selectedLUTCategory == .all { return true }
                            return look.category == selectedLUTCategory
                        }
                        ForEach(filteredLooks) { look in
                            let selected = (engine.selectedLook.id == look.id && engine.isLUTEnabled)
                            HStack(alignment: .top, spacing: 10) {
                                Button {
                                    engine.selectLook(look)
                                } label: {
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 6) {
                                            Text(look.name)
                                                .font(.system(size: 13.5, weight: selected ? .bold : .semibold))
                                                .foregroundColor(selected ? .noirStone : .white.opacity(0.94))
                                                .lineLimit(1)
                                            if !look.badgeKey.isEmpty {
                                                Text(l10n.t(look.badgeKey))
                                                    .font(.system(size: 9.5, weight: .bold))
                                                    .foregroundColor(selected ? .noirSlate : .noirStone.opacity(0.85))
                                                    .padding(.horizontal, 6)
                                                    .padding(.vertical, 2)
                                                    .background(selected ? Color.noirStone : Color.noirStone.opacity(0.14))
                                                    .clipShape(Capsule())
                                            }
                                            Spacer()
                                            if selected {
                                                Image(systemName: "checkmark")
                                                    .font(.system(size: 12, weight: .bold))
                                                    .foregroundColor(.noirStone)
                                            }
                                        }
                                        if !look.descKey.isEmpty {
                                            Text(l10n.t(look.descKey))
                                                .font(.system(size: 11, weight: .regular))
                                                .foregroundColor(.noirPaper.opacity(0.56))
                                                .fixedSize(horizontal: false, vertical: true)
                                                .multilineTextAlignment(.leading)
                                        }
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                Button {
                                    engine.removeLook(look)
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 12))
                                        .foregroundColor(.white.opacity(0.42))
                                        .frame(width: 28, height: 28)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(selected ? Color.noirStone.opacity(0.14) : Color.bmElevated)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                    }

                    HStack(spacing: 8) {
                        Button(action: onImportLUT) {
                            Label(l10n.t("lbl_import_lut"), systemImage: "plus.circle")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundColor(.black)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 9)
                                .background(Color.noirStone)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                        }

                        Button {
                            engine.restoreHiddenBundledLUTs()
                        } label: {
                            Image(systemName: "arrow.counterclockwise")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(.noirStone)
                                .frame(width: 40, height: 36)
                                .background(Color.noirStone.opacity(0.14))
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }
            }
        }
    }

    // MARK: - 3. Monitoring Settings

    private var monitorSettings: some View {
        VStack(spacing: 12) {
            settingsCard(title: l10n.t("hdr_monitoring")) {
                VStack(spacing: 10) {
                    Toggle(l10n.t("lbl_false_color"), isOn: Binding(
                        get: { engine.showFalseColor },
                        set: { engine.setMonitoring(falseColor: $0) }
                    ))
                    .tint(.noirStone)

                    Toggle(l10n.t("lbl_horizon"), isOn: Binding(
                        get: { engine.showHorizonLevel },
                        set: { engine.setMonitoring(horizonLevel: $0) }
                    ))
                    .tint(.noirStone)

                    Toggle(l10n.t("lbl_focus_peaking"), isOn: Binding(
                        get: { engine.showFocusPeaking },
                        set: { engine.setMonitoring(peaking: $0) }
                    ))
                    .tint(.noirStone)

                    if engine.showFocusPeaking {
                        HStack {
                            Text(l10n.t("lbl_peaking_color"))
                                .font(.system(size: 12.5))
                                .foregroundColor(.white.opacity(0.75))
                            Spacer()
                            Picker("", selection: Binding(
                                get: { engine.peakingColor },
                                set: { engine.setPeakingColor($0) }
                            )) {
                                ForEach(PeakingColorOption.allCases) { col in
                                    Text(col.label).tag(col)
                                }
                            }
                            .pickerStyle(.segmented)
                            .frame(width: 200)
                        }
                    }

                    Toggle(l10n.t("lbl_zebras"), isOn: Binding(
                        get: { engine.showZebras },
                        set: { engine.setMonitoring(zebras: $0) }
                    ))
                    .tint(.noirStone)

                    if engine.showZebras {
                        HStack {
                            Text(l10n.t("lbl_zebra_level"))
                                .font(.system(size: 12.5))
                                .foregroundColor(.white.opacity(0.75))
                            Spacer()
                            Picker("", selection: Binding(
                                get: { engine.zebraLevel },
                                set: { engine.setZebraLevel($0) }
                            )) {
                                ForEach(ZebraLevelOption.allCases) { lvl in
                                    Text(lvl.label).tag(lvl)
                                }
                            }
                            .pickerStyle(.segmented)
                            .frame(width: 200)
                        }
                    }

                    Toggle(l10n.t("lbl_waveform"), isOn: Binding(
                        get: { engine.showWaveform },
                        set: { engine.setShowWaveform($0) }
                    ))
                    .tint(.noirStone)

                    Toggle(l10n.t("lbl_histogram"), isOn: Binding(
                        get: { engine.showHistogram },
                        set: { engine.setMonitoring(histogram: $0) }
                    ))
                    .tint(.noirStone)

                    Toggle(l10n.t("lbl_teleprompter"), isOn: $showTeleprompter)
                        .tint(.noirStone)
                }
                .font(.system(size: 13.5, weight: .medium))
            }

            settingsCard(title: l10n.t("hdr_guides")) {
                VStack(spacing: 10) {
                    Picker("Aspect", selection: $aspectGuide) {
                        ForEach(AspectGuide.allCases) { guide in
                            Text(guide.localizedTitle).tag(guide)
                        }
                    }
                    .pickerStyle(.segmented)

                    Picker("Grid", selection: $gridStyle) {
                        ForEach(GridStyle.allCases) { grid in
                            Text(grid.localizedTitle).tag(grid)
                        }
                    }
                    .pickerStyle(.segmented)

                    HStack {
                        Text(l10n.t("lbl_center_mark"))
                            .font(.system(size: 13.5, weight: .medium))
                        Spacer()
                        Picker("", selection: $engine.centerMarker) {
                            ForEach(CenterMarkerOption.allCases) { cm in
                                Text(cm.rawValue).tag(cm)
                            }
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 155)
                    }

                    HStack {
                        Text(l10n.t("lbl_guide_opacity"))
                            .font(.system(size: 13.5, weight: .medium))
                        Spacer()
                        Picker("", selection: $engine.frameGuideOpacity) {
                            Text("25%").tag(0.25)
                            Text("55%").tag(0.55)
                            Text("75%").tag(0.75)
                            Text("100%").tag(1.0)
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 195)
                    }
                }
            }

            settingsCard(title: l10n.t("hdr_anamorphic")) {
                Picker("Anamorphic", selection: Binding(
                    get: { engine.anamorphicDesqueeze },
                    set: { engine.setAnamorphicDesqueeze($0) }
                )) {
                    ForEach(AnamorphicDesqueeze.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
            }
        }
    }

    // MARK: - 4. Pro Audio Settings

    private var audioSettings: some View {
        VStack(spacing: 12) {
            settingsCard(title: l10n.t("hdr_audio")) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text(l10n.t("lbl_audio_format"))
                            .font(.system(size: 13.5, weight: .medium))
                        Spacer()
                        Picker("", selection: $engine.audioFormat) {
                            ForEach(AudioFormatOption.allCases) { fmt in
                                Text(fmt.rawValue).tag(fmt)
                            }
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 185)
                    }

                    HStack {
                        Text(l10n.t("lbl_sample_rate"))
                            .font(.system(size: 13.5, weight: .medium))
                        Spacer()
                        Picker("", selection: Binding(
                            get: { engine.audioSampleRate },
                            set: { engine.setAudioSampleRate($0) }
                        )) {
                            ForEach(AudioSampleRateOption.allCases) { sr in
                                Text(sr.label).tag(sr)
                            }
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 175)
                    }

                    HStack {
                        Text(l10n.t("lbl_channels"))
                            .font(.system(size: 13.5, weight: .medium))
                        Spacer()
                        Picker("", selection: $engine.audioChannels) {
                            ForEach(AudioChannelOption.allCases) { ch in
                                Text(l10n.t(ch == .mono ? "audio_mono" : "audio_stereo")).tag(ch)
                            }
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 165)
                    }

                    if !engine.availableAudioInputs.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(engine.availableAudioInputs) { input in
                                    let active = (engine.selectedAudioInputID == input.id)
                                    Button {
                                        engine.selectAudioInput(input)
                                    } label: {
                                        Text(localizedAudioInputName(input))
                                            .font(.system(size: 11.5, weight: .semibold))
                                            .foregroundColor(active ? .black : .white.opacity(0.85))
                                            .padding(.horizontal, 11)
                                            .padding(.vertical, 7)
                                            .background(active ? Color.noirStone : Color.bmElevated)
                                            .clipShape(Capsule())
                                    }
                                }
                            }
                        }
                    }

                    HStack(spacing: 10) {
                        Text(l10n.t("lbl_gain"))
                            .font(.system(size: 13, weight: .medium))
                            .foregroundColor(.noirPaper.opacity(0.80))
                        Slider(
                            value: Binding(
                                get: { Double(engine.audioGain) },
                                set: { engine.setAudioGain(Float($0)) }
                            ),
                            in: 0.2...2.0
                        )
                        .tint(.noirStone)
                        Text("\(Int(engine.audioGain * 100))%")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(.noirStone)
                            .frame(width: 44, alignment: .trailing)
                    }

                    Toggle(l10n.t("lbl_low_cut"), isOn: Binding(
                        get: { engine.audioLowCutEnabled },
                        set: { engine.setAudioLowCutEnabled($0) }
                    ))
                    .tint(.noirStone)
                    .font(.system(size: 13.5, weight: .medium))

                    Toggle(isOn: Binding(
                        get: { engine.studioVoiceEnabled },
                        set: { engine.setStudioVoiceEnabled($0) }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(l10n.t("studio_voice_title"))
                                .font(.system(size: 13.5, weight: .medium))
                                .foregroundColor(.noirPaper)
                            Text(l10n.t("studio_voice_desc"))
                                .font(.system(size: 11.5))
                                .foregroundColor(.noirStoneMuted)
                        }
                    }
                    .tint(.noirStone)
                }
            }
        }
    }

    // MARK: - 5. Language Switcher (6 Global Languages) & About

    private var languageAndAboutSettings: some View {
        VStack(spacing: 12) {
            settingsCard(title: l10n.t("hdr_language")) {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    ForEach(AppLanguage.allCases) { lang in
                        let selected = (l10n.language == lang)
                        Button {
                            l10n.language = lang
                        } label: {
                            VStack(spacing: 2) {
                                Text(lang.shortCode)
                                    .font(.system(size: 10, weight: .bold))
                                    .opacity(0.7)
                                Text(lang.displayName)
                                    .font(.system(size: 12.5, weight: .semibold))
                            }
                            .foregroundColor(selected ? .black : .white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(selected ? Color.noirStone : Color.bmElevated)
                            .clipShape(RoundedRectangle(cornerRadius: 9))
                        }
                    }
                }
            }

            settingsCard(title: l10n.t("hdr_about")) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("KINO")
                            .font(.system(size: 16.5, weight: .medium))
                            .tracking(2.8)
                            .foregroundColor(.noirStone)
                        Spacer()
                        Text("v14.5 PRO")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundColor(.white.opacity(0.65))
                    }
                    Text(l10n.t("about_desc"))
                        .font(.system(size: 13.5))
                        .foregroundColor(.white.opacity(0.78))

                    Button {
                        engine.resetAllSettings()
                    } label: {
                        Label(l10n.t("btn_reset_all"), systemImage: "arrow.counterclockwise")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundColor(.noirRec)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(Color.noirRec.opacity(0.14))
                            .clipShape(RoundedRectangle(cornerRadius: 9))
                    }
                    .padding(.top, 4)
                }
            }
        }
    }

    private func localizedAudioInputName(_ input: AudioInputChoice) -> String {
        if input.id == "auto" {
            return l10n.t("mic_auto_sys")
        }
        if input.isBuiltInMic {
            let base = l10n.t("mic_iphone")
            if let posKey = input.positionKey {
                return "\(base) · \(l10n.t(posKey))"
            }
            return base
        }
        var label = input.name
        let replacements: [(String, String)] = [
            ("Микрофон на iPhone", l10n.t("mic_iphone")),
            ("Микрофон iPhone", l10n.t("mic_iphone")),
            ("Встроенный микрофон", l10n.t("mic_iphone")),
            ("iPhone Microphone", l10n.t("mic_iphone")),
            ("Снизу", l10n.t("mic_bottom")),
            ("Нижний", l10n.t("mic_bottom")),
            ("Bottom", l10n.t("mic_bottom")),
            ("Спереди", l10n.t("mic_front")),
            ("Передний", l10n.t("mic_front")),
            ("Front", l10n.t("mic_front")),
            ("Сзади", l10n.t("mic_back")),
            ("Задний", l10n.t("mic_back")),
            ("Back", l10n.t("mic_back")),
            ("Сверху", l10n.t("mic_top")),
            ("Верхний", l10n.t("mic_top")),
            ("Top", l10n.t("mic_top"))
        ]
        for (src, dst) in replacements {
            label = label.replacingOccurrences(of: src, with: dst)
        }
        return label
    }

    private func settingsCard<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 10.5, weight: .bold))
                .tracking(0.6)
                .foregroundColor(.noirStone.opacity(0.85))
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.bmPanel)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.bmBorder, lineWidth: 0.8)
        )
    }
}
