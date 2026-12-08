import AppIntents
import SwiftUI
import WidgetKit

// Unspool's desktop widgets for the Mac. Built by `make` into Unspool.app/Contents/PlugIns.
// The app writes widget.json (WidgetData) into the shared group folder; these only read it.

@main
struct UnspoolMacWidgets: WidgetBundle {
    var body: some Widget {
        TodayWidget()
        WriteWidget()
        WritingWidget()
    }
}

// MARK: Data

struct UnspoolEntry: TimelineEntry {
    let date: Date
    let data: WidgetData
}

struct UnspoolProvider: TimelineProvider {
    func placeholder(in context: Context) -> UnspoolEntry { UnspoolEntry(date: Date(), data: .sample) }

    func getSnapshot(in context: Context, completion: @escaping (UnspoolEntry) -> Void) {
        let data = WidgetData.load()
        completion(UnspoolEntry(date: Date(), data: context.isPreview && data.days.isEmpty ? .sample : data))
    }

    /// The app reloads us after each save; otherwise reread at midnight (new day, prompt, streak)
    /// and every hour as a fallback.
    func getTimeline(in context: Context, completion: @escaping (Timeline<UnspoolEntry>) -> Void) {
        let now = Date()
        let midnight = Calendar.current.startOfDay(for: now.addingTimeInterval(86_400))
        let next = min(now.addingTimeInterval(60 * 60), midnight)
        completion(Timeline(entries: [UnspoolEntry(date: now, data: WidgetData.load())], policy: .after(next)))
    }
}

extension WidgetData {
    static var sample: WidgetData {
        var d = WidgetData()
        d.streak = 6
        d.wordsToday = 340
        let cal = Calendar.current
        for back in 0..<120 where back % 3 != 1 {
            d.days[dayKey(cal.date(byAdding: .day, value: -back, to: Date())!)] = [120, 420, 800, 260][back % 4]
        }
        return d
    }

    /// A snapshot from before yesterday means the streak broke since.
    func streakToday(now: Date) -> Int {
        let cal = Calendar.current
        let today = cal.startOfDay(for: now)
        let yesterday = cal.date(byAdding: .day, value: -1, to: today)!
        return words(on: today) > 0 || words(on: yesterday) > 0 ? streak : 0
    }

    func words(on day: Date) -> Int { days[Self.dayKey(day)] ?? 0 }
}

private func newEntryURL(prompt: String) -> URL {
    var c = URLComponents(string: "unspool://new")!
    c.queryItems = [URLQueryItem(name: "prompt", value: prompt)]
    return c.url!
}
private let todayURL = URL(string: "unspool://today")!

/// The same black glass as the Calendar and Find My widgets on a dark desktop.
private struct UnspoolBackground: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        if scheme == .dark {
            LinearGradient(colors: [Color(white: 0.13), Color(white: 0.03)], startPoint: .top, endPoint: .bottom)
        } else {
            LinearGradient(colors: [.white, Color(white: 0.94)], startPoint: .top, endPoint: .bottom)
        }
    }
}

// MARK: Write: today's prompt

enum Prompts {
    static let all = [
        "What's on your mind right now?",
        "What do you want today to feel like?",
        "What did you notice today that no one else did?",
        "What are you avoiding?",
        "Who made today better?",
        "What would you do with a free afternoon?",
        "What's something you changed your mind about?",
        "What's been taking up space in your head?",
        "What are you looking forward to?",
        "Describe where you are, in detail.",
        "What would make tomorrow a good day?",
        "What did you learn this week?",
        "What's a small thing you're grateful for?",
        "What are you pretending not to know?",
        "What's the song stuck in your head, and why?",
        "Write a letter to yourself a year from now.",
        "What drained you today? What filled you up?",
        "What's a conversation you keep replaying?",
        "What does a perfect ordinary day look like?",
        "What are you proud of that nobody saw?",
        "What's one thing you'd like to let go of?",
        "Who do you miss?",
        "What surprised you recently?",
        "What are you building, and why?",
        "Where do you feel stuck?",
        "What's the best thing you ate this week?",
        "What would younger you think of today?",
        "What are you curious about lately?",
        "What's a promise you want to keep?",
        "Just write. Don't stop for five minutes.",
        "What made you laugh today?",
    ]

