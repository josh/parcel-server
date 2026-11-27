import Foundation

// A delivery to add through the web API. Checked here, before any request, because Parcel
// counts a refused add against the daily limit.
struct DeliveryInput: Decodable, Sendable {
  let trackingNumber: String
  let carrierCode: String
  let description: String
  let language: String?
  let sendPushConfirmation: Bool?
  let postcode: String?
  let email: String?

  enum CodingKeys: String, CodingKey, CaseIterable {
    case trackingNumber, carrierCode, description, language, sendPushConfirmation, postcode,
      email
  }
  init(from decoder: Decoder) throws {
    let c = try decoder.inputContainer(keyedBy: CodingKeys.self)
    func text(_ key: CodingKeys, required: Bool) throws -> String? {
      let value = try c.decodeIfPresent(String.self, forKey: key)?
        .trimmingCharacters(in: .whitespacesAndNewlines)
      if value?.isEmpty == true || (required && value == nil) {
        throw ServerError.invalidArgument("\(key.stringValue) is required")
      }
      if let value,
        value.unicodeScalars.contains(where: { $0.properties.generalCategory == .control })
      {
        throw ServerError.invalidArgument("\(key.stringValue) must not contain control characters")
      }
      return value
    }
    trackingNumber = try text(.trackingNumber, required: true)!
    carrierCode = try text(.carrierCode, required: true)!
    description = try text(.description, required: true)!
    language = try text(.language, required: false)
    sendPushConfirmation = try c.decodeIfPresent(Bool.self, forKey: .sendPushConfirmation)
    postcode = try text(.postcode, required: false)
    email = try text(.email, required: false)
    guard trackingNumber.count <= 128 else {
      throw ServerError.invalidArgument("trackingNumber must be at most 128 characters")
    }
    guard description.count <= 256 else {
      throw ServerError.invalidArgument("description must be at most 256 characters")
    }
    if let language, language.range(of: #"^[a-z]{2}\z"#, options: .regularExpression) == nil {
      throw ServerError.invalidArgument("language must be a two-letter ISO 639-1 code")
    }
    if let email, !email.contains("@") {
      throw ServerError.invalidArgument("email must be an email address")
    }
  }
}

// What an add returns. Parcel answers only whether it accepted the delivery.
struct AddDeliveryResult: Encodable, Sendable {
  let id: String
  let message: String
  init(_ input: DeliveryInput) {
    id = "\(input.carrierCode):\(input.trackingNumber)"
    message =
      "Parcel accepted the delivery. It appears in reads once Parcel has tracked it and synced it to this Mac, which can take several minutes."
  }
  enum CodingKeys: String, CodingKey { case id, message }
}
