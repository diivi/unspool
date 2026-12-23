#if UNSPOOL_HARNESS
import AppKit
import PencilKit
import AVKit
import UserNotifications
import UnspoolCore

/// Test-only driver, compiled in only by `make harness` (never in the normal build).
/// Set UNSPOOL_HARNESS=<dir>, write commands to <dir>/cmd, send SIGUSR1; it runs them
/// and writes <dir>/done. Commands:
///   type <text> · key <return|esc|up|down|tab|backspace|cmd+k|cmd+shift+d|…>
///   wait <seconds> · url <url> · action <selector:> · snap <file.png> · snapall <prefix>
///   eval <what>   (prints state into <dir>/out)
@MainActor
enum TestHarness {
    private static var source: DispatchSourceSignal?
    private static var dir = ""

    static func install() {
        guard let d = ProcessInfo.processInfo.environment["UNSPOOL_HARNESS"] else { return }
        dir = d
        signal(SIGUSR1, SIG_IGN)
        let s = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        s.setEventHandler { MainActor.assumeIsolated { run() } }
        s.resume()
        source = s
        try? "\(getpid())".write(toFile: dir + "/pid", atomically: true, encoding: .utf8)
    }

    private static func run() {
        try? FileManager.default.removeItem(atPath: dir + "/done")
        try? FileManager.default.removeItem(atPath: dir + "/out")
        let script = (try? String(contentsOfFile: dir + "/cmd", encoding: .utf8)) ?? ""
        step(script.split(separator: "\n").map(String.init), 0)
    }

