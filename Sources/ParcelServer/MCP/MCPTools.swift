import Foundation
import MCP
import NIOHTTP1

private struct PageOutput<Item: Encodable>: Encodable {
  let items: [Item]
  let totalCount: Int
  let nextCursor: String?
  enum CodingKeys: String, CodingKey { case items, totalCount, nextCursor }
}
// A page of deliveries with the freshness of the copy they came from.
private struct DeliveryPageOutput: Encodable {
  let page: PageOutput<DeliveryRecord>
  let data: DeliveryData
  enum CodingKeys: String, CodingKey {
    case items, totalCount, nextCursor, source, updatedAt, stale
  }
  func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(page.items, forKey: .items)
    try c.encode(page.totalCount, forKey: .totalCount)
    try c.encodeIfPresent(page.nextCursor, forKey: .nextCursor)
    try c.encode(data.source, forKey: .source)
    try c.encodeIfPresent(data.updatedAt.map(timestamp), forKey: .updatedAt)
    try c.encode(data.stale, forKey: .stale)
  }
}
private struct DeliveryOutput: Encodable {
  let delivery: DeliveryRecord?
  enum CodingKeys: CodingKey { case delivery }
  func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(delivery, forKey: .delivery)
  }
}
private func describe(_ value: Value, _ text: String) -> Value {
  guard case .object(var object) = value else { return value }
  object["description"] = .string(text)
  return .object(object)
}
private func object(_ properties: [String: Value], required: [String] = []) -> Value {
  .object([
    "type": .string(JSONType.object.rawValue), "properties": .object(properties),
    "required": .array(required.map(Value.string)), "additionalProperties": false,
  ])
}
// An object schema whose property names are the coding keys of the type it describes,
// so the schema cannot name a field the encoder or decoder does not use.
private func schema<Key: CodingKey>(
  _: Key.Type, _ properties: KeyValuePairs<Key, Value>, required: [Key] = []
) -> Value {
  object(
    Dictionary(uniqueKeysWithValues: properties.map { ($0.key.stringValue, $0.value) }),
    required: required.map(\.stringValue))
}
// JSON Schema type names.
private enum JSONType: String { case object, array, string, integer, number, boolean, null }
// A value of one JSON type, with optional keywords such as minimum or default.
private func primitive(_ type: JSONType, _ keywords: [String: Value] = [:]) -> Value {
  .object(keywords.merging(["type": .string(type.rawValue)]) { _, type in type })
}
private func array(_ item: Value) -> Value {
  .object(["type": .string(JSONType.array.rawValue), "items": item])
}
private func enumeration(_ values: [String]) -> Value {
  primitive(.string, ["enum": .array(values.map(Value.string))])
}
private func nullable(_ value: Value) -> Value {
  .object(["anyOf": .array([value, primitive(.null)])])
}
private func toolsCatalog() -> [Tool] {
  let integer = primitive(.integer)
  let number = primitive(.number)
  let string = primitive(.string)
  let boolean = primitive(.boolean)
  let limit = describe(
    primitive(.integer, ["minimum": 1, "maximum": 100, "default": 50]),
    "Maximum items in the page, from 1 through 100; defaults to 50.")
  let cursor = describe(
    string, "nextCursor from the previous page; omit for the first page.")
  let statuses = enumeration(DeliveryStatus.allCases.map(\.rawValue))
  let sources = enumeration(DataSource.allCases.map(\.rawValue))

  let event = schema(
    EventRecord.CodingKeys.self,
    [
      .event: describe(string, FieldDocs.Event.event),
      .date: describe(string, FieldDocs.Event.date),
      .location: describe(string, FieldDocs.Event.location),
      .additional: describe(string, FieldDocs.Event.additional),
      .occurredAt: describe(string, FieldDocs.Event.occurredAt),
      .statusCode: describe(integer, FieldDocs.Event.statusCode),
      .latitude: describe(number, FieldDocs.Event.latitude),
      .longitude: describe(number, FieldDocs.Event.longitude),
      .postcode: describe(string, FieldDocs.Event.postcode),
    ], required: [.event, .date])
  let delivery = schema(
    DeliveryRecord.CodingKeys.self,
    [
      .id: describe(string, FieldDocs.Delivery.id),
      .description: describe(string, FieldDocs.Delivery.description),
      .trackingNumber: describe(string, FieldDocs.Delivery.trackingNumber),
      .carrierCode: describe(string, FieldDocs.Delivery.carrierCode),
      .carrierName: describe(string, FieldDocs.Delivery.carrierName),
      .status: describe(statuses, FieldDocs.Delivery.status),
      .statusCode: describe(integer, FieldDocs.Delivery.statusCode),
      .expectedDate: describe(string, FieldDocs.Delivery.expectedDate),
      .expectedDateEnd: describe(string, FieldDocs.Delivery.expectedDateEnd),
      .expectedAt: describe(string, FieldDocs.Delivery.expectedAt),
      .expectedEndAt: describe(string, FieldDocs.Delivery.expectedEndAt),
      .updatedAt: describe(string, FieldDocs.Delivery.updatedAt),
      .nextCarrierCode: describe(string, FieldDocs.Delivery.nextCarrierCode),
      .nextTrackingNumber: describe(string, FieldDocs.Delivery.nextTrackingNumber),
      .extraInformation: describe(string, FieldDocs.Delivery.extraInformation),
      .events: describe(array(event), FieldDocs.Delivery.events),
    ], required: [.id, .description, .trackingNumber, .carrierCode, .statusCode, .events])
  let carrier = schema(
    CarrierRecord.CodingKeys.self,
    [
      .code: describe(string, FieldDocs.Carrier.code),
      .name: describe(string, FieldDocs.Carrier.name),
    ], required: [.code, .name])
  let statusSummary = schema(
    StatusSummary.CodingKeys.self,
    [
      .status: describe(statuses, FieldDocs.Summary.status),
      .statusCode: describe(integer, FieldDocs.Summary.statusCode),
      .deliveries: describe(integer, FieldDocs.Summary.statusDeliveries),
    ], required: [.statusCode, .deliveries])

  let deliverySearch = schema(
    DeliverySearchArguments.CodingKeys.self,
    [
      .filter: describe(
        schema(
          DeliverySearchArguments.Filter.CodingKeys.self,
          [
            .query: describe(string, FieldDocs.DeliveryFilter.query),
            .statuses: describe(array(statuses), FieldDocs.DeliveryFilter.statuses),
            .carriers: describe(array(string), FieldDocs.DeliveryFilter.carriers),
            .active: describe(boolean, FieldDocs.DeliveryFilter.active),
            .expectedFrom: describe(string, FieldDocs.DeliveryFilter.expectedFrom),
            .expectedBefore: describe(string, FieldDocs.DeliveryFilter.expectedBefore),
          ]), "Criteria to match; they intersect."),
      .orderBy: schema(
        DeliverySearchArguments.Order.CodingKeys.self,
        [
          .field: describe(
            enumeration(DeliverySortField.allCases.map(\.rawValue)),
            FieldDocs.DeliveryOrder.field),
          .direction: describe(
            enumeration(SortDirection.allCases.map(\.rawValue)),
            FieldDocs.DeliveryOrder.direction),
        ], required: [.field]),
      .limit: limit, .cursor: cursor,
    ])
  // Reads may reach Parcel's servers: the carrier list always, deliveries when the local
  // store is not current.
  let readOnly = Tool.Annotations(
    readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: true)
  return [
    Tool(
      name: ToolName.deliveriesSearch.rawValue,
      description:
        "Read the deliveries Parcel lists, by expected date unless orderBy says otherwise. Use active true for deliveries still on their way. Filters intersect; empty arrays match nothing. Cursor is the next page offset; keep the criteria and limit unchanged across pages. source and stale say which of Parcel's copies answered and whether it is current.",
      inputSchema: deliverySearch, annotations: readOnly,
      outputSchema: schema(
        DeliveryPageOutput.CodingKeys.self,
        [
          .items: describe(array(delivery), FieldDocs.Page.deliveries),
          .totalCount: describe(integer, FieldDocs.Page.totalCount),
          .nextCursor: describe(string, "Cursor for the next page; omitted on the last page."),
          .source: describe(sources, FieldDocs.Freshness.source),
          .updatedAt: describe(string, FieldDocs.Freshness.updatedAt),
          .stale: describe(boolean, FieldDocs.Freshness.stale),
        ], required: [.items, .totalCount, .source, .stale])),
    Tool(
      name: ToolName.deliveriesGet.rawValue,
      description:
        "Read one delivery by its id, the carrier code and tracking number joined by a colon; returns null when absent.",
      inputSchema: schema(
        IDArguments.CodingKeys.self, [.id: describe(string, FieldDocs.Delivery.id)],
        required: [.id]),
      annotations: readOnly,
      outputSchema: schema(
        DeliveryOutput.CodingKeys.self,
        [.delivery: describe(nullable(delivery), "The delivery, or null when absent.")],
        required: [.delivery])),
    Tool(
      name: ToolName.deliveriesSummary.rawValue,
      description:
        "Count the deliveries Parcel lists by status, and say which copy answered and how current it is.",
      inputSchema: object([:]), annotations: readOnly,
      outputSchema: schema(
        DeliverySummary.CodingKeys.self,
        [
          .deliveries: describe(integer, FieldDocs.Summary.deliveries),
          .activeDeliveries: describe(integer, FieldDocs.Summary.activeDeliveries),
          .statuses: describe(array(statusSummary), FieldDocs.Summary.statuses),
          .source: describe(sources, FieldDocs.Freshness.source),
          .updatedAt: describe(string, FieldDocs.Freshness.updatedAt),
          .stale: describe(boolean, FieldDocs.Freshness.stale),
          .databaseModified: describe(string, FieldDocs.Freshness.databaseModified),
        ], required: [.deliveries, .activeDeliveries, .statuses, .source, .stale])),
    Tool(
      name: ToolName.carriersSearch.rawValue,
      description:
        "Search the carriers Parcel can track, by name, for the carrier code deliveries_add needs. Needs the web API configured.",
      inputSchema: schema(
        CarrierSearchArguments.CodingKeys.self,
        [
          .query: describe(string, "Case-insensitive text found in the name or code."),
          .limit: limit, .cursor: cursor,
        ]),
      annotations: readOnly,
      outputSchema: schema(
        PageOutput<CarrierRecord>.CodingKeys.self,
        [
          .items: describe(array(carrier), FieldDocs.Page.carriers),
          .totalCount: describe(integer, FieldDocs.Page.totalCount),
          .nextCursor: describe(string, "Cursor for the next page; omitted on the last page."),
        ], required: [.items, .totalCount])),
    Tool(
      name: ToolName.deliveriesAdd.rawValue,
      description:
        "Add a delivery to Parcel through its web API. Needs the web API configured. Parcel allows 20 adds a day, refused ones included, and the server never retries; check the carrier code with carriers_search first. The delivery appears in reads once Parcel has tracked it and synced it to this Mac.",
      inputSchema: schema(
        DeliveryInput.CodingKeys.self,
        [
          .trackingNumber: describe(string, FieldDocs.AddDelivery.trackingNumber),
          .carrierCode: describe(string, FieldDocs.AddDelivery.carrierCode),
          .description: describe(string, FieldDocs.AddDelivery.description),
          .language: describe(string, FieldDocs.AddDelivery.language),
          .sendPushConfirmation: describe(boolean, FieldDocs.AddDelivery.sendPushConfirmation),
          .postcode: describe(string, FieldDocs.AddDelivery.postcode),
          .email: describe(string, FieldDocs.AddDelivery.email),
        ], required: [.trackingNumber, .carrierCode, .description]),
      annotations: Tool.Annotations(
        readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: true),
      outputSchema: schema(
        AddDeliveryResult.CodingKeys.self,
        [
          .id: describe(string, FieldDocs.AddDelivery.id),
          .message: describe(string, FieldDocs.AddDelivery.message),
        ], required: [.id, .message])),
  ]
}
// MCP inputs omit optional values; an explicit null anywhere is invalid.
private func rejectNulls(_ value: Value) throws {
  switch value {
  case .null: throw ServerError.invalidArgument("Omit optional MCP inputs instead of sending null")
  case .object(let object): for value in object.values { try rejectNulls(value) }
  case .array(let array): for value in array { try rejectNulls(value) }
  default: break
  }
}
private func result<T: Encodable>(_ value: T) throws -> CallTool.Result {
  let bytes = try JSONEncoder().encode(value)
  return try .init(
    content: [.text(text: String(decoding: bytes, as: UTF8.self), annotations: nil, _meta: nil)],
    structuredContent: try JSONDecoder().decode(Value.self, from: bytes), isError: false)
}
// Tool names are the MCP contract; the catalog and dispatch both use these cases.
enum ToolName: String {
  case carriersSearch = "carriers_search"
  case deliveriesAdd = "deliveries_add"
  case deliveriesGet = "deliveries_get"
  case deliveriesSearch = "deliveries_search"
  case deliveriesSummary = "deliveries_summary"
}
private func callTool(_ tool: ToolName, _ params: CallTool.Parameters) async throws
  -> CallTool.Result
{
  let args = params.arguments ?? [:]
  try rejectNulls(.object(args))
  func arguments<T: Decodable>(_ type: T.Type) throws -> T { try decodeInput(type, from: args) }
  func noArguments() throws {
    guard args.isEmpty else { throw ServerError.invalidArgument("Unknown input field") }
  }
  // The page at the cursor offset; nextCursor is the following page's offset, and the
  // client keeps the criteria unchanged.
  func page<Item: Encodable>(
    _ items: [Item], limit: Int?, cursor: String?
  ) throws -> PageOutput<Item> {
    let limit = limit ?? 50
    guard (1...100).contains(limit) else {
      throw ServerError.invalidArgument("limit must be 1...100")
    }
    let offset =
      try cursor.map { token in
        guard let value = Int(token), value >= 0 else {
          throw ServerError.invalidArgument(
            "cursor must be a nextCursor string from the previous response. Omit cursor for the first page."
          )
        }
        return value
      } ?? 0
    let pageItems = Array(items.dropFirst(offset).prefix(limit))
    let end = offset + pageItems.count
    return PageOutput(
      items: pageItems, totalCount: items.count, nextCursor: end < items.count ? String(end) : nil)
  }
  switch tool {
  case .deliveriesSearch:
    let request = try arguments(DeliverySearchArguments.self)
    // Check paging before the read, so a bad limit or cursor does not cost one.
    _ = try page([Int](), limit: request.limit, cursor: request.cursor)
    let data = try await currentDeliveries()
    return try result(
      DeliveryPageOutput(
        page: page(request.search.deliveries(data), limit: request.limit, cursor: request.cursor),
        data: data))
  case .deliveriesGet:
    let id = try arguments(IDArguments.self).id
    return try result(DeliveryOutput(delivery: await currentDeliveries().delivery(id: id)))
  case .deliveriesSummary:
    try noArguments()
    return try result(DeliverySummary(await currentDeliveries()))
  case .carriersSearch:
    let request = try arguments(CarrierSearchArguments.self)
    _ = try page([Int](), limit: request.limit, cursor: request.cursor)
    return try result(
      page(
        searchCarriers(try await carrierList(), query: request.query), limit: request.limit,
        cursor: request.cursor))
  case .deliveriesAdd:
    let input = try arguments(DeliveryInput.self)
    try await webAPI.addDelivery(input)
    return try result(AddDeliveryResult(input))
  }
}
private let tools = toolsCatalog()
// A tool without readOnlyHint requires write access.
private let readOnlyTools = Set(tools.filter { $0.annotations.readOnlyHint == true }.map(\.name))

