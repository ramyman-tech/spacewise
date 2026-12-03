import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers

// MARK: - State

/// Messages attachments (read from chat.db). Separate from the Photos library on purpose:
/// iCloud counts them under "Messages", not "Photos".
@Observable @MainActor
final class MessagesStore {
    enum Phase: Equatable { case idle, loading, loaded, failed(String, blocked: Bool) }
    enum Tab: String, CaseIterable, Identifiable { case conversations = "Conversations", attachments = "Attachments", years = "Years"; var id: String { rawValue } }

    var phase = Phase.idle
    private(set) var attachments: [MsgAttachment] = []
    private(set) var chats: [Int64: MsgChat] = [:]
    private(set) var filesChecked = false
    private(set) var loadedAt: Date?
    private(set) var sourceURL: URL?
    /// Set false in tests so Contacts isn't asked.
    @ObservationIgnored var useContacts = true

    // What's shown.
    var tab = Tab.conversations
    /// iCloud links and link cards are left out unless this is on (or the Kind menu picks them).
    var showLinks = UserDefaults.standard.bool(forKey: "messagesShowLinks") {
        didSet { UserDefaults.standard.set(showLinks, forKey: "messagesShowLinks") }
    }
    var kinds = Set<String>()
    var chatFilter: Int64?
    var yearFilter: Int?
    var sort = [KeyPathComparator(\MsgAttachment.size, order: .reverse)]
    var chatSort = [KeyPathComparator(\MsgChat.size, order: .reverse)]
    var selectedChats = Set<Int64>()
    var selectedAttachments = Set<Int64>()

    /// What the page counts: links only when they're shown.
    var total: Int64 { attachments.reduce(0) { $0 + (showLinks || !$1.isLink ? $1.size : 0) } }
    var isLoaded: Bool { phase == .loaded }

    func load(_ url: URL? = nil) {
        guard phase != .loading else { return }
        let target = url ?? sourceURL ?? MessagesReader.defaultURL
        phase = .loading
        Task {
            let names = useContacts ? await MessagesReader.contactNames() : [:]
            let result = await Task.detached { Result { try MessagesReader.load(target, names: names) } }.value
            switch result {
            case .success(let d):
                cache = [:]
                attachments = d.attachments
                chats = d.chats
                UserDefaults.standard.set(true, forKey: "messagesRead")
                // Optional totals-only report (no names or text), for troubleshooting storage numbers:
                // defaults write tech.ramyman.photosbysize messagesReport -bool true
                if UserDefaults.standard.bool(forKey: "messagesReport") {
                    Task.detached(priority: .background) { writeMessagesReport(to: messagesReportPath, source: target) }
                }
                filesChecked = d.filesChecked
                sourceURL = target
                loadedAt = Date()
                chatFilter = chatFilter.flatMap { d.chats[$0] == nil ? nil : $0 }
                phase = .loaded
            case .failure(let e):
                let blocked: Bool = { if case MessagesError.blocked = e { true } else { false } }()
                phase = .failed(e.localizedDescription, blocked: blocked)
            }
        }
    }

    func title(_ chatID: Int64) -> String { chats[chatID]?.title ?? "Unknown" }

    // Filtered lists, cached until something they depend on changes.
    private struct Key: Hashable { var query: String; var kinds: Set<String>; var chat: Int64?; var year: Int?; var links: Bool }
    @ObservationIgnored private var cache: [Key: [MsgAttachment]] = [:]

    /// Attachments matching kind, conversation, year and search, before sorting.
    func filtered(query: String) -> [MsgAttachment] { filtered(query: query, chat: chatFilter, year: yearFilter) }

    private func filtered(query: String, chat: Int64?, year: Int?) -> [MsgAttachment] {
        let q = query.trimmingCharacters(in: .whitespaces)
        let key = Key(query: q, kinds: kinds, chat: chat, year: year, links: showLinks)
        if let hit = cache[key] { return hit }
        let matchingChats: Set<Int64>? = q.isEmpty ? nil : Set(chats.values.filter { $0.title.localizedCaseInsensitiveContains(q) }.map(\.id))
        let out = attachments.filter { a in
            if !kinds.isEmpty && !kinds.contains(a.kind) { return false }
            if a.isLink && !showLinks && !kinds.contains(a.kind) { return false }
            if let chat, a.chatID != chat { return false }
            if let year, !a.hasDate || a.year != year { return false }
            if let m = matchingChats, !m.contains(a.chatID) && !a.name.localizedCaseInsensitiveContains(q) { return false }
            return true
        }
        if cache.count > 12 { cache = [:] }
        cache[key] = out
        return out
    }

