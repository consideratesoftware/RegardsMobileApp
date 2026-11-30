import SwiftUI

/// Pre-permission-prompt onboarding (screen-misc.jsx::OnboardingScreen).
public struct OnboardingScreen: View {
    private enum RecoveryAction: Hashable {
        case allowContacts
        case continueWithoutContacts
    }

    @AccessibilityFocusState private var focusedRecoveryAction: RecoveryAction?
    @State private var statusEffectGeneration = 0

    let showsPermissionAction: Bool
    let isBusy: Bool
    let statusMessage: String?
    let canContinueWithoutContacts: Bool
    let continueActionTitle: String
    let onAllow: () -> Void
    let onContinueWithoutContacts: (() -> Void)?
    let onWhyWeAsk: () -> Void
    var accessibilityEffects = OnboardingAccessibilityEffects.live

    public init(showsPermissionAction: Bool = true,
                isBusy: Bool = false,
                statusMessage: String? = nil,
                canContinueWithoutContacts: Bool = false,
                continueActionTitle: String = "Continue without contacts",
                onAllow: @escaping () -> Void = {},
                onContinueWithoutContacts: (() -> Void)? = nil,
                onWhyWeAsk: @escaping () -> Void = {}) {
        self.showsPermissionAction = showsPermissionAction
        self.isBusy = isBusy
        self.statusMessage = statusMessage
        self.canContinueWithoutContacts = canContinueWithoutContacts
        self.continueActionTitle = continueActionTitle
        self.onAllow = onAllow
        self.onContinueWithoutContacts = onContinueWithoutContacts
        self.onWhyWeAsk = onWhyWeAsk
    }

    public var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    wordmarkHeader
                        .padding(.top, proxy.safeAreaInsets.top + 24)

                    avatarCluster
                        .padding(.top, 40)
                        .padding(.bottom, 40)

                    pitch

                    permissionBullets
                        .padding(.top, 24)
                        .padding(.horizontal, 24)

                    if showsPermissionAction {
                        allowButton
                            .padding(.top, 20)
                            .padding(.horizontal, 24)
                    }

                    if let statusMessage {
                        Text(statusMessage)
                            .font(.footnote)
                            .foregroundStyle(FondestDS.muted)
                            .multilineTextAlignment(.center)
                            .padding(.top, 12)
                            .padding(.horizontal, 28)
                            .accessibilityIdentifier("onboarding.status")
                    }

                    if canContinueWithoutContacts, let onContinueWithoutContacts {
                        Button(continueActionTitle, action: onContinueWithoutContacts)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(FondestDS.accentInk)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                            .padding(.top, 4)
                            .disabled(isBusy)
                            .accessibilityFocused(
                                $focusedRecoveryAction,
                                equals: .continueWithoutContacts
                            )
                            .accessibilityIdentifier("onboarding.continue-without-contacts")
                    }

                    Button("Why we ask · read the proofs", action: onWhyWeAsk)
                        .font(.subheadline.weight(.medium))
                        // Sibling to the "Allow contacts access" CTA above —
                        // body-sized tappable text, so `accentInk` for AA
                        // against the light background.
                        .foregroundStyle(FondestDS.accentInk)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                        .padding(.top, 4)
                        .disabled(isBusy)
                        .accessibilityIdentifier("onboarding.why-we-ask")

                    Color.clear.frame(height: 40)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .background(FondestDS.background.ignoresSafeArea())
        .accessibilityIdentifier("screen.onboarding")
        .onChange(of: statusMessage, initial: true) { _, message in
            statusEffectGeneration &+= 1
            let effectGeneration = statusEffectGeneration
            guard let message else {
                focusedRecoveryAction = nil
                return
            }
            let recoveryAction: RecoveryAction = canContinueWithoutContacts
                ? .continueWithoutContacts
                : .allowContacts
            let effects = accessibilityEffects
            Task { @MainActor in
                await effects.yieldControl()
                guard statusEffectGeneration == effectGeneration else { return }
                effects.announce(message)
                await effects.yieldControl()
                guard statusEffectGeneration == effectGeneration else { return }
                focusedRecoveryAction = recoveryAction
                effects.didFocusRecovery()
            }
        }
    }

    private var wordmarkHeader: some View {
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
    }

    private var avatarCluster: some View {
        HStack(spacing: -14) {
            ForEach(
                ["Padmé Amidala", "Luke Skywalker", "Leia Organa", "Din Djarin", "Ahsoka Tano"],
                id: \.self
            ) { name in
                Avatar(name: name, size: 64)
                    .overlay(Circle().stroke(FondestDS.background, lineWidth: 3))
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityHidden(true)
    }

    private var pitch: some View {
        VStack(spacing: 12) {
            Text("Next, we'll read your contacts.")
                .font(FondestFont.serifItalic(.title))
                .foregroundStyle(FondestDS.ink)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            Text(
                "Names, phone numbers, email addresses, birthdays and other dates, and the "
                + "Contacts identifier used to resume imports without duplicates. Nothing "
                + "else is read. It stays on this phone and is never sent anywhere."
            )
            .font(.subheadline)
            .foregroundStyle(FondestDS.muted)
            .multilineTextAlignment(.center)
            .lineSpacing(3)
            .padding(.horizontal, 28)
        }
    }

    private var permissionBullets: some View {
        VStack(spacing: 0) {
            bullet(title: "Read contacts",
                   body: "Used for the first import. Contacts change only when you edit a contact and tap Save.")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(FondestDS.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(FondestDS.hair, lineWidth: 0.5)
        )
    }

    private func bullet(title: String, body: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Circle()
                .fill(FondestDS.accent)
                .frame(width: 7, height: 7)
                .padding(.top, 7)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(FondestDS.ink)
                Text(body)
                    .font(.footnote)
                    .foregroundStyle(FondestDS.muted)
                    .lineSpacing(2)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 8)
    }

    private var allowButton: some View {
        Button(action: onAllow) {
            Text(isBusy ? "Importing contacts…" : "Allow contacts access")
                .font(.headline)
                .foregroundStyle(FondestDS.background)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                // `minHeight`, not a fixed `height` (staged review round 11,
                // `.textClipped` audit finding): `.headline` scales with
                // Dynamic Type same as any other system font, and at
                // `accessibility5` "Allow contacts access" needs two lines —
                // a fixed 54pt height clipped the second one instead of
                // growing to fit it. `minHeight: 54` keeps the same tap
                // target at every other size while letting this one grow.
                .frame(minHeight: 54)
                .padding(.vertical, 8)
                // Background-on-`accentInk` passes AA in both color schemes.
                .background(FondestDS.accentInk, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isBusy)
        .accessibilityFocused($focusedRecoveryAction, equals: .allowContacts)
        .accessibilityHint(
            isBusy
                ? "Importing the contacts you selected."
                : "Opens the system Contacts permission prompt."
        )
        .accessibilityIdentifier("onboarding.allow-contacts")
    }
}

struct OnboardingAccessibilityEffects {
    let announce: @MainActor (String) -> Void
    let didFocusRecovery: @MainActor () -> Void
    let yieldControl: @MainActor () async -> Void

    init(
        announce: @escaping @MainActor (String) -> Void,
        didFocusRecovery: @escaping @MainActor () -> Void,
        yieldControl: @escaping @MainActor () async -> Void = { await Task.yield() }
    ) {
        self.announce = announce
        self.didFocusRecovery = didFocusRecovery
        self.yieldControl = yieldControl
    }

    static let live = OnboardingAccessibilityEffects(
        announce: { AccessibilityNotification.Announcement($0).post() },
        didFocusRecovery: {}
    )
}
