import AppKit
import UnspoolCore
import UserNotifications
import Sparkle

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    private var model: AppModel!
    private var main: MainWindowController!
    private var pendingURLs: [URL] = []
    private var termSource: DispatchSourceSignal?

    func applicationWillFinishLaunching(_ notification: Notification) {
        Theme.applyAppearance()
        UNUserNotificationCenter.current().delegate = self
        NSApp.mainMenu = MainMenu.build()
        // The editor is a plain-text view, which only registers text; Continuity Camera
        // (Insert from iPhone or iPad) stays empty unless the app says it takes pictures and PDFs.
        NSApp.registerServicesMenuSendTypes([],
            returnTypes: [.png, .tiff, .pdf, .init("public.jpeg"), .init("public.heic")])
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // macOS wires up the File menu's camera item at launch and leaves a placeholder title on it.
        DispatchQueue.main.async { CameraMenuItem.retitle(); CameraMenuItem.fill() }
        // `kill`/`pkill` (updates, scripts, logout) quits normally, so the open entry is saved.
        signal(SIGTERM, SIG_IGN)
        let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        term.setEventHandler { NSApp.terminate(nil) }
        term.resume()
        termSource = term
        #if UNSPOOL_HARNESS
        TestHarness.install()
        #endif
        if Settings.needsWelcome {
            // The first launch: the welcome picks the folder, so the journal opens after it.
            WelcomeWindowController.show { [weak self] choice, _ in
                self?.launch()
                if choice == .tour { Tour.shared.start(at: 0) }
            }
        } else {
            launch()
        }
    }

    private func launch() {
        model = AppModel(folder: Settings.folder)
        main = MainWindowController(model: model)
        Tour.shared.attach(main)
        if Settings.lockEnabled { main.lock.lock() }
        main.showWindow(nil)
        main.editor.openToday()
        NSApp.activateUnlessQuiet()
        Reminders.start(model: model)
        for url in pendingURLs { main.handle(url: url) }
        pendingURLs = []
    }

    /// Help › Welcome to Unspool: the same pages again. A different folder picked there is switched to.
    @objc func showWelcome(_ sender: Any?) {
        guard let main else { return }
        let before = main.model.vault.root.standardizedFileURL
        WelcomeWindowController.show { choice, folder in
            if folder.standardizedFileURL != before { main.useFolder(folder) }
            Reminders.reschedule()
            main.showWindow(nil)
            if choice == .tour { Tour.shared.start(at: 0) }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let main else { pendingURLs += urls; return }
        for url in urls { main.handle(url: url) }
    }

    // MARK: Notifications

    /// A reminder while Unspool is in front: shown only if you're not already in it.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        let active = MainActor.assumeIsolated { NSApp.isActive }
        let preview = notification.request.identifier.hasPrefix("unspool.preview.")
        done(active && !preview ? [] : [.banner, .sound])
    }

    /// Clicking a reminder opens today's note, or the goal it's about.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler done: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        let goal = info["goal"] as? String
        let open = info["open"] as? String
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                guard let main = self.main else { return }
                main.showWindow(nil)
                NSApp.activateUnlessQuiet()
                if let goal, let meta = main.model.vault.entries.first(where: { $0.kind == .habit && $0.name == goal }) {
                    main.showGoal(meta)
                } else if open == "goals" {
                    main.showGoalsTab()
                } else {
                    main.editor.openToday()
                }
            }
        }
        done()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        main?.showWindow(nil)
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        main?.editor.adoptHeadingName()
        main?.editor.saveNow()
    }

    func applicationDidResignActive(_ notification: Notification) {
        AppModel.trimMemorySoon(after: 0.5)
        main?.editor.saveNow()
        main?.lock.appDidResignActive()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        CameraMenuItem.fill()
        main?.lock.appDidBecomeActive()
        // Words written on the iPhone (or another Mac) since, for the chart and streak.
        if let model = main?.model, model.activity.reloadOthers() { model.indexDidChange() }
    }
}

/// The whole menu bar, built in code.
@MainActor
enum MainMenu {
    private typealias W = MainWindowController

