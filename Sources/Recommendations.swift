import SwiftUI

/// One way to save space: the items it covers and what deleting them would free.
struct Recommendation: Identifiable {
    let id: String
    let title: String
    let detail: String
    let symbol: String
    let tint: Color
    let reviewIDs: [String]   // shown when you click Review
    let deleteIDs: [String]   // what "Mark Delete" marks (for duplicates: the extra copies only)
    let saving: Int64
    var isMarked = false      // the "already marked Delete" card
}

extension Store {
    /// Builds recommendations from the loaded library. Favorites and items marked Keep are never suggested.
    func recommendations() -> [Recommendation] { Store.buildRecommendations(items: items, choices: choices, rules: suggest) }

    /// Pure version of `recommendations()`, so it can run off the main thread.
    nonisolated static func buildRecommendations(items: [MediaItem], choices: [String: Choice],
                                                 rules s: SuggestionSettings = SuggestionSettings()) -> [Recommendation] {
        let cal = Calendar.current
        let now = Date()
        let mb: Int64 = 1_000_000
        let canSuggest: (MediaItem) -> Bool = { !$0.favorite && choices[$0.id] != .keep }
        let pool = items.filter(canSuggest)

        func make(_ id: String, _ title: String, _ detail: String, _ symbol: String, _ tint: Color,
                  review: [MediaItem], delete: [MediaItem]? = nil) -> Recommendation? {
            let del = delete ?? review
            guard s.on(id), !del.isEmpty else { return nil }
            return Recommendation(id: id, title: title, detail: detail, symbol: symbol, tint: tint,
                                  reviewIDs: review.map(\.id), deleteIDs: del.map(\.id),
                                  saving: del.reduce(0) { $0 + $1.size })
        }

        var recs: [Recommendation] = []

        // Duplicates: same size and same capture time (or same name when there's no date).
        var groups: [String: [MediaItem]] = [:]
        for it in items where it.size > 0 {
            let key = "\(it.size)|" + (it.hasDate ? String(Int(it.date.timeIntervalSinceReferenceDate)) : it.name.lowercased())
            groups[key, default: []].append(it)
        }
        var dupAll: [MediaItem] = [], dupExtra: [MediaItem] = []
        for g in groups.values where g.count > 1 {
            // Copies already marked Delete can't be the one that's kept, or every copy could go.
            let staying = g.filter { choices[$0.id] != .delete }
            guard !staying.isEmpty else { continue }
            // Keep the best copy: a favorite, then one marked Keep, then one stored on this Mac.
            func score(_ m: MediaItem) -> Int {
                (m.favorite ? 4 : 0) + (choices[m.id] == .keep ? 2 : 0) + (m.onMac == true ? 1 : 0)
            }
            let keep = staying.max { score($0) < score($1) }!
            dupAll += g
            dupExtra += g.filter { $0.id != keep.id && canSuggest($0) }
        }
        if let r = make("dupes", "Duplicates",
                        "Copies with the same size and capture time. Marking keeps one of each (a favorite, if any).",
                        "square.on.square", .purple, review: dupAll, delete: dupExtra) { recs.append(r) }

        let bigVideos = pool.filter { $0.isVideo && $0.size >= Int64(s.bigVideoMB) * mb }
        if let r = make("bigvideos", "Big videos",
                        "Videos over \(s.bigVideoMB) MB. Watch them in the preview, then delete the ones you don't need or export them to a drive first.",
                        "film.stack", .blue, review: bigVideos) { recs.append(r) }

        let yearsAgo = cal.date(byAdding: .year, value: -s.oldVideoYears, to: now) ?? now
        let oldVideos = pool.filter { $0.isVideo && $0.hasDate && $0.date < yearsAgo && $0.size >= Int64(s.oldVideoMB) * mb }
        if let r = make("oldvideos", "Old videos",
                        "Videos over \(s.oldVideoMB) MB from more than \(s.oldVideoYears) \(s.oldVideoYears == 1 ? "year" : "years") ago. Good candidates to export to an external drive and remove.",
                        "clock.arrow.circlepath", .indigo, review: oldVideos) { recs.append(r) }

        let slowmo = pool.filter { $0.kind == "Slo-mo" || $0.kind == "Time-lapse" }
        if let r = make("slowmo", "Slo-mo and time-lapse",
                        "Recorded at high frame rates, so they get large quickly. Keep the best ones.",
                        "speedometer", .teal, review: slowmo) { recs.append(r) }

        let daysAgo = cal.date(byAdding: .day, value: -s.screenshotDays, to: now) ?? now
        let shots = pool.filter { $0.kind == "Screenshot" && (!$0.hasDate || $0.date < daysAgo) }
        if let r = make("screenshots", "Old screenshots",
                        "Screenshots older than \(s.screenshotDays) days are rarely needed again.",
                        "camera.viewfinder", .orange, review: shots) { recs.append(r) }

        let bigPhotos = pool.filter { !$0.isVideo && $0.size >= Int64(s.bigPhotoMB) * mb }
        if let r = make("bigphotos", "Very large photos",
                        "Photos over \(s.bigPhotoMB) MB, usually RAW, ProRAW or panoramas. Keep the ones you'll edit.",
                        "photo.badge.exclamationmark", .pink, review: bigPhotos) { recs.append(r) }

        // Media saved from chat apps: mostly forwards, memes and copies of other people's photos.
        let chat = pool.filter(\.fromChat)
        if !chat.isEmpty {
            var perApp: [String: Int64] = [:]
            for it in chat { perApp[it.source, default: 0] += it.size }
            let top = perApp.sorted { $0.value > $1.value }.prefix(3)
                .map { "\($0.key) \(formatBytes($0.value))" }.joined(separator: ", ")
            if let r = make("chat", "Saved from chat apps",
                            "Photos and videos saved from WhatsApp, Messages and other chats (\(top)). Many are forwards or copies of someone else's photos.",
                            "bubble.left.and.bubble.right", .green, review: chat) { recs.append(r) }
        }

        let clips = pool.filter { $0.isVideo && $0.duration > 0 && $0.duration < Double(s.clipSeconds) }
        if let r = make("clips", "Accidental clips",
                        "Videos shorter than \(s.clipSeconds) seconds are often recorded by mistake.",
                        "stopwatch", .gray, review: clips) { recs.append(r) }

        recs.sort { $0.saving > $1.saving }

        // Items already marked Delete come first: they only need the final step.
        let marked = items.filter { choices[$0.id] == .delete }
        if !marked.isEmpty {
            recs.insert(Recommendation(id: "marked", title: "Already marked Delete",
                                       detail: "You've chosen these. Delete them in Photos to free the space.",
                                       symbol: "trash", tint: .red,
                                       reviewIDs: marked.map(\.id), deleteIDs: marked.map(\.id),
                                       saving: marked.reduce(0) { $0 + $1.size }, isMarked: true), at: 0)
        }
        return recs
    }