    /// Conversations with what matches the filters (all years and conversations).
    func chatRows(query: String) -> [MsgChat] {
        let list = filtered(query: query, chat: nil, year: nil)
        var out: [Int64: MsgChat] = [:]
        for a in list {
            if out[a.chatID] == nil { out[a.chatID] = chats[a.chatID]?.emptied() ?? MsgChat(id: a.chatID, title: "Unknown", handles: [], isGroup: false) }
            out[a.chatID]!.add(a)
        }
        return out.values.sorted(using: chatSort)
    }

    /// Size and count per year for what matches (any year).
    func yearRows(query: String) -> [(year: Int, count: Int, size: Int64, video: Int64)] {
        let list = filtered(query: query, chat: chatFilter, year: nil)
        var by: [Int: (Int, Int64, Int64)] = [:]
        for a in list where a.hasDate {
            let v = by[a.year] ?? (0, 0, 0)
            by[a.year] = (v.0 + 1, v.1 + a.size, v.2 + (a.kind == "Video" ? a.size : 0))
        }
        return by.map { (year: $0.key, count: $0.value.0, size: $0.value.1, video: $0.value.2) }.sorted { $0.year > $1.year }
    }

    func kindTotals(_ list: [MsgAttachment]) -> [(String, Int64)] {
        var by: [String: Int64] = [:]
        for a in list { by[a.kind, default: 0] += a.size }
        return MessagesReader.kindOrder.compactMap { k in by[k].map { (k, $0) } }.filter { $0.1 > 0 }
    }

    func showAttachments(of chat: Int64?) {
        chatFilter = chat
        selectedAttachments = []
        tab = .attachments
    }

    func showYear(_ y: Int?) {
        yearFilter = y
        selectedAttachments = []
        tab = .attachments
    }

    func resetFilters() {
        kinds = []; chatFilter = nil; yearFilter = nil
    }

    static func color(_ kind: String) -> Color {
        switch kind {
        case "Video": return .indigo
        case "Photo": return .cyan
        case "GIF": return .pink
        case "Sticker": return .yellow
        case "Audio": return .orange
        case "Link preview": return .teal
        case "iCloud Link": return .mint
        default: return .gray
        }
    }

    static func symbol(_ kind: String) -> String {
        switch kind {
        case "Video": return "video"
        case "Photo": return "photo"
        case "GIF": return "sparkles.rectangle.stack"
        case "Sticker": return "face.smiling"
        case "Audio": return "waveform"
        case "Link preview": return "link"
        case "iCloud Link": return "link.icloud"
        default: return "doc"
        }
    }

    /// Opens Messages, at the conversation when it's with one person.
    func openInMessages(_ chatID: Int64?, byPeople: Bool = false) {
        if let id = chatID, let c = chats[id], let url = Self.conversationURL(c, byPeople: byPeople), NSWorkspace.shared.open(url) {
            return
        }
        if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.MobileSMS") {
            NSWorkspace.shared.openApplication(at: app, configuration: .init())
        }
    }

    /// The link Messages itself understands: a group by its group id, otherwise the people's
    /// addresses (which also finds a group that has no id).
    static func conversationURL(_ c: MsgChat, byPeople: Bool = false) -> URL? {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "+&=,")
        func enc(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s }
        if c.isGroup, !c.groupID.isEmpty, !byPeople { return URL(string: "sms://open?groupid=" + enc(c.groupID)) }
        let handles = c.handles.filter { !$0.isEmpty }
        guard !handles.isEmpty else { return nil }
        return URL(string: "messages://open?addresses=" + handles.map(enc).joined(separator: ","))
    }

    func reveal(_ ids: Set<Int64>) {
        let urls = attachments.filter { ids.contains($0.id) && $0.onMac == true }.compactMap { $0.path.map(URL.init(fileURLWithPath:)) }
        if !urls.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(urls) }
    }

    func open(_ a: MsgAttachment) {
        guard a.onMac == true, let p = a.path else { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: p))
    }
}

