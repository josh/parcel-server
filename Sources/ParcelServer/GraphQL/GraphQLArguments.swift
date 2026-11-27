import Foundation

// Typed collection arguments. GraphQL has already checked their types and filled
// defaults; decoding gives resolvers named fields instead of map lookups.

struct GraphQLDeliverySearch: Decodable {
  let filter: Filter?
  let orderBy: Order?
  let limit, offset: Int

  struct Filter: Decodable, Sendable {
    let query: String?
    let statuses: [DeliveryStatus]?
    let carriers: [String]?
    let active: Bool?
    let expectedFrom, expectedBefore: String?
  }
  struct Order: Decodable, Sendable {
    let field: DeliverySortField
    let direction: SortDirection?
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

struct GraphQLCarrierSearch: Decodable {
  let query: String?
  let limit, offset: Int
}

struct GraphQLIDArguments: Decodable {
  let id: String
}

struct GraphQLAddDeliveryArguments: Decodable {
  let input: DeliveryInput
}
