import Photos
import SwiftUI

/// Spacewise → Settings (⌘,), also the gear button in the toolbar.
struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings().frame(height: 470).tabItem { Label("General", systemImage: "gearshape") }
            AppearanceSettings().frame(height: 470).tabItem { Label("Appearance", systemImage: "paintbrush") }
            SuggestionSettingsView().frame(height: 640).tabItem { Label("Suggestions", systemImage: "sparkles") }
            PrivacySettings().frame(height: 620).tabItem { Label("Privacy & Data", systemImage: "hand.raised") }
        }
        .frame(width: 560)
    }
}

// MARK: - General

struct GeneralSettings: View {
    @Environment(Store.self) private var store

    var body: some View {
        @Bindable var store = store
        Form {
            Section("Library") {
                if let url = store.lastSource {
                    LabeledContent("Current") {
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(Store.recentTitle(url))
                            if !store.items.isEmpty {
                                Text("\(store.items.count.formatted()) items · \(formatBytes(store.summary.total))")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    LabeledContent("Location") {
                        Text(url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                            .font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                            .textSelection(.enabled)
                    }
                }
                HStack {
                    Button("Open Another Library…") { chooseSource(store) }
                    if let url = store.lastSource, store.items.isEmpty {
                        Button("Open “\(Store.recentTitle(url))”") { store.open(url, fromRecent: true) }
                    }
                }
                Toggle("Reopen the last library when the app starts", isOn: $store.reopenAtLaunch)
            }

            Section {
                if store.recents.isEmpty {
                    Text("No recent libraries.").foregroundStyle(.secondary)
                }
                ForEach(store.recents, id: \.self) { url in
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(Store.recentTitle(url))
                            Text(url.deletingLastPathComponent().path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                                .font(.caption).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle)
                        }
                        Spacer()
                        Button("Remove") { store.forget(url) }
                            .buttonStyle(.borderless)
                    }
                }
            } header: {
                Text("Recent Libraries")
            } footer: {
                HStack {
                    Spacer()
                    Button("Clear List") { store.clearRecents() }.disabled(store.recents.isEmpty)
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Appearance

struct AppearanceSettings: View {
    @Environment(Store.self) private var store

    var body: some View {
        @Bindable var store = store
        Form {
            Section {
                Picker("Appearance", selection: $store.appearance) {
                    ForEach(AppAppearance.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
            } footer: {
                Text(store.appearance == .system
                     ? "Follows your Mac: light or dark as set in System Settings → Appearance."
                     : "Always \(store.appearance.rawValue.lowercased()), whatever your Mac is set to.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Picker("Layout", selection: Binding(get: { store.classicLayout }, set: { store.useClassicLayout($0) })) {
                    Text("New").tag(false)
                    Text("Classic").tag(true)
                }
                .pickerStyle(.segmented)
            } footer: {
                Text(store.classicLayout
                     ? "Classic: stat tiles and filter menus above the list, Save Space in a separate window."
                     : "New: a sidebar for kinds, decisions and sources, filter chips, and Save Space as a page.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("List") {
                Picker("Thumbnails", selection: $store.thumbSize) {
                    ForEach(ThumbSize.allCases) { Text($0.rawValue).tag($0) }
                }
                Toggle("Show the preview panel", isOn: $store.showPreview)
                LabeledContent("Columns") {
                    Button("Reset Columns") { store.resetColumns() }
                }
                Text("Right-click a column header in the list to show or hide columns.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Suggestions

struct SuggestionSettingsView: View {
    @Environment(Store.self) private var store

    var body: some View {
        @Bindable var store = store
        Form {
            Section {
                ForEach(SuggestionSettings.rules, id: \.id) { rule in
                    Toggle(rule.title, isOn: Binding(
                        get: { store.suggest.on(rule.id) },
                        set: { on in if on { store.suggest.off.remove(rule.id) } else { store.suggest.off.insert(rule.id) } }))
                }
            } header: {
                Text("Show These Suggestions")
            } footer: {
                Text("Favorites and items you marked Keep are never suggested.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Thresholds") {
                NumberRow("Big videos: larger than", value: $store.suggest.bigVideoMB, unit: "MB", range: 50...5000, step: 50)
                    .disabled(!store.suggest.on("bigvideos"))
                NumberRow("Old videos: older than", value: $store.suggest.oldVideoYears, unit: store.suggest.oldVideoYears == 1 ? "year" : "years", range: 1...20)
                    .disabled(!store.suggest.on("oldvideos"))
                NumberRow("Old videos: larger than", value: $store.suggest.oldVideoMB, unit: "MB", range: 10...5000, step: 10)
                    .disabled(!store.suggest.on("oldvideos"))
                NumberRow("Old screenshots: older than", value: $store.suggest.screenshotDays, unit: "days", range: 1...3650, step: 5)
                    .disabled(!store.suggest.on("screenshots"))
                NumberRow("Very large photos: larger than", value: $store.suggest.bigPhotoMB, unit: "MB", range: 5...500, step: 5)
                    .disabled(!store.suggest.on("bigphotos"))
                NumberRow("Accidental clips: shorter than", value: $store.suggest.clipSeconds, unit: "seconds", range: 1...30)
                    .disabled(!store.suggest.on("clips"))
                NumberRow("Video groups: at least", value: $store.suggest.groupMinMB, unit: "MB", range: 10...10000, step: 50)
            }

            Section {
                HStack {
                    Spacer()
                    Button("Restore Defaults") { store.suggest = SuggestionSettings() }
                        .disabled(store.suggest == SuggestionSettings())
                }
            }
        }
        .formStyle(.grouped)
    }
}

/// A number with a stepper and a unit, typed or stepped.
private struct NumberRow: View {
    let title: String
    @Binding var value: Int
    let unit: String
    let range: ClosedRange<Int>
    var step = 1

    init(_ title: String, value: Binding<Int>, unit: String, range: ClosedRange<Int>, step: Int = 1) {
        self.title = title
        _value = value
        self.unit = unit
        self.range = range
        self.step = step
    }

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 6) {
                TextField("", value: Binding(get: { value }, set: { value = min(max($0, range.lowerBound), range.upperBound) }),
                          format: .number)
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .frame(width: 64)
                Stepper("", value: $value, in: range, step: step).labelsHidden()
                Text(unit).foregroundStyle(.secondary).frame(width: 56, alignment: .leading)
            }
        }
    }
}

// MARK: - Privacy & Data

struct PrivacySettings: View {
    @Environment(Store.self) private var store
    @State private var photosStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    @State private var confirmClear = false

    var body: some View {
        Form {
            Section {
                LabeledContent("Photos access") {
                    HStack(spacing: 8) {
                        Label(statusText, systemImage: statusSymbol)
                            .foregroundStyle(statusColor)
                        if photosStatus == .notDetermined {
                            Button("Allow…") {
                                Task {
                                    photosStatus = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
                                }
                            }
                        } else {
                            Button("Open Settings") { openPrivacy("Privacy_Photos") }
                        }
                    }
                }
                LabeledContent("Full Disk Access") {
                    Button("Open Settings") { openPrivacy("Privacy_AllFiles") }
                }
            } header: {
                Text("Access")
            } footer: {
                Text("Photos access is used for previews, thumbnails, albums, export and delete. Full Disk Access lets the app open your Photos library directly instead of a copied database. Reading the library never changes it.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                LabeledContent("Saved place names") {
                    HStack(spacing: 8) {
                        Text(store.savedPlaceCount.formatted()).foregroundStyle(.secondary).monospacedDigit()
                        Button("Clear") { store.clearPlaceCache() }
                            .disabled(store.savedPlaceCount == 0 && !store.geocoding)
                    }
                }
            } header: {
                Text("Places")
            } footer: {
                Text("Items with only map coordinates can be named with Apple Maps (Location → Look Up). Answers are kept on this Mac so they're only asked once. Names already shown stay until the library is reopened.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                LabeledContent("Download") { Text(summary(.download)).foregroundStyle(.secondary).monospacedDigit() }
                LabeledContent("Keep") { Text(summary(.keep)).foregroundStyle(.secondary).monospacedDigit() }
                LabeledContent("Delete") { Text(summary(.delete)).foregroundStyle(.secondary).monospacedDigit() }
                HStack {
                    Button("Export List as CSV…") { chooseCSV(store) }.disabled(store.items.isEmpty)
                    Spacer()
                    Button("Clear All Choices…", role: .destructive) { confirmClear = true }
                        .disabled(store.choices.isEmpty)
                }
            } header: {
                Text("Your Choices")
            } footer: {
                Text("Choices are saved on this Mac only. Clearing them doesn't change anything in Photos.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Clear every Download, Keep and Delete choice?", isPresented: $confirmClear) {
            Button("Clear All Choices", role: .destructive) { store.clearChoices() }
        } message: {
            Text("To get them back, choose Edit → Undo in the main window.")
        }
        .onAppear { photosStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite) }
    }

    private func summary(_ c: Choice) -> String {
        let n = store.markedCount(c)
        return n == 0 ? "None" : "\(n.formatted()) · \(formatBytes(store.markedSize(c)))"
    }

    private var statusText: String {
        switch photosStatus {
        case .authorized: return "Allowed"
        case .limited: return "Limited"
        case .denied, .restricted: return "Not allowed"
        default: return "Not asked yet"
        }
    }

    private var statusSymbol: String {
        switch photosStatus {
        case .authorized: return "checkmark.circle.fill"
        case .limited: return "exclamationmark.circle.fill"
        case .denied, .restricted: return "xmark.circle.fill"
        default: return "questionmark.circle"
        }
    }

    private var statusColor: Color {
        switch photosStatus {
        case .authorized: return .green
        case .limited: return .orange
        case .denied, .restricted: return .red
        default: return .secondary
        }
    }

    private func openPrivacy(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }
}
