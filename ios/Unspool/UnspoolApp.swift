import AppIntents
import UnspoolCore
import SwiftUI

@main
struct UnspoolApp: App {
    @State private var store = Store.shared
    @State private var router = Router.shared
    @State private var lock = LockModel()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
                .environment(router)
                .environment(lock)
                .onOpenURL { router.handle($0, store: store) }
                .task {
                    await store.start()
                    if router.path.isEmpty { router.openToday() }
                    if let vault = store.vault { await Health.sendMacMoods(vault: vault) }
                    #if DEBUG
                    router.watchDebugCommands(store: store)
                    #endif
                }
        }
        .onChange(of: phase) { _, new in
            switch new {
            case .active:
                lock.sceneChanged(to: .active)
                store.rescan()
                if let vault = store.vault { Task { await Health.sendMacMoods(vault: vault) } }
            case .inactive: lock.sceneChanged(to: .inactive)
            case .background: lock.sceneChanged(to: .background)
            @unknown default: break
            }
        }
    }
}

struct RootView: View {
    @Environment(Store.self) private var store
    @Environment(Router.self) private var router
    @Environment(LockModel.self) private var lock
    @AppStorage("theme") private var theme = "system"

    var body: some View {
        @Bindable var router = router
        Group {
            if store.vault == nil {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(Theme.background))
            } else {
                NavigationStack(path: $router.path) {
                    HomeView()
                        .navigationDestination(for: Route.self) { route in
                            switch route {
                            case .tag(let key): TagView(key: key)
                            default: EditorScreen(route: route).id(route)
                            }
                        }
                }
            }
        }
        .preferredColorScheme(theme == "light" ? .light : theme == "dark" ? .dark : nil)
        .overlay {
            if lock.locked || lock.obscured { LockView().transition(.opacity) }
        }
        .animation(.easeOut(duration: 0.2), value: lock.locked || lock.obscured)
    }
}

extension Store {
    static let shared = Store()
}

extension Router {
    static let shared = Router()
}

// MARK: Siri, Shortcuts, the Action button

struct OpenTodayIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Today's Page"
    static let description = IntentDescription("Opens today's entry in Unspool, or a fresh page.")
    static let openAppWhenRun = true

    @MainActor func perform() async throws -> some IntentResult {
        Router.shared.openToday()
        return .result()
    }
}

struct NewEntryIntent: AppIntent {
    static let title: LocalizedStringResource = "New Unspool Entry"
    static let openAppWhenRun = true

    @MainActor func perform() async throws -> some IntentResult {
        Router.shared.path = [.newEntry]
        return .result()
    }
}

struct AddToTodayIntent: AppIntent {
    static let title: LocalizedStringResource = "Add to Today's Page"
    static let description = IntentDescription("Adds a line to the end of today's Unspool entry without opening the app.")

    @Parameter(title: "Text", inputOptions: String.IntentInputOptions(multiline: true))
    var text: String

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        await Store.shared.start()
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return .result(dialog: "Nothing to add.") }
        try Store.shared.appendToToday(line)
        return .result(dialog: "Added to today's page.")
    }
}

struct UnspoolShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: OpenTodayIntent(), phrases: ["Journal in \(.applicationName)", "Open \(.applicationName)"],
                    shortTitle: "Today's Page", systemImageName: "square.and.pencil")
        AppShortcut(intent: AddToTodayIntent(), phrases: ["Add to \(.applicationName)", "Note in \(.applicationName)"],
                    shortTitle: "Add to Today", systemImageName: "text.append")
        AppShortcut(intent: NewEntryIntent(), phrases: ["New \(.applicationName) entry"],
                    shortTitle: "New Entry", systemImageName: "plus")
    }
}
