import AppKit
import SwiftUI

// MARK: - Panels

@MainActor
func chooseSource(_ store: Store, startAt: URL? = nil, message: String? = nil) {
    let p = NSOpenPanel()
    p.title = "Open a Photos Library or Database"
    p.message = message ?? "Choose a .photoslibrary, or a Photos.sqlite file you copied out of one."
    p.prompt = "Open"
    p.canChooseFiles = true
    p.canChooseDirectories = true
    p.allowsMultipleSelection = false
    p.treatsFilePackagesAsDirectories = true
    p.directoryURL = (startAt ?? store.lastSource)?.deletingLastPathComponent()
        ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Pictures")
    if p.runModal() == .OK, let url = p.url { store.open(url) }
}

@MainActor
func chooseExportFolder(_ store: Store) {
    let p = NSOpenPanel()
    p.title = "Export Originals"
    p.message = "Saves the originals of items marked Download, plus edited versions. Anything already exported here is skipped."
    p.prompt = "Export Here"
    p.canChooseFiles = false
    p.canChooseDirectories = true
    p.canCreateDirectories = true
    if p.runModal() == .OK, let url = p.url { store.startExport(to: url) }
}

@MainActor
func chooseCSV(_ store: Store) {
    let p = NSSavePanel()
    p.nameFieldStringValue = "\(store.sourceName) by size.csv"
    p.allowedContentTypes = [.commaSeparatedText]
    if p.runModal() == .OK, let url = p.url { store.exportCSV(to: url) }
}

// MARK: - Root

struct ContentView: View {
    @Environment(Store.self) private var store
    @State private var confirmDelete = false
    @State private var confirmClear = false
    @State private var dropTargeted = false

    var body: some View {
        @Bindable var store = store
        Group {
            if store.items.isEmpty {
                EmptyState(targeted: dropTargeted)
            } else {
                NavigationSplitView {
                    SidebarView()
                        .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 320)
                } detail: {
                    Group {
                        if store.sidebar == .saveSpace {
                            SaveSpaceView { confirmDelete = true }
                        } else if store.sidebar == .messages {
                            MessagesView()
                        } else {
                            LibraryView()
                        }
                    }
                    .inspector(isPresented: $store.showPreview) {
                        PreviewPane(store: store)
                            .inspectorColumnWidth(min: 300, ideal: 400, max: 900)
                    }
                }
                .toolbar { toolbar }
                .searchable(text: $store.search, placement: .toolbar, prompt: "Search")
                .navigationTitle(store.sourceName)
                .navigationSubtitle("\(store.items.count.formatted()) items · \(formatBytes(store.summary.total))")
                .toolbarTitleMenu {
                    Button("Open Another Library…") { chooseSource(store) }
                    Divider()
                    RecentMenuItems(store: store)
                }
            }
        }
        .frame(minWidth: 980, minHeight: 600)
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first else { return false }
            store.open(url)
            return true
        } isTargeted: { dropTargeted = $0 }
        .overlay {
            if store.loading {
                VStack(spacing: 10) {
                    ProgressView().controlSize(.large)
                    Text("Reading library…").foregroundStyle(.secondary)
                }
                .padding(28)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                .shadow(color: .black.opacity(0.12), radius: 20, y: 6)
            }
        }
        .alert(store.alert?.title ?? "", isPresented: Binding(
            get: { store.alert != nil }, set: { if !$0 { store.alert = nil } }
        )) {
            Button("OK") { store.alert = nil }
        } message: {
            Text(store.alert?.message ?? "")
        }
        .confirmationDialog(
            "Delete \(store.markedCount(.delete).formatted()) items from your library?",
            isPresented: $confirmDelete
        ) {
            Button("Delete \(formatBytes(store.markedSize(.delete)))", role: .destructive) {
                Task { await store.deleteMarked() }
            }
        } message: {
            Text("They move to Recently Deleted in Photos on all your devices, and can be recovered there for 30 days. Photos will ask once more.")
        }
        .confirmationDialog("Clear every Download, Keep and Delete choice?", isPresented: $confirmClear) {
            Button("Clear All Choices", role: .destructive) { store.clearChoices() }
        }
        .sheet(item: $store.albumTarget) { AddToAlbumView(store: store, target: $0) }
        .focusedSceneValue(\.confirmDelete, $confirmDelete)
        .marksWithUndo(store)
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        @Bindable var store = store
        ToolbarItem(placement: .primaryAction) {
            Picker("View", selection: Binding(
                get: { store.thumbSize == .off ? 0 : 1 },
                set: { if ($0 == 1) != (store.thumbSize != .off) { store.toggleThumbnails() } })) {
                Label("List", systemImage: "list.bullet").tag(0)
                Label("Thumbnails", systemImage: "photo").tag(1)
            }
            .pickerStyle(.segmented)
            .labelStyle(.iconOnly)
            .help("List or thumbnails (⌘T). Thumbnail size is in the View menu.")
        }
        ToolbarItem(placement: .primaryAction) {
            ActionsMenu(confirmDelete: $confirmDelete, confirmClear: $confirmClear)
        }
        ToolbarItem(placement: .primaryAction) {
            Button { store.togglePreview() } label: {
                Label("Preview", systemImage: "sidebar.trailing")
            }
            .help("Show or hide the preview (Space)")
        }
        ToolbarItem(placement: .primaryAction) {
            SettingsLink { Label("Settings", systemImage: "gearshape") }
                .help("Settings (⌘,)")
        }
    }
}

