# Metrics

`GET /metrics` serves health, web API usage, and cached delivery counts in
Prometheus text format 0.0.4. [metrics.prom](metrics.prom) is a synthetic example
of every metric, type, label, and help text; see the
[format specification](https://prometheus.io/docs/instrumenting/exposition_formats/).

## Counts

| Metric                      | Labels              |
| --------------------------- | ------------------- |
| `parcel_deliveries_count`   | `carrier`, `status` |
| `parcel_delivery_events`    | `carrier`           |
| `parcel_carrier_deliveries` | `carrier`           |

`parcel_deliveries_count` counts the deliveries Parcel lists. Its name, labels, and
label values are a contract with existing dashboards and do not change.

- `carrier` is Parcel's carrier code, such as `ups` or `usps`.
- `status` is `completed`, `frozen`, `in_transit`, `expecting_pickup`,
  `out_for_delivery`, `delivery_not_found`, `failed_delivery_attempt`,
  `delivery_exception`, or `received_information_but_not_received`, for status
  codes 0–8. The nine partition the deliveries, so they can be summed.

All nine statuses are emitted for each carrier with a delivery, zeros included,
so a status that empties reads 0. A carrier with no delivery is not emitted.
`status="unknown"` appears only for a code outside 0–8.

`parcel_delivery_events` counts tracking events across each carrier's deliveries.
`parcel_carrier_deliveries` is Parcel's own lifetime count of deliveries per
carrier; it comes from the local store and is omitted when the web API answered.

Labels exclude descriptions and tracking numbers.

## Freshness

| Metric                                       | Meaning                                                                 |
| -------------------------------------------- | ----------------------------------------------------------------------- |
| `parcel_source{source}`                      | 1 for the copy the counts came from, `local` or `web`; 0 for the other. |
| `parcel_stale`                               | 1 when no current copy could be had and an older one was counted.       |
| `parcel_last_update_timestamp_seconds`       | Parcel's last successful refresh, or when the web API was read.         |
| `parcel_database_modified_timestamp_seconds` | When Parcel last wrote its store on this Mac.                           |
| `parcel_observation_timestamp_seconds`       | When the counts were read.                                              |

Parcel refreshes without writing when nothing changed, so the store's modification
time can stand still while it stays current; `parcel_last_update_timestamp_seconds`
is the refresh signal.

## Health and web API

`parcel_database_up` is 1 when the last read of the local store succeeded; it is 0
while Full Disk Access is missing, even when the web API keeps the counts coming.

`parcel_web_api_requests_total{endpoint,outcome}` counts requests sent to Parcel's
web API: `endpoint` is `deliveries`, `add_delivery`, or `carriers`, and `outcome`
is `ok`, `rate_limited`, `unauthorized`, or `error`. Every combination is emitted.
`parcel_web_api_backoff_until_timestamp_seconds{endpoint}` is when the server may
call `deliveries` or `add_delivery` again after Parcel refused it as rate limited,
and 0 when it is not backing off. See [Web API](WEBAPI.md).

`parcel_app_refreshes_total{outcome}` counts the times the server brought Parcel
forward to make it refresh, with `PARCEL_REFRESH_AFTER_SECONDS` set: `refreshed`,
`not_refreshed` when Parcel recorded no refresh within 30 seconds, or `failed` when
Parcel could not be brought forward or launched. Every outcome is emitted.

## Refresh

Collect at startup, then wait `PARCEL_METRICS_INTERVAL_SECONDS` (default 600)
after each collection. Scrapes do not trigger collection. Counts remain available
during refresh and may lag by the interval plus collection time. Collection reads
the same copy requests do, so when the local store is stale it shares the web API's
cache and limits.

Before the first success or after failure, omit the delivery gauges; health and
web API metrics remain. Failures clear previous counts and retry after
min(60 seconds, interval), doubling up to the interval. Counters cover the current
process and restart from zero.
