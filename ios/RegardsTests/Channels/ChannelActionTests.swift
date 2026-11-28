import Foundation
import Testing
@testable import Regards

/// `ChannelAction.perform` and `.open`: what a tap builds, opens and records,
/// and what the user is told when any step fails (TF-08, §8).
@MainActor
struct ChannelActionTests {

    static let name = "Padmé Amidala"

    private final class Counter {
        var count = 0
    }

    private func run(
        _ channel: Channel,
        value: String,
        linker: RecordingDeepLinker,
        recorded: Counter,
        recordFails: Bool = false
    ) async -> ChannelAlert? {
        await ChannelAction.perform(
            channel: channel, value: value, name: Self.name, deepLinker: linker.linker,
            record: {
                recorded.count += 1
                if recordFails { throw DataError.notFound }
            }
        )
    }

    @Test("A valid value opens the built URL and records once")
    func opensBuiltURLAndRecordsOnce() async {
        let linker = RecordingDeepLinker()
        let recorded = Counter()

        let alert = await run(.whatsapp, value: "+1 415 555 0140", linker: linker, recorded: recorded)

        #expect(alert == nil)
        #expect(linker.opened.map(\.absoluteString) == ["https://wa.me/14155550140"])
        #expect(recorded.count == 1)
    }

    @Test("A confirmed open of tel: or facetime: is not recorded", arguments: [Channel.phoneCall, .facetime])
    func callOpensAreNotRecorded(channel: Channel) async {
        let linker = RecordingDeepLinker()
        let recorded = Counter()

        let alert = await run(channel, value: "+14155550140", linker: linker, recorded: recorded)

        #expect(alert == nil)
        #expect(linker.opened.count == 1)
        #expect(recorded.count < 1)
    }

    @Test("In person opens nothing and records nothing")
    func inPersonOpensNothingAndRecordsNothing() async {
        let linker = RecordingDeepLinker()
        let recorded = Counter()

        let alert = await run(.inPerson, value: "", linker: linker, recorded: recorded)

        #expect(alert?.title == "In person")
        #expect(alert?.message.contains("Mark them caught up after you talk.") == true)
        #expect(linker.opened.isEmpty)
        #expect(recorded.count < 1)
    }

    @Test("An invalid value alerts with the value's noun and records nothing")
    func invalidValueAlertsAndRecordsNothing() async {
        let linker = RecordingDeepLinker()
        let recorded = Counter()

        let alert = await run(.phoneCall, value: "", linker: linker, recorded: recorded)

        #expect(alert?.title == "Couldn't call Padmé Amidala")
        #expect(alert?.message == "Regards has no valid phone number for Padmé Amidala. Nothing was logged.")
        #expect(linker.opened.isEmpty)
        #expect(recorded.count < 1)
    }

    @Test("Discord is checked with canOpen before open")
    func discordNotInstalledIsCheckedBeforeOpen() async {
        let linker = RecordingDeepLinker(canOpen: false)
        let recorded = Counter()

        let alert = await run(.discord, value: "padme", linker: linker, recorded: recorded)

        #expect(alert?.message == "Discord isn't installed on this iPhone. Nothing was logged.")
        #expect(linker.queried.count == 1)
        #expect(linker.opened.isEmpty)
        #expect(recorded.count < 1)
    }

    static let validValues: [Channel: String] = [
        .phoneCall: "+14155550140", .sms: "+14155550140", .facetime: "+14155550140",
        .email: "padme@example.com", .whatsapp: "+14155550140", .telegram: "@padme",
        .signal: "+14155550140", .messenger: "padme.amidala", .instagramDM: "padme",
        .linkedinMsg: "padme-amidala", .discord: "padme", .inPerson: "",
        .custom: "https://example.com/padme"
    ]

    @Test("Only Discord is queried with canOpen (§8 privacy)", arguments: Channel.allCases)
    func onlyDiscordIsQueried(channel: Channel) async throws {
        let value = try #require(Self.validValues[channel])
        let linker = RecordingDeepLinker()

        _ = await run(channel, value: value, linker: linker, recorded: Counter())

        if channel == .discord {
            #expect(linker.queried.count == 1)
        } else {
            #expect(linker.queried.isEmpty)
        }
        if channel != .inPerson {
            #expect(linker.opened.count == 1, "\(channel) should have opened a URL")
        }
    }

    @Test("A failed open alerts and records nothing")
    func failedOpenAlertsAndRecordsNothing() async {
        let linker = RecordingDeepLinker(open: false)
        let recorded = Counter()

        let alert = await run(.sms, value: "+14155550140", linker: linker, recorded: recorded)

        #expect(alert?.title == "Couldn't text Padmé Amidala")
        #expect(alert?.message == "This iPhone couldn't open it. Nothing was logged.")
        #expect(recorded.count < 1)
    }

    @Test("A record failure after a successful open says so")
    func recordFailureAfterOpenSaysSo() async {
        let linker = RecordingDeepLinker()
        let recorded = Counter()

        let alert = await run(.whatsapp, value: "+14155550140", linker: linker, recorded: recorded, recordFails: true)

        #expect(alert?.title == "Couldn't log this")
        #expect(alert?.message == "WhatsApp opened, but Regards couldn't record it. "
            + "Mark Padmé Amidala caught up when you're done.")
        #expect(linker.opened.count == 1)
    }

    @Test("A contact that is gone alerts and opens nothing")
    func missingContactAlerts() async {
        let linker = RecordingDeepLinker()
        let contacts = StubContactRepository([])

        let alert = await ChannelAction.open(
            contactId: UUID(),
            contacts: contacts,
            scheduler: makeScheduler(
                reminders: StubReminderRepository(), contacts: contacts, clock: { Date() }),
            deepLinker: linker.linker
        )

        #expect(alert == .missingContact)
        #expect(linker.opened.isEmpty)
    }
}