    static func build() -> NSMenu {
        let bar = NSMenu()
        let name = Settings.appName

        bar.addItem(submenu(name, [
            item("About \(name)", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
            Updates.menuItem(),
            .separator(),
            item("Settings…", #selector(W.showSettings(_:)), ","),
            .separator(),
            item("Lock Now", #selector(W.lockNow(_:)), "l", [.command, .control]),
            .separator(),
            item("Hide \(name)", #selector(NSApplication.hide(_:)), "h"),
            item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            item("Show All", #selector(NSApplication.unhideAllApplications(_:))),
            .separator(),
            item("Quit \(name)", #selector(NSApplication.terminate(_:)), "q"),
        ]))

        bar.addItem(submenu("File", [
            item("New Entry", #selector(W.newEntry(_:)), "n"),
            item("New Person…", #selector(W.newPerson(_:)), "n", [.command, .shift]),
            item("New Goal…", #selector(W.newHabit(_:)), "n", [.command, .option]),
            item("Today", #selector(W.openToday(_:)), "t", [.command, .shift]),
            .separator(),
            item("Quick Open…", #selector(W.quickOpen(_:)), "k"),
            item("Search Notes", #selector(W.searchNotes(_:)), "f", [.command, .shift]),
            item("Note About Someone…", #selector(W.quickDump(_:)), "d", [.command, .shift]),
            item("Memories…", #selector(W.showMemories(_:)), "m", [.command, .shift]),
            item("Insert Now Playing", #selector(W.insertNowPlaying(_:)), "p", [.command, .shift]),
            item("Insert Where I Am", #selector(W.insertWhereIAm(_:))),
            .separator(),
            item("Rename…", #selector(W.renameCurrent(_:)), "r"),
            item("Attach File…", #selector(W.attachFile(_:)), "a", [.command, .shift]),
            item("Record Audio", #selector(W.recordAudio(_:)), "r", [.command, .shift]),
            { let i = NSMenuItem(title: "Insert from iPhone or iPad", action: nil, keyEquivalent: ""); i.identifier = NSMenuItem.importFromDeviceIdentifier; return i }(),
            item("Show in Finder", #selector(W.revealInFinder(_:)), "r", [.command, .option]),
            item("Move to Trash", #selector(W.moveToTrash(_:)), "\u{8}", [.command, .option]),
            .separator(),
            item("Export as PDF…", #selector(W.exportPDF(_:)), "e", [.command, .shift]),
            item("Export as Markdown…", #selector(W.exportMarkdown(_:))),
            item("Export Journal as PDF…", #selector(W.exportJournal(_:))),
            item("Print…", #selector(W.printNote(_:)), "p"),
            .separator(),
            item("Open Folder in Finder", #selector(W.openFolderInFinder(_:))),
            item("Clean Up Unused Attachments…", #selector(W.cleanUpAttachments(_:))),
            .separator(),
            item("Close Window", #selector(NSWindow.performClose(_:)), "w"),
        ]))

        bar.addItem(submenu("Edit", [
            item("Undo", Selector(("undo:")), "z"),
            item("Redo", Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"),
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Delete", #selector(NSText.delete(_:))),
            item("Select All", #selector(NSText.selectAll(_:)), "a"),
            .separator(),
            submenuItem("Find", [
                tagged("Find…", #selector(NSTextView.performFindPanelAction(_:)), 1, "f"),
                tagged("Find and Replace…", #selector(NSTextView.performFindPanelAction(_:)), 12, "f", [.command, .option]),
                tagged("Find Next", #selector(NSTextView.performFindPanelAction(_:)), 2, "g"),
                tagged("Find Previous", #selector(NSTextView.performFindPanelAction(_:)), 3, "g", [.command, .shift]),
                tagged("Use Selection for Find", #selector(NSTextView.performFindPanelAction(_:)), 7, "e"),
                item("Jump to Selection", #selector(NSTextView.centerSelectionInVisibleArea(_:)), "j"),
            ]),
            submenuItem("Spelling and Grammar", [
                item("Show Spelling and Grammar", #selector(NSText.showGuessPanel(_:)), ":"),
                item("Check Document Now", #selector(NSText.checkSpelling(_:)), ";"),
                item("Check Spelling While Typing", #selector(NSTextView.toggleContinuousSpellChecking(_:))),
                item("Correct Spelling Automatically", #selector(W.toggleAutocorrect(_:)), ";", [.command, .option]),
            ]),
            submenuItem("Substitutions", [
                item("Smart Quotes", #selector(NSTextView.toggleAutomaticQuoteSubstitution(_:))),
                item("Smart Dashes", #selector(NSTextView.toggleAutomaticDashSubstitution(_:))),
                item("Text Replacement", #selector(NSTextView.toggleAutomaticTextReplacement(_:))),
            ]),
        ]))

        typealias E = EditorViewController
        bar.addItem(submenu("Format", [
            item("Bold", #selector(E.formatBold(_:)), "b"),
            item("Italic", #selector(E.formatItalic(_:)), "i"),
            item("Underline", #selector(E.formatUnderline(_:)), "u"),
            item("Strikethrough", #selector(E.formatStrike(_:)), "x", [.command, .shift]),
            submenuItem("Highlight", [
                tagged("Yellow", #selector(E.formatHighlight(_:)), 0, "h", [.command, .shift]),
                tagged("Pink", #selector(E.formatHighlight(_:)), 1, ""),
                tagged("Green", #selector(E.formatHighlight(_:)), 2, ""),
                tagged("Blue", #selector(E.formatHighlight(_:)), 3, ""),
                tagged("Purple", #selector(E.formatHighlight(_:)), 4, ""),
            ]),
            item("Code", #selector(E.formatCode(_:)), "c", [.command, .shift]),
            .separator(),
            tagged("Heading 1", #selector(E.formatHeading(_:)), 1, "1"),
            tagged("Heading 2", #selector(E.formatHeading(_:)), 2, "2"),
            tagged("Heading 3", #selector(E.formatHeading(_:)), 3, "3"),
            tagged("Body Text", #selector(E.formatHeading(_:)), 0, "0"),
            .separator(),
            item("List", #selector(E.formatList(_:)), "8", [.command, .shift]),
            item("Checklist", #selector(E.formatChecklist(_:)), "9", [.command, .shift]),
            item("Quote", #selector(E.formatQuote(_:)), "'"),
            item("Link", #selector(E.formatLink(_:)), "l"),
            .separator(),
            submenuItem("Table", [
                item("Insert Table", #selector(E.insertTable(_:))),
                .separator(),
                item("Add Row", #selector(E.addTableRow(_:))),
                item("Add Column", #selector(E.addTableColumn(_:))),
                .separator(),
                item("Delete Row", #selector(E.deleteTableRow(_:))),
                item("Delete Column", #selector(E.deleteTableColumn(_:))),
            ]),
        ]))

        let bigger = item("Bigger", #selector(W.increaseFontSize(_:)), "+")
        let biggerAlt = item("Bigger", #selector(W.increaseFontSize(_:)), "=")
        biggerAlt.isHidden = true
        biggerAlt.allowsKeyEquivalentWhenHidden = true
        bar.addItem(submenu("View", [
            item("Show Sidebar", #selector(W.toggleHistory(_:)), "\\"),
            .separator(),
            item("Calendar", #selector(W.showCalendar(_:)), "y", [.command, .shift]),
            item("Map", #selector(W.showMap(_:))),
            item("All Attachments", #selector(W.showAttachments(_:))),
            .separator(),
            bigger, biggerAlt,
            item("Smaller", #selector(W.decreaseFontSize(_:)), "-"),
            item("Toggle Light/Dark", #selector(W.toggleTheme(_:)), "l", [.command, .shift]),
            .separator(),
            item("Typewriter Scrolling", #selector(W.toggleTypewriter(_:)), "t", [.command, .option]),
            .separator(),
            item("Start Timer", #selector(W.toggleTimer(_:)), "t"),
            item("Reset Timer", #selector(W.resetTimer(_:))),
            .separator(),
            item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
        ]))

        let window = submenu("Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("Zoom", #selector(NSWindow.performZoom(_:))),
            .separator(),
            item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:))),
        ])
        bar.addItem(window)
        NSApp.windowsMenu = window.submenu

        // Filled in as it opens (Welcome, the tour and its chapters).
        let help = submenu("Help", [])
        help.submenu?.delegate = Tour.shared
        bar.addItem(help)
        NSApp.helpMenu = help.submenu
        return bar
    }

    private static func item(_ title: String, _ action: Selector, _ key: String = "",
                             _ mods: NSEvent.ModifierFlags = [.command]) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        if !key.isEmpty { i.keyEquivalentModifierMask = mods }
        return i
    }

    private static func tagged(_ title: String, _ action: Selector, _ tag: Int, _ key: String = "",
                               _ mods: NSEvent.ModifierFlags = [.command]) -> NSMenuItem {
        let i = item(title, action, key, mods)
        i.tag = tag
        return i
    }

    private static func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let top = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let menu = NSMenu(title: title)
        items.forEach(menu.addItem)
        top.submenu = menu
        return top
    }

    private static func submenuItem(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
        submenu(title, items)
    }
}

/// Self-updating (Sparkle): checks the feed in Info.plist (SUFeedURL) about once a day, quietly, and
/// offers a new version when there is one. Updates are signed (SUPublicEDKey); a build without a
/// feed (a local or test build) never checks.
@MainActor
enum Updates {
    static let controller: SPUStandardUpdaterController? = {
        guard let feed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String, !feed.isEmpty,
              ProcessInfo.processInfo.environment["UNSPOOL_HARNESS"] == nil else { return nil }
        return SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
    }()

    static func menuItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Check for Updates…", action: #selector(SPUStandardUpdaterController.checkForUpdates(_:)), keyEquivalent: "")
        item.target = controller
        item.isHidden = controller == nil
        return item
    }
}
