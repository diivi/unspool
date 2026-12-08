import XCTest
@testable import UnspoolCore

final class WebCardTests: XCTestCase {
    func testRoundTrip() {
        let card = WebCard(kind: .watched, title: "A [great] video", subtitle: "Nick Saraev",
                           url: URL(string: "https://www.youtube.com/watch?v=abc")!)
        let body = "hello\n\(card.markdown)\nbye"
        let found = WebCard.lines(in: body)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found[0].1.title, "A (great) video")
        XCTAssertEqual(found[0].1.subtitle, "Nick Saraev")
        XCTAssertEqual(found[0].1.kind, .watched)
        XCTAssertEqual((body as NSString).substring(with: found[0].0), card.markdown)
        XCTAssertTrue(found[0].1.isYouTube)
    }

    func testLinkWithoutSubtitle() {
        let found = WebCard.lines(in: "🔗 [Just a title](https://example.com/a?b=c)")
        XCTAssertEqual(found.first?.1.title, "Just a title")
        XCTAssertEqual(found.first?.1.subtitle, "")
        XCTAssertEqual(found.first?.1.kind, .link)
    }

    func testCardAmongWords() {
        let body = "see 🔗 [x](https://a.com) here and ▶️ [v — c](https://youtu.be/a)"
        let found = WebCard.lines(in: body)
        XCTAssertEqual(found.count, 2)
        XCTAssertEqual((body as NSString).substring(with: found[0].0), "🔗 [x](https://a.com)")
        XCTAssertEqual(found[1].1.subtitle, "c")
        XCTAssertTrue(WebCard.lines(in: "x🔗 [x](https://a.com)").isEmpty)
        // Two cards on a line stay two, and brackets inside a title are fine.
        let two = WebCard.lines(in: "🔗 [a [b]](https://a.com) 🔗 [c — d](https://c.com)")
        XCTAssertEqual(two.map(\.1.title), ["a [b]", "c"])
    }

    func testLoneURL() {
        XCTAssertNotNil(WebCard.loneURL(" https://youtu.be/abc \n"))
        XCTAssertNil(WebCard.loneURL("look https://a.com"))
        XCTAssertNil(WebCard.loneURL("unspool://new"))
        XCTAssertNil(WebCard.loneURL("https://localhost"))
    }

    func testSongParts() {
        XCTAssertEqual(WebCard.songParts(fromPageTitle: "Delilah - song and lyrics by Fred again.. | Spotify").title, "Delilah")
        XCTAssertEqual(WebCard.songParts(fromPageTitle: "Delilah - song and lyrics by Fred again.. | Spotify").artist, "Fred again..")
        XCTAssertEqual(WebCard.songParts(fromPageTitle: "Delilah by Fred again.. on Apple Music").artist, "Fred again..")
        XCTAssertEqual(WebCard.songParts(fromPageTitle: "Untitled").title, "Untitled")
    }
}

final class HabitTests: XCTestCase {
    func testTagName() {
        XCTAssertEqual(Habit.tag(forName: "Cold Shower"), "cold-shower")
        XCTAssertEqual(Habit.tag(forName: "Gym"), "gym")
        XCTAssertNil(Habit.tag(forName: "123"))
    }
    func testAddAndRemove() {
        XCTAssertEqual(Habit.adding(tag: "gym", to: ""), "#gym\n")
        XCTAssertEqual(Habit.adding(tag: "gym", to: "hello\n"), "hello\n\n#gym\n")
        XCTAssertEqual(Habit.adding(tag: "gym", to: "hello\n\n#mood/pleasant\n"), "hello\n\n#mood/pleasant #gym\n")
        XCTAssertEqual(Habit.removing(tag: "gym", from: "hello\n\n#mood/pleasant #gym\n"), "hello\n\n#mood/pleasant\n")
        XCTAssertEqual(Habit.removing(tag: "gym", from: "went to #Gym/legs today"), "went to today")
        XCTAssertEqual(Habit.removing(tag: "gym", from: "#gymnastics stays"), "#gymnastics stays")
        XCTAssertEqual(Habit.removing(tag: "gym", from: "hi\n\n#gym\n"), "hi\n")
    }
    func testMoodStep() {
        XCTAssertEqual(MoodScale.step(forTag: "mood/Slightly-Pleasant")?.valence, 0.25)
        XCTAssertEqual(MoodScale.steps.count, 5)
        XCTAssertEqual(MoodScale.nearest(0.4), "Pleasant")
    }
}

