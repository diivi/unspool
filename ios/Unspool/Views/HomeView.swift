import UnspoolCore
import SwiftUI

/// The journal: the writing chart and streak on top, then Journal | People | Tags.
struct HomeView: View {
    @Environment(Store.self) private var store
    @Environment(Router.self) private var router
    @AppStorage("homeTab") private var tab = "journal"
    @AppStorage("sort") private var sort = "updated"
    @State private var query = ""
    @State private var hits: [SearchHit] = []
    @State private var searching = false
    @State private var day: Date?
    @State private var dumpTo: EntryMeta?
    @State private var dumpText = ""
    @State private var showSettings = false
    @State private var newPerson = false
    @State private var personName = ""
    @State private var deleting: EntryMeta?

    var body: some View {
        List {
            if query.isEmpty {
                header
                switch tab {
                case "people": people
                case "tags": tags
                default: journal
                }
            } else {
                searchResults
            }
        }
        .listStyle(.plain)
        .navigationTitle("Unspool")
        .searchable(text: $query, prompt: "Search every note")
        .task(id: query) { await search() }
        .refreshable { store.rescan() }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Settings", systemImage: "gearshape") { showSettings = true }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Sort", selection: $sort) {
                        Label("Last Edited", systemImage: "clock").tag("updated")
                        Label("Created", systemImage: "calendar").tag("created")
                        Label("Name", systemImage: "textformat").tag("name")
                    }
                } label: { Image(systemName: "arrow.up.arrow.down") }
            }
            ToolbarSpacer(.flexible, placement: .bottomBar)
            ToolbarItem(placement: .bottomBar) {
                Button(tab == "people" ? "New Person" : "New Entry", systemImage: tab == "people" ? "person.badge.plus" : "square.and.pencil") {
                    if tab == "people" { personName = ""; newPerson = true } else { router.open(.newEntry) }
                }
            }
        }
        .sheet(isPresented: $showSettings) { SettingsView() }
        .alert("Note about \(dumpTo?.name ?? "")", isPresented: Binding(get: { dumpTo != nil }, set: { if !$0 { dumpTo = nil } })) {
            TextField("One line", text: $dumpText)
            Button("Add") {
                let text = dumpText.trimmingCharacters(in: .whitespaces)
                if let person = dumpTo, !text.isEmpty { try? store.appendDump(text, to: person) }
                dumpText = ""
            }
            Button("Cancel", role: .cancel) { dumpText = "" }
        } message: {
            Text("Added to the end of their note with today's date.")
        }
        .alert("New Person", isPresented: $newPerson) {
            TextField("Name", text: $personName)
            Button("Add") { if let p = store.person(named: personName) { router.open(.entry(p.url)) } }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Delete “\(deleting?.name ?? "")”?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button("Delete", role: .destructive) { if let d = deleting { try? store.trash(d) } }
        }
    }

    // MARK: Header

    @ViewBuilder private var header: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                ChartView(log: store.activity?.log ?? ActivityLog(), selected: $day)
                    .frame(height: 7 * 13 - 2)
                HStack(spacing: 6) {
                    let log = store.activity?.log ?? ActivityLog()
                    let streak = log.streak()
                    let today = log.words(on: Date())
                    if let day {
                        let w = log.words(on: day)
                        Text(day.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)) + (w > 0 ? " · \(w.formatted()) words" : " · nothing"))
                        Button("Show All", systemImage: "xmark.circle.fill") { withAnimation { self.day = nil } }
                            .labelStyle(.iconOnly).foregroundStyle(.secondary)
                    } else {
                        Text(streak == 0 ? "No streak yet" : streak == 1 ? "1-day streak" : "\(streak)-day streak")
                        if today > 0 { Text("·"); Text("\(today.formatted()) words today") }
                    }
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                Picker("Show", selection: $tab) {
                    Text("Journal").tag("journal")
                    Text("People").tag("people")
                    Text("Tags").tag("tags")
                }
                .pickerStyle(.segmented)
                .padding(.top, 4)
                if store.location == .local {
                    Label("iCloud is off, so this journal is only on this iPhone.", systemImage: "icloud.slash")
                        .font(.footnote).foregroundStyle(.secondary)
                } else if store.downloading > 0 {
                    Label("Downloading \(store.downloading) from iCloud…", systemImage: "icloud.and.arrow.down")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .listRowSeparator(.hidden)
        }
    }

    // MARK: Journal

    private var journalEntries: [EntryMeta] {
        var list = store.entries.filter { $0.kind == .journal }
        if let day {
            let cal = Calendar.current
            list = list.filter { cal.isDate($0.created, inSameDayAs: day) || cal.isDate($0.updated, inSameDayAs: day) }
        }
        return sorted(list)
    }

    private func sorted(_ list: [EntryMeta]) -> [EntryMeta] {
        switch sort {
        case "name": list.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case "created": list.sorted { $0.created > $1.created }
        default: list.sorted { $0.updated > $1.updated }
        }
    }

    @ViewBuilder private var journal: some View {
        let list = journalEntries
        if list.isEmpty {
            Button { router.openToday() } label: {
                ContentUnavailableView("Nothing written yet", systemImage: "square.and.pencil", description: Text("Tap to start today's page."))
            }
            .buttonStyle(.plain)
            .listRowSeparator(.hidden)
        } else if sort == "name" {
            ForEach(list, id: \.url) { row($0) }
        } else {
            ForEach(groups(list), id: \.day) { group in
                Section {
                    ForEach(group.entries, id: \.url) { row($0) }
                } header: {
                    HStack {
                        Text(Self.dayTitle(group.day))
                        Spacer()
                        let w = store.activity?.log.words(on: group.day) ?? 0
                        if w > 0 { Text(w == 1 ? "1 word" : "\(w.formatted()) words").foregroundStyle(.tertiary) }
                    }
                    .font(.subheadline.weight(.semibold))
                }
            }
        }
    }

    private struct Group { let day: Date; let entries: [EntryMeta] }

    private func groups(_ list: [EntryMeta]) -> [Group] {
        let cal = Calendar.current
        var out: [Group] = []
        for meta in list {
            let d = cal.startOfDay(for: sort == "created" ? meta.created : meta.updated)
            if out.last?.day == d { out[out.count - 1] = Group(day: d, entries: out.last!.entries + [meta]) } else { out.append(Group(day: d, entries: [meta])) }
        }
        return out
    }

    static func dayTitle(_ day: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(day) { return "Today" }
        if cal.isDateInYesterday(day) { return "Yesterday" }
        let ago = cal.dateComponents([.day], from: day, to: cal.startOfDay(for: Date())).day ?? 99
        if ago < 7 { return day.formatted(.dateTime.weekday(.wide)) }
        if cal.component(.year, from: day) == cal.component(.year, from: Date()) {
            return day.formatted(.dateTime.weekday(.abbreviated).day().month(.wide))
        }
        return day.formatted(.dateTime.day().month(.wide).year())
    }

    private func row(_ meta: EntryMeta, subtitle: String? = nil) -> some View {
        NavigationLink(value: Route.entry(meta.url)) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text(meta.name).font(.body.weight(.medium)).lineLimit(1)
                    Spacer()
                    Text(stamp(meta)).font(.footnote).foregroundStyle(.secondary).monospacedDigit()
                }
                let detail = subtitle ?? meta.preview
                if !detail.isEmpty { Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(2) }
            }
            .padding(.vertical, 2)
        }
        .swipeActions(edge: .trailing) {
            Button("Delete", systemImage: "trash", role: .destructive) { deleting = meta }
        }
        .swipeActions(edge: .leading) {
            if meta.kind == .person {
                Button("Note", systemImage: "text.badge.plus") { dumpText = ""; dumpTo = meta }.tint(.indigo)
            }
        }
    }

    private func stamp(_ meta: EntryMeta) -> String {
        let date = sort == "created" ? meta.created : meta.updated
        if sort == "name" || meta.kind == .person {
            let cal = Calendar.current
            if cal.isDateInToday(date) { return date.formatted(date: .omitted, time: .shortened) }
            if cal.isDateInYesterday(date) { return "Yesterday" }
            return date.formatted(.dateTime.month(.abbreviated).day())
        }
        return date.formatted(date: .omitted, time: .shortened)
    }

    // MARK: People

    @ViewBuilder private var people: some View {
        let list = store.entries.filter { $0.kind == .person }
        if list.isEmpty {
            ContentUnavailableView("No people yet", systemImage: "person.2",
                                   description: Text("Type @ and a name while writing, or tap New Person."))
                .listRowSeparator(.hidden)
        } else {
            let counts = mentionCounts()
            ForEach(sorted(list), id: \.url) { p in
                let n = counts[p.key] ?? 0
                row(p, subtitle: (n == 1 ? "1 mention" : "\(n) mentions") + (p.preview.isEmpty ? "" : " · " + p.preview))
            }
        }
    }

    private func mentionCounts() -> [String: Int] {
        var out: [String: Int] = [:]
        for e in store.entries { for key in e.links { out[key, default: 0] += 1 } }
        return out
    }

    // MARK: Tags

    @ViewBuilder private var tags: some View {
        let list = store.vault?.tagCounts() ?? []
        let _ = store.revision
        if list.isEmpty {
            ContentUnavailableView("No tags yet", systemImage: "number", description: Text("Write #anything in a note."))
                .listRowSeparator(.hidden)
        } else {
            ForEach(list, id: \.key) { tag in
                NavigationLink(value: Route.tag(tag.key)) {
                    HStack {
                        Text("#" + tag.leaf).foregroundStyle(Color(Theme.tag)).padding(.leading, CGFloat(tag.depth) * 18)
                        Spacer()
                        Text("\(tag.count)").foregroundStyle(.secondary).monospacedDigit()
                    }
                }
            }
        }
    }

    // MARK: Search

    struct SearchHit: Identifiable { let meta: EntryMeta; let snippet: String; var id: URL { meta.url } }

    @ViewBuilder private var searchResults: some View {
        if hits.isEmpty, !searching {
            ContentUnavailableView.search(text: query)
        }
        ForEach(hits) { hit in row(hit.meta, subtitle: hit.snippet.isEmpty ? nil : hit.snippet) }
    }

    /// Straight from the files on disk, nothing kept in memory (as on the Mac).
    private func search() async {
        let words = TextSearch.words(query)
        guard !words.isEmpty else { hits = []; return }
        searching = true
        try? await Task.sleep(for: .milliseconds(150))
        guard !Task.isCancelled else { return }
        let entries = store.entries
        let found: [SearchHit] = await Task.detached(priority: .userInitiated) {
            entries.compactMap { e -> SearchHit? in
                let nameHit = words.allSatisfy { TextSearch.fold(e.name).contains($0) }
                guard nameHit || TextSearch.fileMatches(e.url, words: words) else { return nil }
                return SearchHit(meta: e, snippet: nameHit ? "" : TextSearch.snippet(in: e.url, words: words))
            }
            .sorted { $0.meta.updated > $1.meta.updated }
        }.value
        guard !Task.isCancelled else { return }
        hits = found
        searching = false
    }
}

