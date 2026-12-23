import SwiftUI

struct ManualControlBar: View {
    @ObservedObject var engine: CameraEngine
    @ObservedObject private var l10n = L10n.shared
    @Binding var activeControl: ActiveControl?
    let onImportLUT: () -> Void
    var onPickLookMatchPhoto: () -> Void = {}
    @State private var isEditingLUTs = false
    @State private var fxCategory: Int = 0
    @Namespace private var lutToggleNS

    private var shutterPresets: [Double] {
        engine.antiFlicker == .hz50
            ? [24, 25, 48, 50, 100, 200, 400, 800, 1000]
            : [24, 30, 48, 60, 120, 240, 500, 1000]
    }
    private let wbQuickPresets: [(label: String, kelvin: Float?)] = [
        ("Auto", nil),
        ("3200K", 3200),
        ("4500K", 4500),
        ("5600K", 5600),
        ("6500K", 6500)
    ]

    var body: some View {
        if let control = activeControl {
            VStack(spacing: 12) {
                switch control {
                case .whiteBalance, .tint, .fx, .color:
                    wbTintFXColorDrawer(active: control)
                case .looks:
                    looksDrawer
                case .fps:
                    fpsDrawer
                case .shutter:
                    shutterDrawer
                case .iso:
                    isoDrawer
                case .ev:
                    evDrawer
                case .focus:
                    focusDrawer
                }
            }
            .padding(.horizontal, control == .looks ? 12 : 16)
            .padding(.vertical, control == .looks ? 8 : 14)
            .background(LinearGradient.luxSmokedGlass)
            .clipShape(RoundedRectangle(cornerRadius: control == .looks ? 18 : 24, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: control == .looks ? 18 : 24, style: .continuous)
                    .stroke(Color.luxGold.opacity(0.32), lineWidth: 0.9)
            )
            .overlay(alignment: .top) {
                Capsule()
                    .fill(Color.luxChampagne.opacity(0.45))
                    .frame(height: 0.9)
                    .padding(.horizontal, 28)
            }
            .padding(.horizontal, 14)
        }
    }

    // MARK: - Unified 3-Tab Pro Drawer: WB · TINT | FX (Pro-Mist / Halation / Grain) | COLOR