func mcpToolsJSON() throws -> String {
  let encoder = JSONEncoder()
  encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
  return String(decoding: try encoder.encode(ListTools.Result(tools: tools)), as: UTF8.self)
}

// Tool errors are JSON like successful results, with the code clients act on.
private struct ToolError: Encodable {
  struct Body: Encodable {
    let code: ErrorCode
    let message: String
  }
  let error: Body
}
private func errorText(_ error: Error) -> String {
  let server = error as? ServerError
  let payload = ToolError(
    error: .init(
      code: server?.code ?? .internalError, message: server?.message ?? String(describing: error)))
  // Sorted keys put code before message; JSONEncoder does not keep declaration order.
  let encoder = JSONEncoder()
  encoder.outputFormatting = .sortedKeys
  // A code and a message are plain strings, which always encode.
  return String(decoding: try! encoder.encode(payload), as: UTF8.self)
}

// The JSON-RPC method of a request body, for logging.
private func jsonRPCMethod(_ body: Data) -> String {
  switch try? JSONDecoder().decode(RPCEnvelope.self, from: body) {
  case .message(let method?, _): method
  case .batch: "batch"
  default: "unknown"
  }
}
// The JSON-RPC envelope fields the server logs; params and results stay undecoded.
private enum RPCEnvelope: Decodable {
  case message(method: String?, hasError: Bool)
  case batch
  enum CodingKeys: String, CodingKey { case method, error }
  init(from decoder: Decoder) throws {
    guard let c = try? decoder.container(keyedBy: CodingKeys.self) else {
      _ = try decoder.unkeyedContainer()
      self = .batch
      return
    }
    self = .message(
      method: try? c.decode(String.self, forKey: .method), hasError: c.contains(.error))
  }
}

