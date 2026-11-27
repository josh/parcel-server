// Field descriptions shared by the GraphQL schema and the MCP catalog.
enum FieldDocs {
  enum Delivery {
    static let id =
      "The carrier code and tracking number joined by a colon, such as ups:1Z999AA10123456784; the only identity both of Parcel's copies share."
    static let description = "The name the user gave the delivery in Parcel."
    static let trackingNumber = "The tracking number."
    static let carrierCode =
      "Parcel's code for the carrier, such as ups or usps; carriers lists them."
    static let carrierName =
      "The carrier's name from Parcel's published carrier list; absent when the server has no list, which needs the web API configured."
    static let status =
      "Where the delivery stands, from statusCode; absent for a code the server does not know."
    static let statusCode =
      "Parcel's status code: 0 completed, 1 frozen (no updates for a long time), 2 in transit, 3 awaiting pickup, 4 out for delivery, 5 not found, 6 failed delivery attempt, 7 exception needing attention, 8 information received but package not yet with the carrier."
    static let expectedDate =
      "When the carrier expects to deliver, as wall-clock time without a zone, YYYY-MM-DD HH:MM:SS; 00:00:00 when only the day is known."
    static let expectedDateEnd =
      "The end of the delivery window, when the carrier gives one, in the same form as expectedDate."
    static let expectedAt =
      "The expected delivery as an instant; only from the web API, and only when the carrier gave a full date, time, and zone."
    static let expectedEndAt = "The end of the delivery window as an instant, like expectedAt."
    static let updatedAt =
      "When Parcel last saw the tracking change; only from the local store."
    static let nextCarrierCode =
      "The carrier Parcel found taking the package over, such as a local postal service for the last mile; only from the local store."
    static let nextTrackingNumber =
      "The tracking number with the carrier taking over; only from the local store."
    static let extraInformation =
      "Extra information the carrier needs to track, such as a postcode or an email address; only from the web API."
    static let events = "Tracking events, newest first; empty before the carrier reports any."
  }
  enum Event {
    static let event = "What happened, in the carrier's words."
    static let date =
      "When it happened, as the carrier reported it: local wall-clock time without a zone, with or without seconds."
    static let location = "Where it happened, as the carrier reported it."
    static let additional = "More detail the carrier gave about the event."
    static let occurredAt = "When it happened, as an instant; only from the local store."
    static let statusCode =
      "The delivery's status code as of this event, with the meanings of Delivery.statusCode; only from the local store."
    static let latitude =
      "Latitude of Parcel's geocoding of the location; only from the local store, and absent when Parcel has not located it."
    static let longitude = "Longitude of Parcel's geocoding of the location, like latitude."
    static let postcode = "Postcode of the location; only from the local store."
  }
  enum Carrier {
    static let code = "Parcel's code for the carrier, as deliveries carry it."
    static let name = "The carrier's name."
  }
  enum DeliveryFilter {
    static let query =
      "Case-insensitive text found in the description, tracking number, carrier code, or carrier name."
    static let statuses = "Only deliveries in these statuses."
    static let carriers = "Only deliveries with these carrier codes."
    static let active = "true for deliveries not yet completed; false for completed ones."
    static let expectedFrom =
      "Only deliveries expected on or after this day, YYYY-MM-DD, compared with the wall-clock day of expectedDate; deliveries without one never match."
    static let expectedBefore =
      "Only deliveries expected before this day, YYYY-MM-DD, like expectedFrom."
  }
  enum DeliveryOrder {
    static let field =
      "What to sort by. Deliveries without the value sort last; ties fall back to description."
    static let direction = "ASC or DESC; defaults to ASC."
  }
  enum Page {
    static let deliveries = "The deliveries in this page."
    static let carriers = "The carriers in this page."
    static let totalCount = "Matches across all pages."
  }
  enum Freshness {
    static let source =
      "Which copy answered: LOCAL for Parcel's store on this Mac, WEB for Parcel's web API."
    static let updatedAt =
      "How current the copy is: Parcel's last successful refresh of the local store, or when the web API was read."
    static let stale =
      "True when no current copy could be had and an older one was served instead."
    static let databaseModified =
      "When Parcel last wrote its store on this Mac; absent when the store could not be read."
  }
  enum Summary {
    static let deliveries = "Every delivery Parcel lists."
    static let activeDeliveries = "Deliveries not yet completed."
    static let statuses = "Counts by status, by status code."
    static let status = "The status; absent for a code the server does not know."
    static let statusCode = "Parcel's status code."
    static let statusDeliveries = "Deliveries with the status."
  }
  enum AddDelivery {
    static let trackingNumber = "The tracking number."
    static let carrierCode =
      "Parcel's code for the carrier; it must be on Parcel's carrier list, and pholder adds a placeholder without tracking."
    static let description = "The name to show for the delivery in Parcel."
    static let language =
      "Two-letter ISO 639-1 code for the language of tracking events, where the carrier offers one; defaults to en."
    static let sendPushConfirmation =
      "Whether Parcel sends a push notification once the delivery is added; defaults to false."
    static let postcode = "The postcode, for carriers that need one to track."
    static let email = "The email address, for services that need one, such as Apple Store orders."
    static let id = "The new delivery's id, once Parcel has synced it."
    static let message = "What happens next."
  }
}