/// The toolbar's ⋯ menu. Its own view, so selecting rows doesn't redraw the whole window.
struct ActionsMenu: View {
    @Environment(Store.self) private var store
    @Binding var confirmDelete: Bool
    @Binding var confirmClear: Bool

    var body: some View {
        Menu {
            Section("Photos") {
                Button("Add Selected to Album…", systemImage: "rectangle.stack.badge.plus") { store.addToAlbum() }
                    .disabled(store.selection.isEmpty)
                Button("Add All \(store.visible.count.formatted()) Shown to Album…", systemImage: "rectangle.stack.badge.plus") {
                    store.addShownToAlbum()
                }
                .disabled(store.visible.isEmpty)
                Button("Make Choice Albums", systemImage: "rectangle.stack") { Task { await store.makeAlbums() } }
                    .disabled(!store.canMakeAlbums)
                Button("Export Originals Marked Download…", systemImage: "square.and.arrow.down") { chooseExportFolder(store) }
                    .disabled((store.markedCount(.download) == 0))
                Button("Delete Items Marked Delete…", systemImage: "trash", role: .destructive) { confirmDelete = true }
                    .disabled((store.markedCount(.delete) == 0))
            }
            Section {
                Button("Export List as CSV…", systemImage: "tablecells") { chooseCSV(store) }
                Button("Switch to Classic Layout", systemImage: "rectangle.grid.1x2") { store.useClassicLayout(true) }
                Button("Clear All Choices…", systemImage: "xmark.circle") { confirmClear = true }
                    .disabled(store.choices.isEmpty)
            }
        } label: {
            Label("Actions", systemImage: "ellipsis.circle")
        }
        .disabled(store.busy)
        .help("Albums, export and delete")
    }
}

/// The list: header with filters, the table, and a slim status line.
struct LibraryView: View {
    var body: some View {
        VStack(spacing: 0) {
            LibraryHeader()
            MediaTable()
            StatusBar()
        }
    }
}

// MARK: - Empty state

struct EmptyState: View {
    @Environment(Store.self) private var store
    let targeted: Bool
    @State private var showHelp = false

