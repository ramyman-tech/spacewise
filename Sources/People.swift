import SwiftUI

/// How many items (and how much space) one person appears in.
struct PersonStat: Identifiable, Hashable {
    let name: String
    var count = 0
    var size: Int64 = 0
    var videoCount = 0
    var videoSize: Int64 = 0
    var id: String { name }

    mutating func add(_ it: MediaItem) {
        count += 1
        size += it.size
        if it.isVideo { videoCount += 1; videoSize += it.size }
    }
}

extension Store {
    func togglePerson(_ name: String) {
        if peopleFilter.contains(name) { peopleFilter.remove(name) } else { peopleFilter.insert(name) }
    }

    /// "Anyone", "Sam", "Sam and Alex", "Sam + 3 more".
    var peopleSummary: String {
        let names = peopleFilter.map { $0 == Store.noPerson ? "No one named" : $0 }.sorted()
        switch names.count {
        case 0: return "Anyone"
        case 1: return names[0]
        case 2: return names.joined(separator: peopleMatchAll ? " and " : " or ")
        default: return "\(names[0]) + \(names.count - 1) more"
        }
    }
}

struct PeoplePicker: View {
    let store: Store
    @State private var search = ""

    var body: some View {
        @Bindable var store = store
        let q = search.trimmingCharacters(in: .whitespaces)
        let list = store.summary.people.filter { q.isEmpty || $0.name.localizedCaseInsensitiveContains(q) }
        VStack(spacing: 0) {
            HStack {
                TextField("Search people", text: $search)
                    .textFieldStyle(.roundedBorder)
                Button("Clear") { store.peopleFilter = [] }
                    .disabled(store.peopleFilter.isEmpty)
            }
            .padding(10)
            Picker("", selection: $store.peopleMatchAll) {
                Text("Any of them").tag(false)
                Text("All of them together").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 10)
            .padding(.bottom, 8)
            .help("Any: items with at least one checked person. All: items where every checked person appears.")
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(list) { p in
                        row(p.name, label: p.name, count: p.count, size: p.size)
                    }
                    if list.isEmpty {
                        Text("No one matches “\(search)”").foregroundStyle(.secondary).padding(10)
                    }
                    if q.isEmpty && store.summary.noPersonCount > 0 {
                        Divider().padding(.vertical, 4)
                        row(Store.noPerson, label: "No named people", count: store.summary.noPersonCount,
                            size: store.summary.noPersonSize)
                    }
                }
                .padding(.vertical, 6)
            }
            Divider()
            Text(store.peopleFilter.isEmpty ? "Nothing checked: everyone is shown. Only people you named in Photos are listed."
                 : "\(store.visible.count.formatted()) items shown · \(formatBytes(store.visible.reduce(0) { $0 + $1.size }))")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
        }
    }

    private func row(_ key: String, label: String, count: Int, size: Int64) -> some View {
        let on = store.peopleFilter.contains(key)
        return Button { store.togglePerson(key) } label: {
            HStack(spacing: 8) {
                Image(systemName: on ? "checkmark.square.fill" : "square")
                    .foregroundStyle(on ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    .font(.system(size: 14))
                Text(label).lineLimit(1)
                Spacer(minLength: 8)
                Text(count.formatted()).foregroundStyle(.secondary).monospacedDigit()
                Text(formatBytes(size)).foregroundStyle(.tertiary).monospacedDigit()
                    .frame(width: 72, alignment: .trailing)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 10)
        .padding(.vertical, 3)
    }
}
