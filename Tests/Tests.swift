import CoreLocation
import Foundation

// Run with ./test.sh. Uses made-up items and a temporary folder, never a real Photos library,
// your saved choices or the network.

@MainActor private var failures = 0
@MainActor private var checks = 0

@MainActor private func check(_ ok: Bool, _ what: String, line: Int = #line) {
    checks += 1
    if !ok { failures += 1; print("FAILED (line \(line)): \(what)") }
}

private func item(_ id: String, size: Int64 = 500_000_000, time: Double = 1000, favorite: Bool = false,
                  onMac: Bool? = false, at: (Double, Double)? = nil) -> MediaItem {
    MediaItem(id: id, name: "IMG_\(id).MOV", kind: "Video", size: size, duration: 20, width: 1920, height: 1080,
              date: Date(timeIntervalSinceReferenceDate: time), hasDate: true, favorite: favorite, hidden: false,
              onMac: onMac, uploaded: true, latitude: at?.0, longitude: at?.1)
}

@main
enum Tests {
    @MainActor static func main() async {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("spacewise-tests-" + UUID().uuidString)
        try! FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        Store.supportFolder = tmp.appendingPathComponent("support")
        try! FileManager.default.createDirectory(at: Store.supportFolder, withIntermediateDirectories: true)
        // This program's own settings, not the app's.
        let domain = ProcessInfo.processInfo.processName
        precondition(domain == "spacewise-tests")
        UserDefaults.standard.removePersistentDomain(forName: domain)

        duplicates()
        undo()
        await places()
        exportFolder(tmp)
        exportMessages()

        UserDefaults.standard.removePersistentDomain(forName: domain)
        try? FileManager.default.removeItem(at: tmp)
        print(failures == 0 ? "All \(checks) checks passed." : "\(failures) of \(checks) checks failed.")
        exit(failures == 0 ? 0 : 1)
    }

    // MARK: Duplicates

    /// What stays after clicking Mark Extra Copies.
    private static func left(_ items: [MediaItem], _ choices: [String: Choice]) -> Set<String> {
        let rec = Store.buildRecommendations(items: items, choices: choices).first { $0.id == "dupes" }
        var after = choices
        for id in rec?.deleteIDs ?? [] { after[id] = .delete }
        return Set(items.map(\.id).filter { after[$0] != .delete })
    }

    @MainActor static func duplicates() {
        // Every mix of choices, favorites and "on this Mac" for two and three copies.
        for n in 2...3 {
            for code in 0..<Int(pow(16, Double(n))) {
                var items: [MediaItem] = [], choices: [String: Choice] = [:]
                for i in 0..<n {
                    let bits = (code >> (4 * i)) & 15
                    items.append(item("\(i)", favorite: bits & 4 != 0, onMac: bits & 8 != 0))
                    choices["\(i)"] = [nil, .keep, .delete, .download][bits & 3]
                }
                let before = items.filter { choices[$0.id] != .delete }.count
                let kept = left(items, choices)
                if before > 0 && kept.isEmpty { check(false, "every copy marked, \(choices)") }
                if items.contains(where: { choices[$0.id] == .keep && !kept.contains($0.id) }) { check(false, "a Keep was marked, \(choices)") }
            }
        }
        check(left([item("A"), item("B"), item("C")], [:]).count == 1, "one of three copies stays")
        check(left([item("A"), item("B"), item("C")], ["A": .delete]).count == 1, "one stays when a copy is already marked")
        check(left([item("A"), item("B", favorite: true)], [:]) == ["B"], "the favorite is the one that stays")
    }

    // MARK: Undo

