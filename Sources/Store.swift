import AppKit
import CoreLocation
import Observation
import Photos
import SwiftUI

enum Choice: String, CaseIterable, Codable {
    case download, keep, delete

    var title: String {
        switch self { case .download: "Download"; case .keep: "Keep"; case .delete: "Delete" }
    }
    var symbol: String {
        switch self { case .download: "arrow.down.circle"; case .keep: "checkmark.circle"; case .delete: "trash.circle" }
    }
    var color: Color {
        switch self { case .download: .blue; case .keep: .green; case .delete: .red }
    }
}

enum WhereFilter: String, CaseIterable, Identifiable {
    case any = "Anywhere", mac = "On this Mac", cloud = "iCloud only"
    var id: String { rawValue }
}

enum ChoiceFilter: String, CaseIterable, Identifiable {
    case any = "Any choice", none = "Not decided", download = "Download", keep = "Keep", delete = "Delete"
    var id: String { rawValue }
}

struct Summary {
    var total: Int64 = 0
    var videoSize: Int64 = 0, videoCount = 0
    var cloudSize: Int64 = 0, cloudCount = 0
    var top100: Int64 = 0
    var largest: Int64 = 1
    var availabilityKnown = false
    var kinds: [String] = []
    var kindCounts: [String: Int] = [:]
    var kindSizes: [String: Int64] = [:]
    // Places: the country → state → town tree.
    var placeRoots: [String] = []
    var placeIndex: [String: PlaceNode] = [:]
    var noPlaceCount = 0
    var noPlaceSize: Int64 = 0
    // People: items and size per name, biggest first.
    var people: [PersonStat] = []
    var noPersonCount = 0
    var noPersonSize: Int64 = 0
    // Sources (the app that saved each item): count and size.
    var sourceCounts: [String: Int] = [:]
    var sourceSizes: [String: Int64] = [:]
    var chatSources = Set<String>()   // sources that are chat apps
    var unnamedWithCoordinates = 0
    var pendingLookups = 0
    var firstDate = Date()
    var lastDate = Date()
}

func formatBytes(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }

func formatDuration(_ s: Double) -> String {
    let t = Int(s.rounded())
    return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60)
                     : String(format: "%d:%02d", t / 60, t % 60)
}

@Observable @MainActor
final class Store {
    static let allKinds = "All kinds"
    static let albumPrefix = "Size review – "

    var items: [MediaItem] = [] { didSet { summarize(); refresh(); insightsChanged() } }
    private(set) var visible: [MediaItem] = []
    private(set) var filtering = false      // a filter pass is running
    private(set) var shownMix = Mix()       // what the shown items are made of
    private(set) var listVersion = 0        // changes when the table should be rebuilt
    @ObservationIgnored private var refreshScheduled = false
    @ObservationIgnored private var refreshGeneration = 0
    @ObservationIgnored private var shownSpec: FilterSpec?
    private(set) var summary = Summary()
    private var byID: [String: MediaItem] = [:]

    var sourceName = ""
    var loading = false
    var busy = false
    var status: String?
    var alert: (title: String, message: String?)?
    var selection = Set<String>()
    var showPreview = UserDefaults.standard.bool(forKey: "showPreview") {
        didSet { UserDefaults.standard.set(showPreview, forKey: "showPreview") }
    }

    /// The item the preview shows: the selected one, or the first selected in list order.
    var previewItem: MediaItem? {
        if selection.count == 1, let id = selection.first { return byID[id] }
        if selection.isEmpty { return nil }
        return visible.first { selection.contains($0.id) }
    }

    var thumbSize = ThumbSize(rawValue: UserDefaults.standard.string(forKey: "thumbSize") ?? "") ?? .off {
        didSet {
            UserDefaults.standard.set(thumbSize.rawValue, forKey: "thumbSize")
            if thumbSize != .off { lastThumbSize = thumbSize }
        }
    }
    @ObservationIgnored private var lastThumbSize = ThumbSize(rawValue: UserDefaults.standard.string(forKey: "lastThumbSize") ?? "") ?? .small {
        didSet { UserDefaults.standard.set(lastThumbSize.rawValue, forKey: "lastThumbSize") }
    }

    /// System, Light or Dark for every window of the app.
    var appearance = AppAppearance(rawValue: UserDefaults.standard.string(forKey: "appearance") ?? "") ?? .system {
        didSet {
            UserDefaults.standard.set(appearance.rawValue, forKey: "appearance")
            applyAppearance()
        }
    }

    func applyAppearance() {
        switch appearance {
        case .system: NSApp?.appearance = nil
        case .light: NSApp?.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp?.appearance = NSAppearance(named: .darkAqua)
        }
    }

    /// Thumbnails on (at the size used last) or off.
    func toggleThumbnails() { thumbSize = thumbSize == .off ? lastThumbSize : .off }

    func togglePreview() {
        showPreview.toggle()
        if showPreview && selection.isEmpty, let first = visible.first { selection = [first.id] }
    }

    /// The classic layout (stats tiles and filter menus) instead of the sidebar. Kept between launches.
    private(set) var classicLayout = UserDefaults.standard.bool(forKey: "classicLayout")
    var showRecsSheet = false   // the classic layout shows Save Space as a sheet

    func useClassicLayout(_ on: Bool) {
        guard on != classicLayout else { return }
        if !on { syncSidebarToFilters() }
        classicLayout = on
        UserDefaults.standard.set(on, forKey: "classicLayout")
    }