/// Notes with one #tag (or tags nested under it), newest first.
struct TagView: View {
    let key: String
    @Environment(Store.self) private var store

    var body: some View {
        let list = (store.vault?.entries(tagged: key) ?? []).sorted { $0.updated > $1.updated }
        let _ = store.revision
        List(list, id: \.url) { meta in
            NavigationLink(value: Route.entry(meta.url)) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(meta.name).font(.body.weight(.medium)).lineLimit(1)
                        Spacer()
                        Text(meta.updated.formatted(.dateTime.month(.abbreviated).day())).font(.footnote).foregroundStyle(.secondary)
                    }
                    if !meta.preview.isEmpty { Text(meta.preview).font(.subheadline).foregroundStyle(.secondary).lineLimit(2) }
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle("#" + (store.vault?.tagCounts().first { $0.key == key }?.name ?? key))
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// GitHub-style squares, one per day, columns of weeks ending this week. Tap a day to see
/// what was written then.
struct ChartView: View {
    let log: ActivityLog
    @Binding var selected: Date?
    private let gap: CGFloat = 3

    var body: some View {
        GeometryReader { geo in
            let side = (geo.size.height - gap * 6) / 7
            let weeks = max(1, Int((geo.size.width + gap) / (side + gap)))
            let cal = Calendar.current
            let today = cal.startOfDay(for: Date())
            let weekday = (cal.component(.weekday, from: today) - cal.firstWeekday + 7) % 7
            let start = cal.date(byAdding: .day, value: -(weeks - 1) * 7 - weekday, to: today)!
            Canvas { ctx, _ in
                for w in 0..<weeks {
                    for d in 0..<7 {
                        guard let date = cal.date(byAdding: .day, value: w * 7 + d, to: start), date <= today else { continue }
                        let rect = CGRect(x: CGFloat(w) * (side + gap), y: CGFloat(d) * (side + gap), width: side, height: side)
                        let level = ActivityLog.level(forWords: log.words(on: date))
                        ctx.fill(Path(roundedRect: rect, cornerRadius: 2.5), with: .color(Color(Theme.chartLevels[level])))
                        if let selected, cal.isDate(selected, inSameDayAs: date) {
                            ctx.stroke(Path(roundedRect: rect.insetBy(dx: -1, dy: -1), cornerRadius: 3), with: .color(.primary), lineWidth: 1.5)
                        }
                    }
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { p in
                let w = Int(p.x / (side + gap)), d = Int(p.y / (side + gap))
                guard (0..<weeks).contains(w), (0..<7).contains(d),
                      let date = cal.date(byAdding: .day, value: w * 7 + d, to: start), date <= today else { return }
                withAnimation(.snappy) { selected = selected.map { cal.isDate($0, inSameDayAs: date) } == true ? nil : date }
            }
            .accessibilityLabel("Writing activity")
        }
    }
}
