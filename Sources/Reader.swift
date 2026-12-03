import Contacts
import Foundation
import SQLite3

/// One photo or video from the library.
struct MediaItem: Identifiable, Hashable, Sendable {
    let id: String          // the asset's UUID
    let name: String
    let kind: String
    let size: Int64
    let duration: Double
    let width: Int
    let height: Int
    let date: Date
    let hasDate: Bool
    let favorite: Bool
    let hidden: Bool
    let onMac: Bool?        // nil = can't tell
    let uploaded: Bool?     // false = not uploaded to iCloud yet
    let latitude: Double?   // nil = no location
    let longitude: Double?
    var country = ""
    var state = ""
    var town = ""
    var source = ""         // the app that saved it: Camera, WhatsApp, Messages, AirDrop…
    var fromChat = false    // saved from a chat app (WhatsApp, Messages, Telegram…)
    var camera = ""         // camera model from the photo's metadata, if any
    var people: [String] = [] // names you gave people in Photos, sorted

    var peopleText: String { people.joined(separator: ", ") }

    var isVideo: Bool { kind == "Video" || kind == "Slo-mo" || kind == "Time-lapse" }
    var hasCoordinates: Bool { latitude != nil }
    var hasPlaceName: Bool { !(country.isEmpty && state.isEmpty && town.isEmpty) }

    /// "Town, State, Country", skipping empty or repeated parts.
    var placeText: String {
        var parts: [String] = []
        for p in [town, state, country] where !p.isEmpty && !parts.contains(p) { parts.append(p) }
        if !parts.isEmpty { return parts.joined(separator: ", ") }
        if let latitude, let longitude { return String(format: "%.3f, %.3f", latitude, longitude) }
        return ""
    }

    /// Sorts named places first (alphabetically), then bare coordinates, then nothing.
    var placeSort: String {
        hasPlaceName ? "0" + placeText : hasCoordinates ? "1" + placeText : "2"
    }
    var whereText: String {
        switch onMac {
        case true?: return "On this Mac"
        case false?: return "iCloud only"
        case nil: return "—"
        }
    }
}

struct LoadResult: Sendable {
    let items: [MediaItem]
    let sourceName: String
}

enum ReadError: LocalizedError {
    case blocked
    case notLibrary(String)
    case sqlite(String)
    case empty

    var errorDescription: String? {
        switch self {
        case .blocked: return "macOS blocked access to this Photos library."
        case .notLibrary(let p): return "That isn't a Photos library or a Photos database.\n\(p)"
        case .sqlite(let m): return "Couldn't read the database: \(m)"
        case .empty: return "No photos or videos were found in that database."
        }
    }

    var recoverySuggestion: String? {
        guard case .blocked = self else { return nil }
        return """
        Quit Photos. In Finder, right-click the library → Show Package Contents → open “database”, \
        and copy Photos.sqlite (plus Photos.sqlite-wal and Photos.sqlite-shm if they're there) to your Desktop. \
        Then open that copy here.

        Or give Spacewise Full Disk Access in System Settings → Privacy & Security.
        """
    }
}

enum LibraryReader {
    /// Reads a .photoslibrary, or a Photos.sqlite file (inside a library or copied out of one).
    /// Always works on a temporary copy, so the original is never opened.
    static func load(_ url: URL) throws -> LoadResult {
        let fm = FileManager.default
        var dbURL = url
        var libraryRoot: URL?
        if url.pathExtension == "photoslibrary" {
            libraryRoot = url
            dbURL = url.appendingPathComponent("database/Photos.sqlite")
        } else {
            let parent = url.deletingLastPathComponent()
            if parent.lastPathComponent == "database",
               parent.deletingLastPathComponent().pathExtension == "photoslibrary" {
                libraryRoot = parent.deletingLastPathComponent()
            }
        }

        let tmp = fm.temporaryDirectory.appendingPathComponent("PhotosBySize-\(UUID().uuidString)")
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }
        let local = tmp.appendingPathComponent("Photos.sqlite")
        do {
            try fm.copyItem(at: dbURL, to: local)
            for suffix in ["-wal", "-shm"] {
                let side = URL(fileURLWithPath: dbURL.path + suffix)
                if fm.fileExists(atPath: side.path) {
                    try fm.copyItem(at: side, to: URL(fileURLWithPath: local.path + suffix))
                }
            }
        } catch {
            if isPermission(error) { throw ReadError.blocked }
            if let root = libraryRoot, (try? fm.contentsOfDirectory(atPath: root.path)) == nil {
                throw ReadError.blocked
            }
            throw ReadError.notLibrary(url.path)
        }