    /// Picks the sidebar item that matches the filters set in the classic layout.
    private func syncSidebarToFilters() {
        let target: SidebarItem
        if choiceFilter != .any { target = .choice(choiceFilter) }
        else if kinds.count == 1, let k = kinds.first { target = .kind(k) }
        else if sources.count == 1, let src = sources.first { target = .source(src) }
        else { target = .all }
        moveSidebar(to: target)
    }

    /// Changes the sidebar's selection without touching any filter.
    private func moveSidebar(to target: SidebarItem) {
        keepFiltersOnSidebarChange = true
        sidebar = target
        keepFiltersOnSidebarChange = false
    }

    /// When the Kind menu no longer matches the kind picked in the sidebar (or the Source menu
    /// the source), the page becomes All Items; the menus show what's filtered.
    private func sidebarFollowsMenus() {
        guard !keepFiltersOnSidebarChange else { return }
        switch sidebar {
        case .kind(let k) where kinds != [k]: moveSidebar(to: .all)
        case .source(let src) where sources != [src]: moveSidebar(to: .all)
        default: break
        }
    }

    /// The kinds and sources the sidebar's selection itself implies.
    var sidebarKinds: Set<String> { if case .kind(let k) = sidebar { [k] } else { [] } }
    var sidebarSources: Set<String> { if case .source(let s) = sidebar { [s] } else { [] } }
    @ObservationIgnored private var keepFiltersOnSidebarChange = false

    /// Messages attachments (iCloud's "Messages"), read separately from the Photos library.
    @ObservationIgnored let messages = MessagesStore()

    /// What the sidebar shows. Library kinds, decisions and sources set the matching filter.
    var sidebar = SidebarItem.all { didSet { if sidebar != oldValue { applySidebar() } } }

    @ObservationIgnored private var listSidebar = SidebarItem.all   // the last list page shown

    private func applySidebar() {
        guard sidebar != .saveSpace, sidebar != .messages else { return }
        let old = listSidebar
        listSidebar = sidebar
        guard !keepFiltersOnSidebarChange else { return }
        reviewFilter = nil
        selection = []
        // A kind or source in the sidebar sets the Kind or Source menu to just that. Leaving
        // the page undoes it; anything else checked in the menus stays, on every page.
        keepFiltersOnSidebarChange = true
        if case .kind(let k) = old, kinds == [k] { kinds = [] }
        if case .source(let src) = old, sources == [src] { sources = [] }
        switch sidebar {
        case .kind(let k): kinds = [k]; choiceFilter = .any
        case .source(let src): sources = [src]; choiceFilter = .any
        case .choice(let c): choiceFilter = c
        default: choiceFilter = .any
        }
        keepFiltersOnSidebarChange = false
    }

    // Typing waits for a short pause before filtering, so each letter doesn't rebuild the list.
    var search = "" { didSet { searchTimer?.cancel(); searchTimer = DispatchWorkItem { [weak self] in self?.refresh() }
        DispatchQueue.main.asyncAfter(deadline: .now() + (search.isEmpty ? 0 : 0.3), execute: searchTimer!) } }
    @ObservationIgnored private var searchTimer: DispatchWorkItem?

    /// Save Space thresholds (Settings → Suggestions).
    var suggest = SuggestionSettings.load() {
        didSet { if suggest != oldValue { suggest.save(); insightsChanged() } }
    }

    // MARK: Save Space insights, worked out in the background and reused until something changes.
    private(set) var insights: Insights?
    @ObservationIgnored private var insightsWanted = 0
    @ObservationIgnored private var insightsStale = true
    @ObservationIgnored private var insightsTimer: DispatchWorkItem?
    @ObservationIgnored private var insightsGeneration = 0

    /// Called by the Save Space page or sheet while it's on screen.
    func wantInsights(_ on: Bool) {
        insightsWanted += on ? 1 : -1
        if on && (insightsStale || insights == nil) { computeInsights(after: 0) }
    }

    private func insightsChanged() {
        insightsStale = true
        if insightsWanted > 0 { computeInsights(after: 0.25) }
    }

    private func computeInsights(after delay: Double) {
        insightsTimer?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.insightsGeneration += 1
            let gen = self.insightsGeneration
            let items = self.items, choices = self.choices, rules = self.suggest
            self.insightsStale = false
            Task.detached(priority: .userInitiated) {
                let recs = Store.buildRecommendations(items: items, choices: choices, rules: rules)
                let ids = Set(recs.flatMap(\.deleteIDs))
                var total: Int64 = 0
                for it in items where ids.contains(it.id) { total += it.size }
                var groups: [GroupBy: [VideoGroup]] = [:]
                for by in GroupBy.allCases {
                    groups[by] = Store.buildVideoGroups(items: items, choices: choices, by: by, minMB: rules.groupMinMB)
                }
                let result = Insights(recs: recs, count: ids.count, size: total, groups: groups)
                await MainActor.run { [weak self] in
                    guard let self, gen == self.insightsGeneration else { return }
                    self.insights = result
                }
            }
        }
        insightsTimer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
    var whereFilter = WhereFilter.any { didSet { refresh() } }
    var choiceFilter = ChoiceFilter.any { didSet { refresh() } }
    var hideFavorites = false { didSet { refresh() } }
    var sortOrder = [KeyPathComparator(\MediaItem.size, order: .reverse)] { didSet { refresh() } }

    // Location filter: checked place paths (see Places.swift); empty = any place.
    // Store.noPlace = items without a place name.
    static let noPlace = "\u{1}none"
    /// Kinds checked in the Kind menu (empty = every kind). A kind in the sidebar sets it to just that kind.
    var kinds = Set<String>() { didSet { refresh(); sidebarFollowsMenus() } }
    /// Apps checked in the Source menu (empty = any app). A source in the sidebar sets it to just that app.
    var sources = Set<String>() { didSet { refresh(); sidebarFollowsMenus() } }
    var places = Set<String>() { didSet { refresh() } }

