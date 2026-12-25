import Foundation
import Photos

// Exporting originals and keeping the choice albums in step with your choices.
// No AppKit here, so these can also run in a simulator for testing.

// MARK: - Export folder

/// A folder originals are exported to. It never overwrites a file, never leaves half a file
/// behind, and knows what it already holds, so exporting there again only adds what's new.
struct ExportFolder {
    static let manifestName = ".spacewise-export.json"
    static let partialPrefix = ".spacewise-partial-"

    struct Saved: Codable, Equatable { var name: String; var size: Int64 }
    /// What was saved for one library item. `modified` tells when it has changed since (an edit).
    struct Record: Codable, Equatable { var modified: Date?; var files: [String: Saved] }
    struct Incoming { var part: String; var name: String; var file: URL }

    let url: URL
    private(set) var records: [String: Record] = [:]
    private var fm: FileManager { .default }

    init(_ url: URL) {
        self.url = url
        if let data = try? Data(contentsOf: url.appendingPathComponent(Self.manifestName)) {
            records = (try? JSONDecoder().decode([String: Record].self, from: data)) ?? [:]
        }
        // Left over if the app quit in the middle of a file.
        for f in (try? fm.contentsOfDirectory(atPath: url.path)) ?? [] where f.hasPrefix(Self.partialPrefix) {
            try? fm.removeItem(at: url.appendingPathComponent(f))
        }
    }

    func saveManifest() {
        if let data = try? JSONEncoder().encode(records) {
            try? data.write(to: url.appendingPathComponent(Self.manifestName), options: .atomic)
        }
    }

    func newPartial() -> URL { url.appendingPathComponent(Self.partialPrefix + UUID().uuidString) }

    /// True when every part was saved here before, is still here, and the item hasn't changed.
    func has(_ id: String, modified: Date?, parts: [String]) -> Bool {
        guard let r = records[id], r.modified == modified, !parts.isEmpty else { return false }
        return parts.allSatisfy { p in r.files[p].map { size(url.appendingPathComponent($0.name)) == $0.size } ?? false }
    }

    /// Moves an item's finished files into place. They share one number when a name is taken
    /// ("IMG_1 2.HEIC" and "IMG_1 2.MOV"), so a Live Photo's two files stay a pair.
    /// A file that's already here with the same contents is kept instead of saved twice.
    /// Returns whether anything new was added.
    @discardableResult
    mutating func place(_ id: String, modified: Date?, _ files: [Incoming]) throws -> Bool {
        var used = Set<String>()
        let named = files.map { f -> (Incoming, String) in
            let clean = f.name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            var name = clean, n = 2
            while !used.insert(name.lowercased()).inserted { name = Self.numbered(clean, "-\(n)"); n += 1 }
            return (f, name)
        }
        var n = 1
        while true {
            let targets = named.map { ($0.0, url.appendingPathComponent(n == 1 ? $0.1 : Self.numbered($0.1, " \(n)"))) }
            let state = targets.map { f, dest in
                !fm.fileExists(atPath: dest.path) ? 0 : same(f.file, dest) ? 1 : 2   // free, same contents, taken
            }
            if state.contains(2) { n += 1; continue }
            var record = Record(modified: modified, files: [:])
            var added = false
            for ((f, dest), s) in zip(targets, state) {
                if s == 0 { try fm.moveItem(at: f.file, to: dest); added = true } else { try? fm.removeItem(at: f.file) }
                record.files[f.part] = Saved(name: dest.lastPathComponent, size: size(dest) ?? 0)
            }
            records[id] = record
            return added
        }
    }

    private func size(_ u: URL) -> Int64? {
        ((try? fm.attributesOfItem(atPath: u.path))?[.size] as? NSNumber)?.int64Value
    }

    private func same(_ a: URL, _ b: URL) -> Bool {
        size(a) == size(b) && fm.contentsEqual(atPath: a.path, andPath: b.path)
    }

    /// "IMG_1.MOV" + " 2" → "IMG_1 2.MOV"
    static func numbered(_ name: String, _ suffix: String) -> String {
        let ext = (name as NSString).pathExtension
        return (name as NSString).deletingPathExtension + suffix + (ext.isEmpty ? "" : "." + ext)
    }
}

// MARK: - Export

enum PhotoExporter {
    struct Report {
        var saved = 0, already = 0
        var failed: [(name: String, reason: String)] = []
        var cancelled = false
        var stopped: String?     // why it gave up early (a full disk)
    }

    struct Part { let resource: PHAssetResource; let key: String; let name: String }

    /// The original files, plus the edited version when there is one ("IMG_1 (edited).JPG").
    static func parts(of asset: PHAsset) -> [Part] {
        let all = PHAssetResource.assetResources(for: asset)
        let originals: Set<PHAssetResourceType> = [.photo, .video, .pairedVideo, .alternatePhoto, .audio]
        let edited: Set<PHAssetResourceType> = [.fullSizePhoto, .fullSizeVideo, .fullSizePairedVideo]
        let main = all.first { $0.type == .photo || $0.type == .video } ?? all.first { originals.contains($0.type) }
        let stem = main.map { ($0.originalFilename as NSString).deletingPathExtension } ?? "Item"
        return all.compactMap { r in
            let key = "\(r.type.rawValue)|\(r.originalFilename)"
            if originals.contains(r.type) { return Part(resource: r, key: key, name: r.originalFilename) }
            guard edited.contains(r.type) else { return nil }
            // Photos names edited files "FullSizeRender"; use the original's name instead.
            let ext = (r.originalFilename as NSString).pathExtension
            return Part(resource: r, key: key, name: stem + " (edited)" + (ext.isEmpty ? "" : "." + ext))
        }
    }

