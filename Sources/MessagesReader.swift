import Contacts
import SQLite3
import Foundation

/// One attachment in Messages (a photo, video, voice message, sticker, file…).
struct MsgAttachment: Identifiable, Hashable, Sendable {
    var isLink: Bool { MessagesReader.linkKinds.contains(kind) }
    let id: Int64
    var name: String
    var kind: String
    var size: Int64
    var date: Date
    var hasDate: Bool
    var fromMe: Bool
    var chatID: Int64          // 0 = not linked to a conversation
    var chat = ""              // the conversation's name
    var sender = ""            // "Me", a contact name, or the phone number / email
    var path: String?          // the file on this Mac, if Messages recorded one
    var onMac: Bool?           // nil = couldn't check
    var year: Int { Calendar.current.component(.year, from: date) }
}

/// A conversation and what its attachments add up to.
struct MsgChat: Identifiable, Hashable, Sendable {
    let id: Int64
    var title: String
    var handles: [String]
    var isGroup: Bool
    var groupID = ""           // what Messages' sms://open?groupid= link needs
    var count = 0
    var size: Int64 = 0
    var photoSize: Int64 = 0
    var videoSize: Int64 = 0
    var otherSize: Int64 = 0
    var lastDate = Date.distantPast
    var firstDate = Date.distantFuture
}

struct MessagesData: Sendable {
    var attachments: [MsgAttachment]
    var chats: [Int64: MsgChat]
    var filesChecked: Bool
}

enum MessagesError: LocalizedError {
    case blocked
    case notMessages(String)

    var errorDescription: String? {
        switch self {
        case .blocked: return "macOS blocked access to your Messages."
        case .notMessages(let p): return "That isn't a Messages database (chat.db).\n\(p)"
        }
    }
}

enum MessagesReader {
    static let kindOrder = ["Video", "Photo", "GIF", "Sticker", "Audio", "File", "iCloud Link", "Link preview"]
    /// Shared as a link rather than sent as a file: shown in the chat as a card, kept by
    /// iCloud's link sharing (not as a Messages attachment), and left out of totals by default.
    static let linkKinds: Set<String> = ["iCloud Link", "Link preview"]

