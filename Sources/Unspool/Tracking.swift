import AppKit
import UnspoolCore

/// Habit ticks and moods from the chart. Both are tags written into that day's journal entry,
/// so the notes stay the only record (and the iPhone and other apps see them too).
extension MainWindowController {
    /// Journal entries created on `day`, newest first.
    private func entries(on day: Date) -> [EntryMeta] {
        let cal = Calendar.current
        return model.vault.entries
            .filter { $0.kind == .journal && cal.isDate($0.created, inSameDayAs: day) }
            .sorted { $0.created > $1.created }
    }

    /// Ticks `tag` on `day` (writing it into that day's newest entry, or a new short one), or
    /// unticks it when it's already there. Returns true when it was added.
    @discardableResult
    func toggleTag(_ tag: String, on day: Date) -> Bool {
        let key = TagParser.key(tag)
        let notes = entries(on: day)
        let tagged = notes.filter { $0.tagKeysWithParents.contains(key) }
        if !tagged.isEmpty {
            for meta in tagged { change(meta) { Habit.removing(tag: tag, from: $0) } }
            model.indexDidChange()
            return false
        }
        if let newest = notes.first {
            change(newest) { Habit.adding(tag: tag, to: $0) }
        } else {
            let cal = Calendar.current
            let when = cal.isDateInToday(day) ? Date() : cal.date(bySettingHour: 12, minute: 0, second: 0, of: day) ?? day
            let vault = model.vault
            let url = vault.url(forName: vault.uniqueName(Vault.defaultEntryName(when)), kind: .journal)
            guard (try? vault.save(url: url, kind: .journal, body: "#\(tag)\n", front: Frontmatter(created: when))) != nil else {
                NSSound.beep()
                return false
            }
        }
        model.indexDidChange()
        return true
    }

    /// Logs a mood on `day`, or takes it back off. A new mood also waits for the iPhone to put it
    /// in Health, at that day's time.
    func toggleMood(_ name: String, on day: Date) {
        guard let step = MoodScale.steps.first(where: { $0.name == name }) else { return }
        let tag = String(MoodScale.tag(name).dropFirst())
        guard toggleTag(tag, on: day) else { return }
        let cal = Calendar.current
        let when = cal.isDateInToday(day) ? Date() : cal.date(bySettingHour: 12, minute: 0, second: 0, of: day) ?? day
        try? MoodQueue.add(PendingMood(date: when, valence: step.valence), in: MoodQueue.folder(in: model.vault))
    }

    /// Rewrites one entry's text. The open one is saved first and reloaded after, so nothing typed
    /// is lost and the editor shows the change. A note that ends up empty, under its automatic
    /// name, goes to the Trash (it only held the tag).
    private func change(_ meta: EntryMeta, _ edit: (String) -> String) {
        let isOpen = editor.entry.url == meta.url
        if isOpen { editor.saveNow() }
        let vault = model.vault
        guard let (front, body) = try? vault.load(meta.url) else { return }
        let new = edit(body)
        guard new != body else { return }
        if new.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !isOpen, Vault.isDefaultName(meta.name) {
            try? vault.trash(meta)
            return
        }
        _ = try? vault.save(url: meta.url, kind: meta.kind, body: new, front: front)
        if isOpen { editor.reloadFromDiskIfUnchanged() }
    }

    // MARK: Measures

    /// Logs a value for a measured habit on `day` (`#weight 72.4 kg` in that day's note), replaces
    /// the one there, or (empty) takes it out.
    func showMeasurePrompt(_ habit: EntryMeta, tag: String, day: Date, current: Measure?, unit: String?) {
        let date = day.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
        showPrompt(title: "\(habit.name.uppercased()) · \(date.uppercased())",
                   placeholder: unit.map { "e.g. 72.4 \($0)" } ?? "A number, e.g. 72.4", value: current?.text ?? "") { [weak self] text in
            guard let self else { return nil }
            let raw = text.trimmingCharacters(in: .whitespaces)
            var measure: Measure?
            if !raw.isEmpty {
                guard let m = Measures.values(inBody: "#x " + raw)["x"] ?? Measures.number(raw).map({ Measure(value: $0, unit: nil) }) else {
                    return "Type a number, like 72.4" + (unit.map { " or 72.4 \($0)" } ?? "")
                }
                measure = Measure(value: m.value, unit: m.unit ?? unit)
            }
            self.setMeasure(tag, to: measure, on: day)
            return nil
        }
    }