/// Lets someone pick a copy of chat.db when macOS blocks the real one.
@MainActor func chooseMessagesDB(_ store: MessagesStore) {
    let panel = NSOpenPanel()
    panel.message = "Choose chat.db, or a copy of it"
    panel.prompt = "Read"
    panel.allowedContentTypes = [UTType(filenameExtension: "db") ?? .data, .data]
    panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Messages")
    if panel.runModal() == .OK, let url = panel.url { store.load(url) }
}

// MARK: - Page

struct MessagesView: View {
    @Environment(Store.self) private var store

    var body: some View {
        let m = store.messages
        Group {
            switch m.phase {
            case .loaded: MessagesLoaded(m: m, query: store.sidebar == .messages ? store.search : "")
            default: MessagesIntro(m: m)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { if m.phase == .idle && MessagesIntro.autoLoad { m.load() } }
    }
}

struct MessagesIntro: View {
    let m: MessagesStore
    /// Reads right away once it has worked before.
    static var autoLoad: Bool { UserDefaults.standard.bool(forKey: "messagesRead") }

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                Image(systemName: "message.fill")
                    .font(.system(size: 44))
                    .foregroundStyle(.green.gradient)
                    .padding(.top, 40)
                Text("Messages in iCloud").font(.system(size: 26, weight: .bold))
                Text("Photos, videos and files sent and received in Messages. iCloud keeps them apart from your Photos library, so they're listed here instead of in the rest of the app. This page only reads; deleting happens in Messages.")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 560)
                if m.phase == .loading {
                    ProgressView("Reading Messages…").padding(.top, 6)
                } else {
                    Button { m.load() } label: { Text("Read Messages").frame(minWidth: 140) }
                        .controlSize(.large)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                }
                if case .failed(let msg, let blocked) = m.phase {
                    VStack(alignment: .leading, spacing: 10) {
                        Label(msg, systemImage: "lock.fill").font(.headline)
                        if blocked {
                            Text("Turn on **Spacewise** in System Settings → Privacy & Security → Full Disk Access, then quit and reopen the app. It's needed to read the Messages database and to check which attachments are on this Mac.")
                            HStack {
                                Button("Open Full Disk Access Settings") {
                                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
                                }
                                Button("Read a Copy…") { chooseMessagesDB(m) }
                            }
                            Text("Or, in Finder, press ⇧⌘G, go to ~/Library/Messages, copy chat.db (with chat.db-wal and chat.db-shm) to your Desktop, then choose Read a Copy.")
                                .font(.callout).foregroundStyle(.secondary)
                        } else {
                            Button("Read a Copy…") { chooseMessagesDB(m) }
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: 560, alignment: .leading)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
                }
            }
            .frame(maxWidth: .infinity)
            .padding(24)
        }
    }
}

struct MessagesLoaded: View {
    @Bindable var m: MessagesStore
    let query: String

