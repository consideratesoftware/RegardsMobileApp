import Testing
@testable import Fondest

/// One exact phrase per channel for `Channel.actionPhrase(for:)`, which feeds
/// the row hints and failure alert titles. A completeness check keeps a new
/// §8 channel from landing without choosing its phrase.
struct ChannelActionPhraseTests {

    static let name = "Leia Organa"

    static let expected: [Channel: String?] = [
        .phoneCall: "call Leia Organa",
        .sms: "text Leia Organa",
        .facetime: "FaceTime Leia Organa",
        .email: "email Leia Organa",
        .whatsapp: "open WhatsApp with Leia Organa",
        .telegram: "open Telegram with Leia Organa",
        .signal: "open Signal with Leia Organa",
        .messenger: "open Messenger with Leia Organa",
        .instagramDM: "open Instagram with Leia Organa",
        .linkedinMsg: "open LinkedIn with Leia Organa",
        .discord: "open Discord with Leia Organa",
        .custom: "open Custom with Leia Organa",
        .inPerson: String?.none
    ]

    @Test("Every channel has the exact phrase, and in person has none", arguments: Channel.allCases)
    func phraseMatches(channel: Channel) throws {
        let entry = try #require(Self.expected[channel], "no expected phrase for \(channel)")
        #expect(channel.actionPhrase(for: Self.name) == entry)
    }

    @Test("The expected table covers every channel")
    func expectedTableIsComplete() {
        #expect(Set(Self.expected.keys) == Set(Channel.allCases))
    }

    @Test("The row hint names the action and says it counts as caught up")
    func rowHints() {
        #expect(Channel.sms.rowTapHint(for: "Han Solo") == "Double-tap to text Han Solo. Counts as caught up.")
        #expect(Channel.inPerson.rowTapHint(for: "Han Solo") == "Double-tap to see how to reach Han Solo in person.")
        let call = Channel.phoneCall.rowTapHint(for: "Han Solo")
        #expect(call == "Double-tap to call Han Solo. Then mark them caught up.")
    }
}