final class GoalTests: XCTestCase {
    func testParse() {
        XCTAssertEqual(HabitGoal.parse("3 a week"), HabitGoal(count: 3, period: .week))
        XCTAssertEqual(HabitGoal.parse("3x/week"), HabitGoal(count: 3, period: .week))
        XCTAssertEqual(HabitGoal.parse("twice a month"), HabitGoal(count: 2, period: .month))
        XCTAssertEqual(HabitGoal.parse("24 in 2027"), HabitGoal(count: 24, period: .year))
        XCTAssertEqual(HabitGoal.parse("Daily"), HabitGoal(count: 1, period: .day))
        XCTAssertNil(HabitGoal.parse("be nicer"))
        XCTAssertEqual(HabitGoal.parse("100 runs"), HabitGoal(count: 100, period: .total, noun: "runs"))
        XCTAssertNil(HabitGoal.parse("70 kg"))
        XCTAssertEqual(HabitGoal.line(in: "hi\ngoal: 3 a week\nmore"), "3 a week")
        XCTAssertEqual(HabitGoal.line(in: "- Goal: daily"), "daily")
    }
    func testWeeklyStreak() {
        var cal = Calendar(identifier: .gregorian)
        cal.firstWeekday = 2
        cal.timeZone = TimeZone(identifier: "UTC")!
        let f = { (s: String) in ISO8601DateFormatter().date(from: s + "T12:00:00Z")! }
        // Mon 2026-12-07; last week Mon 30 Nov – Sun 6 Dec: 3 days; the week before: 3 days.
        let days: Set<String> = ["2026-11-23", "2026-11-25", "2026-11-27", "2026-11-30", "2026-12-02", "2026-12-04", "2026-12-07"]
        let goal = HabitGoal(count: 3, period: .week)
        XCTAssertEqual(goal.streak(days, today: f("2026-12-07"), calendar: cal), 2)
        XCTAssertEqual(goal.summary(days, today: f("2026-12-07"), calendar: cal), "1 of 3 this week · 2-week streak")
    }
}

final class MeasureTests: XCTestCase {
    func testValues() {
        let v = Measures.values(inBody: "felt good #weight 72,4 kg and #bench 100kg\n#gym")
        XCTAssertEqual(v["weight"], Measure(value: 72.4, unit: "kg"))
        XCTAssertEqual(v["bench"], Measure(value: 100, unit: "kg"))
        XCTAssertNil(v["gym"])
        XCTAssertEqual(Measures.values(inBody: "#sleep 7.5 h")["sleep"]?.text, "7.5 h")
    }
    func testSetting() {
        XCTAssertEqual(Measures.setting(tag: "weight", to: Measure(value: 72, unit: "kg"), in: "hi\n\n#weight 73 kg\n"), "hi\n\n#weight 72 kg\n")
        XCTAssertEqual(Measures.setting(tag: "weight", to: nil, in: "hi #weight 73 kg there"), "hi there")
    }
    func testGoal() {
        XCTAssertEqual(MeasureGoal.parse("70 kg"), MeasureGoal(target: 70, unit: "kg"))
        XCTAssertNil(MeasureGoal.parse("3 a week"))
        XCTAssertNil(HabitGoal.parse("70 kg"))
        let s: [String: Measure] = ["2026-09-03": Measure(value: 78, unit: "kg"), "2026-12-07": Measure(value: 72.4, unit: "kg")]
        XCTAssertTrue(MeasureGoal.summary(s, goal: MeasureGoal(target: 70, unit: "kg")).hasPrefix("72.4 kg · −5.6 kg since"))
        XCTAssertTrue(MeasureGoal.summary(s, goal: MeasureGoal(target: 70, unit: "kg")).hasSuffix("2.4 kg to go"))
        XCTAssertEqual(MeasureGoal.summary(s, goal: MeasureGoal(target: 70, unit: "kg"), short: true), "72.4 kg · 2.4 kg to go")
    }
}

