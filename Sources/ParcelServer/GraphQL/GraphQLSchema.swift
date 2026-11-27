import Foundation
import GraphQL

// Resolvers receive the Swift record their parent field returned.
func record<Source>(_ source: any Sendable, as _: Source.Type) throws -> Source {
  guard let value = source as? Source else {
    throw ServerError.internalError("Unexpected GraphQL source; expected \(Source.self)")
  }
  return value
}
func field<Source, Value: Sendable>(
  _ type: GraphQLOutputType, _ value: @escaping @Sendable (Source) throws -> Value,
  description: String? = nil
) -> GraphQLField {
  GraphQLField(
    type: type, description: description,
    resolve: { source, _, _, _ in try value(record(source, as: Source.self)) })
}
func requestContext(_ context: (any Sendable)?) throws -> GraphQLContext {
  guard let context = context as? GraphQLContext else {
    throw ServerError.internalError("Missing GraphQL request context")
  }
  return context
}
private func deliveries(_ context: (any Sendable)?) async throws -> DeliveryData {
  try await requestContext(context).deliveries()
}
struct PageInfo: Sendable {
  let offset, limit: Int
  let hasNextPage, hasPreviousPage: Bool
}
struct GraphQLPage<Item: Sendable>: Sendable {
  let items: [Item]
  let totalCount: Int
  let pageInfo: PageInfo
}
func page<Item: Sendable>(_ values: [Item], limit: Int, offset: Int) throws -> GraphQLPage<Item> {
  guard (1...100).contains(limit), offset >= 0 else {
    throw ServerError.invalidArgument("limit must be 1...100 and offset must be nonnegative")
  }
  let start = min(offset, values.count)
  let end = min(start + limit, values.count)
  return GraphQLPage(
    items: Array(values[start..<end]), totalCount: values.count,
    pageInfo: PageInfo(
      offset: offset, limit: limit, hasNextPage: end < values.count,
      hasPreviousPage: offset > 0 && !values.isEmpty))
}
// A page of deliveries with the freshness of the copy they came from.
struct DeliveryPage: Sendable {
  let page: GraphQLPage<DeliveryRecord>
  let data: DeliveryData
}

// One read per HTTP execution, shared by every field and root alias, so a query sees one
// copy even if Parcel writes while it runs. A Task caches failures as well as successes and
// coalesces concurrent resolver calls.
actor GraphQLContext {
  private var data: Task<DeliveryData, Error>?
  func deliveries() async throws -> DeliveryData {
    if data == nil { data = Task { try await currentDeliveries() } }
    return try await data!.value
  }
}

