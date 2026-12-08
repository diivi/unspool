import Foundation

/// What the widgets show, written by the app into the shared app-group folder after each save.
struct WidgetData: Codable, Equatable {
    var streak = 0
    var wordsToday = 0
    /// "yyyy-MM-dd" → words, the last 20 weeks.
    var days: [String: Int] = [:]
    var lastEntryName: String?
    var updated = Date.distantPast

    #if os(macOS)
    /// "<team>.unspool": team-prefixed, so the Mac needs no provisioning profile for it. The Makefile
    /// writes it into both Info.plists from the signing certificate; empty when built unsigned.
    static let group = Bundle.main.object(forInfoDictionaryKey: "UnspoolAppGroup") as? String ?? ""
    #else
    static let group = "group.in.divyansh.unspool"
    #endif

    static var url: URL? {
        group.isEmpty ? nil : FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?.appendingPathComponent("widget.json")
    }

    static func load() -> WidgetData {
        guard let url, let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(WidgetData.self, from: data) else { return WidgetData() }
        return decoded
    }

    func save() {
        guard let url = Self.url, let data = try? JSONEncoder().encode(self) else { return }
        try? data.write(to: url, options: .atomic)
    }

    static func dayKey(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    /// 0–4, like the Mac's chart: 750 words is a full square.
    static func level(_ words: Int) -> Int {
        switch words {
        case ..<1: return 0
        case ..<250: return 1
        case ..<500: return 2
        case ..<750: return 3
        default: return 4
        }
    }
}