        let db = try SQLiteDB(path: local.path)
        let items = try readAssets(db, libraryRoot: libraryRoot)
        if items.isEmpty { throw ReadError.empty }
        let name = (libraryRoot ?? url).deletingPathExtension().lastPathComponent
        return LoadResult(items: items.sorted { $0.size > $1.size }, sourceName: name)
    }

    static func isPermission(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain && ns.code == NSFileReadNoPermissionError { return true }
        if let u = ns.userInfo[NSUnderlyingErrorKey] as? NSError, u.domain == NSPOSIXErrorDomain,
           u.code == Int(EPERM) || u.code == Int(EACCES) { return true }
        return false
    }

    static func kindLabel(_ kind: Int64, _ sub: Int64) -> String {
        if kind == 1 {
            switch sub { case 101: return "Slo-mo"; case 102: return "Time-lapse"; default: return "Video" }
        }
        switch sub {
        case 1: return "Panorama"
        case 2: return "Live Photo"
        case 10: return "Screenshot"
        default: return "Photo"
        }
    }

    private static func readAssets(_ db: SQLiteDB, libraryRoot: URL?) throws -> [MediaItem] {
        let asset = db.hasTable("ZASSET") ? "ZASSET" : "ZGENERICASSET"
        guard db.hasTable(asset) else { throw ReadError.notLibrary("No assets table in this database.") }
        let ac = db.columns(asset)
        func a(_ c: String, _ d: String = "NULL") -> String { ac.contains(c) ? "a.\(c)" : d }

        let attrs = "ZADDITIONALASSETATTRIBUTES"
        let xc = db.hasTable(attrs) ? db.columns(attrs) : []
        var join = ""
        if xc.contains("ZASSET") { join = "LEFT JOIN \(attrs) x ON x.ZASSET = a.Z_PK" }
        else if ac.contains("ZADDITIONALATTRIBUTES") { join = "LEFT JOIN \(attrs) x ON x.Z_PK = a.ZADDITIONALATTRIBUTES" }
        func x(_ c: String, _ d: String = "NULL") -> String { (!join.isEmpty && xc.contains(c)) ? "x.\(c)" : d }

        var conditions = ["1=1"]
        if ac.contains("ZTRASHEDSTATE") { conditions.append("COALESCE(a.ZTRASHEDSTATE,0) = 0") }
        // Items that only live in someone else's shared album don't use your storage.
        if ac.contains("ZCLOUDOWNERHASHEDPERSONID") { conditions.append("a.ZCLOUDOWNERHASHEDPERSONID IS NULL") }
        // "Shared with You" entries from Messages aren't saved in the library and take no space.
        if ac.contains("ZSAVEDASSETTYPE") { conditions.append("COALESCE(a.ZSAVEDASSETTYPE,0) <> 12") }

        // Camera make and model live in a separate table.
        let ext = "ZEXTENDEDATTRIBUTES"
        let ec = db.hasTable(ext) ? db.columns(ext) : []
        var ejoin = ""
        if ec.contains("ZASSET") { ejoin = "LEFT JOIN \(ext) e ON e.ZASSET = a.Z_PK" }
        else if !ec.isEmpty && ac.contains("ZEXTENDEDATTRIBUTES") { ejoin = "LEFT JOIN \(ext) e ON e.Z_PK = a.ZEXTENDEDATTRIBUTES" }
        func e(_ c: String) -> String { (!ejoin.isEmpty && ec.contains(c)) ? "e.\(c)" : "NULL" }

        // Original resources (the photo plus a Live Photo's video): total size and whether they're local.
        var resSize: [Int64: Int64] = [:]
        var resLocal: [Int64: Bool] = [:]
        if db.hasTable("ZINTERNALRESOURCE") {
            let rc = db.columns("ZINTERNALRESOURCE")
            if rc.isSuperset(of: ["ZASSET", "ZDATALENGTH", "ZDATASTORESUBTYPE"]) {
                let local = rc.contains("ZLOCALAVAILABILITY") ? "MIN(ZLOCALAVAILABILITY)" : "NULL"
                try db.rows("""
                    SELECT ZASSET, SUM(ZDATALENGTH), \(local) FROM ZINTERNALRESOURCE
                    WHERE ZDATASTORESUBTYPE IN (1, 3) GROUP BY ZASSET
                    """) { r in
                    resSize[r.int(0)] = r.int(1)
                    if !r.isNull(2) { resLocal[r.int(0)] = r.int(2) == 1 }
                }
            }
        }

        let peopleByAsset = readPeople(db)

        // If the library folder itself is readable, check for the original files directly.
        let fm = FileManager.default
        let originals = libraryRoot?.appendingPathComponent("originals")
        let canCheckFiles = originals.map { (try? fm.contentsOfDirectory(atPath: $0.path)) != nil } ?? false

        let sql = """
            SELECT a.Z_PK, \(a("ZUUID")), \(a("ZDIRECTORY")), \(a("ZFILENAME")),
                   \(x("ZORIGINALFILENAME")), \(x("ZORIGINALFILESIZE", "0")),
                   \(a("ZKIND", "0")), \(a("ZKINDSUBTYPE", "0")), \(a("ZDURATION", "0")),
                   \(a("ZWIDTH", "0")), \(a("ZHEIGHT", "0")), \(a("ZDATECREATED")),
                   \(a("ZFAVORITE", "0")), \(a("ZHIDDEN", "0")), \(a("ZCLOUDLOCALSTATE")),
                   \(a("ZLATITUDE")), \(a("ZLONGITUDE")), \(x("ZREVERSELOCATIONDATA")),
                   \(x("ZIMPORTEDBYBUNDLEIDENTIFIER")), \(x("ZIMPORTEDBYDISPLAYNAME")), \(x("ZIMPORTEDBY", "0")),
                   \(e("ZCAMERAMAKE")), \(e("ZCAMERAMODEL"))
            FROM \(asset) a \(join) \(ejoin)
            WHERE \(conditions.joined(separator: " AND "))
            """
        var items: [MediaItem] = []
        try db.rows(sql) { r in
            guard let uuid = r.text(1), !uuid.isEmpty else { return }
            let pk = r.int(0)
            let fname = r.text(3)
            var onMac: Bool? = resLocal[pk]
            if canCheckFiles, let originals, let fname {
                onMac = fm.fileExists(atPath: originals.appendingPathComponent(r.text(2) ?? "").appendingPathComponent(fname).path)
            }
            // Photos uses -180 (or 0,0 / NULL) for "no location".
            var lat: Double? = r.isNull(15) ? nil : r.double(15)
            var lon: Double? = r.isNull(16) ? nil : r.double(16)
            if let la = lat, let lo = lon,
               la < -90 || la > 90 || lo < -180 || lo > 180 || la == -180 || (la == 0 && lo == 0) {
                lat = nil; lon = nil
            }
            let place = r.blob(17).flatMap(placeFromArchive)
            var item = MediaItem(
                id: uuid,
                name: r.text(4) ?? fname ?? uuid,
                kind: kindLabel(r.int(6), r.int(7)),
                size: max(r.int(5), resSize[pk] ?? 0),
                duration: r.double(8),
                width: Int(r.int(9)), height: Int(r.int(10)),
                date: r.isNull(11) ? .distantPast : Date(timeIntervalSinceReferenceDate: r.double(11)),
                hasDate: !r.isNull(11),
                favorite: r.int(12) != 0, hidden: r.int(13) != 0,
                onMac: onMac,
                uploaded: r.isNull(14) ? nil : r.int(14) == 1,
                latitude: lat, longitude: lon
            )
            let bundle = clean(r.text(18))
            item.source = sourceLabel(bundle: bundle, display: clean(r.text(19)), importedBy: r.int(20), isVideo: item.isVideo)
            item.fromChat = chatApps.contains { bundle.hasPrefix($0) }
            item.people = peopleByAsset[pk] ?? []
            item.camera = cameraLabel(make: clean(r.text(21)), model: clean(r.text(22)))
            if let place {
                item.country = place.country
                item.state = place.state
                item.town = place.town
            }
            items.append(item)
        }
        return items
    }

    /// Named people per asset (by Z_PK). Unnamed face groups are skipped.
    /// Photo faces and video faces are stored in different columns; both are read.
    static func readPeople(_ db: SQLiteDB) -> [Int64: [String]] {
        guard db.hasTable("ZDETECTEDFACE"), db.hasTable("ZPERSON") else { return [:] }
        let fc = db.columns("ZDETECTEDFACE"), pc = db.columns("ZPERSON")
        let nameParts = ["ZDISPLAYNAME", "ZFULLNAME"].filter(pc.contains).map { "NULLIF(TRIM(p.\($0)),'')" }
        guard !nameParts.isEmpty else { return [:] }
        let name = "COALESCE(\(nameParts.joined(separator: ", ")))"
        var filters: [String] = []
        if fc.contains("ZHIDDEN") { filters.append("COALESCE(f.ZHIDDEN,0) = 0") }
        if fc.contains("ZISINTRASH") { filters.append("COALESCE(f.ZISINTRASH,0) = 0") }
        var parts: [String] = []
        for (assetCol, personCol) in [("ZASSETFORFACE", "ZPERSONFORFACE"),
                                      ("ZASSETFORTEMPORALDETECTEDFACES", "ZPERSONFORTEMPORALDETECTEDFACES")]
            where fc.contains(assetCol) && fc.contains(personCol) {
            parts.append("""
                SELECT f.\(assetCol) AS asset, \(name) AS name FROM ZDETECTEDFACE f
                JOIN ZPERSON p ON p.Z_PK = f.\(personCol)
                WHERE f.\(assetCol) IS NOT NULL AND \(name) IS NOT NULL\(filters.map { " AND " + $0 }.joined())
                """)
        }
        guard !parts.isEmpty else { return [:] }
        var sets: [Int64: Set<String>] = [:]
        try? db.rows("SELECT DISTINCT asset, name FROM (\(parts.joined(separator: " UNION ")))") { r in
            if let n = r.text(1).map({ clean($0) }), !n.isEmpty { sets[r.int(0), default: []].insert(n) }
        }
        return sets.mapValues { $0.sorted { $0.localizedStandardCompare($1) == .orderedAscending } }
    }

    /// Bundle ids of chat apps whose saved media is usually forwards and copies.
    static let chatApps = [
        "net.whatsapp.", "com.apple.MobileSMS", "com.apple.camera.CameraMessagesApp", "ph.telegra.",
        "org.whispersystems.signal", "com.facebook.Messenger", "com.hammerandchisel.discord", "com.tencent.xin",
        "com.viber", "jp.naver.line", "com.toyopagroup.picaboo", "com.tinyspeck.chatlyio", "com.microsoft.skype",
        "com.google.GVDialer", "com.kakao.talk",
    ]

    /// Strips invisible direction marks and stray whitespace (WhatsApp's name starts with one).
    static func clean(_ s: String?) -> String {
        guard let s else { return "" }
        let kept = s.unicodeScalars.filter { $0.properties.generalCategory != .format && $0.value != 0 }
        let out = String(String.UnicodeScalarView(kept)).trimmingCharacters(in: .whitespacesAndNewlines)
        return out == "\\0" ? "" : out
    }

    /// A readable name for the app that saved the item.
    static func sourceLabel(bundle: String, display: String, importedBy: Int64, isVideo: Bool) -> String {
        switch bundle {
        case "":
            // Older items don't record the app; codes 1 and 2 are the back and front camera.
            return importedBy == 1 || importedBy == 2 ? "Camera" : "Unknown"
        case _ where bundle.hasPrefix("com.apple.camera.CameraMessagesApp"): return "Messages"
        case _ where bundle.hasPrefix("com.apple.camera"): return "Camera"
        case "com.apple.springboard": return isVideo ? "Screen recording" : "Screenshot"
        case "com.apple.MobileSMS": return "Messages"
        case "com.apple.FTLivePhotoService": return "FaceTime"
        case "com.apple.sharingd": return "AirDrop"
        case "com.apple.Photos", "com.apple.mobileslideshow":
            // 5: imported with Photos on a Mac (from a camera, card, phone or files).
            return importedBy == 5 ? "Photos import" : "Photos app"
        case "com.apple.mobilesafari": return "Safari"
        case "com.apple.mobilemail": return "Mail"
        default:
            return display.isEmpty ? bundle : display
        }
    }

    /// "iPhone 16 Pro", "Canon EOS R6", "SONY ILCE-7M4": the model, with the make only when it adds something.
    static func cameraLabel(make: String, model: String) -> String {
        if model.isEmpty { return make }
        let brand = make.split(separator: " ").first.map(String.init) ?? ""
        if brand.isEmpty || make == "Apple" || model.localizedCaseInsensitiveContains(brand) { return model }
        return "\(make) \(model)"
    }

    /// Photos keeps the place name it looked up as a keyed archive (PLRevGeoLocationInfo)
    /// holding a CNPostalAddress. Only that address is read; everything else is skipped.
    static func placeFromArchive(_ data: Data) -> Place? {
        guard !data.isEmpty, let u = try? NSKeyedUnarchiver(forReadingFrom: data) else { return nil }
        u.requiresSecureCoding = false
        u.decodingFailurePolicy = .setErrorAndReturn
        u.setClass(RevGeoInfo.self, forClassName: "PLRevGeoLocationInfo")
        defer { u.finishDecoding() }
        guard let info = (try? u.decodeTopLevelObject(forKey: NSKeyedArchiveRootObjectKey)) as? RevGeoInfo,
              let p = info.postal else { return nil }
        let town = [p.city, p.subLocality, p.subAdministrativeArea].first { !$0.isEmpty } ?? ""
        let place = Place(country: p.country, state: p.state, town: town)
        return place.isEmpty ? nil : place
    }
}

