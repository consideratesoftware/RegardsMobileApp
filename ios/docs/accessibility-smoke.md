# VoiceOver manual smoke

Run this in the pre-release device pass, not before each merge (owner ruling,
2026-10-28). Each UI-touching PR adds its steps to `TESTFLIGHT_PLAN.md`'s
"Pre-release device pass", and the result is recorded there. An entry may
name a section of `ios/docs/accessibility-smoke.md` and its items instead of
copying the steps, as long as the entry has its own Result line. On a pull
request the accessibility gates are the `pr-accessibility` review and the
focused regressions the engineer runs. The broad audits run after merge,
nightly, and before release.

## Setup

1. Boot the iPhone 17 Pro simulator (`xcrun simctl boot "iPhone 17 Pro"` or open from
   Xcode).
2. Install the Debug build.
3. On Simulator, open **Accessibility Inspector**, select the running Fondest
   process, and use point inspection plus its narration controls to emulate
   VoiceOver. Simulator can expose a VoiceOver toggle through its Settings app,
   but it is not reliable for gesture testing; use a physical device for native
   VoiceOver validation. On device, enable it in Settings → Accessibility →
   VoiceOver or with the configured Accessibility Shortcut.
4. Simulator → **Features → Toggle Software Keyboard** (so you can type if
   prompted, otherwise leave off).

## Launch and tab shell

- [ ] Launch app. VoiceOver announces "Fondest. Loading." as a header.
- [ ] Force a production database-open failure. VoiceOver announces the error,
      focuses “Try Again”, and activation recovers to onboarding without a trap.
- [ ] On a fresh install, VoiceOver reaches the concept heading and the "Get
      started" button first. Activating "Get started" then reaches the Contacts
      pre-prompt heading, benefit cards, permission CTA, and proofs link in
      reading order.
- [ ] Activate "Why we ask" and return with Done; neither route traps focus.
- [ ] Grant, deny (both before and during launch), and retry states expose only
      working controls. Importing disables duplicate activation, and the
      browse-without-importing action reaches the tab root.
- [ ] After the splash fades, focus can reach the Overdue heading and all four
      tab buttons.
- [ ] No VoiceOver focus trap. You can move through the tab root and back.
- [ ] Toggle Dynamic Type to `accessibility5`
      (Settings → Accessibility → Display & Text Size → Larger Text → slider
      all the way up). App re-renders without clipping or truncation.

## Onboarding steps and starter contacts

These steps belong to the pre-release device pass. They are not merge gates
(owner ruling of 2026-10-28). Record each answer in the smoke record.

- [ ] Fresh install, grant: concept, then Get started, then the Contacts
      pre-prompt, then Allow, then the system prompt, then the import, then the
      starter step. Note where VoiceOver focus lands after each step change
      (concept to Contacts, Contacts to starter, starter to tabs).
- [ ] Fresh install, deny: Continue without contacts reaches the tab root. There
      is no starter step.
- [ ] Fresh install, limited: the starter step shows the limited note
      (`starter.limited-note`), and VoiceOver reads it.
- [ ] Relaunch mid-starter: pick 2 people without pressing Done, then
      force-quit and relaunch. The step opens with no picks, because only Done
      saves. A save that fails part way (the screen stays, and the picks that
      landed show after relaunch) is covered by unit tests, not on the device.
- [ ] Notification step (fresh install, grant, pick 1 person, Done): VoiceOver
      reads the heading, the starter names, and both buttons. Turn on
      notifications raises the iOS prompt once. Denial and Not now both reach
      the tabs. Note where focus lands on the tabs.
- [ ] Done with picks: VoiceOver hears "Saved. Keeping in touch with N people."
      Note whether the announcement survives the change to the tab root in
      onboarding, and the pop back to Settings from Choose people.
- [ ] Settings → Choose people to keep in touch with: Done reads "Saving…"
      through the reschedule, announces the same "Saved" text, then Settings
      pops. On a real-sized contact list, note how long Done reads "Saving…".
- [ ] Settings → Choose people with Contacts access off (not determined, denied,
      or restricted) and no contacts: the empty state reads "Fondest can't see
      your contacts. Go back and turn on Contacts access to choose people."
- [ ] Settings → Choose people under Limited access: the limited note
      (`starter.limited-note`) is visible, and VoiceOver reads it.
