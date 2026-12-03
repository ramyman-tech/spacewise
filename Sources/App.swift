import AppKit
import SwiftUI

@main
enum Entry {
    static func main() {
        let args = CommandLine.arguments
        // Diagnostic: totals only (no names or message text) for the Messages page, written to a file.
        // Launch through `open -a … --args --messages-report <file>` so the app's own Full Disk Access applies.
        if let i = args.firstIndex(of: "--messages-report"), i + 1 < args.count {
            writeMessagesReport(to: args[i + 1])
            exit(0)
        }
        // Command-line check: PhotosBySize --dump <library or Photos.sqlite>
        if let i = args.firstIndex(of: "--dump"), i + 1 < args.count {
            do {
                let r = try LibraryReader.load(URL(fileURLWithPath: args[i + 1]))
                let total = r.items.reduce(Int64(0)) { $0 + $1.size }
                print("\(r.sourceName): \(r.items.count) items, \(formatBytes(total))")
                for it in r.items.prefix(25) {
                    print("\(formatBytes(it.size).padding(toLength: 10, withPad: " ", startingAt: 0)) \(it.kind.padding(toLength: 11, withPad: " ", startingAt: 0)) \(it.whereText.padding(toLength: 12, withPad: " ", startingAt: 0)) \(it.source.padding(toLength: 16, withPad: " ", startingAt: 0)) \(it.name.padding(toLength: 26, withPad: " ", startingAt: 0)) \(it.placeText)")
                }
                print("\nBy source:")
                var by: [String: (n: Int, size: Int64, chat: Bool)] = [:]
                for it in r.items {
                    let v = by[it.source] ?? (0, 0, it.fromChat)
                    by[it.source] = (v.n + 1, v.size + it.size, v.chat)
                }
                for (k, v) in by.sorted(by: { $0.value.size > $1.value.size }).prefix(20) {
                    print("\(formatBytes(v.size).padding(toLength: 10, withPad: " ", startingAt: 0)) \(String(v.n).padding(toLength: 7, withPad: " ", startingAt: 0)) \(k)\(v.chat ? "  (chat)" : "")")
                }
                let cams = Dictionary(grouping: r.items.filter { !$0.camera.isEmpty }, by: \.camera).mapValues(\.count)
                print("\nCameras: " + cams.sorted { $0.value > $1.value }.prefix(8).map { "\($0.key) \($0.value)" }.joined(separator: ", "))
                exit(0)
            } catch {
                print("error: \(error.localizedDescription)")
                if let hint = (error as? LocalizedError)?.recoverySuggestion { print(hint) }
                exit(1)
            }
        }
        PhotosBySizeApp.main()
    }
}

struct PhotosBySizeApp: App {
    @State private var store = Store()
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        Window("Spacewise", id: "main") {
            Group {
                if store.classicLayout { ClassicContentView() } else { ContentView() }
            }
                .environment(store)
                .onAppear {
                    store.applyAppearance()
                    let args = CommandLine.arguments
                    if let i = args.firstIndex(of: "--open"), i + 1 < args.count {
                        store.open(URL(fileURLWithPath: args[i + 1]))
                    } else if store.reopenAtLaunch, store.items.isEmpty, let last = store.lastSource {
                        store.open(last, fromRecent: true)
                    }
                }
        }
        .defaultSize(width: 1440, height: 860)
        .windowToolbarStyle(.unified(showsTitle: true))
        .commands { AppCommands(store: store) }

        Window("Messages in iCloud", id: "messages") {
            MessagesView()
                .environment(store)
                .frame(minWidth: 900, minHeight: 560)
        }
        .defaultSize(width: 1180, height: 760)

        Settings {
            SettingsView().environment(store)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

struct AppCommands: Commands {
    let store: Store
    @Environment(\.openWindow) private var openWindow
    @FocusedValue(\.confirmDelete) private var confirmDelete

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Open Library or Database…") { chooseSource(store) }
                .keyboardShortcut("o")
            Menu("Open Recent") { RecentMenuItems(store: store) }
                .disabled(store.recents.isEmpty)
            if let last = store.lastSource {
                Button("Reopen “\(Store.recentTitle(last))”") { store.open(last, fromRecent: true) }
                    .keyboardShortcut("o", modifiers: [.command, .shift])
            }
        }
        CommandGroup(after: .importExport) {
            Button("Export List as CSV…") { chooseCSV(store) }
                .disabled(store.items.isEmpty)
        }
        CommandGroup(before: .toolbar) {
            Picker("Appearance", selection: Binding(get: { store.appearance }, set: { store.appearance = $0 })) {
                ForEach(AppAppearance.allCases) { Text($0.rawValue).tag($0) }
            }
            Toggle("Use Classic Layout", isOn: Binding(get: { store.classicLayout }, set: { store.useClassicLayout($0) }))
                .keyboardShortcut("l", modifiers: [.command, .option])
            Divider()
            Button(store.showPreview ? "Hide Preview" : "Show Preview") { store.togglePreview() }
                .keyboardShortcut("i")
                .disabled(store.items.isEmpty)
            Button(store.thumbSize == .off ? "Show Thumbnails" : "Hide Thumbnails") { store.toggleThumbnails() }
                .keyboardShortcut("t")
                .disabled(store.items.isEmpty)
            Picker("Thumbnail Size", selection: Binding(get: { store.thumbSize }, set: { store.thumbSize = $0 })) {
                ForEach(ThumbSize.allCases) { Text($0.rawValue).tag($0) }
            }
            .disabled(store.items.isEmpty)
            Button("Messages in iCloud") {
                if store.classicLayout || store.items.isEmpty { openWindow(id: "messages") } else { store.sidebar = .messages }
            }
                .keyboardShortcut("m", modifiers: [.command, .shift])
            Button("Save Space") {
                if store.classicLayout { store.showRecsSheet = true } else { store.sidebar = .saveSpace }
            }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(store.items.isEmpty)
            Divider()
        }
        CommandMenu("Choice") {
            let none = store.selection.isEmpty
            Button("Mark Download") { store.set(.download, store.selection) }
                .keyboardShortcut("1").disabled(none)
            Button("Mark Keep") { store.set(.keep, store.selection) }
                .keyboardShortcut("2").disabled(none)
            Button("Mark Delete") { store.set(.delete, store.selection) }
                .keyboardShortcut("3").disabled(none)
            Button("Clear Choice") { store.set(nil, store.selection) }
                .keyboardShortcut("0").disabled(none)
            Divider()
            Button("Add Selected to Album…") { store.addToAlbum() }
                .keyboardShortcut("a", modifiers: [.command, .shift])
                .disabled(store.busy || none)
            Button("Add All Shown to Album…") { store.addShownToAlbum() }
                .disabled(store.busy || store.visible.isEmpty)
            Divider()
            Button("Make Choice Albums in Photos") { Task { await store.makeAlbums() } }
                .disabled(store.busy || ((store.markedCount(.delete) == 0) && (store.markedCount(.download) == 0)))
            Button("Export Originals Marked Download…") { chooseExportFolder(store) }
                .disabled(store.busy || (store.markedCount(.download) == 0))
            Button("Delete Items Marked Delete…") { confirmDelete?.wrappedValue = true }
                .disabled(store.busy || (store.markedCount(.delete) == 0))
        }
    }
}
