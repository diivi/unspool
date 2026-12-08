import Foundation

/// Preferences on this device (not synced: a phone wants a different size than the Mac).
enum Settings {
    private static let d = UserDefaults.standard

    static var font: String {
        get { d.string(forKey: "font") ?? "sans" }
        set { d.set(newValue, forKey: "font") }
    }
    static var fontSize: CGFloat {
        get { let v = d.double(forKey: "fontSize"); return v > 0 ? v : 18 }
        set { d.set(Double(newValue), forKey: "fontSize") }
    }
    /// "system", "light", "dark".
    static var theme: String {
        get { d.string(forKey: "theme") ?? "system" }
        set { d.set(newValue, forKey: "theme") }
    }
    static var liveMarkdown: Bool {
        get { d.object(forKey: "liveMarkdown") as? Bool ?? true }
        set { d.set(newValue, forKey: "liveMarkdown") }
    }
    static var lockEnabled: Bool {
        get { d.bool(forKey: "lockEnabled") }
        set { d.set(newValue, forKey: "lockEnabled") }
    }
    /// Seconds in the background before Face ID is asked again. 0 = every time.
    static var lockAfter: Double {
        get { d.object(forKey: "lockAfter") as? Double ?? 0 }
        set { d.set(newValue, forKey: "lockAfter") }
    }
    /// Journal | People | Tags.
    static var homeTab: String {
        get { d.string(forKey: "homeTab") ?? "journal" }
        set { d.set(newValue, forKey: "homeTab") }
    }
    /// "updated", "created", "name".
    static var sort: String {
        get { d.string(forKey: "sort") ?? "updated" }
        set { d.set(newValue, forKey: "sort") }
    }
    /// A short id for this device's activity file (".unspool/activity-ios-xxxx.json").
    static var deviceID: String {
        if let id = d.string(forKey: "deviceID") { return id }
        let id = "ios-" + UUID().uuidString.prefix(8).lowercased()
        d.set(id, forKey: "deviceID")
        return id
    }
}
