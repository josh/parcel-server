import Foundation

// One filter for GraphQL and MCP searches.
enum SortDirection: String, CaseIterable, Decodable, Sendable {
  case ascending = "ASC"
  case descending = "DESC"
}
// What deliveries sort by.
enum DeliverySortField: String, CaseIterable, Decodable, Sendable {
  case expectedDate = "EXPECTED_DATE"
  case updatedAt = "UPDATED_AT"
  case description = "DESCRIPTION"
}

struct Search: Sendable {
  var direction = SortDirection.ascending
  var order: DeliverySortField?
  var query: String?
  var statuses: [DeliveryStatus]?
  var carriers: [String]?
  var active: Bool?
  // Calendar days, YYYY-MM-DD, compared with the expected date's wall-clock day.
  var expectedFrom, expectedBefore: String?

  // Matching deliveries, by expected date unless ordered otherwise, as Parcel lists them.
  func deliveries(_ data: DeliveryData) throws -> [DeliveryRecord] {
    let text = query?.lowercased()
    let carriers = carriers.map { Set($0.map { $0.lowercased() }) }
    for day in [expectedFrom, expectedBefore].compactMap({ $0 }) { try validateDay(day) }
    if let from = expectedFrom, let before = expectedBefore, from >= before {
      throw ServerError.invalidArgument("expectedFrom must precede expectedBefore")
    }
    let matching = data.deliveries.filter { delivery in
      let day = delivery.expectedDate.map { String($0.prefix(10)) }
      return (statuses == nil || delivery.status.map(statuses!.contains) == true)
        && (carriers == nil || carriers!.contains(delivery.carrierCode.lowercased()))
        && (active == nil || active == delivery.active)
        && (expectedFrom == nil || day.map { $0 >= expectedFrom! } == true)
        && (expectedBefore == nil || day.map { $0 < expectedBefore! } == true)
        && (text == nil || text!.isEmpty || delivery.description.lowercased().contains(text!)
          || delivery.trackingNumber.lowercased().contains(text!)
          || delivery.carrierCode.lowercased().contains(text!)
          || (delivery.carrierName ?? "").lowercased().contains(text!))
    }
    let descending = direction == .descending
    // Absent values sort last in either direction.
    func compare<T: Comparable>(_ a: T?, _ b: T?) -> Bool? {
      if a == b { return nil }
      guard let a else { return false }
      guard let b else { return true }
      return descending ? a > b : a < b
    }
    return matching.sorted { a, b in
      let result: Bool?
      switch order ?? .expectedDate {
      case .expectedDate: result = compare(a.expectedDate, b.expectedDate)
      case .updatedAt: result = compare(a.updatedAt, b.updatedAt)
      case .description: result = compare(a.description.lowercased(), b.description.lowercased())
      }
      // Ties fall back to description, then identifier, so pages are stable.
      let (aKey, bKey) = (a.description.lowercased(), b.description.lowercased())
      return result ?? (aKey == bKey ? a.id < b.id : aKey < bKey)
    }
  }
}

// Carriers whose name or code contains the query, by name.
func searchCarriers(_ carriers: [CarrierRecord], query: String?) -> [CarrierRecord] {
  guard let text = query?.lowercased(), !text.isEmpty else { return carriers }
  return carriers.filter {
    $0.name.lowercased().contains(text) || $0.code.lowercased().contains(text)
  }
}