struct Place: Codable, Hashable, Sendable {
    var country: String
    var state: String
    var town: String
    var isEmpty: Bool { country.isEmpty && state.isEmpty && town.isEmpty }
}

/// Stand-in for Photos' private PLRevGeoLocationInfo class: reads just the postal address.
@objc(PBSRevGeoInfo)
final class RevGeoInfo: NSObject, NSCoding {
    let postal: CNPostalAddress?

    init?(coder: NSCoder) {
        postal = coder.decodeObject(forKey: "postalAddress") as? CNPostalAddress
        super.init()
    }

    func encode(with coder: NSCoder) {}
}

// MARK: - Minimal SQLite wrapper

final class SQLiteDB {
    private var handle: OpaquePointer?

    init(path: String) throws {
        guard sqlite3_open_v2(path, &handle, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else {
            throw ReadError.sqlite(message)
        }
    }

    deinit { sqlite3_close(handle) }

    var message: String { handle.map { String(cString: sqlite3_errmsg($0)) } ?? "can't open" }

    func rows(_ sql: String, _ body: (Row) -> Void) throws {
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &st, nil) == SQLITE_OK, let st else {
            throw ReadError.sqlite(message)
        }
        defer { sqlite3_finalize(st) }
        while true {
            let rc = sqlite3_step(st)
            if rc == SQLITE_ROW { body(Row(st: st)) }
            else if rc == SQLITE_DONE { return }
            else { throw ReadError.sqlite(message) }
        }
    }