    /// Total if every recommendation were followed, counting each item once.
    func combinedSaving(_ recs: [Recommendation]) -> (count: Int, size: Int64) {
        let ids = Set(recs.flatMap(\.deleteIDs))
        let size = items.reduce(Int64(0)) { ids.contains($1.id) ? $0 + $1.size : $0 }
        return (ids.count, size)
    }

    /// Shows only these items in the table, clearing other filters.
    func review(_ rec: Recommendation) {
        resetFilters()
        reviewFilter = ReviewFilter(title: rec.title, ids: Set(rec.reviewIDs))
        selection = []
    }

    /// Marks the recommendation's items Delete, leaving anything you already decided alone.
    func markDelete(_ rec: Recommendation) {
        set(.delete, Set(undecided(rec)))
    }

    func undecided(_ rec: Recommendation) -> [String] {
        rec.deleteIDs.filter { choices[$0] == nil }
    }
}

struct ReviewFilter: Equatable {
    let title: String
    let ids: Set<String>
}

// MARK: - Save Space page

struct SaveSpaceView: View {
    @Environment(Store.self) private var store
    var onDeleteMarked: () -> Void = {}

    var body: some View {
        let recs = store.insights?.recs ?? []
        let all = (count: store.insights?.count ?? 0, size: store.insights?.size ?? 0)
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if store.insights == nil {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("Looking for ways to save space…").foregroundStyle(.secondary)
                    }
                    .padding(.top, 40)
                    .frame(maxWidth: .infinity)
                } else {
                hero(all: all)
                if recs.isEmpty {
                    Label("No duplicates, big videos or other easy wins were found.", systemImage: "checkmark.seal")
                        .foregroundStyle(.secondary)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 340), spacing: 14, alignment: .top)],
                              alignment: .leading, spacing: 14) {
                        ForEach(recs) { card($0) }
                    }
                }
                VideoGroupsSection(store: store) { store.sidebar = .all }
                }
                Text("Favorites and items you marked Keep are never suggested. Marking doesn't delete anything: deleting happens in Photos, and items stay in Recently Deleted for 30 days before the space is freed, in iCloud too.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(28)
            .frame(maxWidth: 1100, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .onAppear { store.wantInsights(true) }
        .onDisappear { store.wantInsights(false) }
    }

    private func hero(all: (count: Int, size: Int64)) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Save Space").font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary)
                .textCase(.uppercase)
            if all.count > 0 {
                Text("Free up to \(formatBytes(all.size))")
                    .font(.system(size: 34, weight: .bold, design: .rounded))
                    .monospacedDigit()
                Text("by following every suggestion below: \(itemCount(all.count)), \(percent(all.size)) of your library. Suggestions overlap, so each item is counted once.")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("You're all set").font(.system(size: 34, weight: .bold, design: .rounded))
            }
        }
    }

    private func card(_ r: Recommendation) -> some View {
        let open = store.undecided(r).count
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                Image(systemName: r.symbol)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(r.tint.gradient, in: RoundedRectangle(cornerRadius: 9))
                Spacer()
                VStack(alignment: .trailing, spacing: 1) {
                    Text(formatBytes(r.saving))
                        .font(.system(size: 20, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                    Text("\(itemCount(r.deleteIDs.count)) · \(percent(r.saving))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Text(r.title).font(.headline)
            Text(r.detail).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                Button("Review") { store.review(r) }
                if r.isMarked {
                    Button("Delete in Photos…", role: .destructive) { onDeleteMarked() }
                } else if open > 0 {
                    Button(r.id == "dupes" ? "Mark \(open.formatted()) Extra Copies" : "Mark \(open.formatted()) Delete") {
                        withAnimation(.snappy) { store.markDelete(r) }
                    }
                } else {
                    Label("All marked", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .font(.callout)
                }
            }
            .controlSize(.regular)
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 190, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.primary.opacity(0.035)))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.primary.opacity(0.07)))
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

// MARK: - Biggest groups of videos

enum GroupBy: String, CaseIterable, Identifiable {
    case place = "Place", month = "Month", day = "Day", person = "Person"
    var id: String { rawValue }
}

/// Videos that share a place or a time, and what removing them all would free.
struct VideoGroup: Identifiable {
    let id: String
    let title: String
    let detail: String
    let ids: [String]
    let size: Int64
}

extension Store {
    /// The biggest groups of videos by town, month or day. Favorites and items marked Keep are left out.
    func videoGroups(_ by: GroupBy, limit: Int = 6) -> [VideoGroup] {
        Store.buildVideoGroups(items: items, choices: choices, by: by, limit: limit, minMB: suggest.groupMinMB)
    }

    nonisolated static func buildVideoGroups(items: [MediaItem], choices: [String: Choice], by: GroupBy,
                                             limit: Int = 6, minMB: Int = 100) -> [VideoGroup] {
        let pool = items.filter { $0.isVideo && !$0.favorite && choices[$0.id] != .keep }
        let cal = Calendar.current
        var groups: [String: [MediaItem]] = [:]
        var personOf: [String: String] = [:]   // group key → person (a video can be in several)
        for it in pool {
            var keys: [String] = []
            switch by {
            case .place: if it.hasPlaceName { keys = [Store.placePaths(it).2] }
            case .month: if it.hasDate { keys = [cal.dateComponents([.year, .month], from: it.date).description] }
            case .day: if it.hasDate { keys = [cal.startOfDay(for: it.date).timeIntervalSinceReferenceDate.description] }
            case .person:
                keys = it.people.map { "p:" + $0 }
                for (k, n) in zip(keys, it.people) { personOf[k] = n }
            }
            for key in keys { groups[key, default: []].append(it) }
        }
        let minSize = Int64(minMB) * 1_000_000
        let top = groups
            .map { (key: $0.key, list: $0.value, size: $0.value.reduce(Int64(0)) { $0 + $1.size }) }
            .filter { $0.size >= minSize }
            .sorted { $0.size > $1.size }
            .prefix(limit)

        func topPlace(_ list: [MediaItem]) -> String? {
            let counts = Dictionary(grouping: list.filter(\.hasPlaceName), by: { m in
                [m.town, m.state].filter { !$0.isEmpty }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
                    .joined(separator: ", ")
            })
            return counts.max { $0.value.count < $1.value.count }?.key
        }
        func span(_ list: [MediaItem]) -> String? {
            let dates = list.filter(\.hasDate).map(\.date)
            guard let a = dates.min(), let b = dates.max() else { return nil }
            let f = Date.FormatStyle().month(.abbreviated).year()
            let x = a.formatted(f), y = b.formatted(f)
            return x == y ? x : "\(x) – \(y)"
        }

        return top.map { key, list, size in
            let first = list[0]
            let length = list.reduce(0) { $0 + $1.duration }
            var bits = ["\(list.count.formatted()) \(list.count == 1 ? "video" : "videos")", formatDuration(length) + " long"]
            let title: String
            switch by {
            case .place:
                title = first.placeText
                if let s = span(list) { bits.append(s) }
            case .month:
                title = first.date.formatted(.dateTime.month(.wide).year())
                if let p = topPlace(list) { bits.append("mostly " + p) }
            case .day:
                title = first.date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().year())
                if let p = topPlace(list) { bits.append(p) }
            case .person:
                title = "Videos of " + (personOf[key] ?? "someone")
                if let s = span(list) { bits.append(s) }
            }
            return VideoGroup(id: by.rawValue + title, title: title, detail: bits.joined(separator: " · "),
                              ids: list.map(\.id), size: size)
        }
    }

    func review(_ g: VideoGroup) {
        resetFilters()
        reviewFilter = ReviewFilter(title: g.title.hasPrefix("Videos") ? g.title : "Videos · \(g.title)", ids: Set(g.ids))
        selection = []
    }
}

