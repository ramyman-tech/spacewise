import Foundation

/// The thresholds behind Save Space, editable in Settings → Suggestions.
struct SuggestionSettings: Codable, Equatable, Sendable {
    var bigVideoMB = 300
    var oldVideoYears = 3
    var oldVideoMB = 100
    var screenshotDays = 30
    var bigPhotoMB = 25
    var clipSeconds = 3
    var groupMinMB = 100
    var off: Set<String> = []   // rules turned off, by id

    static let rules: [(id: String, title: String)] = [
        ("dupes", "Duplicates"), ("bigvideos", "Big videos"), ("oldvideos", "Old videos"),
        ("slowmo", "Slo-mo and time-lapse"), ("screenshots", "Old screenshots"),
        ("bigphotos", "Very large photos"), ("chat", "Saved from chat apps"), ("clips", "Accidental clips"),
    ]

    func on(_ id: String) -> Bool { !off.contains(id) }

    static func load() -> SuggestionSettings {
        guard let data = UserDefaults.standard.data(forKey: "suggestionSettings"),
              let s = try? JSONDecoder().decode(SuggestionSettings.self, from: data) else { return SuggestionSettings() }
        return s
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: "suggestionSettings") }
    }
}