    func setMeasure(_ tag: String, to measure: Measure?, on day: Date) {
        let key = TagParser.key(tag)
        let notes = entries(on: day)
        let holding = notes.filter { $0.measures[key] != nil }
        if let first = holding.first {
            change(first) { Measures.setting(tag: tag, to: measure, in: $0) }
            for other in holding.dropFirst() { change(other) { Measures.setting(tag: tag, to: nil, in: $0) } }
        } else if let measure {
            if let newest = notes.first {
                change(newest) { Measures.setting(tag: tag, to: measure, in: $0) }
            } else {
                let cal = Calendar.current
                let when = cal.isDateInToday(day) ? Date() : cal.date(bySettingHour: 12, minute: 0, second: 0, of: day) ?? day
                let vault = model.vault
                let url = vault.url(forName: vault.uniqueName(Vault.defaultEntryName(when)), kind: .journal)
                _ = try? vault.save(url: url, kind: .journal, body: "#\(tag) \(measure.text)\n", front: Frontmatter(created: when))
            }
        }
        model.indexDidChange()
    }

    // MARK: Habits

    /// "Set Goal…": asks for "3 a week", "daily", "24 this year"… and writes it as the note's
    /// `goal:` line (replacing the old one, or at the top). Empty removes the goal.
    func showGoalPrompt(for meta: EntryMeta) {
        showPrompt(title: "GOAL FOR \(meta.name.uppercased())", placeholder: "3 a week, daily, 24 this year, 100 total, 70 kg",
                   value: meta.goal ?? "") { [weak self] text in
            guard let self else { return nil }
            let raw = text.trimmingCharacters(in: .whitespaces)
            let goal = HabitGoal.parse(raw)
            let measured = MeasureGoal.parse(raw)
            if !raw.isEmpty, goal == nil, measured == nil { return "Try “3 a week”, “daily”, “24 this year”, “100 total” or “70 kg”." }
            self.change(meta) { body in
                let pattern = #"(?im)^[ \t]*(?:[-*][ \t]+)?goal[ \t]*:.*\n?"#
                var out = body.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
                let line = goal?.text ?? measured.map { "\(Measures.format($0.target)) \($0.unit)" }
                if let line { out = "goal: \(line)\n" + (out.hasPrefix("\n") || out.isEmpty ? out : "\n" + out) }
                else { while out.hasPrefix("\n") { out.removeFirst() } }
                return out
            }
            self.model.indexDidChange()
            return nil
        }
    }

    @objc func newHabit(_ sender: Any?) {
        showHabitPrompt()
    }

    /// "+ New Goal": one box, name and target together ("Gym 3 a week", "Weight 70 kg",
    /// "Read 24 books this year", or just "Meditate"), split into the note's name and its goal: line.
    func showHabitPrompt() {
        var warned: String?
        // One example at a time: what you can type is a sentence, in many shapes.
        let examples = ["Gym 3 a week", "Read 24 books this year", "Meditate daily", "Weight 70 kg",
                        "Run 100 km this year", "Journal every day", "Learn Spanish"]
        showPrompt(title: "NEW GOAL", placeholder: examples[0], examples: examples) { [weak self] text in
            guard let self else { return nil }
            let typed = text.trimmingCharacters(in: .whitespaces)
            let (rawName, goalText) = GoalInput.split(typed)
            // Meant a target but it didn't read as one (a typo?): say so once; Return again keeps it plain.
            if goalText == nil, GoalInput.looksLikeTarget(typed), warned != typed {
                warned = typed
                return PromptPanel.hint("couldn't read a target. try “Gym 3 a week”, or press Return again to keep it as a plain goal.")
            }
            let name = Vault.sanitize(rawName)
            if name.isEmpty { return "Type what you're working on, like “Gym 3 a week”." }
            guard Habit.tag(forName: name) != nil else { return "Use at least one letter in the name." }
            if let existing = self.model.vault.entries.first(where: { $0.kind == .habit && $0.key == LinkParser.key(name) }) {
                self.sidebar.showHabit(existing)
                return nil
            }
            if self.model.vault.isNameTaken(name) { return "A note named “\(name)” already exists." }
            // Written the way Unspool reads it back ("3x a week" → "3 a week").
            let line = goalText.flatMap { g in HabitGoal.parse(g)?.text ?? MeasureGoal.parse(g).map { "\(Measures.format($0.target)) \($0.unit)" } }
            let url = self.model.vault.url(forName: name, kind: .habit)
            guard let (meta, _) = try? self.model.vault.save(url: url, kind: .habit, body: line.map { "goal: \($0)\n" } ?? "", front: nil) else {
                return "Couldn't create it."
            }
            self.model.indexDidChange()
            self.sidebar.showHabit(meta)
            return nil
        }
    }
}