    var body: some View {
        VStack(spacing: 22) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 112, height: 112)
                .shadow(color: .black.opacity(0.15), radius: 12, y: 6)
            VStack(spacing: 8) {
                Text("Spacewise").font(.system(size: 30, weight: .bold))
                Text("See what takes up space in your Photos library, decide what to keep,\nand free up storage on your Mac and in iCloud.")
                    .font(.title3)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
            }
            VStack(spacing: 10) {
                if let last = store.lastSource {
                    Button { store.open(last, fromRecent: true) } label: {
                        Text("Open “\(Store.recentTitle(last))”").frame(minWidth: 240)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                    Button("Choose Another Library…") { chooseSource(store) }
                        .buttonStyle(.link)
                } else {
                    Button { chooseSource(store) } label: {
                        Text("Open Photos Library…").frame(minWidth: 240)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                }
            }
            if store.recents.count > 1 { RecentList() }
            VStack(spacing: 10) {
                Toggle("Reopen the last library at launch", isOn: Binding(
                    get: { store.reopenAtLaunch }, set: { store.reopenAtLaunch = $0 }))
                    .toggleStyle(.checkbox)
                    .foregroundStyle(.secondary)
                HStack(spacing: 16) {
                    Button(showHelp ? "Hide Help" : "Can't open your library?") { withAnimation(.snappy) { showHelp.toggle() } }
                        .buttonStyle(.link)
                    SettingsLink { Text("Settings…") }
                        .buttonStyle(.link)
                }
                .font(.callout)
                if showHelp {
                    Text("Quit Photos. In Finder, right-click your library → Show Package Contents → open “database”. Copy Photos.sqlite (and Photos.sqlite-wal and -shm, if there) to your Desktop, then open that copy here or drop it on this window. Or give Spacewise Full Disk Access in System Settings → Privacy & Security.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 460)
                        .transition(.opacity)
                }
            }
            .font(.callout)
        }
        .padding(48)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            RoundedRectangle(cornerRadius: 18)
                .strokeBorder(targeted ? Color.accentColor : .clear, style: StrokeStyle(lineWidth: 2, dash: [7]))
                .background(RoundedRectangle(cornerRadius: 18).fill(targeted ? Color.accentColor.opacity(0.05) : .clear))
                .padding(14)
        }
    }
}

/// Other recent libraries, as a quiet rounded list.
struct RecentList: View {
    @Environment(Store.self) private var store

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Recent").font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.leading, 4)
            VStack(spacing: 0) {
                ForEach(Array(store.recents.dropFirst().enumerated()), id: \.element) { i, url in
                    if i > 0 { Divider().padding(.leading, 40) }
                    RecentRow(url: url)
                }
            }
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.07)))
        }
        .frame(width: 420)
    }
}

struct RecentRow: View {
    @Environment(Store.self) private var store
    let url: URL
    @State private var hover = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: url.pathExtension == "photoslibrary" ? "photo.stack" : "cylinder.split.1x2")
                .foregroundStyle(.secondary)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(Store.recentTitle(url)).lineLimit(1)
                Text(url.deletingLastPathComponent().path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            Button { store.forget(url) } label: { Image(systemName: "xmark.circle.fill") }
                .buttonStyle(.borderless)
                .foregroundStyle(.tertiary)
                .opacity(hover ? 1 : 0)
                .help("Remove from this list")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(hover ? Color.primary.opacity(0.05) : .clear)
        .contentShape(Rectangle())
        .onTapGesture { store.open(url, fromRecent: true) }
        .onHover { hover = $0 }
    }
}

/// Recent libraries as menu items (title menu and File → Open Recent).
struct RecentMenuItems: View {
    let store: Store

    var body: some View {
        ForEach(store.recents, id: \.self) { url in
            Button(Store.recentTitle(url)) { store.open(url, fromRecent: true) }
        }
        if !store.recents.isEmpty {
            Divider()
            Toggle("Reopen Last Library at Launch", isOn: Binding(
                get: { store.reopenAtLaunch }, set: { store.reopenAtLaunch = $0 }))
            Button("Clear Menu") { store.clearRecents() }
        }
    }
}

// MARK: - Table

struct MediaTable: View {
    @Environment(Store.self) private var store
    var classic = false
    // Which columns are shown and their widths; right-click the header to change. Kept between launches.
    @State private var columns: TableColumnCustomization<MediaItem> = {
        guard let data = UserDefaults.standard.data(forKey: "tableColumns"),
              let saved = try? JSONDecoder().decode(TableColumnCustomization<MediaItem>.self, from: data) else { return .init() }
        return saved
    }()

    var body: some View {
        if classic {
            table.tableStyle(.automatic)
        } else {
            table.tableStyle(.inset(alternatesRowBackgrounds: true))
        }
    }

