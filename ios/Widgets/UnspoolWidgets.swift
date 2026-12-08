import AppIntents
import SwiftUI
import WidgetKit

@main
struct UnspoolWidgets: WidgetBundle {
    var body: some Widget {
        StreakWidget()
        ChartWidget()
        TodayControl()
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

    /// Until midnight, when "today" and the streak move on. The app reloads it after each save.
    func getTimeline(in context: Context, completion: @escaping (Timeline<UnspoolEntry>) -> Void) {
        let midnight = Calendar.current.startOfDay(for: Date().addingTimeInterval(86_400))
        completion(Timeline(entries: [UnspoolEntry(date: Date(), data: WidgetData.load())], policy: .after(midnight)))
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

    /// The streak as it stands now: a stale snapshot from before yesterday counts as broken.
    func streakToday(now: Date = Date()) -> Int {
        let cal = Calendar.current
        let today = cal.startOfDay(for: now)
        let yesterday = cal.date(byAdding: .day, value: -1, to: today)!
        let wroteRecently = (days[Self.dayKey(today)] ?? 0) > 0 || (days[Self.dayKey(yesterday)] ?? 0) > 0
        return wroteRecently ? streak : 0
    }

    func words(on day: Date) -> Int { days[Self.dayKey(day)] ?? 0 }
}

private let chartColors: [(Color, Color)] = [
    (Color(red: 0.92, green: 0.93, blue: 0.94), Color(red: 0.12, green: 0.14, blue: 0.16)),
    (Color(red: 0.61, green: 0.91, blue: 0.66), Color(red: 0.05, green: 0.27, blue: 0.16)),
    (Color(red: 0.25, green: 0.77, blue: 0.39), Color(red: 0.0, green: 0.43, blue: 0.2)),
    (Color(red: 0.19, green: 0.63, blue: 0.31), Color(red: 0.15, green: 0.65, blue: 0.25)),
    (Color(red: 0.13, green: 0.43, blue: 0.22), Color(red: 0.22, green: 0.83, blue: 0.33)),
]

// MARK: Streak

struct StreakWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "streak", provider: UnspoolProvider()) { entry in
            StreakView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
                .widgetURL(URL(string: "unspool://today"))
        }
        .configurationDisplayName("Streak")
        .description("Days in a row you've written, and today's words. Tap to write.")
        .supportedFamilies([.systemSmall, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

struct StreakView: View {
    let entry: UnspoolEntry
    @Environment(\.widgetFamily) private var family

    private var streak: Int { entry.data.streakToday(now: entry.date) }
    private var today: Int { entry.data.words(on: entry.date) }

    var body: some View {
        switch family {
        case .accessoryCircular:
            Gauge(value: Double(min(today, 750)), in: 0...750) {
                Image(systemName: "square.and.pencil")
            } currentValueLabel: {
                Text("\(streak)")
            }
            .gaugeStyle(.accessoryCircular)
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 1) {
                Text("Unspool").font(.headline).widgetAccentable()
                Text(streak == 1 ? "1-day streak" : "\(streak)-day streak")
                Text(today > 0 ? "\(today.formatted()) words today" : "Nothing yet today").foregroundStyle(.secondary)
            }
        case .accessoryInline:
            Text(today > 0 ? "\(streak)-day streak · \(today) words" : "\(streak)-day streak")
        default:
            VStack(alignment: .leading, spacing: 4) {
                Image(systemName: "square.and.pencil").font(.title3).foregroundStyle(.secondary)
                Spacer()
                Text("\(streak)")
                    .font(.system(size: 46, weight: .semibold, design: .rounded))
                    .contentTransition(.numericText())
                Text(streak == 1 ? "day in a row" : "days in a row").font(.footnote).foregroundStyle(.secondary)
                Text(today > 0 ? "\(today.formatted()) words today" : "Nothing yet today")
                    .font(.footnote.weight(.medium))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: Chart

struct ChartWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "chart", provider: UnspoolProvider()) { entry in
            ChartWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
                .widgetURL(URL(string: "unspool://today"))
        }
        .configurationDisplayName("Writing")
        .description("Every day you've written, like Unspool's chart.")
        .supportedFamilies([.systemMedium])
    }
}

struct ChartWidgetView: View {
    let entry: UnspoolEntry
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                let streak = entry.data.streakToday(now: entry.date)
                Text(streak == 1 ? "1-day streak" : "\(streak)-day streak").font(.headline)
                Spacer()
                let today = entry.data.words(on: entry.date)
                Text(today > 0 ? "\(today.formatted()) today" : "Write today").font(.footnote).foregroundStyle(.secondary)
            }
            GeometryReader { geo in
                let gap: CGFloat = 3
                let side = (geo.size.height - gap * 6) / 7
                let weeks = max(1, Int((geo.size.width + gap) / (side + gap)))
                let cal = Calendar.current
                let today = cal.startOfDay(for: entry.date)
                let weekday = (cal.component(.weekday, from: today) - cal.firstWeekday + 7) % 7
                let start = cal.date(byAdding: .day, value: -(weeks - 1) * 7 - weekday, to: today)!
                Canvas { ctx, _ in
                    for w in 0..<weeks {
                        for d in 0..<7 {
                            guard let date = cal.date(byAdding: .day, value: w * 7 + d, to: start), date <= today else { continue }
                            let level = WidgetData.level(entry.data.words(on: date))
                            let c = chartColors[level]
                            let rect = CGRect(x: CGFloat(w) * (side + gap), y: CGFloat(d) * (side + gap), width: side, height: side)
                            ctx.fill(Path(roundedRect: rect, cornerRadius: 2), with: .color(scheme == .dark ? c.1 : c.0))
                        }
                    }
                }
            }
        }
    }
}

// MARK: Control Center, Lock Screen, Action button

struct TodayControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "in.divyansh.unspool.today") {
            ControlWidgetButton(action: OpenURLIntent(URL(string: "unspool://today")!)) {
                Label("Write in Unspool", systemImage: "square.and.pencil")
            }
        }
        .displayName("Write in Unspool")
        .description("Opens today's page.")
    }
}
