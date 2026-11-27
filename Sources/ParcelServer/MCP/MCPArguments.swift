import Foundation

// Typed tool arguments. Each rejects keys its tool does not declare. MCP rejects
// explicit nulls before decoding, so optional fields are plain optionals.

struct IDArguments: Decodable {
  let id: String
  enum CodingKeys: String, CodingKey, CaseIterable { case id }
  init(from decoder: Decoder) throws {
    id = try decoder.inputContainer(keyedBy: CodingKeys.self).decode(String.self, forKey: .id)
    guard !id.isEmpty else { throw ServerError.invalidArgument("id required") }
  }
}

struct DeliverySearchArguments: Decodable {
  let filter: Filter?
  let orderBy: Order?
  let limit: Int?
  let cursor: String?

  struct Filter: Decodable {
    let query: String?
    let statuses: [DeliveryStatus]?
    let carriers: [String]?
    let active: Bool?
    let expectedFrom, expectedBefore: String?
    enum CodingKeys: String, CodingKey, CaseIterable {
      case query, statuses, carriers, active, expectedFrom, expectedBefore
    }
    init(from decoder: Decoder) throws {
      let c = try decoder.inputContainer(keyedBy: CodingKeys.self)
      query = try c.decodeIfPresent(String.self, forKey: .query)
      statuses = try c.decodeIfPresent([DeliveryStatus].self, forKey: .statuses)
      carriers = try c.decodeIfPresent([String].self, forKey: .carriers)
      active = try c.decodeIfPresent(Bool.self, forKey: .active)
      expectedFrom = try c.decodeIfPresent(String.self, forKey: .expectedFrom)
      expectedBefore = try c.decodeIfPresent(String.self, forKey: .expectedBefore)
    }
  }
  struct Order: Decodable {
    let field: DeliverySortField
    let direction: SortDirection?
    enum CodingKeys: String, CodingKey, CaseIterable { case field, direction }
    init(from decoder: Decoder) throws {
      let c = try decoder.inputContainer(keyedBy: CodingKeys.self)
      field = try c.decode(DeliverySortField.self, forKey: .field)
      direction = try c.decodeIfPresent(SortDirection.self, forKey: .direction)
    }
  }
  enum CodingKeys: String, CodingKey, CaseIterable { case filter, orderBy, limit, cursor }
  init(from decoder: Decoder) throws {
    let c = try decoder.inputContainer(keyedBy: CodingKeys.self)
    filter = try c.decodeIfPresent(Filter.self, forKey: .filter)
    orderBy = try c.decodeIfPresent(Order.self, forKey: .orderBy)
    limit = try c.decodeIfPresent(Int.self, forKey: .limit)
    cursor = try c.decodeIfPresent(String.self, forKey: .cursor)
  }

  var search: Search {
    var search = Search()
    if let filter {
      search.query = filter.query
      search.statuses = filter.statuses
      search.carriers = filter.carriers
      search.active = filter.active
      search.expectedFrom = filter.expectedFrom
      search.expectedBefore = filter.expectedBefore
    }
    if let orderBy {
      search.order = orderBy.field
      search.direction = orderBy.direction ?? .ascending
    }
    return search
  }
}

struct CarrierSearchArguments: Decodable {
  let query: String?
  let limit: Int?
  let cursor: String?
  enum CodingKeys: String, CodingKey, CaseIterable { case query, limit, cursor }
  init(from decoder: Decoder) throws {
    let c = try decoder.inputContainer(keyedBy: CodingKeys.self)
    query = try c.decodeIfPresent(String.self, forKey: .query)
    limit = try c.decodeIfPresent(Int.self, forKey: .limit)
    cursor = try c.decodeIfPresent(String.self, forKey: .cursor)
  }
}
