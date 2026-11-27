# Web API

Parcel's public API at `https://api.parcel.app/external`, documented at
[parcel.app/help/api.html](https://parcel.app/help/api.html), needs a key from
[web.parcelapp.net](https://web.parcelapp.net), a premium feature. The server uses
it only when `PARCEL_API_KEY_FILE` is set, and then for three things:

| Endpoint                              | Use                                                          | Limit       |
| ------------------------------------- | ------------------------------------------------------------ | ----------- |
| `GET /deliveries/?filter_mode=recent` | Deliveries, when the local store is not current              | 20 an hour  |
| `POST /add-delivery/`                 | `addDelivery` and `deliveries_add`                           | 20 a day    |
| `GET /supported_carriers.json`        | Carrier names and the codes adds are checked against; no key | None stated |

Limits are per key and shared with anything else using it. Refused requests count.

## Which copy a read serves

1. The local store, when it was refreshed within `PARCEL_STALE_AFTER_SECONDS`
   (default an hour). A healthy store means no web reads at all. With
   `PARCEL_REFRESH_AFTER_SECONDS` set, the server first makes Parcel refresh a
   stale store; see [Server](SERVER.md#keeping-parcel-current-on-a-mac-nobody-uses).
2. Otherwise the web API, from its cache when that is under five minutes old, else
   with one request.
3. When the web API cannot answer either, the newer of the stale store and the last
   web copy, marked `stale: true`.
4. With neither, an error carrying both reasons.

Without a key, the store is served however old it is, marked stale past the
window, and the server makes no network requests.

The web API serves the same deliveries as the store but fewer fields; see
[GraphQL](GRAPHQL.md#deliveries) for which are missing. Parcel's server answers from
its own cache: a read does not make Parcel refresh tracking.

## Staying within the limits

Reads go through one cache with a five-minute lifetime, shared by GraphQL, MCP, and
the metrics collector, and concurrent requests wait for one fetch. That caps reads
at 12 an hour however many clients ask. The last list fetched, and any refusal
still in force, are kept in `PARCEL_CACHE_DIRECTORY`, readable by this user only,
so a restart or idle exit spends nothing.

Parcel answers a request past its limit with HTTP 429. Its body and headers are not
documented, and other clients report refusals well below 20 an hour, so the server
treats a refusal as binding rather than counting requests itself:

| Response                                                      | Outcome                                  |
| ------------------------------------------------------------- | ---------------------------------------- |
| 2xx with `success: true`                                      | Data                                     |
| 429, any body                                                 | `RATE_LIMITED`                           |
| `success: false` with an `error_message` naming a rate limit  | `RATE_LIMITED`                           |
| 401 or 403, or an `error_message` naming the API key          | `NOT_AUTHORIZED`                         |
| Any other `success: false`                                    | `UPSTREAM_FAILED`, with Parcel's message |
| Any other status, a body without a success flag, or no answer | `UPSTREAM_FAILED`                        |

After a refused read, no read is sent until the back-off ends: the `Retry-After`
header's wait when Parcel sends one (seconds or an HTTP date, at most a day), else
five minutes, doubling with each refusal in a row up to an hour. A successful read
resets it. Meanwhile reads serve the last copy, marked stale. Other failed reads are
not retried for five minutes.

Adds are gated separately, since their limit is daily: after a refused add, further
adds fail locally with `RATE_LIMITED` until `Retry-After`, or for an hour without
one. An add is never retried: a refused one still counts, and one that timed out
may have been added. Inputs, including the carrier code, are checked before the
request.

`parcel_web_api_requests_total` shows what the server has spent, and
`parcel_web_api_backoff_until_timestamp_seconds` when it will call again. Each
refusal is logged once at notice level with the wait chosen.

## Fields

Deliveries map from the API's snake_case fields: `carrier_code`, `description`,
`status_code`, `tracking_number`, `extra_information`, `date_expected`,
`date_expected_end`, `timestamp_expected`, `timestamp_expected_end`, and `events`
(`event`, `date`, `location`, `additional`). The docs do not say whether the
expected timestamps are seconds or milliseconds; values too large for seconds are
read as milliseconds.

The add request sends `tracking_number`, `carrier_code`, `description`, and, when
given, `language`, `send_push_confirmation`, `postcode`, and `email`. Parcel answers
only `success` and `error_message`, so the new delivery has no server-assigned id;
its id here is the carrier code and tracking number.