struct VideoGroupsSection: View {
    let store: Store
    var onReview: () -> Void
    @State private var by = GroupBy.place

    var body: some View {
        let groups = store.insights?.groups[by] ?? []
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Biggest Groups of Videos").font(.title3.weight(.semibold))
                    Text(by == .person
                 ? "Videos each person you named in Photos appears in. A video with two people counts for both."
                 : "Where and when your videos take the most space. Removing a whole group, or exporting it to a drive first, frees this much.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Picker("Group by", selection: $by) {
                    ForEach(GroupBy.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            if groups.isEmpty {
                Text(by == .place ? "No place has more than \(store.suggest.groupMinMB) MB of videos with a place name."
                     : by == .person ? "No named person appears in more than \(store.suggest.groupMinMB) MB of videos."
                     : "No \(by.rawValue.lowercased()) has more than \(store.suggest.groupMinMB) MB of videos.")
                    .foregroundStyle(.secondary).padding(.vertical, 6)
            }
            let biggest = groups.first?.size ?? 1
            ForEach(Array(groups.enumerated()), id: \.element.id) { i, g in
                if i > 0 { Divider() }
                row(g, biggest: biggest)
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.primary.opacity(0.035)))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.primary.opacity(0.07)))
    }

    private func row(_ g: VideoGroup, biggest: Int64) -> some View {
        let open = g.ids.filter { store.choices[$0] == nil }
        return HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(g.title).font(.body.weight(.medium)).lineLimit(1)
                Text(g.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                GeometryReader { geo in
                    Capsule().fill(.tint.opacity(0.7))
                        .frame(width: max(3, geo.size.width * CGFloat(Double(g.size) / Double(max(biggest, 1)))))
                }
                .frame(height: 4)
            }
            Spacer(minLength: 8)
            Text(formatBytes(g.size)).font(.body.weight(.semibold)).monospacedDigit()
            Button("Review") {
                store.review(g)
                onReview()
            }
            Button("Mark \(open.count.formatted()) Delete") { store.set(.delete, Set(open)) }
                .disabled(open.isEmpty)
        }
        .controlSize(.small)
    }
}