    private var table: some View {
        @Bindable var store = store
        let largest = store.summary.largest
        return Table(store.visible, selection: $store.selection, sortOrder: $store.sortOrder, columnCustomization: $columns) {
            TableColumn("Name", value: \.name) { item in
                HStack(spacing: 4) {
                    if store.thumbSize != .off {
                        ThumbnailView(id: item.id, isVideo: item.isVideo, side: store.thumbSize.side)
                            .padding(.trailing, 6)
                            .padding(.vertical, 2)
                    }
                    Text(item.name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .strikethrough(store.choices[item.id] == .delete)
                        .foregroundStyle(store.choices[item.id] == .delete ? .secondary : .primary)
                    if item.favorite {
                        Image(systemName: "heart.fill").imageScale(.small).foregroundStyle(.pink).help("Favorite")
                    }
                    if item.hidden {
                        Image(systemName: "eye.slash").imageScale(.small).foregroundStyle(.secondary).help("Hidden")
                    }
                }
            }
            .width(min: 140, ideal: 190)
            .customizationID("name")
            .disabledCustomizationBehavior(.visibility)

            TableColumn("Choice") { item in
                ChoiceButtons(store: store, id: item.id)
            }
            .width(min: 80, ideal: 84)
            .customizationID("choice")

            TableColumn("Kind", value: \.kind) { item in
                Text(item.kind).foregroundStyle(.secondary).help(item.width > 0 ? "\(item.width) × \(item.height)" : "")
            }
            .width(min: 60, ideal: 70)
            .customizationID("kind")

            TableColumn("Size", value: \.size) { item in
                HStack(spacing: 8) {
                    Text(formatBytes(item.size)).monospacedDigit()
                        .frame(width: 70, alignment: .trailing)
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.quaternary.opacity(0.6))
                            Capsule().fill(.tint.opacity(0.75))
                                .frame(width: max(2, g.size.width * CGFloat(Double(item.size) / Double(largest))))
                        }
                    }
                    .frame(height: 4)
                }
            }
            .width(min: 110, ideal: 125)
            .customizationID("size")

            TableColumn("Length", value: \.duration) { item in
                Text(item.isVideo ? formatDuration(item.duration) : "").monospacedDigit().foregroundStyle(.secondary)
            }
            .width(min: 44, ideal: 50)
            .customizationID("length")

            TableColumn("Date", value: \.date) { item in
                Text(item.hasDate ? item.date.formatted(date: .abbreviated, time: .omitted) : "").foregroundStyle(.secondary)
            }
            .width(min: 80, ideal: 92)
            .customizationID("date")

            TableColumn("Source", value: \.source) { item in
                Text(item.source)
                    .lineLimit(1)
                    .foregroundStyle(item.source == "Unknown" ? .tertiary : .secondary)
                    .help(item.camera.isEmpty ? item.source : "\(item.source) · \(item.camera)")
            }
            .width(min: 70, ideal: 95)
            .customizationID("source")

            TableColumn("Stored", value: \.whereText) { item in
                HStack(spacing: 4) {
                    if item.onMac == false {
                        Image(systemName: "icloud").imageScale(.small).foregroundStyle(.secondary)
                    }
                    Text(item.onMac == false ? "iCloud" : item.onMac == true ? "This Mac" : "—").foregroundStyle(.secondary)
                    if item.uploaded == false {
                        Image(systemName: "icloud.slash").imageScale(.small).foregroundStyle(.orange)
                            .help("Not uploaded to iCloud yet. This may be the only copy.")
                    }
                }
            }
            .width(min: 70, ideal: 88)
            .customizationID("stored")

