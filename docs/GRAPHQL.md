# GraphQL

`POST /graphql`. The [schema](parcel.graphql) documents types, fields, inputs, and
validation. Queries and one mutation, `addDelivery`; no subscriptions.

```sh
curl --unix-socket /path/to/server.sock http://localhost/graphql \
  -H 'Content-Type: application/json' \
  --data '{"query":"{ deliveries(filter: {active: true}) { totalCount source stale items { id description status expectedDate events { event date location } } } }"}'
```

The endpoint follows [GraphQL over HTTP](https://http-spec.graphql.org/September2026/).
Responses use `application/graphql-response+json` when Accept allows it or is absent,
else `application/json` on 2xx; Accept without either returns 406.

Null `variables`/`operationName` mean absent. Request errors carry no `data`: a body
that is not JSON or a document that does not parse returns 400; a malformed envelope,
failed validation, an ambiguous operation, or variables that do not coerce return 422.
A mutation over a read-only grant returns 403. Other methods return 405 with
`Allow: POST`. Execution errors use HTTP 200 with `data` and `errors`; clients must
inspect the body, and `errors[].extensions.code` carries the
[error code](SERVER.md#errors).

## Reads

Within a request the deliveries are read once, so every field and alias sees the
same copy. That copy is Parcel's local store when it is current, else Parcel's web
API; `source`, `updatedAt`, and `stale` on `deliveries` and `summary` say which and
how current. See [Web API](WEBAPI.md) for the rules.

`deliveries` filters and sorts before pagination. `limit` is 1–100 (default 50),
`offset` is nonnegative, and an offset beyond the end returns an empty page with
the full matching count. Pages across requests have no shared snapshot. Filter
criteria intersect; an empty list matches nothing. `active` is every status but
`COMPLETED`. `expectedFrom` (inclusive) and `expectedBefore` (exclusive) are
`YYYY-MM-DD` days compared with the day of `expectedDate`; a delivery without one
matches no bound.

Deliveries sort by expected date, as Parcel lists them. Missing values sort last
in either direction, and ties use the description, then the id.

`delivery` takes an `id`: the carrier code and tracking number joined by a colon,
such as `ups:1Z999AA10123456784`. It is the only identity Parcel's two copies
share.

## Deliveries

`status` is Parcel's `statusCode` 0–8 as `COMPLETED`, `FROZEN`, `IN_TRANSIT`,
`AWAITING_PICKUP`, `OUT_FOR_DELIVERY`, `NOT_FOUND`, `FAILED_ATTEMPT`,
`EXCEPTION`, `INFO_RECEIVED`; it is null for a code the server does not know, and
`statusCode` is always the raw value.

Dates keep Parcel's own forms. `expectedDate` and an event's `date` are wall-clock
strings without a zone, as the carrier gave them; event dates seen so far are local
to where the event happened. Instants are `DateTime` fields: `expectedAt` from the web API when the carrier gave
a zone, and `updatedAt` and an event's `occurredAt` from the local store.

Some fields come from one copy only and are null from the other:

| Local store only                                                      | Web API only       |
| --------------------------------------------------------------------- | ------------------ |
| `updatedAt`, `nextCarrierCode`, `nextTrackingNumber`                  | `extraInformation` |
| Event `occurredAt`, `statusCode`, `latitude`, `longitude`, `postcode` | `expectedAt`       |

`carrierName` comes from Parcel's published carrier list, which needs the web API
configured. Events are newest first.

## Carriers

`carriers` searches Parcel's published carrier list, by name, for the code
`addDelivery` needs. It needs the web API configured; the list is fetched once a
day.

## Adding a delivery

```graphql
mutation {
  addDelivery(
    input: {
      trackingNumber: "1Z999AA10123456784"
      carrierCode: "ups"
      description: "New headphones"
    }
  ) {
    id
    message
  }
}
```

`addDelivery` needs the web API configured and a write grant. The carrier code
must be on Parcel's list, and inputs are checked before any request, because
Parcel counts refused adds against its limit of 20 a day. Nothing is retried. Parcel
answers only whether it accepted the delivery: it appears in reads once Parcel has
tracked it and synced it to this Mac. Parcel offers no way to edit or delete a
delivery through the API; do that in the app.
