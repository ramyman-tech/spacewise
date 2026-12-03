import AVKit
import Observation
import Photos
import PhotosUI
import SwiftUI

/// Loads a preview of one item through Photos (downloading from iCloud when needed).
@Observable @MainActor
final class PreviewModel {
    var image: NSImage?
    var player: AVPlayer?
    var livePhoto: PHLivePhoto?
    var loading = false
    var progress: Double?
    var message: String?

    private var requests: [PHImageRequestID] = []
    private var currentID: String?

    func show(_ item: MediaItem?) async {
        cancel()
        currentID = item?.id
        guard let item else { return }

        var status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if status == .notDetermined { status = await PHPhotoLibrary.requestAuthorization(for: .readWrite) }
        guard currentID == item.id else { return }
        guard status == .authorized || status == .limited else {
            message = "Previews need access to Photos.\nTurn it on in System Settings → Privacy & Security → Photos."
            return
        }

        let fetch = PHFetchOptions()
        fetch.includeHiddenAssets = true
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: ["\(item.id)/L0/001"], options: fetch).firstObject else {
            message = "Not found in Photos.\nIt may have been deleted, or this database is from a different library."
            return
        }

        let id = item.id
        let manager = PHImageManager.default()
        let target = CGSize(width: 2000, height: 2000)
        loading = true

        let onProgress: (Double) -> Void = { [weak self] p in
            Task { @MainActor in if self?.currentID == id { self?.progress = p } }
        }

        // A still image for everything (the poster frame for videos).
        let io = PHImageRequestOptions()
        io.deliveryMode = .opportunistic
        io.resizeMode = .fast
        io.isNetworkAccessAllowed = true
        io.progressHandler = { p, _, _, _ in onProgress(p) }
        requests.append(manager.requestImage(for: asset, targetSize: target, contentMode: .aspectFit, options: io) { [weak self] img, info in
            let degraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
            let error = info?[PHImageErrorKey] as? Error
            Task { @MainActor in
                guard let self, self.currentID == id else { return }
                if let img { self.image = img }
                if !degraded {
                    self.loading = false
                    self.progress = nil
                    if img == nil, self.image == nil {
                        self.message = error.map { "Couldn't load the preview: \($0.localizedDescription)" }
                            ?? "Couldn't load the preview."
                    }
                }
            }
        })

        if asset.mediaType == .video {
            let vo = PHVideoRequestOptions()
            vo.isNetworkAccessAllowed = true
            vo.deliveryMode = .automatic
            vo.progressHandler = { p, _, _, _ in onProgress(p) }
            requests.append(manager.requestPlayerItem(forVideo: asset, options: vo) { [weak self] playerItem, _ in
                Task { @MainActor in
                    guard let self, self.currentID == id, let playerItem else { return }
                    self.player = AVPlayer(playerItem: playerItem)
                }
            })
        } else if asset.mediaSubtypes.contains(.photoLive) {
            let lo = PHLivePhotoRequestOptions()
            lo.isNetworkAccessAllowed = true
            lo.deliveryMode = .highQualityFormat
            requests.append(manager.requestLivePhoto(for: asset, targetSize: target, contentMode: .aspectFit, options: lo) { [weak self] live, _ in
                Task { @MainActor in
                    guard let self, self.currentID == id, let live else { return }
                    self.livePhoto = live
                }
            })
        }
    }

    func cancel() {
        for r in requests { PHImageManager.default().cancelImageRequest(r) }
        requests = []
        player?.pause()
        image = nil
        player = nil
        livePhoto = nil
        loading = false
        progress = nil
        message = nil
    }
}

// MARK: - Panel

struct PreviewPane: View {
    let store: Store
    @State private var model = PreviewModel()
    @State private var livePlay = 0