            TableColumn("Location", value: \.placeSort) { item in
                Text(item.placeText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(item.hasPlaceName ? .secondary : .tertiary)
                    .help(item.hasPlaceName ? item.placeText
                          : item.hasCoordinates ? "Coordinates only. Use “Look up places” to get names." : "")
            }
            .width(min: 90, ideal: 135)
            .customizationID("location")

            TableColumn("People", value: \.peopleText) { item in
                Text(item.peopleText)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(item.peopleText)
            }
            .width(min: 70, ideal: 105)
            .customizationID("people")

        }
        .id(store.listVersion)
        .contextMenu(forSelectionType: String.self) { ids in
            Button("Preview", systemImage: "eye") {
                if !ids.isEmpty { store.selection = ids }
                store.showPreview = true
            }
            Divider()
            ForEach(Choice.allCases, id: \.self) { c in
                Button("Mark \(c.title)", systemImage: c.symbol) { store.set(c, ids) }
            }
            Divider()
            Button("Clear Choice", systemImage: "xmark.circle") { store.set(nil, ids) }
            Divider()
            Button(ids.count > 1 ? "Add \(ids.count.formatted()) to Album…" : "Add to Album…",
                   systemImage: "rectangle.stack.badge.plus") { store.addToAlbum(ids) }
                .disabled(ids.isEmpty || store.busy)
        } primaryAction: { ids in
            // Double-click a row: show it in the preview.
            if !ids.isEmpty { store.selection = ids }
            store.showPreview = true
        }
        .onChange(of: store.columnsResetToken) { columns = .init() }
        .onChange(of: columns) { _, c in
            if let data = try? JSONEncoder().encode(c) { UserDefaults.standard.set(data, forKey: "tableColumns") }
        }
        .onKeyPress(.space) {
            store.togglePreview()
            return .handled
        }
    }
}

struct ChoiceButtons: View {
    let store: Store   // passed in: table cells don't reliably get the environment
    let id: String

    var body: some View {
        HStack(spacing: 8) {
            ForEach(Choice.allCases, id: \.self) { c in
                let on = store.choices[id] == c
                Button { store.toggle(c, id) } label: {
                    Image(systemName: on ? c.symbol + ".fill" : c.symbol)
                        .font(.system(size: 14))
                        .foregroundStyle(on ? c.color : Color.secondary.opacity(0.45))
                }
                .buttonStyle(.borderless)
                .help(c.title)
            }
        }
    }
}

// MARK: - Status bar

struct StatusBar: View {
    @Environment(Store.self) private var store

    var body: some View {
        HStack(spacing: 8) {
            if store.busy { ProgressView().controlSize(.mini) }
            Text(text).lineLimit(1)
            StatusActions()
            Spacer()
            let del = store.markedCount(.delete), down = store.markedCount(.download)
            if del > 0 || down > 0 {
                HStack(spacing: 12) {
                    if down > 0 {
                        Label(formatBytes(store.markedSize(.download)), systemImage: "arrow.down.circle.fill")
                            .foregroundStyle(.blue)
                            .help("\(down.formatted()) marked Download")
                    }
                    if del > 0 {
                        Label(formatBytes(store.markedSize(.delete)), systemImage: "trash.fill")
                            .foregroundStyle(.red)
                            .help("\(del.formatted()) marked Delete")
                    }
                }
                .labelStyle(.titleAndIcon)
                .monospacedDigit()
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private var text: String {
        if let s = store.status { return s }
        guard !store.selection.isEmpty else { return "Space to preview · ⌘1 Download · ⌘2 Keep · ⌘3 Delete" }
        return "\(store.selection.count.formatted()) selected · \(formatBytes(store.selectionSize))"
    }
}

/// Buttons that belong to what the status line says: stop an export, or bring the albums up to date.
struct StatusActions: View {
    @Environment(Store.self) private var store

    var body: some View {
        if store.exporting {
            Button("Cancel") { store.cancelExport() }.controlSize(.small)
        } else if store.albumsStale && !store.busy {
            Button("Update Choice Albums") { Task { await store.makeAlbums() } }
                .controlSize(.small)
                .help("Your choices changed since the “\(Store.albumPrefix)…” albums were made, so they may still hold items you decided to keep.")
        }
    }
}

extension View {
    /// Lets ⌘Z in this window take back marking.
    func marksWithUndo(_ store: Store) -> some View { modifier(UndoLink(store: store)) }
}

private struct UndoLink: ViewModifier {
    let store: Store
    @Environment(\.undoManager) private var undoManager

    func body(content: Content) -> some View {
        content.onChange(of: undoManager, initial: true) { _, m in store.undoManager = m }
    }
}

// MARK: - Focused values for menu commands

extension FocusedValues {
    @Entry var confirmDelete: Binding<Bool>?
}
