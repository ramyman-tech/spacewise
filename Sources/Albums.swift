import Photos
import SwiftUI

/// The items an "Add to Album" sheet acts on.
struct AlbumTarget: Identifiable {
    let id = UUID()
    let ids: [String]
    let what: String   // "12 selected items", "all 340 items shown"
}

/// One of your albums in Photos.
struct AlbumInfo: Identifiable, Hashable {
    let id: String     // PhotoKit local identifier
    let title: String
    let count: Int
    let folder: String // "" when it isn't inside a folder
}

extension Store {
    /// Your own albums (not smart or shared albums, which can't be added to), sorted by name.
    func loadAlbums() async -> [AlbumInfo]? {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard status == .authorized || status == .limited else { return nil }
        return await Task.detached(priority: .userInitiated) {
            var out: [AlbumInfo] = []
            func walk(_ list: PHFetchResult<PHCollection>, folder: String) {
                list.enumerateObjects { c, _, _ in
                    if let album = c as? PHAssetCollection, album.assetCollectionSubtype == .albumRegular {
                        let n = album.estimatedAssetCount
                        out.append(AlbumInfo(id: album.localIdentifier, title: album.localizedTitle ?? "Untitled",
                                             count: n == NSNotFound ? PHAsset.fetchAssets(in: album, options: nil).count : n,
                                             folder: folder))
                    } else if let sub = c as? PHCollectionList {
                        let name = sub.localizedTitle ?? "Folder"
                        walk(PHCollection.fetchCollections(in: sub, options: nil),
                             folder: folder.isEmpty ? name : folder + " › " + name)
                    }
                }
            }
            walk(PHCollectionList.fetchTopLevelUserCollections(with: nil), folder: "")
            return out.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }.value
    }

    /// Adds the items to an existing album (`albumID`) or a new one named `newName`.
    /// Items already in the album stay put; Photos never adds the same item twice.
    func addToAlbum(_ ids: [String], albumID: String?, newName: String?) async {
        guard await authorize() else { return }
        busy = true
        defer { busy = false }
        status = "Finding \(ids.count.formatted()) items in Photos…"
        let assets = fetch(ids)
        guard !assets.isEmpty else {
            status = nil
            alert = ("Nothing was added", "None of these items were found in Photos. This database may be from a different library.")
            return
        }
        do {
            var album: PHAssetCollection?
            var title = newName ?? ""
            if let albumID {
                album = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [albumID], options: nil).firstObject
                title = album?.localizedTitle ?? title
            } else if let newName {
                var placeholder: String?
                try await PHPhotoLibrary.shared().performChanges {
                    placeholder = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: newName)
                        .placeholderForCreatedAssetCollection.localIdentifier
                }
                if let placeholder {
                    album = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [placeholder], options: nil).firstObject
                }
            }
            guard let album else {
                status = nil
                alert = ("Couldn't find that album", "It may have been deleted in Photos. Try again.")
                return
            }
            // Large batches go in chunks so Photos stays responsive.
            let chunk = 1000
            for start in stride(from: 0, to: assets.count, by: chunk) {
                let part = Array(assets[start..<min(start + chunk, assets.count)])
                status = "Adding to “\(title)”… \(start.formatted()) of \(assets.count.formatted())"
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetCollectionChangeRequest(for: album)?.addAssets(part as NSArray)
                }
            }
            let missing = ids.count - assets.count
            status = "Added \(assets.count == 1 ? "1 item" : "\(assets.count.formatted()) items") to “\(title)” in Photos."
                + (missing > 0 ? " \(missing.formatted()) weren't found in Photos." : "")
        } catch {
            status = nil
            alert = ("Couldn't add to the album", error.localizedDescription)
        }
    }
}

// MARK: - Sheet

struct AddToAlbumView: View {
    let store: Store
    let target: AlbumTarget
    var sampleAlbums: [AlbumInfo]? = nil   // for rendering tests without Photos access
    @Environment(\.dismiss) private var dismiss

    enum Mode: Hashable { case existing, new }
    @State private var mode = Mode.existing
    @State private var albums: [AlbumInfo]?
    @State private var denied = false
    @State private var search = ""
    @State private var picked: String?
    @State private var newName = ""
    @FocusState private var nameFocused: Bool

