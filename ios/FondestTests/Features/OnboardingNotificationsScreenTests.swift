import Testing
@testable import Fondest

struct OnboardingNotificationsScreenTests {
    @Test("The message names every starter",
          arguments: [["Leia Organa"], ["Han Solo", "Leia Organa"], ["Han Solo", "Leia Organa", "Luke Skywalker"]])
    func reminderMessageNamesEveryStarter(names: [String]) {
        let message = OnboardingNotificationsScreen.reminderMessage(starterNames: names)

        #expect(message.hasPrefix("Fondest can remind you when it's time to get in touch with"))
        #expect(message.hasSuffix("."))
        for name in names {
            #expect(message.contains(name))
        }
    }
}