    // People filter: checked names; Store.noPerson = items with no named person.
    static let noPerson = "\u{1}nobody"
    var peopleFilter = Set<String>() { didSet { refresh() } }
    var peopleMatchAll = false { didSet { if peopleFilter.count > 1 { refresh() } } }

    // Set by "Review" on a recommendation: show only those items.
    var reviewFilter: ReviewFilter? { didSet { refresh() } }

    // Set to open the "Add to Album" sheet for these items.
    var albumTarget: AlbumTarget?

    /// Opens "Add to Album" for the selected rows (or the given ones).
    func addToAlbum(_ ids: Set<String>? = nil) {
        let chosen = ids ?? selection
        guard !chosen.isEmpty else { return }
        let list = visible.filter { chosen.contains($0.id) }.map(\.id)
        albumTarget = AlbumTarget(ids: list.isEmpty ? Array(chosen) : list,
                                  what: chosen.count == 1 ? "1 selected item" : "\(chosen.count.formatted()) selected items")
    }

    /// Opens "Add to Album" for every row the filters show.
    func addShownToAlbum() {
        guard !visible.isEmpty else { return }
        albumTarget = AlbumTarget(ids: visible.map(\.id),
                                  what: visible.count == 1 ? "1 item shown" : "all \(visible.count.formatted()) items shown")
    }

    // Date filter (inclusive, whole days).
    var dateOn = false { didSet { refresh() } }
    var dateFrom = Date() { didSet { refresh() } }
    var dateTo = Date() { didSet { refresh() } }

    // Place lookup (Apple Maps) for items that only have coordinates.
    var geocoding = false
    private var geocodeTask: Task<Void, Never>?
    private var placeCache: [String: Place] = Store.loadPlaceCache()

    var choices: [String: Choice] = Store.loadChoices() {
        didSet {
            insightsChanged()
            recountChoices()
            saveChoices()
            if choiceFilter != .any { refresh() }
        }
    }

    // MARK: Loading

