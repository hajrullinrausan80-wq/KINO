import SwiftUI

struct CameraOverlaysView: View {
    let aspectGuide: AspectGuide
    let gridStyle: GridStyle
    let focusPoint: CGPoint?
    var frameGuideOpacity: Double = 0.55
    var centerMarker: CenterMarkerOption = .off

    var body: some View {
        GeometryReader { geo in
            ZStack {
                if let targetRatio = aspectGuide.aspectRatio {
                    aspectOverlay(in: geo.size, targetRatio: targetRatio, showReelsSafe: aspectGuide.showsReelsSafeZones)
                }

                if gridStyle == .thirds {
                    thirdsGrid(in: geo.size)
                } else if gridStyle == .crosshair {
                    crosshairOverlay(in: geo.size)
                }

                if centerMarker == .cross && gridStyle != .crosshair {
                    crosshairOverlay(in: geo.size)
                } else if centerMarker == .dot {
                    Circle()
                        .fill(Color.noirStone.opacity(0.88))
                        .frame(width: 5, height: 5)
                }

                if let point = focusPoint {
                    FocusReticleView()
                        .position(point)
                }
            }
        }
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func aspectOverlay(in size: CGSize, targetRatio: CGFloat, showReelsSafe: Bool) -> some View {
        let containerRatio = size.width / max(size.height, 1)
        let frameSize: CGSize = {
            if containerRatio > targetRatio {
                let h = size.height
                return CGSize(width: h * targetRatio, height: h)
            } else {
                let w = size.width
                return CGSize(width: w, height: w / targetRatio)
            }
        }()

        ZStack {
            Rectangle()
                .fill(Color.black.opacity(frameGuideOpacity))
                .mask(
                    Rectangle()
                        .overlay(
                            Rectangle()
                                .frame(width: frameSize.width, height: frameSize.height)
                                .blendMode(.destinationOut)
                        )
                        .compositingGroup()
                )

            Rectangle()
                .stroke(Color.noirStone.opacity(0.65), lineWidth: 1)
                .frame(width: frameSize.width, height: frameSize.height)

            if showReelsSafe {
                ZStack {
                    VStack {
                        Spacer()
                        Rectangle()
                            .fill(Color.noirRec.opacity(0.14))
                            .frame(height: frameSize.height * 0.22)
                            .overlay(
                                Rectangle()
                                    .stroke(style: StrokeStyle(lineWidth: 0.8, dash: [4, 4]))
                                    .foregroundColor(.noirRec.opacity(0.6))
                            )
                    }
                    HStack {
                        Spacer()
                        Rectangle()
                            .fill(Color.noirRec.opacity(0.12))
                            .frame(width: frameSize.width * 0.16, height: frameSize.height * 0.45)
                            .padding(.top, frameSize.height * 0.22)
                    }
                }
                .frame(width: frameSize.width, height: frameSize.height)
            }
        }
    }

    private func thirdsGrid(in size: CGSize) -> some View {
        Path { path in
            for i in 1...2 {
                let x = size.width * CGFloat(i) / 3.0
                path.move(to: CGPoint(x: x, y: 0))
                path.addLine(to: CGPoint(x: x, y: size.height))

                let y = size.height * CGFloat(i) / 3.0
                path.move(to: CGPoint(x: 0, y: y))
                path.addLine(to: CGPoint(x: size.width, y: y))
            }
        }
        .stroke(Color.white.opacity(0.28), lineWidth: 1.0)
    }

    private func crosshairOverlay(in size: CGSize) -> some View {
        let cx = size.width / 2
        let cy = size.height / 2
        let arm: CGFloat = 14
        return Path { path in
            path.move(to: CGPoint(x: cx - arm, y: cy))
            path.addLine(to: CGPoint(x: cx + arm, y: cy))
            path.move(to: CGPoint(x: cx, y: cy - arm))
            path.addLine(to: CGPoint(x: cx, y: cy + arm))
        }
        .stroke(Color.noirStone.opacity(0.85), lineWidth: 1.2)
    }
}

struct FocusReticleView: View {
    @State private var scale: CGFloat = 1.35
    @State private var glowOpacity: Double = 0.95

