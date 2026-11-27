import Foundation

public struct YearMonth: Hashable, Codable, Comparable, Sendable {
    public let year: Int
    public let month: Int

    public init?(year: Int, month: Int) {
        guard (1...12).contains(month), year >= 1970, year <= 9999 else {
            return nil
        }
        self.year = year
        self.month = month
    }

    public init?(isoString: String) {
        let parts = isoString.split(separator: "-")
        guard parts.count == 2,
              parts[0].count == 4,
              parts[1].count == 2,
              let year = Int(parts[0]),
              let month = Int(parts[1]) else {
            return nil
        }
        self.init(year: year, month: month)
    }

    public static func current(now: Date = Date()) -> YearMonth {
        let calendar = Self.utcCalendar
        let components = calendar.dateComponents([.year, .month], from: now)
        return YearMonth(year: components.year ?? 2026, month: components.month ?? 1)!
    }

    public var isoString: String {
        String(format: "%04d-%02d", year, month)
    }

    public var invoiceMonth: String {
        String(format: "%04d%02d", year, month)
    }

    public var startDateUTC: Date {
        let components = DateComponents(year: year, month: month, day: 1, hour: 0, minute: 0, second: 0)
        return Self.utcCalendar.date(from: components)!
    }

    public var endDateUTC: Date {
        next().startDateUTC
    }

    public func previous() -> YearMonth {
        if month == 1 {
            return YearMonth(year: year - 1, month: 12)!
        }
        return YearMonth(year: year, month: month - 1)!
    }

    public func next() -> YearMonth {
        if month == 12 {
            return YearMonth(year: year + 1, month: 1)!
        }
        return YearMonth(year: year, month: month + 1)!
    }

    public var displayName: String {
        let formatter = DateFormatter()
        formatter.calendar = Self.utcCalendar
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MMM yyyy"
        return formatter.string(from: startDateUTC)
    }

    public static func < (lhs: YearMonth, rhs: YearMonth) -> Bool {
        if lhs.year != rhs.year {
            return lhs.year < rhs.year
        }
        return lhs.month < rhs.month
    }

    private static var utcCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }
}
