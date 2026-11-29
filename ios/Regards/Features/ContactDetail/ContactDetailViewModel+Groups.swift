import Foundation

// Contact Detail's merged-group text (TF-10, §10 item 4), split out of
// `ContactDetailViewModel.swift` at SwiftLint's 500-line `file_length` limit.
extension ContactDetailViewModel {
    /// One button of the "Edit which card?" choice.
    public struct EditChoice: Sendable, Identifiable, Equatable {
        public let id: UUID
        public let label: String
    }

    /// "Merged with A" or "Merged with A and B", naming the group's other
    /// cards. Nil when the card stands alone.
    public var mergedWithText: String? {
        Self.mergedWithText(names: cards.dropFirst().map(\.displayName))
    }

    /// One choice per card when Edit has to ask which card to edit, else
    /// empty: the editor writes one card.
    public var editChoices: [EditChoice] {
        cards.count > 1 ? Self.editChoices(for: cards) : []
    }

    /// `nonisolated`: a pure function of its argument, so a nonisolated test
    /// can call it on CI's older compiler.
    nonisolated static func mergedWithText(names: [String]) -> String? {
        guard let last = names.last else { return nil }
        guard names.count > 1 else { return "Merged with \(last)" }
        return "Merged with \(names.dropLast().joined(separator: ", ")) and \(last)"
    }

    /// Each card's name. A card that shares its name with another card adds
    /// its first phone number or email address, and a label that still
    /// repeats adds the card's position, so every button reads differently.
    /// `nonisolated` for the same reason as `mergedWithText(names:)`.
    nonisolated static func editChoices(for cards: [Contact]) -> [EditChoice] {
        let nameCounts = Dictionary(cards.map { ($0.displayName, 1) }, uniquingKeysWith: +)
        let labels = cards.map { card -> String in
            guard (nameCounts[card.displayName] ?? 0) > 1,
                  let handle = card.phoneNumbers.first ?? card.emailAddresses.first else { return card.displayName }
            return "\(card.displayName), \(handle)"
        }
        let labelCounts = Dictionary(labels.map { ($0, 1) }, uniquingKeysWith: +)
        return cards.indices.map { index in
            let label = labels[index]
            let unique = (labelCounts[label] ?? 0) > 1 ? "\(label), card \(index + 1)" : label
            return EditChoice(id: cards[index].id, label: unique)
        }
    }
}
