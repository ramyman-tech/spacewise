import SwiftUI

// MARK: - Header

/// Title, size of what's shown, a storage bar, and the filter chips.
struct LibraryHeader: View {
    @Environment(Store.self) private var store

    var body: some View {
        let mix = store.shownMix
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(store.sidebar.title)
                    .font(.system(size: 22, weight: .bold))
                Text("\(mix.count.formatted()) \(mix.count == 1 ? "item" : "items") · \(formatBytes(mix.total))")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .contentTransition(.numericText())
                if store.filtering { ProgressView().controlSize(.small).padding(.leading, 2) }
                Spacer()
            }
            StorageBar(mix: mix)
            FilterChips()
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .padding(.bottom, 10)
        .animation(.snappy(duration: 0.25), value: mix)
    }
}

/// A slim bar of photos / videos / screenshots, like Storage in System Settings.
struct StorageBar: View {
    let mix: Mix

    private var parts: [(String, Int64, Color)] {
        [("Videos", mix.videos, .indigo), ("Photos", mix.photos, .cyan), ("Screenshots", mix.screenshots, .orange)]
            .filter { $0.1 > 0 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { geo in
                HStack(spacing: 2) {
                    ForEach(parts, id: \.0) { name, size, color in
                        Rectangle()
                            .fill(color.gradient)
                            .frame(width: max(2, (geo.size.width - CGFloat(parts.count - 1) * 2)
                                              * CGFloat(Double(size) / Double(max(mix.total, 1)))))
                    }
                    if parts.isEmpty { Rectangle().fill(.quaternary) }
                }
            }
            .frame(height: 8)
            .clipShape(Capsule())
            HStack(spacing: 14) {
                ForEach(parts, id: \.0) { name, size, color in
                    HStack(spacing: 5) {
                        Circle().fill(color).frame(width: 7, height: 7)
                        Text(name).foregroundStyle(.secondary)
                        Text(formatBytes(size)).monospacedDigit()
                    }
                }
            }
            .font(.caption)
        }
    }
}

// MARK: - Chips

struct ChipStyle: ButtonStyle {
    var active = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout)
            .lineLimit(1)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .foregroundStyle(active ? Color.accentColor : Color.primary)
            .background(Capsule().fill(active ? Color.accentColor.opacity(configuration.isPressed ? 0.24 : 0.14)
                                              : Color.primary.opacity(configuration.isPressed ? 0.12 : 0.055)))
            .overlay(Capsule().strokeBorder(active ? Color.accentColor.opacity(0.3) : Color.primary.opacity(0.07)))
            .contentShape(Capsule())
    }
}

/// The label inside a chip: icon, text, and a small chevron when it opens something.
struct ChipLabel: View {
    let symbol: String
    let text: String
    var menu = true

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).imageScale(.small)
            Text(text)
            if menu {
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .opacity(0.6)
            }
        }
    }
}

/// A chip that opens a popover.
struct PopoverChip<Content: View>: View {
    let symbol: String
    let text: String
    let active: Bool
    var help = ""
    @ViewBuilder let content: () -> Content
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: { ChipLabel(symbol: symbol, text: text) }
            .buttonStyle(ChipStyle(active: active))
            .popover(isPresented: $open, arrowEdge: .bottom, content: content)
            .help(help)
    }
}

struct FilterChips: View {
    @Environment(Store.self) private var store

