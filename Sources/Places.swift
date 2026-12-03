import SwiftUI

/// One country, state or town in the location filter.
struct PlaceNode: Identifiable, Hashable {
    let id: String          // path: country, country␟state, country␟state␟town
    let name: String
    let level: Int          // 0 country, 1 state, 2 town
    var count = 0
    var size: Int64 = 0
    var children: [String] = []

    var label: String {
        if !name.isEmpty { return name }
        return level == 0 ? "Unknown country" : "Elsewhere"
    }
}

enum CheckState { case on, mixed, off }

extension Store {
    nonisolated static let placeSep = "\u{1F}"

    nonisolated static func placePaths(_ it: MediaItem) -> (String, String, String) {
        let c = it.country, s = c + placeSep + it.state
        return (c, s, s + placeSep + it.town)
    }

    /// Builds the country → state → town tree, biggest first at each level.
    static func buildPlaceTree(_ items: [MediaItem]) -> (roots: [String], index: [String: PlaceNode]) {
        var index: [String: PlaceNode] = [:]
        var roots: [String] = []
        for it in items where it.hasPlaceName {
            let (c, s, t) = placePaths(it)
            for (path, name, level, parent) in [(c, it.country, 0, nil as String?), (s, it.state, 1, c), (t, it.town, 2, s)] {
                if index[path] == nil {
                    index[path] = PlaceNode(id: path, name: name, level: level)
                    if let parent { index[parent]?.children.append(path) } else { roots.append(path) }
                }
                index[path]!.count += 1
                index[path]!.size += it.size
            }
        }
        let snapshot = index
        func order(_ a: String, _ b: String) -> Bool {
            let x = snapshot[a]!, y = snapshot[b]!
            return x.count != y.count ? x.count > y.count : x.label.localizedStandardCompare(y.label) == .orderedAscending
        }
        for key in snapshot.keys { index[key]!.children.sort(by: order) }
        return (roots.sorted(by: order), index)
    }

    private func ancestors(_ path: String) -> [String] {
        let parts = path.components(separatedBy: Store.placeSep)
        return (1..<max(parts.count, 1)).map { parts.prefix($0).joined(separator: Store.placeSep) }
    }

    private func parent(_ path: String) -> String? { ancestors(path).last }

    func placeState(_ path: String) -> CheckState {
        if places.contains(path) || ancestors(path).contains(where: places.contains) { return .on }
        if places.contains(where: { $0.hasPrefix(path + Store.placeSep) }) { return .mixed }
        return .off
    }

    /// Checks or unchecks a place. Checking a country covers all its states and towns;
    /// unchecking one town inside a checked country keeps the rest checked.
    func togglePlace(_ path: String) {
        let index = summary.placeIndex
        var sel = places
        if path == Store.noPlace {
            if sel.contains(path) { sel.remove(path) } else { sel.insert(path) }
            places = sel
            return
        }
        if placeState(path) == .on {
            if sel.contains(path) {
                sel.remove(path)
            } else if let top = ancestors(path).first(where: sel.contains) {
                // Replace the checked ancestor with everything under it except this branch.
                sel.remove(top)
                func expand(_ node: String) {
                    for child in index[node]?.children ?? [] {
                        if child == path { continue }
                        if path.hasPrefix(child + Store.placeSep) { expand(child) } else { sel.insert(child) }
                    }
                }
                expand(top)
            }
        } else {
            sel = sel.filter { !$0.hasPrefix(path + Store.placeSep) }
            sel.insert(path)
            // When every child is checked, check the parent instead.
            var p = path
            while let up = parent(p), let kids = index[up]?.children, kids.allSatisfy(sel.contains) {
                sel.subtract(kids)
                sel.insert(up)
                p = up
            }
        }
        places = sel
    }

    /// "Any place", "Italy", "Denver, CO", "Parts of United States", "Italy + 2 more".
    var placeSummary: String {
        if places.isEmpty { return "Any place" }
        var byCountry: [String: [String]] = [:]
        for p in places { byCountry[p == Store.noPlace ? p : p.components(separatedBy: Store.placeSep)[0], default: []].append(p) }
        let index = summary.placeIndex
        let labels = byCountry.sorted { (index[$0.key]?.count ?? 0) > (index[$1.key]?.count ?? 0) }.map { country, keys -> String in
            if country == Store.noPlace { return "No place name" }
            let name = index[country]?.label ?? country
            if keys == [country] { return name }
            if keys.count == 1 {
                let parts = keys[0].components(separatedBy: Store.placeSep).filter { !$0.isEmpty }
                var seen: [String] = []
                for p in parts.reversed() where !seen.contains(p) { seen.append(p) }
                return seen.prefix(2).joined(separator: ", ")
            }
            return "Parts of \(name)"
        }
        var text = labels.count <= 2 ? labels.joined(separator: ", ") : "\(labels[0]) + \(labels.count - 1) more"
        if text.count > 32 { text = String(text.prefix(31)) + "…" }
        return text
    }
}