    var body: some View {
        let list = m.filtered(query: query)
        let size = list.reduce(0) { $0 + $1.size }
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("Messages in iCloud").font(.system(size: 22, weight: .bold))
                    Text("\(list.count.formatted()) attachments · \(formatBytes(size))")
                        .font(.title3).foregroundStyle(.secondary).monospacedDigit()
                    Spacer()
                    Button { m.load() } label: { Label("Reload", systemImage: "arrow.clockwise") }
                        .help(m.loadedAt.map { "Read \($0.formatted(date: .omitted, time: .shortened))" } ?? "Read again")
                    Button { m.openInMessages(nil) } label: { Label("Open Messages", systemImage: "message") }
                }
                KindBar(parts: m.kindTotals(list))
                HStack(spacing: 8) {
                    Picker("", selection: $m.tab) {
                        ForEach(MessagesStore.Tab.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    PopoverChip(symbol: "square.stack", text: kindText, active: !m.kinds.isEmpty, help: "Photos, videos, voice messages, stickers…") {
                        MsgKindPicker(m: m).frame(width: 300)
                    }
                    let links = m.attachments.filter(\.isLink)
                    if !links.isEmpty {
                        Button { m.showLinks.toggle() } label: {
                            ChipLabel(symbol: "link.icloud",
                                      text: "\(m.showLinks ? "Showing" : "Show") \(links.count.formatted()) links · \(formatBytes(links.reduce(0) { $0 + $1.size }))",
                                      menu: false)
                        }
                        .buttonStyle(ChipStyle(active: m.showLinks))
                        .help("Photos and videos shared as iCloud links, and link cards. Messages records their size, but they're kept by iCloud's link sharing, not stored as Messages attachments, so they're left out of the totals.")
                    }
                    if let c = m.chatFilter {
                        Button { m.chatFilter = nil } label: {
                            HStack(spacing: 5) {
                                Text(m.title(c)).lineLimit(1)
                                Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                            }
                        }
                        .buttonStyle(ChipStyle(active: true))
                        .help("Show every conversation")
                    }
                    if let y = m.yearFilter {
                        Button { m.yearFilter = nil } label: {
                            HStack(spacing: 5) {
                                Text(String(y))
                                Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                            }
                        }
                        .buttonStyle(ChipStyle(active: true))
                        .help("Show every year")
                    }
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 10)

            switch m.tab {
            case .conversations: MsgChatTable(m: m, rows: m.chatRows(query: query))
            case .attachments: MsgAttachmentTable(m: m, rows: list.sorted(using: m.sort))
            case .years: MsgYearList(m: m, rows: m.yearRows(query: query))
            }

            Divider()
            HStack(spacing: 8) {
                Image(systemName: "info.circle").foregroundStyle(.secondary)
                Text("To free iCloud space, delete in Messages: open a conversation → click its name → Photos → select and delete. On iPhone: Settings → General → iPhone Storage → Messages → Review Large Attachments.")
                    .lineLimit(2)
                Spacer(minLength: 0)
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
        }
    }

    private var kindText: String {
        let list = MessagesReader.kindOrder.filter { m.kinds.contains($0) }
        if list.isEmpty { return "Kind" }
        if list.count <= 2 { return list.map(MsgKindPicker.plural).joined(separator: ", ") }
        return "\(list.count) Kinds"
    }
}

/// A slim bar of sizes by kind.
struct KindBar: View {
    let parts: [(String, Int64)]

    var body: some View {
        let total = max(parts.reduce(0) { $0 + $1.1 }, 1)
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { geo in
                HStack(spacing: 2) {
                    ForEach(parts, id: \.0) { kind, size in
                        Rectangle()
                            .fill(MessagesStore.color(kind).gradient)
                            .frame(width: max(2, (geo.size.width - CGFloat(max(parts.count - 1, 0)) * 2) * CGFloat(Double(size) / Double(total))))
                    }
                    if parts.isEmpty { Rectangle().fill(.quaternary) }
                }
            }
            .frame(height: 8)
            .clipShape(Capsule())
            HStack(spacing: 14) {
                ForEach(parts, id: \.0) { kind, size in
                    HStack(spacing: 5) {
                        Circle().fill(MessagesStore.color(kind)).frame(width: 7, height: 7)
                        Text(MsgKindPicker.plural(kind)).foregroundStyle(.secondary)
                        Text(formatBytes(size)).monospacedDigit()
                    }
                }
            }
            .font(.caption)
        }
    }
}

struct MsgKindPicker: View {
    let m: MessagesStore

    static func plural(_ k: String) -> String {
        switch k {
        case "Video": return "Videos"
        case "Photo": return "Photos"
        case "GIF": return "GIFs"
        case "Sticker": return "Stickers"
        case "Audio": return "Voice & Audio"
        case "File": return "Files"
        case "Link preview": return "Link Previews"
        case "iCloud Link": return "iCloud Links"
        default: return k
        }
    }

