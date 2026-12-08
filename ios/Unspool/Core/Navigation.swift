import UnspoolCore
import Foundation
import Observation
import PencilKit

enum Route: Hashable {
    /// Today's entry, or a fresh one.
    case today
    case entry(URL)
    case newEntry
    case newPerson
    /// A [[link]] to a note that doesn't exist yet: a new entry with that name.
    case named(String)
    case tag(String)
}

@MainActor @Observable
final class Router {
    var path: [Route] = []
    /// Set by a journaling-suggestion notification: today's page opens with the picker on that moment.
    var suggestionID: UUID?
    var pendingSuggestion = false

    func open(_ route: Route) { path.append(route) }

    func openToday() {
        if path.last == .today { return }
        path = [.today]
    }

    /// unspool://today, unspool://new, unspool://open?name=…, and the suggestion notification's link.
    func handle(_ url: URL, store: Store) {
        guard url.scheme == "unspool" else { return }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        switch url.host {
        #if DEBUG
        case "debug": debug(url.path, items, store: store); return
        #endif
        case "new": path = [.newEntry]
        case "open":
            if let name = items.first(where: { $0.name == "name" })?.value, let meta = store.vault?.entry(named: name) {
                path = [.entry(meta.url)]
            }
        case "journaling-suggestion":
            let id = items.first { $0.name == "suggestion-identifier" }?.value
                ?? url.pathComponents.last { UUID(uuidString: $0) != nil }
            suggestionID = id.flatMap(UUID.init(uuidString:))
            pendingSuggestion = true
            openToday()
        default: openToday()
        }
    }
}

#if DEBUG
extension Router {
    /// Simulator testing: each line of Documents/unspool-debug.txt is run as an unspool:// link.
    func watchDebugCommands(store: Store) {
        let file = URL.documentsDirectory.appendingPathComponent("unspool-debug.txt")
        Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { _ in
            MainActor.assumeIsolated {
                guard let text = try? String(contentsOf: file, encoding: .utf8) else { return }
                try? FileManager.default.removeItem(at: file)
                for line in text.split(separator: "\n") {
                    if let url = URL(string: String(line).trimmingCharacters(in: .whitespaces)) { self.handle(url, store: store) }
                }
            }
        }
    }

    /// Test driver for the simulator: unspool://debug/home, /type?text=…, /select?at=…, /tab?v=…, /back.
    func debug(_ path: String, _ items: [URLQueryItem], store: Store) {
        let v = { (n: String) in items.first { $0.name == n }?.value }
        let editor = EditorModel.current?.controller
        switch path {
        case "/home": self.path = []
        case "/back": if !self.path.isEmpty { self.path.removeLast() }
        case "/tab": UserDefaults.standard.set(v("v"), forKey: "homeTab")
        case "/sort": UserDefaults.standard.set(v("v"), forKey: "sort")
        case "/type":
            guard let editor, let text = v("text") else { return }
            editor.textView.becomeFirstResponder()
            for ch in text { editor.textView.insertText(String(ch)) }
        case "/select":
            guard let editor else { return }
            let at = Int(v("at") ?? "") ?? editor.storage.length
            editor.textView.becomeFirstResponder()
            editor.textView.selectedRange = NSRange(location: min(max(0, at), editor.storage.length), length: Int(v("len") ?? "0") ?? 0)
        case "/end":
            guard let editor else { return }
            editor.textView.becomeFirstResponder()
            editor.textView.selectedRange = NSRange(location: editor.storage.length, length: 0)
        case "/resign": editor?.textView.resignFirstResponder()
        case "/accept":
            let i = Int(v("i") ?? "0") ?? 0
            if let s = editor?.bar.suggestions, i < s.count { s[i].accept() }
        case "/format":
            guard let editor, let name = v("v"), let f = EditorController.Format.allCases.first(where: { "\($0)" == name }) else { return }
            editor.apply(f)
        case "/insert": if let md = v("md") { editor?.insertBlock(md) }
        case "/save": editor?.saveNow()
        case "/ink", "/inkmore":
            // Writes a test line on a page, as if with the Pencil: a new page for /ink, the first
            // page for /inkmore. The page stays open (unspool://debug/inkdone finishes it).
            guard let editor else { break }
            if path == "/ink" {
                editor.writeByHand()
            } else if editor.ink == nil, let page = (0..<editor.storage.length).lazy.compactMap({ editor.storage.attribute(.attachment, at: $0, effectiveRange: nil) as? ImageAttachment }).first(where: { $0.isPage }) {
                editor.startInk(on: page)
            }
            guard let canvas = editor.ink?.canvas else { break }
            var drawing = canvas.drawing
            let top = drawing.bounds.isEmpty ? 50 : drawing.bounds.maxY + 50
            let points = (0...100).map { i in
                PKStrokePoint(location: CGPoint(x: 24 + CGFloat(i) * 3, y: top + sin(CGFloat(i) / 7) * 18), timeOffset: Double(i) / 60,
                              size: CGSize(width: 4, height: 4), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
            }
            drawing.strokes.append(PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: points, creationDate: Date())))
            canvas.drawing = drawing
        case "/handwriting": editor?.writeByHand()
        case "/inkdone": editor?.finishInk()
        case "/inkinfo":
            guard let editor else { break }
            var lines: [String] = []
            if let ink = editor.ink {
                lines.append("ink page \(ink.page.name) new \(ink.isNew) pageW \(ink.pageWidth) pageH \(ink.pageHeight) live \(ink.page.livePageHeight ?? -1)")
                lines.append("canvas frame \(ink.canvas.frame) zoom \(ink.canvas.zoomScale) content \(ink.canvas.contentSize) super \(ink.canvas.superview.map { "\(type(of: $0))" } ?? "nil")")
                lines.append("drawing \(ink.canvas.drawing.strokes.count) strokes bounds \(ink.canvas.drawing.bounds)")
            } else { lines.append("no ink") }
            lines.append("container \(editor.textView.textContainer.size) pad \(editor.textView.textContainer.lineFragmentPadding)")
            lines.append("md \(editor.markdown().suffix(200).debugDescription)")
            let out = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("unspool-debug-out.txt")
            try? lines.joined(separator: "\n").write(to: out, atomically: true, encoding: .utf8)
        case "/date":
            let f = ISO8601DateFormatter()
            if let d = v("v").flatMap(f.date(from:)) { editor?.changeDate(to: d) }
        case "/scroll": editor?.textView.setContentOffset(CGPoint(x: 0, y: Double(v("y") ?? "0") ?? 0), animated: false)
        case "/sheet": if let s = v("v").flatMap(EditorSheet.init(rawValue:)) { EditorModel.current?.present(s) }
        case "/dump":
            if let editor { print("UNSPOOL-DUMP", editor.markdown().debugDescription) }
        default: break
        }
    }
}
#endif