    private func wbTintFXColorDrawer(active: ActiveControl) -> some View {
        let isFXTab = (active == .fx)
        let isColorTab = (active == .color)
        let isWBTab = (!isFXTab && !isColorTab)

        return VStack(spacing: 12) {
            HStack(spacing: 6) {
                drawerTabPill("WB · TINT", selected: isWBTab) {
                    withAnimation(.easeInOut(duration: 0.14)) { activeControl = .tint }
                }
                drawerTabPill("FX", selected: isFXTab) {
                    withAnimation(.easeInOut(duration: 0.14)) { activeControl = .fx }
                }
                drawerTabPill("COLOR", selected: isColorTab) {
                    withAnimation(.easeInOut(duration: 0.14)) { activeControl = .color }
                }

                Spacer()

                Button {
                    if isFXTab {
                        engine.setBloomEnabled(false)
                        engine.setHalationEnabled(false)
                        engine.setGrainEnabled(false)
                        engine.setSkinSmoothEnabled(false)
                        engine.setRednessFixEnabled(false)
                        engine.setSkinGuardEnabled(false)
                        engine.setBokehEnabled(false)
                        engine.setAnamorphicStretch(0.0)
                        engine.setVirtualAnamorphicEnabled(false)
                        engine.setAnamorphicThreshold(0.35)
                        engine.setPrintAmount(0.0)
                        engine.setFilmCompression(0.0)
                    } else if isColorTab {
                        engine.resetColorPolish()
                    } else {
                        engine.setWhiteBalance(kelvin: 5600, tint: 0)
                        engine.setAutoWhiteBalance(true)
                    }
                } label: {
                    Text(l10n.t("reset"))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.luxGold)
                }

                closeButton
            }

            if isFXTab {
                fxControlsBody
            } else if isColorTab {
                colorPolishBody
            } else {
                wbTintControlsBody
            }
        }
    }

    private func drawerTabPill(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10.5, weight: .bold))
                .tracking(0.5)
                .foregroundColor(selected ? .black : .white.opacity(0.75))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background {
                    if selected {
                        Capsule().fill(LinearGradient.luxGoldMetal)
                    } else {
                        Capsule().fill(Color.white.opacity(0.11))
                    }
                }
        }
    }

    private var wbTintControlsBody: some View {
        VStack(spacing: 12) {
            // WB Kelvin slider with cool <-> warm gradient bar + matching AUTO pill
            HStack(spacing: 8) {
                Text("WB")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(.luxGold)
                    .frame(width: 34, alignment: .leading)

                ZStack {
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color(red: 0.45, green: 0.69, blue: 0.99),
                                    Color(red: 0.96, green: 0.94, blue: 0.90),
                                    Color(red: 0.99, green: 0.77, blue: 0.45)
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(height: 5)
                    Slider(
                        value: Binding(
                            get: { Double(engine.kelvin) },
                            set: { engine.setWhiteBalance(kelvin: Float($0), tint: engine.tint) }
                        ),
                        in: 2500...8500,
                        step: 50
                    )
                    .tint(.clear)
                }

                Button {
                    engine.setAutoWhiteBalance(!engine.isAutoWhiteBalance)
                } label: {
                    Text(engine.isAutoWhiteBalance ? "AUTO" : "\(Int(engine.kelvin))K")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(engine.isAutoWhiteBalance ? .black : .luxGold)
                        .frame(width: 48, height: 24)
                        .background {
                            if engine.isAutoWhiteBalance {
                                Capsule().fill(LinearGradient.luxGoldMetal)
                            } else {
                                Capsule().fill(Color.white.opacity(0.11))
                            }
                        }
                }
            }

            // TINT slider with Green <-> Magenta/Red gradient bar + center zero tick + AUTO pill
            HStack(spacing: 8) {
                Text("TINT")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(.luxGold)
                    .frame(width: 34, alignment: .leading)

                ZStack {
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color(red: 0.28, green: 0.84, blue: 0.52),
                                    Color(red: 0.92, green: 0.92, blue: 0.92),
                                    Color(red: 0.94, green: 0.35, blue: 0.55)
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(height: 5)
                    Rectangle()
                        .fill(Color.white.opacity(0.85))
                        .frame(width: 1.5, height: 12)
                    Slider(
                        value: Binding(
                            get: { Double(engine.tint) },
                            set: { engine.setWhiteBalance(kelvin: engine.kelvin, tint: Float($0)) }
                        ),
                        in: -100...100,
                        step: 1
                    )
                    .tint(.clear)
                }

                Button {
                    engine.setAutoWhiteBalance(!engine.isAutoWhiteBalance)
                } label: {
                    Text(engine.isAutoWhiteBalance ? "AUTO" : String(format: "%+d", Int(engine.tint)))
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(engine.isAutoWhiteBalance ? .black : .luxGold)
                        .frame(width: 48, height: 24)
                        .background {
                            if engine.isAutoWhiteBalance {
                                Capsule().fill(LinearGradient.luxGoldMetal)
                            } else {
                                Capsule().fill(Color.white.opacity(0.11))
                            }
                        }
                }
            }

            // Quick Kelvin presets row
            HStack(spacing: 6) {
                ForEach(wbQuickPresets, id: \.label) { preset in
                    let isSelected: Bool = {
                        if let k = preset.kelvin {
                            return !engine.isAutoWhiteBalance && abs(engine.kelvin - k) < 150
                        }
                        return engine.isAutoWhiteBalance
                    }()
                    Button {
                        if let k = preset.kelvin {
                            engine.setWhiteBalance(kelvin: k, tint: engine.tint)
                        } else {
                            engine.setAutoWhiteBalance(true)
                        }
                    } label: {
                        Text(preset.label)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundColor(isSelected ? .black : .white.opacity(0.8))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background {
                                if isSelected {
                                    Capsule().fill(LinearGradient.luxGoldMetal)
                                } else {
                                    Capsule().fill(Color.white.opacity(0.11))
                                }
                            }
                    }
                }
            }
        }
    }

    private var fxControlsBody: some View {
        VStack(spacing: 10) {
            // Compact 3-category switcher + clear Close (X) button inside FX
            HStack(spacing: 5) {
                fxSubTabPill(l10n.t("fx_tab_optics"), active: fxCategory == 0, hasValue: engine.anamorphicStretch > 0.005 || engine.isVirtualAnamorphicEnabled) {
                    withAnimation(.easeInOut(duration: 0.14)) { fxCategory = 0 }
                }
                fxSubTabPill(l10n.t("fx_tab_film"), active: fxCategory == 1, hasValue: engine.isBloomEnabled || engine.isHalationEnabled || engine.isGrainEnabled) {
                    withAnimation(.easeInOut(duration: 0.14)) { fxCategory = 1 }
                }
                fxSubTabPill(l10n.t("fx_tab_print"), active: fxCategory == 2, hasValue: engine.printAmount > 0.005 || engine.filmCompression > 0.005) {
                    withAnimation(.easeInOut(duration: 0.14)) { fxCategory = 2 }
                }
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) { activeControl = nil }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.noirPaper.opacity(0.85))
                        .frame(width: 26, height: 26)
                        .background(Color.white.opacity(0.12))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
            }

            if fxCategory == 0 {
                // 1. Optical Cylindrical Anamorphic Lens Geometry (0% .. 100%, ZERO black bars, smooth corner/edge stretch!)
                let stretchActive = engine.anamorphicStretch > 0.005
                HStack(spacing: 10) {
                    Button {
                        engine.setAnamorphicStretch(stretchActive ? 0.0 : 0.65)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "camera.aperture")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text(l10n.t("fx_anamorphic"))
                                .font(.system(size: 11, weight: .semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.78)
                        }
                        .foregroundColor(stretchActive ? .black : .white.opacity(0.78))
                        .frame(width: 92)
                        .padding(.vertical, 6)
                        .background {
                            if stretchActive { Capsule().fill(LinearGradient.luxGoldMetal) }
                            else { Capsule().fill(Color.white.opacity(0.11)) }
                        }
                    }

                    Slider(
                        value: Binding(
                            get: { Double(engine.anamorphicStretch) },
                            set: { engine.setAnamorphicStretch(Float($0)) }
                        ),
                        in: 0.0...1.0
                    )
                    .tint(.luxGold)

                    Text(stretchActive ? "\(Int(engine.anamorphicStretch * 100))%" : l10n.t("off"))
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .foregroundColor(stretchActive ? .luxChampagne : .white.opacity(0.45))
                        .frame(width: 44, alignment: .trailing)
                }

                // 2. Optical Anamorphic Streak Flares (0% .. 100% — ALWAYS visible & independent of Anamorphic stretch!)
                HStack(spacing: 10) {
                    Button {
                        engine.setVirtualAnamorphicEnabled(!engine.isVirtualAnamorphicEnabled)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "rays")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text(l10n.t("fx_flares"))
                                .font(.system(size: 11, weight: .semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.78)
                        }
                        .foregroundColor(engine.isVirtualAnamorphicEnabled ? .black : .white.opacity(0.78))
                        .frame(width: 92)
                        .padding(.vertical, 6)
                        .background {
                            if engine.isVirtualAnamorphicEnabled { Capsule().fill(LinearGradient.luxGoldMetal) }
                            else { Capsule().fill(Color.white.opacity(0.11)) }
                        }
                    }

                    Slider(
                        value: Binding(
                            get: { Double(engine.virtualAnamorphicIntensity) },
                            set: { engine.setVirtualAnamorphicIntensity(Float($0)) }
                        ),
                        in: 0.0...1.0
                    )
                    .tint(.luxGold)

                    Text(engine.isVirtualAnamorphicEnabled ? "\(Int(engine.virtualAnamorphicIntensity * 100))%" : l10n.t("off"))
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .foregroundColor(engine.isVirtualAnamorphicEnabled ? .luxChampagne : .white.opacity(0.45))
                        .frame(width: 44, alignment: .trailing)
                }

                // 3. Highlight Threshold (0% .. 100% — ALWAYS visible immediately underneath Flares!)
                HStack(spacing: 10) {
                    HStack(spacing: 4) {
                        Image(systemName: "sun.max")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(.noirPaper.opacity(0.62))
                        Text(l10n.t("anamorphic_threshold"))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(.noirPaper.opacity(0.78))
                            .lineLimit(1)
                            .minimumScaleFactor(0.78)
                    }
                    .frame(width: 92, alignment: .leading)

                    Slider(
                        value: Binding(
                            get: { Double(engine.anamorphicThreshold) },
                            set: { engine.setAnamorphicThreshold(Float($0)) }
                        ),
                        in: 0.0...1.0
                    )
                    .tint(.luxGold)

                    Text("\(Int(engine.anamorphicThreshold * 100))%")
                        .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                        .foregroundColor(.luxChampagne)
                        .frame(width: 44, alignment: .trailing)
                }

                // 4. Anamorphic Streak Flare Tint (Gold / Blue / Neutral)
                HStack(spacing: 8) {
                    Text(l10n.t("fx_flare_tint"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.noirPaper.opacity(0.65))
                    Spacer(minLength: 4)
                    ForEach(AnamorphicStreakTint.allCases) { tint in
                        let sel = (engine.anamorphicStreakTint == tint)
                        Button {
                            UISelectionFeedbackGenerator().selectionChanged()
                            engine.setAnamorphicStreakTint(tint)
                        } label: {
                            Text(tint.localizedTitle)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundColor(sel ? .noirSlate : .noirPaper.opacity(0.78))
                                .padding(.horizontal, 11)
                                .padding(.vertical, 5)
                                .background(sel ? Color.noirStone : Color.white.opacity(0.10))
                                .clipShape(Capsule())
                        }
                    }
                }
            } else if fxCategory == 1 {
                // 1. Pro-Mist Bloom
                HStack(spacing: 10) {
                    Button {
                        engine.setBloomEnabled(!engine.isBloomEnabled)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text("Bloom")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .foregroundColor(engine.isBloomEnabled ? .black : .white.opacity(0.75))
                        .frame(width: 86)
                        .padding(.vertical, 6)
                        .background {
                            if engine.isBloomEnabled { Capsule().fill(LinearGradient.luxGoldMetal) }
                            else { Capsule().fill(Color.white.opacity(0.11)) }
                        }
                    }

                    Slider(
                        value: Binding(
                            get: { Double(engine.bloomIntensity) },
                            set: { engine.setBloomIntensity(Float($0)) }
                        ),
                        in: 0.0...1.0
                    )
                    .tint(.luxGold)

                    Text(engine.isBloomEnabled ? "\(Int(engine.bloomIntensity * 100))%" : l10n.t("off"))
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .foregroundColor(engine.isBloomEnabled ? .luxChampagne : .white.opacity(0.45))
                        .frame(width: 42, alignment: .trailing)
                }

                // 2. Kodak Vision3 35mm Halation
                HStack(spacing: 10) {
                    Button {
                        engine.setHalationEnabled(!engine.isHalationEnabled)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "sun.max")
                                .font(.system(size: 11, weight: .semibold))
                            Text("Halation")
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        .foregroundColor(engine.isHalationEnabled ? .black : .white.opacity(0.78))
                        .frame(width: 86)
                        .padding(.vertical, 6)
                        .background {
                            if engine.isHalationEnabled { Capsule().fill(LinearGradient.luxGoldMetal) }
                            else { Capsule().fill(Color.white.opacity(0.11)) }
                        }
                    }

                    Slider(
                        value: Binding(
                            get: { Double(engine.halationIntensity) },
                            set: { engine.setHalationIntensity(Float($0)) }
                        ),
                        in: 0.0...1.0
                    )
                    .tint(.luxGold)

                    Text(engine.isHalationEnabled ? "\(Int(engine.halationIntensity * 100))%" : l10n.t("off"))
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .foregroundColor(engine.isHalationEnabled ? .luxChampagne : .white.opacity(0.45))
                        .frame(width: 42, alignment: .trailing)
                }

                // 3. Organic 35mm Film Grain
                HStack(spacing: 10) {
                    Button {
                        engine.setGrainEnabled(!engine.isGrainEnabled)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "film")
                                .font(.system(size: 11, weight: .semibold))
                            Text("Grain")
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        .foregroundColor(engine.isGrainEnabled ? .black : .white.opacity(0.78))
                        .frame(width: 86)
                        .padding(.vertical, 6)
                        .background {
                            if engine.isGrainEnabled { Capsule().fill(LinearGradient.luxGoldMetal) }
                            else { Capsule().fill(Color.white.opacity(0.11)) }
                        }
                    }

                    Slider(
                        value: Binding(
                            get: { Double(engine.grainIntensity) },
                            set: { engine.setGrainIntensity(Float($0)) }
                        ),
                        in: 0.0...1.0
                    )
                    .tint(.luxGold)

                    Text(engine.isGrainEnabled ? "\(Int(engine.grainIntensity * 100))%" : l10n.t("off"))
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .foregroundColor(engine.isGrainEnabled ? .luxChampagne : .white.opacity(0.45))
                        .frame(width: 42, alignment: .trailing)
                }
            } else if fxCategory == 2 {
                // Studio Dehancer Pro Kodak 2383 Print + Independent Film Compression (highlight roll-off)
                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        Text(l10n.t("fx_tab_print"))
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(engine.printAmount > 0.005 ? .luxChampagne : .white.opacity(0.65))
                            .frame(width: 102, alignment: .leading)
                            .lineLimit(1)
                        Slider(
                            value: Binding(
                                get: { Double(engine.printAmount) },
                                set: { engine.setPrintAmount(Float($0)) }
                            ),
                            in: 0.0...1.0
                        )
                        .tint(.luxGold)
                        Text("\(Int(engine.printAmount * 100))%")
                            .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                            .foregroundColor(engine.printAmount > 0.005 ? .luxChampagne : .white.opacity(0.45))
                            .frame(width: 40, alignment: .trailing)
                    }

                    HStack(spacing: 8) {
                        Text(l10n.t("film_compression"))
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(engine.filmCompression > 0.005 ? .luxChampagne : .white.opacity(0.65))
                            .frame(width: 102, alignment: .leading)
                            .lineLimit(1)
                        Slider(
                            value: Binding(
                                get: { Double(engine.filmCompression) },
                                set: { engine.setFilmCompression(Float($0)) }
                            ),
                            in: 0.0...1.0
                        )
                        .tint(.luxGold)
                        Text("\(Int(engine.filmCompression * 100))%")
                            .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                            .foregroundColor(engine.filmCompression > 0.005 ? .luxChampagne : .white.opacity(0.45))
                            .frame(width: 40, alignment: .trailing)
                    }
                }
            }
        }
    }

    private func fxSubTabPill(_ title: String, active: Bool, hasValue: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if hasValue {
                    Circle().fill(active ? Color.noirSlate : Color.noirStone).frame(width: 5, height: 5)
                }
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundColor(active ? .noirSlate : .noirPaper.opacity(0.75))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(active ? Color.noirStone : Color.white.opacity(0.08))
            .clipShape(Capsule())
        }
    }

    private var colorPolishBody: some View {
        VStack(spacing: 9) {
            colorSliderRow(
                label: l10n.t("shadows"),
                value: Binding(get: { Double(engine.colorShadows) }, set: { engine.setColorShadows(Float($0)) }),
                range: -0.5...0.5,
                readout: String(format: "%+d", Int(engine.colorShadows * 100))
            )
            colorSliderRow(
                label: l10n.t("highlights"),
                value: Binding(get: { Double(engine.colorHighlights) }, set: { engine.setColorHighlights(Float($0)) }),
                range: -0.5...0.5,
                readout: String(format: "%+d", Int(engine.colorHighlights * 100))
            )
            colorSliderRow(
                label: l10n.t("color_sat"),
                value: Binding(get: { Double(engine.colorSaturation) }, set: { engine.setColorSaturation(Float($0)) }),
                range: 0.5...1.5,
                readout: "\(Int(engine.colorSaturation * 100))%"
            )
            colorSliderRow(
                label: l10n.t("vignette"),
                value: Binding(get: { Double(engine.colorVignette) }, set: { engine.setColorVignette(Float($0)) }),
                range: 0.0...1.0,
                readout: "\(Int(engine.colorVignette * 100))%"
            )
        }
    }

    private func colorSliderRow(label: String, value: Binding<Double>, range: ClosedRange<Double>, readout: String) -> some View {
        HStack(spacing: 10) {
            Text(label)
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(.luxBronze)
                .frame(width: 62, alignment: .leading)
            Slider(value: value, in: range)
                .tint(.luxGold)
            Text(readout)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundColor(.luxChampagne)
                .frame(width: 40, alignment: .trailing)
        }
    }

    // MARK: - Ultra-Slim 68pt Blackmagic Preset Scrub-Bar (One-Thumb Instant Scrub Across All 20 Presets!)

    private var looksDrawer: some View {
        let presets = engine.availableLooks.filter { $0.id != "none" }
        let currentIdx = max(0, presets.firstIndex(where: { $0.id == engine.selectedLook.id }) ?? 0)
        let activeName = presets.isEmpty ? "LUT" : presets[min(currentIdx, presets.count - 1)].name

        return VStack(spacing: 5) {
            // Row 1 (24pt): < Preset Name (idx/total) > + quick intensity cycle pill + smooth sliding [ OFF | ON ]
            HStack(spacing: 5) {
                Button {
                    guard !presets.isEmpty else { return }
                    let prev = (currentIdx - 1 + presets.count) % presets.count
                    UISelectionFeedbackGenerator().selectionChanged()
                    engine.selectLook(presets[prev])
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.noirStone)
                        .frame(width: 22, height: 24)
                }

                HStack(spacing: 5) {
                    Circle()
                        .fill(lutColorDot(for: activeName))
                        .frame(width: 6.5, height: 6.5)
                    Text(activeName)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(engine.isLUTEnabled ? .noirPaper : .noirPaper.opacity(0.55))
                        .lineLimit(1)

                    if !presets.isEmpty {
                        Text("\(currentIdx + 1)/\(presets.count)")
                            .font(.system(size: 10.5, weight: .regular).monospacedDigit())
                            .foregroundColor(.noirPaper.opacity(0.48))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Button {
                    guard !presets.isEmpty else { return }
                    let next = (currentIdx + 1) % presets.count
                    UISelectionFeedbackGenerator().selectionChanged()
                    engine.selectLook(presets[next])
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.noirStone)
                        .frame(width: 22, height: 24)
                }

                // Instant Look Match ("+ Из фото") pill right inside slim LUT bar!
                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    onPickLookMatchPhoto()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "photo.badge.plus")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text(l10n.t("look_match_btn"))
                            .font(.system(size: 10, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundColor(.noirPaper)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(Color.noirStone.opacity(0.22))
                    .clipShape(Capsule())
                    .overlay(Capsule().stroke(Color.noirStone.opacity(0.55), lineWidth: 0.8))
                }

                // Quick intensity cycle pill (100% -> 75% -> 50% -> 25% -> 100%)
                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    let cur = Int((engine.lookIntensity * 100).rounded())
                    let nextVal: Float = cur > 85 ? 0.75 : (cur > 60 ? 0.50 : (cur > 35 ? 0.25 : 1.0))
                    engine.setLookIntensity(nextVal)
                } label: {
                    Text("\(Int((engine.lookIntensity * 100).rounded()))%")
                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                        .foregroundColor(engine.isLUTEnabled ? .noirStone : .noirPaper.opacity(0.45))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(Color.noirPaper.opacity(0.08))
                        .clipShape(Capsule())
                }

                // Smooth spring-gliding [ OFF | ON ] toggle!
                HStack(spacing: 2) {
                    Button {
                        UISelectionFeedbackGenerator().selectionChanged()
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.78)) {
                            engine.setLUTEnabled(false)
                        }
                    } label: {
                        Text("OFF")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundColor(!engine.isLUTEnabled ? .noirSlate : .noirPaper.opacity(0.72))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4.5)
                            .background {
                                if !engine.isLUTEnabled {
                                    Capsule()
                                        .fill(Color.noirPaper.opacity(0.90))
                                        .matchedGeometryEffect(id: "lutToggleBg", in: lutToggleNS)
                                }
                            }
                    }
                    Button {
                        UISelectionFeedbackGenerator().selectionChanged()
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.78)) {
                            engine.setLUTEnabled(true)
                        }
                    } label: {
                        Text("ON")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundColor(engine.isLUTEnabled ? .noirSlate : .noirPaper.opacity(0.72))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4.5)
                            .background {
                                if engine.isLUTEnabled {
                                    Capsule()
                                        .fill(Color.noirStone)
                                        .matchedGeometryEffect(id: "lutToggleBg", in: lutToggleNS)
                                }
                            }
                    }
                }
                .padding(2)
                .background(Color.noirPaper.opacity(0.11))
                .clipShape(Capsule())
                .animation(.spring(response: 0.28, dampingFraction: 0.78), value: engine.isLUTEnabled)
            }

            // Row 2 (28pt): Single-Stroke Horizontal Blackmagic Preset Scrub Wheel (slides through ALL 20 presets effortlessly!)
            if !presets.isEmpty {
                BlackmagicPresetScrubber(
                    count: presets.count,
                    selectedIndex: currentIdx,
                    isEnabled: engine.isLUTEnabled
                ) { newIdx in
                    if newIdx >= 0 && newIdx < presets.count {
                        engine.selectLook(presets[newIdx])
                    }
                }
            }
        }
    }

    private func lutColorDot(for name: String) -> Color {
        let lower = name.lowercased()
        if lower.contains("neutral") { return Color(red: 0.80, green: 0.79, blue: 0.75) }
        if lower.contains("golden") || lower.contains("sunset") || lower.contains("copper") || lower.contains("warm") || lower.contains("dusk") || lower.contains("cafe") || lower.contains("sun") {
            return Color(red: 0.84, green: 0.64, blue: 0.42)
        }
        if lower.contains("tokyo") || lower.contains("cobalt") || lower.contains("steel") || lower.contains("rain") || lower.contains("neon") || lower.contains("night") {
            return Color(red: 0.46, green: 0.66, blue: 0.82)
        }
        if lower.contains("emerald") || lower.contains("forest") || lower.contains("wild") || lower.contains("fuji") {
            return Color(red: 0.48, green: 0.70, blue: 0.56)
        }
        if lower.contains("portrait") || lower.contains("cream") || lower.contains("daylight") {
            return Color(red: 0.82, green: 0.72, blue: 0.62)
        }
        return Color(red: 0.68, green: 0.66, blue: 0.64)
    }

    // MARK: - FPS Drawer

    private var fpsDrawer: some View {
        VStack(spacing: 12) {
            HStack {
                Text(l10n.t("fps_title"))
                    .font(.system(size: 10.5, weight: .bold))
                    .tracking(0.8)
                    .foregroundColor(.luxBronze)
                Spacer()
                closeButton
            }

            HStack(spacing: 8) {
                ForEach(VideoResolution.allCases) { res in
                    let active = engine.resolution == res
                    Button {
                        engine.setResolution(res)
                    } label: {
                        Text(res.rawValue)
                            .font(.system(size: 12, weight: .bold))
                            .foregroundColor(active ? .black : .white.opacity(0.8))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background {
                                if active { Capsule().fill(LinearGradient.luxGoldMetal) }
                                else { Capsule().fill(Color.white.opacity(0.10)) }
                            }
                    }
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(FrameRateOption.allCases) { fps in
                        let active = engine.frameRate == fps
                        Button {
                            engine.setFrameRate(fps)
                        } label: {
                            Text("\(fps.rawValue)")
                                .font(.system(size: 12, weight: .bold).monospacedDigit())
                                .foregroundColor(active ? .black : .white.opacity(0.84))
                                .frame(minWidth: 44)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .background {
                                    if active { Capsule().fill(LinearGradient.luxGoldMetal) }
                                    else { Capsule().fill(Color.white.opacity(0.10)) }
                                }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    // MARK: - Shutter Drawer

    private var shutterDrawer: some View {
        VStack(spacing: 12) {
            HStack {
                Text(l10n.t("shutter_title"))
                    .font(.system(size: 10.5, weight: .bold))
                    .tracking(0.8)
                    .foregroundColor(.luxBronze)
                Spacer()
                exposureModePills
                closeButton
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    ForEach(shutterPresets, id: \.self) { denom in
                        let active = engine.exposureMode != .auto && abs(engine.shutterDenominator - denom) < 1
                        Button {
                            engine.setManualShutter(denominator: denom)
                        } label: {
                            Text("1/\(Int(denom))")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(active ? .black : .white.opacity(0.85))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background {
                                    if active { Capsule().fill(LinearGradient.luxGoldMetal) }
                                    else { Capsule().fill(Color.white.opacity(0.10)) }
                                }
                        }
                    }
                }
            }
        }
    }

    // MARK: - ISO Drawer

    private var isoDrawer: some View {
        VStack(spacing: 12) {
            HStack {
                Text(l10n.t("iso_title"))
                    .font(.system(size: 10.5, weight: .bold))
                    .tracking(0.8)
                    .foregroundColor(.luxBronze)
                Spacer()
                exposureModePills
                closeButton
            }

            HStack(spacing: 10) {
                Text("ISO")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.luxBronze)
                Slider(
                    value: Binding(
                        get: { Double(min(max(engine.iso, engine.minISO), engine.maxISO)) },
                        set: { engine.setManualISO(Float($0)) }
                    ),
                    in: Double(engine.minISO)...Double(max(engine.minISO + 10, engine.maxISO))
                )
                .tint(.luxGold)
                Text("\(Int(engine.iso))")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(.luxChampagne)
                    .frame(width: 46, alignment: .trailing)
            }
        }
    }

    // MARK: - EV Exposure Bias Drawer

    private var evDrawer: some View {
        VStack(spacing: 12) {
            HStack {
                Text(l10n.t("ev_title"))
                    .font(.system(size: 10.5, weight: .bold))
                    .tracking(0.8)
                    .foregroundColor(.luxBronze)
                Spacer()
                Button {
                    engine.setExposureBias(0.0)
                } label: {
                    Text(l10n.t("reset"))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.luxGold)
                }
                closeButton
            }

            HStack(spacing: 10) {
                Text("-2.0")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.white.opacity(0.55))
                Slider(
                    value: Binding(
                        get: { Double(engine.exposureBias) },
                        set: { engine.setExposureBias(Float($0)) }
                    ),
                    in: -2.0...2.0,
                    step: 0.1
                )
                .tint(.luxGold)
                Text(String(format: "%+.1f", engine.exposureBias))
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(.luxChampagne)
                    .frame(width: 42, alignment: .trailing)
            }
        }
    }

    // MARK: - Focus & Rack Focus A -> B Drawer

    private var focusDrawer: some View {
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                Text(l10n.t("focus_title"))
                    .font(.system(size: 10.5, weight: .bold))
                    .tracking(0.8)
                    .foregroundColor(.luxBronze)

                Button {
                    engine.setAutoFocus(!engine.isAutoFocus)
                } label: {
                    Text(engine.isAutoFocus ? "AF" : "MF")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundColor(engine.isAutoFocus ? .black : .luxGold)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background {
                            if engine.isAutoFocus { Capsule().fill(LinearGradient.luxGoldMetal) }
                            else { Capsule().fill(Color.white.opacity(0.12)) }
                        }
                }

                Button {
                    engine.setMonitoring(peaking: !engine.showFocusPeaking)
                } label: {
                    Text(l10n.t("peaking"))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(engine.showFocusPeaking ? .black : .white.opacity(0.75))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background {
                            if engine.showFocusPeaking { Capsule().fill(LinearGradient.luxGoldMetal) }
                            else { Capsule().fill(Color.white.opacity(0.10)) }
                        }
                }

                // 2x Focus Punch-In Magnification (preview only, zero impact on recording!)
                Button {
                    engine.setFocusPunchIn(!engine.isFocusPunchInEnabled)
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "plus.magnifyingglass")
                            .font(.system(size: 10, weight: .semibold))
                        Text("2×")
                            .font(.system(size: 10.5, weight: .bold))
                    }
                    .foregroundColor(engine.isFocusPunchInEnabled ? .black : .white.opacity(0.78))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background {
                        if engine.isFocusPunchInEnabled { Capsule().fill(LinearGradient.luxGoldMetal) }
                        else { Capsule().fill(Color.white.opacity(0.10)) }
                    }
                }

                Spacer()
                closeButton
            }

            HStack(spacing: 10) {
                Text(l10n.t("near"))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(.white.opacity(0.55))
                Slider(
                    value: Binding(
                        get: { Double(engine.lensPosition) },
                        set: { engine.setManualFocus(Float($0)) }
                    ),
                    in: 0.0...1.0
                )
                .tint(.luxGold)
                Text("∞")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(.white.opacity(0.65))
            }

            // Motorized Rack Focus A -> B
            HStack(spacing: 6) {
                Button { engine.setFocusPointA() } label: {
                    Text(engine.focusPointA == nil ? l10n.t("set_a") : "A ✓")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(.white.opacity(0.85))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.white.opacity(0.10))
                        .clipShape(Capsule())
                }
                Button { engine.setFocusPointB() } label: {
                    Text(engine.focusPointB == nil ? l10n.t("set_b") : "B ✓")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(.white.opacity(0.85))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.white.opacity(0.10))
                        .clipShape(Capsule())
                }
                Spacer()
                Button { engine.runRackFocus(toPointB: false) } label: {
                    Text("→ A")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundColor(.black)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(LinearGradient.luxGoldMetal)
                        .clipShape(Capsule())
                }
                Button { engine.runRackFocus(toPointB: true) } label: {
                    Text("→ B")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundColor(.black)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(LinearGradient.luxGoldMetal)
                        .clipShape(Capsule())
                }
            }
        }
    }

    private var exposureModePills: some View {
        HStack(spacing: 5) {
            ForEach(ExposureModeOption.allCases) { mode in
                let active = engine.exposureMode == mode
                Button {
                    engine.setExposureMode(mode)
                } label: {
                    Text(mode.localizedTitle)
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(active ? .black : .white.opacity(0.75))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background {
                            if active { Capsule().fill(LinearGradient.luxGoldMetal) }
                            else { Capsule().fill(Color.white.opacity(0.10)) }
                        }
                }
            }
        }
    }

    private var closeButton: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.14)) {
                activeControl = nil
            }
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 10.5, weight: .bold))
                .foregroundColor(.white.opacity(0.7))
                .frame(width: 24, height: 24)
                .background(Color.white.opacity(0.10))
                .clipShape(Circle())
        }
    }

    /// Deterministic luxury dual-tone swatch orb per LUT preset name
    static func swatchGradient(for name: String) -> LinearGradient {
        let low = name.lowercased()
        if low.contains("выкл") || low.contains("none") {
            return LinearGradient(colors: [.white.opacity(0.45), .gray.opacity(0.4)], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
        if low.contains("fuji") || low.contains("emerald") || low.contains("green") {
            return LinearGradient(colors: [Color(red: 0.90, green: 0.67, blue: 0.39), Color(red: 0.16, green: 0.42, blue: 0.46)], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
        if low.contains("kodak") || low.contains("warm") || low.contains("gold") || low.contains("amber") {
            return LinearGradient(colors: [Color(red: 0.96, green: 0.74, blue: 0.38), Color(red: 0.56, green: 0.28, blue: 0.16)], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
        if low.contains("noir") || low.contains("bw") || low.contains("mono") || low.contains("chrome") {
            return LinearGradient(colors: [Color(red: 0.85, green: 0.85, blue: 0.88), Color(red: 0.16, green: 0.18, blue: 0.22)], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
        if low.contains("teal") || low.contains("night") || low.contains("blue") || low.contains("cyber") {
            return LinearGradient(colors: [Color(red: 0.28, green: 0.68, blue: 0.82), Color(red: 0.12, green: 0.20, blue: 0.38)], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
        return LinearGradient(colors: [Color.luxChampagne, Color(red: 0.34, green: 0.42, blue: 0.48)], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

/// Authentic Blackmagic Camera precision horizontal tick-mark ruler slider (0% ... 100%)
private struct BlackmagicTickRulerSlider: View {
    @Binding var value: Double
    private let tickCount = 21
    @State private var lastHapticStep: Int = -1

    var body: some View {
        GeometryReader { geo in
            let w = max(geo.size.width, 1)
            let clamped = min(max(value, 0.0), 1.0)
            let thumbX = CGFloat(clamped) * w

            ZStack(alignment: .leading) {
                // Matte recessed track
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.black.opacity(0.45))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(Color.white.opacity(0.12), lineWidth: 0.7)
                    )

                // Active warm-light fill glow
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.noirStone.opacity(0.16))
                    .frame(width: max(4, thumbX))

                // 21 precision Blackmagic vertical tick marks (major ticks every 25%)
                HStack(spacing: 0) {
                    ForEach(0..<tickCount, id: \.self) { idx in
                        let frac = Double(idx) / Double(tickCount - 1)
                        let isMajor = (idx % 5 == 0)
                        let isActive = frac <= clamped + 0.001
                        Rectangle()
                            .fill(isActive ? Color.noirStone : Color.white.opacity(isMajor ? 0.42 : 0.22))
                            .frame(width: isMajor ? 1.6 : 1.0, height: isMajor ? 15 : 8)
                        if idx < tickCount - 1 {
                            Spacer(minLength: 0)
                        }
                    }
                }
                .padding(.horizontal, 8)

                // Precision vertical needle indicator
                Capsule()
                    .fill(Color.noirStone)
                    .frame(width: 3, height: 22)
                    .shadow(color: Color.noirStone.opacity(0.55), radius: 3)
                    .offset(x: min(max(thumbX - 1.5, 4), w - 7))
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        let norm = min(max(Double(gesture.location.x / w), 0.0), 1.0)
                        value = norm
                        let step = Int((norm * 20.0).rounded())
                        if step != lastHapticStep {
                            lastHapticStep = step
                            UISelectionFeedbackGenerator().selectionChanged()
                        }
                    }
            )
        }
        .frame(height: 30)
    }
}

/// Single-stroke Blackmagic-style horizontal preset scrub bar with Option 2 Numbered Capsule Pill ("05")!
private struct BlackmagicPresetScrubber: View {
    let count: Int
    let selectedIndex: Int
    let isEnabled: Bool
    let onSelect: (Int) -> Void

    @State private var lastIndex: Int = -1

    var body: some View {
        GeometryReader { geo in
            let w = max(geo.size.width, 1)
            let pillW: CGFloat = 36
            let pad: CGFloat = pillW * 0.5
            let trackW = max(1, w - pillW)
            let denom = max(1, count - 1)
            let frac = CGFloat(min(max(selectedIndex, 0), denom)) / CGFloat(denom)
            let centerX = pad + frac * trackW

            ZStack(alignment: .leading) {
                // Sleek straight track line
                Capsule()
                    .fill(Color.noirPaper.opacity(0.16))
                    .frame(height: 4.5)
                    .padding(.horizontal, pad)

                // Active champagne progress fill up to the capsule
                Capsule()
                    .fill(isEnabled ? Color.noirStone.opacity(0.75) : Color.noirPaper.opacity(0.32))
                    .frame(width: max(4, centerX - pad), height: 4.5)
                    .padding(.leading, pad)

                // Precision dots below track
                HStack(spacing: 0) {
                    ForEach(0..<count, id: \.self) { idx in
                        let isMajor = (idx % 5 == 0)
                        let passed = (idx <= selectedIndex)
                        Circle()
                            .fill(passed && isEnabled ? Color.noirStone : Color.noirPaper.opacity(isMajor ? 0.42 : 0.20))
                            .frame(width: isMajor ? 4.5 : 2.8, height: isMajor ? 4.5 : 2.8)
                        if idx < count - 1 {
                            Spacer(minLength: 0)
                        }
                    }
                }
                .padding(.horizontal, pad)
                .offset(y: 11)

                // Option 2: Compact Numbered Capsule Pill ("01" ... "21") with soft glow!
                Text(String(format: "%02d", selectedIndex + 1))
                    .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                    .foregroundColor(isEnabled ? .noirSlate : .noirPaper)
                    .frame(width: pillW, height: 21)
                    .background(isEnabled ? Color.noirStone : Color.bmElevated)
                    .clipShape(Capsule())
                    .overlay(
                        Capsule().stroke(Color.noirPaper.opacity(isEnabled ? 0.65 : 0.25), lineWidth: 1.0)
                    )
                    .shadow(color: Color.noirStone.opacity(isEnabled ? 0.40 : 0.0), radius: 4)
                    .offset(x: centerX - pad)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        let norm = min(max((gesture.location.x - pad) / trackW, 0.0), 1.0)
                        let idx = Int((norm * CGFloat(denom)).rounded())
                        if idx != lastIndex {
                            lastIndex = idx
                            UISelectionFeedbackGenerator().selectionChanged()
                            onSelect(idx)
                        }
                    }
                    .onEnded { _ in
                        lastIndex = -1
                    }
            )
        }
        .frame(height: 28)
    }
}