// MARK: - Filter button and tree

struct PlacePicker: View {
    let store: Store
    @State private var expanded = Set<String>()
    @State private var search = ""

    private struct Row: Identifiable { let id: String; let node: PlaceNode }

    private var rows: [Row] {
        let index = store.summary.placeIndex
        let q = search.trimmingCharacters(in: .whitespaces)
        var show: Set<String>?
        if !q.isEmpty {
            var s = Set<String>()
            for (path, node) in index where node.label.localizedCaseInsensitiveContains(q) {
                s.insert(path)
                var parts = path.components(separatedBy: Store.placeSep)
                while parts.count > 1 { parts.removeLast(); s.insert(parts.joined(separator: Store.placeSep)) }
            }
            show = s
        }
        var out: [Row] = []
        func add(_ path: String) {
            guard let node = index[path] else { return }
            if let show, !show.contains(path) { return }
            out.append(Row(id: path, node: node))
            let open = show != nil ? node.children.contains(where: { show!.contains($0) }) : expanded.contains(path)
            if open { node.children.forEach(add) }
        }
        store.summary.placeRoots.forEach(add)
        return out
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                TextField("Search countries, states, towns", text: $search)
                    .textFieldStyle(.roundedBorder)
                Button("Clear") { store.places = [] }
                    .disabled(store.places.isEmpty)
            }
            .padding(10)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(rows) { row in line(row.node) }
                    if search.isEmpty && store.summary.noPlaceCount > 0 {
                        Divider().padding(.vertical, 4)
                        checkRow(path: Store.noPlace, label: "No place name", level: 0, hasKids: false,
                                 count: store.summary.noPlaceCount, size: store.summary.noPlaceSize)
                    }
                }
                .padding(.vertical, 6)
            }
            Divider()
            HStack(spacing: 8) {
                Text(footer)
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(2)
                Spacer(minLength: 0)
                if store.geocoding {
                    ProgressView().controlSize(.small)
                    Button("Stop") { store.stopLookingUpPlaces() }.controlSize(.small)
                } else if store.summary.pendingLookups > 0 {
                    Button("Look Up \(store.summary.pendingLookups.formatted()) More") { store.lookUpPlaces() }
                        .controlSize(.small)
                        .help("Some items only have map coordinates. This asks Apple Maps for their town, state and country, and remembers the answers.")
                }
            }
            .padding(10)
        }
    }

    private var footer: String {
        if store.places.isEmpty { return "Nothing checked: every place is shown." }
        return "\(store.visible.count.formatted()) items shown · \(formatBytes(store.visible.reduce(0) { $0 + $1.size }))"
    }

    private func line(_ n: PlaceNode) -> some View {
        checkRow(path: n.id, label: n.label, level: n.level, hasKids: !n.children.isEmpty, count: n.count, size: n.size)
    }

    private func checkRow(path: String, label: String, level: Int, hasKids: Bool, count: Int, size: Int64) -> some View {
        let state = store.placeState(path)
        let isOpen = expanded.contains(path) || !search.isEmpty
        return HStack(spacing: 6) {
            Spacer().frame(width: CGFloat(level) * 18)
            Button {
                if expanded.contains(path) { expanded.remove(path) } else { expanded.insert(path) }
            } label: {
                Image(systemName: "chevron.right")
                    .rotationEffect(.degrees(isOpen && hasKids ? 90 : 0))
                    .frame(width: 14)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .opacity(hasKids ? 1 : 0)
            .disabled(!hasKids || !search.isEmpty)
            Button { store.togglePlace(path) } label: {
                HStack(spacing: 6) {
                    Image(systemName: state == .on ? "checkmark.square.fill" : state == .mixed ? "minus.square.fill" : "square")
                        .foregroundStyle(state == .off ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
                        .font(.system(size: 14))
                    Text(label).lineLimit(1).fontWeight(level == 0 ? .medium : .regular)
                    Spacer(minLength: 8)
                    Text(count.formatted()).foregroundStyle(.secondary).monospacedDigit()
                    Text(formatBytes(size)).foregroundStyle(.tertiary).monospacedDigit()
                        .frame(width: 72, alignment: .trailing)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 3)
    }
}