    var body: some View {
        VStack(spacing: 5) {
            ZStack {
                // 4 precision cinema corner brackets (Leica / ARRI reticle)
                CinemaCornerBracketsShape(cornerLength: 14)
                    .stroke(Color.noirStone.opacity(glowOpacity), style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                    .frame(width: 68, height: 68)
                    .shadow(color: Color.black.opacity(0.55), radius: 3)

                // Delicate center crosshair
                Path { path in
                    path.move(to: CGPoint(x: 34 - 5, y: 34))
                    path.addLine(to: CGPoint(x: 34 + 5, y: 34))
                    path.move(to: CGPoint(x: 34, y: 34 - 5))
                    path.addLine(to: CGPoint(x: 34, y: 34 + 5))
                }
                .stroke(Color.noirPaper.opacity(0.88), lineWidth: 1.0)
                .frame(width: 68, height: 68)
            }

            Text("AF")
                .font(.system(size: 9.5, weight: .bold))
                .tracking(1.1)
                .foregroundColor(.noirStone)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.noirSlate.opacity(0.72))
                .clipShape(Capsule())
        }
        .scaleEffect(scale)
        .onAppear {
            withAnimation(.spring(response: 0.26, dampingFraction: 0.72)) {
                scale = 1.0
            }
            withAnimation(.easeInOut(duration: 0.35).delay(0.25)) {
                glowOpacity = 0.78
            }
        }
    }
}

private struct CinemaCornerBracketsShape: Shape {
    let cornerLength: CGFloat

    func path(in rect: CGRect) -> Path {
        var p = Path()
        let l = cornerLength
        // Top-Left
        p.move(to: CGPoint(x: rect.minX, y: rect.minY + l))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.minX + l, y: rect.minY))
        // Top-Right
        p.move(to: CGPoint(x: rect.maxX - l, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + l))
        // Bottom-Right
        p.move(to: CGPoint(x: rect.maxX, y: rect.maxY - l))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.maxX - l, y: rect.maxY))
        // Bottom-Left
        p.move(to: CGPoint(x: rect.minX + l, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - l))
        return p
    }
}

/// Authentic Blackmagic-style Stereo dB Audio Meter with 1-second Peak Hold & Clip Warning (Warm Graphite)
struct HorizontalAudioMeterView: View {
    let level: Float
    private let segments = 15
    @State private var peakLevel: Float = 0.0
    @State private var peakTime: CFTimeInterval = 0

    var body: some View {
        let peakIdx = min(segments - 1, max(0, Int((peakLevel * Float(segments)).rounded(.down))))
        let isClipping = peakLevel >= 0.95

        VStack(spacing: 4) {
            VStack(spacing: 2.5) {
                meterRow(level: level, peakIdx: peakIdx, showPeak: peakLevel > 0.08)
                meterRow(level: max(0, level * 0.93), peakIdx: max(0, peakIdx - 1), showPeak: peakLevel > 0.08)
            }
            HStack {
                Text("-40")
                Spacer()
                Text("-20")
                Spacer()
                Text("-12")
                Spacer()
                Text("-6")
                Spacer()
                Text("0")
                    .foregroundColor(isClipping ? .noirRec : .noirPaper.opacity(0.5))
            }
            .font(.system(size: 7.5, weight: .semibold))
            .foregroundColor(.noirPaper.opacity(0.5))
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .frame(width: 122, height: 44)
        .background(Color.noirMattePanel)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(isClipping ? Color.noirRec.opacity(0.70) : Color.white.opacity(0.14), lineWidth: 0.75)
        )
        .onChange(of: level) { _, newVal in
            let now = CACurrentMediaTime()
            if newVal >= peakLevel {
                peakLevel = newVal
                peakTime = now
            } else if now - peakTime > 1.0 {
                peakLevel = max(newVal, peakLevel - 0.06)
            }
        }
    }

    private func meterRow(level: Float, peakIdx: Int, showPeak: Bool) -> some View {
        HStack(spacing: 2) {
            ForEach(0..<segments, id: \.self) { index in
                let threshold = Float(index + 1) / Float(segments)
                let active = level >= threshold - 0.04
                let isPeakHold = showPeak && index == peakIdx
                RoundedRectangle(cornerRadius: 1)
                    .fill(segmentColor(for: index, active: active || isPeakHold))
                    .frame(height: 4.5)
            }
        }
    }

    private func segmentColor(for index: Int, active: Bool) -> Color {
        guard active else { return Color.noirPaper.opacity(0.12) }
        if index >= 13 { return Color.noirRec }
        if index >= 9 { return Color.noirStone }
        return Color.noirTeal
    }
}

/// Pro Cinema Smooth Curve Histogram with IRE exposure guide lines & highlight clipping indicator
struct HistogramView: View {
    let bins: [Float]