final class GoalInputTests: XCTestCase {
    func testSplit() {
        XCTAssertTrue(GoalInput.split("Gym 3 a week") == ("Gym", "3 a week"))
        XCTAssertTrue(GoalInput.split("Weight 70 kg") == ("Weight", "70 kg"))
        XCTAssertTrue(GoalInput.split("Read 24 this year") == ("Read", "24 this year"))
        XCTAssertTrue(GoalInput.split("Cold shower daily") == ("Cold shower", "daily"))
        XCTAssertTrue(GoalInput.split("5k under 25 min") == ("5k", "under 25 min"))
        XCTAssertTrue(GoalInput.split("Meditate") == ("Meditate", nil))
        XCTAssertTrue(GoalInput.split("Call mum") == ("Call mum", nil))
        XCTAssertTrue(GoalInput.split("Read 12 books this year") == ("Read", "12 books this year"))
        XCTAssertTrue(GoalInput.split("Read books - 12 this year") == ("Read books", "12 this year"))
        XCTAssertTrue(GoalInput.split("Run: 3 times a week") == ("Run", "3 times a week"))
        // A goal line someone bolded still counts.
        XCTAssertEqual(HabitGoal.line(in: "**goal**: 15 this year"), "15 this year")
        XCTAssertEqual(HabitGoal.line(in: "**goal:** 3 a week"), "3 a week")
        XCTAssertEqual(HabitGoal.line(in: "goal: daily"), "daily")
    }

    func testLooksLikeTarget() {
        XCTAssertTrue(GoalInput.looksLikeTarget("gym e times a week"))
        XCTAssertTrue(GoalInput.looksLikeTarget("Run weekly"))
        XCTAssertFalse(GoalInput.looksLikeTarget("Meditate"))
        XCTAssertFalse(GoalInput.looksLikeTarget("Learn Spanish"))
    }

    func testCountedNoun() {
        let books = HabitGoal.parse("12 books this year")
        XCTAssertEqual(books, HabitGoal(count: 12, period: .year, noun: "books"))
        XCTAssertEqual(books?.text, "12 books this year")
        XCTAssertTrue(books?.summary([], today: Date()).hasPrefix("0 of 12 books this year") == true)
        XCTAssertEqual(HabitGoal.parse("3 times a week")?.noun, nil)
        XCTAssertEqual(HabitGoal.parse("3 a week")?.text, "3 a week")
        XCTAssertEqual(HabitGoal.parse("24 in 2027")?.noun, nil)
        XCTAssertEqual(HabitGoal.parse("4 runs a month")?.text, "4 runs a month")
        XCTAssertEqual(HabitGoal.parse("100 books")?.text, "100 books")
    }
}

final class PreviewTests: XCTestCase {
    func testTagsKeepHash() {
        XCTAssertEqual(TextStats.preview("#weight 72 kg #gym", skipping: "x"), "#weight 72 kg #gym")
        XCTAssertEqual(TextStats.preview("## Morning\n- coffee", skipping: "x").hasPrefix("Morning"), true)
        XCTAssertEqual(TextStats.preview("> quoted", skipping: "x"), "quoted")
    }
}

