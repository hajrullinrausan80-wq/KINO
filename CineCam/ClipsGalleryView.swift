import SwiftUI
import AVKit
import AVFoundation
import Photos

struct ClipsGalleryView: View {
    @ObservedObject var engine: CameraEngine
    @ObservedObject private var l10n = L10n.shared
    @State private var selectedClip: RecordedClip?
    @State private var clipPendingDelete: RecordedClip?
    @State private var onlyFavorites = false

    private var displayedClips: [RecordedClip] {
        onlyFavorites ? engine.savedClips.filter { $0.isFavorite } : engine.savedClips
    }

    var body: some View {
        VStack(spacing: 0) {
            // Blackmagic Media Top Header
            HStack {
                Text(l10n.t("media_title"))
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(.white)

                Spacer()

                Picker("", selection: $onlyFavorites) {
                    Text("\(l10n.t("media_all")) (\(engine.savedClips.count))").tag(false)
                    Text("⭐ \(l10n.t("media_fav")) (\(engine.savedClips.filter { $0.isFavorite }.count))").tag(true)
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 210)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Color.bmPanel)
            .overlay(Divider().background(Color.bmBorder), alignment: .bottom)

            if displayedClips.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: onlyFavorites ? "star.slash" : "film.stack")
                        .font(.system(size: 40))
                        .foregroundColor(.white.opacity(0.28))
                    Text(onlyFavorites ? l10n.t("media_empty_fav") : l10n.t("media_empty"))
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.white.opacity(0.8))
                    Text(l10n.t("media_empty_desc"))
                        .font(.caption)
                        .foregroundColor(.white.opacity(0.45))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 165), spacing: 12)], spacing: 12) {
                        ForEach(displayedClips) { clip in
                            ClipThumbnailCard(
                                clip: clip,
                                onPlay: { selectedClip = clip },
                                onToggleFavorite: { engine.toggleClipFavorite(clip) },
                                onDelete: { clipPendingDelete = clip }
                            )
                        }
                    }
                    .padding(14)
                }
            }
        }
        .background(Color.bmBackground)
        .onAppear { engine.loadSavedClips() }
        .sheet(item: $selectedClip) { clip in
            ClipPlayerSheet(clip: clip, engine: engine, onDeleted: {
                selectedClip = nil
            })
        }
        .alert(l10n.t("confirm_delete_title"), isPresented: Binding(
            get: { clipPendingDelete != nil },
            set: { if !$0 { clipPendingDelete = nil } }
        )) {
            Button(l10n.t("btn_delete"), role: .destructive) {
                if let c = clipPendingDelete {
                    engine.deleteClip(c)
                }
                clipPendingDelete = nil
            }
            Button(l10n.t("btn_cancel"), role: .cancel) {
                clipPendingDelete = nil
            }
        } message: {
            Text(l10n.t("confirm_delete_msg"))
        }
    }
}

private struct ClipThumbnailCard: View {
    let clip: RecordedClip
    let onPlay: () -> Void
    let onToggleFavorite: () -> Void
    let onDelete: () -> Void