    static var defaultURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Messages/chat.db")
    }

    /// Reads chat.db (the one in ~/Library/Messages or a copy), always from a temporary copy,
    /// so Messages' own database is never opened or locked. Read-only: nothing is changed.
    static func load(_ url: URL, names: [String: String] = [:]) throws -> MessagesData {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("MessagesRead-\(UUID().uuidString)")
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }
        let local = tmp.appendingPathComponent("chat.db")
        do {
            try fm.copyItem(at: url, to: local)
            for suffix in ["-wal", "-shm"] {
                let side = URL(fileURLWithPath: url.path + suffix)
                if fm.fileExists(atPath: side.path) {
                    try fm.copyItem(at: side, to: URL(fileURLWithPath: local.path + suffix))
                }
            }
        } catch {
            if LibraryReader.isPermission(error) { throw MessagesError.blocked }
            throw MessagesError.notMessages(url.path)
        }

        let db = try SQLiteDB(path: local.path)
        for t in ["attachment", "message", "message_attachment_join"] where !db.hasTable(t) {
            throw MessagesError.notMessages(url.path)
        }
        let hasChats = db.hasTable("chat") && db.hasTable("chat_message_join")

        // Columns differ between macOS versions; anything missing reads as a default.
        let ac = db.columns("attachment"), mc = db.columns("message")
        func a(_ c: String, _ fallback: String = "NULL") -> String { ac.contains(c) ? "a.\(c)" : fallback }
        func m(_ c: String, _ fallback: String = "NULL") -> String { mc.contains(c) ? "m.\(c)" : fallback }
        let chatCol = hasChats ? "cmj.chat_id" : "0"
        // One conversation per message, joined once (a lookup per row is very slow on big databases).
        let chatJoin = hasChats
            ? "LEFT JOIN (SELECT message_id, MIN(chat_id) AS chat_id FROM chat_message_join GROUP BY message_id) cmj ON cmj.message_id = m.ROWID"
            : ""
        let hidden = ac.contains("hide_attachment") ? "WHERE COALESCE(a.hide_attachment, 0) = 0" : ""
        let sql = """
        SELECT a.ROWID, \(a("filename")), \(a("transfer_name")), \(a("mime_type")), \(a("uti")),
               \(a("total_bytes", "0")), \(a("created_date", "0")), \(a("is_sticker", "0")),
               \(m("is_from_me", "0")), \(m("date", "0")), \(chatCol), \(m("handle_id", "0")), \(m("balloon_bundle_id"))
        FROM attachment a
        LEFT JOIN message_attachment_join maj ON maj.attachment_id = a.ROWID
        LEFT JOIN message m ON m.ROWID = maj.message_id
        \(chatJoin)
        \(hidden)
        """

        let home = fm.homeDirectoryForCurrentUser.path
        // Whether this app can see the attachment files at all (Full Disk Access).
        let attachmentsDir = home + "/Library/Messages/Attachments"
        let filesChecked = (try? fm.contentsOfDirectory(atPath: attachmentsDir)) != nil

        var handleIDs: [Int64: String] = [:]
        if db.hasTable("handle") {
            try? db.rows("SELECT ROWID, id FROM handle") { r in if let h = r.text(1) { handleIDs[r.int(0)] = h } }
        }

        var seen = Set<Int64>()
        var out: [MsgAttachment] = []
        try db.rows(sql) { r in
            let id = r.int(0)
            guard seen.insert(id).inserted else { return }
            var path = r.text(1)
            if let p = path, p.hasPrefix("~") { path = home + p.dropFirst() }
            let transfer = r.text(2) ?? ""
            let name = !transfer.isEmpty ? transfer : (path.map { ($0 as NSString).lastPathComponent } ?? "Attachment")
            var kind = classify(name: name, mime: r.text(3) ?? "", uti: r.text(4) ?? "", sticker: r.int(7) != 0)
            // Photos' iCloud links and web-link cards carry the shared item, not a Messages attachment.
            if let balloon = r.text(12) {
                if balloon.contains("PhotosMessagesApp") { kind = "iCloud Link" }
                else if balloon.contains("URLBalloonProvider") { kind = "Link preview" }
            }
            var size = r.int(5)
            var onMac: Bool?
            if filesChecked, let p = path {
                if let attrs = try? fm.attributesOfItem(atPath: p) {
                    onMac = true
                    if size <= 0, let n = attrs[.size] as? NSNumber { size = n.int64Value }
                } else {
                    onMac = false
                }
            } else if filesChecked {
                onMac = false
            }
            let (date, hasDate) = appleDate(r.int(6), fallback: r.int(9))
            out.append(MsgAttachment(id: id, name: name, kind: kind, size: max(size, 0), date: date, hasDate: hasDate,
                                     fromMe: r.int(8) != 0, chatID: r.isNull(10) ? 0 : r.int(10),
                                     sender: r.int(8) != 0 ? "Me" : handleIDs[r.int(11)].map { MessagesReader.name(for: $0, in: names) } ?? "Unknown",
                                     path: path, onMac: onMac))
        }

        var chats: [Int64: MsgChat] = [:]
        if hasChats {
            var members: [Int64: [String]] = [:]
            if db.hasTable("chat_handle_join") && db.hasTable("handle") {
                try? db.rows("SELECT chj.chat_id, h.id FROM chat_handle_join chj JOIN handle h ON h.ROWID = chj.handle_id") { r in
                    if let h = r.text(1) { members[r.int(0), default: []].append(h) }
                }
            }
            let cc = db.columns("chat")
            let style = cc.contains("style") ? "style" : "0"
            let display = cc.contains("display_name") ? "display_name" : "NULL"
            let ident = cc.contains("chat_identifier") ? "chat_identifier" : "NULL"
            let group = cc.contains("group_id") ? "group_id" : "NULL"
            try db.rows("SELECT ROWID, \(display), \(ident), \(style), \(group) FROM chat") { r in
                let id = r.int(0)
                let handles = members[id] ?? (r.text(2).map { [$0] } ?? [])
                let isGroup = r.int(3) == 43 || handles.count > 1
                let title = chatTitle(display: r.text(1) ?? "", handles: handles, identifier: r.text(2) ?? "", names: names)
                chats[id] = MsgChat(id: id, title: title, handles: handles, isGroup: isGroup, groupID: r.text(4) ?? "")
            }
        }
        chats[0] = MsgChat(id: 0, title: "Not in a conversation", handles: [], isGroup: false)
        for at in out {
            if chats[at.chatID] == nil {
                chats[at.chatID] = MsgChat(id: at.chatID, title: "Conversation \(at.chatID)", handles: [], isGroup: false)
            }
            chats[at.chatID]!.add(at)
        }
        chats = chats.filter { $0.value.count > 0 }
        for i in out.indices { out[i].chat = chats[out[i].chatID]?.title ?? "" }
        return MessagesData(attachments: out.sorted { $0.size > $1.size }, chats: chats, filesChecked: filesChecked)
    }

    static func classify(name: String, mime: String, uti: String, sticker: Bool) -> String {
        let n = name.lowercased(), mime = mime.lowercased(), uti = uti.lowercased()
        if n.hasSuffix(".pluginpayloadattachment") { return "Link preview" }
        if sticker || uti.contains("sticker") { return "Sticker" }
        if mime == "image/gif" || uti == "com.compuserve.gif" || n.hasSuffix(".gif") { return "GIF" }
        if mime.hasPrefix("image/") || uti.hasPrefix("public.jpeg") || uti.hasPrefix("public.heic") || uti == "public.png"
            || uti.contains("image") { return "Photo" }
        if mime.hasPrefix("video/") || uti.contains("movie") || uti.contains("video") || uti.contains("mpeg-4") { return "Video" }
        if mime.hasPrefix("audio/") || uti.contains("audio") || n.hasSuffix(".caf") || n.hasSuffix(".amr") { return "Audio" }
        let ext = (n as NSString).pathExtension
        if ["heic", "jpg", "jpeg", "png", "webp", "tiff"].contains(ext) { return "Photo" }
        if ["mov", "mp4", "m4v", "3gp"].contains(ext) { return "Video" }
        return "File"
    }

    /// Messages stores dates since 2001, in seconds or (newer) nanoseconds.
    static func appleDate(_ primary: Int64, fallback: Int64) -> (Date, Bool) {
        for v in [primary, fallback] where v > 0 {
            let secs = v > 100_000_000_000 ? Double(v) / 1_000_000_000 : Double(v)
            return (Date(timeIntervalSinceReferenceDate: secs), true)
        }
        return (Date.distantPast, false)
    }

    static func chatTitle(display: String, handles: [String], identifier: String, names: [String: String]) -> String {
        if !display.trimmingCharacters(in: .whitespaces).isEmpty { return display }
        let people = (handles.isEmpty ? [identifier] : handles).filter { !$0.isEmpty }.map { name(for: $0, in: names) }
        if people.isEmpty { return "Unnamed conversation" }
        return people.joined(separator: ", ")
    }

    static func name(for handle: String, in names: [String: String]) -> String {
        names[contactKey(handle)] ?? handle
    }

    /// Phone numbers match on their last 10 digits; emails ignore case.
    static func contactKey(_ handle: String) -> String {
        if handle.contains("@") { return handle.lowercased() }
        let digits = handle.filter(\.isNumber)
        return digits.count > 10 ? String(digits.suffix(10)) : digits
    }

    /// Contact names by phone number and email (empty if Contacts access isn't allowed).
    static func contactNames() async -> [String: String] {
        let store = CNContactStore()
        let status = CNContactStore.authorizationStatus(for: .contacts)
        if status == .notDetermined {
            guard (try? await store.requestAccess(for: .contacts)) == true else { return [:] }
        } else if status != .authorized {
            return [:]
        }
        return await Task.detached {
            var out: [String: String] = [:]
            let keys = [CNContactGivenNameKey, CNContactFamilyNameKey, CNContactNicknameKey, CNContactOrganizationNameKey,
                        CNContactPhoneNumbersKey, CNContactEmailAddressesKey] as [CNKeyDescriptor]
            try? store.enumerateContacts(with: CNContactFetchRequest(keysToFetch: keys)) { c, _ in
                var name = [c.givenName, c.familyName].filter { !$0.isEmpty }.joined(separator: " ")
                if name.isEmpty { name = c.nickname.isEmpty ? c.organizationName : c.nickname }
                guard !name.isEmpty else { return }
                for p in c.phoneNumbers { out[contactKey(p.value.stringValue)] = name }
                for e in c.emailAddresses { out[(e.value as String).lowercased()] = name }
            }
            return out
        }.value
    }
}