final class WordDateNameTests: XCTestCase {
    func testNames() {
        let cal = Calendar.current
        func day(_ m: Int, _ d: Int) -> Date { cal.date(from: DateComponents(year: 2026, month: m, day: d, hour: 9))! }
        XCTAssertEqual(Vault.defaultEntryName(day(11, 7)), "7th November 2026, 09:00")
        XCTAssertEqual(Vault.defaultEntryName(day(12, 1)), "1st December 2026, 09:00")
        XCTAssertEqual(Vault.defaultEntryName(day(12, 22)), "22nd December 2026, 09:00")
        XCTAssertEqual(Vault.defaultEntryName(day(12, 23)), "23rd December 2026, 09:00")
        XCTAssertEqual(Vault.defaultEntryName(day(12, 11)), "11th December 2026, 09:00")
        XCTAssertTrue(Vault.isDefaultName("7th November 2026, 09:00"))
        XCTAssertTrue(Vault.isDefaultName("7th November 2026 2"))
        XCTAssertTrue(Vault.isDefaultName("7th November 2026, 14.05"))
        XCTAssertTrue(Vault.isDefaultName("7th November 2026, 14.05 2"))
        XCTAssertFalse(Vault.isDefaultName("7th November 2026, gym"))
        // Shown with a colon, saved with a dot; nothing else is touched.
        XCTAssertEqual(Vault.displayName("7th November 2026, 14.05"), "7th November 2026, 14:05")
        XCTAssertEqual(Vault.displayName("7th November 2026, 14.05 2"), "7th November 2026, 14:05 2")
        XCTAssertEqual(Vault.fileStem("7th November 2026, 14:05"), "7th November 2026, 14.05")
        XCTAssertEqual(Vault.displayName("1.55 kg eaten"), "1.55 kg eaten")
        XCTAssertEqual(Vault.displayName("Version 1.25"), "Version 1.25")
        XCTAssertEqual(Vault.sanitize("1.55 kg eaten"), "1.55 kg eaten")
        XCTAssertEqual(Vault.sanitize("7th November 2026, 14:05"), "7th November 2026, 14:05")
        XCTAssertEqual(Vault.sanitize("Meeting 10:30"), "Meeting 10-30")
        XCTAssertEqual(LinkParser.key("7th November 2026, 14.05"), LinkParser.key("7th November 2026, 14:05"))
        XCTAssertTrue(Vault.isDefaultName("2026-12-04 13.34"))
        XCTAssertFalse(Vault.isDefaultName("Lisbon Trip"))
    }
}

final class NudgeTests: XCTestCase {
    private var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        c.firstWeekday = 2 // Monday
        return c
    }()
    private func d(_ m: Int, _ day: Int) -> Date { cal.date(from: DateComponents(year: 2026, month: m, day: day, hour: 20))! }
    private func keys(_ dates: [Date]) -> Set<String> { Set(dates.map { ActivityLog.dayKey($0, calendar: cal) }) }

    func testDaily() {
        let g = HabitGoal.parse("daily")!
        XCTAssertNil(g.nudge(keys([d(12, 7)]), on: d(12, 7), calendar: cal))
        XCTAssertEqual(g.nudge(keys([d(12, 5), d(12, 6)]), on: d(12, 7), calendar: cal), "Not done yet today. Keep your 2-day streak going.")
        XCTAssertEqual(g.nudge([], on: d(12, 7), calendar: cal), "Not done yet today.")
    }

    func testWeekOnlyWhenEveryDayIsNeeded() {
        let g = HabitGoal.parse("3 a week")!
        // Mon 7 Dec 2026 … Sun 13 Dec. One done on Monday.
        let done = keys([d(12, 7)])
        XCTAssertNil(g.nudge(done, on: d(12, 10), calendar: cal))           // Thu: 2 needed, 4 days left
        XCTAssertEqual(g.nudge(done, on: d(12, 12), calendar: cal), "2 more this week, one each day left.") // Sat
        XCTAssertNil(g.nudge(keys([d(12, 7), d(12, 8), d(12, 9)]), on: d(12, 13), calendar: cal)) // met
        XCTAssertEqual(g.nudge(keys([d(12, 7), d(12, 8)]), on: d(12, 13), calendar: cal), "1 more this week, today's the last day.")
    }

    func testYearOnSundaysWhenBehind() {
        let g = HabitGoal.parse("52 this year")!
        let since = cal.date(from: DateComponents(year: 2026, month: 1, day: 1))!
        XCTAssertNil(g.nudge([], on: d(12, 12), since: since, calendar: cal))              // Saturday
        XCTAssertNotNil(g.nudge([], on: d(12, 13), since: since, calendar: cal)?.range(of: "behind pace"))
        XCTAssertNil(HabitGoal.parse("100 total")!.nudge([], on: d(12, 13), calendar: cal))
    }
}