    /// How many times ↻ was pressed today. Kept in the widget's own defaults, reset each day.
    private static let defaults = (WidgetData.group.isEmpty ? nil : UserDefaults(suiteName: WidgetData.group)) ?? .standard

    static func shuffles(on date: Date) -> Int {
        defaults.string(forKey: "shuffleDay") == WidgetData.dayKey(date) ? defaults.integer(forKey: "shuffles") : 0
    }

    static func shuffle(now: Date = Date()) {
        let key = WidgetData.dayKey(now)
        let n = defaults.string(forKey: "shuffleDay") == key ? defaults.integer(forKey: "shuffles") : 0
        defaults.set(key, forKey: "shuffleDay")
        defaults.set(n + 1, forKey: "shuffles")
    }

    /// The day's prompt, moved 7 places per shuffle (7 and the list length share no factor, so every prompt comes up before any repeats).
    static func forDay(_ date: Date) -> String {
        let day = Calendar.current.ordinality(of: .day, in: .era, for: date) ?? 0
        return all[(day + shuffles(on: date) * 7) % all.count]
    }
}

/// ↻ on the Write widget: a different prompt, without opening Unspool.
struct ShufflePromptIntent: AppIntent {
    static let title: LocalizedStringResource = "Another Prompt"
    static let isDiscoverable = false

    func perform() async throws -> some IntentResult {
        Prompts.shuffle()
        return .result()
    }
}

struct WriteWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "write", provider: UnspoolProvider()) { entry in
            WriteView(entry: entry)
                .containerBackground(for: .widget) { UnspoolBackground() }
                .widgetURL(newEntryURL(prompt: Prompts.forDay(entry.date)))
        }
        .configurationDisplayName("Write")
        .description("A prompt for today. ↻ for another; click to write about it.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct WriteView: View {
    let entry: UnspoolEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        let small = family == .systemSmall
        VStack(alignment: .leading, spacing: 0) {
            Text(entry.date, format: small ? .dateTime.weekday(.wide) : .dateTime.weekday(.wide).day().month(.wide))
                .font(.system(size: 12, weight: .semibold))
                .textCase(.uppercase)
                .tracking(0.8)
                .foregroundStyle(.secondary)
            Spacer(minLength: 6)
            Text(Prompts.forDay(entry.date))
                .contentTransition(.opacity)
                .font(.system(size: small ? 18 : 23, weight: .regular, design: .serif))
                .lineSpacing(1)
                .minimumScaleFactor(0.7)
                .lineLimit(small ? 4 : 3)
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 8)
            HStack(alignment: .center) {
                Label("Write", systemImage: "square.and.pencil")
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.primary.opacity(0.12), in: Capsule())
                Spacer()
                if !small {
                    let streak = entry.data.streakToday(now: entry.date)
                    let today = entry.data.words(on: entry.date)
                    Text(today > 0 ? "\(today.formatted()) words today" : streak > 0 ? "\(streak)-day streak" : "")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Button(intent: ShufflePromptIntent()) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 24, height: 24)
                        .background(.primary.opacity(0.12), in: Circle())
                }
                .buttonStyle(.plain)
                .help("Another prompt")
            }
        }
    }
}

// MARK: Writing: the days you wrote

struct WritingWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "writing", provider: UnspoolProvider()) { entry in
            WritingView(entry: entry)
                .containerBackground(for: .widget) { UnspoolBackground() }
                .widgetURL(todayURL)
        }
        .configurationDisplayName("Writing")
        .description("Every day you wrote. Brighter means more words.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

/// How bright a day is: nothing, then four steps up to 750+ words.
private func fill(_ level: Int) -> Double { [0.0, 0.3, 0.5, 0.75, 1.0][level] }

struct WritingView: View {
    let entry: UnspoolEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        if family == .systemSmall { MonthView(entry: entry) } else { WeeksView(entry: entry) }
    }
}

