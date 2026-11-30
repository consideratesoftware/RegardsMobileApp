import Foundation
@testable import Regards

// Screen view models over a `PassFixture`'s store and pass, for the TF-10
// group tests. Days count in New York, the fixture's zone.
extension PassFixture {
    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone) ?? .current
        return calendar
    }

    @MainActor
    func overdueViewModel() -> OverdueViewModel {
        let clock = self.clock
        return OverdueViewModel(
            contacts: repositories.contacts, reminders: repositories.reminders, scheduler: pass,
            clock: { clock.now() }, calendar: Self.calendar
        )
    }

    @MainActor
    func upcomingViewModel() -> UpcomingViewModel {
        let clock = self.clock
        return UpcomingViewModel(
            contacts: repositories.contacts, reminders: repositories.reminders, scheduler: pass,
            window: Self.eveningWindow(), clock: { clock.now() }
        )
    }

    @MainActor
    func detailViewModel(_ contact: Contact) -> ContactDetailViewModel {
        let clock = self.clock
        return ContactDetailViewModel(
            contactId: contact.id, contacts: repositories.contacts, interactionsRepo: repositories.interactions,
            scheduler: pass, clock: { clock.now() }, calendar: Self.calendar
        )
    }
}