enum EditorSheet: String, Identifiable {
    case mood, voice, memories, camera, settings, date
    var id: String { rawValue }
}

/// What the SwiftUI screen around the editor shows and asks for.
@MainActor @Observable
final class EditorModel {
    var url: URL?
    var kind: EntryKind
    var name: String
    var words = 0
    var created: Date?
    var showSuggestions = false
    /// The moment a suggestion notification pointed at, if any.
    var suggestionID: UUID?
    var showPhotos = false
    var sheet: EditorSheet?
    var toast: String?
    var busy = false
    /// A handwriting page is open for writing: the top bar shows Done.
    var inking = false
    @ObservationIgnored var focusOnOpen = false
    @ObservationIgnored weak var controller: EditorController?
    @ObservationIgnored var router: Router?
    @ObservationIgnored weak var store: Store?
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    /// The editor on screen (the last one opened).
    @ObservationIgnored nonisolated(unsafe) static weak var current: EditorModel?

    init(url: URL?, kind: EntryKind, name: String) {
        self.url = url
        self.kind = kind
        self.name = name
    }

    /// Picks what a route opens: an existing file or a new, unsaved entry.
    static func make(for route: Route, store: Store) -> EditorModel {
        switch route {
        case .entry(let url):
            let meta = store.entry(at: url)
            return EditorModel(url: url, kind: meta?.kind ?? store.vault?.kind(for: url) ?? .journal,
                               name: Vault.displayName(url.deletingPathExtension().lastPathComponent))
        case .today:
            if let today = store.todaysEntry() { return EditorModel(url: today.url, kind: .journal, name: today.name) }
            return EditorModel(url: nil, kind: .journal, name: Vault.defaultEntryName())
        case .named(let name):
            return EditorModel(url: nil, kind: .journal, name: Vault.sanitize(name))
        case .newPerson:
            return EditorModel(url: nil, kind: .person, name: store.vault?.uniqueName("New Person") ?? "New Person")
        case .newEntry, .tag:
            return EditorModel(url: nil, kind: .journal, name: Vault.defaultEntryName())
        }
    }

    func open(_ route: Route) {
        controller?.saveNow()
        router?.open(route)
    }

    func present(_ sheet: EditorSheet) {
        controller?.textView.resignFirstResponder()
        self.sheet = sheet
    }

    func flash(_ message: String) {
        toast = message
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.4))
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }

    func insertBlock(_ markdown: String) { controller?.insertBlock(markdown) }

    func insertPlace() {
        busy = true
        Task {
            let place = await Places.current()
            busy = false
            if let place { insertBlock(place.markdown) } else { flash("Couldn't find where you are") }
        }
    }
}