    var body: some View {
        ZStack(alignment: .topLeading) {
            // Subtle 25 / 50 / 75% vertical exposure grid
            HStack {
                Spacer()
                Rectangle().fill(Color.white.opacity(0.10)).frame(width: 0.6)
                Spacer()
                Rectangle().fill(Color.white.opacity(0.16)).frame(width: 0.6)
                Spacer()
                Rectangle().fill(Color.white.opacity(0.10)).frame(width: 0.6)
                Spacer()
            }

            Canvas { ctx, size in
                guard bins.count >= 4 else { return }
                let n = bins.count
                let stepX = size.width / CGFloat(n - 1)
                var fillPath = Path()
                var strokePath = Path()
                fillPath.move(to: CGPoint(x: 0, y: size.height))
                for i in 0..<n {
                    let x = CGFloat(i) * stepX
                    // Gentle perceptual lift so mid-exposure curve is easy to read in Apple Log 2 & Rec.709
                    let v = min(max(pow(Double(bins[i]), 0.72), 0.0), 1.0)
                    let y = size.height * (1.0 - CGFloat(v) * 0.92)
                    let pt = CGPoint(x: x, y: y)
                    fillPath.addLine(to: pt)
                    if i == 0 { strokePath.move(to: pt) } else { strokePath.addLine(to: pt) }
                }
                fillPath.addLine(to: CGPoint(x: size.width, y: size.height))
                fillPath.closeSubpath()

                let grad = Gradient(colors: [Color.noirStone.opacity(0.52), Color.noirStone.opacity(0.08)])
                ctx.fill(fillPath, with: .linearGradient(grad, startPoint: CGPoint(x: 0, y: 0), endPoint: CGPoint(x: 0, y: size.height)))
                ctx.stroke(strokePath, with: .color(Color.noirPaper.opacity(0.88)), lineWidth: 1.1)

                // Highlight clipping indicator at right edge
                let clipLevel = max(bins[n - 1], bins[n - 2])
                if clipLevel > 0.18 {
                    let clipRect = CGRect(x: size.width - 2.5, y: 0, width: 2.5, height: size.height)
                    ctx.fill(Path(clipRect), with: .color(Color.noirRec.opacity(0.92)))
                }
            }

            HStack(spacing: 3) {
                Image(systemName: "chart.xyaxis.line")
                    .font(.system(size: 7.5, weight: .bold))
                Text("HIST")
                    .font(.system(size: 7, weight: .bold))
                    .tracking(0.4)
            }
            .foregroundColor(.noirStone.opacity(0.75))
            .padding(.top, 1)
            .padding(.leading, 2)
        }
        .frame(width: 96, height: 38)
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .background(Color.noirMattePanel)
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(Color.white.opacity(0.14), lineWidth: 0.75)
        )
    }
}

/// Real-time 48-column Cinema Waveform Monitor with 0 / 50 / 100 IRE scale & phosphor trace
struct CineFlowWaveformView: View {
    @ObservedObject var telemetry: LiveTelemetryStore

    var body: some View {
        HStack(spacing: 4) {
            VStack {
                Text("100")
                Spacer()
                Text("50")
                Spacer()
                Text("0")
            }
            .font(.system(size: 6.5, weight: .semibold).monospacedDigit())
            .foregroundColor(.noirPaper.opacity(0.45))
            .frame(width: 15, height: 46, alignment: .trailing)

            ZStack {
                // 0 / 50 / 100 IRE horizontal graticule
                VStack {
                    Rectangle().fill(Color.noirRec.opacity(0.42)).frame(height: 0.6)
                    Spacer()
                    Rectangle().fill(Color.white.opacity(0.20)).frame(height: 0.6)
                    Spacer()
                    Rectangle().fill(Color.white.opacity(0.18)).frame(height: 0.6)
                }
                .padding(.vertical, 3)

                Canvas { ctx, size in
                    let cols = telemetry.waveformColumns
                    guard !cols.isEmpty else { return }
                    let stepW = size.width / CGFloat(cols.count)
                    var meanPath = Path()
                    for (i, c) in cols.enumerated() {
                        let x = CGFloat(i) * stepW + stepW * 0.5
                        let yMin = size.height * (1.0 - CGFloat(min(max(c.x, 0), 1)))
                        let yAvg = size.height * (1.0 - CGFloat(min(max(c.y, 0), 1)))
                        let yMax = size.height * (1.0 - CGFloat(min(max(c.z, 0), 1)))
                        var span = Path()
                        span.move(to: CGPoint(x: x, y: yMin))
                        span.addLine(to: CGPoint(x: x, y: yMax))
                        let colColor: Color = (c.z > 0.92) ? .noirRec.opacity(0.85) : Color.noirStone.opacity(0.48)
                        ctx.stroke(span, with: .color(colColor), lineWidth: max(1.4, stepW * 0.68))

                        let avgPt = CGPoint(x: x, y: yAvg)
                        if i == 0 { meanPath.move(to: avgPt) } else { meanPath.addLine(to: avgPt) }
                    }
                    ctx.stroke(meanPath, with: .color(Color.noirPaper.opacity(0.92)), lineWidth: 1.2)
                }
            }
            .frame(width: 128, height: 46)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .background(Color.noirMattePanel)
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(Color.white.opacity(0.14), lineWidth: 0.75)
        )
    }
}