    @MainActor static func undo() {
        let s = Store(), u = UndoManager()
        u.groupsByEvent = false
        s.undoManager = u
        func step(_ f: () -> Void) { u.beginUndoGrouping(); f(); u.endUndoGrouping() }

        step { s.set(.keep, ["A"]) }
        step { s.set(.delete, ["A", "B", "C"]) }
        check(s.choices == ["A": .delete, "B": .delete, "C": .delete], "marked")
        check(u.undoMenuItemTitle.contains("Mark Delete"), "undo is named: \(u.undoMenuItemTitle)")
        u.undo()
        check(s.choices == ["A": .keep], "undo brings back the earlier choice")
        u.redo()
        check(s.choices == ["A": .delete, "B": .delete, "C": .delete], "redo")
        u.undo()
        step { s.toggle(.keep, "A") }
        check(s.choices.isEmpty, "toggle off")
        u.undo()
        check(s.choices == ["A": .keep], "undo a toggle")
        step { s.clearChoices() }
        check(s.choices.isEmpty, "clear all")
        u.undo()
        check(s.choices == ["A": .keep], "undo clear all")
        let saved = UserDefaults.standard.dictionary(forKey: "choices") as? [String: String]
        check(saved == ["A": Choice.keep.rawValue], "undo is saved too")
    }

    // MARK: Places

    @MainActor private static func wait(_ s: Store) async {
        for _ in 0..<500 where s.geocoding { try? await Task.sleep(for: .milliseconds(10)) }
        check(!s.geocoding, "the lookup ended")
    }

