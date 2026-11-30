# Regards iOS — accessibility rules

The app must be fully usable by someone who relies on VoiceOver, larger text,
reduced motion, or high-contrast modes. This is a **release-blocking** concern,
not a polish-phase one.

As of 2026-08-02 the one-run automated audit runs after merges to `main`. The
five-run sweep runs nightly and on demand before release; neither runs on pull
requests (ARCHITECTURE.md §10 has the reasoning). On a pull request the gates
are the staged accessibility review (`pr-accessibility`) and the focused
regressions for the changed flow; the broad audits gate the release. The
manual VoiceOver smoke goes to the pre-release device pass instead (owner
ruling, 2026-10-28). Before cutting
a release, run the five-run sweep with `workflow_dispatch` on `Audit stress`
and require it green. UI pull requests run focused regressions for their
affected flows because a regression now surfaces on `main`. Repeated local
sweeps are reserved for investigating a reproduced flake or an explicitly
requested release candidate.

Keep this file up to date. Every new screen gets a line in the *screens
audited* table.

## Standing rules (every UI change)

1. **Automated audit.** `XCUIApplication.performAccessibilityAudit()` runs in
   `RegardsAccessibilityTests`: once after merges to `main`, five times nightly,
   and five times by manual dispatch before release. The enabled structural
   categories catch missing descriptions, elements trapped from VoiceOver
   focus, and incorrect traits. The sensory categories remain carved out below.
   A failing sweep blocks release and must be repaired before the next
   TestFlight build.
2. **VoiceOver label completeness.** Every interactive element has an
   `.accessibilityLabel`. Decorative glyphs (channel icons inside labeled rows)
   are `.accessibilityHidden(true)` so they don't pollute the rotor. Compound
   rows collapse into **one** accessibility element with a natural-language
   label and a meaningful hint.
3. **Dynamic Type through `accessibility5`.** System fonts scale automatically;
   custom sizes use `@ScaledMetric`. Layouts use `ViewThatFits` or stacked
   variants at the largest sizes so text never clips or truncates mid-word.
4. **Color contrast verified in code.** `ColorContrastTests` (lands in PR2)
   asserts every foreground/background pair the design system exposes meets
   WCAG AA (≥4.5:1 for body text, ≥3:1 for large text and icons). Palette
   tweaks that drop a pair below threshold fail CI before they ever land in a
   screen.
5. **Reduce Motion honored.** All transitions respect
   `@Environment(\.accessibilityReduceMotion)`. No parallax, no spring bounces,
   no auto-advancing carousels. Contact-row matched zoom transitions are
   explicitly replaced by the standard navigation push when Reduce Motion is
   enabled.
6. **High-contrast + Differentiate Without Color tested.** Snapshot tests
   (PR3) cover `colorSchemeContrast = .increased` and
   `accessibilityDifferentiateWithoutColor = true`. Information conveyed by
   color (e.g., priority tiers) has a non-color indicator too.
7. **Touch targets ≥ 44×44pt.** Enforced by the audit plus a design-system
   `MinTapArea` modifier on anything interactive.
8. **Keyboard / Switch Control / Voice Control.** Focus order follows reading
   order; use `.accessibilitySortPriority` only when the default is wrong.
   Every tappable view responds to the default accessibility action.
9. **VoiceOver manual smoke in the pre-release device pass.** See
   [`accessibility-smoke.md`](accessibility-smoke.md). A PR that changes UI adds
   its steps to `TESTFLIGHT_PLAN.md`'s "Pre-release device pass", or names a
   section of `accessibility-smoke.md` in place of copying them, as long as the
   entry has its own Result line. The smoke is not a merge gate (owner ruling,
   2026-10-28). On a PR the gates are the `pr-accessibility` review and the
   focused regressions; the broad automated audits gate the release.
10. **Documentation.** Every new screen gets a row in the table below.

## Labels mirror visible content

Standing principle, staged review round 11: a control's spoken
`accessibilityLabel` matches what's visually on screen, unless it's
absolutely necessary that it doesn't. A departure needs a written reason at
its site — not a silent choice a later reader has to reverse-engineer or
"fix" back toward strict mirroring.

Current departures, each written up where it lives:

1. **Channel glyph, resolved rather than departing (round 12).** Overdue and
   Upcoming's trailing `ChannelGlyph` used to be its own accessible element —
   a channel pill labeled "WhatsApp, unavailable", "Signal, unavailable", …
   even though round 11 had already collapsed its *visual* symbol to one of
   three shared SF Symbols by action type, a real departure recorded here
   for several rounds: a VoiceOver user could tell channels apart that a
   sighted user, looking at the same shared bubble/phone/camera glyph,
   couldn't. Round 12 (`ARCHITECTURE.md` R52) removed the departure rather
   than writing it up again: `ChannelGlyph` is purely decorative now, folded
   into the row's single `.accessibilityElement(children: .ignore)` label
   (`OverdueRow`/`UpcomingRow`, same two files), which — like the glyph
   itself — doesn't name the channel either. Both modalities are equally
   uninformed about *which* channel until the row is activated, at which
   point the channel is opened, or a failure alert names it, for everyone,
   sighted and VoiceOver alike. Visible
   and spoken content match exactly again, with no exception to write down.
2. **Caught up / Snooze icon buttons, now swipe actions (round 12).**
   Overdue's Caught up / Snooze and Upcoming's Caught up moved off the row
   entirely, from custom icon-only `Button`s to native `List`/
   `.swipeActions` (`ARCHITECTURE.md` R52) — same two files. The departure
   itself is unchanged in shape, just in mechanism: revealed, a swipe action
   shows a short visible label ("Caught up", "Snooze") that the spoken label
   ("Mark <name> caught up", "Snooze <name> 1 week") still says more than,
   since the contact's name distinguishes rows the way the standing rule
   above requires. Confirmed by test (`ScreensAccessibilityTests
   +RowActions.swift`'s `testOverdueRowActionsAreWiredAndLabeled` /
   `testUpcomingRowActionIsWiredAndLabeled`), with a caveat worth stating
   plainly: XCUITest has no public API to enumerate the VoiceOver rotor's
   "Actions" the way a person would — those tests reveal the swipe actions
   by gesture (the same `UISwipeActionsConfiguration` buttons the rotor also
   exposes) and assert on the result, which proves the buttons exist,
   are correctly labeled, and are activatable, but doesn't simulate the
   rotor picker itself.

Read together, the rule in practice is: mirror the information when there's
visible information to mirror, and name the action when the control is an
unlabelled icon.

## Contrast-pair registry

`RegardsPalette` is the single source of truth for rendered design-system
colors and their sRGB contrast inputs. The asset catalog retains only colors
used by system-owned surfaces (`AccentColor` and `LaunchBackground`).

| Foreground | Background | Ratio (light) | Ratio (dark) | Required | OK |
|---|---|---|---|---|---|
| Ink | Background | ~13.5:1 | ~15.2:1 | 4.5:1 | ✅ |
| Muted | Background | ~5.6:1 | ~5.8:1 | 4.5:1 | ✅ |
| Muted | Hair Soft | ~4.7:1 | ~6.0:1 | 4.5:1 | ✅ |
| Accent Ink | Accent Soft | ~6.9:1 | ~6.6:1 | 4.5:1 | ✅ |
| Accent Ink | Background | ~7.8:1 | ~8.6:1 | 4.5:1 | ✅ |
| Background | Accent Ink | ~7.8:1 | ~8.6:1 | 4.5:1 | ✅ |
| White | AccentColor | ~3.4:1 | ~3.1:1 | 3:1 (large/icon) | ✅ |
| Danger | Background | 4.79:1 | 5.69:1 | 4.5:1 | ✅ |
| Danger | Surface | 5.08:1 | 5.15:1 | 4.5:1 | ✅ |
| Muted | Surface | 5.86:1 | 6.54:1 | 4.5:1 | ✅ |
| Accent Ink | Surface | 8.26:1 | 7.81:1 | 4.5:1 | ✅ |

PR2 adds `ColorContrastTests` so these ratios are asserted automatically; the
table becomes the human-readable mirror of the test data.

**PR1 validation.** The initial Muted value derived from the JSX mock
(`oklch(0.52 …)`) computed to ~3.9:1 vs Background in sRGB. The launch-screen
accessibility audit caught this on first run and the value was darkened to
`#6B6359` (light) to pass ≥4.5:1. Keep the next palette edit honest —
`performAccessibilityAudit()` will catch regressions, but the contrast-pair
test in PR2 will catch them *before* they ship.