/// Live Gyroscope Electronic Horizon Level (isolated inside LiveTelemetryStore — zero parent redraws!)
struct NoirGyroHorizonLevelView: View {
    @ObservedObject var telemetry: LiveTelemetryStore

    var body: some View {
        let deg = telemetry.horizonRollDegrees
        let isLevel = abs(deg) <= 1.2

        ZStack {
            // Fixed side reference ticks
            HStack(spacing: 68) {
                Rectangle()
                    .fill(Color.white.opacity(0.32))
                    .frame(width: 14, height: 1.0)
                Rectangle()
                    .fill(Color.white.opacity(0.32))
                    .frame(width: 14, height: 1.0)
            }

            // Rotating live horizon bar
            Rectangle()
                .fill(isLevel ? Color.noirStone : Color.white.opacity(0.68))
                .frame(width: isLevel ? 62 : 52, height: isLevel ? 1.8 : 1.2)
                .rotationEffect(.degrees(-deg))
        }
        .allowsHitTesting(false)
    }
}

extension Color {
    /// KINO v15.0: Obsidian Glass & Brushed Champagne Gold (#D8B37A) — Leica / ARRI luxury OLED palette!
    static let noirSlate = Color(red: 0.043, green: 0.043, blue: 0.051)              // #0B0B0D deep obsidian hardware deck
    static let noirMattePanel = Color(red: 0.078, green: 0.078, blue: 0.094).opacity(0.86) // #141418 smoked obsidian glass
    static let noirTabBar = Color(red: 0.035, green: 0.035, blue: 0.043).opacity(0.96)     // #09090B matte obsidian dock
    static let noirStone = Color(red: 0.847, green: 0.702, blue: 0.478)              // #D8B37A warm champagne gold
    static let noirPaper = Color(red: 0.949, green: 0.937, blue: 0.914)              // #F2EFE9 crisp warm white
    static let noirStoneMuted = Color(red: 0.541, green: 0.525, blue: 0.494)         // #8A867E refined muted silver-taupe
    static let noirRec = Color(red: 0.878, green: 0.192, blue: 0.165)                // #E0312A cinema crimson REC
    static let noirTeal = Color(red: 0.369, green: 0.831, blue: 0.784)               // #5ED4C8 precision teal LED & audio

    // Compatibility aliases so all views share the exact Obsidian & Champagne Gold palette!
    static let luxChampagne = noirPaper
    static let luxGold = noirStone
    static let luxBronze = noirStoneMuted
    static let luxOnyx = noirSlate
    static let luxRuby = noirRec
    static let amberAccent = noirStone
    static let bmBackground = Color(red: 0.035, green: 0.035, blue: 0.043)           // #09090B deep obsidian
    static let bmPanel = Color(red: 0.075, green: 0.075, blue: 0.090)                // #131317 obsidian card
    static let bmElevated = Color(red: 0.118, green: 0.118, blue: 0.137)             // #1E1E23 elevated gunmetal
    static let bmBorder = Color.white.opacity(0.13)
    static let bmRed = noirRec
    static let cinemaSurface = Color(red: 0.055, green: 0.055, blue: 0.067)
}

extension LinearGradient {
    /// Brushed Champagne Gold metallic ring for the signature REC shutter button
    static let luxGoldRing = LinearGradient(
        colors: [
            Color(red: 0.949, green: 0.863, blue: 0.678), // highlight champagne
            Color(red: 0.784, green: 0.616, blue: 0.361), // warm brushed gold
            Color(red: 0.561, green: 0.420, blue: 0.216), // deep bronze shadow
            Color(red: 0.875, green: 0.749, blue: 0.529)  // lower specular sheen
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    /// Deep glowing cinema ruby jewel for the REC center
    static let luxRubyCenter = LinearGradient(
        colors: [
            Color(red: 0.957, green: 0.275, blue: 0.227),
            Color(red: 0.745, green: 0.118, blue: 0.098)
        ],
        startPoint: .top,
        endPoint: .bottom
    )

    static let luxGoldMetal = LinearGradient(
        colors: [Color.noirStone, Color.noirStone],
        startPoint: .top,
        endPoint: .bottom
    )

    static let luxRubyJewel = luxRubyCenter

    static let luxSmokedGlass = LinearGradient(
        colors: [
            Color(red: 0.090, green: 0.090, blue: 0.110).opacity(0.92),
            Color(red: 0.055, green: 0.055, blue: 0.068).opacity(0.94)
        ],
        startPoint: .top,
        endPoint: .bottom
    )
}
