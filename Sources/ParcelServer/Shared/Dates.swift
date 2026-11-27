import Foundation

private let timestampStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
// UTC with milliseconds, rounded to the nearest one; the format style would truncate.
func timestamp(_ date: Date) -> String {
  let milliseconds = (date.timeIntervalSince1970 * 1000).rounded()
  let seconds = (milliseconds / 1000).rounded(.down)
  let whole = Date(timeIntervalSince1970: seconds).formatted(Date.ISO8601FormatStyle())
  return whole.dropLast() + String(format: ".%03dZ", Int(milliseconds - seconds * 1000))
}
func parseTimestamp(_ value: String) throws -> Date {
  let pattern =
    #"^\d{4}-\d{2}-\d{2}T(?:[01]\d|2[0-3]):[0-5]\d:[0-5]\d(\.\d+)?(Z|[+-](?:[01]\d|2[0-3]):[0-5]\d)$"#
  guard value.range(of: pattern, options: .regularExpression) != nil else {
    throw ServerError.invalidArgument(
      "expected RFC 3339 timestamp with an explicit offset")
  }
  try validateDay(String(value.prefix(10)))
  // The style accepts any number of fraction digits, or none, as RFC 3339 allows.
  guard let date = try? timestampStyle.parse(value) else {
    throw ServerError.invalidArgument("invalid timestamp")
  }
  return date
}
func validateDay(_ value: String) throws {
  let parts = value.split(separator: "-").map { Int($0) }
  guard value.range(of: #"^\d{4}-\d{2}-\d{2}\z"#, options: .regularExpression) != nil,
    parts.count == 3, let year = parts[0], let month = parts[1], let day = parts[2],
    (1...9999).contains(year),
    DateComponents(year: year, month: month, day: day)
      .isValidDate(in: Calendar(identifier: .gregorian))
  else {
    throw ServerError.invalidArgument("calendar days must be valid Gregorian YYYY-MM-DD")
  }
}

// Parcel's wall-clock format for expected and event dates: no zone, seconds optional.
private let wallClockStyle = Date.VerbatimFormatStyle(
  format:
    "\(year: .padded(4))-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits)",
  locale: Locale(identifier: "en_US_POSIX"), timeZone: .current,
  calendar: Calendar(identifier: .gregorian))
// The store keeps an expected date as the instant its wall-clock time names in this Mac's
// zone; formatting it back in that zone gives the string the web API serves.
func wallClock(_ date: Date) -> String { date.formatted(wallClockStyle) }

// RFC 9110 HTTP-date, as a Retry-After header may carry it.
func parseHTTPDate(_ value: String) -> Date? {
  let formatter = DateFormatter()
  formatter.locale = Locale(identifier: "en_US_POSIX")
  formatter.timeZone = TimeZone(identifier: "GMT")
  formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
  return formatter.date(from: value)
}