## Screens audited

The gate is `ScreensAccessibilityTests.structuralAuditCategories`
(`elementDetection + sufficientElementDescription + trait + hitRegion`).
Sensory findings are documented below under *Sensory-audit carve-outs*.

`ChannelMetadata.helpText` is not rendered by the current Phase 0 shell.
When the channel form begins consuming it, that PR must include the text in its
screen-level VoiceOver smoke and automated audit coverage.

| Screen | PR | Notes |
|---|---|---|
| Launch / root placeholder | PR1 (`9501d57`) | One-view smoke — superseded by the Overdue landing check in PR3. |
| Launch failure | TF-02 / PR20 | Triggered by a production database-open failure; audits `launch.failure` and verifies “Try Again” recovers into onboarding. |
| Overdue (landing after splash) | PR3 / TF-01 | Default tab after splash; native large title and iOS 26 route-control glass. TF-05 removed the digest-time row and the footer sentence. The lead reads "Send your regards". After the rows, a footer reads "Next reminder: <day, time>" for the earliest pending cadence slot among the listed contacts (`overdue.next-reminder`, TF-07g, R11), and is absent when there is none. |
| Upcoming | PR3 / TF-01 | Native large title and modern empty state. |
| All Contacts | PR3 / TF-01; corruption banner TF-03 / PR21 | Search-role destination on iOS 18+; embedded search fallback on iOS 17. R50: when `fetchAllWithDiagnostics()` reports one or more undecodable rows, a conditional banner (`contacts.corruption-banner`, `.accessibilityElement(children: .combine)`, icon `.accessibilityHidden(true)`) renders above the list with a combined label equal to the visible "N contact(s) couldn't be read and need attention." message. Label composition (including pluralization) is covered by the plain-unit `AllContactsCorruptionAnnouncementTests`/`AllContactsViewModelTests.corruptionMessagePluralizesForMultipleRows`; the banner's real on-screen accessibility tree — reachable via the `REGARDS_UI_TEST_SEED_CORRUPT_ROW` launch-environment fixture — is proven by the XCUITest `ScreensAccessibilityTests.testContactsCorruptionBannerPassesAudit`, which runs where assistive technology is genuinely active — an in-process unit-level UIKit tree walk can't reproduce that on headless CI, so this PR dropped the earlier in-process version of this test rather than keep a check that only passed locally. Manual VoiceOver smoke for this state is outstanding — see `accessibility-smoke.md`. A contact without a workable cadence shows no cadence segment (`allContactsRowOmitsTheSegmentWithoutAWorkableCadence`). TF-10: a card whose merged group has another active card shows a "merged" tag next to the name, and the row reads "<name>, merged, …" (`testMergedContactRowSaysMerged`, `REGARDS_UI_TEST_MERGED_FIXTURE`). |
| Settings | PR3 / TF-06 | Notifications row in 3 states, one per permission status (`SettingsScreen.swift`). Not determined: the button "Turn on notifications" raises the system prompt once. Denied: the button "Notifications off. Open iOS Settings" opens the app's notification settings in iOS Settings. Authorized: "Notifications on" is status text with no button trait. VoiceOver announces "Notifications on" or "Notifications off" when a known status changes to authorized or denied. A failed permission request shows "Couldn't ask for notification permission. Try again." under the card (`settings.notifications.error`), and VoiceOver announces the same text. The line clears on the next successful request or a real status change. While Settings is on screen, VoiceOver focus moves to the new status when the permission state changes. Audit tests in `ScreensAccessibilityTests+Notifications.swift`: `testSettingsNotificationsNotDeterminedPassesAudit`, `testSettingsNotificationsDeniedOffersIOSSettings` (taps the row and checks that iOS Settings comes to the foreground), `testSettingsNotificationsAuthorizedIsStatusOnly`, `testSettingsNotificationsPassesAuditAtAccessibility5`, `testSettingsNotificationRequestFailureShowsErrorLine`, `testSettingsNotificationRequestFailurePassesAuditAtAccessibility5`, and `testSettingsWithoutNotificationSeamHasNoNotificationsRow` (a launch with no notification seam has no Notifications section). Manual check: `accessibility-smoke.md`, Settings notifications. The row copy describes the permission only until TF-07 schedules reminders (owner ruling 4, [rulings comment](https://github.com/consideratesoftware/RegardsMobileApp/pull/62#issuecomment-6138950217)). |
| Settings: Contacts access (`ContactsAccessRow.swift`, People card) | TF-11 / PR29 slice 4 | One row with one state per status. Not determined: labelled "Allow Contacts access", with the hint "iOS will ask whether Regards can read your contacts." Activating it requests access, then reconciles. Denied: the button reads "Open iOS Settings" over "Contacts access is off for Regards.", labelled "Contacts access off. Open iOS Settings". It opens iOS Settings, and the foreground reconcile imports on return. Authorized: "Contacts access on" with "Regards can read your contacts." as status text, no button. Limited: "Contacts access limited" with "Regards can read only the contacts you shared.", no button. Restricted: "Contacts access restricted" with "Contacts access is restricted on this iPhone.", no button, because iOS Settings cannot lift a restriction. A failed request shows "Couldn't ask for Contacts access. Try again." under the row (`settings.contacts-access.error`). A change to the status is announced by state name ("Contacts access on", "Contacts access limited", "Contacts access off", "Contacts access restricted"). The first read is silent. Identifier: `settings.contacts-access`. Audits: `testSettingsContactsDeniedOffersIOSSettings`, `testSettingsContactsAuthorizedIsStatusOnly`, `testSettingsContactsPassesAuditAtAccessibility5`, and `testSettingsWithoutContactsSourceHasNoContactsRow` (`ScreensAccessibilityTests+ContactsAccess.swift`). The restricted, limited, and not-determined shapes are pinned in `SettingsContactsRowTests` (unit). Device checks for all four shapes are in `accessibility-smoke.md`. |
| Settings: Calendar (`CalendarAccessRow.swift`, People card, under Contacts access) | TF-12 / PR30 | One row with one state per status; no stored on/off. Not determined: labelled "Add birthdays from Calendar" over "Reads birthdays from the calendars on this device. Contacts birthdays come first.", hint "iOS will ask to let this app read your calendars." Activating it requests access, then runs the foreground pass. While the request waits, the row is disabled, shows a spinner and has the value "Waiting". Denied or write-only: "Open iOS Settings" over "Calendar access is off. Birthdays come from Contacts only.", labelled "Calendar birthdays off. Open iOS Settings", hint "Opens this app's settings in iOS." Restricted: "Calendar access restricted" as status text. Full access: "Calendar birthdays on" with "Birthdays in your calendars become reminders. Contacts birthdays come first." as status text. A failed request shows "Couldn't ask for Calendar access. Try again." (`settings.calendar-access.error`). A status change is announced ("Calendar birthdays on", "Calendar birthdays off", "Calendar access restricted"); the first read is silent. Identifier: `settings.calendar-access`. Audits: `testSettingsCalendarNotAskedOffersOneLabelledButton`, `testSettingsCalendarDeniedOffersIOSSettings`, `testSettingsCalendarOnIsStatusOnly`, `testSettingsCalendarRestrictedIsStatusOnly`, `testSettingsCalendarPassesAuditAtAccessibility5`, `testSettingsWithoutCalendarSourceHasNoCalendarRow` (`ScreensAccessibilityTests+CalendarAccess.swift`). Unit: `CalendarAccessViewModelTests`. |
| Settings: Default channel (`DefaultChannelRow.swift`, Channels card) | TF-08 / PR26 slice 4 | A menu picker between People and Notifications. VoiceOver reads "Default channel, <current choice>" (`settings.default-channel`); the choices are Text, Call, FaceTime, WhatsApp, Signal and Email. The footer reads "Regards uses this for contacts whose channel came from their contact card." The row appears once the stored default is read. A failed change shows "Couldn't change the default channel. Try again." under the picker (`settings.default-channel.error`) and the picker returns to the stored default. Audit: `testSettingsDefaultChannelPickerChanges` (`ScreensAccessibilityTests+DefaultChannel.swift`). Unit: `DefaultChannelViewModelTests`. |
| Settings: Lifetime access and Support (`PurchaseSection.swift`) | TF-14 / PR32 slice 2 | First card in Settings, shown only when the launch has billing. A status line (`settings.lifetime-status`) reads "Free trial: N days left", "Free trial ended" or "Lifetime access unlocked". While not lifetime, "Unlock lifetime access" (`settings.unlock`, hint "Pay once. No subscription.") opens the paywall. "Restore purchases" (`settings.restore`) shows in every tier, lifetime included; its result line under the card (`settings.restore.message`) reads "Purchase restored.", "No purchase found for this Apple Account." or "Couldn't restore purchases. Try again.", and VoiceOver announces it. Once lifetime, a Support card lists 3 tips, each one button labelled "<name>, <price>" (`settings.tip.<product id>`); a bought tip is text "<name>. Thank you." with no button trait. The footnote reads "Tips are optional and unlock nothing." Audits: `testSettingsTrialShowsDaysLeftAndUnlock`, `testLifetimeSettingsShowsTipsAndNoRestore` (expects Restore in lifetime), `testTipJarPassesAudit`, `testNoBillingLaunchShowsNoPurchaseCard` (`ScreensAccessibilityTests+Paywall.swift`). Unit: `PurchaseViewModelTests`. |
| Paywall (`PaywallScreen.swift`, sheet from Settings → Unlock lifetime access) | TF-14 / PR32 slice 2 | Own `NavigationStack` (`screen.paywall`). Header "Unlock lifetime access", the status line (`paywall.status`), 3 lines of copy, the primary button "Unlock for <price>" (`paywall.unlock`, at least 44pt), "Restore Purchases" (`paywall.restore`) and the toolbar "Not now" (`paywall.not-now`). While the price loads the button reads "Loading price…" and is disabled. A failed load shows "Couldn't load the price from the App Store." (`paywall.load-failed`) and "Try Again" (`paywall.retry`). A buy or restore disables both buttons until it ends. Results are shown (`paywall.message`) and announced: pending reads "Your purchase is waiting for approval. It unlocks when it's approved.", failed reads "The purchase didn't finish. Try again.", cancelled says nothing. When the tier turns lifetime the sheet closes, after "Lifetime access unlocked. Thank you." is announced. Audits: `testPaywallPassesAudit`, `testPaywallPassesAuditAtAccessibility5`, `testPaywallPurchaseUnlocksAndDismisses`, `testPaywallPendingPurchaseShowsWaitingMessage`, `testPaywallPriceLoadFailureOffersRetry` (`ScreensAccessibilityTests+Paywall.swift`). |
| Trial-ended banner and locked controls (`TrialEndedBanner.swift`, `SettingsScreen.swift`, `EntitlementStore.swift`) | TF-14 / PR32 slice 3 | Only when the tier reads free. The banner sits above the tab view, so it never covers a row or a navigation bar, on a tab or on a pushed screen. It is one button (`trial-ended.banner`) labelled "Your free trial has ended. Reminders keep working. Unlock to make changes." with hint "Opens the unlock screen."; it opens the paywall. Reminder windows (`settings.reminder-windows`), Choose people (`settings.choose-starters`) and Default channel (`settings.default-channel`) keep their identifiers, become buttons labelled "<title>. Unlock to change." and open the paywall instead of their editor. Every other locked control stays visible, its label ends "Unlock to change." with hint "Opens the unlock screen.", and it opens the paywall: the Overdue and Upcoming swipe actions, Contact Detail's Caught up, Snooze, Log other and the 2 Change buttons, and Edit Contact's Save. Audits: `testTrialEndedBannerOnEveryTabOpensPaywall`, `testTrialEndedBannerPassesAuditAtAccessibility5`, `testLockedSettingsRowsOpenPaywall`, `testLifetimeShowsNoBanner` (`ScreensAccessibilityTests+Paywall.swift`), `testLockedOverdueCaughtUpOpensPaywall`, `testLockedContactDetailPassesAudit`, `testLockedCaughtUpUnlocksWithoutRelaunch` (`ScreensAccessibilityTests+SoftLock.swift`). |
| Settings: Choose people to keep in touch with (People card) | TF-11 / PR29 slice 2 | Replaces the inert Onboarding preview row. A navigation row with the subtitle "Pick up to 3, and how often.", which opens Starter contacts (next row). With Contacts access off, the picker's empty state reads "Regards can't see your contacts. Go back and turn on Contacts access to choose people." Under Limited access, the picker shows the same limited note as onboarding (`starter.limited-note`). A slow save that finishes after Back and reopening the picker can still pop the new copy (known gap, R65). Audits: `testSettingsChoosePeopleWithContactsOffExplainsAccessIsOff` and `testSettingsChoosePeopleWithContactsOffPassesAudit` (`ScreensAccessibilityTests+ContactsAccess.swift`). The Limited note render on this route is covered only by the pre-release device pass. Audits: `testSettingsChooseStartersPassesAudit`, `testSettingsChooseStartersPassesAuditAtAccessibility5` (`ScreensAccessibilityTests+Onboarding.swift`). |
| Contact Detail (via Contacts → row) | PR3 / TF-01 | Stable-ID destination with a fresh ViewModel per push. As of round 12 (`ARCHITECTURE.md` R52), this is the *only* route to Contact Detail — Overdue and Upcoming's rows no longer push there. TF-05 / PR23 adds a "Reminder window" row ("Default window" or "Custom window", with a Change button labelled "Change reminder window"). Snooze and the Reminder window row share one gate, `isCadenceEligible` (active, tracked, cadence of at least 1 day). An ineligible contact (archived, untracked, no cadence, or a 0-day cadence) shows neither. Change pushes a fresh override editor (see Reminder Windows below). Between Status and Reminder window, a "Next reminder" row ("Today, 6:30 pm", "Tomorrow, 9:00 am" or "Tue Dec 3, 9:00 am") shows the pending cadence slot and hides itself when that time passes (TF-07g, R11). A contact whose window has zero capacity shows "This window never opens, so catch-up reminders can't fire." under the Reminder window row (`contact-detail.window-never-opens`); its warning glyph is hidden from VoiceOver. The cadence card's muted "Change, unavailable" stub was removed by the TF-05 fast-follow (R11). Snooze is labelled "Snooze 1 week" on this screen (`contact-detail.snooze`). TF-10: a merged card shows the static text "Merged with A and B" under the priority (`contact-detail.merged-with`). Edit then opens the "Edit which card?" sheet (`EditCardChoiceSheet`), shaped like the Log other picker: one button per card with hint "Edits this card only.", and Cancel outside the `List` (`contact-detail.edit-card-cancel`). Test: `testMergedContactDetailPassesAudit` audits the screen and the sheet, cancels, then picks a card. |
| ~~Contact Detail (via Overdue → row)~~ — **removed, round 12** | PR5 (`ios/phase-0-a11y-tighten`) → removed TF-04/R52 | Overdue's row tap opens a channel-preview alert instead (see the new row below); it no longer pushes Contact Detail. The per-push-VM-factory regression this route used to guard moved to the Contacts route above (`ScreensAccessibilityTests.testContactsNavigationShowsDistinctContacts`, formerly `testOverdueNavigationShowsDistinctContacts`). Kept as a row, not deleted outright, so the removal itself stays a documented decision rather than a silent gap — see R52's own entry for the full reasoning. |
| ~~Contact Detail (via Upcoming → row)~~ — **removed, round 12** | PR5 → removed TF-04/R52 | Same removal, same replacement, Upcoming's row. |
| Overdue / Upcoming / Contact Detail channel failure alert (via row tap or Open) | TF-08 | Row tap and the Open button open the contact's channel and record it as caught up only after iOS reports the open worked. Any failure shows a native `.alert` with one OK button (same reasoning as Log other below): reachable, labelled dismissal on every OS version. Own audit + dismissal test per screen (`testOverdueChannelFailurePassesAuditAndDismisses`, `testUpcomingChannelFailurePassesAuditAndDismisses`, `ScreensAccessibilityTests+PresentedSurfaces.swift`), plus `testOverdueRowTapOpensChannelAndClearsRow` and `testContactDetailOpenChannelIsAButton`. Manual check: `accessibility-smoke.md`, Channel actions. |
| Edit Contact (via Contacts → Contact Detail → Edit) | TF-01 / GitHub PRs #23, #37; form TF-09 | A `Form` of text fields for first name, last name, phones and emails, each with a visible caption and a spoken label ("First name", "Phone, mobile"), plus Add phone, Add email and read-only notes. Save shows only while the form has a change. While it does, Cancel replaces Back and opens a Discard or Keep editing alert. While a save runs, Close replaces Cancel, with the hint "Your changes keep saving."; it leaves without an alert and the save finishes, so an escape route is always on screen. A save that fails after Close announces "Couldn't save your changes to Contacts." A save announces "Saved to Contacts." on Contact Detail. A failed save shows a banner, announces its text and keeps the typed text. A blank name is refused with "Add a first or last name.", also announced. While locked, Save reads "Save. Unlock to change." and opens the paywall; typing is kept and no save starts. Access off shows the copy with Open Settings, or Allow Contacts access when not determined, and no button when restricted. Tests: `testEditContactPassesAudit`, `testEditContactAccessOffPassesAudit`, `testEditContactFailedSaveKeepsTyping`, `testEditContactUnsavedChangesAsksBeforeLeaving`, `testEditContactCloseWhileSavingLeaves`, `testLockedEditContactSaveOpensPaywallAndKeepsTyping`. |
| Log other channel picker (`LogOtherChannelSheet`, via Contact Detail → Log other) | TF-04 / PR22 | Own `NavigationStack`, own title, own audit test (`testLogOtherChannelPickerPassesAudit`) — same rule (§10) and precedent (Edit Contact above, R16) as any other screen reached by a push/present, despite living in one file with its trigger. Replaced an earlier `confirmationDialog` that rendered as a translucent popover with no reachable Cancel control on the OS this shipped against; Cancel here is an ordinary full-width button in the sheet's own content, not a `.toolbar` item — a live accessibility-tree dump on the dedicated test simulator showed a toolbar Cancel never resolving hittable, and a second dump showed a Cancel placed as a trailing `List` row not existing in the tree at all (`List` only materializes rows near the visible viewport; a row after all 13 channels is never scrolled into view by anything in this flow). Reached via Contacts as of round 12 — its trigger (Contact Detail) no longer has an Overdue/Upcoming entry point either. |
| Preferred channel sheet (`ChannelChoiceSheet`, via Contact Detail → channel card Change) | TF-09 | Same shape as the Log other picker: own `NavigationStack` and title, Cancel as a full-width button outside the `List`. Options are "Use default (<channel>)", each default-choice channel the card can fill, and In person; the current one carries `.isSelected`, and the checkmark is hidden from VoiceOver. A pick announces "Preferred channel set to <channel>." or "Couldn't change the channel." without moving focus. Change is "Change preferred channel" and stacks below the channel at accessibility sizes. Tests: `testChannelChoiceSheetPassesAudit`, `testChoosingInPersonHidesTheOpenButton`, and the accessibility5 stacking check. |
| Reminder Windows (Settings → Reminder windows; per-contact override via Contact Detail → Reminder window → Change) | TF-05 / PR23 | One screen, two targets: the global window, or one contact's override. Day pills are Buttons labelled with the full day name and valued "allowed" or "not allowed", at least 44pt tall. Identifiers: `reminder-windows.horizon-7`, `reminder-windows.horizon-14`, `reminder-windows.horizon-30` (horizon choices), `reminder-windows.save` (toolbar Save), `reminder-windows.error` (inline message), `reminder-windows.use-default` ("Use default window", override mode only), and `contact-detail.window-change` (Change), `reminder-windows.add-range`, and `reminder-windows.quiet-toggle`. Spoken strings: "+ Add range" is labelled "Add range". It adds a one-hour range that starts at the latest range end, clamped to 23:59 (09:00 to 10:00 when no range exists). VoiceOver announces "Range N added, <start> to <end>", for example "Range 2 added, 10:00 PM to 11:00 PM". Remove announces "Range N removed. M range(s) left.", for example "Range 2 removed. 1 range left.". After Remove, focus moves to Add range (`reminder-windows.add-range`) before the announcement; if Add range is disabled, VoiceOver still lands on it and reads the hint. Add range is disabled when the latest end is already 23:59. Its hint gives that time in the locale's format ("11:59 PM" in en_US, "23:59" in a 24-hour locale): "The last range already ends at <time>, so there's no time left after it." The section header reads "Quiet hours". The toggle speaks "Quiet hours" and its off value when off, and "Never between, <start> to <end>" and its on value when on. Its visible text shows "Never between" and the window as "<start> → <end>". The toggle renders the same way in both modes. The morning-of caption and its hint both read "Birthdays and anniversaries, separate from cadence." (global only) In override mode, the note "Morning-of time and the Upcoming horizon follow the default window." appears. The footer reads "All times local · <zone name>. Daylight saving time is handled automatically." The day summary under the pills reads "No days selected.", "Weekdays only. Weekends are yours.", "Weekends only.", or "Any day."; any other set lists the selected day names. A refusal scrolls the error banner (`reminder-windows.error`) to the center of the screen, moves focus to it, then VoiceOver announces the message. Zero capacity, with quiet hours: "Quiet hours cover every allowed time, so no reminder could ever fire. Shorten the quiet hours or add a time range." An unchanged Save on a contact with no override closes without writing, and the contact stays on the default window. While a save runs, the form is one group, disabled and at 0.5 opacity, which dims the "Use default window" button with it. `reminder-windows.save` (same identifier) is disabled and reads "Saving…". With VoiceOver on, starting a save or "Use default window" announces "Saving" once; the end is spoken by the dismissal or the error banner. `ReminderWindowsScreenAnnouncementTests` pins it: `savingAnnouncesOnceWhenThePassStarts` and `successfulSaveAnnouncesOnlySaving`. `notRescheduledSaveAnnouncesTheSentence` expects `["Saving", <sentence>]`, so a save whose pass fails says Saving and then its sentence. A refusal does not announce Saving, and the end is not announced. If the write lands but the pass fails, the editor stays open and the banner (`reminder-windows.error`) reads "Saved, but reminders couldn't update. They'll refresh next time you open Regards.", with focus and announcement as for other refusals. Save retries; back leaves. After a failed reset, the contact follows the default window and the form shows it. If the default window couldn't be re-read, the form shows it as the editor last read it. Edits made before the reset are discarded. Save with no further edits reruns the pass and writes no override. Edits made after the reset save as a new override. Reschedule outcome tests: `ReminderWindowsViewModelRescheduleTests` (`globalSaveWhosePassFailsStaysOpenAndSaysSo`, `overrideSaveWhosePassFailsStaysOpenAndSaysSo`, `resetWhosePassFailsStaysOpenAndSaysSo`, `resetWhoseGlobalReadFailsStaysOpenAndSaysSo`, `saveAfterAFailedPassRetriesTheReschedule`, `saveReturnsTrueIffNoMessage`, `resetRefreshesTheDraftToTheGlobalWindow`, `passRunsWhileSaving`), `SchedulingPassTriggerTests` (`globalSaveWithFailingPassSaysRemindersDidNotUpdate`, `overrideSaveWithFailingPassSaysRemindersDidNotUpdate`, `overrideResetWithFailingPassSaysRemindersDidNotUpdate`), and `ReminderWindowsScreenAnnouncementTests` (`notRescheduledSaveAnnouncesTheSentence`). Pins: `saveAfterAFailedResetRetriesTheReschedule` (variants `passFails` and `globalReadFails`), `failedRetryAfterAResetStaysOwed`, `savingCueShowsWhileThePassRuns`, `saveAfterEditThenFailedReadResetStoresNoOverride`, `failedReadResetShowsTheDefaultWindow`, `editAfterFailedReadResetSavesAnOverrideFromTheDefault`, and `saveAfterFailedSaveWritesTheNewerEdits`, all in `ReminderWindowsViewModelRescheduleTests`. Audit and behavior tests: `testReminderWindowsPassesAudit` (global), `testContactWindowOverrideEditorPassesAudit` (override), `testReminderWindowPickerStoresTheEditedTime`, `testEachChangeStartsFromTheStoredWindow`, `testReminderWindowsEditorAtAccessibility5`, `testContactWindowOverrideEditorAtAccessibility5`, and `testRefusalBannerIsHittableWhenScrolledAway`. |
| Merge Duplicates | PR3 / TF-01; TF-10 | Reached via Settings → Find duplicate contacts; candidate choices survive a tab-root round trip. TF-10: Merge reads "Merge A and B" (hint "Virtual merge only. Your address book isn't changed."), Skip reads "Skip A and B" (hint "Hides this suggestion. It won't come back."), and the Merged section's Unmerge reads "Unmerge A and B". Each tile's label adds the card's cadence or "Not tracked". While locked each control uses the locked label and hint. The Link two contacts sheet (`LinkContactsSheet`) has a search field, rows that carry the selected trait, and Link disabled until 2 cards are picked. Each of Merge, Skip, Unmerge and Link has a 44pt hit area. Tests: `testMergeDuplicatesSuggestionPassesAudit`, `testMergeThenUnmergeRoundTrip` (audits the Merged section), `testSkipRemovesTheSuggestion`, `testLinkContactsSheetPassesAudit`. |
| Transparency | PR3; TF-15 | Reached via Settings → Transparency. The 3 "Audit yourself" rows are buttons, at least 44 pt tall, labelled "Read the source" (`transparency.source`), "Rebuild the binary" (`transparency.build`) and "Read the network check" (`transparency.network-check`), each with the hint "Opens in Safari." Audits: `testTransparencyPassesAudit`, `testTransparencyOpenRowsAreButtons` (`ScreensAccessibilityTests+Links.swift`); no test taps them, because a tap leaves the app. |
| Settings: Your data (`SettingsDataSection.swift`) | TF-15 | A card above Privacy, in every tier and never locked. "Export my data" (`settings.export-data`, hint "Opens the share sheet with a JSON file. Save to Files is one choice.") opens the system share sheet; while the file is written it reads "Preparing…" with the value "Preparing". "Delete everything" (`settings.delete-everything`, danger ink, hint "Asks first, then removes all data in this app. Contacts and Calendar stay as they are.") opens the alert "Delete everything?" with a destructive "Delete everything" and "Cancel". While it runs the row reads "Deleting…", valued "Deleting", and is disabled. Success announces "All data deleted." and returns to the first setup screen. A failure shows an alert, "Couldn't delete your data. Nothing was removed. Try again." or "Couldn't create the export. Try again.", with OK. The DEBUG mock launch has no Delete everything. Tests in `ScreensAccessibilityTests+DataControls.swift`: `testSettingsDataRowsAudit`, `testDeleteEverythingReturnsToOnboarding`, `testDeleteCancelKeepsSettings`, `testLockedSettingsKeepsExportAndDelete` (an ended trial keeps both rows plain buttons) and `testExportOpensTheShareSheet`. |
| Settings: About (`SettingsAboutSection.swift`) | TF-15 | The last card in Settings, in every tier. "Behind the App" (`settings.behind-the-app`, hint "Opens in Safari.") opens the journal. "Contact support" (`settings.contact-support`, hint "Opens a new email.") shows only once a support address is set; if iOS can't open the email, an alert "Couldn't open Mail" gives the address. No address is set yet, so the row is hidden. Audit: `testSettingsAboutRowsWithoutSupportAddress` (`ScreensAccessibilityTests+Links.swift`). Unit: `SupportMailTests`. |
| Onboarding: concept (`OnboardingConceptScreen.swift`) | TF-11 / PR29 slice 3 | First screen on a fresh install. Heading "Who have you been meaning to call?", then the "Get started" button, which moves to the Contacts step without asking for Contacts access. Audits: `testOnboardingConceptPassesAudit`, `testOnboardingConceptPassesAuditAtAccessibility5`, `testOnboardingGetStartedShowsContactsPrePrompt` (`ScreensAccessibilityTests+Onboarding.swift`). VoiceOver reads the tagline in natural case, "Keep your people in your regards". |
| Onboarding: Contacts step (`OnboardingScreen.swift`) | PR3 / TF-02; TF-11 / PR29 slice 3 | The Contacts pre-prompt and import. VoiceOver reads the tagline in natural case, "Keep your people in your regards". The primary button reads "Allow contacts access", and "Importing contacts…" while busy. A successful import moves to the starter step, not to the tabs. "Continue without contacts" completes onboarding and skips the starter step. After a failed completion save, the same button reads "Finish setup", and the status line reads "Contacts were imported, but Regards couldn't finish setup. Tap Finish setup to try again." Audits: `testOnboardingPassesAudit` (reaches the pre-prompt through the first-launch fixture, since the Settings preview is gone), `testFirstLaunchPermissionDenialPassesAuditAndCanBrowse`, `testFirstLaunchImportFailurePassesAuditAndRetryCompletes`, `testFirstLaunchImportFailureCanBrowseWithoutContacts` (`LaunchAccessibilityTests.swift`). TF-02 audited the fresh flow at `accessibility5` before import. |
| Onboarding: starter step (`StarterContactsScreen.swift`, Skip on) | TF-11 / PR29 slice 3 | The Starter contacts screen (next row) with "Skip for now" (`starter.skip`). Done completes onboarding once every pick is saved. Under limited access a note (`starter.limited-note`) says Regards can see only the contacts the user shared, and where to share more. The note is text only. Audits: `testOnboardingStarterPassesAudit`, `testOnboardingStarterPassesAuditAtAccessibility5`, `testOnboardingStarterOffersSkipAndDisablesDoneUntilPicked`, `testOnboardingStarterSkipRevealsTabsAndTracksNoOne` (`ScreensAccessibilityTests+Onboarding.swift`). The limited path is pinned in `AppLaunchCoordinatorOnboardingFlowTests` (unit). How VoiceOver reads the note is a device check. |
| Onboarding: notification step (`OnboardingNotificationsScreen.swift`) | TF-11 / PR29 slice 5 | Shown after starter Done or Skip when at least 1 contact is tracked and notification permission is undecided. The heading "Want a nudge when it's time?" is a header. The message (`onboarding.notifications-message`) names the starters: "Regards can remind you when it's time to get in touch with Leia Organa." The second line reads "You choose when reminders can arrive in Settings. You can turn them off any time in iOS Settings." "Turn on notifications" (`onboarding.notifications-turn-on`, hint "iOS will ask whether Regards can send notifications.") and "Not now" (`onboarding.notifications-not-now`) are at least 44pt tall. The first tap disables both, and both end onboarding. The screen is a ScrollView, so it works at accessibility5. Screen id `screen.onboarding-notifications`. Audits: `testOnboardingNotificationStepPassesAudit`, `testOnboardingNotificationStepPassesAuditAtAccessibility5`, `testOnboardingNotificationStepNamesTheStarterAndHasTwoLabelledButtons`, `testOnboardingNotificationTurnOnReachesTabsAndSettingsSaysOn`, `testOnboardingNotificationDenialReachesTabsAndSettingsOffersIOSSettings`, `testOnboardingNotificationNotNowReachesTabsAndSettingsOffersTurnOn`, `testOnboardingStarterSkipWithNoPickSkipsTheNotificationStep` (`ScreensAccessibilityTests+NotificationStep.swift`). How VoiceOver reads the step is a device check. |
| Onboarding: Calendar step (`OnboardingCalendarScreen.swift`) | TF-12 / PR30 | Shown last, after the starter or notification step, when Calendar permission is undecided. Heading "Birthdays from Calendar?", then the Settings row's copy. "Add birthdays from Calendar" (`onboarding.calendar-allow`, hint "iOS will ask to let this app read your calendars.") and "Not now" (`onboarding.calendar-not-now`), both at least 44pt. Both answers finish onboarding. Screen id `screen.onboarding-calendar`. Audits: `testOnboardingCalendarStepPassesAudit`, `testOnboardingCalendarStepPassesAuditAtAccessibility5` (`ScreensAccessibilityTests+CalendarAccess.swift`). Unit: `AppLaunchCoordinatorCalendarStepTests`. |
| Starter contacts (`StarterContactsScreen.swift`, from Settings → Choose people to keep in touch with) | TF-11 / PR29 slice 2 | Title "Who do you want to keep in touch with?" with "pick up to 3 to start." (lowercase, as shipped) Count "N of 3 picked" (`starter.count`). Search field "Search contacts". Each contact is one button (`starter.contact.<name>`): the name is the label, the importer's channel is the value, and the selected trait shows when picked. A picked contact has a cadence menu labelled "How often for <name>" (`starter.cadence.<name>`): Weekly, Every 2 weeks, Monthly, Quarterly. Done (`starter.done`) reads "Saving…" while a save writes, and is disabled until there is something to save. A refused fourth pick shows and announces "You can pick up to 3 people. Remove one to choose someone else." (`starter.message`). When a save will write, VoiceOver hears "Saving" once as the save starts. It is not announced on Skip or on a save with nothing to write. Save announces "Saved. No one is picked.", "Saved. Keeping in touch with 1 person.", or "Saved. Keeping in touch with N people." If a pick was archived during Save, the message names that person after the saved count, for example "Saved. Keeping in touch with 1 person. Leia is no longer in your contacts." The owner approved this wording on 2026-10-29 (`ARCHITECTURE.md` §16, row 54). Load states: "Loading contacts"; "Unable to load contacts" with "Try Again" (`starter.retry`); "No contacts to choose from" with "Regards hasn't imported any contacts yet." (authorized with zero contacts). With Contacts access off, the empty state is "Regards can't see your contacts. Go back and turn on Contacts access to choose people." Audits: `testStarterPickerWithAPickedContactPassesAudit`, `testStarterPickerWithAPickedContactPassesAuditAtAccessibility5`, `testStarterPickerControlsAllHaveLabels`, `testStarterPickerDoneIsDisabledUntilSomethingIsPicked`, `testStarterPickerDoneTracksTheChosenContactAndReopensPicked`, `testStarterPickerDoneShowsTheCadenceInAllContacts`, `testStarterPickerBackWithoutDoneDoesNotSavePicks` (`ScreensAccessibilityTests+Onboarding.swift`), and `testStarterPickerContactRowIsASingleAccessibilityElement` (`ScreensAccessibilityTests+StarterRows.swift`). Unit: `StarterContactsViewModelTests`, `StarterContactsViewModelSaveTests`, `StarterContactsScreenAnnouncementTests` (`savingIsAnnouncedOnceWhenASaveWithWritesStarts`, `skipAndNoOpSaveAnnounceNothing`). |