/// This month, laid out like the Calendar widget; days you wrote are lit.
struct MonthView: View {
    let entry: UnspoolEntry

    var body: some View {
        let cal = Calendar.current
        let today = cal.startOfDay(for: entry.date)
        let first = cal.date(from: cal.dateComponents([.year, .month], from: today))!
        let count = cal.range(of: .day, in: .month, for: first)!.count
        let lead = (cal.component(.weekday, from: first) - cal.firstWeekday + 7) % 7
        let symbols = cal.veryShortWeekdaySymbols
        let ordered = Array(symbols[(cal.firstWeekday - 1)...] + symbols[..<(cal.firstWeekday - 1)])
        let cols = Array(repeating: GridItem(.flexible(), spacing: 0), count: 7)
        let streak = entry.data.streakToday(now: entry.date)

        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(entry.date, format: .dateTime.month(.wide)).font(.system(size: 15, weight: .semibold))
                Spacer()
                if streak > 0 {
                    Text("\(streak)").font(.system(size: 15, weight: .semibold, design: .rounded))
                    + Text(" days").font(.system(size: 10)).foregroundStyle(.secondary)
                }
            }
            LazyVGrid(columns: cols, spacing: 2) {
                ForEach(0..<7, id: \.self) { i in
                    Text(ordered[i]).font(.system(size: 8, weight: .semibold)).foregroundStyle(.tertiary)
                }
                ForEach(0..<(lead + count), id: \.self) { i in
                    if i < lead {
                        Color.clear.frame(height: 15)
                    } else {
                        let date = cal.date(byAdding: .day, value: i - lead, to: first)!
                        DayDot(day: i - lead + 1,
                               level: WidgetData.level(entry.data.words(on: date)),
                               isToday: date == today,
                               isFuture: date > today)
                    }
                }
            }
            Spacer(minLength: 0)
        }
    }
}

struct DayDot: View {
    let day: Int
    let level: Int
    let isToday: Bool
    let isFuture: Bool

    var body: some View {
        ZStack {
            Circle().fill(.primary.opacity(fill(level)))
            if isToday { Circle().strokeBorder(.primary.opacity(0.9), lineWidth: 1) }
            Text("\(day)")
                .font(.system(size: 8, weight: level > 0 ? .bold : .medium))
                .foregroundStyle(level >= 3 ? AnyShapeStyle(.background) : AnyShapeStyle(isFuture ? .tertiary : .secondary))
        }
        .frame(width: 15, height: 15)
    }
}

/// The last ~20 weeks, one dot per day, like the chart in Unspool's sidebar.
struct WeeksView: View {
    let entry: UnspoolEntry

    var body: some View {
        let streak = entry.data.streakToday(now: entry.date)
        let today = entry.data.words(on: entry.date)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("\(streak)").font(.system(size: 26, weight: .semibold, design: .rounded))
                Text(streak == 1 ? "day in a row" : "days in a row").font(.system(size: 12)).foregroundStyle(.secondary)
                Spacer()
                Text(today > 0 ? "\(today.formatted()) words today" : "Nothing yet today")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
            GeometryReader { geo in
                let gap: CGFloat = 3
                let side = (geo.size.height - gap * 6) / 7
                let weeks = max(1, Int((geo.size.width + gap) / (side + gap)))
                let cal = Calendar.current
                let day0 = cal.startOfDay(for: entry.date)
                let weekday = (cal.component(.weekday, from: day0) - cal.firstWeekday + 7) % 7
                let start = cal.date(byAdding: .day, value: -(weeks - 1) * 7 - weekday, to: day0)!
                let used = CGFloat(weeks) * (side + gap) - gap
                Canvas { ctx, _ in
                    for w in 0..<weeks {
                        for d in 0..<7 {
                            guard let date = cal.date(byAdding: .day, value: w * 7 + d, to: start), date <= day0 else { continue }
                            let level = WidgetData.level(entry.data.words(on: date))
                            let rect = CGRect(x: (geo.size.width - used) / 2 + CGFloat(w) * (side + gap),
                                              y: CGFloat(d) * (side + gap), width: side, height: side)
                            ctx.fill(Path(ellipseIn: rect), with: .style(.primary.opacity(level == 0 ? 0.1 : fill(level))))
                            if date == day0 {
                                ctx.stroke(Path(ellipseIn: rect.insetBy(dx: -1.5, dy: -1.5)), with: .style(.primary.opacity(0.8)), lineWidth: 1)
                            }
                        }
                    }
                }
            }
        }
    }
}