func makeSchema() throws -> GraphQLSchema {
  func enumeration(_ name: String, _ values: [String], descriptions: [String: String] = [:])
    throws -> GraphQLEnumType
  {
    try GraphQLEnumType(
      name: name,
      values: GraphQLEnumValueMap(
        uniqueKeysWithValues: values.map {
          ($0, GraphQLEnumValue(value: .string($0), description: descriptions[$0]))
        }))
  }
  let dateTime = try GraphQLScalarType(
    name: "DateTime", description: "RFC 3339 timestamp with an explicit offset, serialized in UTC.",
    // Every output date comes from timestamp() and is already canonical UTC.
    serialize: { value in
      guard let text = value as? String else {
        throw ServerError.internalError("DateTime output is not a string")
      }
      return .string(text)
    },
    parseValue: { value in
      _ = try parseTimestamp(value.stringValue())
      return value
    },
    parseLiteral: { node in
      let value = try valueFromASTUntyped(valueAST: node)
      _ = try parseTimestamp(value.stringValue())
      return value
    })
  let status = try enumeration(
    "DeliveryStatus", DeliveryStatus.allCases.map(\.rawValue),
    descriptions: [
      "COMPLETED": "Delivered (code 0).",
      "FROZEN": "No updates for a long time, or Parcel expects none (code 1).",
      "IN_TRANSIT": "On its way (code 2).", "AWAITING_PICKUP": "Waiting for collection (code 3).",
      "OUT_FOR_DELIVERY": "Out for delivery (code 4).",
      "NOT_FOUND": "The carrier does not know the tracking number (code 5).",
      "FAILED_ATTEMPT": "A delivery attempt failed (code 6).",
      "EXCEPTION": "Something needs the user's attention (code 7).",
      "INFO_RECEIVED":
        "The carrier has the shipment's details but not yet the package (code 8).",
    ])
  let source = try enumeration(
    "DataSource", DataSource.allCases.map(\.rawValue),
    descriptions: [
      "LOCAL": "Parcel's store on this Mac.", "WEB": "Parcel's web API.",
    ])
  let direction = try enumeration(
    "SortDirection", SortDirection.allCases.map(\.rawValue),
    descriptions: ["ASC": "Smallest or earliest first.", "DESC": "Largest or latest first."])
  let sortField = try enumeration(
    "DeliverySortField", DeliverySortField.allCases.map(\.rawValue),
    descriptions: [
      "EXPECTED_DATE": "When the carrier expects to deliver, as Parcel sorts.",
      "UPDATED_AT": "When the tracking last changed; known only from the local store.",
      "DESCRIPTION": "The description, ignoring case.",
    ])
  let nonNullInt = GraphQLNonNull(GraphQLInt)
  let nonNullString = GraphQLNonNull(GraphQLString)
  let nonNullBoolean = GraphQLNonNull(GraphQLBoolean)
  func date<Source>(_ value: KeyPath<Source, Date?> & Sendable, _ description: String)
    -> GraphQLField
  {
    field(
      dateTime, { (item: Source) in item[keyPath: value].map(timestamp) },
      description: description)
  }

  let event = try GraphQLObjectType(
    name: "Event", description: "One tracking event.",
    fields: [
      "event": field(nonNullString, \EventRecord.event, description: FieldDocs.Event.event),
      "date": field(nonNullString, \EventRecord.date, description: FieldDocs.Event.date),
      "location": field(
        GraphQLString, \EventRecord.location, description: FieldDocs.Event.location),
      "additional": field(
        GraphQLString, \EventRecord.additional, description: FieldDocs.Event.additional),
      "occurredAt": date(\EventRecord.occurredAt, FieldDocs.Event.occurredAt),
      "statusCode": field(
        GraphQLInt, \EventRecord.statusCode, description: FieldDocs.Event.statusCode),
      "latitude": field(
        GraphQLFloat, \EventRecord.latitude, description: FieldDocs.Event.latitude),
      "longitude": field(
        GraphQLFloat, \EventRecord.longitude, description: FieldDocs.Event.longitude),
      "postcode": field(
        GraphQLString, \EventRecord.postcode, description: FieldDocs.Event.postcode),
    ])
  func string(_ value: KeyPath<DeliveryRecord, String?> & Sendable, _ description: String)
    -> GraphQLField
  {
    field(
      GraphQLString, { (delivery: DeliveryRecord) in delivery[keyPath: value] },
      description: description)
  }
  let delivery = try GraphQLObjectType(
    name: "Delivery", description: "A delivery Parcel is tracking.",
    fields: [
      "id": field(
        GraphQLNonNull(GraphQLID), \DeliveryRecord.id, description: FieldDocs.Delivery.id),
      "description": field(
        nonNullString, \DeliveryRecord.description, description: FieldDocs.Delivery.description),
      "trackingNumber": field(
        nonNullString, \DeliveryRecord.trackingNumber,
        description: FieldDocs.Delivery.trackingNumber),
      "carrierCode": field(
        nonNullString, \DeliveryRecord.carrierCode, description: FieldDocs.Delivery.carrierCode),
      "carrierName": string(\.carrierName, FieldDocs.Delivery.carrierName),
      "status": field(
        status, { (delivery: DeliveryRecord) in delivery.status?.rawValue },
        description: FieldDocs.Delivery.status),
      "statusCode": field(
        nonNullInt, \DeliveryRecord.statusCode, description: FieldDocs.Delivery.statusCode),
      "expectedDate": string(\.expectedDate, FieldDocs.Delivery.expectedDate),
      "expectedDateEnd": string(\.expectedDateEnd, FieldDocs.Delivery.expectedDateEnd),
      "expectedAt": date(\DeliveryRecord.expectedAt, FieldDocs.Delivery.expectedAt),
      "expectedEndAt": date(\DeliveryRecord.expectedEndAt, FieldDocs.Delivery.expectedEndAt),
      "updatedAt": date(\DeliveryRecord.updatedAt, FieldDocs.Delivery.updatedAt),
      "nextCarrierCode": string(\.nextCarrierCode, FieldDocs.Delivery.nextCarrierCode),
      "nextTrackingNumber": string(\.nextTrackingNumber, FieldDocs.Delivery.nextTrackingNumber),
      "extraInformation": string(\.extraInformation, FieldDocs.Delivery.extraInformation),
      "events": field(
        GraphQLNonNull(GraphQLList(GraphQLNonNull(event))), \DeliveryRecord.events,
        description: FieldDocs.Delivery.events),
    ])
  let carrier = try GraphQLObjectType(
    name: "Carrier", description: "A carrier Parcel can track.",
    fields: [
      "code": field(nonNullString, \CarrierRecord.code, description: FieldDocs.Carrier.code),
      "name": field(nonNullString, \CarrierRecord.name, description: FieldDocs.Carrier.name),
    ])

  let pageInfo = try GraphQLObjectType(
    name: "PageInfo",
    fields: [
      "offset": field(nonNullInt, \PageInfo.offset, description: "Requested zero-based offset."),
      "limit": field(nonNullInt, \PageInfo.limit, description: "Requested maximum page size."),
      "hasNextPage": field(
        nonNullBoolean, \PageInfo.hasNextPage,
        description: "Whether results exist after this page."),
      "hasPreviousPage": field(
        nonNullBoolean, \PageInfo.hasPreviousPage,
        description: "Whether matching results exist before the requested offset."),
    ])
  let pageInfoDescription = "Position and availability of neighboring pages."
  let deliveryPage = try GraphQLObjectType(
    name: "DeliveryPage",
    fields: [
      "items": field(
        GraphQLNonNull(GraphQLList(GraphQLNonNull(delivery))), \DeliveryPage.page.items,
        description: FieldDocs.Page.deliveries),
      "totalCount": field(
        nonNullInt, \DeliveryPage.page.totalCount, description: FieldDocs.Page.totalCount),
      "pageInfo": field(
        GraphQLNonNull(pageInfo), \DeliveryPage.page.pageInfo, description: pageInfoDescription),
      "source": field(
        GraphQLNonNull(source), { (page: DeliveryPage) in page.data.source.rawValue },
        description: FieldDocs.Freshness.source),
      "updatedAt": date(\DeliveryPage.data.updatedAt, FieldDocs.Freshness.updatedAt),
      "stale": field(
        nonNullBoolean, \DeliveryPage.data.stale, description: FieldDocs.Freshness.stale),
    ])
  let carrierPage = try GraphQLObjectType(
    name: "CarrierPage",
    fields: [
      "items": field(
        GraphQLNonNull(GraphQLList(GraphQLNonNull(carrier))), \GraphQLPage<CarrierRecord>.items,
        description: FieldDocs.Page.carriers),
      "totalCount": field(
        nonNullInt, \GraphQLPage<CarrierRecord>.totalCount,
        description: FieldDocs.Page.totalCount),
      "pageInfo": field(
        GraphQLNonNull(pageInfo), \GraphQLPage<CarrierRecord>.pageInfo,
        description: pageInfoDescription),
    ])

  let statusSummary = try GraphQLObjectType(
    name: "StatusSummary", description: "Counts for one status.",
    fields: [
      "status": field(
        status, { (summary: StatusSummary) in summary.status?.rawValue },
        description: FieldDocs.Summary.status),
      "statusCode": field(
        nonNullInt, \StatusSummary.statusCode, description: FieldDocs.Summary.statusCode),
      "deliveries": field(
        nonNullInt, \StatusSummary.deliveries, description: FieldDocs.Summary.statusDeliveries),
    ])
  let summary = try GraphQLObjectType(
    name: "Summary", description: "Counts across every delivery, and how current they are.",
    fields: [
      "deliveries": field(
        nonNullInt, \DeliverySummary.deliveries, description: FieldDocs.Summary.deliveries),
      "activeDeliveries": field(
        nonNullInt, \DeliverySummary.activeDeliveries,
        description: FieldDocs.Summary.activeDeliveries),
      "statuses": field(
        GraphQLNonNull(GraphQLList(GraphQLNonNull(statusSummary))), \DeliverySummary.statuses,
        description: FieldDocs.Summary.statuses),
      "source": field(
        GraphQLNonNull(source), { (summary: DeliverySummary) in summary.source.rawValue },
        description: FieldDocs.Freshness.source),
      "updatedAt": date(\DeliverySummary.updatedAt, FieldDocs.Freshness.updatedAt),
      "stale": field(
        nonNullBoolean, \DeliverySummary.stale, description: FieldDocs.Freshness.stale),
      "databaseModified": date(
        \DeliverySummary.databaseModified, FieldDocs.Freshness.databaseModified),
    ])

  let listOfStrings = GraphQLList(GraphQLNonNull(GraphQLString))
  let filter = try GraphQLInputObjectType(
    name: "DeliveryFilter",
    fields: [
      "query": InputObjectField(type: GraphQLString, description: FieldDocs.DeliveryFilter.query),
      "statuses": InputObjectField(
        type: GraphQLList(GraphQLNonNull(status)), description: FieldDocs.DeliveryFilter.statuses),
      "carriers": InputObjectField(
        type: listOfStrings, description: FieldDocs.DeliveryFilter.carriers),
      "active": InputObjectField(
        type: GraphQLBoolean, description: FieldDocs.DeliveryFilter.active),
      "expectedFrom": InputObjectField(
        type: GraphQLString, description: FieldDocs.DeliveryFilter.expectedFrom),
      "expectedBefore": InputObjectField(
        type: GraphQLString, description: FieldDocs.DeliveryFilter.expectedBefore),
    ])
  let order = try GraphQLInputObjectType(
    name: "DeliveryOrder",
    fields: [
      "field": InputObjectField(
        type: GraphQLNonNull(sortField), description: FieldDocs.DeliveryOrder.field),
      "direction": InputObjectField(
        type: direction, defaultValue: "ASC", description: FieldDocs.DeliveryOrder.direction),
    ])

  return try GraphQLSchema(
    query: GraphQLObjectType(
      name: "Query",
      fields: [
        "deliveries": GraphQLField(
          type: GraphQLNonNull(deliveryPage),
          description:
            "Deliveries Parcel lists, by expected date unless ordered otherwise, with which copy answered.",
          args: [
            "filter": GraphQLArgument(type: filter),
            "orderBy": GraphQLArgument(type: order),
            "limit": GraphQLArgument(type: nonNullInt, defaultValue: 50),
            "offset": GraphQLArgument(type: nonNullInt, defaultValue: 0),
          ],
          resolve: { _, args, context, _ in
            let arguments = try decodeInput(GraphQLDeliverySearch.self, from: args)
            let data = try await deliveries(context)
            return DeliveryPage(
              page: try page(
                arguments.search.deliveries(data), limit: arguments.limit,
                offset: arguments.offset),
              data: data)
          }),
        "delivery": GraphQLField(
          type: delivery, description: "Find a delivery by its id; null when missing.",
          args: ["id": GraphQLArgument(type: GraphQLNonNull(GraphQLID))],
          resolve: { _, args, context, _ in
            let id = try decodeInput(GraphQLIDArguments.self, from: args).id
            return try await deliveries(context).delivery(id: id)
          }),
        "carriers": GraphQLField(
          type: GraphQLNonNull(carrierPage),
          description:
            "Carriers Parcel can track, by name, from its published list. Needs the web API configured.",
          args: [
            "query": GraphQLArgument(
              type: GraphQLString,
              description: "Case-insensitive text found in the name or code."),
            "limit": GraphQLArgument(type: nonNullInt, defaultValue: 50),
            "offset": GraphQLArgument(type: nonNullInt, defaultValue: 0),
          ],
          resolve: { _, args, _, _ in
            let arguments = try decodeInput(GraphQLCarrierSearch.self, from: args)
            return try page(
              searchCarriers(try await carrierList(), query: arguments.query),
              limit: arguments.limit, offset: arguments.offset)
          }),
        "summary": GraphQLField(
          type: GraphQLNonNull(summary),
          description: "Counts across every delivery, and how current they are.",
          resolve: { _, _, context, _ in DeliverySummary(try await deliveries(context)) }),
      ]),
    mutation: makeMutationType())
}

// Parcel's carrier list, or why the server has none.
func carrierList() async throws -> [CarrierRecord] {
  guard await webAPI.configured else {
    throw ServerError.unsupportedOperation(
      "The carrier list comes from Parcel's web API; set \(ConfigVariable.apiKeyFile.rawValue)")
  }
  guard let carriers = await webAPI.carriers() else {
    throw ServerError.upstreamFailed("Parcel's carrier list could not be fetched; try again later")
  }
  return carriers
}