    var body: some View {
        let item = store.previewItem
        VStack(spacing: 0) {
            media(item)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.primary.opacity(0.045))
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .padding([.horizontal, .top], 12)
            if let item { details(item) }
        }
        .task(id: item?.id) { await model.show(item) }
        .onDisappear { model.cancel() }
    }

    private func media(_ item: MediaItem?) -> some View {
        ZStack {
            content(item)
            progressOverlay
        }
    }

    @ViewBuilder
    private func content(_ item: MediaItem?) -> some View {
        if item == nil {
            ContentUnavailableView("No Selection", systemImage: "photo",
                                   description: Text("Select a row to preview it."))
        } else if let player = model.player {
            PlayerView(player: player)
        } else if let live = model.livePhoto {
            ZStack(alignment: .topLeading) {
                LivePhotoView(livePhoto: live, playToken: livePlay)
                Button { livePlay += 1 } label: { Label("Play Live Photo", systemImage: "livephoto.play") }
                    .buttonStyle(.bordered)
                    .padding(10)
            }
        } else if let image = model.image {
            Image(nsImage: image).resizable().scaledToFit()
        } else if let message = model.message {
            ContentUnavailableView("No Preview", systemImage: "exclamationmark.triangle",
                                   description: Text(message))
        } else {
            Color.clear
        }
    }

    @ViewBuilder
    private var progressOverlay: some View {
        if model.loading || model.progress != nil {
            VStack(spacing: 8) {
                if let p = model.progress, p > 0 {
                    ProgressView(value: p).frame(width: 160)
                    Text("Downloading from iCloud…").font(.caption)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .padding(12)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
            .frame(maxHeight: .infinity, alignment: .bottom)
            .padding(.bottom, 16)
        }
    }

    private func details(_ item: MediaItem) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).font(.title3.weight(.semibold)).lineLimit(2).textSelection(.enabled)
                Text(store.selection.count > 1 ? "\(store.selection.count) selected · showing one"
                     : "\(formatBytes(item.size)) · \(item.kind)")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 5) {
                row("Size", formatBytes(item.size))
                row("Kind", item.kind + (item.width > 0 ? " · \(item.width) × \(item.height)" : ""))
                if item.isVideo { row("Length", formatDuration(item.duration)) }
                if item.hasDate { row("Date", item.date.formatted(date: .long, time: .shortened)) }
                if !item.placeText.isEmpty { row("Location", item.placeText) }
                row("Source", item.source == "Unknown" ? "Not recorded" : item.source)
                if !item.camera.isEmpty { row("Camera", item.camera) }
                if !item.people.isEmpty { row("People", item.peopleText) }
                row("Stored", item.whereText + (item.uploaded == false ? " · not uploaded to iCloud yet" : ""))
            }
            .font(.callout)
            HStack(spacing: 8) {
                ForEach(Choice.allCases, id: \.self) { c in
                    DecisionButton(choice: c, on: store.choices[item.id] == c) { store.toggle(c, item.id) }
                }
            }
            Text("↑ ↓ next item · ⌘1 ⌘2 ⌘3 to decide · Space hides preview")
                .font(.caption2).foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity)
        }
        .padding(16)
    }

    private func row(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
            Text(value).textSelection(.enabled)
        }
    }
}

/// A large, tinted decision button: icon over title.
struct DecisionButton: View {
    let choice: Choice
    let on: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: on ? choice.symbol + ".fill" : choice.symbol)
                    .font(.system(size: 18, weight: .medium))
                Text(choice.title).font(.callout.weight(on ? .semibold : .regular))
            }
            .foregroundStyle(on ? choice.color : .primary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 10)
                .fill(on ? choice.color.opacity(0.15) : Color.primary.opacity(hover ? 0.08 : 0.045)))
            .overlay(RoundedRectangle(cornerRadius: 10)
                .strokeBorder(on ? choice.color.opacity(0.45) : Color.primary.opacity(0.07)))
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .animation(.snappy(duration: 0.15), value: on)
    }
}

/// The standard macOS player view. (SwiftUI's VideoPlayer crashes in this app's build.)
struct PlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let v = AVPlayerView()
        v.controlsStyle = .inline
        v.videoGravity = .resizeAspect
        v.showsFullScreenToggleButton = true
        v.player = player
        return v
    }

    func updateNSView(_ v: AVPlayerView, context: Context) {
        if v.player !== player {
            v.player?.pause()
            v.player = player
        }
    }

    static func dismantleNSView(_ v: AVPlayerView, coordinator: ()) {
        v.player?.pause()
        v.player = nil
    }
}

/// Wraps PhotosUI's live photo view; bumping `playToken` plays it once.
struct LivePhotoView: NSViewRepresentable {
    let livePhoto: PHLivePhoto
    let playToken: Int

    final class Coordinator { var token = 0 }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> PHLivePhotoView {
        let v = PHLivePhotoView()
        v.contentMode = .aspectFit
        return v
    }

    func updateNSView(_ v: PHLivePhotoView, context: Context) {
        if v.livePhoto !== livePhoto { v.livePhoto = livePhoto }
        if context.coordinator.token != playToken {
            context.coordinator.token = playToken
            v.startPlayback(with: .full)
        }
    }
}