    @State private var thumbnail: UIImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: onPlay) {
                ZStack {
                    if let thumbnail {
                        Image(uiImage: thumbnail)
                            .resizable()
                            .scaledToFill()
                    } else {
                        Color.bmElevated
                        Image(systemName: "film")
                            .font(.title2)
                            .foregroundColor(.white.opacity(0.25))
                    }

                    // Play icon & duration badge
                    VStack {
                        HStack {
                            if clip.markerCount > 0 {
                                Text("🚩 \(clip.markerCount)")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundColor(.black)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.amberAccent)
                                    .clipShape(Capsule())
                            }
                            Spacer()
                            Text(clip.formattedDuration)
                                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                                .foregroundColor(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.black.opacity(0.7))
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                        }
                        Spacer()
                    }
                    .padding(6)

                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 32))
                        .foregroundColor(.white.opacity(0.88))
                        .shadow(radius: 4)
                }
                .frame(height: 104)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)

            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(clip.fileName.replacingOccurrences(of: ".mov", with: ""))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(.noirPaper)
                        .lineLimit(1)
                    Text(clip.metadataBadge.isEmpty ? clip.formattedSize : "\(clip.metadataBadge) · \(clip.formattedSize)")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundColor(.noirPaper.opacity(0.58))
                        .lineLimit(1)
                }

                Spacer()

                Button(action: onToggleFavorite) {
                    Image(systemName: clip.isFavorite ? "star.fill" : "star")
                        .font(.system(size: 13))
                        .foregroundColor(clip.isFavorite ? .amberAccent : .white.opacity(0.4))
                }
                .buttonStyle(.plain)

                ShareLink(item: clip.url) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 13))
                        .foregroundColor(.white.opacity(0.65))
                }
                .buttonStyle(.plain)

                Button(action: onDelete) {
                    Image(systemName: "trash")
                        .font(.system(size: 12))
                        .foregroundColor(.red.opacity(0.75))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(8)
        .background(Color.bmPanel)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.bmBorder, lineWidth: 0.8))
        .task(id: clip.id) {
            await loadThumbnail()
        }
    }

    private func loadThumbnail() async {
        let asset = AVURLAsset(url: clip.url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 360, height: 240)
        if let cgImage = try? await generator.image(at: .zero).image {
            await MainActor.run {
                thumbnail = UIImage(cgImage: cgImage)
            }
        }
    }
}

private struct ClipPlayerSheet: View {
    let clip: RecordedClip
    @ObservedObject var engine: CameraEngine
    var onDeleted: () -> Void = {}
    @ObservedObject private var l10n = L10n.shared
    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer?
    @State private var grabBanner: String?
    @State private var showEditor = false
    @State private var showDeleteConfirm = false

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                if let player {
                    VideoPlayer(player: player)
                        .ignoresSafeArea(edges: .bottom)
                }
                if let msg = grabBanner {
                    VStack {
                        Text(msg)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundColor(.noirPaper)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Color.noirMattePanel)
                            .clipShape(Capsule())
                            .padding(.top, 14)
                        Spacer()
                    }
                }
            }
            .navigationTitle(clip.fileName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    ShareLink(item: clip.url) {
                        Image(systemName: "square.and.arrow.up")
                            .foregroundColor(.amberAccent)
                    }
                    Button {
                        grabCurrentFrame()
                    } label: {
                        Image(systemName: "camera")
                            .foregroundColor(.amberAccent)
                    }
                    Button {
                        player?.pause()
                        showEditor = true
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                            .foregroundColor(.noirStone)
                    }
                    Button {
                        showDeleteConfirm = true
                    } label: {
                        Image(systemName: "trash")
                            .foregroundColor(.noirRec)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(l10n.t("close")) { dismiss() }
                        .foregroundColor(.amberAccent)
                }
            }
            .fullScreenCover(isPresented: $showEditor) {
                ClipEditorView(clip: clip, engine: engine)
            }
            .alert(l10n.t("confirm_delete_title"), isPresented: $showDeleteConfirm) {
                Button(l10n.t("btn_delete"), role: .destructive) {
                    player?.pause()
                    engine.deleteClip(clip)
                    onDeleted()
                    dismiss()
                }
                Button(l10n.t("btn_cancel"), role: .cancel) {}
            } message: {
                Text(l10n.t("confirm_delete_msg"))
            }
            .onAppear {
                let p = AVPlayer(url: clip.url)
                player = p
                p.play()
            }
            .onDisappear {
                player?.pause()
                player = nil
            }
        }
        .preferredColorScheme(.dark)
    }

    private func grabCurrentFrame() {
        let time = player?.currentTime() ?? .zero
        let asset = AVURLAsset(url: clip.url)
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.requestedTimeToleranceBefore = .zero
        gen.requestedTimeToleranceAfter = .zero
        Task {
            if let cg = try? await gen.image(at: time).image {
                let img = UIImage(cgImage: cg)
                PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
                    guard status == .authorized || status == .limited else { return }
                    PHPhotoLibrary.shared().performChanges({
                        PHAssetChangeRequest.creationRequestForAsset(from: img)
                    }) { ok, _ in
                        DispatchQueue.main.async {
                            grabBanner = ok ? "📸 \(L10n.shared.t("frame_grab")) ✓" : nil
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { grabBanner = nil }
                        }
                    }
                }
            }
        }
    }
}
