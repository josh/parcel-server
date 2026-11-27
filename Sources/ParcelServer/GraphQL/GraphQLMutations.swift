import Foundation
import GraphQL

// An input object's fields, named by the coding keys its decoder reads, in schema order.
private func inputFields<Key: CodingKey>(
  _: Key.Type, _ fields: KeyValuePairs<Key, InputObjectField>
) -> InputObjectFieldMap {
  InputObjectFieldMap(uniqueKeysWithValues: fields.map { ($0.key.stringValue, $0.value) })
}

func makeMutationType() throws -> GraphQLObjectType {
  let nonNullString = GraphQLNonNull(GraphQLString)
  let input = try GraphQLInputObjectType(
    name: "AddDeliveryInput",
    description: "A delivery to add to Parcel through its web API.",
    fields: inputFields(
      DeliveryInput.CodingKeys.self,
      [
        .trackingNumber: InputObjectField(
          type: nonNullString, description: FieldDocs.AddDelivery.trackingNumber),
        .carrierCode: InputObjectField(
          type: nonNullString, description: FieldDocs.AddDelivery.carrierCode),
        .description: InputObjectField(
          type: nonNullString, description: FieldDocs.AddDelivery.description),
        .language: InputObjectField(
          type: GraphQLString, description: FieldDocs.AddDelivery.language),
        .sendPushConfirmation: InputObjectField(
          type: GraphQLBoolean, description: FieldDocs.AddDelivery.sendPushConfirmation),
        .postcode: InputObjectField(
          type: GraphQLString, description: FieldDocs.AddDelivery.postcode),
        .email: InputObjectField(type: GraphQLString, description: FieldDocs.AddDelivery.email),
      ]))
  let result = try GraphQLObjectType(
    name: "AddDeliveryResult", description: "What Parcel's web API answered.",
    fields: [
      "id": field(
        GraphQLNonNull(GraphQLID), \AddDeliveryResult.id, description: FieldDocs.AddDelivery.id),
      "message": field(
        nonNullString, \AddDeliveryResult.message, description: FieldDocs.AddDelivery.message),
    ])
  return try GraphQLObjectType(
    name: "Mutation",
    fields: [
      "addDelivery": GraphQLField(
        type: GraphQLNonNull(result),
        description:
          "Add a delivery through Parcel's web API. Needs the web API configured. Parcel allows 20 adds a day, refused ones included, so nothing is retried; the delivery appears in reads once Parcel syncs it.",
        args: ["input": GraphQLArgument(type: GraphQLNonNull(input))],
        resolve: { _, args, _, _ in
          let input = try decodeInput(GraphQLAddDeliveryArguments.self, from: args).input
          try await webAPI.addDelivery(input)
          return AddDeliveryResult(input)
        })
    ])
}