    var body: some View {
        var by: [String: (Int, Int64)] = [:]
        for a in m.attachments { let v = by[a.kind] ?? (0, 0); by[a.kind] = (v.0 + 1, v.1 + a.size) }
        return VStack(spacing: 0) {
            HStack {
                Text("Kind").font(.headline)
                Spacer()
                Button("Clear") { m.kinds = [] }.disabled(m.kinds.isEmpty)
            }
            .padding(10)
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                ForEach(MessagesReader.kindOrder.filter { by[$0] != nil }, id: \.self) { k in
                    let on = m.kinds.contains(k)
                    Button {
                        if on { m.kinds.remove(k) } else { m.kinds.insert(k) }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: on ? "checkmark.square.fill" : "square")
                                .foregroundStyle(on ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                                .font(.system(size: 14))
                            Image(systemName: MessagesStore.symbol(k)).foregroundStyle(.secondary).frame(width: 18)
                            Text(Self.plural(k))
                            Spacer(minLength: 8)
                            Text(by[k]!.0.formatted()).foregroundStyle(.secondary).monospacedDigit()
                            Text(formatBytes(by[k]!.1)).foregroundStyle(.tertiary).monospacedDigit()
                                .frame(width: 72, alignment: .trailing)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                }
            }
            .padding(.vertical, 6)
        }
    }
}

// MARK: - Tables

struct MsgChatTable: View {
    @Bindable var m: MessagesStore
    let rows: [MsgChat]

    var body: some View {
        let largest = max(rows.map(\.size).max() ?? 1, 1)
        Table(rows, selection: $m.selectedChats, sortOrder: $m.chatSort) {
            TableColumn("Conversation", value: \.title) { c in
                HStack(spacing: 8) {
                    Image(systemName: c.isGroup ? "person.3.fill" : "person.crop.circle.fill")
                        .foregroundStyle(.secondary)
                    Text(c.title).lineLimit(1).help(c.title)
                }
            }
            .width(min: 200, ideal: 360)
            TableColumn("Size", value: \.size) { c in
                HStack(spacing: 8) {
                    Text(formatBytes(c.size)).monospacedDigit().frame(minWidth: 70, alignment: .trailing)
                    SizeSplit(c: c, largest: largest)
                }
            }
            .width(min: 150, ideal: 220)
            TableColumn("Attachments", value: \.count) { c in
                Text(c.count.formatted()).monospacedDigit().frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 80, ideal: 90)
            TableColumn("Videos", value: \.videoSize) { c in
                Text(c.videoSize > 0 ? formatBytes(c.videoSize) : "–").monospacedDigit().foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 70, ideal: 90)
            TableColumn("Photos", value: \.photoSize) { c in
                Text(c.photoSize > 0 ? formatBytes(c.photoSize) : "–").monospacedDigit().foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 70, ideal: 90)
            TableColumn("Latest", value: \.lastDate) { c in
                Text(c.lastDate == .distantPast ? "–" : c.lastDate.formatted(date: .abbreviated, time: .omitted))
                    .foregroundStyle(.secondary)
            }
            .width(min: 90, ideal: 110)
        }
        .tableStyle(.inset(alternatesRowBackgrounds: true))
        .contextMenu(forSelectionType: Int64.self) { ids in
            if let id = ids.first {
                Button("Show Attachments") { m.showAttachments(of: id) }
                Button("Open in Messages") { m.openInMessages(id) }
                if m.chats[id]?.isGroup == true {
                    Button("Open in Messages by Participants") { m.openInMessages(id, byPeople: true) }
                        .help("If the group doesn't open, this finds it by the people in it")
                }
            }
        } primaryAction: { ids in
            if let id = ids.first { m.showAttachments(of: id) }
        }
    }
}

/// Videos / photos / other, as one bar scaled to the largest conversation.
struct SizeSplit: View {
    let c: MsgChat
    let largest: Int64

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width * CGFloat(Double(c.size) / Double(largest))
            HStack(spacing: 0) {
                Rectangle().fill(Color.indigo).frame(width: w * frac(c.videoSize))
                Rectangle().fill(Color.cyan).frame(width: w * frac(c.photoSize))
                Rectangle().fill(Color.gray.opacity(0.6)).frame(width: w * frac(c.otherSize))
                Spacer(minLength: 0)
            }
            .frame(height: 5)
            .clipShape(Capsule())
            .frame(maxHeight: .infinity)
        }
    }

    private func frac(_ v: Int64) -> CGFloat { c.size > 0 ? CGFloat(Double(v) / Double(c.size)) : 0 }
}

struct MsgAttachmentTable: View {
    @Bindable var m: MessagesStore
    let rows: [MsgAttachment]

