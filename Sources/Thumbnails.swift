import Photos
import SwiftUI

/// How big the thumbnails in the list are (off by default).
enum ThumbSize: String, CaseIterable, Identifiable {
    case off = "Off", small = "Small", large = "Large"
    var id: String { rawValue }
    var side: CGFloat { self == .large ? 72 : 36 }
}

/// Loads small previews from Photos for list rows, and keeps recent ones in memory.
@MainActor
final class ThumbnailLoader {
    static let shared = ThumbnailLoader()

    /// Turned off in tests that can't ask for Photos access.
    var enabled = true
    private let manager = PHCachingImageManager()
    private let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 3000
        return c
    }()
    private var assets: [String: PHAsset] = [:]
    private var access: Task<Bool, Never>?

    func cached(_ id: String, side: CGFloat) -> NSImage? {
        cache.object(forKey: "\(id)|\(Int(side))" as NSString)
    }

    private func authorized() async -> Bool {
        if access == nil {
            access = Task {
                var s = PHPhotoLibrary.authorizationStatus(for: .readWrite)
                if s == .notDetermined { s = await PHPhotoLibrary.requestAuthorization(for: .readWrite) }
                return s == .authorized || s == .limited
            }
        }
        return await access!.value
    }

    func image(for id: String, side: CGFloat) async -> NSImage? {
        let key = "\(id)|\(Int(side))" as NSString
        if let img = cache.object(forKey: key) { return img }
        guard enabled, await authorized(), !Task.isCancelled else { return nil }
        var asset = assets[id]
        if asset == nil {
            let fo = PHFetchOptions()
            fo.includeHiddenAssets = true
            asset = PHAsset.fetchAssets(withLocalIdentifiers: ["\(id)/L0/001"], options: fo).firstObject
            if let asset { assets[id] = asset }
        }
        guard let asset, !Task.isCancelled else { return nil }
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let target = CGSize(width: side * scale, height: side * scale)
        let opts = PHImageRequestOptions()
        opts.deliveryMode = .highQualityFormat
        opts.resizeMode = .fast
        opts.isNetworkAccessAllowed = true   // small previews only; Photos usually has them on the Mac already
        let manager = self.manager
        var requestID: PHImageRequestID = PHInvalidImageRequestID
        let img: NSImage? = await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<NSImage?, Never>) in
                requestID = manager.requestImage(for: asset, targetSize: target, contentMode: .aspectFill, options: opts) { img, _ in
                    cont.resume(returning: img)
                }
            }
        } onCancel: {
            Task { @MainActor in manager.cancelImageRequest(requestID) }
        }
        if let img { cache.setObject(img, forKey: key) }
        return img
    }
}

/// A square thumbnail for one row; videos get a small play mark.
struct ThumbnailView: View {
    let id: String
    let isVideo: Bool
    let side: CGFloat
    @State private var image: NSImage?

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Rectangle().fill(.quaternary)
            if let image = image ?? ThumbnailLoader.shared.cached(id, side: side) {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: isVideo ? "video" : "photo")
                    .font(.system(size: side * 0.3))
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if isVideo {
                Image(systemName: "play.fill")
                    .font(.system(size: max(7, side * 0.2)))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.6), radius: 1)
                    .padding(side > 50 ? 4 : 2)
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: side > 50 ? 6 : 4))
        .task(id: id) {
            image = nil
            image = await ThumbnailLoader.shared.image(for: id, side: side)
        }
    }
}