    @MainActor private static func savedPlaces() -> String {
        let files = (try? FileManager.default.contentsOfDirectory(at: Store.supportFolder, includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { try? String(contentsOf: $0, encoding: .utf8) }.joined()
    }

    @MainActor static func places() async {
        let s = Store()
        s.lookupRetryWait = .milliseconds(1)
        s.lookupPause = .zero
        s.items = [item("A", at: (10, 10)), item("B", at: (20, 20)), item("C", at: (30, 30))]
        let all = s.summary.pendingLookups
        check(all == 3, "three places to look up, got \(all)")

        var asked = 0
        s.askForPlace = { _ in asked += 1; return .unreachable }
        s.lookUpPlaces()
        await wait(s)
        check(asked == 6, "gives up after a few tries, asked \(asked)")
        check(s.savedPlaceCount == 0 && s.summary.pendingLookups == 3, "offline: nothing saved, all can be tried again")
        check(s.status?.contains("Couldn't reach") == true, "says so: \(s.status ?? "nil")")

        s.askForPlace = { loc in
            loc.coordinate.latitude < 15 ? .found(Place(country: "Testland", state: "North", town: "Sampleville"))
                : loc.coordinate.latitude < 25 ? .nothingThere : .failed
        }
        s.lookUpPlaces()
        await wait(s)
        check(s.items[0].town == "Sampleville", "named")
        check(s.savedPlaceCount == 1, "one name saved: \(s.savedPlaceCount)")
        check(s.summary.pendingLookups == 1, "a real answer of nothing is remembered, a failure can be tried again")
        check(savedPlaces().contains("Sampleville"), "written to disk")

        // Blanks saved by 1.0 are dropped once.
        UserDefaults.standard.removeObject(forKey: "blankPlacesDropped")
        func pending(_ s: Store) -> Int {
            s.items = [item("A", at: (10, 10)), item("B", at: (20, 20)), item("C", at: (30, 30))]
            return s.summary.pendingLookups
        }
        for _ in 0..<2 {
            let again = Store()
            check(pending(again) == 2, "the blank can be looked up again: \(pending(again))")
            check(again.savedPlaceCount == 1, "names are kept: \(again.savedPlaceCount)")
        }
    }

    // MARK: Export folder

    @MainActor static func exportFolder(_ tmp: URL) {
        let fm = FileManager.default
        let dir = tmp.appendingPathComponent("export")
        try! fm.createDirectory(at: dir, withIntermediateDirectories: true)
        func files() -> Set<String> { Set(try! fm.contentsOfDirectory(atPath: dir.path).filter { !$0.hasPrefix(".") }) }
        func partials() -> Int { try! fm.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix(ExportFolder.partialPrefix) }.count }
        func incoming(_ f: ExportFolder, _ list: [(String, String)]) -> [ExportFolder.Incoming] {
            list.map { name, text in
                let u = f.newPartial()
                try! Data(text.utf8).write(to: u)
                return .init(part: name, name: name, file: u)
            }
        }
        func text(_ name: String) -> String? { try? String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8) }
        let day = Date(timeIntervalSinceReferenceDate: 700_000_000.123456)

        var f = ExportFolder(dir)
        check(!f.has("A", modified: day, parts: ["IMG_1.HEIC"]), "nothing there yet")
        check(try! f.place("A", modified: day, incoming(f, [("IMG_1.HEIC", "photo a"), ("IMG_1.MOV", "video a")])), "added")
        check(files() == ["IMG_1.HEIC", "IMG_1.MOV"] && partials() == 0, "a Live Photo's two files")
        f.saveManifest()

        // The same folder, opened again.
        f = ExportFolder(dir)
        check(f.has("A", modified: day, parts: ["IMG_1.HEIC", "IMG_1.MOV"]), "known on the next export")
        check(!f.has("A", modified: day.addingTimeInterval(1), parts: ["IMG_1.HEIC", "IMG_1.MOV"]), "changed since: export again")
        check(!f.has("A", modified: day, parts: ["IMG_1.HEIC", "IMG_1.MOV", "edit"]), "a new edited version: export again")

        // Another item with the same names: both files get the same number, nothing is overwritten.
        try! f.place("B", modified: day, incoming(f, [("IMG_1.HEIC", "photo b"), ("IMG_1.MOV", "video b")]))
        check(files() == ["IMG_1.HEIC", "IMG_1.MOV", "IMG_1 2.HEIC", "IMG_1 2.MOV"], "numbered as a pair: \(files())")
        check(text("IMG_1.HEIC") == "photo a" && text("IMG_1 2.MOV") == "video b", "contents untouched")

        // Same name and contents (an export from 1.0, which kept no list): kept, not saved twice.
        try! fm.removeItem(at: dir.appendingPathComponent(ExportFolder.manifestName))
        f = ExportFolder(dir)
        check(try! !f.place("A", modified: day, incoming(f, [("IMG_1.HEIC", "photo a"), ("IMG_1.MOV", "video a")])), "already there")
        check(files().count == 4 && partials() == 0, "no second copy")

        // A file removed or cut short is saved again.
        try! fm.removeItem(at: dir.appendingPathComponent("IMG_1.MOV"))
        check(!f.has("A", modified: day, parts: ["IMG_1.HEIC", "IMG_1.MOV"]), "missing file noticed")

        // Left by a crash; and two parts with one name.
        _ = incoming(f, [("x", "half")])
        check(partials() == 1, "a leftover")
        f = ExportFolder(dir)
        check(partials() == 0, "leftovers are cleared")
        let one = f.newPartial(), two = f.newPartial()
        try! Data("1".utf8).write(to: one); try! Data("2".utf8).write(to: two)
        try! f.place("C", modified: nil, [.init(part: "a", name: "X/Y.JPG", file: one), .init(part: "b", name: "x-y.jpg", file: two)])
        check(files().contains("X-Y.JPG") && files().count == 5, "two parts, one name: \(files())")
    }

    @MainActor static func exportMessages() {
        var r = PhotoExporter.Report()
        r.saved = 2
        r.already = 1
        var m = Store.exportMessage(r, total: 3, missing: [], folder: "Drive")
        check(m.title == "Export finished", m.title)
        r.failed = (1...10).map { ("IMG_\($0).MOV", "No connection") }
        m = Store.exportMessage(r, total: 14, missing: ["IMG_99.MOV"], folder: "Drive")
        check(m.title != "Export finished" && m.message!.contains("IMG_1.MOV: No connection")
              && m.message!.contains("2 more") && m.message!.contains("IMG_99.MOV"), "names what's missing")
        let full = NSError(domain: NSCocoaErrorDomain, code: 1, userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))])
        check(PhotoExporter.isDiskFull(full) && !PhotoExporter.isDiskFull(CocoaError(.fileNoSuchFile)), "knows a full disk")
    }
}
