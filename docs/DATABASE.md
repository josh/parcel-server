# Database

Parcel 8.7.3 keeps its deliveries in a Core Data store in its app group container,
shared with its widget and other extensions:

```
~/Library/Group Containers/group.com.mr-brightside.myParcel/ParcelSwiftData.sqlite
```

## Opening

The store is in WAL mode, and recent writes live in `ParcelSwiftData.sqlite-wal`
until a checkpoint. The server opens it read-only (`?mode=ro`), which reads the WAL
through the `-shm` file Parcel leaves beside it. Only when there is no WAL at all,
as in a copy made with SQLite's `.backup`, does it fall back to `?immutable=1`,
which skips the WAL and so is never used while one exists. Every table is read in
one transaction.

The server never writes. The store keeps persistent history (the `ACHANGE` and
`ATRANSACTION` tables) that Parcel and its extensions sync from, and a foreign write
would corrupt it.

Column names are checked on every load, and a column a later version of Parcel
drops reads as null rather than failing the read. Record what a new version changes
here.

## Freshness

Parcel and its widget extension refresh deliveries from Parcel's servers, the
widget about every ten minutes even while the app is closed. A refresh that changes
nothing leaves the store's files untouched, so their modification time is not a
refresh signal. Each successful refresh is recorded instead as
`LastSuccessfulUpdateDate` in Parcel's shared preferences, beside the store:

```
~/Library/Group Containers/group.com.mr-brightside.myParcel/Library/Preferences/group.com.mr-brightside.myParcel.plist
```

The server reads that date to decide whether the store is current
(`PARCEL_STALE_AFTER_SECONDS`, default an hour), falling back to the store's
modification time when the preferences are missing, as beside a copy. When
`PARCEL_DATABASE_PATH` names a copy, the preferences are looked for at
`Library/Preferences/group.com.mr-brightside.myParcel.plist` beside it.

Without the widget, nothing refreshes the store while Parcel runs hidden or in the
background: launching Parcel or making it the active app refreshes it, but a
background launch of the running app does not. On such a Mac, set
`PARCEL_REFRESH_AFTER_SECONDS`; see [Server](SERVER.md#keeping-parcel-current-on-a-mac-nobody-uses).

## Tables

Dates are Core Data timestamps: seconds since 2001-01-01 UTC.

### `ZDELIVERY`

One row per delivery Parcel lists. Delivered ones are dropped after a while, so
there is no history.

| Column             | Served as                                                                |
| ------------------ | ------------------------------------------------------------------------ |
| `Z_PK`             | Joins events; not served.                                                |
| `ZNAME`            | `description`                                                            |
| `ZNUMBER`          | `trackingNumber`                                                         |
| `ZCARRIER`         | `carrierCode`                                                            |
| `ZSTATUSCODE`      | `statusCode`, with the web API's meanings 0–8                            |
| `ZDATEEXPECTED`    | `expectedDate`: the instant its wall-clock time names in this Mac's zone |
| `ZDATEEXPECTEDEND` | `expectedDateEnd`, the same way                                          |
| `ZDATEUPDATED`     | `updatedAt`: when the tracking last changed                              |
| `ZNEXTCARRIER`     | `nextCarrierCode`                                                        |
| `ZNEXTNUMBER`      | `nextTrackingNumber`                                                     |
| `ZBEINGDELETED`    | Rows set to 1 are being deleted and are skipped.                         |

`ZDATEEXPECTED` holds the expected wall-clock time as if it were in this Mac's
zone: a delivery expected on 2026-11-28 with no time is stored as 08:00 UTC on a
Mac in Pacific time. Formatting it in the Mac's zone gives the string the web API
serves, `2026-11-28 00:00:00`.

Not served: `ZCHANGETOKEN`, `ZDATELOCALLYUPDATED`, `ZDATESENT`,
`ZEXPECTEDPRIORITY`, `ZMAPSANALYSISVERSION`, `ZNEXTCARRIERSUGGESTED`,
`ZRECENTLYDELIVERED`, `ZREALTIMEDELIVERY`, and `ZAMAZONSIGNINREFUSED`, whose
meanings are not established.

### `ZEVENT`

One row per tracking event; `ZDELIVERY` is the delivery's `Z_PK`.

| Column                                    | Served as                                                                |
| ----------------------------------------- | ------------------------------------------------------------------------ |
| `ZSORTID`                                 | Order: Parcel numbers events oldest first; they are served newest first. |
| `ZACTIVITY`                               | `event`                                                                  |
| `ZADDITIONALACTIVITY`                     | `additional`                                                             |
| `ZDATE`                                   | `date`, the carrier's wall-clock string, as the web API serves it        |
| `ZTIMESTAMP`                              | `occurredAt`                                                             |
| `ZSTATUSCODE`                             | `statusCode`: the delivery's status as of the event                      |
| `ZLOCATION`                               | `location`                                                               |
| `ZPOSTCODE`                               | `postcode`                                                               |
| `ZLOCATIONLATITUDE`, `ZLOCATIONLONGITUDE` | `latitude`, `longitude`, only where `ZLOCATIONSEARCHED` is 1             |

Parcel geocodes event locations; events it has not searched store 0, 0, which the
server leaves out. `ZLOCATIONINACCURATE` is not served.

### `ZCARRIERUSAGE`

Parcel's lifetime count of deliveries per carrier (`ZCARRIER`, `ZCOUNT`), served as
`parcel_carrier_deliveries`.

### Not read

`ZAMAZONORDER` (Amazon order numbers Parcel has imported), the persistent history
tables `ACHANGE`, `ATRANSACTION`, and `ATRANSACTIONSTRING`, and Core Data's
`Z_PRIMARYKEY`, `Z_METADATA`, and `Z_MODELCACHE`. The container's other files
(`carrier_metadata.bin`, `couriers.data`, `Enc*.data`, `widget.txt`) are Parcel's
caches and logs and are not read.

## Agreement with the web API

On the store and web API read at the same time, every field the web API serves
matched for every delivery and event, except `extraInformation`, which the store
does not keep, and `expectedAt`, which only the web API has.