- [ ] A fourth pick: VoiceOver hears "You can pick up to 3 people. Remove one to
      choose someone else."

## Settings Contacts access

- [ ] Not determined: the row is labelled "Allow Contacts access" with its hint.
      Activating it shows the iOS prompt.
- [ ] Denied: the row is labelled "Contacts access off. Open iOS Settings".
      Activating it opens iOS Settings.
- [ ] Limited: the row shows "Contacts access limited" and "Fondest can read
      only the contacts you shared." It has no button.
- [ ] Restricted: the row shows "Contacts access restricted" and "Contacts
      access is restricted on this iPhone." It has no button.
- [ ] Settings order: Reminders first, then People (Contacts access, then Choose
      people).
- [ ] Scene-active refresh: return from iOS Settings after changing access.
      Note whether the row updates and where VoiceOver focus lands.

## Settings Calendar

- [ ] Not determined: the row under Contacts access is labelled "Add birthdays
      from Calendar". Activating it shows the iOS prompt; after a grant the row
      reads "Calendar birthdays on" and VoiceOver hears it.

## Settings notifications

Run on a fresh install. The visible text and the VoiceOver label can differ,
so check the label. When the permission state changes while Settings is on
screen, VoiceOver focus moves to the new status line.

Deny and grant each start from not determined, and iOS asks only once per
install. Delete and reinstall Fondest between the deny steps and the grant
step.

- [ ] Not determined: the row shows "Turn on notifications", which VoiceOver
      reads as a button. Activating it raises the iOS prompt once.
- [ ] Deny the prompt: VoiceOver announces "Notifications off".
- [ ] Decide the prompt, grant or deny: VoiceOver focus lands on the new status
      line.
- [ ] Denied: the visible text is "Open iOS Settings" over "Notifications are
      off for Fondest." VoiceOver reads "Notifications off. Open iOS Settings"
      as a button. Activating it opens Fondest's notification settings in iOS
      Settings.
- [ ] At Dynamic Type `accessibility5`, the denied row wraps without clipping,
      and its button stays tappable.
- [ ] Grant the prompt from not determined: VoiceOver announces "Notifications
      on", and the row reads it as text with no button.
- [ ] A failed permission request shows "Couldn't ask for notification
      permission. Try again." under the Settings notifications card
      (`settings.notifications.error`), and VoiceOver announces the same text.
      The line clears on the next successful request or a real status change.
      Recipe: DEBUG build, scheme launch argument `--fondest-mock-runtime`, and
      environment `FONDEST_UI_TEST_NOTIFICATION_STATUS=notDetermined` and
      `FONDEST_UI_TEST_NOTIFICATION_REQUEST_OUTCOME=fail`. The XCUI test
      `testSettingsNotificationRequestFailureShowsErrorLine` covers the visible
      line. This step checks only what VoiceOver says.
- [ ] Focus does not jump from a pushed screen (negative check): start from
      the granted state. From Settings, push Transparency. Turn notifications
      off for Fondest in iOS Settings, then return to Fondest. The announcement
      still plays; only focus must stay put. VoiceOver focus stays on
      Transparency and does not move to the notifications status line. Go back
      to Settings afterwards.