// MARK: Today: prompt, streak, ↻ and Write in one

struct TodayWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "today", provider: UnspoolProvider()) { entry in
            TodayView(entry: entry)
                .containerBackground(for: .widget) { UnspoolBackground() }
                .widgetURL(newEntryURL(prompt: Prompts.forDay(entry.date)))
        }
        .configurationDisplayName("Today")
        .description("Today's prompt and your streak. ↻ for another prompt; click to write.")
        .supportedFamilies([.systemMedium])
    }
}

struct TodayView: View {
    let entry: UnspoolEntry

    var body: some View {
        let streak = entry.data.streakToday(now: entry.date)
        let today = entry.data.words(on: entry.date)
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 0) {
                Text(entry.date, format: .dateTime.weekday(.wide).day().month(.wide))
                    .font(.system(size: 11, weight: .semibold))
                    .textCase(.uppercase)
                    .tracking(0.8)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Text(Prompts.forDay(entry.date))
                    .font(.system(size: 20, design: .serif))
                    .minimumScaleFactor(0.7)
                    .lineLimit(3)
                    .contentTransition(.opacity)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Spacer(minLength: 6)
                HStack {
                    Label("Write", systemImage: "square.and.pencil")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(.primary.opacity(0.12), in: Capsule())
                    Spacer()
                    Button(intent: ShufflePromptIntent()) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(width: 24, height: 24)
                            .background(.primary.opacity(0.12), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help("Another prompt")
                }
            }

            Rectangle().fill(.primary.opacity(0.1)).frame(width: 1)

            VStack(spacing: 2) {
                Spacer(minLength: 0)
                Text("\(streak)")
                    .font(.system(size: 40, weight: .semibold, design: .rounded))
                    .contentTransition(.numericText())
                Text(streak == 1 ? "day in a row" : "days in a row")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                WeekDots(entry: entry)
                Spacer(minLength: 6)
                Text(today > 0 ? "\(today.formatted()) today" : "Nothing yet")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .frame(width: 92)
        }
    }
}

/// This week, one dot a day: lit by words written, today ringed, days ahead dim.
struct WeekDots: View {
    let entry: UnspoolEntry

    var body: some View {
        let cal = Calendar.current
        let today = cal.startOfDay(for: entry.date)
        let weekday = (cal.component(.weekday, from: today) - cal.firstWeekday + 7) % 7
        let start = cal.date(byAdding: .day, value: -weekday, to: today)!
        HStack(spacing: 3) {
            ForEach(0..<7, id: \.self) { i in
                let date = cal.date(byAdding: .day, value: i, to: start)!
                let level = WidgetData.level(entry.data.words(on: date))
                ZStack {
                    Circle().fill(.primary.opacity(date > today ? 0.05 : (level == 0 ? 0.12 : fill(level))))
                    if date == today { Circle().strokeBorder(.primary.opacity(0.9), lineWidth: 1) }
                }
                .frame(width: 10, height: 10)
            }
        }
    }
}