    var body: some View {
        @Bindable var store = store
        HStack(spacing: 8) {
            if let r = store.reviewFilter {
                Button { store.reviewFilter = nil } label: {
                    HStack(spacing: 5) {
                        Text("Reviewing: \(r.title)")
                        Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                    }
                }
                .buttonStyle(ChipStyle(active: true))
                .help("Show everything again")
            }
            PopoverChip(symbol: "square.stack", text: store.kindsSummary,
                        active: store.kinds != store.sidebarKinds, help: "Photos, Live Photos, videos, slo-mo and more") {
                KindPicker(store: store).frame(width: 320)
            }
            PopoverChip(symbol: "app.badge", text: store.sourcesSummary,
                        active: store.sources != store.sidebarSources, help: "The app that saved each item: Camera, WhatsApp, AirDrop…") {
                SourcePicker(store: store).frame(width: 360, height: 480)
            }
            PopoverChip(symbol: "mappin.and.ellipse", text: store.places.isEmpty ? "Location" : store.placeSummary,
                        active: !store.places.isEmpty, help: "Countries, states and towns") {
                PlacePicker(store: store).frame(width: 400, height: 500)
            }
            PopoverChip(symbol: "person.2", text: store.peopleFilter.isEmpty ? "People" : store.peopleSummary,
                        active: !store.peopleFilter.isEmpty,
                        help: store.summary.people.isEmpty ? "No named people in this library" : "People you named in Photos") {
                PeoplePicker(store: store).frame(width: 360, height: 480)
            }
            PopoverChip(symbol: "calendar", text: dateText, active: store.dateOn, help: "Limit to a date range") {
                DatePopover(store: store)
            }
            if store.summary.availabilityKnown {
                PopoverChip(symbol: store.whereFilter == .cloud ? "icloud" : "internaldrive",
                            text: store.whereFilter == .any ? "Stored" : store.whereFilter.rawValue,
                            active: store.whereFilter != .any, help: "On this Mac or only in iCloud") {
                    StoredPopover(store: store)
                }
            }
            Button { store.hideFavorites.toggle() } label: {
                ChipLabel(symbol: store.hideFavorites ? "heart.slash" : "heart", text: "Hide Favorites", menu: false)
            }
            .buttonStyle(ChipStyle(active: store.hideFavorites))
            Spacer(minLength: 0)
            if store.refinementsActive {
                Button("Clear Filters") { withAnimation(.snappy) { store.clearRefinements() } }
                    .buttonStyle(.borderless)
                    .font(.callout)
            }
        }
    }

    private var dateText: String {
        guard store.dateOn else { return "Any Date" }
        let f = Date.FormatStyle().month(.abbreviated).year()
        let a = min(store.dateFrom, store.dateTo).formatted(f), b = max(store.dateFrom, store.dateTo).formatted(f)
        return a == b ? a : "\(a) – \(b)"
    }
}

// MARK: - Popovers

struct DatePopover: View {
    let store: Store

    var body: some View {
        @Bindable var store = store
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Only items taken between", isOn: $store.dateOn)
                .toggleStyle(.switch)
                .controlSize(.small)
            HStack {
                DatePicker("From", selection: $store.dateFrom, displayedComponents: .date).labelsHidden()
                Text("and").foregroundStyle(.secondary)
                DatePicker("To", selection: $store.dateTo, displayedComponents: .date).labelsHidden()
            }
            .disabled(!store.dateOn)
            Divider()
            Text("Quick Picks").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Store.DatePreset.allCases, id: \.self) { p in
                    PopoverRow(title: p.rawValue, checked: false) { store.applyDatePreset(p) }
                }
                if store.dateOn {
                    PopoverRow(title: "Any Date", checked: false) { store.dateOn = false }
                }
            }
        }
        .padding(14)
        .frame(width: 300)
    }
}

struct StoredPopover: View {
    let store: Store

    var body: some View {
        let s = store.summary
        VStack(alignment: .leading, spacing: 2) {
            PopoverRow(title: "Anywhere", detail: "\(store.items.count.formatted()) · \(formatBytes(s.total))",
                       checked: store.whereFilter == .any) { store.whereFilter = .any }
            PopoverRow(title: "On this Mac",
                       detail: "\((store.items.count - s.cloudCount).formatted()) · \(formatBytes(s.total - s.cloudSize))",
                       checked: store.whereFilter == .mac) { store.whereFilter = .mac }
            PopoverRow(title: "iCloud only", detail: "\(s.cloudCount.formatted()) · \(formatBytes(s.cloudSize))",
                       checked: store.whereFilter == .cloud) { store.whereFilter = .cloud }
        }
        .padding(8)
        .frame(width: 280)
    }
}