- [ ] First Settings open after launch (owner ruling 11, [PR #62 comment](https://github.com/consideratesoftware/FondestMobileApp/pull/62#issuecomment-6175786339)):
      note whether the notifications row pops in and pushes Privacy and Help
      down. Record the answer in the smoke record. Reserve the row's height only
      if the shift is visible.
- [ ] Return from iOS Settings after a change: VoiceOver announces the new
      state. This step continues from the denied state that the negative check
      above leaves behind. Turn notifications on for Fondest in iOS Settings,
      then return. The row then
      reads "Notifications on" as text with no button.

## Paywall and trial-ended banner

Recipe: DEBUG build, launch argument `--fondest-mock-runtime`, and environment
`FONDEST_UI_TEST_ENTITLEMENT` set to `trial`, `ended` or `lifetime`.

- [ ] `ended`: on every tab, VoiceOver reaches the banner first and hears
      "Your free trial has ended. Reminders keep working. Unlock to make
      changes." as one button. Activating it opens the paywall.
- [ ] `ended`: Settings → Reminder windows, Choose people and Default channel
      each read "<title>. Unlock to change." and open the paywall. None opens
      its editor or menu.
- [ ] `ended`: swipe Caught up on an Overdue row and hear "Mark <name> caught
      up. Unlock to change." Activating it opens the paywall and the row stays.
- [ ] Paywall: VoiceOver reads the header, the status line, the 3 lines, then
      "Unlock for $4.99", "Restore Purchases" and "Not now". A purchase
      announces "Lifetime access unlocked. Thank you." and closes the sheet;
      the banner is gone.
- [ ] At Dynamic Type `accessibility5`, the banner and the paywall wrap
      without clipping.

## Channel actions (Overdue, Upcoming and Contact Detail)

Run this on a physical device with VoiceOver on. The audit excludes
`.elementDetection` for the failure alert, so the device check decides whether
its title, message and OK button are announced (see `accessibility.md`).

Precondition: a Debug build on the device, with `--fondest-mock-runtime` in the
scheme's Arguments Passed On Launch. This loads the mock seed cast, with its
clock frozen at 19 April 2026, 14:00 in Asia/Kolkata, so the rows below stay the
same on any day. Overdue includes 4 rows: Leia (WhatsApp), Padmé (call), Luke
(Signal) and Lando (text). The mock numbers are fictional, so a failure alert is
the expected result for calling and texting them on a real device; use a real
contact for the success steps. Without a `FONDEST_UI_TEST_DEEP_LINKS` value
the app opens the real links. On a production build, use a tracked contact past
its cadence for Overdue, and one inside the Upcoming horizon for Upcoming. The
Result line in `TESTFLIGHT_PLAN.md` is public: it records the outcome only,
never a real contact's name.

- [ ] Overdue: the row hint reads "Double-tap to <action>. Counts as caught up." (Phone and FaceTime rows read "Then mark them caught up." instead.)
      For Lando it reads "Double-tap to text Lando Calrissian. Counts as caught
      up."
- [ ] Activate a row for a contact whose channel works. iOS switches to the
      app. Return to Fondest: the row is gone from Overdue.
- [ ] Activate a row whose channel cannot open (for example Discord with Discord
      not installed). VoiceOver announces the title ("Couldn't open Discord with
      ..."), then the message ("... Nothing was logged."), then OK. Check each
      one.
- [ ] Activate OK. The alert dismisses. VoiceOver focus returns to the row that
      opened the alert (system behavior, not app code). If focus lands anywhere
      else, record where, as a finding. It is not a pass.
- [ ] Upcoming: repeat the failure and dismiss steps on one row.
- [ ] Contact Detail: "Open <Channel>" is announced as a button with the hint
      "Counts as caught up." For an in-person contact the button is absent.

`TESTFLIGHT_PLAN.md`'s "Pre-release device pass" has no entry for this section
yet. When one is added, it names this section and has its own Result line.

## Screen checklist

Apply this checklist to every screen changed by the pull request:

- [ ] VoiceOver announces the screen title as a header.
- [ ] Each row reads as a single natural-language sentence.
- [ ] All interactive elements announce a trait (button, tab, toggle…).
- [ ] Hints describe the effect of activation where non-obvious.
- [ ] At Dynamic Type `accessibility5`, the screen still fits without
      mid-word truncation and all CTAs remain tappable.
- [ ] With **Reduce Motion** on, transitions into/out of this screen use a
      crossfade or no animation.
- [ ] With **Increased Contrast** on, no text/background pair looks washed
      out; icons remain visible.
- [ ] Priority indicators (inner-circle ring, overdue state) are still
      distinguishable without color.
- [ ] All Contacts only, when a corrupt row is reachable: the corruption
      banner reads as one sentence ("N contact(s) couldn't be read and
      needs/need attention.") with no separate icon announcement, and
      VoiceOver can still reach a healthy row below it.

A cadence under 1 day has no device check, because no device fixture can produce a 0-day cadence. `AllContactsViewModel.cadenceSegment` is covered by the unit tests `allContactsRowOmitsTheSegmentWithoutAWorkableCadence` and `allContactsRowShowsThePositiveCadence`.

## Reminder windows

Run this when the PR touches the reminder-window editor or Contact Detail's
Reminder window row.

- [ ] Settings → Reminder windows: each day pill reads its full day name (for
      example, "Thursday") and its value, "allowed" or "not allowed".
- [ ] Turn off every day and activate Save. The error banner scrolls to the
      center of the screen, focus moves to it, and then VoiceOver announces the
      message. The screen stays open, and the draft is unchanged.
- [ ] Scroll to the bottom of the editor and activate Save with a refusal. The
      error banner scrolls to the center of the screen and focus moves to it.
- [ ] Repeat with an overlapping time range, then with quiet hours whose start
      equals end. Each refusal moves focus to the message, then announces it.
- [ ] Quiet hours that cover every allowed time are refused with "Quiet hours
      cover every allowed time, so no reminder could ever fire. Shorten the
      quiet hours or add a time range."
- [ ] Select each day set and listen to the day summary: "No days selected.",
      "Weekdays only. Weekends are yours.", "Weekends only.", "Any day.", or a
      list of the selected day names.
- [ ] "+ Add range" is labelled "Add range" and adds a one-hour range that
      starts at the latest range end, clamped to 23:59. When the latest range
      already ends at 23:59, the button is disabled. Its hint shows that time in
      the locale's format: "11:59 PM" in en_US, "23:59" in a 24-hour locale.
      Example (en_US): "The last range already ends at 11:59 PM, so there's no
      time left after it."
- [ ] Activate "+ Add range". VoiceOver announces "Range N added, <start> to
      <end>", for example "Range 2 added, 10:00 PM to 11:00 PM".
- [ ] Activate Remove on a range (it is absent when only one range is left).
      Focus lands on "Add range, button", then VoiceOver announces "Range N
      removed. M range(s) left." (for example, "Range 2 removed. 1 range
      left."). Confirm the order VoiceOver speaks these in, and that focus is
      not stuck at the top of the screen. With the remaining range ending at
      11:59 PM (23:59 in a 24-hour region), focus lands on "Add range, dimmed,
      button", and VoiceOver reads the hint.
- [ ] The "Quiet hours" section header reads "Quiet hours". With quiet hours
      off, the toggle speaks "Quiet hours" and then "off". With quiet hours on,
      it speaks "Never between, <start> to <end>" and then "on". Check it in
      both modes.
- [ ] Global editor only: the morning-of caption and its hint both read
      "Birthdays and anniversaries, separate from cadence." The footer reads
      "All times local · <zone name>. Daylight saving time is handled
      automatically."
- [ ] Activate Save on a valid window. The editor dismisses, and Upcoming shows
      the new "Next N days" label. Save may read "Saving…" briefly; the
      save-latency step in the pre-release pass is where the cue is judged. No
      device fixture can force a pass failure, so the failure sentence is
      covered by unit tests.
- [ ] With VoiceOver on, activate Save (or "Use default window") on a valid
      window. VoiceOver announces "Saving" once when the pass starts. Save
      reads "Saving…" dimmed, then the editor closes, or the error banner
      speaks if the pass fails.
- [ ] Change a day, leave without Save, and reopen the editor. The change is
      gone, and nothing asks for confirmation.
- [ ] Open Contact Detail for a tracked contact with a cadence. "Reminder
      window" reads "Default window", with a Change button. Activate Change,
      change one day or one time range, then Save. The editor dismisses, and
      the row reads "Custom window".
- [ ] In that override editor, activate "Use default window". The editor
      dismisses, and the row reads "Default window".
- [ ] The override editor shows the note "Morning-of time and the Upcoming
      horizon follow the default window." The global editor does not show it.
- [ ] At Dynamic Type `accessibility5`, the day pills, time ranges, Save, and
      "Use default window" fit without clipping and stay tappable.
- [ ] Open the editor for a contact on the default window, change nothing, and
      activate Save. The editor closes, and the row still reads "Default window".
- [ ] Contact Detail's Next reminder row reads a day and time, or is absent.
- [ ] Overdue's lead reads "Send your regards". Its footer reads "Next
      reminder:" and a day and time, or is absent.

## Reporting

Under the PR's entry in `TESTFLIGHT_PLAN.md`'s "Pre-release device pass":

```
## Manual accessibility smoke
Simulator: iPhone 17 Pro · iOS <the runtime this run used>
VoiceOver: Accessibility Inspector emulation (simulator) / on (physical device)
Dynamic Type: accessibility5
Reduce Motion: on / off (both tested)
Increased Contrast: on / off (both tested)

Findings: none  (or: list, with proposed fixes)
```