    /// `fromRecent`: if macOS blocks a library opened from the recent list, show the
    /// file picker in that folder so it can be chosen again with one click.
    func open(_ url: URL, fromRecent: Bool = false) {
        loading = true
        status = nil
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try LibraryReader.load(url) }
            }.value
            loading = false
            switch result {
            case .success(let r):
                stopLookingUpPlaces()
                undoManager?.removeAllActions(withTarget: self)
                selection = []
                sidebar = .all
                kinds = []
                sources = []
                places = []
                peopleFilter = []
                dateOn = false
                sourceName = r.sourceName
                items = applyPlaceCache(r.items)
                dateFrom = summary.firstDate
                dateTo = summary.lastDate
                remember(url)
            case .failure(let e):
                if fromRecent, case ReadError.blocked = e {
                    chooseSource(self, startAt: url,
                                 message: "macOS needs you to choose “\(url.lastPathComponent)” again before it can be opened.")
                } else if fromRecent, !FileManager.default.fileExists(atPath: url.path),
                          (try? FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)) != nil {
                    forget(url)
                    alert = ("“\(url.lastPathComponent)” isn't there anymore.", "It was removed from the recent list.")
                } else {
                    alert = (e.localizedDescription, (e as? LocalizedError)?.recoverySuggestion)
                }
            }
        }
    }

    // MARK: Recent libraries

    private(set) var recents: [URL] = (UserDefaults.standard.stringArray(forKey: "recentSources")
        ?? UserDefaults.standard.string(forKey: "lastSource").map { [$0] } ?? [])
        .map { URL(fileURLWithPath: $0) }

    var lastSource: URL? { recents.first }

    var reopenAtLaunch = UserDefaults.standard.bool(forKey: "reopenAtLaunch") {
        didSet { UserDefaults.standard.set(reopenAtLaunch, forKey: "reopenAtLaunch") }
    }

    private func remember(_ url: URL) {
        recents = [url] + recents.filter { $0.path != url.path }
        recents = Array(recents.prefix(6))
        UserDefaults.standard.set(recents.map(\.path), forKey: "recentSources")
    }

    func forget(_ url: URL) {
        recents.removeAll { $0.path == url.path }
        UserDefaults.standard.set(recents.map(\.path), forKey: "recentSources")
    }

    func clearRecents() {
        recents = []
        UserDefaults.standard.set([String](), forKey: "recentSources")
    }

    /// A short label for a recent item: the library's name, or "Photos.sqlite (on Desktop)" for a copied database.
    static func recentTitle(_ url: URL) -> String {
        if url.pathExtension == "photoslibrary" { return url.deletingPathExtension().lastPathComponent }
        let parent = url.deletingLastPathComponent()
        if parent.lastPathComponent == "database", parent.deletingLastPathComponent().pathExtension == "photoslibrary" {
            return parent.deletingLastPathComponent().deletingPathExtension().lastPathComponent
        }
        return "\(url.lastPathComponent) (in \(parent.lastPathComponent))"
    }

    private func summarize() {
        var s = Summary()
        var kinds = Set<String>()
        byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        defer { recountChoices() }
        var first = Date.distantFuture, last = Date.distantPast
        var personStats: [String: PersonStat] = [:]
        for (i, it) in items.enumerated() {
            s.total += it.size
            if it.isVideo { s.videoSize += it.size; s.videoCount += 1 }
            if it.onMac == false { s.cloudSize += it.size; s.cloudCount += 1 }
            if it.onMac != nil { s.availabilityKnown = true }
            if i < 100 { s.top100 += it.size }
            kinds.insert(it.kind)
            s.kindCounts[it.kind, default: 0] += 1
            s.kindSizes[it.kind, default: 0] += it.size
            s.sourceCounts[it.source, default: 0] += 1
            s.sourceSizes[it.source, default: 0] += it.size
            if it.fromChat { s.chatSources.insert(it.source) }
            if it.hasDate { first = min(first, it.date); last = max(last, it.date) }
            if it.people.isEmpty {
                s.noPersonCount += 1
                s.noPersonSize += it.size
            }
            for name in it.people {
                personStats[name, default: PersonStat(name: name)].add(it)
            }
            if !it.hasPlaceName {
                s.noPlaceCount += 1
                s.noPlaceSize += it.size
                if it.hasCoordinates { s.unnamedWithCoordinates += 1 }
            }
        }
        if first <= last { s.firstDate = first; s.lastDate = last }
        (s.placeRoots, s.placeIndex) = Store.buildPlaceTree(items)
        s.people = personStats.values.sorted { $0.count != $1.count ? $0.count > $1.count : $0.name < $1.name }
        let gonePeople = peopleFilter.filter { $0 != Store.noPerson && personStats[$0] == nil }
        if !gonePeople.isEmpty { peopleFilter.subtract(gonePeople) }
        // Drop checked places that no longer exist (e.g. after opening another library).
        let gone = places.filter { $0 != Store.noPlace && s.placeIndex[$0] == nil }
        if !gone.isEmpty { places.subtract(gone) }
        s.pendingLookups = pendingCells().count
        s.largest = max(items.first?.size ?? 1, 1)
        s.kinds = kinds.sorted()
        // Drop checked kinds and sources this library doesn't have.
        if !self.kinds.isEmpty, !self.kinds.isSubset(of: kinds) { self.kinds.formIntersection(kinds) }
        if !sources.isEmpty, !sources.allSatisfy({ s.sourceCounts[$0] != nil }) { sources = sources.filter { s.sourceCounts[$0] != nil } }
        summary = s
    }

    // MARK: Filter options

    /// Filters in the chip row (not the sidebar).
    var refinementsActive: Bool {
        kinds != sidebarKinds || sources != sidebarSources || whereFilter != .any || hideFavorites || !places.isEmpty || !peopleFilter.isEmpty || dateOn
            || !search.isEmpty || reviewFilter != nil
    }

    func clearRefinements() {
        reviewFilter = nil
        search = ""
        kinds = sidebarKinds
        sources = sidebarSources
        whereFilter = .any
        hideFavorites = false
        places = []
        peopleFilter = []
        dateOn = false
        dateFrom = summary.firstDate
        dateTo = summary.lastDate
    }

    var filtersActive: Bool {
        !kinds.isEmpty || !sources.isEmpty || whereFilter != .any || choiceFilter != .any || hideFavorites
            || !places.isEmpty || !peopleFilter.isEmpty || dateOn || !search.isEmpty || reviewFilter != nil
    }

    func resetFilters() {
        sidebar = .all
        reviewFilter = nil
        search = ""
        kinds = []
        sources = []
        whereFilter = .any
        choiceFilter = .any
        hideFavorites = false
        places = []
        peopleFilter = []
        dateOn = false
        dateFrom = summary.firstDate
        dateTo = summary.lastDate
    }

    enum DatePreset: String, CaseIterable {
        case last12 = "Last 12 months", thisYear = "This year", lastYear = "Last year"
        case over2 = "More than 2 years ago", over5 = "More than 5 years ago"
    }

    func applyDatePreset(_ p: DatePreset) {
        let cal = Calendar.current, now = Date()
        let yearStart = cal.date(from: cal.dateComponents([.year], from: now)) ?? now
        switch p {
        case .last12: dateFrom = cal.date(byAdding: .year, value: -1, to: now) ?? now; dateTo = now
        case .thisYear: dateFrom = yearStart; dateTo = now
        case .lastYear:
            dateFrom = cal.date(byAdding: .year, value: -1, to: yearStart) ?? now
            dateTo = cal.date(byAdding: .day, value: -1, to: yearStart) ?? now
        case .over2: dateFrom = summary.firstDate; dateTo = cal.date(byAdding: .year, value: -2, to: now) ?? now
        case .over5: dateFrom = summary.firstDate; dateTo = cal.date(byAdding: .year, value: -5, to: now) ?? now
        }
        dateOn = true
    }

    /// The current filters, as a value that can be filtered with off the main thread.
    var filterSpec: FilterSpec {
        var f = FilterSpec()
        f.query = search.trimmingCharacters(in: .whitespaces)
        f.kinds = kinds
        f.sources = sources
        f.whereFilter = whereFilter
        f.choiceFilter = choiceFilter
        f.hideFavorites = hideFavorites
        f.places = places
        f.people = peopleFilter
        f.peopleMatchAll = peopleMatchAll
        f.review = reviewFilter?.ids
        if dateOn {
            let cal = Calendar.current
            let from = cal.startOfDay(for: min(dateFrom, dateTo))
            let to = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: max(dateFrom, dateTo))) ?? dateTo
            f.dateRange = from..<max(to, from)
        }
        if let first = sortOrder.first {
            f.sortKey = FilterSpec.SortKey(first.keyPath) ?? .size
            f.ascending = first.order == .forward
        }
        return f
    }

    /// Asks for the list to be filtered again. Several changes in a row (like Reset Filters)
    /// are combined into one pass, which runs off the main thread so the window never freezes.
    private func refresh() {
        guard !refreshScheduled else { return }
        refreshScheduled = true
        DispatchQueue.main.async { [weak self] in self?.startRefresh() }
    }

    private func startRefresh() {
        refreshScheduled = false
        refreshGeneration += 1
        let generation = refreshGeneration
        let spec = filterSpec, items = items, choices = choices
        filtering = true
        Task.detached(priority: .userInitiated) {
            let out = spec.apply(items, choices: choices)
            await MainActor.run { [weak self] in
                guard let self, generation == self.refreshGeneration else { return }   // a newer pass is coming
                self.show(out, spec: spec)
            }
        }
    }

    /// Filters right away on this thread (for tests and the command line).
    func refreshNow() {
        refreshScheduled = false
        refreshGeneration += 1
        let spec = filterSpec
        show(spec.apply(items, choices: choices), spec: spec)
    }

    private func show(_ out: [MediaItem], spec: FilterSpec) {
        // When the filters or sort change, the table is rebuilt instead of updated row by row:
        // working out what changed across 100k rows took SwiftUI many seconds.
        // Small changes (marking a choice, place names arriving) keep the table and its scroll position.
        if spec != shownSpec || abs(out.count - visible.count) > 500 { listVersion += 1 }
        shownSpec = spec
        var mix = Mix()
        for it in out { mix.add(it) }
        shownMix = mix
        visible = out
        filtering = false
    }

    // MARK: Place lookup

    /// Coordinates rounded to ~1 km, so nearby photos share one lookup.
    private static func cell(_ lat: Double, _ lon: Double) -> String {
        String(format: "%.2f,%.2f", lat, lon)
    }

    /// Where the app keeps its files. Tests point it somewhere else.
    static var supportFolder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Photos by Size", isDirectory: true) // old app name, kept so saved places stay

    private static var placeCacheURL: URL {
        let dir = supportFolder
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("places.json")
    }

    private static func loadPlaceCache() -> [String: Place] {
        guard let data = try? Data(contentsOf: placeCacheURL) else { return [:] }
        var cache = (try? JSONDecoder().decode([String: Place].self, from: data)) ?? [:]
        // Before 1.1, places that failed while offline were saved as blank and never tried again.
        // Drop the blanks once, so Look Up can ask for them again.
        if !UserDefaults.standard.bool(forKey: "blankPlacesDropped") {
            cache = cache.filter { !$0.value.isEmpty }
            write(cache)
            UserDefaults.standard.set(true, forKey: "blankPlacesDropped")
        }
        return cache
    }

    private static func write(_ cache: [String: Place]) {
        if let data = try? JSONEncoder().encode(cache) { try? data.write(to: placeCacheURL, options: .atomic) }
    }

    private func savePlaceCache() { Store.write(placeCache) }

    /// Fills in names already looked up on an earlier run (no network).
    private func applyPlaceCache(_ list: [MediaItem]) -> [MediaItem] {
        guard !placeCache.isEmpty else { return list }
        return list.map { it in
            guard !it.hasPlaceName, let la = it.latitude, let lo = it.longitude,
                  let p = placeCache[Store.cell(la, lo)] else { return it }
            var copy = it
            copy.country = p.country; copy.state = p.state; copy.town = p.town
            return copy
        }
    }

    /// Map cells that have coordinates but no name yet and weren't tried before.
    private func pendingCells() -> Set<String> {
        Set(items.compactMap { it -> String? in
            guard !it.hasPlaceName, let la = it.latitude, let lo = it.longitude else { return nil }
            let key = Store.cell(la, lo)
            return placeCache[key] == nil ? key : nil
        })
    }

    enum PlaceAnswer { case found(Place), nothingThere, unreachable, failed }

    // Replaced in tests, so they need no network and no waiting.
    @ObservationIgnored var askForPlace: @MainActor (CLLocation) async -> PlaceAnswer = Store.askAppleMaps
    @ObservationIgnored var lookupRetryWait = Duration.seconds(60)
    @ObservationIgnored var lookupPause = Duration.milliseconds(300)

    private static let geocoder = CLGeocoder()

    private static func askAppleMaps(_ loc: CLLocation) async -> PlaceAnswer {
        do {
            let m = try await geocoder.reverseGeocodeLocation(loc).first
            let town = [m?.locality, m?.subLocality, m?.subAdministrativeArea, m?.name]
                .compactMap { $0 }.first { !$0.isEmpty } ?? ""
            let place = Place(country: m?.country ?? "", state: m?.administrativeArea ?? "", town: town)
            return place.isEmpty ? .nothingThere : .found(place)
        } catch {
            switch (error as? CLError)?.code {
            case .geocodeFoundNoResult, .geocodeFoundPartialResult: return .nothingThere
            case .network: return .unreachable   // offline, or Apple asking to slow down
            default: return .failed
            }
        }
    }

    /// Asks Apple Maps for the names of places that only have coordinates. Only real answers are
    /// remembered: when Apple Maps can't be reached it waits, then stops, and the rest can be tried later.
    func lookUpPlaces() {
        guard !geocoding else { return }
        let cells = pendingCells().sorted()
        guard !cells.isEmpty else { return }
        geocoding = true
        geocodeTask = Task { [weak self] in
            var done = 0, named = 0
            var reachable = true
            cells: for key in cells {
                let parts = key.split(separator: ",").compactMap { Double($0) }
                guard parts.count == 2 else { continue }
                let loc = CLLocation(latitude: parts[0], longitude: parts[1])
                var attempt = 0
                while true {
                    guard let self, !Task.isCancelled else { return }
                    self.status = "Looking up places with Apple Maps… \(done.formatted()) of \(cells.count.formatted())"
                    let answer = await self.askForPlace(loc)
                    // Stopped while waiting: stopLookingUpPlaces already saved what was found.
                    if Task.isCancelled { return }
                    switch answer {
                    case .found(let place): self.placeCache[key] = place; named += 1
                    case .nothingThere: self.placeCache[key] = Place(country: "", state: "", town: "")
                    case .failed: break
                    case .unreachable:
                        attempt += 1
                        if attempt > 5 { reachable = false; break cells }
                        self.status = "Apple Maps isn't answering; trying again in a minute… (\(done.formatted()) of \(cells.count.formatted()))"
                        try? await Task.sleep(for: self.lookupRetryWait)
                        continue
                    }
                    break
                }
                done += 1
                guard let self else { return }
                if done % 25 == 0 { self.keepFoundPlaces() }
                try? await Task.sleep(for: self.lookupPause)
            }
            guard let self, !Task.isCancelled else { return }
            self.keepFoundPlaces()
            self.geocoding = false
            self.status = reachable ? "Named \(named.formatted()) of \(cells.count.formatted()) places."
                : "Couldn't reach Apple Maps. \((cells.count - done).formatted()) places are left; click Look Up to try again later."
        }
    }

    private func keepFoundPlaces() {
        items = applyPlaceCache(items)
        savePlaceCache()
    }

    /// Place names remembered from Apple Maps (Settings → Privacy & Data).
    var savedPlaceCount: Int { placeCache.values.filter { !$0.isEmpty }.count }

    /// Forgets every place name looked up with Apple Maps. Names already shown stay until the library is reopened.
    func clearPlaceCache() {
        stopLookingUpPlaces()
        placeCache = [:]
        savePlaceCache()
        summary.pendingLookups = pendingCells().count
    }

    // Bumped to put the table's columns back to how they started.
    private(set) var columnsResetToken = 0

    func resetColumns() {
        UserDefaults.standard.removeObject(forKey: "tableColumns")
        columnsResetToken += 1
    }

    func stopLookingUpPlaces() {
        geocodeTask?.cancel()
        geocodeTask = nil
        if geocoding {
            geocoding = false
            keepFoundPlaces()
            status = "Stopped looking up places."
        }
    }

    // MARK: Choices

    /// The main window's undo manager, so ⌘Z takes back marking.
    @ObservationIgnored weak var undoManager: UndoManager?

    func toggle(_ c: Choice, _ id: String) {
        let new: Choice? = choices[id] == c ? nil : c
        change([id: new], name: Store.actionName(new))
    }

    func set(_ c: Choice?, _ ids: Set<String>) {
        change(Dictionary(uniqueKeysWithValues: ids.map { ($0, c) }), name: Store.actionName(c))
    }

    func clearChoices() {
        change(choices.mapValues { _ in nil }, name: "Clear All Choices")
    }

    private static func actionName(_ c: Choice?) -> String { c.map { "Mark \($0.title)" } ?? "Clear Choice" }

    /// Every change to choices goes through here. Only what changed is kept for undo (and redo).
    private func change(_ new: [String: Choice?], name: String) {
        var before: [String: Choice?] = [:]
        var next = choices
        var touchesAlbums = false
        for (id, c) in new where next[id] != c {
            before.updateValue(next[id], forKey: id)
            if [.delete, .download].contains(next[id]) || [.delete, .download].contains(c) { touchesAlbums = true }
            if let c { next[id] = c } else { next.removeValue(forKey: id) }
        }
        guard !before.isEmpty else { return }
        choices = next
        if albumsMade && touchesAlbums { albumsStale = true }
        undoManager?.registerUndo(withTarget: self) { store in
            MainActor.assumeIsolated { store.change(before, name: name) }
        }
        undoManager?.setActionName(name)
    }

    /// Choice albums exist in Photos (made with Make Choice Albums).
    private(set) var albumsMade = UserDefaults.standard.bool(forKey: "albumsMade") {
        didSet { UserDefaults.standard.set(albumsMade, forKey: "albumsMade") }
    }
    /// Choices changed since the albums were last made, so the albums no longer match.
    private(set) var albumsStale = UserDefaults.standard.bool(forKey: "albumsStale") {
        didSet { UserDefaults.standard.set(albumsStale, forKey: "albumsStale") }
    }
    /// Versions before 1.1 made these albums without noting it, and never took anything out of them.
    /// Checked once, and only when Photos access was already given, so it never asks for it.
    func findOlderChoiceAlbums() {
        guard UserDefaults.standard.object(forKey: "albumsMade") == nil,
              PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized else { return }
        let found = [Choice.delete, .download].contains { ChoiceAlbums.find(Store.albumPrefix + $0.title) != nil }
        albumsMade = found
        albumsStale = found
    }

    /// Also true with nothing marked, so albums made earlier can be emptied.
    var canMakeAlbums: Bool { !busy && (albumsStale || markedCount(.delete) + markedCount(.download) > 0) }

    func marked(_ c: Choice) -> [MediaItem] {
        choices.compactMap { $0.value == c ? byID[$0.key] : nil }
    }

    // Counts and sizes per choice, kept up to date so views never rebuild the marked lists.
    private(set) var choiceCounts: [Choice: Int] = [:]
    private(set) var choiceSizes: [Choice: Int64] = [:]

    func markedCount(_ c: Choice) -> Int { choiceCounts[c] ?? 0 }
    func markedSize(_ c: Choice) -> Int64 { choiceSizes[c] ?? 0 }

    private func recountChoices() {
        var n: [Choice: Int] = [:], size: [Choice: Int64] = [:]
        for (id, c) in choices {
            guard let it = byID[id] else { continue }
            n[c, default: 0] += 1
            size[c, default: 0] += it.size
        }
        if n != choiceCounts { choiceCounts = n }
        if size != choiceSizes { choiceSizes = size }
    }

    /// Total size of the selected rows (looked up by id, not by scanning the list).
    var selectionSize: Int64 {
        selection.reduce(0) { $0 + (byID[$1]?.size ?? 0) }
    }

    private static func loadChoices() -> [String: Choice] {
        let raw = UserDefaults.standard.dictionary(forKey: "choices") as? [String: String] ?? [:]
        return raw.compactMapValues(Choice.init(rawValue:))
    }

    private func saveChoices() {
        UserDefaults.standard.set(choices.mapValues(\.rawValue), forKey: "choices")
    }

    // MARK: Actions in Photos

    func authorize() async -> Bool {
        let s = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        if s == .authorized || s == .limited { return true }
        alert = ("Spacewise doesn't have access to Photos.",
                 "Turn it on in System Settings → Privacy & Security → Photos, then try again.")
        return false
    }

    func fetch(_ ids: [String]) -> [PHAsset] {
        let opts = PHFetchOptions()
        opts.includeHiddenAssets = true
        let result = PHAsset.fetchAssets(withLocalIdentifiers: ids.map { "\($0)/L0/001" }, options: opts)
        var out: [PHAsset] = []
        result.enumerateObjects { a, _, _ in out.append(a) }
        return out
    }

    /// Makes (or updates) an album of the items marked Delete and one of those marked Download.
    /// Items whose choice has changed are taken out of the album again.
    func makeAlbums() async {
        guard await authorize() else { return }
        busy = true
        defer { busy = false }
        var lines: [String] = []
        var failed = false
        for c in [Choice.delete, .download] {
            let ids = marked(c).map(\.id)
            let assets = fetch(ids)
            let name = Store.albumPrefix + c.title
            let choices = choices
            do {
                // Going by the choice itself, not the open library's list: a copied or older
                // database may not list everything that's marked.
                let (added, removed) = try await ChoiceAlbums.sync(name, assets: assets) { choices[$0] == c }
                if ids.isEmpty && removed == 0 { continue }
                var line = "“\(name)”: \(assets.count.formatted()) \(assets.count == 1 ? "item" : "items")"
                var changes: [String] = []
                if added > 0 && added != assets.count { changes.append("\(added.formatted()) added") }
                if removed > 0 { changes.append("\(removed.formatted()) taken out") }
                let missing = ids.count - assets.count
                if missing > 0 { changes.append("\(missing.formatted()) not found in Photos") }
                if !changes.isEmpty { line += " (" + changes.joined(separator: ", ") + ")" }
                lines.append(line)
            } catch {
                failed = true
                lines.append("“\(name)” failed: \(error.localizedDescription)")
            }
        }
        albumsMade = true
        albumsStale = failed
        alert = (failed ? "Some albums weren't updated" : "Albums updated in Photos",
                 lines.isEmpty ? "Nothing needed changing." : lines.joined(separator: "\n"))
    }

    // MARK: Export

    @ObservationIgnored private var exportTask: Task<Void, Never>?
    private(set) var exporting = false

    func startExport(to folder: URL) {
        guard !busy else { return }
        exportTask = Task { await exportDownloads(to: folder) }
    }

    func cancelExport() {
        exportTask?.cancel()
        status = "Stopping the export…"
    }

    private func exportDownloads(to folder: URL) async {
        guard await authorize() else { return }
        let items = marked(.download).sorted { $0.size > $1.size }
        let assets = fetch(items.map(\.id))
        busy = true
        exporting = true
        defer { busy = false; exporting = false; status = nil }
        let count = assets.count
        let report = await PhotoExporter.run(assets, to: folder) { [weak self] i in
            Task { @MainActor in
                guard let self, self.exporting, self.exportTask?.isCancelled == false else { return }
                self.status = "Exporting \((i + 1).formatted()) of \(count.formatted())… (downloads from iCloud if needed)"
            }
        }
        let found = Set(assets.map { String($0.localIdentifier.prefix { $0 != "/" }) })
        let missing = items.filter { !found.contains($0.id) }.map(\.name)
        alert = Store.exportMessage(report, total: items.count, missing: missing, folder: folder.lastPathComponent)
        if report.saved + report.already > 0 { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
    }

    /// What to say after an export: how many were saved, and which ones weren't and why.
    nonisolated static func exportMessage(_ r: PhotoExporter.Report, total: Int, missing: [String], folder: String) -> (title: String, message: String?) {
        func some(_ list: [String]) -> String {
            list.prefix(8).map { "• " + $0 }.joined(separator: "\n") + (list.count > 8 ? "\n…and \((list.count - 8).formatted()) more" : "")
        }
        var parts = ["Saved \(r.saved.formatted()) of \(total.formatted()) to “\(folder)”."]
        if r.already > 0 { parts[0] += " \(r.already.formatted()) \(r.already == 1 ? "was" : "were") already there." }
        if let why = r.stopped { parts.append(why + " Free some space and export to the same folder again to continue.") }
        else if r.cancelled { parts.append("Export to the same folder again to continue where it stopped.") }
        if !r.failed.isEmpty { parts.append("Couldn't save:\n" + some(r.failed.map { "\($0.name): \($0.reason)" })) }
        if !missing.isEmpty { parts.append("Not found in Photos:\n" + some(missing)) }
        let title = r.stopped != nil ? "Export stopped" : r.cancelled ? "Export cancelled"
            : r.failed.isEmpty && missing.isEmpty ? "Export finished" : "Export finished, with some items missing"
        return (title, parts.joined(separator: "\n\n"))
    }

    func deleteMarked() async {
        guard await authorize() else { return }
        let assets = fetch(marked(.delete).map(\.id))
        guard !assets.isEmpty else {
            alert = ("Nothing to delete", "None of the marked items were found in Photos.")
            return
        }
        busy = true
        defer { busy = false }
        do {
            // Photos shows its own confirmation before deleting.
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.deleteAssets(assets as NSArray)
            }
            let gone = Set(assets.map { String($0.localIdentifier.split(separator: "/").first ?? "") })
            var next = choices
            for id in gone { next[id] = nil }
            choices = next
            undoManager?.removeAllActions(withTarget: self)   // undo can't bring deleted items back
            selection.subtract(gone)
            items.removeAll { gone.contains($0.id) }
            status = "Moved \(gone.count) items to Recently Deleted in Photos."
        } catch {
            let ns = error as NSError
            if ns.domain == PHPhotosErrorDomain && ns.code == PHPhotosError.userCancelled.rawValue {
                status = "Delete cancelled."
            } else {
                alert = ("Couldn't delete", error.localizedDescription)
            }
        }
    }

    func exportCSV(to url: URL) {
        func q(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        let df = ISO8601DateFormatter()
        var out = "rank,name,kind,size_bytes,size,duration_s,width,height,date,where,source,camera,people,town,state,country,latitude,longitude,uploaded,favorite,hidden,choice,uuid\n"
        for (i, it) in items.enumerated() {
            let cols: [String] = [
                "\(i + 1)", q(it.name), it.kind, "\(it.size)", q(formatBytes(it.size)), String(format: "%.1f", it.duration),
                "\(it.width)", "\(it.height)", it.hasDate ? df.string(from: it.date) : "", it.whereText,
                q(it.source), q(it.camera), q(it.peopleText), q(it.town), q(it.state), q(it.country),
                it.latitude.map { String($0) } ?? "", it.longitude.map { String($0) } ?? "",
                it.uploaded.map { $0 ? "yes" : "no" } ?? "", it.favorite ? "yes" : "", it.hidden ? "yes" : "",
                choices[it.id]?.rawValue ?? "", it.id,
            ]
            out += cols.joined(separator: ",") + "\n"
        }
        do { try out.write(to: url, atomically: true, encoding: .utf8) }
        catch { alert = ("Couldn't save the CSV", error.localizedDescription) }
    }
}

