import Foundation

extension HistoryArchive {
    /// UTC RFC 3339 times for the archive (`2026-11-11T02:33:23.270Z`).
    /// Hand-written civil-date arithmetic: thread-safe, no formatter allocation per call.
    enum Time {
        /// Validated archive time: `YYYY-MM-DDTHH:mm:ss(.fraction)?Z`, real calendar values only
        /// (equivalent to the web check `new Date(ms).toISOString() === input`). Precision is
        /// truncated to milliseconds like JS `Date`.
        static func parseArchive(_ value: String) -> Date? {
            let bytes = Array(value.utf8)
            // 19 chars + optional ".digits" + "Z"
            guard bytes.count >= 20, bytes.last == UInt8(ascii: "Z") else { return nil }
            guard bytes[4] == UInt8(ascii: "-"), bytes[7] == UInt8(ascii: "-"), bytes[10] == UInt8(ascii: "T"),
                  bytes[13] == UInt8(ascii: ":"), bytes[16] == UInt8(ascii: ":"),
                  let year = digits(bytes, 0, 4), let month = digits(bytes, 5, 2), let day = digits(bytes, 8, 2),
                  let hour = digits(bytes, 11, 2), let minute = digits(bytes, 14, 2),
                  let second = digits(bytes, 17, 2) else { return nil }
            var millis = 0
            if bytes.count > 20 {
                // ".d+" between index 19 and the trailing Z
                guard bytes[19] == UInt8(ascii: "."), bytes.count >= 22 else { return nil }
                let fraction = bytes[20 ..< bytes.count - 1]
                guard fraction.allSatisfy(isDigit) else { return nil }
                for (index, byte) in fraction.prefix(3).enumerated() {
                    millis += Int(byte - 48) * [100, 10, 1][index]
                }
            }
            guard (1 ... 12).contains(month), day >= 1, day <= daysInMonth(year, month),
                  hour < 24, minute < 60, second < 60 else { return nil }
            return date(year: year, month: month, day: day, hour: hour, minute: minute, second: second,
                        millis: millis, offsetSeconds: 0)
        }

        /// `new Date(ms).toISOString()` (millisecond precision, UTC, `Z`).
        static func format(_ date: Date) -> String {
            let totalMillis = Int64((date.timeIntervalSince1970 * 1000).rounded())
            var days = totalMillis / 86_400_000
            var rest = totalMillis % 86_400_000
            if rest < 0 {
                rest += 86_400_000
                days -= 1
            }
            let (year, month, day) = civil(fromDays: days)
            let ms = Int(rest % 1000)
            let seconds = Int(rest / 1000)
            let text = pad(year, 4) + "-" + pad(month, 2) + "-" + pad(day, 2) + "T"
                + pad(seconds / 3600, 2) + ":" + pad(seconds / 60 % 60, 2) + ":" + pad(seconds % 60, 2)
                + "." + pad(ms, 3) + "Z"
            return text
        }

        /// Source dates may be arbitrary raw strings (page_age, published_at); unparseable → nil
        /// (mirrors `isoOrNull` / `Date.parse`).
        static func isoOrNull(_ value: String?) -> String? {
            guard let value, let date = parseLenient(value) else { return nil }
            return format(date)
        }

        /// Lenient parse approximating `Date.parse`: RFC 3339 / ISO 8601 with Z or offset (date-time
        /// without offset is local time, date-only is UTC), then RFC 1123-style strings.
        static func parseLenient(_ raw: String) -> Date? {
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if value.isEmpty { return nil }
            if let date = parseISO(Array(value.utf8)) { return date }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(identifier: "UTC")
            for format in ["EEE, dd MMM yyyy HH:mm:ss zzz", "EEE, d MMM yyyy HH:mm:ss Z", "dd MMM yyyy HH:mm:ss zzz",
                           "EEE MMM dd yyyy HH:mm:ss 'GMT'Z", "yyyy/MM/dd HH:mm:ss", "yyyy/MM/dd"] {
                formatter.dateFormat = format
                if let date = formatter.date(from: value) { return date }
            }
            return nil
        }

        // MARK: - Private