/// A full-width row in a popover, highlighted on hover.
struct PopoverRow: View {
    let title: String
    var detail = ""
    let checked: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .semibold))
                    .opacity(checked ? 1 : 0)
                    .frame(width: 12)
                Text(title)
                Spacer(minLength: 12)
                Text(detail).foregroundStyle(.secondary).monospacedDigit()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 6).fill(hover ? Color.primary.opacity(0.07) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

// MARK: - Kind picker

struct KindPicker: View {
    let store: Store

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                quick("All Photos", Store.photoKinds)
                quick("All Videos", Store.videoKinds)
                Spacer()
                Button("Clear") { store.kinds = [] }
                    .disabled(store.kinds.isEmpty)
            }
            .padding(10)
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                ForEach(store.kindList, id: \.self) { k in row(k) }
            }
            .padding(.vertical, 6)
            Divider()
            Text(store.kinds.isEmpty ? "Nothing checked: every kind is shown."
                 : "\(store.visible.count.formatted()) items shown · \(formatBytes(store.visible.reduce(0) { $0 + $1.size }))")
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
        }
    }

    /// Checks exactly that group (or clears it when it's already the selection).
    private func quick(_ title: String, _ group: Set<String>) -> some View {
        let present = group.intersection(store.summary.kinds)
        let on = !present.isEmpty && store.kinds == present
        return Button(title) { store.kinds = on ? [] : present }
            .buttonStyle(ChipStyle(active: on))
            .disabled(present.isEmpty)
    }

    private func row(_ k: String) -> some View {
        let on = store.kinds.contains(k)
        return Button { store.toggleKind(k) } label: {
            HStack(spacing: 8) {
                Image(systemName: on ? "checkmark.square.fill" : "square")
                    .foregroundStyle(on ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    .font(.system(size: 14))
                Image(systemName: SidebarItem.kindSymbol(k))
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
                Text(SidebarItem.kindTitle(k)).lineLimit(1)
                Spacer(minLength: 8)
                Text((store.summary.kindCounts[k] ?? 0).formatted()).foregroundStyle(.secondary).monospacedDigit()
                Text(formatBytes(store.summary.kindSizes[k] ?? 0)).foregroundStyle(.tertiary).monospacedDigit()
                    .frame(width: 72, alignment: .trailing)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
    }
}

// MARK: - Source picker

struct SourcePicker: View {
    let store: Store
    @State private var search = ""

    var body: some View {
        let q = search.trimmingCharacters(in: .whitespaces)
        let list = store.sourceList.filter { q.isEmpty || $0.localizedCaseInsensitiveContains(q) }
        let chats = store.summary.chatSources
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                TextField("Search apps", text: $search)
                    .textFieldStyle(.roundedBorder)
                Button("Clear") { store.sources = [] }
                    .disabled(store.sources.isEmpty)
            }
            .padding(10)
            HStack(spacing: 6) {
                let on = !chats.isEmpty && store.sources == chats
                Button("Chat Apps") { store.sources = on ? [] : chats }
                    .buttonStyle(ChipStyle(active: on))
                    .disabled(chats.isEmpty)
                    .help("WhatsApp, Messages, Telegram and other chat apps")
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 8)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(list, id: \.self) { row($0) }
                    if list.isEmpty {
                        Text("No app matches “\(search)”").foregroundStyle(.secondary).padding(10)
                    }
                }
                .padding(.vertical, 6)
            }
            Divider()
            Text(store.sources.isEmpty ? "Nothing checked: items from every app are shown."
                 : "\(store.visible.count.formatted()) items shown · \(formatBytes(store.visible.reduce(0) { $0 + $1.size }))")
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
        }
    }

    private func row(_ src: String) -> some View {
        let on = store.sources.contains(src)
        return Button { store.toggleSource(src) } label: {
            HStack(spacing: 8) {
                Image(systemName: on ? "checkmark.square.fill" : "square")
                    .foregroundStyle(on ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    .font(.system(size: 14))
                Image(systemName: SidebarItem.sourceSymbol(src))
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
                Text(src).lineLimit(1)
                Spacer(minLength: 8)
                Text((store.summary.sourceCounts[src] ?? 0).formatted()).foregroundStyle(.secondary).monospacedDigit()
                Text(formatBytes(store.summary.sourceSizes[src] ?? 0)).foregroundStyle(.tertiary).monospacedDigit()
                    .frame(width: 72, alignment: .trailing)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 10)
        .padding(.vertical, 3)
    }
}