// Records the tool outcome so the logger need not reparse large result bodies.
private final class ToolOutcome: @unchecked Sendable {
  var ran = false
  var failed = false
}
@Sendable func handleMCP(
  method: HTTPMethod, headers: [String: String], body: Data,
  access: Capabilities.Access
) async throws -> ServiceResponse {
  let outcome = ToolOutcome()
  // Each HTTP request has isolated SDK protocol state, permitting independent clients.
  // The HTTP listener enforces Origin policy for all endpoints.
  let transport = StatelessHTTPServerTransport(
    validationPipeline: StandardValidationPipeline(validators: [
      AcceptHeaderValidator(mode: .jsonOnly),
      ContentTypeValidator(),
      ProtocolVersionValidator(),
    ]))
  let server = Server(
    name: "parcel-server", version: "0.1.0",
    capabilities: .init(tools: .init(listChanged: false)))
  await server.withMethodHandler(ListTools.self) { params in
    guard params.cursor == nil else { throw MCPError.invalidParams("Tool catalog has no cursor") }
    outcome.ran = true
    return .init(tools: tools)
  }
  await server.withMethodHandler(CallTool.self) { params in
    guard let tool = ToolName(rawValue: params.name) else {
      throw MCPError.invalidParams("Unknown tool")
    }
    outcome.ran = true
    guard access == .write || (access == .read && readOnlyTools.contains(params.name)) else {
      outcome.failed = true
      return .init(
        content: [
          .text(text: "Forbidden: MCP write access required", annotations: nil, _meta: nil)
        ], isError: true)
    }
    do { return try await callTool(tool, params) } catch {
      outcome.failed = true
      return .init(
        content: [.text(text: errorText(error), annotations: nil, _meta: nil)], isError: true)
    }
  }
  do { try await server.start(transport: transport) } catch {
    await server.stop()
    throw error
  }
  let response = await transport.handleRequest(
    .init(method: method.rawValue, headers: headers, body: body, path: Route.mcp.rawValue))
  await server.stop()
  let responseBody = response.bodyData ?? Data()
  var failure: Failure? = outcome.failed ? .mcpTool : nil
  // Protocol replies (no tool or catalog handler ran) report errors in the JSON-RPC body.
  if !outcome.ran,
    case .message(_, hasError: true)? = try? JSONDecoder().decode(
      RPCEnvelope.self, from: responseBody)
  {
    failure = .mcpProtocol
  }
  var headers = HTTPHeaders(response.headers.map { ($0.key, $0.value) })
  if !headers.contains(name: "Content-Type") {
    headers.add(name: "Content-Type", value: "application/json")
  }
  return ServiceResponse(
    status: .init(statusCode: response.statusCode), headers: headers, body: responseBody,
    failure: failure,
    logMetadata: method == .POST ? ["rpc": jsonRPCMethod(body)] : [:])
}