**Notification actions (TF-06).** Caught up and Snooze 1 week, tapped on a delivered cadence notification, open the app and apply with no spoken confirmation, so VoiceOver users hear nothing about the result. Confirmation, and the live update of Overdue and Upcoming (R10), are TF-07's. The Snooze action's label is "Snooze 1 week" (owner ruling 5, [rulings comment](https://github.com/consideratesoftware/RegardsMobileApp/pull/62#issuecomment-6138950217)).

## Known system-UI audit interruption

Every automated finding defaults to an app finding. The iOS **Ready for Apple
Intelligence** notification can overlay the simulator during an audit. Run
`31334462438` attempt 2 captured "Potentially inaccessible text" against that
banner; its xcresult screenshot and failure attachment identified the targeted
element inside the iOS notification rather than the Regards hierarchy.

A second instance recurred on the accessibility-audit job in run `31346143276`,
flagging the same banner as "Potentially inaccessible text" inside
`LaunchAccessibilityTests.testProductionOpenFailurePassesAuditAndRetryRecovers()`.
Both artifacts were inspected, matching the first instance's proof bar: the
xcresult's failure identified the targeted element inside the iOS
notification, and `.claude/a11y-failure-screenshot.png` shows the banner
overlaying the app. A rerun on the identical commit `c873c648` passed with
every job green, matching the first instance and confirming runner noise
rather than a product regression.

Classify a future finding as system UI only when the failed xcresult identifies
the targeted element inside an operating-system banner or hierarchy and the
screenshot shows that overlay. Inspect both artifacts and rerun the exact
failed job. Without both proofs, or when an app-owned failure repeats under
§17, treat it as a product finding.

Both audit workflows (`ios-ci.yml`'s accessibility-audit job and
`audit-stress.yml`'s 15-job stress matrix of 5 runs by 3 shards) run
`scripts/prepare-audit-simulator.sh` before testing. Each audit and stress job runs it
in its own boot step. `macos-latest` jobs are fresh ephemeral VMs, so there is no
stale simulator state to clean between runs; what the script does instead is
resolve the pinned device to one exact UDID and pin every subsequent
`xcodebuild -destination` to it, normalize the status bar so a real runner glyph
can't become its own finding, and bound the boot with a timeout. None of that
suppresses the Apple Intelligence notification itself: what was checked is
`simctl help` for every relevant subcommand and Apple's `defaults`
documentation, and no CoreSimulator or `defaults` knob that disables the
notification turned up there. So this is not a guarantee against the intrusion
class above. In both audit workflows the test step builds after boot, so a few
minutes pass between boot and the first test; that is a timing variable, not a
mitigation. If a similar finding appears, the response is the same
rerun-and-triage procedure this section already describes.

**Former second precedent, now closed (TF-04, PR22) — kept as a worked
example of a plausible-looking system-UI classification that turned out to
be wrong.** An earlier version of `testLogOtherChannelPickerPassesAudit`
carried a `suppressKnownPopoverGlassBleedThrough` filter for `.elementDetection`
"Potentially inaccessible text" findings against Contact Detail's Log other
picker, then a `confirmationDialog`. The classification rested on source plus
screenshot (Xcode's `.elementDetection` audit never populates
`XCUIAccessibilityAuditIssue.element` for this message, so the xcresult/OS-hierarchy
proof this section otherwise requires wasn't obtainable): a
`confirmationDialog` with this many choices rendered as a translucent "glass"
popover whose system material let blurred Contact Detail content bleed
through specific rows, visible in a screenshot as text-shaped blur on the
FaceTime row. That reasoning was real, but it was answering the wrong
question — the popover rendering itself was the actual defect, not a
cosmetic audit false-positive to suppress around. `.presentationCompactAdaptation(.sheet)`,
added to force the standard action-sheet presentation instead, did not
change the popover rendering (confirmed live via an accessibility-tree
dump), and the popover's only dismissal — tap-outside a `PopoverDismissRegion`
— was unreachable by VoiceOver (device report: "I can't get the voiceover
to dismiss the picker"). `LogOtherChannelSheet` replaces the
`confirmationDialog` with a `.sheet` the app builds and controls outright,
with a real, labeled Cancel button; the suppression is gone because the
translucent popover material it existed for is gone. The lesson: a
suppressed audit finding needs the same scrutiny as a passing one — "this
looks like system chrome" is not the same claim as "this is not a real
defect."

**Third instance, round 12, unresolved — flagged rather than dismissed
either way.** Overdue and Upcoming's channel failure `.alert` (formerly the channel-preview alert)
(`ARCHITECTURE.md` R52) reproducibly triggers 3 `.elementDetection`
"Potentially inaccessible text" findings while open — confirmed
deterministic with a throwaway diagnostic run using
`performAccessibilityAudit`'s `issueHandler` closure: 0 issues with the
screen alone, 3 every time with the alert open, on both screens. Unlike
either instance above, `XCUIAccessibilityAuditIssue.element` is `nil` for
this exact message — confirmed directly against this issue, not assumed
from precedent — so neither the "traced into OS UI" proof the first
instance used nor the "traced into app UI" proof the second instance used
is available in either direction. Switching the alert from
`.alert(item:content:)` returning the older `Alert` struct to the modern
`isPresented:presenting:actions:message:` builder (a legitimate change on
its own merits) changed nothing, which weighs against the app's own alert
content being the cause without proving it — three text nodes (title,
message, dismiss button) is suggestive of the alert's own chrome, not
conclusive. `ScreensAccessibilityTests+PresentedSurfaces.swift`'s
`testOverdueChannelFailurePassesAuditAndDismisses` /
`testUpcomingChannelFailurePassesAuditAndDismisses` exclude
`.elementDetection` only (the other three structural categories still
gate) with the test's own doc comment cited at the call site. Resolve by a
real-device VoiceOver pass confirming the alert's title, message, and OK
button are each announced correctly (section "Channel actions (Overdue,
Upcoming and Contact Detail)" in `accessibility-smoke.md`, part of the pre-release device
pass), and record the result, pass or fail, on the Result line of that
section's entry in `TESTFLIGHT_PLAN.md`'s "Pre-release device pass" once that
entry is added (it does not exist yet; see `accessibility-smoke.md`). Then
update this entry with the outcome: keep the exclusion with the device result
cited, or fix the alert. Do not leave it open indefinitely.

## Sensory-audit carve-outs

The enabled automated audit set uses the **structural** categories
(`elementDetection`, `sufficientElementDescription`, `trait`, `hitRegion`) in
the one-run post-merge audit and the five-run nightly or pre-release sweep.
`hitRegion` joined in staged review round 11 — see *`textClipped` and
`hitRegion`, trialed round 11* below for why it stayed and `textClipped`
didn't. The remaining **sensory** categories — `contrast`, `dynamicType`,
`textClipped` — are not part of that release gate. The residual findings
after PR4's sweep fall into two buckets, both intentional:

### Bucket 1 — fixed

- **Contrast** on high-traffic pills / buttons / system chrome: swapped
  from `RegardsDS.accent` (~3.4–3.7:1 against white / translucent-white,
  below AA body) to `RegardsDS.accentInk` (~8:1). Applies to the tab-bar
  `.tint`, Transparency hero claim card, Merge Duplicates "Merge virtually"
  button, Reminder Windows active day pill, Onboarding "Allow contacts access"
  button, and every in-card nav-link text / toolbar "Edit" label.
- **Unwired actions**: Contact Detail's Caught up, Snooze, and Log other
  actions are wired (TF-04, R11): real, hittable controls, not muted text —
  Snooze through `SchedulingPass.snooze` (decision #36): the window-resolved write from TF-07c, whose floor is the tap time plus 7 calendar days, resolved into the contact's effective window.
  Overdue and Upcoming carry the same Caught up (and, for Overdue, Snooze)
  as real controls, as native `.swipeActions` since round 12 rather than
  per-row buttons (`ARCHITECTURE.md` R52). Contact Detail's "Open <Channel>" is a real button
  (`contact-detail.open-channel`, TF-08), hidden for in-person contacts. Overdue and Upcoming's own channel glyph is no longer
  a separate "unavailable" control at all (round 12) — it's decorative,
  folded into the row's label — and the row's tap opens the channel (TF-08).
- **Navigation**: Contacts row taps push Contact Detail via per-tab
  `NavigationPath`; the tab-root factory creates a fresh VM per push so
  tapping two different contacts in succession shows the right data. iOS 18
  matched zoom is disabled under Reduce Motion. Overdue and Upcoming row
  taps *used to* push Contact Detail the same way; round 12
  (`ARCHITECTURE.md` R52) replaced that with a channel-preview `.alert` on
  both screens instead — see the *Screens audited* table's now-removed
  "via Overdue/Upcoming → row" rows and the new channel-preview row that
  replaced them. Contacts is the only screen left where a row push, and the
  per-push VM factory it exercises, still applies.
- **Dynamic Type on screen content**: repeated two-branch container layouts in
  the Overdue / Upcoming selector, list rows, Contact Detail
  actions/interactions/cards, and Edit Contact fields use the shared
  adaptive-layout policy. Small per-control sizing choices remain inline. At
  `accessibility5`, labels, names, metadata, and CTA copy wrap without clipping
  or mid-word truncation while the standard-size layouts remain compact. Native
  navigation titles inherit the system's Dynamic Type behavior. An XCUI
  regression launches directly at `accessibility5` and verifies representative
  adaptive content occupies non-overlapping stacked frames.
- **Edit Contact field semantics**: each text field's spoken label names the
  field and, for a phone or email, its Contacts label ("Phone, mobile"). The
  visible caption above it is hidden from VoiceOver, so the label isn't read
  twice. The field reads its own value.
- **Contact Detail channel semantics**: the preferred-channel summary is one
  accessibility element and uses the shared typed value-speech policy, including
  natural email punctuation.

### Bucket 2 — design-intent trade-offs the audit flags

Each is a decorative-brand element or a caller-tuned sizing where
matching the audit's expectation would visibly break the design:

- **Dynamic Type on decorative primitives** — `Avatar` initials and
  `Wordmark` render at fixed sizes so they fit inside fixed-diameter
  circles / fixed-height nav bars at every Dynamic Type setting. Both
  are `.accessibilityHidden(true)`; the readable content is owned by
  each parent row's spoken label. Scaling broke visual bounds at
  accessibility tiers without unlocking the audit cleanly. `ChannelGlyph`
  used to be listed here too, but no longer belongs: staged review round
  11 moved it to `@ScaledMetric(relativeTo: .body)` (see its own doc
  comment) specifically because its previous fixed size never grew with
  Dynamic Type at all, unlike the row text it sits beside — it scales
  now, inside a caller-sized circle/pill that itself scales via
  `minWidth`/`minHeight: 44`.
- **Accent color on white cards** — a few low-traffic accent-colored
  stylistic elements (pitch card accent dots in Onboarding, decorative
  ring around inner-circle avatars, the accent checkmark badge in
  Transparency) keep the bright terracotta for brand consistency even
  though the audit's strict contrast check flags them at small sizes.
- **Transparency hero card copy wrapping** — the claim card intentionally
  uses small-font footnote copy on the accent-ink surface to keep the
  hero-line serif prominent; the audit flags that line at accessibility
  sizes, but it stays readable and wraps vertically before clipping.

A future sensory-audit tightening PR can revisit any of these if the
design evolves (e.g., a brighter accent-ink, a scaled brand mark, a
redesigned hero card) — but the gate stays at the structural set
until there's a design change to chase.

### `textClipped` and `hitRegion`, trialed round 11

Both had sat in the excluded sensory set "by association" with `contrast`
and `dynamicType`, with no individual justification of their own —
`textClipped` in particular is Apple's own detector for exactly the kind
of row-crowding truncation a device screenshot caught on Overdue
(`a58566e`, the bug this whole round started from). Staged review round 11
added both to `structuralAuditCategories` and ran the full
`RegardsAccessibilityTests` screen sweep against them to see what surfaced,
rather than assuming either belonged in or out.

**`hitRegion` stayed.** It found two real, now-fixed undersized targets:

- `EditContactScreen.field(_:)`'s read-only name/phone/email/address/date
  rows measured well under 44pt tall — confirmed directly via
  `XCUIElement.frame` in a throwaway diagnostic test, which read ~17pt
  regardless of the row's own `.padding` or an added `.frame(minHeight: 44)`.
- `LogOtherChannelSheet`'s Cancel button showed the identical pattern: an
  explicit `.frame(minHeight: 44)` that the audit still flagged.

Both traced to the same root cause: `.frame(minHeight:)` sets a view's
layout size, not its hit-testing/accessibility shape, and a plain-style
view (a `Button` with only text content, or an `.accessibilityElement
(children: .ignore)`-collapsed row) can fall back to its content's own
tight bounds for that shape instead of the frame around it. Neither site
had an explicit `.contentShape`, and adding `.contentShape(Rectangle())`
after the `.frame(minHeight: 44)` measurably fixed both — confirmed the
same way the bugs were found, not assumed.

Two real bugs, no noise anywhere else in the sweep: a clean addition, and
one worth keeping on unlike `textClipped` below. It now lives in the
enabled structural set alongside
`elementDetection`/`sufficientElementDescription`/`trait`.

**`textClipped` was tried and reverted.** It did catch one real bug:
`OnboardingScreen.allowButton` wrapped its label in a hardcoded
`.frame(height: 54)` with no `.lineLimit` override, and at `accessibility5`
"Allow contacts access" needs two lines to fit — the fixed height clipped
the second one outright, with no ellipsis or other indication anything was
missing. Fixed by switching to `.frame(minHeight: 54)`, the same pattern
the row controls elsewhere in this codebase already use for the same
reason.

Past that one fix, running it broadly across the whole sweep flagged
roughly half of every other screen tested, including Overdue and Contact
Detail at the plain **default** content size — no accessibility setting
involved. Both were checked against an actual XCTest screenshot of the
exact failing run rather than assumed innocent: Overdue showed "Leia
Organa," "Padmé Amidala," "Luke Skywalker," and "Lando Calrissian" all
rendering in full, and Contact Detail showed "Leia Organa," "Open
WhatsApp," "Caught up" / "Snooze 1 wk" (past run; the label is now "Snooze 1 week") / "Log other," "every 2 weeks,"
"3 weeks ago · Mar 27," and "9 days overdue" all fully legible — nothing
visibly clipped on either screen. The issue text on every one of these
findings was identical and is the tell: *"Text of this
SwiftUI.AccessibilityNode **may be** clipped at **larger** Dynamic Type
sizes"* — a predictive claim about a hypothetical larger size, not a report
about the size actually on screen. On this Xcode/iOS toolchain (Xcode
current at time of writing, iOS 26.5 simulator runtime), `textClipped`
behaves as a structural heuristic over the view hierarchy rather than an
as-rendered defect detector, and it fires on ordinary multi-element layouts
with no visible problem far more often than it finds a real one.

That signal-to-noise ratio is the reason it was reverted rather than kept
alongside `hitRegion`: a gate that fails on roughly half of unrelated
screens trains reviewers to stop reading its failures rather than to
investigate each one, which produces worse accessibility outcomes over
time than not gating on it automatically at all — the same lesson the
`suppressKnownPopoverGlassBleedThrough` precedent earlier in this file
already drew about scrutinizing a suppression as hard as a pass.

**Recommended use going forward**: as a targeted, temporary diagnostic —
add `.textClipped` to a specific test's audit call (or a throwaway one)
when investigating a *specific* reported layout complaint, read the
findings against a real screenshot at the size that was actually reported,
fix or dismiss with evidence, then remove it again. That is exactly how it
was used to confirm the original Overdue row-crowding bug this round
started from, and it is the shape of usage this category is suited to on
this toolchain — not a standing, always-on gate.

## XCUITest cannot drive swipe actions at accessibility5

The swipe redesign's row actions (swipe right = Caught up, swipe left =
Snooze) are covered end to end at default text size by
`testOverdueRowActionsAreWiredAndLabeled` and
`testUpcomingRowActionIsWiredAndLabeled`, which reveal the action *and*
activate it. The two accessibility5 equivalents are `XCTSkip`ped, and this
is why.

**The product behaviour is correct.** Verified on device 2026-08-22, build
`9743193` on "Comm Link 17" (iPhone 17 Pro, iOS 26): at accessibility5,
after scrolling the Overdue list, a real finger swiping right both reveals
the Caught up action and completes it.

**What fails is the synthetic gesture.** Once a scroll has happened at that
text size, XCUITest's swipe never triggers the reveal — reproduced across
partial drags, full swipes, absolute coordinates, added settle delays,
press-and-hold, and near-full-width drags, on both list screens, while the
identical gesture at default size with no scroll succeeds. Unproven but
consistent hypothesis: the `List`'s scroll recogniser stays armed and
swallows the horizontal drag.

**Why skipped rather than deleted or left red.** Deleted, the intent
disappears and nobody re-checks whether a later OS makes it drivable.
Left red, it joins the set of failures everyone knows about and stops
reading — which is how a real regression hides. Skipped, it reports as
skipped, carries its reason, and can be un-skipped in one line.

**What this costs.** Nothing verifies automatically that the row actions
stay revealable at accessibility5; a regression there would be caught only
by the manual smoke. That gap is real and is the reason this section names
the device, build, and date — so the next person can tell how stale the
evidence is rather than assuming it still holds.

## Test patterns

How you wait for a UI element matters as much as which element you wait for.
Three rules for `RegardsAccessibilityTests`, learned from real flakes.

### 1. Don't `waitForExistence` on a predicate-matched query

`waitForExistence(timeout:)` on a plain element query
(`staticTexts.firstMatch`, `descendants(matching: .any)["screen.id"]`)
resolves the moment the element appears in the tree. Fast and reliable.

`waitForExistence(timeout:)` on a predicate-matched query
(`staticTexts.matching(NSPredicate(format: "traits & %llu != 0", ...))`)
is fragile. XCUI's predicate-matching pass evaluates lazily and observes
element existence faster than it observes element traits or other
attributes. Under simulator slowness this lag can exceed the 10s
timeout, even when the underlying element is visible.

**Rule:** use predicates only for *read-after-known* (read a value when
you already know the screen is rendered), never for *wait-until-true*.

Rapid simulator relaunches can also leave duplicate tab-button elements in the
automation hierarchy or drop a synthesized tap. Wait on the plain tab bar,
resolve the named button again for every attempt, then use the canonical
non-failing bounded `exists && isHittable` poll before activation. Do not use an
XCTest predicate expectation for hittability: that path can record a test
failure while a transient element has no activation frame. Verify the
destination with its plain screen identifier while the source screen
disappears, and allow two bounded re-resolution retries with varied activation
paths. `navigateToTab` and `waitUntilLiveAndHittable` in
`ScreensAccessibilityTests` are the canonical implementation.

Apply the same pattern to pushed navigation: resolve the current trigger
element for every attempt, use the same bounded poll and varied activations,
and require the plain destination identifier to appear while the source screen
identifier disappears. `launchToContactDetailFromContacts`,
`navigateFromSettings`, `openContactDetail`, and the consolidated `navigate`
helper are the canonical implementations. (`navigateToRow` — the original
canonical implementation for this pattern — was removed in round 12: Overdue
and Upcoming's rows are its only former callers, and neither pushes anywhere
any more, see `ARCHITECTURE.md` R52.)

The varied activation paths are synchronization workarounds for dropped
Simulator events. They do not replace hit-region coverage: the sensory audit
owns that check when its temporary carve-out is removed.

This was the underlying race behind `testContactDetailPassesAudit`
flaking on three consecutive main runs in May 2026. The current tests wait on
the plain toolbar `Edit` button, which appears only after the contact finishes
loading and avoids both predicate timing and ScrollView descendant-query
instability.

### 2. ContactDetail "settled" means visible content exists, not only the screen identifier

`screen.contact-detail` becomes findable as soon as the identifier is
added to the tree, which can happen mid-transition. `viewModel.load()`
is async; the screen renders a `ProgressView` (no static text) until it
resolves. Wait for the visible toolbar `Edit` button instead — it exists only
after the if-let-loaded body branch has rendered, which is when the audit can
run cleanly. Do not reintroduce a predicate-backed wait helper or scope the
load signal beneath the ScrollView identifier.

### 3. Let scheduled automation own repeated stress

Run the focused `RegardsAccessibilityTests` cases affected by a UI or UI-test
diff before pushing. Do not make a repeated full-suite sweep a routine PR gate.
If a scheduled run reproduces a flake, or a release candidate explicitly needs
local validation, use:

```bash
ios/scripts/audit-stress.sh    # default 5 runs
ios/scripts/audit-stress.sh 3  # custom run count
```

The script builds once and runs the audit suite N times via
`test-without-building`, exits non-zero on any failure. Total runtime
on a recent Mac: ~3 min.

CI runs one audit after merges through `.github/workflows/ios-ci.yml`. The 5x
sweep runs nightly and through `workflow_dispatch` in
`.github/workflows/audit-stress.yml`. Those runs own broad flake detection. A
failure blocks the next release and becomes the next repair item; it does not
justify rerunning the full suite during every PR.

### 4. A `Button`-rooted `List` row does not collapse to one accessibility element by default

Round 12 (`ARCHITECTURE.md` R52) found this the hard way: `OverdueRow` and
`UpcomingRow` each read as a single tappable unit — `Button(action:) { ... }
.accessibilityElement(children: .ignore).accessibilityLabel(...)` — the exact
shape that collapsed correctly under the old `ScrollView`. Under `List`, it
didn't. `ScreensAccessibilityTests+RowActions.swift`'s
`assertRowIsOneOpaqueElement` (`row.children(matching: .any).count == 0`)
caught it live: Overdue's row still leaked one child — a duplicate of the row
itself, same label, `Button`-typed; Upcoming's leaked four — avatar initials,
name, time, and the channel glyph, the last of which carries
`.accessibilityHidden(true)` at its own declaration (`ChannelGlyph.body`) and
still leaked. `List` composes a `Button`-rooted row's cell in a way neither
`.accessibilityElement(children: .ignore)` nor `.combine` fully suppresses —
confirmed structural, not a missing modifier: swapping `.ignore` for
`.combine`, reordering modifiers relative to `.swipeActions`, and wrapping the
`Button` in a plain `Group` all left the leak unchanged.

**Fix:** `.accessibilityRepresentation { Button(action: sameAction) { Text
(sameLabel) } }` in place of `.accessibilityElement(children:)` +
`.accessibilityLabel(...)`. This substitutes the row's entire accessibility
subtree rather than trying to hide or merge the real one, which is what
actually closes the leak (`children(matching: .any).count == 0`, confirmed by
test). The representation must itself be a `Button`, not a plain `Text` — an
earlier attempt using just `Text` did zero out the leak but also silently
dropped the row's `.isButton` trait (`elementType` read back as `staticText`,
not `button`) — a VoiceOver user would hear the row's content but get no
indication it does anything. Wrapping the representation's `Text` in its own
`Button`, sharing the same tap action, restored the trait: confirmed via
`elementType.rawValue == 9` (button) and a positive `app.buttons.matching
(identifier:)` count, not assumed from the fix compiling.

**This is a standing rule for every future `List` row that needs to collapse
to one spoken element, not an Overdue/Upcoming-specific fix.** Any new
`List`-backed screen with row content built from more than a bare `Text`
needs this same `.accessibilityRepresentation` treatment and the same
`children(matching: .any).count == 0` proof in its test — reading the
modifier chain and assuming `.ignore` worked is exactly the mistake this round
corrected.