    func hasTable(_ name: String) -> Bool {
        var found = false
        try? rows("SELECT 1 FROM sqlite_master WHERE type='table' AND name='\(name)'") { _ in found = true }
        return found
    }

    func tables() -> [String] {
        var out: [String] = []
        try? rows("SELECT name FROM sqlite_master WHERE type='table'") { r in if let n = r.text(0) { out.append(n) } }
        return out
    }

    func columns(_ table: String) -> Set<String> {
        var out = Set<String>()
        try? rows("PRAGMA table_info(\(table))") { r in if let n = r.text(1) { out.insert(n) } }
        return out
    }

    struct Row {
        let st: OpaquePointer
        func isNull(_ i: Int32) -> Bool { sqlite3_column_type(st, i) == SQLITE_NULL }
        func int(_ i: Int32) -> Int64 { sqlite3_column_int64(st, i) }
        func double(_ i: Int32) -> Double { sqlite3_column_double(st, i) }
        func blob(_ i: Int32) -> Data? {
            guard sqlite3_column_type(st, i) == SQLITE_BLOB, let p = sqlite3_column_blob(st, i) else { return nil }
            return Data(bytes: p, count: Int(sqlite3_column_bytes(st, i)))
        }
        func text(_ i: Int32) -> String? {
            guard let c = sqlite3_column_text(st, i) else { return nil }
            return String(cString: c)
        }
    }
}