/// Sizes by broad type, for the storage bar.
struct Mix: Equatable {
    var photos: Int64 = 0, videos: Int64 = 0, screenshots: Int64 = 0
    var count = 0
    var total: Int64 { photos + videos + screenshots }

    mutating func add(_ it: MediaItem) {
        count += 1
        if it.isVideo { videos += it.size }
        else if it.kind == "Screenshot" { screenshots += it.size }
        else { photos += it.size }
    }
}

/// Everything the Save Space page shows, computed together off the main thread.
struct Insights {
    let recs: [Recommendation]
    let count: Int        // items if every suggestion were followed (each counted once)
    let size: Int64
    let groups: [GroupBy: [VideoGroup]]
}

enum AppAppearance: String, CaseIterable, Identifiable {
    case system = "System", light = "Light", dark = "Dark"
    var id: String { rawValue }
}

extension Store {
    /// Kinds in this library, in the sidebar's order.
    var kindList: [String] {
        SidebarItem.kindOrder.filter { summary.kinds.contains($0) }
            + summary.kinds.filter { !SidebarItem.kindOrder.contains($0) }
    }

    /// Apps that saved items, largest total first.
    var sourceList: [String] {
        summary.sourceCounts.keys.sorted { (summary.sourceSizes[$0] ?? 0, $1) > (summary.sourceSizes[$1] ?? 0, $0) }
    }

