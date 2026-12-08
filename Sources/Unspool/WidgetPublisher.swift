import Foundation
import UnspoolCore
import WidgetKit

/// Writes what the desktop widgets show (streak, words per day) into the shared group folder.
/// Reloads the widgets right away (WidgetKit costs some RAM; the user is fine with that since Unspool is open only to write).
@MainActor
enum WidgetPublisher {
    private static var last = WidgetData()
    private static var pending: DispatchWorkItem?

    static func publishSoon(_ log: ActivityLog) {
        #if UNSPOOL_HARNESS
        return
        #else
        pending?.cancel()
        let work = DispatchWorkItem { publish(log) }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
        #endif
    }

    private static func publish(_ log: ActivityLog) {
        var data = WidgetData()
        data.streak = log.streak()
        data.wordsToday = log.words(on: Date())
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        for back in 0..<140 {
            guard let day = cal.date(byAdding: .day, value: -back, to: today) else { continue }
            let w = log.words(on: day)
            if w > 0 { data.days[WidgetData.dayKey(day)] = w }
        }
        guard data != last else { return }
        last = data
        data.updated = Date()
        data.save()
        WidgetCenter.shared.reloadAllTimelines()
    }
}
