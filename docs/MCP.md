# MCP

`POST /mcp` accepts one JSON-RPC 2.0 message using protocol `2025-11-25`.
Supports `initialize`, `ping`, `tools/list`, `tools/call`, and accepted notifications
(HTTP 202). GET returns 405. Stateless: no session header, SSE stream, server
requests, or resumability.

Send `Content-Type: application/json`, `Accept: application/json, text/event-stream`,
and, after initialization, `MCP-Protocol-Version: 2025-11-25`.

```sh
curl --unix-socket /path/to/server.sock http://localhost/mcp \
  -H 'Content-Type: application/json' -H 'Accept: application/json, text/event-stream' \
  --data '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"example","version":"1"}}}'
```

`tools/list` returns current descriptions and input/output schemas; the
[catalog](mcp-tools.json) is an export. Read tools carry `readOnlyHint: true`, so
an `r` grant is enough for them; `deliveries_add` needs `rw`. Every tool carries
`openWorldHint: true`: reads may reach Parcel's web API.

## Tools

| Tool                 | Returns                                                                         |
| -------------------- | ------------------------------------------------------------------------------- |
| `deliveries_search`  | A page of deliveries matching a filter, by expected date unless ordered.        |
| `deliveries_get`     | One delivery by `id`, or null.                                                  |
| `deliveries_summary` | Counts by status, which copy answered, and how current it is.                   |
| `carriers_search`    | A page of carriers Parcel can track, by name. Needs the web API configured.     |
| `deliveries_add`     | Adds a delivery through Parcel's web API; returns its id and what happens next. |

Deliveries carry the same fields as the GraphQL `Delivery` type, with the same
[forms and sources](GRAPHQL.md#deliveries). `deliveries_search` and
`deliveries_summary` include `source`, `updatedAt`, and `stale`; see
[Web API](WEBAPI.md). Use `active: true` for deliveries still on their way.

`deliveries_add` follows the [rules of addDelivery](GRAPHQL.md#adding-a-delivery):
20 a day, refused ones included, checked first and never retried. Look the carrier
code up with `carriers_search` before adding.

## Inputs and results

Reject unknown argument fields and explicit null anywhere in tool arguments,
including nested values; omit optional inputs instead. Pagination cursors are
decimal offsets, not snapshots: keep filters, ordering, and limit unchanged, and
expect concurrent changes to affect later pages.

Optional values are omitted when absent. A missing item is null in `*_get`
results.

Successful calls return `structuredContent` and matching JSON text. Tool failures
set `isError: true` and omit `structuredContent`. Application errors return JSON
text shaped as `{"error":{"code":"...","message":"..."}}`; permission denials
return plain text. See [error codes](SERVER.md#errors).
Unknown tools and protocol/dispatch failures use JSON-RPC errors instead of tool
results. A successful HTTP response alone does not establish tool success.
