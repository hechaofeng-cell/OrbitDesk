import Foundation

/// The subset that can be represented without guessing an anchor date or interval.
struct JobSchedule: Sendable {
    let minutes, hours, days, months, weekdays: Set<Int>
    let zone: TimeZone
    let eitherDay: Bool

    init(_ raw: String) throws {
        let error = CoreError("暂不支持此时间规则")
        func field(_ expression: String, _ bounds: ClosedRange<Int>) throws -> Set<Int> {
            var values = Set<Int>()
            for entry in expression.components(separatedBy: ",") {
                let parts = entry.components(separatedBy: "/")
                guard parts.count <= 2, let step = Int(parts.count == 2 ? parts[1] : "1"),
                      (1...bounds.count).contains(step) else { throw error }
                let span = parts[0].components(separatedBy: "-")
                if parts[0] == "*" {
                    values.formUnion(stride(from: bounds.lowerBound, through: bounds.upperBound, by: step))
                } else {
                    guard span.count <= 2, let a = Int(span[0]), let b = Int(span.last!),
                          bounds.contains(a), bounds.contains(b), a <= b,
                          span.count == 2 || parts.count == 1 else { throw error }
                    values.formUnion(stride(from: a, through: b, by: step))
                }
            }
            return values
        }
        if raw.hasPrefix("RRULE:") || raw.hasPrefix("FREQ=") {
            let rule = raw.hasPrefix("RRULE:") ? String(raw.dropFirst(6)) : raw
            var kv = [String: String]()
            for item in rule.components(separatedBy: ";") {
                let parts = item.components(separatedBy: "=")
                guard parts.count == 2, ["FREQ","INTERVAL","BYDAY","BYHOUR","BYMINUTE"].contains(parts[0]),
                      kv[parts[0]] == nil else { throw error }
                kv[parts[0]] = parts[1]
            }
            guard let freq = kv["FREQ"], ["DAILY","WEEKLY"].contains(freq),
                  kv["INTERVAL"] ?? "1" == "1", freq != "WEEKLY" || kv["BYDAY"] != nil,
                  let h = kv["BYHOUR"], let m = kv["BYMINUTE"],
                  (h + m).allSatisfy({ $0.isNumber || $0 == "," }) else { throw error }
            let names = ["SU","MO","TU","WE","TH","FR","SA"]
            weekdays = try Set((kv["BYDAY"] ?? names.joined(separator: ",")).components(separatedBy: ",").map {
                guard let i = names.firstIndex(of: $0) else { throw error }
                return i
            })
            hours = try field(h, 0...23)
            minutes = try field(m, 0...59)
            days = Set(1...31)
            months = Set(1...12)
            zone = .current
            eitherDay = false
        } else {
            var fields = raw.split(separator: " ").map(String.init)
            if fields.first?.hasPrefix("CRON_TZ=") == true {
                guard let tz = TimeZone(identifier: String(fields.removeFirst().dropFirst(8))) else { throw error }
                zone = tz
            } else { zone = .current }
            guard fields.count == 5 else { throw error }
            minutes = try field(fields[0], 0...59)
            hours = try field(fields[1], 0...23)
            days = try field(fields[2], 1...31)
            months = try field(fields[3], 1...12)
            weekdays = Set(try field(fields[4], 0...7).map { $0 % 7 })
            eitherDay = !fields[2].hasPrefix("*") && !fields[4].hasPrefix("*")
        }
    }

    func next(after date: Date) -> Date? {
        occurrence(date, backwards: false)
    }

    func latest(at date: Date) -> Date? {
        occurrence(date, backwards: true)
    }

    private func occurrence(_ date: Date, backwards: Bool) -> Date? {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        var day = cal.startOfDay(for: date)
        let orderedHours = backwards ? hours.sorted(by: >) : hours.sorted()
        let orderedMinutes = backwards ? minutes.sorted(by: >) : minutes.sorted()
        let startingMinute = cal.component(.hour, from: date) * 60 + cal.component(.minute, from: date)
        for offset in 0...3000 {
            let dom = days.contains(cal.component(.day, from: day))
            let dow = weekdays.contains(cal.component(.weekday, from: day) - 1)
            if months.contains(cal.component(.month, from: day)) && (eitherDay ? dom || dow : dom && dow) {
                for h in orderedHours {
                    for m in orderedMinutes {
                        if offset == 0 && (backwards ? h * 60 + m > startingMinute : h * 60 + m <= startingMinute) { continue }
                        guard let candidate = cal.date(bySettingHour: h, minute: m, second: 0, of: day,
                            matchingPolicy: .strict, repeatedTimePolicy: .first),
                            (backwards ? candidate <= date : candidate > date), cal.isDate(candidate, inSameDayAs: day) else { continue }
                        return candidate
                    }
                }
            }
            guard let tomorrow = cal.date(byAdding: .day, value: backwards ? -1 : 1, to: day) else { return nil }
            day = tomorrow
        }
        return nil
    }
}
