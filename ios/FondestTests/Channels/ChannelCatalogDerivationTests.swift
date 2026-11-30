import Testing
@testable import Fondest

/// TF-08 slice 3 (R58): the one rule that picks a contact's channel and value
/// from contact-card data and the user's default channel.
struct ChannelCatalogDerivationTests {
    struct Shape: Sendable, CustomTestStringConvertible {
        let name: String
        let phones: [String]
        let emails: [String]
        var testDescription: String { name }
    }

    private static let shapes: [Shape] = [
        .init(name: "phone only", phones: ["+15555550100"], emails: []),
        .init(name: "email only", phones: [], emails: ["a@example.com"]),
        .init(name: "both", phones: ["+15555550100"], emails: ["a@example.com"]),
        .init(name: "raw phone and email", phones: ["(415) 555-0100"], emails: ["a@example.com"]),
        .init(name: "raw phone only", phones: ["(415) 555-0100"], emails: []),
        .init(name: "invalid email only", phones: [], emails: ["not-an-email"]),
        .init(name: "nothing", phones: [], emails: []),
    ]

    @Test("Every non-empty derived value builds a deep link", arguments: Channel.defaultChoices, shapes)
    func derivedValuesBuild(defaultChannel: Channel, shape: Shape) {
        let derived = ChannelCatalog.derivedPreferred(
            phoneNumbers: shape.phones, emailAddresses: shape.emails, defaultChannel: defaultChannel)

        #expect(ChannelCatalog.derivedPreferredChannel(
            phoneNumbers: shape.phones, emailAddresses: shape.emails, defaultChannel: defaultChannel)
            == derived.channel)
        if !derived.value.isEmpty {
            #expect(ChannelCatalog.validate(value: derived.value, for: derived.channel))
            #expect(DeepLinkBuilder.build(channel: derived.channel, value: derived.value) != nil)
        }
    }

    @Test("Expected channel and value per default for a card with a phone and an email")
    func bothShapeTable() {
        let phone = "+15555550100"
        let email = "a@example.com"
        let expected: [Channel: (Channel, String)] = [
            .sms: (.sms, phone), .phoneCall: (.phoneCall, phone), .facetime: (.facetime, phone),
            .whatsapp: (.whatsapp, phone), .signal: (.signal, phone), .email: (.email, email),
        ]
        for choice in Channel.defaultChoices {
            let derived = ChannelCatalog.derivedPreferred(
                phoneNumbers: [phone], emailAddresses: [email], defaultChannel: choice)
            #expect(derived.channel == expected[choice]?.0)
            #expect(derived.value == expected[choice]?.1)
        }
    }

    @Test("An email-only card falls back to email for a phone default, and FaceTime keeps the email")
    func emailOnlyCard() {
        let email = ["a@example.com"]
        #expect(ChannelCatalog.derivedPreferred(phoneNumbers: [], emailAddresses: email, defaultChannel: .sms)
            == (.email, "a@example.com"))
        #expect(ChannelCatalog.derivedPreferred(phoneNumbers: [], emailAddresses: email, defaultChannel: .facetime)
            == (.facetime, "a@example.com"))
    }

    @Test("A phone-only card under the Email default falls back to Text")
    func phoneOnlyCardUnderEmailDefault() {
        #expect(ChannelCatalog.derivedPreferred(
            phoneNumbers: ["+15555550100"], emailAddresses: [], defaultChannel: .email) == (.sms, "+15555550100"))
    }

    @Test("A card with nothing usable keeps an empty value")
    func nothingUsable() {
        #expect(ChannelCatalog.derivedPreferred(phoneNumbers: [], emailAddresses: [], defaultChannel: .whatsapp)
            == (.whatsapp, ""))
        #expect(ChannelCatalog.derivedPreferred(phoneNumbers: [], emailAddresses: ["bad"], defaultChannel: .sms)
            == (.email, ""))
    }

    @Test("Default choices start with Text and hold 6 channels")
    func defaultChoicesStartWithSms() {
        #expect(Channel.defaultChoices.first == .sms)
        #expect(Channel.defaultChoices == [.sms, .phoneCall, .facetime, .whatsapp, .signal, .email])
    }
}