    /// Exports every asset, one at a time. Cancel the surrounding task to stop, even mid-download.
    static func run(_ assets: [PHAsset], to url: URL, progress: @escaping @Sendable (Int) -> Void) async -> Report {
        var folder = ExportFolder(url)
        var report = Report()
        defer { folder.saveManifest() }
        for (i, asset) in assets.enumerated() {
            if Task.isCancelled { report.cancelled = true; break }
            progress(i)
            let parts = parts(of: asset)
            let name = parts.first?.name ?? "Unnamed item"
            guard !parts.isEmpty else {
                report.failed.append((name, "Photos has no file for it."))
                continue
            }
            let id = String(asset.localIdentifier.prefix { $0 != "/" })
            if folder.has(id, modified: asset.modificationDate, parts: parts.map(\.key)) {
                report.already += 1
                continue
            }
            var incoming: [ExportFolder.Incoming] = []
            do {
                for p in parts {
                    let tmp = folder.newPartial()
                    incoming.append(.init(part: p.key, name: p.name, file: tmp))
                    try await ResourceDownload().write(p.resource, to: tmp)
                }
                if try folder.place(id, modified: asset.modificationDate, incoming) { report.saved += 1 } else { report.already += 1 }
            } catch {
                for f in incoming { try? FileManager.default.removeItem(at: f.file) }
                if Task.isCancelled || error is CancellationError { report.cancelled = true; break }
                report.failed.append((name, error.localizedDescription))
                if isDiskFull(error) { report.stopped = "The disk is full."; break }
            }
            if i % 25 == 24 { folder.saveManifest() }
        }
        return report
    }

    static func isDiskFull(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain && ns.code == NSFileWriteOutOfSpaceError { return true }
        if ns.domain == NSPOSIXErrorDomain && ns.code == Int(ENOSPC) { return true }
        return (ns.userInfo[NSUnderlyingErrorKey] as? NSError).map(isDiskFull) ?? false
    }
}

/// Streams one file out of Photos (from iCloud when needed). Unlike PhotoKit's own
/// "write to file", it can be cancelled in the middle of a large video.
private final class ResourceDownload: @unchecked Sendable {
    private let lock = NSLock()
    private var handle: FileHandle?
    private var continuation: CheckedContinuation<Void, Error>?
    private var request: PHAssetResourceDataRequestID?
    private var done: Swift.Result<Void, Error>?

    func write(_ resource: PHAssetResource, to url: URL) async throws {
        try Data().write(to: url)
        handle = try FileHandle(forWritingTo: url)
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                lock.lock()
                if let done { lock.unlock(); c.resume(with: done); return }   // cancelled before it began
                continuation = c
                lock.unlock()
                let id = PHAssetResourceManager.default().requestData(for: resource, options: options) { data in
                    self.received(data)
                } completionHandler: { error in
                    self.finish(error.map { .failure($0) } ?? .success(()))
                }
                lock.lock()
                request = id
                let stop = done != nil
                lock.unlock()
                if stop { PHAssetResourceManager.default().cancelDataRequest(id) }
            }
        } onCancel: {
            finish(.failure(CancellationError()))
        }
    }

    private func received(_ data: Data) {
        lock.lock()
        var failure: Error?
        if done == nil { do { try handle?.write(contentsOf: data) } catch { failure = error } }
        lock.unlock()
        if let failure { finish(.failure(failure)) }
    }

    private func finish(_ result: Swift.Result<Void, Error>) {
        lock.lock()
        guard done == nil else { lock.unlock(); return }
        var result = result
        do { try handle?.close() } catch { if case .success = result { result = .failure(error) } }
        handle = nil
        done = result
        let c = continuation, id = request
        continuation = nil
        lock.unlock()
        if case .failure = result, let id { PHAssetResourceManager.default().cancelDataRequest(id) }
        c?.resume(with: result)
    }
}

// MARK: - Choice albums

enum ChoiceAlbums {
    static func find(_ title: String) -> PHAssetCollection? {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "title = %@", title)
        return PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: options).firstObject
    }

    /// Makes the album match: adds `assets`, and takes out whatever `belongs` says no to
    /// (taking an item out of an album never deletes it). Doesn't make an empty album.
    static func sync(_ title: String, assets: [PHAsset], belongs: @escaping (String) -> Bool) async throws -> (added: Int, removed: Int) {
        var album = find(title)
        if album == nil {
            guard !assets.isEmpty else { return (0, 0) }
            var made: String?
            try await PHPhotoLibrary.shared().performChanges {
                made = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: title)
                    .placeholderForCreatedAssetCollection.localIdentifier
            }
            album = made.flatMap { PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [$0], options: nil).firstObject }
        }
        guard let album else { throw CocoaError(.fileNoSuchFile) }

        let hidden = PHFetchOptions()
        hidden.includeHiddenAssets = true
        var inside = Set<String>(), out: [PHAsset] = []
        PHAsset.fetchAssets(in: album, options: hidden).enumerateObjects { a, _, _ in
            inside.insert(a.localIdentifier)
            if !belongs(String(a.localIdentifier.prefix { $0 != "/" })) { out.append(a) }
        }
        let new = assets.filter { !inside.contains($0.localIdentifier) }
        // Large batches go in chunks so Photos stays responsive.
        for part in chunks(out) {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetCollectionChangeRequest(for: album)?.removeAssets(part as NSArray)
            }
        }
        for part in chunks(new) {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetCollectionChangeRequest(for: album)?.addAssets(part as NSArray)
            }
        }
        return (new.count, out.count)
    }

    private static func chunks(_ list: [PHAsset]) -> [[PHAsset]] {
        stride(from: 0, to: list.count, by: 1000).map { Array(list[$0..<min($0 + 1000, list.count)]) }
    }
}
