import SwiftUI

/// The Calendar pre-prompt (ARCHITECTURE.md §10 item 8, TF-12), shown last in
/// onboarding when Calendar permission is undecided. It uses the Settings
/// Calendar row's copy. "Add birthdays from Calendar" raises the iOS prompt;
/// "Not now" never does. Both end onboarding.
struct OnboardingCalendarScreen: View {
    /// True for "Add birthdays from Calendar", false for "Not now".
    let onAnswer: (Bool) -> Void

    /// The first tap sets it, so a second tap can't start a second answer.
    @State private var isAnswering = false

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    Wordmark(size: 48)
                        .frame(maxWidth: .infinity)
                        .padding(.top, proxy.safeAreaInsets.top + 24)

                    VStack(spacing: 12) {
                        Text("Birthdays from Calendar?")
                            .font(FondestFont.serifItalic(.title))
                            .foregroundStyle(FondestDS.ink)
                            .multilineTextAlignment(.center)
                            .accessibilityAddTraits(.isHeader)
                        Text(CalendarAccessViewModel.askSubtitle)
                            .font(.subheadline)
                            .foregroundStyle(FondestDS.muted)
                            .multilineTextAlignment(.center)
                            .lineSpacing(3)
                        Text("It never adds or changes events. You can change this any time in Settings.")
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
                        Text(CalendarAccessViewModel.askTitle)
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
                    .accessibilityHint(CalendarAccessViewModel.askHint)
                    .accessibilityIdentifier("onboarding.calendar-allow")
                    .padding(.top, 32)
                    .padding(.horizontal, 24)

                    Button("Not now") { answer(turnOn: false) }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(FondestDS.accentInk)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                        .padding(.top, 4)
                        .disabled(isAnswering)
                        .accessibilityIdentifier("onboarding.calendar-not-now")

                    Color.clear.frame(height: 40)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .background(FondestDS.background.ignoresSafeArea())
        .accessibilityIdentifier("screen.onboarding-calendar")
    }

    private func answer(turnOn: Bool) {
        guard !isAnswering else { return }
        isAnswering = true
        onAnswer(turnOn)
    }
}