    private var size: Int64 {
        let ids = Set(target.ids)
        return store.items.reduce(0) { ids.contains($1.id) ? $0 + $1.size : $0 }
    }

    private var filtered: [AlbumInfo] {
        let q = search.trimmingCharacters(in: .whitespaces)
        guard let albums else { return [] }
        return q.isEmpty ? albums : albums.filter {
            $0.title.localizedCaseInsensitiveContains(q) || $0.folder.localizedCaseInsensitiveContains(q)
        }
    }

    private var trimmedName: String { newName.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var canAdd: Bool { mode == .existing ? picked != nil : !trimmedName.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Add to Album").font(.title2.weight(.semibold))
                Text("\(target.what.prefix(1).uppercased() + target.what.dropFirst()) · \(formatBytes(size))")
                    .foregroundStyle(.secondary)
            }
            Picker("", selection: $mode) {
                Text("Existing Album").tag(Mode.existing)
                Text("New Album").tag(Mode.new)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Group {
                if mode == .existing { existing } else { newAlbum }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            Text("Adding doesn't move or copy anything. Items stay in your library, and anything already in the album isn't added twice. With iCloud Photos on, the album appears on your other devices too.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(addTitle) { add() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canAdd)
            }
        }
        .padding(20)
        .frame(width: 460, height: 520)
        .task {
            var loaded = sampleAlbums
            if loaded == nil { loaded = await store.loadAlbums() }
            if let list = loaded {
                albums = list
                if list.isEmpty { mode = .new }
            } else {
                denied = true
            }
        }
        .onChange(of: mode) { _, m in if m == .new { nameFocused = true } }
    }

    private var addTitle: String {
        switch mode {
        case .existing:
            return picked.flatMap { id in albums?.first { $0.id == id } }.map { "Add to “\($0.title)”" } ?? "Add"
        case .new:
            return trimmedName.isEmpty ? "Create and Add" : "Create “\(trimmedName)” and Add"
        }
    }

    @ViewBuilder
    private var existing: some View {
        if denied {
            ContentUnavailableView("No Access to Photos", systemImage: "lock",
                                   description: Text("Turn it on in System Settings → Privacy & Security → Photos."))
        } else if albums == nil {
            ProgressView("Loading albums…").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if albums?.isEmpty == true {
            ContentUnavailableView("No Albums Yet", systemImage: "rectangle.stack",
                                   description: Text("Choose New Album to make one."))
        } else {
            VStack(spacing: 8) {
                TextField("Search albums", text: $search)
                    .textFieldStyle(.roundedBorder)
                List(filtered, selection: $picked) { a in
                    HStack {
                        Image(systemName: "rectangle.stack").foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(a.title).lineLimit(1)
                            if !a.folder.isEmpty {
                                Text(a.folder).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        Spacer()
                        Text(a.count.formatted()).foregroundStyle(.secondary).monospacedDigit()
                    }
                    .tag(a.id)
                }
                .listStyle(.bordered(alternatesRowBackgrounds: true))
                .contextMenu(forSelectionType: String.self) { _ in } primaryAction: { ids in
                    // Double-click an album to add right away.
                    if let id = ids.first { picked = id; add() }
                }
                .overlay {
                    if filtered.isEmpty {
                        Text("No albums match “\(search)”").foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var newAlbum: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Album name", text: $newName)
                .textFieldStyle(.roundedBorder)
                .focused($nameFocused)
                .onSubmit { if canAdd { add() } }
            if let albums, albums.contains(where: { $0.title.localizedCaseInsensitiveCompare(trimmedName) == .orderedSame }) {
                Label("You already have an album with this name. This makes a second one; choose Existing Album to add to it instead.",
                      systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func add() {
        guard canAdd else { return }
        let ids = target.ids
        let albumID = mode == .existing ? picked : nil
        let name = mode == .new ? trimmedName : nil
        dismiss()
        Task { await store.addToAlbum(ids, albumID: albumID, newName: name) }
    }
}
