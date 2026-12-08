import UnspoolCore
#if canImport(JournalingSuggestions)
import JournalingSuggestions
#endif
import SwiftUI

struct SettingsView: View {
    @Environment(Store.self) private var store
    @Environment(LockModel.self) private var lock
    @Environment(\.dismiss) private var dismiss
    @AppStorage("font") private var font = "sans"
    @AppStorage("fontSize") private var fontSize = 18.0
    @AppStorage("theme") private var theme = "system"
    @AppStorage("liveMarkdown") private var liveMarkdown = true
    @AppStorage("lockEnabled") private var lockEnabled = false
    @AppStorage("lockAfter") private var lockAfter = 0.0
    @AppStorage("saveMoodsToHealth") private var saveMoods = true

    var body: some View {
        NavigationStack {
            Form {
                Section("Writing") {
                    Picker("Font", selection: $font) {
                        Text("Sans").tag("sans")
                        Text("Serif").tag("serif")
                        Text("Mono").tag("mono")
                        Text("Rounded").tag("rounded")
                    }
                    Stepper("Size \(Int(fontSize))", value: $fontSize, in: 14...28)
                    Text("The quick thought drifts by.")
                        .font(Font(Theme.font(for: font, size: fontSize)))
                        .foregroundStyle(.secondary)
                    Toggle("Live Markdown", isOn: $liveMarkdown)
                    Picker("Appearance", selection: $theme) {
                        Text("System").tag("system")
                        Text("Light").tag("light")
                        Text("Dark").tag("dark")
                    }
                }

                Section {
                    Toggle("Lock with Face ID", isOn: Binding(get: { lockEnabled }, set: { lockEnabled = $0; lock.setEnabled($0) }))
                    if lockEnabled {
                        Picker("Lock After", selection: $lockAfter) {
                            Text("Immediately").tag(0.0)
                            Text("1 Minute").tag(60.0)
                            Text("5 Minutes").tag(300.0)
                            Text("1 Hour").tag(3600.0)
                        }
                    }
                } header: { Text("Privacy") } footer: { Text("The journal is hidden in the app switcher while locking is on.") }

                Section {
                    LabeledContent("Notifications", value: scheduleName)
                    Button("Open Notification Settings") {
                        if let url = URL(string: UIApplication.openNotificationSettingsURLString) { UIApplication.shared.open(url) }
                    }
                } header: { Text("Journaling Suggestions") } footer: {
                    Text("iPhone suggests moments to write about (photos, places, workouts, music, people). Pick one with ✨ while writing. To have its reminders open Unspool: Settings ▸ Notifications ▸ Journaling Suggestions ▸ Open Notifications With.")
                }

                if Health.available {
                    Section {
                        Toggle("Save Moods to Apple Health", isOn: $saveMoods)
                    } header: { Text("Health") } footer: { Text("Moods always go in the entry as #mood tags.") }
                }

                Section {
                    LabeledContent("Folder", value: store.location == .iCloud ? "iCloud Drive ▸ Unspool" : "On This iPhone")
                    LabeledContent("Entries", value: "\(store.entries.filter { $0.kind == .journal }.count)")
                    LabeledContent("People", value: "\(store.entries.filter { $0.kind == .person }.count)")
                    if store.downloading > 0 { LabeledContent("Downloading", value: "\(store.downloading)") }
                } header: { Text("Journal") } footer: {
                    Text(store.location == .iCloud
                         ? "Plain markdown files, the same folder Unspool on your Mac uses. They're also in the Files app under iCloud Drive ▸ Unspool."
                         : "Turn on iCloud Drive for Unspool in Settings ▸ your name ▸ iCloud to share the journal with your Mac.")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", systemImage: "checkmark") { dismiss() } } }
        }
    }

    private var scheduleName: String {
        #if canImport(JournalingSuggestions)
        switch JournalingSuggestionsConfiguration().notificationSchedule {
        case .smart: "Smart"
        case .custom: "Custom"
        default: "Off"
        }
        #else
        "iPhone only"
        #endif
    }
}

/// Over everything while locked.
struct LockView: View {
    @Environment(LockModel.self) private var lock

    var body: some View {
        ZStack {
            Rectangle().fill(.ultraThickMaterial).ignoresSafeArea()
            VStack(spacing: 18) {
                Image(systemName: "lock.fill").font(.system(size: 36)).foregroundStyle(.secondary)
                Text("Unspool is locked").font(.headline)
                if lock.locked {
                    Button("Unlock", systemImage: "faceid") { lock.unlock() }
                        .buttonStyle(.glassProminent)
                }
            }
        }
    }
}
