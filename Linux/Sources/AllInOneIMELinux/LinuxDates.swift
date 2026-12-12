import AllInOneIMECore
import Foundation

/// The days written relative to today (今天, 明天, 后天, 大后天, "today", "tomorrow", "the day after tomorrow"),
/// found for the reminder parser (`ReminderParser.detect`). On the Mac NSDataDetector finds them; the core's rules
/// alone (`RulesOnlyDateDetector`, what a Linux Foundation leaves) read clock times, weekdays and days of the month but
/// not these, so without this 「明天下午3点开会」 was due today at 15:00 and kept 明天 in its title. Each match is
/// that day (at noon, as the detector gives a day with no time); the parser reads the day from it and joins it
/// with the clock time the rules find next to it.
public struct LinuxRelativeDays: DateDetector {
    public var calendar: Calendar
    public var now: @Sendable () -> Date

    public init(calendar: Calendar = ReminderParser.localCalendar, now: @escaping @Sendable () -> Date = { Date() }) {
        self.calendar = calendar
        self.now = now
    }

    /// The words and how many days after today each means; longer ones first, so 大后天 is not read as 后天.
    static let words: [(pattern: String, days: Int)] = [
        ("大后天", 3), ("后天(?!性)", 2), ("明天|明日", 1), ("今天|今日", 0),
        ("\\b(?:the\\s+)?day\\s+after\\s+tomorrow\\b", 2), ("\\btomorrow\\b", 1), ("\\btoday\\b", 0),
    ]
    private static let expressions: [(NSRegularExpression, Int)] = words.compactMap { word in
        (try? NSRegularExpression(pattern: word.pattern, options: [.caseInsensitive])).map { ($0, word.days) }
    }

    public func dates(in text: String) -> [ReminderParser.Match] {
        let today = calendar.startOfDay(for: now())
        var taken: [Range<String.Index>] = []
        var found: [ReminderParser.Match] = []
        for (expression, days) in Self.expressions {
            for match in expression.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let range = Range(match.range, in: text), !taken.contains(where: { $0.overlaps(range) }),
                      let day = calendar.date(byAdding: .day, value: days, to: today),
                      let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: day) else { continue }
                taken.append(range)
                found.append(ReminderParser.Match(range: range, date: noon))
            }
        }
        return found.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }
}
