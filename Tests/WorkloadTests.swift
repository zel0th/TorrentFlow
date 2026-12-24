import Foundation

@main struct WorkloadTests {
    static func main() throws {
        var schedule = BandwidthSchedule(enabled: true, startMinute: 60, endMinute: 120)
        precondition(!schedule.isActive(minute: 59) && schedule.isActive(minute: 60) && schedule.isActive(minute: 119) && !schedule.isActive(minute: 120))
        schedule.startMinute = 22*60; schedule.endMinute = 7*60
        precondition(!schedule.isActive(minute: 1319) && schedule.isActive(minute: 1320) && schedule.isActive(minute: 0) && schedule.isActive(minute: 419) && !schedule.isActive(minute: 420))
        schedule.endMinute = schedule.startMinute; precondition(!schedule.isValid && !schedule.isActive(minute: 1330))
        schedule.endMinute = 120; schedule.enabled = false; precondition(!schedule.isActive(minute: 10))
        schedule.enabled = true; schedule.startMinute = -1; precondition(!schedule.isValid && !schedule.isActive(minute: 10))
        schedule.startMinute = 60; schedule.endMinute = 120
        precondition(!schedule.isActive(minute: 1440))
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(secondsFromGMT: 3600)!
        let localStart = calendar.date(from: DateComponents(year: 2026, month: 12, day: 24, hour: 1))!
        precondition(schedule.isActive(at: localStart, calendar: calendar))
        let restoredSchedule = try JSONDecoder().decode(BandwidthSchedule.self, from: JSONEncoder().encode(schedule)); precondition(restoredSchedule == schedule)
        var categories = TransferCategories()
        precondition(categories.assign("  Сериалы  ", to: "a") && categories.label(for: "a") == "Сериалы")
        precondition(categories.assign("сериалы", to: "b") && categories.names == ["Сериалы"])
        precondition(!categories.assign("a\u{0000}b", to: "a"))
        precondition(!categories.assign(String(repeating: "я", count: 61), to: "a"))
        precondition(categories.label(for: "a") == "Сериалы")
        precondition(CategoryFilter.all.matches(nil) && CategoryFilter.unassigned.matches(nil) && !CategoryFilter.unassigned.matches("Сериалы") && CategoryFilter.label("Сериалы").matches(categories.label(for: "b")))
        let restored = TransferCategories.restore(try JSONEncoder().encode(categories)); precondition(restored == categories)
        precondition(TransferCategories.restore(Data("broken".utf8)) == nil)
        precondition(TransferCategories.restore(Data(repeating: 0, count: TransferCategories.maximumRecordBytes+1)) == nil)
        precondition(categories.assign("", to: "a") && categories.label(for: "a") == nil)
        categories.remove("b"); precondition(categories.names.isEmpty)
        let tracker = try JSONDecoder().decode(TrackerObservation.self, from: Data(#"{"url":"https://login:password@tracker.example.org:443/passkey/announce?k=secret","state":"mixed"}"#.utf8))
        precondition(tracker.safeEndpoint == "https://tracker.example.org:443" && !tracker.safeEndpoint.contains("secret"))
        print("PASS daily and overnight local schedule, invalid inputs, category persistence and redacted tracker endpoint")
    }
}
