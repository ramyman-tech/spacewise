import Foundation

/// Everything the list filter needs, copied so filtering can run off the main thread.
struct FilterSpec: Equatable, Sendable {
    enum SortKey: Sendable { case name, kind, size, duration, date, source, stored, place, people }

    var query = ""
    var kinds = Set<String>()     // empty = any kind
    var sources = Set<String>()   // empty = any app
    var whereFilter = WhereFilter.any
    var choiceFilter = ChoiceFilter.any
    var hideFavorites = false
    var places = Set<String>()
    var people = Set<String>()
    var peopleMatchAll = false
    var review: Set<String>? = nil
    var dateRange: Range<Date>? = nil
    var sortKey = SortKey.size
    var ascending = false

    // Constants copied in, so this file never touches main-actor state.
    var placeSep = "\u{1F}"
    var noPlace = "\u{1}none"
    var noPerson = "\u{1}nobody"

    func matches(_ it: MediaItem, choice c: Choice?) -> Bool {
        if let review, !review.contains(it.id) { return false }
        if !kinds.isEmpty && !kinds.contains(it.kind) { return false }
        if !sources.isEmpty && !sources.contains(it.source) { return false }
        switch whereFilter {
        case .any: break
        case .mac: if it.onMac != true { return false }
        case .cloud: if it.onMac != false { return false }
        }
        if hideFavorites && it.favorite { return false }
        switch choiceFilter {
        case .any: break
        case .none: if c != nil { return false }
        case .download: if c != .download { return false }
        case .keep: if c != .keep { return false }
        case .delete: if c != .delete { return false }
        }
        if let dateRange, !it.hasDate || !dateRange.contains(it.date) { return false }
        if !places.isEmpty {
            if !it.hasPlaceName {
                if !places.contains(noPlace) { return false }
            } else {
                let c = it.country, s = c + placeSep + it.state
                if !places.contains(c) && !places.contains(s) && !places.contains(s + placeSep + it.town) { return false }
            }
        }
        if !people.isEmpty {
            if it.people.isEmpty {
                if !people.contains(noPerson) { return false }
            } else {
                let names = people.subtracting([noPerson])
                if names.isEmpty { return false }
                if peopleMatchAll ? !names.isSubset(of: it.people) : names.isDisjoint(with: it.people) { return false }
            }
        }
        if !query.isEmpty && !it.name.localizedCaseInsensitiveContains(query)
            && !it.placeText.localizedCaseInsensitiveContains(query)
            && !it.source.localizedCaseInsensitiveContains(query)
            && !it.peopleText.localizedCaseInsensitiveContains(query) { return false }
        return true
    }

    private var textKey: ((MediaItem) -> String)? {
        switch sortKey {
        case .name: return { FilterSpec.sortKey($0.name) }
        case .source: return { FilterSpec.sortKey($0.source) }
        case .place: return { FilterSpec.sortKey($0.placeSort) }
        case .people: return { $0.people.isEmpty ? "\u{FFFF}" : FilterSpec.sortKey($0.peopleText) }
        default: return nil
        }
    }

    /// Lowercased, with each run of digits padded to 12 places so numbers sort by value.
    static func sortKey(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.utf8.count + 8)
        var digits = ""
        func flush() {
            if !digits.isEmpty {
                out += String(repeating: "0", count: max(0, 12 - digits.count)) + digits
                digits = ""
            }
        }
        for ch in s.lowercased() {
            if ch.isASCII && ch.isNumber { digits.append(ch) } else { flush(); out.append(ch) }
        }
        flush()
        return out
    }

    /// Filters and sorts. Plain comparisons are used: much faster than KeyPathComparator on 100k+ rows.
    func apply(_ items: [MediaItem], choices: [String: Choice]) -> [MediaItem] {
        var out = items.filter { matches($0, choice: choices[$0.id]) }
        func text(_ a: String, _ b: String) -> ComparisonResult { a.compare(b, options: [.numeric, .caseInsensitive]) }
        let before: (MediaItem, MediaItem) -> Bool
        switch sortKey {
        case .size: before = { $0.size < $1.size }
        case .duration: before = { $0.duration != $1.duration ? $0.duration < $1.duration : $0.size < $1.size }
        case .date: before = { $0.date < $1.date }
        case .name: before = { text($0.name, $1.name) == .orderedAscending }
        case .kind: before = { $0.kind != $1.kind ? $0.kind < $1.kind : $0.size > $1.size }
        case .source: before = { $0.source != $1.source ? text($0.source, $1.source) == .orderedAscending : $0.size > $1.size }
        case .stored: before = { $0.whereText != $1.whereText ? $0.whereText < $1.whereText : $0.size > $1.size }
        case .place: before = { $0.placeSort != $1.placeSort ? text($0.placeSort, $1.placeSort) == .orderedAscending : $0.size > $1.size }
        case .people:
            // Items with no one named go last either way.
            before = { a, b in
                if a.people.isEmpty != b.people.isEmpty { return !a.people.isEmpty }
                return a.peopleText != b.peopleText ? text(a.peopleText, b.peopleText) == .orderedAscending : a.size > b.size
            }
        }
        // Text sorts compare precomputed keys: zero-padded numbers and lowercase,
        // so "IMG_9" comes before "IMG_10" without slow locale-aware comparisons.
        if let textKey = textKey {
            var keyed = out.map { (textKey($0), $0) }
            if ascending {
                keyed.sort { $0.0 != $1.0 ? $0.0 < $1.0 : $0.1.size > $1.1.size }
            } else {
                keyed.sort { $0.0 != $1.0 ? $0.0 > $1.0 : $0.1.size > $1.1.size }
            }
            return keyed.map(\.1)
        }
        if ascending { out.sort(by: before) } else { out.sort { before($1, $0) } }
        return out
    }
}

extension FilterSpec.SortKey {
    init?(_ keyPath: PartialKeyPath<MediaItem>) {
        switch keyPath {
        case \MediaItem.name: self = .name
        case \MediaItem.kind: self = .kind
        case \MediaItem.size: self = .size
        case \MediaItem.duration: self = .duration
        case \MediaItem.date: self = .date
        case \MediaItem.source: self = .source
        case \MediaItem.whereText: self = .stored
        case \MediaItem.placeSort: self = .place
        case \MediaItem.peopleText: self = .people
        default: return nil
        }
    }
}
