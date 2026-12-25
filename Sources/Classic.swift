import AppKit
import SwiftUI

// The classic layout (before the redesign), kept so you can switch between the two
// with View → Use Classic Layout. It shares the store, table and pickers with the new one.

struct ClassicContentView: View {
    @Environment(Store.self) private var store
    @State private var confirmDelete = false
    @State private var confirmClear = false
    @State private var dropTargeted = false

    var body: some View {
        @Bindable var store = store
        Group {
            if store.items.isEmpty {
                ClassicEmptyState(targeted: dropTargeted)
            } else {
                VStack(spacing: 0) {
                    ClassicStatsBar()
                    ClassicFilterBar()
                    Divider()
                    MediaTable(classic: true)
                    Divider()
                    ClassicStatusBar()
                }
                .inspector(isPresented: $store.showPreview) {
                    PreviewPane(store: store)
                        .inspectorColumnWidth(min: 300, ideal: 420, max: 1000)
                }
                .toolbar { toolbar }
                .searchable(text: $store.search, placement: .toolbar, prompt: "Search names, places, people")
            }
        }
        .frame(minWidth: 940, minHeight: 560)
        .navigationTitle(store.sourceName.isEmpty ? "Spacewise" : store.sourceName)
        .navigationSubtitle(store.items.isEmpty ? "" : "\(store.items.count.formatted()) items · \(formatBytes(store.summary.total))")
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first else { return false }
            store.open(url)
            return true
        } isTargeted: { dropTargeted = $0 }
        .overlay {
            if store.loading {
                ProgressView("Reading library…")
                    .padding(24)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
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
            "Delete \(store.markedCount(.delete)) items from your library?",
            isPresented: $confirmDelete
        ) {
            Button("Delete \(formatBytes(store.markedSize(.delete)))", role: .destructive) {
                Task { await store.deleteMarked() }
            }
        } message: {
            Text("They move to Recently Deleted in Photos on all your devices, and can be recovered there for 30 days. Photos will ask once more.")
        }
        .sheet(isPresented: $store.showRecsSheet) {
            ClassicRecommendationsView {
                // Let the sheet close before the delete confirmation appears.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { confirmDelete = true }
            }
            .environment(store)
        }
        .sheet(item: $store.albumTarget) { AddToAlbumView(store: store, target: $0) }
        .confirmationDialog("Clear every Download, Keep and Delete choice?", isPresented: $confirmClear) {
            Button("Clear All Choices", role: .destructive) { store.clearChoices() }
        }
        .focusedSceneValue(\.confirmDelete, $confirmDelete)
        .marksWithUndo(store)
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        @Bindable var store = store
        ToolbarItemGroup(placement: .navigation) {
            Menu {
                Button("Choose…") { chooseSource(store) }
                if !store.recents.isEmpty { Divider() }
                RecentMenuItems(store: store)
            } label: {
                Label("Open", systemImage: "folder")
            } primaryAction: {
                chooseSource(store)
            }
            .help("Open another library or database (click and hold for recent ones)")
        }
        ToolbarItemGroup {
            Button { store.showRecsSheet = true } label: {
                Label("Save Space", systemImage: "lightbulb.max")
            }
            .help("Recommendations for freeing up space")
            Menu {
                Button("Add Selected to Album…", systemImage: "rectangle.stack.badge.plus") {
                    store.addToAlbum()
                }
                .disabled(store.selection.isEmpty)
                Button("Add All \(store.visible.count.formatted()) Shown to Album…", systemImage: "rectangle.stack.badge.plus") {
                    store.addShownToAlbum()
                }
                .disabled(store.visible.isEmpty)
                Divider()
                Button("Make Choice Albums in Photos", systemImage: "rectangle.stack") {
                    Task { await store.makeAlbums() }
                }
                .disabled(!store.canMakeAlbums)
                Button("Export Originals Marked Download…", systemImage: "square.and.arrow.down") {
                    chooseExportFolder(store)
                }
                .disabled((store.markedCount(.download) == 0))
                Divider()
                Button("Delete Items Marked Delete…", systemImage: "trash", role: .destructive) {
                    confirmDelete = true
                }
                .disabled((store.markedCount(.delete) == 0))
                Divider()
                Button("Export List as CSV…", systemImage: "tablecells") { chooseCSV(store) }
                Button("Switch to New Layout", systemImage: "sidebar.left") { store.useClassicLayout(false) }
                Button("Clear All Choices…", systemImage: "xmark.circle") { confirmClear = true }
                    .disabled(store.choices.isEmpty)
            } label: {
                Label("Actions", systemImage: "ellipsis.circle")
            }
            .disabled(store.busy)
            .help("Act on your choices")
            Menu {
                Picker("Thumbnails", selection: $store.thumbSize) {
                    ForEach(ThumbSize.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                Label("Thumbnails", systemImage: store.thumbSize == .off ? "photo" : "photo.fill")
            } primaryAction: {
                store.toggleThumbnails()
            }
            .help("Show thumbnails in the list (click and hold for size)")
            Button { store.togglePreview() } label: {
                Label("Preview", systemImage: store.showPreview ? "eye.fill" : "eye")
            }
            .help("Show or hide the preview (Space)")
            SettingsLink { Label("Settings", systemImage: "gearshape") }
                .help("Settings (⌘,)")
        }
    }
}


struct ClassicEmptyState: View {
    @Environment(Store.self) private var store
    let targeted: Bool

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "photo.stack")
                .font(.system(size: 54, weight: .light))
                .foregroundStyle(.tint)
            VStack(spacing: 6) {
                Text("Find what's taking up space").font(.title2.weight(.semibold))
                Text("Open your Photos library to see every photo and video, largest first.\nMark each one Download, Keep or Delete, then act on them in Photos.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
            }
            if let last = store.lastSource {
                HStack {
                    Button("Open “\(Store.recentTitle(last))” Again") { store.open(last, fromRecent: true) }
                        .keyboardShortcut(.defaultAction)
                    Button("Choose Another…") { chooseSource(store) }
                }
                .controlSize(.large)
                ClassicRecentList()
            } else {
                Button("Open Library or Database…") { chooseSource(store) }
                    .keyboardShortcut(.defaultAction)
                    .controlSize(.large)
            }
            GroupBox {
                VStack(alignment: .leading, spacing: 6) {
                    Text("If macOS blocks the library").font(.callout.weight(.semibold))
                    Text("Quit Photos. In Finder, right-click the library → Show Package Contents → open “database”. Copy Photos.sqlite (and Photos.sqlite-wal / -shm if they're there) to your Desktop, then open that copy here or drop it on this window.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(4)
            }
            .frame(maxWidth: 480)
            SettingsLink { Text("Settings…") }
                .buttonStyle(.link)
                .font(.callout)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(targeted ? Color.accentColor : .clear, style: StrokeStyle(lineWidth: 2, dash: [6]))
                .padding(12)
        }
    }
}

/// Recent libraries on the start screen, plus the reopen-at-launch setting.
struct ClassicRecentList: View {
    @Environment(Store.self) private var store

    var body: some View {
        @Bindable var store = store
        VStack(alignment: .leading, spacing: 8) {
            if store.recents.count > 1 {
                Text("Recent").font(.callout.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(store.recents.dropFirst(), id: \.self) { url in
                    HStack {
                        Button { store.open(url, fromRecent: true) } label: {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(Store.recentTitle(url))
                                Text(url.deletingLastPathComponent().path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Button { store.forget(url) } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.borderless)
                            .foregroundStyle(.tertiary)
                            .help("Remove from this list")
                    }
                    .padding(.vertical, 2)
                }
            }
            Toggle("Reopen the last library when the app starts", isOn: $store.reopenAtLaunch)
                .font(.callout)
        }
        .frame(maxWidth: 420, alignment: .leading)
    }
}


// MARK: - Stats

struct ClassicStatsBar: View {
    @Environment(Store.self) private var store

    var body: some View {
        let s = store.summary
        HStack(spacing: 10) {
            ClassicStat(value: formatBytes(s.total), label: "\(store.items.count.formatted()) items")
            ClassicStat(value: formatBytes(s.videoSize), label: "Videos (\(s.videoCount.formatted()))")
            ClassicStat(value: formatBytes(s.top100), label: "Largest 100 (\(percent(s.top100, s.total)))")
            if s.availabilityKnown {
                ClassicStat(value: formatBytes(s.cloudSize), label: "Only in iCloud (\(s.cloudCount.formatted()))")
            }
            ClassicStat(value: formatBytes(store.markedSize(.download)),
                 label: "Marked Download (\(store.markedCount(.download)))", tint: .blue)
            ClassicStat(value: formatBytes(store.markedSize(.delete)),
                 label: "Marked Delete (\(store.markedCount(.delete)))", tint: .red)
        }
        .padding(12)
    }

    private func percent(_ a: Int64, _ b: Int64) -> String {
        b > 0 ? "\(Int((Double(a) / Double(b) * 100).rounded()))%" : "0%"
    }
}

struct ClassicStat: View {
    let value: String
    let label: String
    var tint: Color = .primary

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.title3.weight(.semibold)).monospacedDigit().foregroundStyle(tint)
            Text(label).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }
}

// MARK: - Filters

struct ClassicFilterBar: View {
    @Environment(Store.self) private var store

    var body: some View {
        @Bindable var store = store
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 14) {
                HStack(spacing: 6) {
                    Text("Kind")
                    ClassicMenuButton(text: store.kinds.isEmpty ? Store.allKinds : store.kindsSummary,
                                      active: !store.kinds.isEmpty,
                                      help: "Photos, Live Photos, videos, slo-mo and more") {
                        KindPicker(store: store).frame(width: 320)
                    }
                }
                HStack(spacing: 6) {
                    Text("Source")
                    ClassicMenuButton(text: store.sources.isEmpty ? "Any app" : store.sourcesSummary,
                                      active: !store.sources.isEmpty,
                                      help: "The app that saved each item: Camera, WhatsApp, Messages, AirDrop…") {
                        SourcePicker(store: store).frame(width: 360, height: 480)
                    }
                }
                if store.summary.availabilityKnown {
                    Picker("Stored", selection: $store.whereFilter) {
                        ForEach(WhereFilter.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .fixedSize()
                }
                Picker("Choice", selection: $store.choiceFilter) {
                    ForEach(ChoiceFilter.allCases) { Text($0.rawValue).tag($0) }
                }
                .fixedSize()
                Toggle("Hide favorites", isOn: $store.hideFavorites)
                if let r = store.reviewFilter {
                    Button { store.reviewFilter = nil } label: {
                        Label("Reviewing: \(r.title)", systemImage: "xmark.circle.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .help("Show everything again")
                }
                Spacer(minLength: 0)
                if store.filtersActive {
                    Button("Reset Filters") { store.resetFilters() }
                }
            }
            HStack(spacing: 14) {
                HStack(spacing: 6) {
                    Text("Location")
                    ClassicPlaceButton(store: store)
                }
                HStack(spacing: 6) {
                    Text("People")
                    ClassicPeopleButton(store: store)
                }
                if store.geocoding {
                    Button("Stop Looking Up") { store.stopLookingUpPlaces() }
                } else if store.summary.pendingLookups > 0 {
                    Button("Look Up \(store.summary.pendingLookups.formatted()) Places…") { store.lookUpPlaces() }
                        .help("Some items only have map coordinates. This asks Apple Maps for their town, state and country, and remembers the answers.")
                }
                Divider().frame(height: 18)
                Toggle("Dates", isOn: $store.dateOn)
                DatePicker("From", selection: $store.dateFrom, displayedComponents: .date)
                    .labelsHidden()
                    .disabled(!store.dateOn)
                    .fixedSize()
                Text("to").foregroundStyle(store.dateOn ? .primary : .tertiary)
                DatePicker("To", selection: $store.dateTo, displayedComponents: .date)
                    .labelsHidden()
                    .disabled(!store.dateOn)
                    .fixedSize()
                Menu("Presets") {
                    ForEach(Store.DatePreset.allCases, id: \.self) { p in
                        Button(p.rawValue) { store.applyDatePreset(p) }
                    }
                }
                .fixedSize()
                Spacer(minLength: 0)
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
    }
}


struct ClassicStatusBar: View {
    @Environment(Store.self) private var store

    var body: some View {
        HStack(spacing: 8) {
            if store.busy || store.filtering { ProgressView().controlSize(.small) }
            Text(text).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            StatusActions()
            Spacer()
            Text("Space or double-click to preview · ⌘1 Download · ⌘2 Keep · ⌘3 Delete · ⌘0 Clear")
                .font(.caption).foregroundStyle(.tertiary).lineLimit(1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private var text: String {
        if let s = store.status { return s }
        let shown = store.visible.count == store.items.count
            ? "\(store.items.count.formatted()) items"
            : "\(store.visible.count.formatted()) of \(store.items.count.formatted()) shown"
        guard !store.selection.isEmpty else { return shown }
        return "\(shown) · \(store.selection.count) selected (\(formatBytes(store.selectionSize)))"
    }
}


struct ClassicPlaceButton: View {
    let store: Store
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: 4) {
                Text(store.placeSummary).lineLimit(1)
                Image(systemName: "chevron.down").imageScale(.small)
            }
        }
        .fixedSize()
        .tint(store.places.isEmpty ? nil : .accentColor)
        .buttonStyle(.bordered)
        .popover(isPresented: $open, arrowEdge: .bottom) {
            PlacePicker(store: store).frame(width: 400, height: 480)
        }
        .help("Choose countries, states or towns. Expand a country to pick inside it.")
    }
}


struct ClassicPeopleButton: View {
    let store: Store
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: 4) {
                Text(store.peopleSummary).lineLimit(1)
                Image(systemName: "chevron.down").imageScale(.small)
            }
        }
        .fixedSize()
        .tint(store.peopleFilter.isEmpty ? nil : .accentColor)
        .buttonStyle(.bordered)
        .disabled(store.summary.people.isEmpty)
        .popover(isPresented: $open, arrowEdge: .bottom) {
            PeoplePicker(store: store).frame(width: 360, height: 460)
        }
        .help(store.summary.people.isEmpty
              ? "This library has no named people. Name people in Photos' People album to filter by them."
              : "Show items with the people you check.")
    }
}


struct ClassicRecommendationsView: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    var onDeleteMarked: () -> Void = {}

    var body: some View {
        let recs = store.insights?.recs ?? []
        let all = (count: store.insights?.count ?? 0, size: store.insights?.size ?? 0)
        VStack(spacing: 0) {
            header(recs: recs, all: all)
            Divider()
            do {
                ScrollView {
                    if store.insights == nil {
                        ProgressView("Looking for ways to save space…").padding(.top, 40)
                    } else if recs.isEmpty {
                        Label("No duplicates, big videos or other easy wins were found.", systemImage: "checkmark.seal")
                            .foregroundStyle(.secondary)
                            .padding(.top, 16)
                    }
                    VStack(spacing: 10) {
                        ForEach(recs) { card($0) }
                        VideoGroupsSection(store: store) { dismiss() }
                            .padding(.top, 8)
                    }
                    .padding(16)
                }
            }
            Divider()
            footer
        }
        .frame(minWidth: 620, idealWidth: 680, minHeight: 520, idealHeight: 640)
        .onAppear { store.wantInsights(true) }
        .onDisappear { store.wantInsights(false) }
    }

    private func header(recs: [Recommendation], all: (count: Int, size: Int64)) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "lightbulb.max")
                .font(.system(size: 30))
                .foregroundStyle(.yellow)
            VStack(alignment: .leading, spacing: 4) {
                Text("Ways to save space").font(.title2.weight(.semibold))
                if all.count > 0 {
                    Text("Following all of these frees up to **\(formatBytes(all.size))** (\(itemCount(all.count)), \(percent(all.size)) of your library).")
                        .foregroundStyle(.secondary)
                    Text("Some suggestions overlap; the total counts each item once.")
                        .font(.caption).foregroundStyle(.tertiary)
                }
            }
            Spacer()
            Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
        }
        .padding(16)
    }

    private func card(_ r: Recommendation) -> some View {
        let open = store.undecided(r).count
        return HStack(alignment: .top, spacing: 14) {
            Image(systemName: r.symbol)
                .font(.system(size: 20))
                .foregroundStyle(r.tint)
                .frame(width: 34, height: 34)
                .background(r.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 4) {
                Text(r.title).font(.headline)
                Text(r.detail).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button("Review \(r.reviewIDs.count.formatted())") {
                        store.review(r)
                        dismiss()
                    }
                    if r.isMarked {
                        Button("Delete in Photos…") {
                            dismiss()
                            onDeleteMarked()
                        }
                    } else if open > 0 {
                        Button(r.id == "dupes" ? "Mark \(open.formatted()) Extra Copies Delete" : "Mark \(open.formatted()) Delete") {
                            store.markDelete(r)
                        }
                    } else {
                        Label("All marked", systemImage: "checkmark").foregroundStyle(.secondary)
                    }
                }
                .controlSize(.small)
                .padding(.top, 4)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                Text(formatBytes(r.saving)).font(.title3.weight(.semibold)).monospacedDigit()
                Text("\(itemCount(r.deleteIDs.count)) · \(percent(r.saving))")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 12))
    }

    private var footer: some View {
        Text("Favorites and items you marked Keep are never suggested. Marking doesn't delete anything; deleting happens in Photos, and items stay in Recently Deleted for 30 days before the space is freed (in iCloud too).")
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
    }

    private func itemCount(_ n: Int) -> String {
        n == 1 ? "1 item" : "\(n.formatted()) items"
    }

    private func percent(_ n: Int64) -> String {
        let total = store.summary.total
        guard total > 0 else { return "0%" }
        let p = Double(n) / Double(total) * 100
        return p < 1 && p > 0 ? "<1%" : "\(Int(p.rounded()))%"
    }
}


/// A bordered button that opens a checklist popover (Kind, Source).
struct ClassicMenuButton<Content: View>: View {
    let text: String
    let active: Bool
    let help: String
    @ViewBuilder let content: () -> Content
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: 4) {
                Text(text).lineLimit(1)
                Image(systemName: "chevron.down").imageScale(.small)
            }
        }
        .fixedSize()
        .tint(active ? .accentColor : nil)
        .buttonStyle(.bordered)
        .popover(isPresented: $open, arrowEdge: .bottom) { content() }
        .help(help)
    }
}
