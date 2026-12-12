import AllInOneIMECore
@testable import AllInOneIMELinux
import Foundation
import Testing

/// `LinuxRelativeDays`: the reminder parser on Linux reads 明天 / 后天 / "tomorrow" as the Mac's detector does.
struct RelativeDaysTests {
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return calendar
    }()

    static func date(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
    }

    func parse(_ text: String, at now: Date) -> ReminderDraft {
        let detector = LinuxRelativeDays(calendar: Self.calendar, now: { now })
        return ReminderParser(calendar: Self.calendar, detect: { detector.dates(in: $0) }).parse(text, now: now)
    }

    @Test func tomorrowAfternoonIsTomorrow() {
        // Just after midnight, and in the afternoon: 明天 is the next calendar day either way.
        for now in [Self.date(12, 12, 0, 14), Self.date(12, 12, 16)] {
            let draft = parse("明天下午三点开会", at: now)
            #expect(draft.title == "开会")
            #expect(draft.due == DateComponents(year: 2026, month: 12, day: 13, hour: 15, minute: 0))
            #expect(draft.hasTime)
        }
    }

    @Test func theOtherRelativeDays() {
        let now = Self.date(12, 12, 9)
        #expect(parse("后天交报告", at: now).due == DateComponents(year: 2026, month: 12, day: 14))
        #expect(parse("后天交报告", at: now).title == "交报告")
        #expect(parse("大后天9点体检", at: now).due == DateComponents(year: 2026, month: 12, day: 15, hour: 9, minute: 0))
        #expect(parse("今天下午5点取快递", at: now).due == DateComponents(year: 2026, month: 12, day: 12, hour: 17, minute: 0))
        #expect(parse("明晚8点看电影", at: now).due == DateComponents(year: 2026, month: 12, day: 13, hour: 20, minute: 0))
        #expect(parse("call mom tomorrow at 3pm", at: now).due == DateComponents(year: 2026, month: 12, day: 13, hour: 15, minute: 0))
        #expect(parse("pay rent the day after tomorrow", at: now).due == DateComponents(year: 2026, month: 12, day: 14))
    }

    @Test func notADay() {
        // 后天性 is "acquired", not "the day after tomorrow"; a word that only contains "today" is no day.
        let detector = LinuxRelativeDays(calendar: Self.calendar, now: { Self.date(12, 12, 9) })
        #expect(detector.dates(in: "后天性免疫").isEmpty)
        #expect(detector.dates(in: "todays").isEmpty)
        #expect(Platform.linux.dates is LinuxRelativeDays)
    }
}
