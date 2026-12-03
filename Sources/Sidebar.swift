import SwiftUI

/// What the main area shows.
enum SidebarItem: Hashable {
    case all
    case kind(String)
    case choice(ChoiceFilter)
    case source(String)
    case saveSpace
    case messages

    var title: String {
        switch self {
        case .all: return "All Items"
        case .kind(let k): return SidebarItem.kindTitle(k)
        case .choice(let c):
            switch c {
            case .none: return "Undecided"
            case .any: return "All Items"
            default: return "Marked \(c.rawValue)"
            }
        case .source(let s): return s
        case .saveSpace: return "Save Space"
        case .messages: return "Messages in iCloud"
        }
    }

    static let kindOrder = ["Photo", "Live Photo", "Video", "Slo-mo", "Time-lapse", "Screenshot", "Panorama"]

    static func kindTitle(_ k: String) -> String {
        switch k {
        case "Photo": return "Photos"
        case "Live Photo": return "Live Photos"
        case "Video": return "Videos"
        case "Screenshot": return "Screenshots"
        case "Panorama": return "Panoramas"
        default: return k
        }
    }

    static func kindSymbol(_ k: String) -> String {
        switch k {
        case "Photo": return "photo"
        case "Live Photo": return "livephoto"
        case "Video": return "video"
        case "Slo-mo": return "slowmo"
        case "Time-lapse": return "timelapse"
        case "Screenshot": return "camera.viewfinder"
        case "Panorama": return "pano"
        default: return "photo"
        }
    }

    static func sourceSymbol(_ s: String) -> String {
        switch s {
        case "Camera": return "camera"
        case "Photos import": return "square.and.arrow.down"
        case "Photos app": return "photo.on.rectangle"
        case "Screenshot": return "camera.viewfinder"
        case "Screen recording": return "record.circle"
        case "WhatsApp", "Telegram", "Signal", "Messenger", "Discord": return "bubble.left.and.bubble.right"
        case "Messages": return "message"
        case "AirDrop": return "dot.radiowaves.left.and.right"
        case "FaceTime": return "video.bubble"
        case "Safari": return "safari"
        case "Mail": return "envelope"
        case "Unknown": return "questionmark.circle"
        default: return "app"
        }
    }
}

struct SidebarView: View {
    @Environment(Store.self) private var store
    @State private var allSources = false

    var body: some View {
        let s = store.summary
        List(selection: Binding(get: { store.sidebar }, set: { if let v = $0 { store.sidebar = v } })) {
            Section("Library") {
                row(.all, "photo.on.rectangle.angled", badge: formatBytes(s.total))
                ForEach(SidebarItem.kindOrder + s.kinds.filter { !SidebarItem.kindOrder.contains($0) }, id: \.self) { k in
                    if let size = s.kindSizes[k] {
                        row(.kind(k), SidebarItem.kindSymbol(k), badge: formatBytes(size))
                    }
                }
            }

            Section("Suggestions") {
                row(.saveSpace, "sparkles", tint: .yellow)
            }

            Section("Other iCloud Storage") {
                let m = store.messages
                row(.messages, "message.fill", tint: .green, badge: m.isLoaded ? formatBytes(m.total) : nil)
                    .help("Attachments in your Messages conversations, which iCloud stores apart from Photos")
            }

            Section("Decisions") {
                let counts = Dictionary(uniqueKeysWithValues: Choice.allCases.map { ($0, store.markedCount($0)) })
                row(.choice(.none), "circle.dashed", tint: .secondary,
                    badge: (store.items.count - counts.values.reduce(0, +)).formatted())
                row(.choice(.download), "arrow.down.circle", tint: .blue, badge: counts[.download]!.formatted())
                row(.choice(.keep), "checkmark.circle", tint: .green, badge: counts[.keep]!.formatted())
                row(.choice(.delete), "trash", tint: .red, badge: counts[.delete]!.formatted())
            }

            Section("Sources") {
                let sources = s.sourceSizes.sorted { $0.value > $1.value }.map(\.key)
                ForEach(allSources ? sources : Array(sources.prefix(6)), id: \.self) { src in
                    row(.source(src), SidebarItem.sourceSymbol(src), badge: formatBytes(s.sourceSizes[src] ?? 0))
                }
                if sources.count > 6 {
                    Button(allSources ? "Show Fewer" : "Show All \(sources.count)") {
                        withAnimation { allSources.toggle() }
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .font(.callout)
                    .padding(.leading, 2)
                }
            }
        }
        .listStyle(.sidebar)
    }

    private func row(_ item: SidebarItem, _ symbol: String, tint: Color? = nil, badge: String? = nil) -> some View {
        Label {
            Text(item.title).lineLimit(1)
        } icon: {
            Image(systemName: symbol).foregroundStyle(tint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.tint))
        }
        .badge(badge.map { Text($0).monospacedDigit() })
        .tag(item)
    }
}