    func toggleSource(_ src: String) {
        if sources.contains(src) { sources.remove(src) } else { sources.insert(src) }
    }

    /// Menu label: "Source", one or two names, "Chat Apps", or "N Sources".
    var sourcesSummary: String {
        if sources.isEmpty { return "Source" }
        if sources.count > 1 && sources == summary.chatSources { return "Chat Apps" }
        let list = sourceList.filter { sources.contains($0) }
        if list.count <= 2 { return list.joined(separator: ", ") }
        return "\(list.count) Sources"
    }

    func toggleKind(_ k: String) {
        if kinds.contains(k) { kinds.remove(k) } else { kinds.insert(k) }
    }

    static let photoKinds: Set<String> = ["Photo", "Live Photo", "Screenshot", "Panorama"]
    static let videoKinds: Set<String> = ["Video", "Slo-mo", "Time-lapse"]

    /// Chip label: "Kind", one kind's name, two names, or "N Kinds".
    var kindsSummary: String {
        let list = kindList.filter { kinds.contains($0) }
        if list.isEmpty { return "Kind" }
        if list.count == kindList.count && list.count > 1 { return "All Kinds" }
        if kinds == Store.photoKinds.intersection(summary.kinds) && kinds.count > 1 { return "All Photos" }
        if kinds == Store.videoKinds.intersection(summary.kinds) && kinds.count > 1 { return "All Videos" }
        if list.count <= 2 { return list.map(SidebarItem.kindTitle).joined(separator: ", ") }
        return "\(list.count) Kinds"
    }
}