extension MsgChat {
    mutating func add(_ a: MsgAttachment) {
        count += 1
        size += a.size
        switch a.kind {
        case "Photo": photoSize += a.size
        case "Video": videoSize += a.size
        default: otherSize += a.size
        }
        if a.hasDate { lastDate = max(lastDate, a.date); firstDate = min(firstDate, a.date) }
    }

    func emptied() -> MsgChat {
        MsgChat(id: id, title: title, handles: handles, isGroup: isGroup, groupID: groupID)
    }
}

/// Totals for checking the Messages page against iCloud's number: sizes by kind, year,
/// download state and conversation rank, plus raw database counts that explain gaps.
/// No conversation names, handles, file names or message text.
func writeMessagesReport(to path: String, source: URL = MessagesReader.defaultURL) {
    var lines: [String] = []
    func line(_ s: String) { lines.append(s) }
    func gb(_ n: Int64) -> String { formatBytes(n) }
    do {
        let d = try MessagesReader.load(source)
        let a = d.attachments
        let total = a.reduce(Int64(0)) { $0 + $1.size }
        line("PAGE: attachments \(a.count) total \(gb(total)) filesChecked \(d.filesChecked)")
        let links = a.filter(\.isLink)
        line("  without links: \(a.count - links.count) items, \(gb(total - links.reduce(0) { $0 + $1.size })); links: \(links.count) items, \(gb(links.reduce(0) { $0 + $1.size }))")
        for (label, f) in [("on Mac", { (x: MsgAttachment) in x.onMac == true }), ("not on Mac", { $0.onMac == false }), ("unknown", { $0.onMac == nil })] {
            let s = a.filter(f)
            line("  \(label): \(s.count) items, \(gb(s.reduce(0) { $0 + $1.size })), zero-size \(s.filter { $0.size == 0 }.count)")
        }
        for k in MessagesReader.kindOrder {
            let s = a.filter { $0.kind == k }
            if !s.isEmpty { line("  kind \(k): \(s.count) items, \(gb(s.reduce(0) { $0 + $1.size }))") }
        }
        var years: [Int: (Int, Int64)] = [:]
        for x in a where x.hasDate { let v = years[x.year] ?? (0, 0); years[x.year] = (v.0 + 1, v.1 + x.size) }
        for (y, v) in years.sorted(by: { $0.key > $1.key }) { line("  year \(y): \(v.0) items, \(gb(v.1))") }
        let chats = d.chats.values.sorted { $0.size > $1.size }
        line("  conversations \(chats.count) (groups \(chats.filter(\.isGroup).count)), not in a conversation: \(d.chats[0].map { "\($0.count) items, \(gb($0.size))" } ?? "none")")
        for (i, c) in chats.prefix(10).enumerated() {
            line("  #\(i + 1) \(c.isGroup ? "group" : "1:1"): \(c.count) items, \(gb(c.size)) (videos \(gb(c.videoSize)), photos \(gb(c.photoSize)))")
        }

        // Raw database counts, from a fresh copy.
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("MessagesReport-\(UUID().uuidString)")
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }
        let local = tmp.appendingPathComponent("chat.db")
        try fm.copyItem(at: source, to: local)
        for suffix in ["-wal", "-shm"] where fm.fileExists(atPath: source.path + suffix) {
            try fm.copyItem(atPath: source.path + suffix, toPath: local.path + suffix)
        }
        let db = try SQLiteDB(path: local.path)
        func q(_ label: String, _ sql: String) {
            var out: [String] = []
            do {
                try db.rows(sql) { r in
                    var cols: [String] = []
                    for i in 0..<sqlite3_column_count(r.st) {
                        if r.isNull(i) { cols.append("null"); continue }
                        if sqlite3_column_type(r.st, i) == SQLITE_TEXT { cols.append(r.text(i) ?? ""); continue }
                        let v = r.int(i)
                        cols.append(v > 10_000_000 ? "\(v) (\(gb(v)))" : String(v))
                    }
                    out.append(cols.joined(separator: " | "))
                }
                line("DB \(label): " + (out.count == 1 ? out[0] : "\n    " + out.joined(separator: "\n    ")))
            } catch { line("DB \(label): \(error.localizedDescription)") }
        }
        let ac = db.columns("attachment")
        line("DB attachment columns: \(ac.sorted().joined(separator: ","))")
        line("DB tables: \(db.tables().sorted().joined(separator: ","))")
        q("all attachments [count, bytes]", "SELECT count(*), sum(total_bytes) FROM attachment")
        if ac.contains("hide_attachment") { q("hidden [count, bytes]", "SELECT count(*), sum(total_bytes) FROM attachment WHERE hide_attachment = 1") }
        q("zero/null size [count]", "SELECT count(*) FROM attachment WHERE COALESCE(total_bytes, 0) = 0")
        q("no message link [count, bytes]", "SELECT count(*), sum(total_bytes) FROM attachment WHERE ROWID NOT IN (SELECT attachment_id FROM message_attachment_join)")
        if ac.contains("transfer_state") { q("by transfer_state [state, count, bytes]", "SELECT transfer_state, count(*), sum(total_bytes) FROM attachment GROUP BY 1 ORDER BY 3 DESC") }
        if ac.contains("ck_sync_state") { q("by ck_sync_state [state, count, bytes]", "SELECT ck_sync_state, count(*), sum(total_bytes) FROM attachment GROUP BY 1 ORDER BY 3 DESC") }
        if ac.contains("is_sticker") { q("stickers [count, bytes]", "SELECT count(*), sum(total_bytes) FROM attachment WHERE is_sticker = 1") }
        q("messages [count, with attachments flag]", "SELECT count(*), sum(CASE WHEN cache_has_attachments = 1 THEN 1 ELSE 0 END) FROM message")
        q("message years [year, count]", "SELECT CAST(strftime('%Y', datetime(CASE WHEN date > 100000000000 THEN date / 1000000000 ELSE date END + 978307200, 'unixepoch')) AS INTEGER), count(*) FROM message GROUP BY 1 ORDER BY 1")
        if db.hasTable("chat_recoverable_message_join") {
            q("recently deleted [messages, attachments, bytes]", """
              SELECT (SELECT count(*) FROM chat_recoverable_message_join), count(*), sum(a.total_bytes)
              FROM attachment a JOIN message_attachment_join maj ON maj.attachment_id = a.ROWID
              WHERE maj.message_id IN (SELECT message_id FROM chat_recoverable_message_join)
              """)
        }
        q("by mime prefix [count, bytes]", "SELECT count(*), sum(total_bytes) FROM attachment GROUP BY substr(COALESCE(mime_type,'none'), 1, instr(COALESCE(mime_type,'none') || '/', '/')) ORDER BY 2 DESC")

        // File types: is a Live Photo one row (still only) or two (still + video)?
        let ext = "lower(CASE WHEN instr(COALESCE(transfer_name, filename, ''), '.') > 0 THEN replace(COALESCE(transfer_name, filename, ''), rtrim(COALESCE(transfer_name, filename, ''), replace(COALESCE(transfer_name, filename, ''), '.', '')), '') ELSE '(none)' END)"
        q("by type, shown [uti, ext, count, bytes]", "SELECT COALESCE(uti,'(none)'), \(ext), count(*), sum(total_bytes) FROM attachment WHERE COALESCE(hide_attachment,0) = 0 GROUP BY 1, 2 ORDER BY 4 DESC LIMIT 25")
        if ac.contains("hide_attachment") {
            q("by type, hidden [uti, ext, count, bytes]", "SELECT COALESCE(uti,'(none)'), \(ext), count(*), sum(total_bytes) FROM attachment WHERE hide_attachment = 1 GROUP BY 1, 2 ORDER BY 4 DESC LIMIT 12")
        }
        // Messages carrying both a still and a video with the same base name = Live Photo stored as two rows.
        q("live photo pairs in one message [pairs, still bytes, video bytes]", """
          SELECT count(*), sum(s.total_bytes), sum(v.total_bytes)
          FROM message_attachment_join js JOIN attachment s ON s.ROWID = js.attachment_id
          JOIN message_attachment_join jv ON jv.message_id = js.message_id
          JOIN attachment v ON v.ROWID = jv.attachment_id AND v.ROWID <> s.ROWID
          WHERE (s.mime_type LIKE 'image/%') AND (v.mime_type LIKE 'video/%' OR lower(COALESCE(v.transfer_name, v.filename, '')) LIKE '%.mov')
            AND replace(lower(COALESCE(s.transfer_name,'')), '.heic', '') = replace(lower(COALESCE(v.transfer_name,'')), '.mov', '')
          """)
        q("photos: avg size by ext [ext, count, avg bytes]", "SELECT \(ext), count(*), CAST(avg(total_bytes) AS INTEGER) FROM attachment WHERE mime_type LIKE 'image/%' GROUP BY 1 ORDER BY 2 DESC LIMIT 8")
        q("attribution/user_info present [attribution, user_info, sticker_user_info]", "SELECT sum(attribution_info IS NOT NULL), sum(user_info IS NOT NULL), sum(sticker_user_info IS NOT NULL) FROM attachment")
        // The "not in a conversation" bucket.
        let orphan = "maj.message_id NOT IN (SELECT message_id FROM chat_message_join)"
        q("leftovers [count, bytes]", "SELECT count(*), sum(a.total_bytes) FROM attachment a JOIN message_attachment_join maj ON maj.attachment_id = a.ROWID WHERE \(orphan)")
        q("leftovers by year [year, count, bytes]", """
          SELECT CAST(strftime('%Y', datetime(CASE WHEN m.date > 100000000000 THEN m.date / 1000000000 ELSE m.date END + 978307200, 'unixepoch')) AS INTEGER), count(*), sum(a.total_bytes)
          FROM attachment a JOIN message_attachment_join maj ON maj.attachment_id = a.ROWID JOIN message m ON m.ROWID = maj.message_id
          WHERE \(orphan) GROUP BY 1 ORDER BY 1
          """)
        q("leftovers from me / them [is_from_me, count, bytes]", "SELECT m.is_from_me, count(*), sum(a.total_bytes) FROM attachment a JOIN message_attachment_join maj ON maj.attachment_id = a.ROWID JOIN message m ON m.ROWID = maj.message_id WHERE \(orphan) GROUP BY 1")
        q("leftovers with a sender handle [with handle, no handle]", "SELECT sum(m.handle_id > 0), sum(COALESCE(m.handle_id,0) = 0) FROM attachment a JOIN message_attachment_join maj ON maj.attachment_id = a.ROWID JOIN message m ON m.ROWID = maj.message_id WHERE \(orphan)")
        for t in ["sync_deleted_attachments", "sync_deleted_messages", "sync_deleted_chats", "deleted_messages", "recoverable_message_part", "unsynced_removed_recoverable_messages", "scheduled_messages_pending_cloudkit_delete"] where db.hasTable(t) {
            q("rows in \(t)", "SELECT count(*) FROM \(t)")
        }

        // The 10 biggest attachments, and why one might not show up in a conversation.
        let mcols = db.columns("message")
        func mc(_ c: String) -> String { mcols.contains(c) ? "m.\(c)" : "NULL" }
        func acol(_ c: String) -> String { ac.contains(c) ? "a.\(c)" : "NULL" }
        q("10 biggest [bytes, ext, month, from_me, transfer, ck_sync, hidden, in_chat, chat_style, item_type, assoc_type, retracted, edited, is_empty, system, balloon, msg_ck_sync, has_text, thread_reply, outgoing_flag]", """
          SELECT a.total_bytes, \(ext), strftime('%Y-%m', datetime(CASE WHEN m.date > 100000000000 THEN m.date / 1000000000 ELSE m.date END + 978307200, 'unixepoch')),
                 m.is_from_me, \(acol("transfer_state")), \(acol("ck_sync_state")), \(acol("hide_attachment")),
                 (SELECT count(*) FROM chat_message_join c WHERE c.message_id = m.ROWID),
                 (SELECT ch.style FROM chat_message_join c JOIN chat ch ON ch.ROWID = c.chat_id WHERE c.message_id = m.ROWID LIMIT 1),
                 \(mc("item_type")), \(mc("associated_message_type")), \(mc("date_retracted")) > 0, \(mc("date_edited")) > 0,
                 \(mc("is_empty")), \(mc("is_system_message")), \(mc("balloon_bundle_id")), \(mc("ck_sync_state")),
                 length(COALESCE(m.text, '')) > 0, \(mc("thread_originator_guid")) IS NOT NULL, \(acol("is_outgoing"))
          FROM attachment a JOIN message_attachment_join maj ON maj.attachment_id = a.ROWID JOIN message m ON m.ROWID = maj.message_id
          WHERE COALESCE(a.hide_attachment, 0) = 0 ORDER BY a.total_bytes DESC LIMIT 10
          """)
        q("message columns present", "SELECT '\(["date_retracted", "date_edited", "is_empty", "item_type", "balloon_bundle_id", "thread_originator_guid"].filter { mcols.contains($0) }.joined(separator: ","))'")
        q("by message balloon [balloon, from_me, count, bytes]", "SELECT COALESCE(\(mc("balloon_bundle_id")), '(none)'), m.is_from_me, count(*), sum(a.total_bytes) FROM attachment a JOIN message_attachment_join maj ON maj.attachment_id = a.ROWID JOIN message m ON m.ROWID = maj.message_id WHERE COALESCE(a.hide_attachment,0) = 0 GROUP BY 1, 2 ORDER BY 4 DESC LIMIT 12")
        q("attachments over 1 GB [count, bytes]", "SELECT count(*), sum(total_bytes) FROM attachment WHERE total_bytes >= 1000000000 AND COALESCE(hide_attachment,0) = 0")
        q("chats with a group id [groups, with id]", "SELECT sum(style = 43), sum(style = 43 AND COALESCE(group_id,'') <> '') FROM chat")

        // Where attachment files live on this Mac.
        let msgDir = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Messages").path
        do { line("DISK ~/Library/Messages contains: \(try fm.contentsOfDirectory(atPath: msgDir).sorted().joined(separator: ", "))") }
        catch { line("DISK ~/Library/Messages: \(error.localizedDescription)") }
        do { line("DISK Attachments top level: \(try fm.contentsOfDirectory(atPath: msgDir + "/Attachments").count) entries") }
        catch { line("DISK Attachments: \(error.localizedDescription)") }
        var prefixes: [String: Int] = [:]
        try? db.rows("SELECT filename FROM attachment WHERE filename IS NOT NULL LIMIT 5000") { r in
            guard let f = r.text(0) else { return }
            let parts = f.split(separator: "/").prefix(4).joined(separator: "/")
            prefixes[parts, default: 0] += 1
        }
        line("DB filename folders: " + prefixes.sorted { $0.value > $1.value }.prefix(5).map { "\($0.key) ×\($0.value)" }.joined(separator: "; "))

        // Space the attachment files take on this Mac.
        let dir = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Messages/Attachments")
        var disk: Int64 = 0, files = 0
        if let e = fm.enumerator(at: dir, includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey]) {
            for case let u as URL in e {
                let v = try? u.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey])
                if v?.isRegularFile == true { files += 1; disk += Int64(v?.totalFileAllocatedSize ?? 0) }
            }
        }
        line("DISK Attachments folder: \(files) files, \(gb(disk))")
    } catch {
        line("error: \(error.localizedDescription)")
    }
    try? lines.joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8)
}

/// Where the app keeps its latest Messages report (totals only).
var messagesReportPath: String {
    let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Photos by Size", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appendingPathComponent("messages-report.txt").path
}
