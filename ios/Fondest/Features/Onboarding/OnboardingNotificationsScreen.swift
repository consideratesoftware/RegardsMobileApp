import SwiftUI

/// The notification ask (ARCHITECTURE.md §10.8, TF-11 slice 5), shown after
/// the starter step when permission is undecided. "Turn on notifications"
/// raises the iOS prompt. "Not now" never does. Both end onboarding.
struct OnboardingNotificationsScreen: View {
    let starterNames: [String]
    /// True for "Turn on notifications", false for "Not now".
    let onAnswer: (Bool) -> Void

    /// The first tap sets it, so a second tap can't start a second answer.
    @State private var isAnswering = false

    /// "Fondest can remind you when it's time to get in touch with Han and Leia."
    /// `nonisolated`: it builds a string and reads no view state, so a test calls
    /// it off the main actor. Older Swift compilers infer main-actor isolation here.
    nonisolated static func reminderMessage(starterNames: [String]) -> String {
        "Fondest can remind you when it's time to get in touch with "
            + ListFormatter.localizedString(byJoining: starterNames) + "."
    }

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    VStack(spacing: 10) {
                        Wordmark(size: 48)
                        Text("Stay in touch with the people who matter".uppercased())
                            .font(.caption2.weight(.medium))
                            .kerning(1.5)
                            .foregroundStyle(FondestDS.muted)
                            .multilineTextAlignment(.center)
                            // Spoken in natural case: VoiceOver can read all-caps text letter by letter.
                            .accessibilityLabel("Stay in touch with the people who matter")
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, proxy.safeAreaInsets.top + 24)

                    VStack(spacing: 12) {
                        Text("Want a nudge when it's time?")
                            .font(FondestFont.serifItalic(.title))
                            .foregroundStyle(FondestDS.ink)
                            .multilineTextAlignment(.center)
                            .accessibilityAddTraits(.isHeader)
                        Text(Self.reminderMessage(starterNames: starterNames))
                            .font(.subheadline)
                            .foregroundStyle(FondestDS.muted)
                            .multilineTextAlignment(.center)
                            .lineSpacing(3)
                            .accessibilityIdentifier("onboarding.notifications-message")
                        Text(
                            "You choose when reminders can arrive in Settings. "
                            + "You can turn them off any time in iOS Settings."
                        )
                        .font(.subheadline)
                        .foregroundStyle(FondestDS.muted)
                        .multilineTextAlignment(.center)
                        .lineSpacing(3)
                    }
                    .padding(.horizontal, 28)
                    .padding(.top, 48)

                    Button {
                        answer(turnOn: true)
                    } label: {
                        Text("Turn on notifications")
                            .font(.headline)
                            .foregroundStyle(FondestDS.background)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                            .frame(minHeight: 54)
                            .padding(.vertical, 8)
                            .background(FondestDS.accentInk, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(isAnswering)
                    .accessibilityHint("iOS will ask whether Fondest can send notifications.")
                    .accessibilityIdentifier("onboarding.notifications-turn-on")
                    .padding(.top, 32)
                    .padding(.horizontal, 24)

                    Button("Not now") { answer(turnOn: false) }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(FondestDS.accentInk)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                        .padding(.top, 4)
                        .disabled(isAnswering)
                        .accessibilityIdentifier("onboarding.notifications-not-now")

                    Color.clear.frame(height: 40)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .background(FondestDS.background.ignoresSafeArea())
        .accessibilityIdentifier("screen.onboarding-notifications")
    }

    private func answer(turnOn: Bool) {
        guard !isAnswering else { return }
        isAnswering = true
        onAnswer(turnOn)
    }
}
