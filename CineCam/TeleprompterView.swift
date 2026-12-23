import SwiftUI

struct TeleprompterOverlayView: View {
    @Binding var scriptText: String
    @Binding var isVisible: Bool

    @State private var isPlaying = false
    @State private var speed: Double = 36 // points per second
    @State private var fontSize: CGFloat = 18
    @State private var scrollOffset: CGFloat = 0
    @State private var showEditor = false
    @State private var timer: Timer?

    var body: some View {
        VStack(spacing: 7) {
            // Controls row (eye-comfort Warm Graphite + larger icons)
            HStack(spacing: 10) {
                Button {
                    togglePlay()
                } label: {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(.noirSlate)
                        .frame(width: 30, height: 28)
                        .background(Color.noirStone)
                        .clipShape(Capsule())
                }

                Button {
                    scrollOffset = 0
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundColor(.noirPaper.opacity(0.85))
                }

                Slider(value: $speed, in: 15...90)
                    .tint(.noirStone)
                    .frame(maxWidth: 86)

                Button {
                    fontSize = max(14, fontSize - 2)
                } label: {
                    Text("A-")
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundColor(.noirPaper.opacity(0.82))
                }

                Button {
                    fontSize = min(26, fontSize + 2)
                } label: {
                    Text("A+")
                        .font(.system(size: 12.5, weight: .bold))
                        .foregroundColor(.noirPaper.opacity(0.82))
                }

                Button {
                    isPlaying = false
                    stopTimer()
                    showEditor = true
                } label: {
                    Image(systemName: "pencil")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundColor(.noirPaper.opacity(0.85))
                }

                Spacer()

                Button {
                    stopTimer()
                    isVisible = false
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12.5, weight: .bold))
                        .foregroundColor(.noirPaper.opacity(0.75))
                }
            }

            // Scrolling script window
            GeometryReader { geo in
                VStack(alignment: .leading) {
                    Text(scriptText)
                        .font(.system(size: fontSize, weight: .semibold))
                        .foregroundColor(.noirPaper)
                        .lineSpacing(5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .offset(y: -scrollOffset)
                }
                .frame(width: geo.size.width, alignment: .topLeading)
            }
            .frame(height: 88)
            .clipped()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(Color.noirMattePanel)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.noirStone.opacity(0.32), lineWidth: 0.9)
        )
        .padding(.horizontal, 12)
        .onDisappear { stopTimer() }
        .sheet(isPresented: $showEditor) {
            NavigationStack {
                TextEditor(text: $scriptText)
                    .font(.body)
                    .padding(12)
                    .navigationTitle(L10n.shared.t("teleprompter_title"))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button(L10n.shared.t("done")) { showEditor = false }
                                .foregroundColor(.noirStone)
                        }
                    }
            }
            .preferredColorScheme(.dark)
        }
    }

    private func togglePlay() {
        isPlaying.toggle()
        if isPlaying {
            stopTimer()
            timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { _ in
                scrollOffset += CGFloat(speed / 30.0)
            }
        } else {
            stopTimer()
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }
}