    private static func step(_ lines: [String], _ i: Int) {
        guard i < lines.count else {
            try? "ok".write(toFile: dir + "/done", atomically: true, encoding: .utf8)
            return
        }
        let line = lines[i]
        let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
        let cmd = parts.first ?? ""
        let arg = parts.count > 1 ? parts[1] : ""
        var delay = 0.15
        switch cmd {
        case "type":
            for ch in arg.replacingOccurrences(of: "\\n", with: "\n") { post(chars: String(ch), keyCode: ch == "\n" ? 36 : 0, mods: []) }
            delay = 0.3
        case "key": key(arg)
        case "slowtype":
            // Types like a person: one character at a time, a little uneven, longer after spaces.
            let chars = Array(arg.replacingOccurrences(of: "\\n", with: "\n"))
            var t = 0.0
            for ch in chars {
                DispatchQueue.main.asyncAfter(deadline: .now() + t) {
                    MainActor.assumeIsolated { post(chars: String(ch), keyCode: ch == "\n" ? 36 : 0, mods: []) }
                }
                t += (ch == " " ? 0.11 : 0.055) + Double.random(in: 0...0.04)
            }
            delay = t + 0.2
        case "wait": delay = Double(arg) ?? 0.5
        case "url": if let url = URL(string: arg) { NSApp.delegate?.application?(NSApp, open: [url]) }
        case "action":
            let main = NSApp.windows.compactMap { $0.windowController as? MainWindowController }.first
            let sel = Selector(arg)
            if main?.responds(to: sel) == true { NSApp.sendAction(sel, to: main, from: nil) } else { NSApp.sendAction(sel, to: nil, from: nil) }
        case "snap": snap(NSApp.windows.first { $0.isVisible && $0.contentViewController != nil && $0.frame.width > 500 }, to: arg)
        case "snapall":
            for (n, w) in NSApp.windows.enumerated() where w.isVisible { snap(w, to: "\(arg)-\(n).png") }
        case "eval": append(eval(arg))
        case "settings":
            // settings <pane> <path>: opens Settings on a pane and snaps it.
            let bits = arg.split(separator: " ", maxSplits: 1).map(String.init)
            if let main = NSApp.windows.compactMap({ $0.windowController as? MainWindowController }).first {
                SettingsWindowController.shared.show(main: main, pane: Int(bits[0]) ?? 0)
                let path = bits.count > 1 ? bits[1] : "/tmp/s.png"
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { snap(SettingsWindowController.shared.window, to: path) }
            }
            delay = 1.0
        case "mark": FileHandle.standardError.write("DIAG mark \(arg)\n".data(using: .utf8)!)
        case "clickpanel":
            // Click row N of the visible picker panel with a real mouse event.
            if let panel = NSApp.windows.first(where: { $0 is PickerPanel && $0.isVisible }),
               let table = panel.contentView?.firstSubview(of: NSTableView.self) {
                let rect = table.rect(ofRow: Int(arg) ?? 0)
                let p = table.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    if let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                        NSApp.postEvent(e, atStart: false)
                    }
                }
            } else { append("no panel") }
        case "click", "dblclick":
            // Real mouse clicks on the middle of the first occurrence of a word in the editor.
            guard let main = NSApp.windows.compactMap({ $0.windowController as? MainWindowController }).first,
                  let tv = main.editor.textView, let lm = tv.layoutManager, let tc = tv.textContainer, let window = tv.window else { break }
            let r = (tv.string as NSString).range(of: arg)
            guard r.location != NSNotFound else { append("no word"); break }
            let glyphs = lm.glyphRange(forCharacterRange: NSRange(location: r.location + r.length / 2, length: 1), actualCharacterRange: nil)
            var rect = lm.boundingRect(forGlyphRange: glyphs, in: tc)
            rect.origin.x += tv.textContainerOrigin.x
            rect.origin.y += tv.textContainerOrigin.y
            let p = tv.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
            let clicks = cmd == "click" ? [1] : [1, 2]
            for n in clicks {
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    if let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: n, pressure: 1) {
                        NSApp.postEvent(e, atStart: false)
                    }
                }
            }
        default: break
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated { step(lines, i + 1) } }
    }

    private static var scrollLog: [String] = []
    private static var observers: [NSObjectProtocol] = []

    private static func append(_ s: String) {
        let path = dir + "/out"
        let old = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        try? (old + s + "\n").write(toFile: path, atomically: true, encoding: .utf8)
    }

    private static func eval(_ what: String) -> String {
        if what == "threadinfo" { return WelcomeWindowController.shown?.threadInfo() ?? "no welcome" }
        if what.hasPrefix("threadpoints ") {
            guard let w = WelcomeWindowController.shown else { return "no welcome" }
            let text = w.threadPoints().map { "\($0.x) \($0.y)" }.joined(separator: "\n")
            try? text.write(toFile: String(what.dropFirst(13)), atomically: true, encoding: .utf8)
            return "ok"
        }
        if what.hasPrefix("welcome") {
            guard let w = WelcomeWindowController.shown else { return "no welcome" }
            if let n = Int(what.dropFirst(8)) { w.jump(to: n) }
            return "\(w.window!.windowNumber)"
        }
        guard let main = NSApp.windows.compactMap({ $0.windowController as? MainWindowController }).first else { return "no window" }
        switch what {
        case let c where c.hasPrefix("tour "):
            if c == "tour finish" { Tour.shared.debugFinish() } else if c == "tour bin" { Tour.shared.debugEnd(delete: true) } else if c == "tour pause" { Tour.shared.pause() } else { Tour.shared.start(at: Int(c.dropFirst(5)) ?? 0) }
            return "ok"
        case "front": NSApp.activate(); main.window?.makeKeyAndOrderFront(nil); return "ok"
        case "cameraborrow":
            let m = main.makeAddMenu()
            let it = m.items.first { $0.identifier == NSMenuItem.importFromDeviceIdentifier }
            NSApp.mainMenu?.update(); m.update()
            let during = "in+ \(it != nil) title \(it?.title ?? "-") enabled \(it?.isEnabled ?? false)"
            CameraMenuItem.giveBack()
            return during
        case "camerasketch":
            // What Add Sketch hands back: a PNG plus the PencilKit strokes.
            var pts: [PKStrokePoint] = []
            for i in 0..<20 {
                let at = CGPoint(x: CGFloat(300 + i * 10), y: CGFloat(500 + (i % 5) * 8))
                pts.append(PKStrokePoint(location: at, timeOffset: Double(i) * 0.01, size: CGSize(width: 4, height: 4), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2))
            }
            let drawing = PKDrawing(strokes: [PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: pts, creationDate: Date()))])
            let img = drawing.image(from: drawing.bounds, scale: 3)
            let pb = NSPasteboard(name: .init("unspool-test-sketch"))
            pb.clearContents()
            pb.setData(NSBitmapImageRep(data: img.tiffRepresentation!)!.representation(using: .png, properties: [:]), forType: .png)
            pb.setData(drawing.dataRepresentation(), forType: .init("com.apple.drawing"))
            let tv = main.editor.textView!
            return "read \(tv.readSelection(from: pb))"
        case "cameraitem":
            func find(_ m: NSMenu?) -> [NSMenuItem] { (m?.items ?? []).flatMap { ($0.identifier == NSMenuItem.importFromDeviceIdentifier ? [$0] : []) + find($0.submenu) } }
            return find(NSApp.mainMenu).map { "\($0.title) action \($0.action.map(NSStringFromSelector) ?? "nil") target \(String(describing: $0.target)) sub \($0.submenu?.items.map(\.title) ?? []) subdel \(String(describing: $0.submenu?.delegate)) subtitle \($0.submenu?.title ?? "")" }.joined(separator: " | ") + " methods " + {
                guard let c = NSClassFromString("SidecarMenuController") else { return "none" }
                var n: UInt32 = 0; var out: [String] = []
                if let ms = class_copyMethodList(c, &n) { for i in 0..<Int(n) { out.append(NSStringFromSelector(method_getName(ms[i]))) } }
                if let ms = class_copyMethodList(object_getClass(c), &n) { for i in 0..<Int(n) { out.append("+" + NSStringFromSelector(method_getName(ms[i]))) } }
                return out.joined(separator: ",")
            }()
        case let c where c.hasPrefix("cameramenu"):
            // Opens a menu with the Continuity Camera item, reads what macOS put in it, closes it.
            let menu: NSMenu
            if c.hasSuffix("file") {
                guard let file = NSApp.mainMenu?.items.first(where: { $0.title == "File" })?.submenu else { return "no file menu" }
                menu = file
            } else { menu = main.makeAddMenu() }
            NSApp.activate(ignoringOtherApps: true); main.window?.makeKeyAndOrderFront(nil)
            var info = "fr \(main.window?.firstResponder.map { String(describing: type(of: $0)) } ?? "nil") key \(main.window?.isKeyWindow ?? false)"
            let timer = Timer(timeInterval: 2.5, repeats: false) { _ in
                if let item = menu.items.first(where: { $0.identifier == NSMenuItem.importFromDeviceIdentifier }) {
                    info += " enabled \(item.isEnabled) hidden \(item.isHidden) sub \(item.submenu?.items.map { $0.title } ?? [])"
                } else { info += " no item; titles \(menu.items.map { $0.title })" }
                menu.cancelTracking()
            }
            RunLoop.main.add(timer, forMode: .common)
            menu.popUp(positioning: nil, at: NSPoint(x: 100, y: 100), in: main.window?.contentView)
            return info
        case let c where c.hasPrefix("winsize "):
            let n = c.split(separator: " ").compactMap { Double($0) }
            if n.count == 2, let w = main.window, let screen = w.screen {
                let f = screen.visibleFrame
                w.setFrame(NSRect(x: f.midX - n[0] / 2, y: f.midY - n[1] / 2, width: n[0], height: n[1]), display: true)
            }
            return "ok"
        case "sidebar on": if !main.isSidebarShown { main.toggleHistory(nil) }; return "ok"
        case "sidebar off": if main.isSidebarShown { main.toggleHistory(nil) }; return "ok"
        case "theme light": main.setTheme("light"); return "ok"
        case "theme dark": main.setTheme("dark"); return "ok"
        case let c where c.hasPrefix("fontsize "): main.setFontSize(CGFloat(Double(c.dropFirst(9)) ?? 18)); return "ok"
        case let c where c.hasPrefix("menu "):
            // menu <plus|chart> <key,key,…>: opens that menu, then presses the keys one by one
            // (timers in the common modes keep firing while the menu tracks).
            let bits = c.split(separator: " ").map(String.init)
            let keys = bits.count > 2 ? bits[2].split(separator: ",").map(String.init) : []
            let button: NSControl? = bits[1] == "plus" ? main.addButtonView as? NSControl : main.sidebar.chartTitleButton
            for (n, k) in keys.enumerated() {
                let t = Timer(timeInterval: 0.7 + Double(n) * 0.32, repeats: false) { _ in MainActor.assumeIsolated { key(k) } }
                RunLoop.main.add(t, forMode: .common)
            }
            DispatchQueue.main.async { button?.performClick(nil) }
            return "ok"
        case "winframe": return "\(main.window!.frame)"
        case let c where c.hasPrefix("insertline "): main.editor.insertLine(String(c.dropFirst(11))); return "ok"
        case "setwin": return "\(SettingsWindowController.shared.window?.windowNumber ?? -1) \(SettingsWindowController.shared.window?.frame ?? .zero)"
        case "closesettings": SettingsWindowController.shared.window?.orderOut(nil); return "ok"
        case "goalstab": main.showGoalsTab(); return "ok"
        case "chartjournal": Settings.chartView = "journal"; main.sidebar.reload(); return "ok"
        case "hint": main.editor.textView.placeholderHint = EditorViewController.firstNotesHint; return "ok"
        case "nudge": main.editor.textView.onNudge?(); return main.editor.textView.placeholder
        case let c where c.hasPrefix("openlink "): main.editor.openLink(String(c.dropFirst(9))); return "ok"
        case let c where c.hasPrefix("pastelink "): return URL(string: String(c.dropFirst(10))).map { main.editor.pasteLinkCard($0) ? "ok" : "not on an empty line" } ?? "bad url"
        case let c where c.hasPrefix("chartview "): Settings.chartView = String(c.dropFirst(10)); main.sidebar.reload(); return "ok"
        case let c where c.hasPrefix("swatch "):
            // Clicks the tag color swatch with this name in Settings.
            let name = String(c.dropFirst(7))
            let b = Onboarding.find(in: SettingsWindowController.shared.window?.contentView) { ($0 as? NSButton)?.toolTip == name } as? NSButton
            b?.performClick(nil)
            return b == nil ? "no swatch" : "ok"
        case "journaltab": main.showJournalTab(); return "ok"
        case "chartframe":
            // The chart's frame in window points, from the top-left.
            let chart = main.sidebar.chartForTests
            let r = chart.convert(chart.bounds, to: nil)
            return "\(Int(r.minX)) \(Int(main.window!.contentView!.bounds.height - r.maxY)) \(Int(r.width)) \(Int(r.height))"
        case let c where c.hasPrefix("insertplace "):
            // insertplace <lat> <lon> <name…>
            let b = c.split(separator: " ", maxSplits: 3).map(String.init)
            main.editor.insertPlace(Place(name: b[3], latitude: Double(b[1]) ?? 0, longitude: Double(b[2]) ?? 0)); return "ok"
        case let c where c.hasPrefix("clickday "):
            // A click on the chart's square for the day `n` days ago.
            let chart = main.sidebar.chartForTests
            guard let r = chart.debugRect(daysAgo: Int(c.dropFirst(9)) ?? 0), let window = chart.window else { return "no square" }
            let p = chart.convert(NSPoint(x: r.midX, y: r.midY), to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                    NSApp.postEvent(e, atStart: false)
                }
            }
            return "ok"
        case "kids": return (main.window?.childWindows ?? []).filter(\.isVisible).map { "\($0.windowNumber) " + NSStringFromRect($0.frame) }.joined(separator: ";")
        case "tourwin": return "\(Tour.shared.cardWindow?.windowNumber ?? -1) frame \(NSStringFromRect(Tour.shared.cardWindow?.frame ?? .zero)) running \(Tour.shared.isRunning) step \(Settings.tourStep ?? -1) done \(Settings.tourDone.sorted()) made \(Settings.tourMade.count)"
        case "text": return main.editor.textView.string
        case let c where c.hasPrefix("insertpics "):
            let tv = main.editor.textView!
            tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
            main.editor.insertAttachments(c.dropFirst(11).split(separator: ",").map(String.init), at: (tv.string as NSString).length)
            main.editor.saveNow()
            return "ok"
        case let c where c.hasPrefix("fold "):
            let tv = main.editor.textView!
            let r = (tv.string as NSString).range(of: String(c.dropFirst(5)))
            guard r.location != NSNotFound else { return "no heading" }
            tv.toggleFold((tv.string as NSString).lineRange(for: r).location)
            return "folded \(tv.isFolded((tv.string as NSString).lineRange(for: r).location))"
        case "pin": main.togglePin(nil); return "pinned \(main.editor.isPinned)"
        case let c where c.hasPrefix("content "): main.sidebar.showContent(String(c.dropFirst(8))); return main.sidebar.listedNames().joined(separator: ", ")
        case "listed": return main.sidebar.listedNames().joined(separator: ", ")
        case "calendar": main.showCalendar(nil); return "ok"
        case "map": main.showMap(nil); return "ok"
        case "files": main.showAttachments(nil); return "ok"
        case let c where c.hasPrefix("exportpdf "):
            let storage = main.editor.textView.textStorage!
            let ok = Exporter.pdf([(main.editor.entry.name, main.editor.date, DocumentCodec.markdown(from: storage))], vault: main.model.vault, to: URL(fileURLWithPath: String(c.dropFirst(10))))
            return ok ? "ok" : "failed"
        case let c where c.hasPrefix("transcribe "):
            let name = String(c.dropFirst(11))
            main.recorder.transcribe(main.model.vault.attachmentURL(named: name), name: name)
            return "started"
        case let c where c.hasPrefix("insert "):
            let tv = main.editor.textView!
            for ch in c.dropFirst(7) { tv.insertText(String(ch), replacementRange: tv.selectedRange()) }
            return "ok"
        case "tab": main.editor.textView.insertTab(nil); return NSStringFromRange(main.editor.textView.selectedRange())
        case let c where c.hasPrefix("camerapdf "):
            // What Continuity Camera's Scan Documents hands back: a PDF on a pasteboard.
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: String(c.dropFirst(10)))) else { return "no file" }
            let pb = NSPasteboard(name: .init("unspool-test-camera"))
            pb.clearContents()
            pb.setData(data, forType: .pdf)
            let tv = main.editor.textView!
            let requestor = tv.validRequestor(forSendType: nil, returnType: .pdf)
            return "requestor \(requestor != nil) read \(tv.readSelection(from: pb))"
        case "audio":
            guard let storage = main.editor.textView.textStorage else { return "?" }
            var out = "no audio"
            storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { v, _, _ in
                if let cell = (v as? NSTextAttachment)?.attachmentCell as? AudioAttachmentCell { out = "playing \(cell.isPlaying)" }
            }
            return out
        case let c where c.hasPrefix("fragof "):
            let tv = main.editor.textView!
            let r = (tv.string as NSString).range(of: String(c.dropFirst(7)))
            guard r.location != NSNotFound, let lm = tv.layoutManager else { return "no text" }
            let g = lm.glyphIndexForCharacter(at: r.location)
            return "frag \(NSStringFromRect(lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil))) used \(NSStringFromRect(lm.lineFragmentUsedRect(forGlyphAt: g, effectiveRange: nil))) total \(NSStringFromRect(lm.usedRect(for: tv.textContainer!)))"
        case "frags":
            let tv = main.editor.textView!
            guard let lm = tv.layoutManager else { return "" }
            var out: [String] = []
            let ns = tv.string as NSString
            lm.enumerateLineFragments(forGlyphRange: lm.glyphRange(for: tv.textContainer!)) { rect, used, _, glyphs, _ in
                let chars = lm.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
                let text = ns.substring(with: chars).replacingOccurrences(of: "\n", with: "⏎").replacingOccurrences(of: "\u{FFFC}", with: "▣")
                out.append("y\(Int(rect.minY)) h\(Int(rect.height)) w\(Int(used.width)) [\(text.prefix(24))]")
            }
            return out.joined(separator: "\n")
        case "math": return main.editor.textView.mathAnswer.map { "\($0.at) \($0.text)" } ?? "none"
        case "sel": return NSStringFromRange(main.editor.textView.selectedRange())
        case let c where c.hasPrefix("caretafter "):
            let tv = main.editor.textView!
            let r = (tv.string as NSString).range(of: String(c.dropFirst(11)))
            guard r.location != NSNotFound else { return "no text" }
            tv.setSelectedRange(NSRange(location: NSMaxRange(r), length: 0))
            return "ok"
        case "videostate":
            let pv = main.editor.textView.subviews.compactMap { $0 as? AVPlayerView }.first
            return pv.map { "player \(NSStringFromRect($0.frame)) rate \($0.player?.rate ?? -1) t \(String(format: "%.1f", $0.player?.currentTime().seconds ?? -1))" } ?? "no player"
        case let c where c.hasPrefix("scrollto "):
            let tv = main.editor.textView!
            let r = (tv.string as NSString).range(of: String(c.dropFirst(9)))
            guard r.location != NSNotFound, let lm = tv.layoutManager, let tc = tv.textContainer else { return "no text" }
            let rect = lm.boundingRect(forGlyphRange: lm.glyphRange(forCharacterRange: r, actualCharacterRange: nil), in: tc)
            tv.scroll(NSPoint(x: 0, y: max(0, rect.minY + tv.textContainerOrigin.y - 90)))
            return "ok"
        case let c where c.hasPrefix("clickcard "):
            // clickcard <n> <fx> <fy>: a real click at a fraction of the n-th card (0-based).
            let parts = c.dropFirst(10).split(separator: " ").compactMap { Double($0) }
            guard parts.count == 3, let tv = main.editor.textView, let storage = tv.textStorage, let window = tv.window else { return "usage" }
            var hits: [Int] = []
            storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { v, r, _ in if v != nil { hits.append(r.location) } }
            guard Int(parts[0]) < hits.count, let rect = main.editor.cardRect(at: hits[Int(parts[0])]) else { return "no card" }
            let p = tv.convert(NSPoint(x: rect.minX + rect.width * parts[1], y: rect.minY + rect.height * parts[2]), to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                    NSApp.postEvent(e, atStart: false)
                }
            }
            return "ok"
        case let c where c.hasPrefix("accent "):
            main.setAccent(String(c.dropFirst(7)))
            return "accent \(Settings.accent)"
        case "reminders":
            Settings.dailyReminder = true
            Settings.goalNudges = true
            return Reminders.requests(model: main.model).map { r in
                let when = (r.trigger as? UNCalendarNotificationTrigger)?.dateComponents
                return "\(r.identifier) @\(when?.day ?? 0) \(when?.hour ?? 0):\(when?.minute ?? 0) | \(r.content.title) | \(r.content.body.replacingOccurrences(of: "\n", with: " / "))"
            }.joined(separator: "\n")
        case "cursorprobe":
            // Puts the real mouse on the sidebar button, toggles the sidebar, and lists every
            // moment the cursor isn't the arrow (and what view is under the mouse then).
            guard let win = main.window, let frame = win.contentView?.superview else { return "no frame" }
            func find(_ v: NSView) -> NSView? {
                if let c = v as? NSControl, c.action == #selector(MainWindowController.toggleHistory(_:)) { return c }
                for s in v.subviews { if let f = find(s) { return f } }
                return nil
            }
            guard let button = find(frame) else { return "no button" }
            let inWin = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
            let onScreen = win.convertPoint(toScreen: inWin)
            let h = NSScreen.screens[0].frame.height
            CGWarpMouseCursorPosition(CGPoint(x: onScreen.x, y: h - onScreen.y))
            var log: [String] = []
            var last = ""
            CursorSpy.install()
            CursorSpy.log = []
            let start = Date()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { main.toggleHistory(nil) }
            func name(_ c: NSCursor?) -> String {
                guard let c else { return "nil" }
                if c == NSCursor.arrow { return "arrow" }
                if c == NSCursor.iBeam { return "IBEAM" }
                if c == NSCursor.pointingHand { return "hand" }
                return "other\(c.hotSpot)"
            }
            func sample() {
                let t = Date().timeIntervalSince(start)
                let hit = frame.hitTest(frame.convert(win.mouseLocationOutsideOfEventStream, from: nil))
                let now = name(NSCursor.current) + " hit " + (hit.map { "\(type(of: $0))" } ?? "nil")
                if now != last { log.append(String(format: "%.3f ", t) + now); last = now }
                if t < 1.2 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.004, execute: sample) }
                else { append("probe: " + log.joined(separator: "\n") + "\nSETS:\n" + CursorSpy.log.joined(separator: "\n---\n")); CursorSpy.log = [] }
            }
            sample()
            return "probing"
        case "pastecheck":
            let item = NSApp.mainMenu?.items.compactMap { $0.submenu }.flatMap { $0.items }.first { $0.action == #selector(NSText.paste(_:)) }
            item?.menu?.update()
            let target = NSApp.target(forAction: #selector(NSText.paste(_:)), to: nil, from: item)
            let tv = main.editor.textView!
            let plain = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
            plain.isRichText = false
            let plainValidates = item.map { plain.validateMenuItem($0) } ?? false
            return "stockPlainTextViewAllowsPaste \(plainValidates) active \(NSApp.isActive) enabled \(item?.isEnabled ?? false) key \(item?.keyEquivalent ?? "") target \(target.map { "\(type(of: $0))" } ?? "nil") firstResponder \(tv.window?.firstResponder.map { "\(type(of: $0))" } ?? "nil") tvValidates \(item.map { tv.validateMenuItem($0) } ?? false)"
        case "urls":
            let storage = main.editor.textView.textStorage!
            var out: [String] = []
            storage.enumerateAttribute(.unspoolURL, in: NSRange(location: 0, length: storage.length)) { v, r, _ in
                if let v = v as? String { out.append("'\((storage.string as NSString).substring(with: r))' -> \(v)") }
            }
            return out.joined(separator: " | ")
        case let c where c.hasPrefix("pastelink "):
            let pb = NSPasteboard(name: .init("unspooltest"))
            pb.clearContents()
            pb.setString(String(c.dropFirst(10)), forType: .string)
            return "\(main.editor.textView.pasteLinkOverSelection(from: pb))"
        case "tagstab": main.sidebar.showTagList(); return "ok"
        case let c where c.hasPrefix("tick "):
            // tick <tag> <days ago>
            let p = c.split(separator: " ")
            let day = Calendar.current.date(byAdding: .day, value: -(Int(p[2]) ?? 0), to: Date())!
            return main.toggleTag(String(p[1]), on: day) ? "added" : "removed"
        case let c where c.hasPrefix("mood "):
            // mood <days ago> <Step Name>
            let p = c.split(separator: " ", maxSplits: 2)
            main.toggleMood(String(p[2]), on: Calendar.current.date(byAdding: .day, value: -(Int(p[1]) ?? 0), to: Date())!)
            return "ok"
        case let c where c.hasPrefix("measure "):
            // measure <tag> <days ago> <value text>
            let p = c.split(separator: " ", maxSplits: 3)
            let day = Calendar.current.date(byAdding: .day, value: -(Int(p[2]) ?? 0), to: Date())!
            main.setMeasure(String(p[1]), to: Measures.values(inBody: "#x " + p[3])["x"], on: day)
            return "ok"
        case let c where c.hasPrefix("chart "):
            Settings.chartView = String(c.dropFirst(6)); main.sidebar.reload(); return "ok"
        case let c where c.hasPrefix("habit "):
            let url = main.model.vault.url(forName: String(c.dropFirst(6)), kind: .habit)
            _ = try? main.model.vault.save(url: url, kind: .habit, body: "", front: nil)
            main.model.indexDidChange(); return "ok"
        case let c where c.hasPrefix("tab "): main.sidebar.selectTab(Int(c.dropFirst(4)) ?? 0); return "ok"
        case "newbtn":
            main.window?.toolbar?.validateVisibleItems()
            let item = main.window?.toolbar?.items.first { $0.action == #selector(MainWindowController.newEntry(_:)) }
            return "new enabled \(item?.isEnabled ?? false)"
        case "habitstab":
            if let m = main.model.vault.entries.first(where: { $0.kind == .habit }) { main.sidebar.showHabit(m) }
            return "ok"
        case let c where c.hasPrefix("showtag "): main.showTag(String(c.dropFirst(8))); return "ok"
        case let c where c.hasPrefix("quickopen "):
            main.quickOpen(nil)
            if let p = NSApp.windows.first(where: { $0 is PickerPanel && $0.isVisible }) as? PickerPanel, let f = p.field {
                f.stringValue = String(c.dropFirst(10))
                p.onQuery?(f.stringValue)
            }
            return "ok"
        case "dopaste": main.editor.textView.paste(nil); return "ok"
        case "togglefooter":
            // Opens or closes the "N linked · N similar" list under the note, as clicking its summary does.
            guard let footer = main.editor.view.firstSubview(of: BacklinksFooterView.self) else { return "no footer" }
            footer.perform(NSSelectorFromString("toggle:"), with: nil)
            return "ok \(Settings.footerOpen)"
        case "winframes":
            // "n x y w h" per visible window (screen points, origin bottom left), numbered as snapall names them.
            return NSApp.windows.enumerated().filter { $0.element.isVisible }.map { n, w in
                "\(n) \(Int(w.frame.minX)) \(Int(w.frame.minY)) \(Int(w.frame.width)) \(Int(w.frame.height))"
            }.joined(separator: ";")
        case let c where c.hasPrefix("pasteimage "):
            // Pastes an image file as ⌘V would, through a private pasteboard so the real clipboard is untouched.
            let pb = NSPasteboard(name: NSPasteboard.Name("unspool-harness-\(UUID().uuidString)"))
            pb.clearContents()
            pb.writeObjects([URL(fileURLWithPath: String(c.dropFirst(11))) as NSURL])
            let ok = main.editor.importPasteboard(pb, at: main.editor.textView.selectedRange().location)
            pb.releaseGlobally()
            return ok ? "ok" : "failed"
        case "selected":
            let tv = main.editor.textView!
            return "[" + (tv.string as NSString).substring(with: tv.selectedRange()) + "] at \(tv.selectedRange().location)"
        case "entry": return "\(main.editor.entry.name) | \(main.editor.entry.url?.path ?? "unsaved") | \(main.editor.entry.kind)"
        case "count": return "\(main.model.vault.entries.count)"
        case "formatbar": main.editor.showFormatBar(); return "ok"
        case let c where c.hasPrefix("scrollby "):
            let clip = main.editor.scrollView.contentView
            let dy = CGFloat(Double(c.dropFirst(9)) ?? 0)
            clip.scroll(to: NSPoint(x: 0, y: max(0, clip.bounds.origin.y + dy)))
            main.editor.scrollView.reflectScrolledClipView(clip)
            return "ok"
        case "scrolllog start":
            scrollLog = []
            let tv = main.editor.textView!, clip = main.editor.scrollView.contentView
            clip.postsBoundsChangedNotifications = true
            tv.postsFrameChangedNotifications = true
            let t0 = ProcessInfo.processInfo.systemUptime
            let note: (String) -> Void = { what in
                let ms = Int((ProcessInfo.processInfo.systemUptime - t0) * 1000)
                let sc = main.editor.scrollView.verticalScroller
                let knob = sc.map { String(format: "knob=%.3f/%.3f a=%.2f", $0.doubleValue, $0.knobProportion, $0.alphaValue) } ?? "-"
                scrollLog.append("\(ms)ms \(what) y=\(Int(clip.bounds.origin.y)) docH=\(tv.frame.height) w=\(tv.frame.width) caret=\(tv.selectedRange().location) len=\((tv.string as NSString).length) \(knob)")
            }
            observers.append(NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: nil) { _ in MainActor.assumeIsolated { note("scroll") } })
            observers.append(NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: tv, queue: nil) { _ in MainActor.assumeIsolated { note("frame ") } })
            observers.append(NotificationCenter.default.addObserver(forName: NSText.didChangeNotification, object: tv, queue: nil) { _ in MainActor.assumeIsolated { note("text  ") } })
            observers.append(NotificationCenter.default.addObserver(forName: NSTextView.didChangeSelectionNotification, object: tv, queue: nil) { _ in MainActor.assumeIsolated { note("select") } })
            return "ok"
        case "scrolllog":
            defer { scrollLog = [] }
            return scrollLog.joined(separator: "\n")
        case "sizecheck":
            // Is the page height what full layout says? (A stale height shows up as a change here.)
            let tv = main.editor.textView!
            let before = tv.frame.height
            tv.layoutManager!.ensureLayout(for: tv.textContainer!)
            let lines = { () -> Int in var n = 0; var i = 0; let lm = tv.layoutManager!; let g = lm.numberOfGlyphs
                while i < g { var r = NSRange(); lm.lineFragmentRect(forGlyphAt: i, effectiveRange: &r); n += 1; i = NSMaxRange(r) }; return n }()
            // For a short note, size-to-fit is the reference height.
            let mine = tv.frame.size
            tv.sizeToFit()
            let fit = tv.frame.height
            tv.setFrameSize(mine)
            return "lines=\(lines) before=\(before) after=\(tv.frame.height) fit=\(fit)\(fit == before ? "" : "  WRONG")"
        case "insertsong":
            // A Spotify search, as when Spotify isn't connected: its cover comes from Apple's lookup, so the card has art.
            main.editor.insertSong(Song.spotifySearch(title: "the ride-", artist: "Lil Yachty"))
            return "ok"
        case "savenow": main.editor.saveNow(); return "ok"
        case "scrolltop":
            main.editor.scrollView.contentView.scroll(to: .zero)
            main.editor.scrollView.reflectScrolledClipView(main.editor.scrollView.contentView)
            return "ok"
        case "scrolly":
            let tv = main.editor.textView!
            let clip = main.editor.scrollView.contentView
            let caret = tv.firstRect(forCharacterRange: tv.selectedRange(), actualRange: nil)
            let inWindow = tv.window!.convertFromScreen(caret)
            let inClip = clip.convert(inWindow, from: nil)
            return "frame \(tv.frame) clip \(clip.bounds) origin \(tv.textContainerOrigin) inset \(tv.textContainerInset) scrollY \(Int(clip.bounds.origin.y)) caretMidY-in-view \(Int(inClip.midY - clip.bounds.origin.y)) of \(Int(clip.bounds.height))"
        case "caret":
            let tv = main.editor.textView!
            var out = tv.subviews.map { "sub \(type(of: $0)) \($0.frame) hidden=\($0.isHidden)" }
            if let lm = tv.layoutManager, let storage = tv.textStorage, storage.length > 0 {
                let i = max(0, min(tv.selectedRange().location, storage.length) - 1)
                let g = lm.glyphIndexForCharacter(at: i)
                var frag = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
                var used = lm.lineFragmentUsedRect(forGlyphAt: g, effectiveRange: nil)
                frag.origin.y += tv.textContainerOrigin.y; used.origin.y += tv.textContainerOrigin.y
                let font = storage.attribute(.font, at: i, effectiveRange: nil) as? NSFont
                let base = lm.typesetter.baselineOffset(in: lm, glyphIndex: g)
                out.append("frag \(frag) used \(used) baselineOffset \(base)")
                out.append("font \(font?.pointSize ?? 0) asc \(font?.ascender ?? 0) desc \(font?.descender ?? 0) leading \(font?.leading ?? 0)")
                out.append("extra \(lm.extraLineFragmentRect) used \(lm.extraLineFragmentUsedRect)")
            }
            return out.joined(separator: "\n")
        case "panels":
            return NSApp.windows.filter { $0.isVisible }.map { "\(type(of: $0))" }.joined(separator: ",")
        case "bar": return "bar alpha \(main.editor.bar.alphaValue) timer \(main.editor.isTimerRunning) toast \(main.editor.toast.message)"
        case "flash":
            main.editor.flash("Nothing is playing")
            return "ok"
        case let w where w.hasPrefix("hovercard"):
            // hovercard N: the mouse over the Nth card (0-based), as if it moved there.
            let n = Int(w.split(separator: " ").last ?? "0") ?? 0
            let tv = main.editor.textView!
            var cards: [Int] = []
            tv.textStorage?.enumerateAttribute(.attachment, in: NSRange(location: 0, length: tv.textStorage!.length)) { v, r, _ in
                if v != nil { cards.append(r.location) }
            }
            guard n < cards.count, let rect = main.editor.cardRect(at: cards[n]) else { return "no card \(n) of \(cards.count)" }
            tv.scrollToVisible(rect)
            tv.updateRemoveButton(at: NSPoint(x: rect.midX, y: rect.midY))
            return "card \(n) at \(Int(rect.minY)) h \(Int(rect.height))"
        case "removehovered":
            main.editor.textView.removeHoveredForTesting()
            return "ok"
        case let w where w.hasPrefix("setdate "):
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime]
            guard let d = f.date(from: String(w.dropFirst(8))) else { return "bad date" }
            main.editor.changeDate(to: d)
            return "name \(main.editor.entry.name) url \(main.editor.entry.url?.lastPathComponent ?? "-")"
        case "scrollend":
            main.editor.textView.scrollToEndOfDocument(nil)
            return "ok"
        case "winnum": return "\(main.window!.windowNumber)"
        case "frames":
            let tv = main.chrome.titleView
            let inWindow = tv.convert(tv.bounds, to: nil)
            let pops = NSApp.windows.filter { $0.isVisible && $0 !== main.window }.map { "\(type(of: $0)) \($0.frame)" }
            return "key \(NSApp.keyWindow === main.window) window \(main.window!.frame) title \(main.window!.convertToScreen(inWindow)) others \(pops)"
        case "undo":
            let um = main.editor.textView.undoManager
            let can = um?.canUndo ?? false
            um?.undo()
            return "canUndo \(can)"
        case "datepop":
            main.changeDate(nil)
            return "ok"
        case "fullscreen": main.window?.toggleFullScreen(nil); return "ok"
        case "chrome": return "chromeTop \(main.editor.chromeTop) topPadding \(main.editor.textView.topPadding)"
        case "layers":
            var out: [String] = []
            var v: NSView? = main.editor.textView
            while let view = v {
                if let l = view.layer {
                    out.append("\(type(of: view)) async=\(l.drawsAsynchronously) \(type(of: l)) \(Int(view.bounds.width))x\(Int(view.bounds.height))")
                }
                v = view.superview
            }
            for sub in main.editor.textView.layer?.sublayers ?? [] {
                out.append("  sub \(type(of: sub)) async=\(sub.drawsAsynchronously) \(sub.bounds.size)")
            }
            return out.joined(separator: "\n")
        case "footprint":
            var info = task_vm_info_data_t()
            var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
            let kr = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
            }
            return kr == KERN_SUCCESS ? String(format: "%.1f MB (peak %.1f MB)", Double(info.phys_footprint) / 1_048_576,
                                               Double(info.ledger_phys_footprint_peak) / 1_048_576) : "?"
        default: return "?"
        }
    }

    private static func key(_ spec: String) {
        let parts = spec.lowercased().split(separator: "+").map(String.init)
        var mods: NSEvent.ModifierFlags = []
        for p in parts.dropLast() {
            switch p {
            case "cmd": mods.insert(.command)
            case "shift": mods.insert(.shift)
            case "opt": mods.insert(.option)
            case "ctrl": mods.insert(.control)
            default: break
            }
        }
        let k = parts.last ?? ""
        let special: [String: (String, UInt16)] = [
            "return": ("\r", 36), "esc": ("\u{1b}", 53), "tab": ("\t", 48), "backspace": ("\u{7f}", 51),
            "up": ("\u{F700}", 126), "down": ("\u{F701}", 125), "left": ("\u{F702}", 123), "right": ("\u{F703}", 124),
        ]
        if let (chars, code) = special[k] {
            var m = mods
            if code >= 123 { m.insert(.numericPad); m.insert(.function) }
            post(chars: chars, keyCode: code, mods: m)
        } else {
            post(chars: k, keyCode: 0, mods: mods)
        }
    }

    private static func post(chars: String, keyCode: UInt16, mods: NSEvent.ModifierFlags) {
        let window = NSApp.keyWindow ?? NSApp.mainWindow
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window?.windowNumber ?? 0, context: nil, characters: chars,
                                           charactersIgnoringModifiers: chars, isARepeat: false, keyCode: keyCode) else { continue }
            NSApp.postEvent(e, atStart: false)
        }
    }

    private static func snap(_ window: NSWindow?, to path: String) {
        guard let view = window?.contentView?.superview ?? window?.contentView else { return }
        let bounds = view.bounds
        guard let rep = view.bitmapImageRepForCachingDisplay(in: bounds) else { return }
        view.cacheDisplay(in: bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
extension NSView {
    func firstSubview<T: NSView>(of type: T.Type) -> T? {
        for v in subviews {
            if let t = v as? T { return t }
            if let t = v.firstSubview(of: type) { return t }
        }
        return nil
    }
}


/// Records who sets the I-beam (harness only).
@MainActor
enum CursorSpy {
    static var log: [String] = []
    private static var done = false
    static func install() {
        guard !done else { return }
        done = true
        for sel in [#selector(NSCursor.set), #selector(NSCursor.push)] {
            guard let m = class_getInstanceMethod(NSCursor.self, sel),
                  let spy = class_getInstanceMethod(NSCursor.self, #selector(NSCursor.unspool_spySet)) else { continue }
            if sel == #selector(NSCursor.set) { method_exchangeImplementations(m, spy) }
        }
    }
}

extension NSCursor {
    @objc func unspool_spySet() {
        if self == NSCursor.iBeam {
            let stack = Thread.callStackSymbols.prefix(14).map { $0.split(separator: " ", omittingEmptySubsequences: true).dropFirst(3).joined(separator: " ") }
            MainActor.assumeIsolated { CursorSpy.log.append(stack.joined(separator: "\n")) }
        }
        unspool_spySet()
    }
}
#endif