        private static func parseISO(_ bytes: [UInt8]) -> Date? {
            guard bytes.count >= 10, bytes[4] == UInt8(ascii: "-"), bytes[7] == UInt8(ascii: "-"),
                  let year = digits(bytes, 0, 4), let month = digits(bytes, 5, 2), let day = digits(bytes, 8, 2),
                  (1 ... 12).contains(month), day >= 1, day <= daysInMonth(year, month) else { return nil }
            if bytes.count == 10 {
                return date(year: year, month: month, day: day, hour: 0, minute: 0, second: 0, millis: 0,
                            offsetSeconds: 0)
            }
            guard bytes.count >= 16, bytes[10] == UInt8(ascii: "T") || bytes[10] == UInt8(ascii: " "),
                  bytes[13] == UInt8(ascii: ":"), let hour = digits(bytes, 11, 2), let minute = digits(bytes, 14, 2),
                  hour < 24, minute < 60 else { return nil }
            var index = 16
            var second = 0
            var millis = 0
            if index < bytes.count, bytes[index] == UInt8(ascii: ":") {
                guard let value = digits(bytes, index + 1, 2), value < 60 else { return nil }
                second = value
                index += 3
                if index < bytes.count, bytes[index] == UInt8(ascii: ".") {
                    index += 1
                    let start = index
                    while index < bytes.count, isDigit(bytes[index]) {
                        if index - start < 3 { millis += Int(bytes[index] - 48) * [100, 10, 1][index - start] }
                        index += 1
                    }
                    guard index > start else { return nil }
                }
            }
            var offset: Int?
            if index == bytes.count {
                offset = nil
            } else if bytes[index] == UInt8(ascii: "Z"), index + 1 == bytes.count {
                offset = 0
            } else if bytes[index] == UInt8(ascii: "+") || bytes[index] == UInt8(ascii: "-") {
                let sign = bytes[index] == UInt8(ascii: "-") ? -1 : 1
                let rest = Array(bytes[(index + 1)...])
                let hours: Int?
                let minutes: Int?
                if rest.count == 5, rest[2] == UInt8(ascii: ":") {
                    hours = digits(rest, 0, 2)
                    minutes = digits(rest, 3, 2)
                } else if rest.count == 4 {
                    hours = digits(rest, 0, 2)
                    minutes = digits(rest, 2, 2)
                } else if rest.count == 2 {
                    hours = digits(rest, 0, 2)
                    minutes = 0
                } else {
                    return nil
                }
                guard let hours, let minutes, hours < 24, minutes < 60 else { return nil }
                offset = sign * (hours * 3600 + minutes * 60)
            } else {
                return nil
            }
            let resolvedOffset: Int
            if let offset {
                resolvedOffset = offset
            } else {
                // JS treats a date-time without offset as local time.
                let utc = date(year: year, month: month, day: day, hour: hour, minute: minute, second: second,
                               millis: millis, offsetSeconds: 0)
                resolvedOffset = TimeZone.current.secondsFromGMT(for: utc)
            }
            return date(year: year, month: month, day: day, hour: hour, minute: minute, second: second,
                        millis: millis, offsetSeconds: resolvedOffset)
        }

        private static func isDigit(_ byte: UInt8) -> Bool { byte >= 48 && byte <= 57 }

        private static func digits(_ bytes: [UInt8], _ start: Int, _ count: Int) -> Int? {
            guard start >= 0, start + count <= bytes.count else { return nil }
            var value = 0
            for byte in bytes[start ..< start + count] {
                guard isDigit(byte) else { return nil }
                value = value * 10 + Int(byte - 48)
            }
            return value
        }

        private static func pad(_ value: Int, _ width: Int) -> String {
            let text = String(value)
            return text.count >= width ? text : String(repeating: "0", count: width - text.count) + text
        }

        private static func isLeap(_ year: Int) -> Bool {
            (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
        }

        private static func daysInMonth(_ year: Int, _ month: Int) -> Int {
            switch month {
            case 2: isLeap(year) ? 29 : 28
            case 4, 6, 9, 11: 30
            default: 31
            }
        }

        /// Days since 1970-01-01 for a proleptic Gregorian date (H. Hinnant's algorithm).
        private static func days(fromCivil year: Int, _ month: Int, _ day: Int) -> Int64 {
            let y = Int64(month <= 2 ? year - 1 : year)
            let era = (y >= 0 ? y : y - 399) / 400
            let yoe = y - era * 400
            let m = Int64(month)
            let doy = (153 * (m > 2 ? m - 3 : m + 9) + 2) / 5 + Int64(day) - 1
            let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
            return era * 146_097 + doe - 719_468
        }

        private static func civil(fromDays value: Int64) -> (Int, Int, Int) {
            let z = value + 719_468
            let era = (z >= 0 ? z : z - 146_096) / 146_097
            let doe = z - era * 146_097
            let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365
            let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
            let mp = (5 * doy + 2) / 153
            let day = doy - (153 * mp + 2) / 5 + 1
            let month = mp < 10 ? mp + 3 : mp - 9
            let year = yoe + era * 400 + (month <= 2 ? 1 : 0)
            return (Int(year), Int(month), Int(day))
        }

        private static func date(year: Int, month: Int, day: Int, hour: Int, minute: Int, second: Int,
                                 millis: Int, offsetSeconds: Int) -> Date {
            let dayCount = days(fromCivil: year, month, day)
            let seconds = dayCount * 86400 + Int64(hour * 3600 + minute * 60 + second - offsetSeconds)
            let totalMillis = seconds * 1000 + Int64(millis)
            return Date(timeIntervalSince1970: Double(totalMillis) / 1000)
        }
    }
}