    var body: some View {
        Table(rows, selection: $m.selectedAttachments, sortOrder: $m.sort) {
            TableColumn("Name", value: \.name) { a in
                HStack(spacing: 8) {
                    Image(systemName: MessagesStore.symbol(a.kind)).foregroundStyle(MessagesStore.color(a.kind))
                        .frame(width: 16)
                    Text(a.name).lineLimit(1).truncationMode(.middle)
                }
            }
            .width(min: 180, ideal: 280)
            TableColumn("Size", value: \.size) { a in
                Text(a.size > 0 ? formatBytes(a.size) : "–").monospacedDigit().frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 70, ideal: 90)
            TableColumn("Kind", value: \.kind) { a in Text(a.kind).foregroundStyle(.secondary) }
                .width(min: 60, ideal: 80)
            TableColumn("Conversation", value: \.chat) { a in Text(a.chat).lineLimit(1) }
                .width(min: 140, ideal: 240)
            TableColumn("Date", value: \.date) { a in
                Text(a.hasDate ? a.date.formatted(date: .abbreviated, time: .shortened) : "–").foregroundStyle(.secondary)
            }
            .width(min: 130, ideal: 160)
            TableColumn("From", value: \.sender) { a in Text(a.sender).lineLimit(1).foregroundStyle(.secondary) }
                .width(min: 60, ideal: 120)
            TableColumn("On This Mac") { a in
                switch a.onMac {
                case .some(true): Image(systemName: "checkmark").foregroundStyle(.secondary)
                case .some(false): Image(systemName: "icloud").foregroundStyle(.secondary).help("Only in iCloud")
                case .none: Text("–").foregroundStyle(.tertiary)
                }
            }
            .width(min: 70, ideal: 84)
        }
        .tableStyle(.inset(alternatesRowBackgrounds: true))
        .contextMenu(forSelectionType: Int64.self) { ids in
            let onMac = m.attachments.contains { ids.contains($0.id) && $0.onMac == true }
            Button("Show in Finder") { m.reveal(ids) }.disabled(!onMac)
            if let id = ids.first, let a = m.attachments.first(where: { $0.id == id }) {
                Button("Open") { m.open(a) }.disabled(a.onMac != true)
                Divider()
                Button("Show Conversation's Attachments") { m.showAttachments(of: a.chatID) }
                Button("Open Conversation in Messages") { m.openInMessages(a.chatID) }
                if m.chats[a.chatID]?.isGroup == true {
                    Button("Open Conversation by Participants") { m.openInMessages(a.chatID, byPeople: true) }
                }
            }
        } primaryAction: { ids in
            if let id = ids.first, let a = m.attachments.first(where: { $0.id == id }) { m.open(a) }
        }
    }
}

struct MsgYearList: View {
    let m: MessagesStore
    let rows: [(year: Int, count: Int, size: Int64, video: Int64)]

    var body: some View {
        let largest = max(rows.map(\.size).max() ?? 1, 1)
        List {
            ForEach(rows, id: \.year) { r in
                Button { m.showYear(r.year) } label: {
                    HStack(spacing: 14) {
                        Text(String(r.year)).font(.headline).monospacedDigit().frame(width: 52, alignment: .leading)
                        GeometryReader { geo in
                            let w = geo.size.width * CGFloat(Double(r.size) / Double(largest))
                            HStack(spacing: 0) {
                                Rectangle().fill(Color.indigo.gradient).frame(width: w * CGFloat(Double(r.video) / Double(max(r.size, 1))))
                                Rectangle().fill(Color.cyan.gradient).frame(width: w * CGFloat(Double(r.size - r.video) / Double(max(r.size, 1))))
                                Spacer(minLength: 0)
                            }
                            .frame(height: 10)
                            .clipShape(Capsule())
                            .frame(maxHeight: .infinity)
                        }
                        Text(formatBytes(r.size)).monospacedDigit().frame(width: 84, alignment: .trailing)
                        Text("\(r.count.formatted()) items").foregroundStyle(.secondary).monospacedDigit()
                            .frame(width: 100, alignment: .trailing)
                        Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                    }
                    .frame(height: 26)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .listStyle(.inset(alternatesRowBackgrounds: true))
    }
}
