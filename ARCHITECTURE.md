# Fondest — Architectural Design Document

**Status:** v1.0 — full rebaseline. Supersedes Draft v0.5 (2026-04-19); the v0.5 text is preserved in git history at tag-worthy commit `aa9bfa7` and earlier.
**Last updated:** 2026-07-01
**Audience:** Claude Code / Claude agent implementation sessions + human reviewers
**Scope:** Native iOS (Swift/SwiftUI) first, native Android (Kotlin/Compose) second. Local-first. No backend. No network code. One-time purchase.

> **Name:** Fondest. The app was renamed on 2026-11-29 (decision #61). Tagline: *"Stay in touch with the people who matter."*

**What changed in v1.0 (read this if you knew v0.5):**

1. The document now describes the code **as built through PR #15 (2026-05-06)** plus every correction needed. Where v0.5 and the code disagreed, each conflict is resolved explicitly here (see §7, §9, §16 decisions #23–#33).
2. Three new operational sections: **§18 Current state ground truth**, **§19 Remediation register** (every known defect with file:line and acceptance criteria), **§20 Release engineering & App Store playbook**, **§21 Maintenance & operations playbook**.
3. §14 contains the rebaselined V1 work packages and acceptance criteria.
   `TESTFLIGHT_PLAN.md` now provides stable execution IDs and gate-based timing;
   the former 2026-08-31 launch anchor is historical.
4. Section numbers **1–17 are stable against v0.5** because code comments cross-reference them (e.g. "§9", "§11"). New material is §18+. Never renumber §1–§17.

**Reading order for a fresh implementation agent:** §18 (where things stand) → §19 (what's broken) → §14 (what to do next, in order) → the spec section for whatever you're implementing (§7/§8/§9/§10/§11) → §17 (working rules). Do not write code before reading §17.

---

## 1. Vision

Fondest helps you keep up with the people who matter. It answers one question: **"Who have I been meaning to talk to, but haven't?"**

The user imports their device contacts, marks the ones they actively want to stay in touch with, sets a desired cadence per contact (weekly, monthly, quarterly, yearly, or custom), and picks a preferred way to reach out (call, SMS, WhatsApp, etc.). The app fires local reminders when a cadence elapses — but only during the *reminder windows* the user has chosen (evenings, weekends, lunch breaks — never in the middle of a workday). Tapping a reminder deep-links directly into the right app, with the right contact, ready to go.

## 2. What's in V1

1. Read-only import of device contacts.
2. Per-contact configuration:
   - Whether this contact is tracked.
   - Cadence (e.g., every 2 weeks).
   - Preferred communication channel (from a fixed catalog).
   - Optional: override reminder windows for this specific contact.
3. Global reminder-window preferences (the user picks allowed days + time ranges; reminders only fire inside those windows).
4. A "last talked" timestamp per contact, set by the user via a one-tap "Caught up" button on any reminder or contact detail screen.
5. Local notifications when a contact is overdue, batched into a digest at the next available reminder window.
6. Tap a reminder → deep-link to the preferred communication app, pre-scoped to that contact where the channel supports it. No message prefill.
7. Manual "I talked to X" logging from the contact detail screen.
8. Priority tiers so the user can distinguish inner circle from acquaintances.
9. **Upcoming Reminders view** — a forward-looking list of reminders coming in the next 14 days (or the user's chosen horizon), grouped by day. Lets the user get a head start and mark someone caught up before the reminder fires. Also shows which reminders will collapse into the next digest window.
10. **Birthday & anniversary reminders.** Annual-recurrence reminders read from two on-device sources:
    - **System Contacts**: `CNContact.birthday` and `CNContact.dates` on iOS; `ContactsContract.CommonDataKinds.Event` on Android.
    - **Local device Calendar** (EventKit on iOS, CalendarContract on Android) — optional user-granted permission.
    Fire as morning-of notifications (different default window from cadence reminders), deep-link to the contact's preferred channel. Feb 29 birthdays fall back to Feb 28 in non-leap years.
11. **In-app contact editing (write-back to system Contacts).** Edits write through via partial-field `CNSaveRequest` (iOS) / `ContactsContract` batch operations (Android). System Contacts remain the source of truth; Fondest doesn't maintain a private copy. Never deletes, never bulk-edits, never merges system contacts.
12. **In-app duplicate detection & virtual merging.** Likely duplicates are grouped under a single reminder target via a local `ContactGroup`. The merge is **virtual** — system contacts are never modified. Users can unmerge any time. See §7 for data model, §10 for the Merge Duplicates screen.
13. **Home screen & Lock Screen widget.** Small (top-3 overdue), medium (top-5 with channel icons), Lock Screen count-only. Reads from a shared App Group container (iOS) / direct DB read (Android). No network, no new permissions.

## 3. What's explicitly out of V1

- No reading of email, SMS, or messenger history. No OAuth connections.
- No Telegram TDLib. No WhatsApp Web. No Android notification listener. No SMS content observer. No call-log scraping.
- **No OAuth-based calendar integrations — ever.** Users whose birthdays live in Google Calendar can subscribe to the Google Birthdays calendar from their device Calendar app, which we then read via the local Calendar permission — transitive coverage with no network access in our app.
- **No destructive contact operations.** Contact editing is additive and modifies single fields by user intent. Duplicate "merges" are virtual.
- No backend. No cloud sync across devices. No user account.
- No message sending or composing from the app.
- No AI suggestions for what to say.
- No timeline of historical interactions automatically populated from external sources.

These are explicit non-goals in V1 because messaging integrations carry high API/ToS risk, the core value is deliverable without them, and shipping the reminder UX first validates the product. They remain on the roadmap (§14) as V2+ candidates.

## 4. Market position & business model

### Competitive landscape

This space exists but is not saturated, especially at the simple / privacy-forward / friends-and-family end.

| Competitor | Focus | Pricing (April 2026) | What we're not |
|---|---|---|---|
| **Dex** | Professional networking, heavy integrations, AI | $12/month flat | Not doing networking or AI. |
| **Covve** | Business contacts + news | Free up to 20 relationships, $9.99/mo Pro | Narrower focus; no news aggregation. |
| **Social Compass** | Friends & family cadences | Subscription | Closest direct competitor by positioning. |
| **Smart Contact Reminder** (Android) | Basic reminders | Free | Closest feature-wise; weak reminder-window story. |
| **Mesh** (ex-Clay) | Network enrichment | Subscription | Different product entirely. |
| **UpHabit** | Pivoted to sales CRM in 2022 | N/A | Cautionary tale about scope creep. |

> Re-verify pricing during Phase 3 listing prep (§20) — these figures are from April 2026.

### Differentiators

1. **Reminder-window awareness.** Nobody else treats "when is it OK to bug the user" as a first-class design concern. This is the lead pitch.
2. **One-tap deep link into the right app.** Reminders are action-oriented, not to-do lists.
3. **Privacy as a feature.** Local-first, no account, no ads ever, and — uniquely — *provable* (§11).
4. **Native apps on both platforms.**

### Revenue model: one-time purchase, no subscriptions, optional tip jar

The app is local-only with no server costs, so a subscription would be dishonest. Users pay once and get everything.

**Pricing is geo-tiered** using purchasing-power-parity anchors, configured via Apple/Google auto-pricing (configuration, not code):

| Market cluster | Anchor | Examples | Unlock | Coffee tip | Thanks tip | Feature tip |
|---|---|---|---|---|---|---|
| Tier A — high-income | $4.99 | US, CA, UK, AU, NZ, DE, FR, NL, SE, NO, DK, FI, IE, CH, AT, BE, JP, SG, HK, IL, AE | **$4.99** | $2.99 | $6.99 | $14.99 |
| Tier B — upper-middle | $2.99 | PL, CZ, GR, PT, ES, IT, KR, TW, CL, UY | **~$2.99** | $1.99 | $3.99 | $8.99 |
| Tier C — mid | $1.99 | MX, BR, AR, ZA, TR, MY, TH, SA, RO, HU | **~$1.99** | $0.99 | $2.99 | $5.99 |
| Tier D — lower-income | $0.99 | IN, ID, PH, VN, EG, PK, NG, BD, LK, KE, MA | **~$0.99** | — | $1.99 | $3.99 |

| Item | Base (Tier A / US) | Notes |
|---|---|---|
| **Full app unlock** | $4.99 one-time | Single non-consumable IAP. No feature gates. |
| **Free trial** | 7 days | Fully functional. Trial state lives on `UserProfile` (`entitlementTier = trial`), written on first launch; expiry drops to a soft paywall, never deletes data. |
| **Tip: "Coffee"** | $2.99 | Non-consumable. Settings → Support, post-purchase only. No functional effect. |
| **Tip: "Thanks"** | $6.99 | Same. |
| **Tip: "Fund the next feature"** | $14.99 | Same. |

**Entitlement states are exactly three: `free` (trial expired, soft-locked), `trial` (7-day window from first launch), `lifetime` (unlocked).** This supersedes the v0.5 §7 enum which still carried subscription-era tiers; the code (`ios/Fondest/Domain/UserProfile.swift`) has been right since PR #2. See decision #23.

**Why this pricing:** $4.99 is below psychological friction in Tier A while signaling quality (~$4.24 net after the App Store Small Business Program's 15% cut). Geo-tiering reflects real purchasing power. Break-even at blended ~$2.50 net is ~215 sales against ~$531 year-one costs. No free tier with contact caps — caps feel punitive; a trial + honest price is cleaner. The tip jar captures supporter goodwill (Overcast, Flighty, and Ivory prove daily users of indie utilities want to pay more). No ads, no analytics SDKs, no trackers, ever.

### Dev cost baseline

| Line item | Cost | Cadence |
|---|---|---|
| Claude Max subscription (~3 mo active dev) | ~$300 | one-time |
| Apple Developer Program | $99 | annual |
| Google Play Console | $25 | one-time |
| Domain | $12 | annual |
| Email (Cloudflare Email Routing) | $0 | — |
| Landing page (GitHub/Cloudflare Pages) | $0 | — |
| Affinity Designer v2 | $70 | one-time |
| Bakery (icon export) | $25 | one-time |
| **Year 1 total** | **~$531** | |
| **Year 2+ ongoing** | **~$111/yr** | |

### Monetization mechanics

- **StoreKit 2** (iOS) / **Play Billing Library 7** (Android). Billing handled entirely by platform; no developer-run server.
- **Entitlement check is on-device.** StoreKit transaction / Play Billing query. "Restore Purchases" button in Settings.
- **Trial:** 7-day grace recorded on `UserProfile` at first launch (iOS and Android identical mechanism — local, honest, trivially bypassable by reinstall, and we accept that; the person willing to reinstall every week was never a customer). On iOS the trial also starts no later than the App Store first-download date (a verified production `AppTransaction`), so a reinstall of an App Store build does not restart it.
- **Enroll in Apple Small Business Program + Google Play equivalent before launch** (§20 checklist).

### Revenue risks to flag

1. **Contacts permission denial kills the product.** Onboarding must earn it before asking (§10 screen 8).
2. **Niche ceiling.** Plan for a slow burn — Product Hunt, privacy-focused press (Privacy Guides, MacStories), App Store editorial pitch.
3. **No recurring revenue.** Year 2+ income depends on new acquisition; offset by near-zero ongoing costs and the tip jar.

## 5. High-level architecture

```
+---------------------------------------------------------------+
|                         UI layer                              |
|    SwiftUI (iOS)                |    Jetpack Compose (Android)|
+---------------------------------+-----------------------------+
|                   ViewModel / Presentation                    |
+---------------------------------------------------------------+
|                       Domain layer                            |
|                                                               |
|   Contact  |  Cadence  |  ReminderEngine  |  ReminderWindow  |
|   ChannelCatalog  |  DeepLinkBuilder  |  DuplicateDetector   |
|                                                               |
|  Pure Swift / pure Kotlin. No platform APIs. Unit-testable.   |
+---------------------------------------------------------------+
|                       Platform adapters                       |
|                                                               |
|   ContactsSource/Importer  |  NotificationScheduler           |
|   CalendarSource  |  DeepLinker  |  BillingAdapter            |
+---------------------------------------------------------------+
|                         Data layer                            |
|                                                               |
|   SQLite (GRDB on iOS, Room on Android)                       |
|   Encrypted at rest (iOS Data Protection / SQLCipher)         |
+---------------------------------------------------------------+
|                         Platform layer                        |
|   Contacts framework / ContactsContract                       |
|   UNUserNotificationCenter / NotificationManager              |
|   UIApplication.open / Intent.ACTION_VIEW                     |
|   StoreKit 2 / Play Billing                                   |
+---------------------------------------------------------------+
```

Two layer boundaries are **CI-enforced** by grep guards in `.github/workflows/guards.yml`:

1. **Domain purity.** `ios/Fondest/Domain/**` must be pure Swift: no imports from `UIKit`, `SwiftUI`, `Contacts`, `EventKit`, `UserNotifications`, `GRDB`, `StoreKit`, or `Network`, including preconcurrency and selective imports. Platform-dependent code belongs in `Platform/` or `Data/`.
2. **No networking anywhere in app sources.** The shared privacy guard scans `ios/Fondest` for *call sites* of `URLSession*`, `NW{Connection,Endpoint,Listener,PathMonitor,Interface,Path}`, `URLRequest`, `URLProtocol`, `NSURLConnection`, `CFSocket*`, and `CF{Read,Write}Stream*`. The pattern matches `Foo.` or `Foo(`, so those names may appear as bare tokens in user-facing copy without tripping the gate.

**One additional architectural service, introduced in Phase 1C (not in v0.5):** the **SchedulingPass** — an app-level orchestrator that owns the write path from domain decisions to persisted `ScheduledReminder` rows to OS notifications. The ReminderEngine stays a pure function; SchedulingPass is the only component allowed to (a) compute effective inputs (group max-interaction, effective window), (b) upsert `ScheduledReminder` rows, and (c) sync the pending set to `UNUserNotificationCenter` via the NotificationScheduler adapter. Every UI surface *reads* reminders from the DB; nothing but SchedulingPass *writes* them. See §9a.

## 6. Tech stack

### iOS

- **Language:** Swift 6, `SWIFT_STRICT_CONCURRENCY: complete`, warnings-as-errors in Debug and Release.
- **UI:** SwiftUI, iOS 17.0 minimum target. The compatibility tiers are explicit:
  iOS 17 keeps the complete baseline experience; iOS 18 adds value-based tabs,
  the search-role destination, adaptive sidebar tabs, and matched zoom
  navigation; iOS 26 adds Liquid Glass to the functional control layer and
  scroll-aware tab-bar minimization. Every newer API has an availability-gated
  fallback in the same view hierarchy (decision #40).
- **System experiences:** App Intents / App Shortcuts, currently limited to an
  iOS 26 local “open section” shortcut. It routes through the same typed tab
  router as in-app navigation and exposes no contact data.
- **Persistence:** GRDB.swift (SPM, declared `from: "6.29.0"` and resolved via
  the committed `Package.resolved`; R21 closed).
- **Async:** Swift Concurrency. ViewModels are `@MainActor @Observable`.
- **Notifications:** `UNUserNotificationCenter`, non-repeating `UNCalendarNotificationTrigger`.
- **Contacts:** `Contacts.framework` behind the `ContactsSource` protocol (`ios/Fondest/Platform/Contacts/`).
- **Calendar:** EventKit behind a `CalendarSource` protocol (Phase 1D).
- **Deep linking out:** `UIApplication.open(_:)` behind a `DeepLinker` protocol; schemes declared in `LSApplicationQueriesSchemes` only where universal links don't exist (§8).
- **Billing:** StoreKit 2 (Phase 2).
- **Project generation:** XcodeGen from `ios/project.yml`. **Never hand-edit `Fondest.xcodeproj`** — CI enforces determinism (`xcodegen generate && git diff --exit-code`).
- **Toolchain:** CI pins the runner's stable Xcode (currently 26.6; simulator pinned to iPhone 17 Pro with the latest installed iOS runtime). `project.yml` declares `xcodeVersion: "26.0"` for local work on Xcode 26. Before Phase 3, pin CI to the exact Xcode version used for App Store submission, run the full suite on the current iOS beta, and record the choice in the decisions log (see §21 "OS-beta season").
- **Lint:** SwiftLint `--strict`. Custom rule `button_requires_accessibility` flags `Button { Image/Spacer/EmptyView }` without `.accessibilityLabel`.

### Android (follow-on port; scaffold landed — see `ANDROID_PORT.md`, decision #41)

- Kotlin 2.x, Jetpack Compose + Material 3, Room + SQLCipher, Coroutines/Flow, `NotificationManagerCompat` + `AlarmManager.setExactAndAllowWhileIdle` (WorkManager fallback if exact alarms refused), ContactsContract, Play Billing 7. Min SDK 28.
- The Swift domain layer + its test suite is the porting reference. No KMP — we port, not share (decision #2, #20).

### Shared

- This document is the single source of truth. The v0.5 plan for a sibling
  `DOMAIN_MODEL.md` is **dropped** (decision #24): with the Swift domain layer
  + tests as the executable spec, a third artifact would drift. The stale
  README references were removed and root-document link checking now prevents
  their return (R19 closed).

## 7. Data model

All local SQLite. No cloud, no sync. **This section describes the schema as migration `v1` created it** (`ios/Fondest/Data/DatabaseMigrator.swift`), plus the `v2` migration Phase 1 adds, the `v3` migration TF-07b adds, and the `v4` migration TF-07e adds. Where v0.5 differed from the shipped `v1`, the shipped code wins and the difference is called out.

```
Contact
  id: UUID (primary key)
  systemContactRef: TEXT UNIQUE     -- platform-native identifier
  displayName: TEXT
  givenName: TEXT                   -- v8 (TF-12), NOT NULL DEFAULT ''; "", displayName, or a prefix of it before a space
  photoRef: TEXT?                   -- derived from system contact; cached locally
  tracked: BOOLEAN
  cadenceDays: INTEGER?             -- null if tracked == false
  priorityTier: INTEGER (0-3)       -- 0 = inner circle
  preferredChannel: TEXT            -- enum, see ChannelCatalog
  preferredChannelValue: TEXT       -- resolved at config time
  reminderWindowOverride: TEXT?     -- JSON ReminderWindow; null = use global
  lastInteractedAt: INTEGER?        -- epoch seconds. Source of truth.
  notes: TEXT                       -- Fondest-local; NEVER written back to system Contacts
  contactGroupId: UUID?             -> ContactGroup.id (ON DELETE SET NULL)
  createdAt: INTEGER
  archivedAt: INTEGER?
  -- v2 adds:
  phonesJson: TEXT                  -- JSON array of all phone numbers (E.164-normalized where parseable), captured at import/reconcile
  emailsJson: TEXT                  -- JSON array of all emails (lowercased), captured at import/reconcile
  -- v6 adds:
  preferredChannelChosen: BOOLEAN NOT NULL DEFAULT 0  -- R58: 1 when the user picked this contact's channel; a default change skips it

ContactGroup                        -- virtual merge targets; NEVER written to system Contacts
  id: UUID (primary key)
  displayName: TEXT
  primaryContactId: UUID            -> Contact.id (the "face": photo, channel)
  createdAt: INTEGER
  createdBy: TEXT                   -- 'user' | 'suggestion_accepted' (local-only quality signal)

DismissedDuplicatePair              -- v7 (TF-10): a duplicate suggestion the user skipped in Merge Duplicates
  pairKey: TEXT (primary key)       -- the 2 local contact ids, sorted and joined by "|"; no contact data
  dismissedAt: INTEGER

ReminderWindow (global prefs, single row)
  id: INTEGER PRIMARY KEY CHECK (id = 1)
  allowedDaysMask: INTEGER          -- bitmask, Sun=1, Mon=2, ... Sat=64
  allowedTimeRangesJson: TEXT       -- e.g., [{start:"18:00", end:"22:00"}]
  quietHoursJson: TEXT              -- absolute "never between X and Y" override; wrap-aware (22:00→07:00 legal)
  timezone: TEXT                    -- IANA, defaults to device
  -- v2 adds:
  occasionTime: TEXT                -- persisted/validated "HH:mm", default "09:00"; no production scheduler consumes it yet
  digestHorizonDays: INTEGER        -- Upcoming view horizon (7/14/30), default 14

ScheduledReminder
  id: UUID
  contactId: UUID -> Contact.id (ON DELETE CASCADE)
                                    -- for a virtually merged group this is the PRIMARY contact's id
  kind: TEXT                        -- 'cadence' | 'birthday' | 'anniversary' | 'custom_occasion'
  occasionDate: TEXT?               -- ISO "MM-DD" for annual kinds; null for cadence
  occasionLabel: TEXT?              -- free-text for anniversaries/custom
  scheduledFor: INTEGER             -- epoch seconds. A cadence row holds a window slot start (§9). An occasion
                                     -- row holds its occurrence at the global `occasionTime`, moved out of the
                                     -- effective window's quiet hours (§9 contract 4). Only SchedulingPass writes it (§9a).
  osNotificationId: TEXT            -- UNUserNotificationCenter identifier for cancel/replace
  state: TEXT                       -- pending | fired | cancelled | user_caught_up
  snoozedUntil: INTEGER?            -- v3. epoch seconds. The raw snooze floor: tap time + 7 calendar days, in the
                                     -- global window's timezone. scheduledFor is that floor resolved into the
                                     -- effective window (§9). SchedulingPass reads it only from a pending cadence
                                     -- row whose slot hasn't started. A caught-up row may still carry it until
                                     -- the next run rewrites that row.
  firedCycle: INTEGER?              -- v4. epoch seconds. The cycle the row belongs to (§9a C1, C2). A cadence row
                                     -- holds the `overdueAt` it was derived from, which only grows on a fired row. A pending
                                     -- occasion row holds the fire time of the latest fired occurrence for its contact and kind,
                                     -- carried forward on every rewrite. A fired occasion row's own scheduledFor is that time,
                                     -- and its firedCycle holds the one before (or NULL). NULL: no cycle recorded (§7 policy).

  -- We do NOT persist birthdays/anniversaries ourselves. They are re-read from
  -- system Contacts + local Calendar on each scheduling pass ("system contacts
  -- are the source of truth", no sync drift).

InteractionLog
  id: UUID
  contactId: UUID -> Contact.id (ON DELETE CASCADE)
  occurredAt: INTEGER
  source: TEXT                      -- 'manual' | 'reminder_tap' | 'reminder_caught_up'
  channel: TEXT?

UserProfile (single row)
  id INTEGER PRIMARY KEY CHECK (id = 1)
  onboardingCompletedAt: INTEGER?
  entitlementTier: TEXT             -- 'free' | 'trial' | 'lifetime'   (decision #23; v0.5's plus_monthly/plus_annual are dead)
  entitlementRefreshedAt: INTEGER
  -- v2 adds:
  trialStartedAt: INTEGER?          -- epoch seconds; set on first launch; trial = trialStartedAt + 7d > now
  defaultChannel: TEXT NOT NULL DEFAULT 'sms'  -- v5 (R58): channel for contacts whose channel comes from their card; one of Channel.defaultChoices
```

**Key indexes (as built in v1):** `Contact(tracked, archivedAt)`, `Contact(contactGroupId)`, `ScheduledReminder(state, scheduledFor)`. `Contact(systemContactRef)` is covered by the implicit unique-constraint index from `.unique()` — deliberate, don't add a duplicate explicit index.

**Foreign-key behavior (as built, keep):** `ScheduledReminder.contactId` and `InteractionLog.contactId` cascade-delete with their contact; `Contact.contactGroupId` nulls out when its group is deleted (unmerge = delete group row, members revert to ungrouped).

**Migration policy:** GRDB `DatabaseMigrator`, append-only registrations, each migration named `vN`. Never edit a shipped migration. `v2` (Phase 1B, PR20–PR23) adds the columns marked above. Migration tests round-trip every table through fresh-create and v1→v2 upgrade paths (§13). `v3` (TF-07b) adds `ScheduledReminder.snoozedUntil`. Only Snooze wrote pending cadence rows before v3, so v3 sets `snoozedUntil = scheduledFor` on each of them. Occasion rows and every non-pending row stay NULL. `DatabaseMigratorV3Tests` covers fresh create, v2→v3, and v1→latest. `v4` (TF-07e) adds `ScheduledReminder.firedCycle` with no default and no backfill. NULL means no cycle was recorded, and that is true of every row written before v4: main never writes a `fired` row, and no build has delivered a notification (TF-07e slice 4 wires delivery). The first run after v4 rewrites each covered pending cadence row once, with the same slot, state and floor. A NULL fired row (dev builds only) is stamped the first time the pass holds it at its anchor (§9a C1). If that row's first run after v4 comes before its `overdueAt` (a clock set back, or a longer cadence), the pass derives it again as a pending row (verifier, PR #73 comment 6749743763). `DatabaseMigratorV4Tests` covers fresh create, v3→v4, v1→latest, and the stored-cycle round trip. `v5` (TF-08, R58) adds `UserProfile.defaultChannel`, `NOT NULL DEFAULT 'sms'`. It also rewrites every stored `Contact.preferredChannel` of `phone_call` to `sms`. No earlier build let a user choose a contact's channel, so every stored value came from the importer's old rule, and the rewrite makes those contacts follow the new default. `DatabaseMigratorV5Tests` covers fresh create, v4→v5, and v1→latest. `v6` (TF-09, R58) adds `Contact.preferredChannelChosen`, `NOT NULL DEFAULT 0`, with no backfill: no earlier build let a user choose a contact's channel. Only Contact Detail's channel sheet sets it. `DatabaseMigratorV6Tests` covers fresh create, v5→v6, v1→latest, and a second migrate. `v7` (TF-10) creates `DismissedDuplicatePair` and changes no existing row. `DatabaseMigratorV7Tests` covers fresh create, v6→v7, v1→latest, and a second migrate. `v8` (TF-12) adds `Contact.givenName`, `NOT NULL DEFAULT ''`, with no backfill, because splitting `displayName` is wrong for family-first names. `ContactsImporter.map` is its only producer, and the first authorized reconcile fills it through the field-scoped write. Until then `Contact.firstName` falls back to `displayName`. `DatabaseMigratorV8Tests` covers fresh create, v7→v8, v1→latest, a second migrate, and the round trip on both backends.

**Re-import & reconciliation (Phase 1B, PR21 — spec unchanged from v0.5):** on every app launch/foreground + on `CNContactStoreDidChange`, reconcile against `systemContactRef`:
- New system contacts → import as `tracked=false`.
- Deleted system contacts → set `archivedAt` (never hard-delete; cadence/log history stays for potential re-add). **`.authorized` only.** Under `.limited`, `fetchAllContacts()` returns just the picker-selected subset, so a stored ref outside it isn't evidence of deletion — deselecting a contact from a limited grant (or an `.authorized → .limited` downgrade) must be a no-op, never an archive (§21). A ref missing from a single `.authorized` fetch — whether that's the *whole* stored address book (a wholesale-empty read) or only part of it (e.g. 3-of-5000 visible) — is equally ambiguous: both shapes are indistinguishable from Contacts still repopulating mid-restore (an iCloud/device backup resync in progress, §21) on that one pass alone. A ref only archives once it's been missing on **two consecutive `.authorized` passes at least `ContactsReconciler.archiveDebounceFloor` (5 minutes) apart** (`ContactsReconciler.reconcile(previouslyMissingRefs:)`, threaded pass-to-pass, timestamp included, by `AppLaunchCoordinator`). Two consecutive misses alone isn't sufficient on its own: a foreground racing the `CNContactStoreDidChange` notification it woke up to handle can land two passes moments apart, both mid-resync, with nothing having had any real chance to reappear — "two passes" doesn't prove a resync had time to finish, only real elapsed time does. The floor is measured from the pass that *first* observed a ref missing, not from whichever pass most recently re-confirmed it, so a ref doesn't need two passes exactly 5 minutes apart — any later `.authorized` pass that still misses it, once 5 minutes have passed since the first miss, archives it. A `.limited` pass (or any failed pass) in between breaks the chain and a subsequent miss starts a fresh baseline. That per-ref "first seen missing" timestamp survives a relaunch: `AppLaunchCoordinator` persists it (hashed by `ContactRefHasher.hash(_:)`, never the raw `systemContactRef`) to `MissingContactRefStore`, a sidecar JSON file in Application Support under `NSFileProtectionComplete`, separate from the GRDB database — loaded in `start()`, saved after every pass. Without that, two consecutive `.authorized` passes 5+ minutes apart rarely land inside one process lifetime on iOS, and a genuine deletion could go unarchived indefinitely. Import, refresh, and un-archival still run under `.limited`.
- Changed contacts → refresh `displayName`, `givenName`, `phonesJson`, and `emailsJson` via a field-scoped write that touches only those columns (plus `preferredChannelValue` and `archivedAt`) — never a whole-row overwrite, so a concurrent user write to any other column (e.g. `lastInteractedAt` from marking caught-up) can't be silently reverted by a reconcile pass racing it. **`photoRef` refresh is deferred to backlog** (moved from PR30 by TF-12), with the `CNContactImageDataKey` fetch. No `ContactsSource` implementation reads a photo, so a reconcile has nothing to refresh it from.
- The shipped `ContactsImporter` (PR #10) is first-launch/additive only — that's the documented gap PR21 closes, not a bug in what shipped.

**Write-back (Phase 1D, PR27, shipped in TF-09):** partial-field `CNSaveRequest` — only fields the user explicitly edited. The form edits first name, last name, phones and emails. Phone and email entries are matched by `CNLabeledValue` identifier, and the edit is applied to a fresh read at save time (`ContactCard.applying`), so an entry added elsewhere since the form loaded is kept. `notes` never write back. Re-fetch after save so Fondest reflects what the system store accepted; the refetched card refreshes the mirror through `ContactsReconciler.refreshed`.

**Duplicate-detection heuristic (as built + v2 inputs):** candidate pairs where (a) normalized display names match (case/diacritic-insensitive), (b) any phone matches on the **last-10-digit key**, or (c) any lowercased email matches. **The last-10 rule is a deliberate deviation from v0.5's "E.164 match"** (decision #25): it treats `+1 (555) 123-4567` and `555.123.4567` as the same line without a phone-number parsing dependency; the false-positive window (two countries sharing 10 trailing digits *within one person's address book*) is negligible. Confidence ranking (decision #26, resolves the shipped docstring/behavior mismatch): **phone match = high** (with or without name similarity — a shared line is almost always the same person), **email match = medium** (families share emails), **name-only = low**. Nothing auto-merges; the user confirms each pair. Detector inputs come from `phonesJson`/`emailsJson` (all handles) plus `preferredChannelValue`. TF-10 closed gap R12, where the detector saw only `preferredChannelValue`.

**Scheduling under virtual merges (built in TF-10):** the group is the reminder target when `contactGroupId` is non-null and the group has a face: its `primaryContactId` when that is an active card in the group, else the group's earliest-created active card, tracked cards first, ties by id (`ContactGrouping`). The face is the only target. Its tracking, cadence, window, priority and channel are the group's, and `ScheduledReminder.contactId` is its id, so SchedulingPass keeps at most one cadence row per group. A grouped card that isn't the face is absorbed: it gets no cadence row (a pending one is cancelled, a fired one stays as history). `effectiveLastInteractedAt` = the latest `lastInteractedAt` across the group's cards, tracked or not, archived or not (interacting with any member counts), else the face's `createdAt`. A group with no active card has no face. When a Contacts reconcile archives or unarchives a card, the pass runs the same cycle carry as a merge, so a face handed to another card doesn't notify again for a cycle that already fired. Occasion rows follow the face too (TF-12): the face holds one row per occasion kind at a time, for the nearest date of that kind it is reminded of, from its family's active cards, untracked ones included, under its own id: a Contacts date of a kind drops every Calendar date of that kind across the family, then, for a birthday or an anniversary, the first card in owner order (the face, then the earliest created, then id, so a rename never moves it) with a date of that kind gives it, so a member's different date for the same kind is not reminded; every card's custom occasions stay, since they are separate events; an absorbed card gets no occasion row. A card with 2 dates of one kind (2 anniversaries) is reminded of each, nearest first; 2 on the same day give 1 notification. Overdue/Upcoming render one row per group; All Contacts still shows members individually with a group indicator.

## 8. Channel catalog & deep linking

V1 ships this fixed catalog. Each entry defines (a) what the user supplies, (b) validation, (c) the link built. `ChannelCatalog` (pure domain) owns validation + metadata; `DeepLinkBuilder` (pure domain) builds URLs; the `DeepLinker` platform adapter (Phase 1C) opens them.

| Channel | User supplies | Validation | Link (both platforms unless noted) | Notes |
|---|---|---|---|---|
| `phone_call` | phone | E.164-parseable | `tel:+15551234567` | Always works. |
| `sms` | phone | E.164-parseable | `sms:+15551234567` | iOS routes to iMessage where enabled. |
| `facetime` | phone **or email** | phone rule OR RFC-5322 | `facetime:+15551234567` / `facetime:alex@example.com` | iOS only; hidden on Android. Email form passes through verbatim. |
| `email` | email | RFC 5322 | `mailto:alex@example.com` | |
| `whatsapp` | phone | E.164, strip `+` | `https://wa.me/15551234567` | Universal link; graceful web fallback. |
| `telegram` | @handle | handle regex, leading `@` stripped before validation | `https://t.me/alexc` | |
| `signal` | phone | E.164 | `https://signal.me/#p/+15551234567` | Number must be registered with Signal; we warn in the picker UI. |
| `messenger` | handle **or m.me URL** | handle regex OR `https://m.me/...` URL, normalized to the handle | `https://m.me/alexc` | |
| `instagram_dm` | @handle | handle regex (strip `@`) | `https://ig.me/m/alexc` | |
| `linkedin_msg` | vanity handle or profile URL | | `https://linkedin.com/in/alex-chen` | Opens profile; user taps Message. |
| `discord` | username + optional user ID | | `discord://discord.com/users/USER_ID` if ID known, else `discord://` | IDs aren't discoverable; without one we open Discord generically and surface the username in the notification/detail UI. |
| `in_person` | — | — | none | Reminder fires with no link. |
| `custom` | arbitrary URL | any URL with a scheme | that URL | Escape hatch (Slack `slack://`, Teams, Matrix…). |

**Validation contract (decision #27):** for every link-bearing channel, validation answers "can `DeepLinkBuilder` produce a well-formed URL from this value?" — nothing more. If validation passes, `build` must return non-nil; if it returns nil for a validated value, that's a bug (add a property test asserting `isValid(v) ⟹ build(v) != nil` per link-bearing channel, R2/R7 acceptance). `in_person` is the explicit no-link exception: its empty value is valid and `build` returns nil by design.

**iOS `LSApplicationQueriesSchemes`:** keep the array **minimal**, populated in PR26, containing only schemes we actually pass to `canOpenURL`: `discord` (and nothing else at launch — wa.me/t.me/ig.me/m.me/signal.me are HTTPS universal links with web fallback, so we open them without querying; `tel:`/`sms:`/`mailto:`/`facetime:` we open directly without a capability query). Every addition to this array is a privacy-adjacent diff: it discloses which apps we probe for. Justify each in the PR description.

**Android fallback:** `resolveActivity` before launching; on null offer the https fallback in a toast.

**Adding channels in V1.1+** requires an app update (scheme declarations are static). Acceptable.

## 9. Reminder-window engine

The second differentiator. Everything below is the **contract**; `ios/Fondest/Domain/Reminders/ReminderEngine.swift` implements it (with the P0 defects in §19 open until PR16 lands).

### Global reminder window configuration

The user picks:
- Allowed **days of the week** (bitmask).
- Allowed **time ranges**, same ranges for every allowed day in V1. **Allowed ranges must not wrap midnight** (decision #28): the editor UI never offers a wrapping range, and `ReminderWindow` validation rejects one (`start < end` strictly). Wrap support exists **only** for quiet hours, where "22:00 → 07:00" is the natural shape. The shipped walk silently skips wrapping allowed ranges — validation makes that state unrepresentable instead (R3).
- **Timezone:** IANA id, defaults to device; all engine math runs in this zone.
- **Quiet hours:** absolute override, wrap-aware, beats every allowed range.

### Per-contact override

`Contact.reminderWindowOverride` (full `ReminderWindow` JSON) replaces the global window when non-null. The override copies the global zone when it is saved, so any lane that changes the global zone must re-stamp every override's zone. Resolution happens in **one** place — SchedulingPass computes `effectiveWindow = contact.reminderWindowOverride ?? global` and passes it down; the engine never reaches around its inputs. (R9, now split: the **global** half is closed — `AppRuntime` composes `UpcomingViewModel` with the persisted window, so the view model no longer hardcodes `.defaultV1()`. TF-05 (PR23) closed the **per-contact override** half and Upcoming's live refresh. Since TF-07f Upcoming shows the pass's persisted rows and resolves no window itself.)

**TF-05 status.** The override is stored and editable. `ContactRepository.updateReminderWindowOverride` writes one column, writes SQL NULL for nil, and refuses an archived or missing contact. Upcoming resolves the override in `UpcomingViewModel.buildRows`, for `nextAllowedSlot` only. That is a second resolution point beside SchedulingPass, and TF-07's R10 swap deletes it. An override holds its own allowed days, time ranges, and quiet hours. It also copies the global timezone, occasion time, and digest horizon at save. The editor never changes a timezone. Upcoming and the engine never read an override's occasion time or digest horizon. The override editor hides both, and a save replaces them with the global values, so both stay global-only. Overdue membership does not use the window at all. It is cadence-only (`overdueAt`).

### Scheduling algorithm

```
overdueAt  = (effectiveLastInteractedAt ?? contact.createdAt) + cadenceDays * 86400
target     = max(now, overdueAt)
slot       = nextAllowedSlot(                           // nil if window has zero capacity
               window,
               from: target,
               includingContainingSlot: overdueAt <= now)
scheduledFor = slot.start                                // snapped to slot START (see Batching)
```

TF-07c adds the snooze floor to this formula. While a pending cadence row's slot is still ahead, the target is
`max(now, overdueAt, snoozedUntil)`, and `includingContainingSlot` is false. Contract 6 then moves the slot past
any occasion day. Once that slot has started, the snooze is spent: the floor is dropped, and the row is derived as an
unsnoozed one.

Snooze, and Caught up from a notification, refuse a contact that is not eligible (`Contact.isCadenceEligible`: active, tracked, cadence of at least 1 day). In-app Caught up and Log other stay available for any active contact: logging a real interaction is never wrong.

**Contract points, each resolving a shipped defect or ambiguity:**

1. **Wall-clock correctness (R1, the P0).** `nextAllowedSlot` must materialize candidate times with wall-clock APIs — `calendar.date(bySettingHour:minute:second:of:)` or `calendar.nextDate(after:matching:)` — never `startOfDay + N minutes`. Minute-addition is elapsed time: on spring-forward days it lands 60 min late (07:00 window → fires 08:00, *outside* the window); on fall-back days 60 min early (→ 06:00, *before* the user said it's OK). Firing outside the user's declared window is the one product promise we can't break. After materializing, **re-validate** the instant against the window and quiet hours; on a DST day where the slot start doesn't exist (02:30 in a skipped hour), take the earliest existing instant inside the range, else walk on.
2. **Degenerate windows are unrepresentable + defensively handled (R4).** `nextAllowedSlot` returns `Date?`; nil means "this window can never fire" (no days, no ranges, or quiet hours swallow everything). The window editor refuses to save such a config (inline error), and SchedulingPass treats nil as "skip + surface a badge on Contact Detail", never "fire anyway". The shipped behavior — returning the input date unchanged, i.e. scheduling at a disallowed instant — is the worst of the options; kill it. TF-07c writes no cadence row for such a contact and records it in `zeroCapacityContactIds`, which holds cadence-eligible contacts only. Capacity applies only to cadence: occasions skip allowed-day and range gating (contract 4), so the contact's occasion rows are derived and written as for any other contact (`zeroCapacityContactKeepsOccasionRows`). An occasion whose quiet hours run past its day keeps its row and gets no notification, for any contact (Upcoming's caveat: contract 4). The pass decides each occasion's OS request from that run's `occasionFireDate`, never from the stored `scheduledFor`. Capacity is checked before the no-re-nag rule. A zero-capacity window cancels its future pending cadence row. A due row was marked `fired` at the start of the run, so it stays fired as history (`zeroCapacityWithADueRowKeepsItFired`). When capacity returns, the next run writes a fresh pending row over a cancelled one (`zeroCapacityCancelsThePendingRow`). A fired row keeps the no-re-nag hold ("Notification fired"), so no new row comes until the contact's next cycle starts (`zeroCapacityRoundTripDoesNotRefireThePastSlot`). Contact Detail's Reminder window row shows it (TF-07g). The pass sets a contact's entry when it checks that contact, so a run that throws leaves each contact it did not reach at its last answer.
3. **Never-contacted anchor (decision #29, R8; for contacts tracked long after import, see decision #51 and R64).** `effectiveLastInteractedAt ?? createdAt` — a newly tracked contact becomes due one full cadence after you started tracking them, not instantly. Rationale: the user just triaged this person during import/onboarding; "overdue immediately" turns the first-run Overdue screen into a wall of red and teaches users to ignore it. TF-07d deletes the engine's cadence entry point (`ReminderEngine.scheduleCadence`). The pass applies the contact's own `lastInteractedAt ?? createdAt`, or for a group's face the latest `lastInteractedAt` across the group, else the face's `createdAt` (TF-10, §7).
4. **Occasion same-day rule (R5).** If today is the occasion and `occasionTime` has passed, fire at the next possible moment **today** (subject to quiet hours only — occasions ignore allowed-day/range gating by design, they're morning-of events). The quiet hours are the effective window's (`contact.reminderWindowOverride ?? global`, per "Per-contact override"). The occasion time and timezone are the global window's, and `ReminderEngine.occasionFireDate(for:in:timeZone:)` takes that timezone explicitly. The caller builds the zone with `TimeZone(identifier:)` and skips the occasion when that is nil. An instant inside quiet hours moves to the end of quiet hours on the same local day; if quiet hours run past that day, no notification is scheduled for this occurrence, and its Upcoming row remains. Upcoming shows a fired occasion row until its local day ends (`firedSameDayOccasionStaysUntilItsDayEnds`). `occasionFireDate` takes the quiet end from Foundation's `.last` repeated-time policy, then `.first`, and keeps the first candidate that reads the quiet end. The transition instant is a candidate too, which handles a quiet end inside a spring-forward gap. An occurrence in a fall-back fold's second pass moves forward by the fold length. So does a quiet end that a later fold re-enters. A user who installs at noon on Mom's birthday must still get the birthday nudge.
5. **Batching = slot-start snapping (decision #30, R6).** All reminders landing in the same window slot share the **same `scheduledFor` = slot start**, so digest grouping is exact-equality by construction and one OS notification per slot exists (request id `"digest-{slotStartEpoch}"` for 2 or more cadence rows; single-contact slots use the row's `"contact-{uuid}-{kind}"`). Rows always keep per-contact identifiers (`contact-{uuid}-cadence` and `contact-{uuid}-{kind}`). The digest id exists only on the OS request. Single-contact copy: *"Time to catch up with Leia."* Digest copy: *"Leia, Luke, Padmé, and 2 more are overdue."* (2 names: *"Leia and Luke are overdue."*). Names are first names (`Contact.firstName`: the given name, else the display name, TF-12), sorted by name, at most 3 named. Tap → Overdue view. Per-contact nags are the #1 reason this category gets silenced.
   - An already-overdue contact may join the slot currently in progress. The pass writes that row `fired` at the past slot start, so no later run treats it as due. The run that writes it adds its OS request, which delivers at once, and no later run adds it again.
   - A contact whose cadence expires later inside the current slot must walk to the next slot start. It may never fire before `overdueAt` (R48).
6. **No double-up.** If a contact has an overdue cadence reminder whose slot falls on the same local day as one of its occasions, the occasion wins: the cadence slot moves to the first slot after that day. An occasion wins only when it will notify. An occasion whose fire time falls in quiet hours that run past its local day leaves the cadence slot in place. `SchedulingPass` applies this from TF-07c, and Upcoming shows the persisted rows from TF-07f (`sameDayOccasionMovesTheCadenceRowOffItsDay`). No code has marked a same-day cadence row `user_caught_up` when the user acts on an occasion. That rule was never built, and the move above replaces it.

### Re-evaluation triggers (all route through SchedulingPass, §9a)

**Wired in TF-07c.** `runFull()` runs after `.ready` (launch, after the Contacts reconcile; onboarding completion; the DEBUG mock launch), after each foreground reconcile, and after each Contacts store change once `.ready`. A global window save runs `runFull()`. An override save or reset runs `run(for:)` for that contact. A Settings starter save runs `run(for:)` for each contact whose tracking write landed (TF-11). A failed pass after a window save or an override reset is shown in the editor's banner, and the next foreground `runFull()` catches up. A change replayed from before the runtime existed is reconciled in `start()`, and the pass at launch or onboarding completion covers it. The pass never reads the notification permission: iOS refuses adds while Fondest isn't authorized, and the next pass adds them. A grant in the Settings row runs `runFull()`, and a grant in iOS Settings is followed by a foreground, which runs it.

- "Caught up" and "Log other" → one `SchedulingPass.recordInteraction` call, in one lock span (TF-07d). For a grouped card the row and the reschedule are the group face's, and the log is the card's own, so a member's action clears the group's row (TF-10). (1) The pending or fired cadence row moves to `user_caught_up`. The restore returns it to the state it left. This is state only, so the snooze floor stays on the row. (2) The interaction is logged through `InteractionLogging`, which reads the contact, appends the log, then moves `lastInteractedAt`. (3) The pass reschedules that contact with `reschedule(only:)`, never `run(for:)`, which would wait on the same lock. After `true`, an eligible contact with window capacity has the next cycle's pending row, with no floor, except after a failed reschedule (§9a); otherwise no pending cadence row remains (§9a). If logging throws, the call restores the row to the state it left (`pending` or `fired`), floor included, when this call cleared it, then returns `false` for a notification whose contact isn't cadence-eligible, or rethrows. A failed reschedule after a logged interaction still returns `true`, and the reconciliation is incomplete (the row may be `user_caught_up` or already replaced) until the next run (§9a). The notification's eligibility check runs on the read the writes use, inside the span. A Contacts write between that read and the append can still log one interaction, the same window `isActive` has (owner ruling, 2026-10-31). The invariants and two accepted exceptions are in §9a.
- Snooze (1 week) → the raw floor `snoozedUntil` is the tap time plus 7 calendar days, in the global window's timezone. `scheduledFor` is `nextAllowedSlot(from: max(now, overdueAt, snoozedUntil))` in the contact's effective window, with `includingContainingSlot: false`, moved past any occasion day (contract 6). The result is never earlier than the floor. The row stays `pending`. No interaction is logged, and `lastInteractedAt` does **not** move (decision #31).
- Cadence/channel change → `run(for:)` for that contact. TF-09 adds the call to its channel write; cadence writes are the starter picker's (TF-11).
- Starter tracking (TF-11) is a cadence edit. Settings → Choose people runs `run(for:)` for each contact whose tracking write landed, before the screen closes. A failed run is logged, and the next foreground `runFull()` repairs it. An onboarding starter save runs no pass; the `runFull()` at onboarding completion covers it. Completion runs the pass before its one reconcile. That reconcile cannot archive (archiving needs two consecutive authorized passes at least `ContactsReconciler.archiveDebounceFloor` apart; the first-launch import never archives, and no reconcile runs during onboarding), so it writes no pass input. The occasion store reads Contacts itself (TF-12).
- Override save or reset → `run(for:)` for that contact (TF-07c).
- Global window change → `runFull()` (TF-07c), which reschedules every tracked contact (bounded by tracked count; cheap).
- App launch/foreground → `runFull()` after the Contacts reconcile (TF-07c). Every run then syncs the OS pending list: it cancels orphaned or changed requests and adds missing ones (TF-07e).
- Notification fired → mark row `fired`; when the user acts (tap/caught-up action), advance per its semantics; occasions re-schedule for next year. The pass marks each covered pending row `fired` at the start of a run once its time has passed, and writes every row it derives at or before now as `fired`. So after a run that returns, no covered pending row is due. That includes a due row whose contact has since lost cadence eligibility. The covered-row cancel loop (a lost cadence) and the orphan sweep (an untracked or archived contact, which no run covers) cancel only future pending rows, and the orphan sweep marks a due one `fired`. So a contact tracked again, or un-archived when Contacts shows it again, keeps the hold below. A fired cadence row stays while its stored cycle covers the contact's current `overdueAt`: `firedCycle >= overdueAt` (§7, §9a C1). The hold reads no window, so a window edit or a clock set back can't re-arm it. A longer cadence that is already overdue is stamped: the first run that sees it stores the new `overdueAt` as the row's cycle, and later runs hold that stored cycle. The stamp also needs the fired row to be this anchor's: its stored cycle is after the anchor, or, with no stored cycle, its slot is at or after the anchor. So a 1-day cadence that joined a slot before its anchor on a 25-hour day is stamped when lengthened (`lengthenedOneDayCadenceAfterAFallBackDayIsStampedNotReDerived`). A longer cadence whose `overdueAt` is still ahead starts a new cycle. A shorter cadence stays covered, because the stored cycle is at least the current `overdueAt`. A fired occasion row holds every occurrence up to its stored day (§9a C2), so a clock set back, even by a year, can't re-arm it. The same hold applies when the clock ran ahead past an occasion and was then corrected: the run on the fast clock marked the row fired and wrote next year's row, so the occasion notifies at most once, while the clock was ahead, and is missed if iOS didn't deliver it then (for example, the 60-request budget left it unscheduled). The owner chose at most once over a possible second notification (owner answer, 2026-11-09, PR #73 comment 6749742961; test `fastClockPastAnOccasionThenCorrectedDoesNotReArm`). The diff never cancels a request whose fire date has passed, so a forward clock jump still delivers a pending occasion request (`forwardClockJumpLeavesTheOccasionRequestToFire`). A cancelled occasion row keeps its stored fire time, and the snapshot carries it, so an occasion whose next-year row a later run cancelled (the contact was untracked or archived, or the occasion left its source) stays held after it returns (TF-07f, §19 R69; test `cancelledNextYearOccasionRowDoesNotReArmAfterARollback`). Moving the device clock back never re-arms a fired row, with 1 exception: a cadence lengthened with no run before the clock is set back to before its new `overdueAt` (the run failed or the app quit): the first run sees a longer cadence that is still ahead, starts a new cycle, and the contact gets 1 extra reminder at that cycle's slot. No stored fact gives the true time, so this is accepted (owner answer, 2026-11-09, PR #73 comment 6749742961; pin `cadenceEditThenClockRollbackBeforeTheFirstRunReArmsOnce`). An ignored reminder doesn't re-nag. A zero-capacity window cancels a future pending row and keeps a due row fired (contract 2).

### Annual recurrence (birthdays & anniversaries)

Sources, merged per contact (Contacts wins over Calendar): `CNContact.birthday` + `CNContact.dates` (labels → `anniversary`/`custom_occasion`); EventKit birthday-calendar events when Calendar permission granted. Feb 29 → Feb 28 in non-leap years (shipped, tested). Occasions fire at `ReminderWindow.occasionTime` (default 09:00) — a *separate* default from cadence windows because the user needs the whole day to act. Copy: *"🎂 It's Leia's birthday today."*, *"It's Leia's anniversary today."*, and *"<label> today: Leia."* for a custom occasion (*"Occasion"* when it has no label), with first names (TF-12). The channel prompt and deep link come with TF-08 tap routing.

### Platform nuance

**iOS:** non-repeating `UNCalendarNotificationTrigger`; re-schedule after each fire. TF-07 pins the trigger's components to the Gregorian calendar in UTC and stores that calendar in them. UTC has no skipped or repeated hour. The UTC pin naming one instant through DST and device-zone changes is checked by the unit tests: the GMT trigger components and the DST and calendar-edge round trips in `UserNotificationsAdapterRequestTests`. The stored calendar overriding the device's calendar setting is design intent. Device check (f) in TESTFLIGHT_PLAN.md tests it on a device, because no CI run can show that iOS honors the stored calendar. A request whose trigger instant (its fire date truncated to the whole second) is at or before `now` gets no trigger and delivers immediately (contract 5). iOS keeps at most 64 pending requests per app. The pass keeps the nearest 60 future requests by fire date, then identifier, and a later run adds the rest. When a sync also delivers immediately, it keeps at most 64 minus that count, so the adds never pass 64. A contact has up to 4 rows (cadence and 3 occasion kinds), so 16 contacts can reach 60. A request `decode` can't read, such as one a newer build left before a TestFlight downgrade, still takes an iOS slot; it fires once, so the loss is bounded.

**Android (port):** `AlarmManager.setExactAndAllowWhileIdle` with `SCHEDULE_EXACT_ALARM`; graceful WorkManager fallback (5–15 min drift acceptable).

## 9a. SchedulingPass — the orchestrator (new in v1.0)

Single `actor SchedulingPass` (App layer, constructed once in `AppRuntime.init` alongside `environment`), the only writer of `ScheduledReminder` rows and, from TF-07e, OS notifications. Each run reads the global window and builds its calendar from that window's `timeZone` (R55). The pass stores no calendar, so a window edit never leaves it on a stale zone, and nothing builds a second instance.

```
protocol NotificationScheduling: Sendable {          // Platform/Notifications
  func requestAuthorization() async throws -> Bool
  func authorizationStatus() async -> NotificationAuthorizationStatus
  var actions: AsyncStream<NotificationAction> { get }   // one consumer
  func pendingRequests() async -> [ReminderNotificationRequest]
  func schedule(_ request: ReminderNotificationRequest) async throws
  func cancel(identifiers: [String]) async
}

actor SchedulingPass {
  init(reminders:contacts:interactions:window:occasions:loadOccasions:notifications:clock:)
  func runFull() async throws                        // launch, foreground, global window save
  func run(for contactId: UUID) async throws         // override save or reset
  func snooze(contactId: UUID) async throws -> Bool  // Snooze 1 week
  @discardableResult
  func recordInteraction(contactId: UUID, _ interaction: Interaction) async throws -> Bool
  func pendingSnoozeDate(contactId: UUID) async throws -> Date?
  func nextReminderDate(contactId: UUID) async throws -> Date?  // pending canonical cadence slot still ahead
  func regroup(_ change: @Sendable () async throws -> Void) async throws  // merge, link, unmerge (TF-10)
  func currentGrouping() async throws -> ContactGrouping            // faces and anchors, no lock
  private(set) var zeroCapacityContactIds: Set<UUID>
}
// `Interaction`: .caughtUp (Caught up on a screen), .caughtUpFromNotification, .other(Channel) (Log other).
```

As built in TF-06, `NotificationScheduling` had 3 members: `requestAuthorization`, `authorizationStatus`, and `actions`. TF-07e3 added `pendingRequests()`, `schedule(_:)`, and `cancel(identifiers:)` to the protocol. `decode(_:)` is a static on `UserNotificationsAdapter`, not a protocol member. The pass is their only caller: it syncs the OS pending list after every run and after Snooze (TF-07e slice 4, `SchedulingPass+Notifications.swift`). Nil `notifications` means no OS calls. The coordinator hands Settings and the onboarding notification step `NotificationGrantPassSeam`, which runs `runFull()` when `requestAuthorization()` returns true and the tabs show. A grant in onboarding runs no pass there, so completion's `runFull()` is the one pass that schedules the starters (`onboardingGrantSchedulesTheStarterOnce`). `schedule` reads `now` once per request, immediately before that request is added to the center. Both fakes store requests through the adapter's `makeRequest`/`decode`. A request whose fire date, truncated to the whole second, is at or before now is delivered at once and is not pending. A pending one leaves the list once that time passes. `pendingRequests()` lists only requests `decode` can read. It leaves out one with a trigger that isn't a calendar trigger, a repeating trigger, a category outside `NotificationCategory`, components that lack a full date and time or don't resolve to one, or a cadence or occasion request with no valid contact id in `userInfo`. `cancel(identifiers:)` still removes such a request by identifier. This build never leaves such a request pending: a request with no trigger is delivered at once, every trigger it makes is non-repeating, and every category it sends is in `NotificationCategory`. `Kind` can't hold a cadence or occasion request without a contact id, and `makeRequest` always writes one. A change that stops decoding a shape must first cancel that shape's pending requests by identifier: a cadence or occasion request by its row's stored `osNotificationId`, and a digest by `digest-{slotStartEpoch}` computed from its rows' shared `scheduledFor`. A build that adds a shape must keep it non-repeating, so each request fires once and leaves the list. That build also accepts that older builds can't see those requests.

`runFull()` algorithm: fetch tracked, active contacts, resolve groups (one target per group, `effectiveLastInteractedAt` = member max), resolve effective windows, read occasion dates from ContactsSource/CalendarSource, run the engine's slot math per target (it supplies slot math only; the anchor is the pass's, §9 contract 3), snap to slots, diff against existing `pending` rows (upsert changed; an orphan's due row becomes `fired`, its future rows `cancelled`), then compare the desired requests with the requests from `pendingRequests()` by `osNotificationId`, whole-second fire date and content, and schedule/cancel the difference. A request that changed is cancelled, then added again under the same identifier, so a refused add leaves nothing at the old time. The diff never cancels a request whose fire date is at or before now. Idempotent: running it twice in a row is a no-op. Unit-tested with fake repositories + fake scheduler (order-independent assertions); this is the component where most future bugs will live, so its tests are the highest-value suite after the engine's (§13).

**Run invariant (TF-07e slice 2).** A covered pending row is a pending row of a contact this run covers: every tracked, active contact in the snapshot, or in `run(for:)` the tracked, active cards of `contactId`'s group family (only `contactId` when ungrouped), when they are in the snapshot. After a run that returns, no pending row of a contact in that run has `scheduledFor <= now`, for cadence and occasion rows, except an occasion row held for a source with no known result ("Built in TF-07c", below), which the next run after a good read marks. The pass marks due rows `fired` before it derives anything, and writes every row it derives at or before `now` as `fired`. The orphan sweep marks each due pending row it reads of an untracked or archived contact `fired` (`runFull()` reads every such row, `run(for:)` that contact's), unless the sweep is skipped (its pending-row read fails, Corrupt rows) or that row's contact read fails. No pass path moves a due pending row to `cancelled`. A pending-to-fired mark that returns false means a writer outside the lock changed the row after this run's snapshot (one instance makes that impossible in production). The run skips that mark, keeps marking the later due rows, derives from its snapshot and writes the derived row for that id, does not throw, and never cancels a due row (`refusedMarkDoesNotStopTheRun(backend:race:)`). Retry ruling: a row written `fired` at or before `now` is delivered once, by the run that first wrote it fired at that `scheduledFor`, also when a later step of that run throws, because the sync still runs. No later run retries it, because its slot may have ended. Accepted residuals: an immediate delivery whose add throws, or whose sync can't re-read the snapshot, is lost (the contact still shows in Overdue). An undecodable OS request is invisible to the diff and fires once. The sync reads the clock again after the pending list, and adds no future request due by then, because a missing one may have just fired: a row first planned in that sub-second gap never notifies. The lock spans the notification center calls (R66). C1, cadence: a cadence row written by a run or Snooze stores the `overdueAt` it was derived from in `firedCycle`, and on a fired row that value only grows. C2, occasion: a pending occasion row's `firedCycle` holds the fire time of the latest fired occurrence for that contact and kind, carried forward on every rewrite; a fired row's own `scheduledFor` is that time. The pass holds each occurrence on or before that day. C3, migration: v4 adds `firedCycle` with no backfill, so the first run after v4 rewrites each covered pending cadence row once, and a NULL fired row is stamped the first time the pass holds it at its anchor, or derived again as pending if that run comes before its `overdueAt` (dev builds only, §7).

**Built in TF-07c.** The database half: target derivation, the snapshot read, the orphan sweep, and the zero-capacity record. The OS half (`pendingRequests()`, `schedule(_:)`, `cancel(identifiers:)`, and the diff) is TF-07e. The adapter methods landed in TF-07e3 (slice 3). Slice 4 wired the pass and the diff. TF-10 built group resolution: `regroup` runs the group write and a full reschedule in one lock span. Between them it carries cycles: for each target whose group family changed, a family cadence row pending with a snooze still ahead gives the target that floor, else, once the target is overdue, a family row fired at or after the target's new anchor is written as the target's fired row for its new cycle. For each occasion kind, when the latest fire time among the kind's rows of the target's old and new families falls on a later day than the target's own, and the target's own row isn't due, the target's row is written fired at that time, so a merge, unmerge or face hand-off never notifies an occurrence another card already fired (TF-12). A due pending row counts as fired, since iOS delivered it at its slot. None of these writes delivers anything. Occasions come from the injected `occasions:` closure. Production passes the `OccasionStore` cache (TF-12): the coordinator refreshes it from Contacts and Calendar before each of its passes, outside the lock, and the pass reads only the cache under the lock. Every pass entry that reads occasions (`runFull()`, `run(for:)`, Snooze, Caught up and Log other, `regroup`) first awaits the injected `loadOccasions` (production: `OccasionStore.loadIfNeeded()`) and only then takes the lock (`lockAfterLoadingOccasions()`). `loadIfNeeded()` refreshes until each source has had one good read, so on a cold or resumed launch the first entry, a notification action included, reads Contacts and Calendar outside the lock, and no pass entry ever awaits a source read while holding the lock. Each entry that arrives before the first good read waits for a read of its own, as long as that read takes, which is the time the old in-lock read took, so a notification action's background time is not spent any longer than before. No entry waits on the lock behind a read; `carryCycles(since:)` reads no occasions and does not wait at all. A pending first read is never taken for "no occasions", because the entry waits for it. A failed first read is read again by each later entry. Until a source has one good read this launch, it is unknown (`OccasionStore.unknownSources()`), and the pass leaves every occasion row and OS request that source could have written alone: no fired mark, no cancel, no new slot, and the sync neither adds nor cancels its request (`SchedulingPass.heldOccasionKinds`). The occasion carry of a `regroup` moves only a held pending row's `firedCycle`, so the row keeps its slot and request and the next good run still holds the occurrence another card fired. A row stores no source, so while Contacts is unknown every occasion kind is held, and while only Calendar is unknown a birthday is held unless a Contacts birthday in the family wins it. Cadence rows and the known sources' occasions reconcile as usual, and the next pass after a good read reconciles the held rows, cancelling any whose occasion is gone. A source without permission is known and empty, so its rows are cancelled (`SchedulingPassUnknownSourceTests`). The load takes no pass lock, so it can't deadlock (`SchedulingPassOccasionSourceTests.coldStartEntryReadsOccasionsOutsideTheLock`). The store hands over every occasion date, and the pass keeps only the nearest occurrence per occasion kind per contact, from the one card that gives a birthday or an anniversary in a group (§7). The mock derives a birthday and an anniversary from two seed contacts instead of seeding rows. TF-07e changes three of these: slice 1 reads the snapshot with `fetchSchedule()` instead of the observation's first emission, slice 2 makes the orphan sweep fire a due row instead of cancelling it (Run invariant, above), and the v4 migration adds `firedCycle` (§7), which the pass stores and holds on.

**Lock.** One FIFO lock covers every mutation: `runFull()`, `run(for:)`, `snooze`, `regroup`, `recordInteraction`, which holds the caught-up transition, the log, and the restore inline, and `erase` (TF-15), which holds Delete everything's database erase and OS notification removal. One key is enough because `runFull()` touches every contact. The lock is actor state, so it serialises only callers that share the instance. `AppRuntime` holds one.

**Interaction span (TF-07d).** Only this span moves `lastInteractedAt`. A group change can move a target's anchor in either direction with no interaction; `regroup`'s cycle carry, not the hold, keeps such a change from notifying twice for a cycle that already fired. Invariants: no pass mutation runs between a caught-up transition and its restore or its reschedule. After `true`, a cadence-eligible contact whose effective window has capacity has the next-cycle pending row with `snoozedUntil` nil, unless the reschedule failed (below). Otherwise no pending cadence row exists: a zero-capacity contact is recorded in `zeroCapacityContactIds`, and a pending or fired row this call cleared stays `user_caught_up`, which notifies nothing, until a run writes over it. A failed reschedule leaves the reconciliation incomplete (the row may be `user_caught_up` or already replaced) until the next run. After `false` or a throw, the cadence row equals its pre-call value, floor included, except in exception 1. Two exceptions are accepted and logged. (1) If logging throws and the restore also throws, the row stays `user_caught_up`. A cleared pending row loses its snooze: the next run writes a floorless row at the overdue slot. A cleared fired row costs one extra notification: the next run re-derives its cycle. This takes a failed log (or contact read) followed by a failed restore; `markCaughtUpDoubleFailureOnRestoreStillReportsFailure` pins it in three suites: `ContactDetailViewModelFailurePathTests`, `UpcomingViewModelRaceTests`, and `OverdueViewModelActionTests`. (2) If `interactions.append` succeeds and `contacts.updateLastInteractedAt` then fails, the call throws with the row restored, but the one `InteractionLog` stays persisted. `InteractionLogging` writes in that order with no compensation, as it did before TF-07d. In production code, `InteractionLogging(` is constructed only in `SchedulingPass.swift`.

**Corrupt rows.** The pass reads one `fetchSchedule()` snapshot, which drops an undecodable contact with its rows, and an undecodable reminder row. The pass cancels nothing it can't decode, and one bad row doesn't stop scheduling for the others. It replaces an undecodable row only at an id it writes. `runFull()`'s orphan sweep reads `fetchAllPending()` and skips when any pending row is undecodable. `run(for:)`'s sweep reads `fetchPending(forContact:)` only for a contact outside the snapshot, and skips when that read throws (an undecodable row or any other read error). While such a row exists and no run replaces it, the sweep in that scope is skipped, so pending rows of archived or untracked contacts stay pending. An undecodable contact's own rows stay pending too. Overdue and Upcoming read the snapshot, so such a row hides nothing else on screen (`corruptPendingRowKeepsOtherSnoozesAndOccasions`). The pass builds OS requests from the snapshot's pending rows, never from `fetchAllPending()`, because that read throws while any pending row is undecodable. This is an accepted residual for slice 4: a row that comes due while the orphan sweep is skipped (a failed pending-row read, such as corrupt data) or its contact read fails is marked `fired` at the first sweep after the skip.

UI reads: Overdue/Upcoming ViewModels observe `ScheduledReminder` + `Contact` via GRDB `ValueObservation` (reactive, replaces Phase 0's on-the-fly derivation — R10). The Upcoming screen is then exactly what §9 promised: an indexed read of persisted rows.

**Schedule observation (TF-07b, R10).** `ReminderRepository.observeSchedule() async -> AsyncStream<ScheduleSnapshot>` is the one read the reactive screens use. `ScheduleSnapshot` (`ios/Fondest/Domain/ScheduleSnapshot.swift`) has three values: `contacts` (tracked, active contacts), `reminders` (pending and fired rows, plus cancelled occasion rows, whose contact is in `contacts`; a cancelled occasion row carries its fire time for the pass's hold, R69, and never notifies or shows), and `window` (the global window; per-contact overrides travel on each contact). All three come from one read, so a row never refers to a contact the snapshot lacks. Each repository applies the join filter in its own read. `ScheduleObservationContractTests` and `ScheduleObservationSnapshotContractTests` (`ios/FondestTests/Data/`) run the observation cases on both backends. The stream emits on subscribe and after each write that changes the snapshot. The protocol requirement has no default implementation, so a type without one fails to compile. The pass never subscribes. Each run reads `fetchSchedule()`, a one-shot `dbQueue.read` over the same snapshot (TF-07e slice 1, R66). Overdue and Upcoming read `fetchSchedule()` on `load()` and show each stream emission (TF-07f).

## 10. UI / UX architecture

Nine screens + one widget family in V1. **As-built decisions (#32, #40):**
navigation is a **4-tab `TabView`** — Overdue, Upcoming, Contacts, Settings —
each tab owning its own `NavigationStack` with per-tab `NavigationPath`, so a
push inside Overdue never bleeds into Upcoming and tab state survives
switching. On iOS 18+, Contacts is the system search-role destination and the
tab style adapts to an iPad sidebar; iOS 17 retains the four-item tab bar.
On iOS 26, the tab bar minimizes while scrolling. v0.5's “one Home screen with
a segmented control” is superseded; the segmented Overdue/Upcoming pill at the
top of both list screens **stays** as a glanceable count + one-tap cross-switch
(it displays live counts, which the tab bar can't). Its selected state uses
Liquid Glass only on iOS 26; the surface treatment remains on earlier systems.
All Contacts rows use matched zoom navigation on iOS 18+, disabled when
Reduce Motion is enabled. `ContactDetailScreen` is constructed by a factory
(`contactDetail(for:)`) so each push gets a fresh VM — never rely on SwiftUI
view identity to reset it (regression-tested). Edit Contact is the narrow
exception: Contact Detail builds its view model once at Edit and holds it as
child-local state inside the same tab `NavigationStack`; the tab path
continues to own the Contact Detail push, and Back (or Discard) clears that
state before returning through that path. Overdue and Upcoming rows are the other
exception, and a newer one (round 12, reversing R52): neither pushes to
Contact Detail any more, so matched zoom does not apply to either — see
items 1 and 2 below, and R52, for the tap-opens-channel model that replaced it.
Both screens render via `List(.insetGrouped)` rather than `ScrollView` +
`FondestCard` (round 12) — `.swipeActions` only works inside `List` — reusing
the app's existing tokens and `SectionHeader` primitive as the `Section`
header content so the sectioned-card look survives the migration; a
`.safeAreaInset(edge: .bottom)` on each `List` keeps the last row and the
Overdue footer clear of the floating/minimizing tab bar, which `List`,
unlike the old `ScrollView`, does not reserve space for on its own.

1. **Overdue (Home)** — overdue contacts sectioned by priority tier. Row: photo, name, "Xd overdue", a decorative channel glyph (it opens nothing by itself — see Tap, below). Swipe right (leading edge): **Caught up**. Swipe left (trailing edge): **Snooze**. Both are native `List`/`.swipeActions` (round 12, reversing R52 — see that entry for why per-row buttons came first and why they were undone before shipping), tinted `accentInk`/`muted` to match the checkmark/clock icons they replace, and reachable through the VoiceOver rotor under the same spoken names (`"Mark <name> caught up"`, `"Snooze <name> 1 week"`) the buttons carried. **Tap** opens the contact's preferred channel (TF-08): the app builds the link with `DeepLinkBuilder`, iOS opens it, and only after iOS reports the open worked does the tap count as caught up (`SchedulingPass.Interaction.opened`, logged as `reminder_tap`, shown as "opened"). A failed open, an invalid value or an in-person contact shows a native `.alert` with one OK button and logs nothing. This replaces the earlier tap-to-Contact-Detail push (round 12); Contact Detail stays reachable through the Contacts tab, and no long-press fallback was added to recover the lost route — nothing in the accessibility suite or this doc depended on it. Footer reads "Next reminder: <day, time>", the earliest pending cadence slot still ahead among the listed contacts, and is absent when there is none (TF-07g, R11). The digest-time row and the footer sentence were removed (owner ruling 12, 2026-10-15: https://github.com/consideratesoftware/FondestMobileApp/pull/63#issuecomment-6198010966). Empty state: "All caught up." No merged-group indicator on this row (staged review round 11 — an earlier draft of this row carried one, directly competing with the name for width): merge provenance lives on the **Merge Duplicates** screen alone, by decision, because it's identity-management information and no other surface asks the user to act on it.
2. **Upcoming** — reminders in the next `digestHorizonDays` (7/14/30, user-set), grouped by day, from **persisted** `ScheduledReminder` rows via `ValueObservation` (R10). Rows show contact, channel, kind tag (birthday/anniversary), scheduled time. A cadence row's second line (`"every 2 weeks"`, etc.) is gone (Sid's call, round 12, after the same screenshot round that reversed R52): `time` already answers "when," so cadence restated it rather than adding a new fact — the same "one fact too many" shape Overdue's own row trimmed in round 11, just reached by a different route (an earlier round-12 call had left it in, reasoning the code alone didn't show the redundancy; the screenshot did). An occasion row's second line (its occasion name) is unaffected — that line is Upcoming's only "why," not a second "when." The spoken label mirrors this exactly (`UpcomingRowState.accessibilityLabel`); `cadenceText` stays a populated field on the row model, just unread by both the view and the label now. Swipe right (leading edge): **Mark caught up**, cadence rows only, native `.swipeActions` (round 12, reversing R52) — an occasion row (birthday/anniversary/custom) has no swipe action at all, since `markCaughtUp`/`SchedulingPass.recordInteraction` only ever clear a *cadence* reminder and there is nothing true and useful for the control to do on one (recorded here, staged review round 9; unchanged by round 12 — `UpcomingRow`'s `CaughtUpSwipeAction` still gates on `row.kind == .cadence` for exactly this reason). No swipe-left action: Upcoming has never carried a Snooze control of its own, and round 12 did not add one. **Tap** opens the contact's preferred channel, identically to Overdue (see item 1 and R52) — this replaces the earlier tap-to-Contact-Detail push; Contact Detail stays reachable through the Contacts tab. The former inert nav-bar Horizon control is removed; the real horizon editor landed with persisted Reminder Windows in TF-05.
3. **All Contacts** — every active local contact, including untracked rows from
   the first import so a fresh production launch is immediately useful; system
   search-role destination on iOS 18+ with `.searchable` scoped to this screen,
   native `ContentUnavailableView` search/empty states, sections by priority
   tier, tap → Contact Detail. Merged cards stay individual rows; a card
   whose group has another active card shows a "merged" tag, spoken
   "<name>, merged" (TF-10). TF-03 adds the
   tracked/all filter alongside reconciliation so users can narrow the list
   without hiding a first import by default.
4. **Contact Detail** — hero (photo/name/priority), cadence card (cadence, **live** next reminder, last interaction, status; the pending cadence row's time, TF-07g), channel card with a working "Open [channel]" button (hidden for in-person) and a Change control (TF-09) that opens a sheet: "Use default", each default-choice channel the card can fill, and In person, actions: **Caught up** (logs + reschedules), **Snooze 1 week**, **Log other channel…**; interactions list (last 8); Fondest-local notes with "private to Fondest" footnote; **Edit contact** (→ screen 5); reminder-window override entry (TF-05: a "Reminder window" row, shown only for an active, tracked contact with a cadence, opens a fresh editor on Change; "Use default window" clears the override). A card in a merged group opens as the group (TF-10): the primary's cadence, reminders and actions, the latest interaction across the cards, the last 8 interactions across the cards, and a static "Merged with A and B" line. Edit asks "Edit which card?" in a sheet with one button per card (a same-name card adds its first phone or email) and edits only that card.
5. **Edit Contact** — real form (`TextField`s) mirroring system-contact fields: name, phones and emails (TF-09). Postal addresses go to V1.1 and dates to PR30. Save = partial-field `CNSaveRequest` write-back of touched fields only, shown only while the form has a change; while it does, Cancel replaces Back and asks before discarding, so an escape route is always on screen. Fondest-local `notes` visible but labeled not-written-back. Write-permission-denied state links to Settings.
6. **Merge Duplicates** (Settings entry), as built by TF-10. A **Merged** section lists each group with 2 or more active cards, face first, with **Unmerge** (the Undo: it deletes the group, and each card schedules alone again). **Suggestions** are ranked candidate pairs (§7 heuristic), minus archived cards, pairs already in one group and skipped pairs. Each card shows both tiles with their cadence or "Not tracked", and the user picks the primary. The default primary is a card that is already a group's face, else a tracked card, else card A. When one card is in a group whose face is neither card, the card says the face stays primary, and Merge keeps it unless the user picks a tile. **Merge** writes the group through `SchedulingPass.regroup`, with every active card already in either card's group. **Skip** stores the pair key (the 2 local contact ids, sorted and joined by "|") in `DismissedDuplicatePair`, so the pair never comes back, and runs no pass. **Link two contacts** opens a searchable sheet; picking 2 cards and tapping Link adds them as a "picked by you" card at the top, confirmed with the same Merge. While locked (TF-14), Merge, Skip, Unmerge and Link open the paywall and write nothing. A failed group write shows an alert with OK; a failed pass after the write is logged, and the next foreground `runFull()` repairs it.
7. **Settings** — Reminder windows (→ screen 9), quiet hours, occasion notification time, Upcoming horizon, digest preview, Find duplicate contacts, notification row in 3 states (not determined: "Turn on notifications", which raises the system prompt once; denied: "Notifications off. Open iOS Settings", which opens the app's notification settings in iOS Settings; authorized: "Notifications on" as status text, with no button), entitlement card (trial countdown / unlock / restore purchases / tip jar, Phase 2), **Export my data** (a JSON file of every table, handed to the share sheet; Save to Files is one choice), **Delete everything** (asks first, then wipes the database, every notification and the caches, keeps only the trial start, and returns to onboarding; TF-15), Transparency screen, "Behind the App" (journal link — the app's one outbound *user-initiated* Safari link; it does not violate §11 because it's `openURL` to the system browser, no in-app networking), Contact support (mailto with prefilled diagnostics; built and tested, and hidden until the owner supplies a support address, which TF-15 left unset), **People** (TF-11): a Contacts access row, a Calendar row (TF-12), and "Choose people to keep in touch with", which opens the starter picker. The Calendar row has no stored on/off; the iOS permission is the switch. Not determined: "Add birthdays from Calendar", which raises the system prompt and, after a grant, runs the foreground pass. Denied or write-only: "Calendar birthdays off. Open iOS Settings". Restricted: "Calendar access restricted" as status text. Full access: "Calendar birthdays on" as status text. A launch with no Calendar source shows no row. Both replace the inert Onboarding preview row (R11). The picker shows the limited note under Limited access. With Contacts access off (not determined, denied, or restricted), its empty state reads "Fondest can't see your contacts. Go back and turn on Contacts access to choose people." The People card sits below Reminders.
8. **Onboarding**. 5 steps (TF-11, Calendar in TF-12). `onboardingStep` is derived on every launch from Contacts authorization and the import result, so a relaunch resumes with no new schema. `onboardingCompletedAt` is the last write.

   - **Concept.** "Who have you been meaning to call?" and "Get started". Nothing asks for a permission on this screen.
   - **Contacts.** The Contacts pre-prompt (TF-02), then the system prompt, then the import. A successful import moves to the starter step. It does not complete onboarding. A failed import stays on this step so retry can resume it. "Continue without contacts" completes onboarding and skips the starter step.
   - **Starter.** "Who do you want to keep in touch with?" Pick 1 to 3 imported contacts, or choose "Skip for now." A new pick starts at every 2 weeks. The presets are weekly, every 2 weeks, monthly, and quarterly. The list is sorted by name and searchable. The importer's channel shows read-only, and there is no channel picker here (R58, TF-09). Done saves the picks and completes onboarding once every pick is saved. Skip writes nothing and completes onboarding.
   - **Notifications.** Shown after the starter step's Done or Skip when the app has a notification seam, at least 1 contact is tracked, and notification permission is undecided. It names the starters. "Turn on notifications" raises the iOS prompt once. A grant, a denial, a failed request, and "Not now" all complete onboarding. "Not now" never prompts. Nothing is scheduled while the step shows, because the completion pass runs after the answer. A relaunch resumes at the step while permission is undecided. If the tracked read fails, the step is skipped, and the Settings row still offers "Turn on notifications". Its second line says "You choose when reminders can arrive in Settings. You can turn them off any time in iOS Settings."
   - **Calendar.** Shown last, after the starter step or the notification step, when the app has a Calendar source and Calendar permission is undecided. It uses the Settings Calendar row's copy. "Add birthdays from Calendar" raises the iOS prompt once; "Not now" never prompts. A grant, a denial, a failed request, and "Not now" all complete onboarding, and completion's pass reads Calendar birthdays first. "Continue without contacts" skips it, since no contact could match.
   - **Completion.** The starter step's Done or Skip, or the last shown step's answer (notification or Calendar), writes `onboardingCompletedAt`, last. If that write fails, the flow returns to the Contacts step with "Finish setup", whose status line reads "Contacts were imported, but Fondest couldn't finish setup. Tap Finish setup to try again." Picks already saved stay. After Done or Skip, and after a successful "Finish setup" retry, Fondest runs one reconcile pass, so contacts added in the Contacts app during the starter step are imported. "Continue without contacts" runs no reconcile pass.
   - **Launch.** The splash stays up until Contacts authorization picks the first onboarding step. A resumed launch never shows the concept screen.
   - **Limited access.** On a fresh install under limited access the starter list is the shared contacts. After a downgrade, contacts imported earlier stay and are offered too (§7). The starter step notes that Fondest can see only the contacts the user shared, and where to share more. The note has no button.
   - **Settings re-entry** is item 7.
9. **Reminder Windows** (pushed from Settings; promoted to a first-class Features folder, decision #33) — **live editor**, not the shipped display-only mock (R9): day pills toggle `allowedDaysMask`, time ranges add/edit/remove with overlap validation, quiet-hours editor (wrap allowed), zero-capacity configs refuse to save with inline error, writes through `ReminderWindowRepository` and triggers `SchedulingPass.runFull()` (the original spec; TF-05 status below). **TF-05 status:** the editor is live for the global window and for each contact's override. Save is an explicit toolbar button and dismisses on success. Save writes nothing and refuses, with an inline message, when validation fails, when allowed ranges overlap (touching ranges are fine), when quiet start equals quiet end, or when no reminder could fire. The banner scrolls to the center of the screen, focus moves to it, and VoiceOver then announces it. "+ Add range" and Remove announce the change, for example "Range 2 added, 10:00 PM to 11:00 PM" and "Range 2 removed. 1 range left." An unchanged Save on a contact with no override closes without writing. "+ Add range" adds a one-hour range that starts at the latest range end, clamped to 23:59 and shown in the locale's time format ("11:59 PM" in en_US, "23:59" in a 24-hour locale). It is disabled when the latest end is already 23:59, and its hint gives that time in the same format. Wrapping quiet hours are allowed. A wrapping allowed range is refused. The editor never changes a timezone. Leaving with unsaved edits discards them without a prompt (owner ruling 2, 2026-10-11: https://github.com/consideratesoftware/FondestMobileApp/pull/63#issuecomment-6170431309). Save and "Use default window" run the pass before the editor closes (`runFull()` for global, `run(for:)` for an override). While the pass runs, the form is one group, disabled and at 0.5 opacity, which dims the "Use default window" button with it. Save is disabled and reads "Saving…". If the write lands but the pass fails, the editor stays open and shows "Saved, but reminders couldn't update. They'll refresh next time you open Fondest." in the inline banner. Its test pins are listed in the Reminder Windows row of `ios/docs/accessibility.md`. Save retries; back leaves. After a failed reset, the contact follows the default window and the form shows it. If the default window couldn't be re-read, the form shows it as the editor last read it. Edits made before the reset are discarded. Save with no further edits reruns the pass and writes no override. Edits made after the reset save as a new override.

Plus **Transparency** (static, shipped) under Settings: plain-language privacy proof with 3 rows that open Safari with `openURL`: the repository, `ios/README.md` (build steps) and `scripts/check-no-network.sh` (R15, closed by TF-15).

**Widget family (Phase 2, §14):** small (top-3 overdue), medium (top-5 + per-icon deep links via `widgetURL`), Lock Screen circular/inline count. Reads a **read-only GRDB connection** on a shared App Group container (`group.com.consideratesoftware.fondest`); main app calls `WidgetCenter.shared.reloadAllTimelines()` after every SchedulingPass. No network, no new permissions.

**Design system:** `FondestDS` tokens (colors incl. WCAG-checked pairs in
`FondestPalette.contrastPairs`, typography, spacing) + primitives (`Avatar`,
`ChannelGlyph`, `Tag`, `Wordmark`, `FondestSegmentedControl`) and
availability-gated platform-effect modifiers. Native navigation titles and
empty states replace the Phase 0 custom-nav imitation. Liquid Glass is reserved
for the selected functional control and system chrome; content cards do not
become glass. Rule: **no inert interactive-looking controls in shipped UI** —
every stub is enumerated in §19 and each Phase 1 PR must wire or remove the
stubs in the screens it touches.

**Accessibility is release-blocking and reviewed on every PR.** As of 2026-08-02 the automated audits no longer run on pull requests: the 1x audit runs on merges to `main`, while the 5x stress sweep runs nightly and on demand before a release (both use `macos-latest`; repeated real sweeps averaged 33 minutes at 10x billing, and a flake previously blocked unrelated PRs). UI pull requests require the App-authored `Regards staged review`, including `pr-accessibility`, and focused tests for the affected flow. The manual VoiceOver smoke below is recorded in `TESTFLIGHT_PLAN.md`'s "Pre-release device pass" and is not a merge gate (owner ruling, 2026-10-28). Repeated 5x local sweeps are not a routine PR gate; post-merge 1x and nightly 5x automation own broad flake detection, and `ios/scripts/audit-stress.sh` is reserved for investigating a reproduced failure or validating an explicitly requested release candidate. A release requires a green 5x sweep run via `workflow_dispatch`. `FondestAccessibilityTests` runs `performAccessibilityAudit()` per screen; structural categories (`elementDetection`, `sufficientElementDescription`, `trait`) gate today; sensory categories (`contrast`, `hitRegion`, `dynamicType`, `textClipped`) are carved out until PR34 flips `structuralAuditCategories` → all categories (tracked in `ios/docs/accessibility.md` "Sensory-audit carve-outs"). Every screen has a row in that doc's audited table, including Edit Contact (R16). Manual VoiceOver smoke (`ios/docs/accessibility-smoke.md`) is run once in the pre-release device pass (owner ruling, 2026-10-28); it does not hold a merge. On a PR the gates are the staged accessibility review and the focused regressions; the broad automated audits above gate the release. Dynamic Type through `accessibility5`, Reduce Motion respected (splash already does), 44×44pt targets.

## 11. Privacy & security — verifiable, not marketing

The claim: **"no data collected, no call-home, ever."** Stacked technical, legal, and transparency guarantees make it provable.

### Data handling inside the app

1. **Contacts access is read + scoped-write, always local.** Read: name, photo, phones, emails, postal addresses, birthday, anniversary dates, system identifier. Write: only user-edited fields via `CNSaveRequest`, never deletions/bulk/merges. `CNContactBirthdayKey` and `CNContactDatesKey` are read for occasion reminders and never stored (TF-12). `NSContactsUsageDescription` mentions in-app editing and the birthday and date read (R17, TF-09 and TF-12), for informed consent.
2. **Minimum necessary fields imported.** Nothing beyond the list above.
3. **Calendar access optional, local-only, read-only.** iOS 17 key: `NSCalendarsFullAccessUsageDescription` (added in TF-12). Full access is the only level that can read events; the app never writes to a calendar. Denial/revocation never breaks the app; birthdays fall back to Contacts.
4. **All data at rest encrypted.** iOS: `NSFileProtectionCompleteUntilFirstUserAuthentication` on the DB (shipped in `DatabaseFactory.makeDatabase()`). Android: SQLCipher + Keystore.
5. **Data export / delete.** Export hands a JSON file of every table to the share sheet; "Delete everything" wipes the database, notifications and caches, keeps only the trial start, and returns to onboarding.
6. **Permission transparency.** Pre-prompt screens before each system prompt explaining exactly what we read and why.
7. **Contact names surface in more than one on-device channel, never off it.** Notification copy (§9: *"Time to catch up with Leia."*, *"Leia, Luke, Padmé, and 2 more are overdue."*, *"🎂 It's Leia's birthday today."*, *"It's Leia's anniversary today."*, *"<label> today: Leia."*; first names since TF-12) and VoiceOver row-action announcements (e.g. "Marked Leia Organa caught up," §14 PR22) both speak or display a contact's name — still local rendering and system TTS, not a new data flow.

### Technical anti-call-home guarantees

**Android — nuclear tier:** no `android.permission.INTERNET` in the manifest → the kernel denies socket creation to the app's UID. Rules out any networked SDK forever. Enforced in code review + the `android-manifest-guard` CI job (`scripts/check-android-manifest.sh`), which also requires the app manifest's `tools:node="remove"` strip lines so a library-injected permission dies at manifest merge.

**iOS — strongest available:**
- No networking symbols in our modules; **CI-enforced** by privacy-grep (§5). StoreKit is OS-provided and exempt.
- ATS pinned in `ios/project.yml` (do not loosen):
  ```yaml
  NSAppTransportSecurity:
    NSAllowsArbitraryLoads: false
    NSAllowsArbitraryLoadsInWebContent: false
    NSAllowsLocalNetworking: false
  ```
- No networking background modes. No `AppTrackingTransparency` code at all (nothing to track).
- `PrivacyInfo.xcprivacy` (at `ios/Fondest/PrivacyInfo.xcprivacy`): `NSPrivacyTracking=false`, zero tracking domains, zero collected data types. **Before Phase 3 submission, populate `NSPrivacyAccessedAPITypes` with required-reason entries for what we actually touch** (file-timestamp APIs via SQLite/GRDB; `UserDefaults` if Phase 2 uses it — verify the then-current category list and reason codes against Apple's documentation at submission time; R18).
- **Committed `Package.resolved`** pinning GRDB (R21): an app whose privacy story includes "audit the source" must have reproducible dependencies. Bumps are deliberate PRs (§21).

### Legal / store declarations

- **App Store nutrition label: "Data Not Collected"** across every category ("collected" = transmitted off-device; local processing of the user's own data is not collection under Apple's definition).
- **Play Store Data Safety:** "No data collected / no data shared"; on-device sensitive-data access disclosed as staying on-device.
- False declarations are rejection offenses — these must be exactly right, and they can be, because they're true.

### Transparency artifacts

1. **Source-available on GitHub** under PolyForm Noncommercial 1.0.0 — auditable by anyone; we say "source-available," never "open source" (OSI accuracy).
2. **Exodus Privacy report** per Android release.
3. **Network-capture demo** — Proxyman/Little Snitch video of a full session showing zero outbound connections beyond StoreKit; refreshed per major release (§21).
4. **Reproducible Android builds** documented in-repo.
5. **In-app Transparency screen** (shipped) restating all of this in plain language with working links (R15).
6. **Privacy Guides submission** post-launch (their license preference is OSI — make the case honestly, accept the outcome).
7. **Third-party audit** (Cure53/Trail of Bits class) as a "once revenue justifies it" stretch goal.

### What we explicitly do NOT claim

- That Apple/Google collect no OS-level telemetry about the app (outside our control).
- Any official "certification." The artifacts above make the promise *verifiable*; that's the whole claim.

## 11a. Support & feedback

All backend-free: `support@` via Cloudflare Email Routing with an in-app `mailto:` (pre-filled subject `[Fondest {version} / {OS} / {device}]`, user-reviewed diagnostic body — the privacy-compatible alternative to Crashlytics); public GitHub Issues as bug tracker + roadmap board (Shipped / In Progress / Considering / Not Doing); respond to every store review in year 1. No help-desk SaaS, no in-app chat, no automated crash reporting — each would break the posture. Community channel only at ~500+ active users.

## 11b. Build-in-public journal

Documented on Substack (sdahiya.substack.com), biweekly baseline plus event posts on milestones, from before the first commit through post-launch.

**State as of 2026-07-01:** 3 posts published — #1 "Why I'm building Regards in the open" (Apr 15), #2 "The apps that came before Regards" (May 5), #3 "Designing reminders that respect your time" (May 12). Silent since. Post #4 (the audit-helper story) drafted but unpublished. Posts are canonical on Substack; `journal/` is gitignored scratch space for drafts.

**The restart calendar, drafts, and per-post outlines live in
`journal/SCHEDULE.md`** (local, not committed). Its former July–October dates
were tied to the expired launch anchor and must be rebaselined from the
internal/external TestFlight gates before publishing new commitments.

**Editorial voice:** what I'm building and why — never what others get wrong. Appreciative, factual comparisons only. Every post links the repo, the app (once live), and 1–2 prior posts. Writing follows Sid's WRITING RULES doc (hard bans: em dashes, negative-parallelism reframes, analogies, metaphor verbs, throat-clearing, rule-of-three padding; numerals for numbers). Realistic target: ~400 subscribers at month 12; conversion beats list size.

**Integration:** Settings → "Behind the App"; store listings link the journal; README header links it; landing page above the fold.

## 12. Module / package layout

### iOS — as built today + planned additions (single Xcode project via XcodeGen)

```
ios/
  project.yml                     — XcodeGen source of truth; NEVER hand-edit the xcodeproj
  Fondest/
    App/                          — FondestApp (@main), AppEnvironment (DI), typed tab/intent router,
                                    tab root, screen factories
                                    [Phase 1C adds: SchedulingPass]
    Domain/                       — pure Swift, CI-guarded (§5)
      Contact.swift, ContactGroup (in Contact.swift), ScheduledReminder.swift, ScheduleSnapshot.swift,
      InteractionLog.swift, UserProfile.swift, ReminderWindow.swift,
      TimeOfDay.swift, DayOfWeek.swift, Contact+Accessibility.swift
      Channels/                   — Channel.swift, ChannelCatalog.swift, DeepLinkBuilder.swift
      Reminders/                  — ReminderEngine.swift, MonthDay.swift, DuplicateDetector.swift
    Data/                         — DatabaseFactory, DatabaseMigrator (v1, v2…), Records, Repositories,
                                    MockRepositories
    Platform/
      AppIntents/                 — iOS 26 local open-section App Shortcut
      Contacts/                   — ContactsSource (CNContactStore adapter), ContactsImporter
                                    [PR21 adds reconciliation; PR27 adds ContactsWriter]
      Notifications/              — [PR24, TF-06] NotificationScheduling.swift: the 6-member protocol and
                                    UserNotificationsAdapter (permission, categories, action decoding). The only
                                    file that names UNUserNotificationCenter. The scheduling members
                                    landed in TF-07e3; SchedulingPass calls them (TF-07e slice 4).
      Calendar/                   — CalendarSource (EventKit, read-only birthdays; TF-12)
      DeepLinks/                  — [PR26] DeepLinker (UIApplication.open)
      Billing/                    — StoreKit 2 billing (StoreKitBilling, the only StoreKit import)
    DesignSystem/                 — FondestDS tokens, FondestColors (+contrastPairs), Primitives/,
                                    availability-gated navigation-transition effects
    Features/
      Overdue/  Upcoming/  Contacts/  ContactDetail/  EditContact/
      MergeDuplicates/  ReminderWindows/  Onboarding/  Settings/ (incl. TransparencyScreen)
      Shared/                     — FondestSegmentedControl etc.
      Paywall/                    — lifetime unlock sheet and the purchase view model
    Resources/                    — Info.plist (generated), Assets.xcassets
    PrivacyInfo.xcprivacy         — privacy manifest (note: lives at Fondest/ root, not Resources/)
  FondestWidget/                  — [PR31] WidgetKit extension target (App Group, read-only DB)
  FondestTests/                   — swift-testing unit bundle (Domain, Data, Platform fakes, VMs)
  FondestAccessibilityTests/      — XCUITest audit bundle (post-merge 1x; nightly/release 5x)
  docs/                           — accessibility.md, accessibility-smoke.md, modern-ios.md
  scripts/                        — audit-stress.sh (on-demand flake investigation / release helper)
```

Each screen folder owns `*Screen.swift` + `*ViewModel.swift` where stateful. All feature code talks to `any *Repository` protocols — never concrete GRDB types — so the mock↔production swap stays a one-line change in `FondestApp`.

### Android (follow-on; unchanged plan)

```
:app  :feature:{overdue,upcoming,contacts,contact-detail,edit-contact,merge-duplicates,onboarding,settings,paywall}
:widget  :domain (pure Kotlin port of iOS Domain + same tests)  :data (Room+SQLCipher)
:platform:{contacts,calendar,notifications,deeplinks,billing}
```

## 13. Testing strategy

**Shipped suites (census 2026-08-09):** the unit target executes 266 tests across ReminderEngine, annual recurrence, DST, reminder-window validation, Contacts import, repositories and migrations, production launch coordination, duplicate detection, deep links, App Intent routing, feature load states, contact accessibility, color and asset hygiene, and Overdue, Upcoming, All Contacts, and Merge Duplicates ViewModel behavior. The accessibility target has 29 XCUI tests: screen audits plus navigation, layout, launch-recovery, and accessibility-contract regressions. The unused general UI-test placeholder target and its one placeholder unit test were removed in TF-01 (R22). TF-05 (PR23) adds the reminder-window suites: `ReminderWindowOverrideContractTests` (both backends), `UpcomingViewModelWindowTests`, `ReminderWindowsViewModelTests`, `ReminderWindowsViewModelEditingTests`, `ReminderWindowsViewModelOverrideTests`, `ReminderWindowPersistenceTests`, `ContactDetailViewModelWindowGateTests`, `ReminderWindowsScreenAnnouncementTests`, and `ReminderWindowsScreenReappearTests`, plus the XCUI tests in `ScreensAccessibilityTests+ReminderWindows.swift` and `ScreensAccessibilityTests+ContactWindow.swift`. The counts above are dated 2026-08-09 and are not recounted here.

**Standing requirements:**

- **Domain: exhaustive unit coverage, CI-enforced floor.** The unit-tests job enforces ≥95% line coverage on `ios/Fondest/Domain/**` via `xccov` (the v0.5 "100%" aspiration meets reality at 95% + mandatory tests for every listed edge case). The floor may only go up.
- **Engine edge cases that MUST have tests after PR16** (each currently missing and each guards a shipped or latent defect): a window **on** a DST transition day (US 2026 transitions Mar 8 / Nov 1 are Sundays — the shipped tests use weekday-only windows and dodge the bug; add Sunday-inclusive windows and a synthetic zone like `Australia/Lord_Howe` for the 30-min case), fall-back duplicated-hour disambiguation, spring-forward nonexistent slot-start, midnight-boundary walk, contiguous-range collapse, wrap-rejection validation, degenerate-window → nil, quiet-hours-consume-everything → nil, same-day-late occasion fires today, slot-start snapping equality.
- **Deep-link parametric completeness:** one case per `Channel` (a test asserts the parametric list covers `Channel.allCases`), plus the property `isValid ⟹ build != nil` for every link-bearing channel, plus the specific regressions: facetime-email, m.me URL, `@handle` telegram, non-http custom scheme.
- **SchedulingPass (PR25, TF-07c):** a counting repository wrapper over both backends (`SchedulingPassFixture.swift`). `SchedulingPassRunFullTests` covers idempotence (`runFullTwiceIsNoOp`), zero capacity, including a zero-capacity window with a due row (`zeroCapacityWithADueRowCancelsAndRecords`), and orphan cancellation. `SchedulingPassCorruptRowTests` covers an undecodable contact and an undecodable reminder row; the reminder row skips only the orphan sweep (`corruptReminderRowSkipsOnlyTheOrphanSweep`). `SchedulingPassCadenceCycleTests` covers the caught-up cycle and a failed caught-up keeping its snooze floor. `SchedulingPassSnoozeWindowTests` covers the window-resolved snooze, the per-run zone (R55), a sub-second floor resolving the same on the next run (`subSecondFloorResolvesTheSameOnTheNextRun`), and a snooze spent once its slot has started (`snoozeIsSpentOnceItsSlotHasStarted`). `SchedulingPassOccasionTests` covers occasion quiet hours and contract 6. `SchedulingPassTriggerTests` covers the trigger wiring, including an override reset (`overrideResetRunsThatContact`). `SchedulingPassTriggerOrderTests` covers the order of the launch, foreground, and onboarding runs, and `productionRuntimeWritesNoOccasionRows` covers the production runtime. `ReminderEngineInProgressSlotStartTests` and `OccasionFireDateTransitionPinTests` pin the DST cases (R63). TF-07e slice 4 tests the OS half in `SchedulingPassNotificationTests` (delivery once, failures, permission), `SchedulingPassNotificationDiffTests` (the diff, digest identity, the 60-request cap), and `SchedulingPassNotificationPlannerTests` (copy and grouping). `NotificationWiringTests` covers the runtime and in-app grant wiring. The editor's reschedule outcome is covered by `ReminderWindowsViewModelRescheduleTests` and `ReminderWindowsScreenAnnouncementTests`, and the failing-pass trigger cases are in `SchedulingPassTriggerTests`. Pins: `saveAfterAFailedResetRetriesTheReschedule` (variants `passFails` and `globalReadFails`), `failedRetryAfterAResetStaysOwed`, `savingCueShowsWhileThePassRuns`, `saveAfterEditThenFailedReadResetStoresNoOverride`, `failedReadResetShowsTheDefaultWindow`, `editAfterFailedReadResetSavesAnOverrideFromTheDefault`, and `saveAfterFailedSaveWritesTheNewerEdits` (`ReminderWindowsViewModelRescheduleTests`); `caughtUpWithTheOldSlotAheadGetsAFreshRowLater` and `cancelledRowDoesNotBlockTheNextOne` (`SchedulingPassCadenceCycleTests`). TF-07d (`recordInteraction`): `caughtUpReschedulesInTheSameCall`, `failedCaughtUpKeepsSnoozeFloor`, `loggedInteractionSurvivesAFailedReschedule`, `recordInteractionLogsEveryChannel`, `inAppActionsStayOpenForUntrackedActiveContact` (`SchedulingPassCadenceCycleTests`); `caughtUpDuringInFlightSnoozeIsNotLost`, `caughtUpDuringInFlightSnoozeWithNoExistingRow`, `concurrentCaughtUpsLeaveOneNextCycleRow` (`SchedulingPassCaughtUpTests`); `caughtUpSweepsANonCanonicalCadenceRow` (`SchedulingPassCaughtUpTests`): a behavior change from the old `caughtUpNeverTouchesNonCanonicalCadenceRow` pin, because the same-span sweep now cancels the stray row. `failedLogDoesNotResurrectALingeringCaughtUpRow` and `recordInteractionLeavesNoPendingRowWithoutCapacityOrEligibility` (`SchedulingPassCadenceCycleTests`, both backends) pin a lingering cleared row and a snooze left with no capacity or eligibility. The R60 cases are `compensationCannotRevertNewerCatchUp` (`interleave: .runFull` and `.snoozeThenCaughtUp`). Liveness pins for the lock: `concurrentMixedMutationsAllComplete` and `cancelledWaiterDoesNotStrandTheLock`. The notification and eligibility tests are `notificationCaughtUpForContactUntrackedMidActionLogsNothing` and `contactReadFailureAfterTheTransitionRestoresTheSnooze` (`NotificationActionHandlingTests+Launch.swift`), `requireCadenceEligibleRefusesBeforeAnyWrite` (`InteractionLoggingTests`), and `passWritesCadenceRowExactlyForEligibleContacts` (`ContactCadenceEligibilityTests`). `neverContactedAnchorIsCreatedAt` and `cadenceDueInsideTheCurrentSlotWaitsForTheNextSlot` (`SchedulingPassRunFullTests`) pin the anchor and slot rules on the pass. `markCaughtUpDoubleFailureOnRestoreStillReportsFailure` (`ContactDetailViewModelFailurePathTests`, `UpcomingViewModelRaceTests`, and `OverdueViewModelActionTests`) pins exception 1. `SchedulingPassGroupTests` (and `+Regroup`) covers group collapse (TF-10): one row per group, the member-max anchor, a member's actions on the group row, the `run(for:)` group scope, and the merge and unmerge cycle carry. TF-07e slices 1 and 2 add: `fetchScheduleMatchesFirstObservedSnapshot` and `fetchScheduleThrowsWithoutWindowRow` (`ScheduleFetchContractTests`); `storeChangeArchiveCancelsTheRowWithoutAForeground` and `replayedStoreChangeIsFollowedByAPass` (`AppLaunchCoordinatorReconciliationTests`); `passNeverSubscribesToTheScheduleObservation` (`SchedulingPassRunFullTests`); `sameDayLateOccasionIsWrittenFired` (`SchedulingPassOccasionTests`); and `dueRowsAreMarkedFiredAtRunStart`, `zeroCapacityRoundTripDoesNotRefireThePastSlot`, `oneDayCadenceOnAFallBackDayDoesNotReNag`, `oldCycleFiredRowIsReplacedAfterAMissedReschedule`, `firedOccasionSurvivesAClockRollback`, `failedRescheduleAfterCatchUpOnAFallBackDayStillNotifies`, `failedLogRestoresAFiredRow`, `joiningTheSlotInProgressWritesAFiredRow`, `firedCadenceRowSurvivesAClockRollback`, `joinedCadenceRowSurvivesAClockRollbackBeforeItsDueTime`, and `windowEditThenClockRollbackDoesNotReArm(probe:)`, renamed in round 12 from `windowEditThenClockRollbackReArmsOnce` (the R68 pin, both probes: `newSlotLaterTheSameDay` and `newSlotTheNextDay`) (`SchedulingPassFiredRowTests+Cycle`); `caughtUpClearsAFiredCadenceRow` (`SchedulingPassCadenceCycleTests`). TF-07e slice 2 also adds: `occasionRolloverThenClockRollbackDoesNotReArm`, renamed in round 12 from `occasionRolloverThenClockRollbackReArmsOnce` (the R69 pin, flipped), and `cancelledNextYearOccasionRowDoesNotReArmAfterARollback`, renamed in TF-07f from `cancelledNextYearOccasionRowReArmsOnceAfterARollback` (the narrowed R69 pin, flipped) (`SchedulingPassOccasionRolloverTests`); `dueRowOfAContactThatLostItsCadenceStaysFired`, `returnedCadenceDoesNotReNagAfterAFiredRow`, `orphanSweepFiresADueRowAndCancelsAFutureOne`, `orphanRowDueExactlyNowIsFiredNotCancelled`, `reTrackedContactIsNotNotifiedAgainForItsFiredSlot`, `orphanSweepFiresADueOccasionAndCancelsAFutureCadenceRow`, and `lengthenedCadenceStillOverdueKeepsTheFiredRow` (`SchedulingPassCancellationTests`); `runForOneContactMarksOnlyThatContactsDueRowFired` (`SchedulingPassRunForScopeTests`); `storeChangeBeforeReadyDoesNotRunThePass` (`AppLaunchCoordinatorReconciliationTests`); `zeroCapacityContactKeepsOccasionRows` and `neverNotifyingOccasionDueNowIsWrittenFired` (`SchedulingPassOccasionTests`, an extension in `SchedulingPassOccasionTests+ZeroCapacity.swift`); and `firedRowWithAnOverrideWindowSurvivesAClockRollback` (`SchedulingPassFiredRowTests`). Slice 2 renames `zeroCapacityWithADueRowCancelsAndRecords` to `zeroCapacityWithADueRowKeepsItFired` (`SchedulingPassRunFullTests`), because the due row now stays fired. Round 12 (the v4 cycle) adds `cadenceEditThenClockRollbackDoesNotReArm`, `shortenedCadenceThenClockRollbackDoesNotReArm`, `preV4CadenceRowGetsItsCycleOnTheFirstRun(state:)`, `snoozedRowIsNotRewrittenByTheNextRun`, and `firedOccasionSurvivesAClockSetBackAYear` (`SchedulingPassFiredRowTests+Cycle`). `dueRowIsRederivedWhenTheCadenceLengthens` (`SchedulingPassRunFullTests`) now also checks the stored cycle, and `lengthenedCadenceStillOverdueKeepsTheFiredRow` (`SchedulingPassCancellationTests`) now expects the stamped cycle. The Snooze test is `snoozedRowIsNotRewrittenByTheNextRun`, which checks the stored cycle and the write count. `snoozeSurvivesRunFull` (`SchedulingPassSnoozeWindowTests`) also fails if Snooze stores no cycle, because the next run rewrites the row with one. Round 13 adds `cadenceEditThenClockRollbackBeforeTheFirstRunReArmsOnce` (`SchedulingPassFiredRowTests+Cycle`; the pin for the second rollback exception in §9 "Notification fired") and `fastClockPastAnOccasionThenCorrectedDoesNotReArm` (`SchedulingPassOccasionRolloverTests`; owner answer, 2026-11-09), and `oldCycleFiredRowIsReplacedAfterAMissedReschedule` now seeds a stale cycle. The verifier gap tests are `zeroCapacityRecordsExactlyTheEligibleContacts(scenario:backend:)` (`ContactCadenceEligibilityTests`) and `productionRuntimeRunsThePassOnTheInjectedClock` (`SchedulingPassTriggerOrderTests`). Round 14 adds `firedCycleHoldsAndStampsOnASpringForwardDay(backend:day:)` (`SchedulingPassFiredRowTests+DST`, LA 2026-03-08 and Lord_Howe 2026-10-04), `refusedMarkDoesNotStopTheRun(backend:race:)` (`SchedulingPassFiredRowTests+Marking`), and `leapYearOccasionHoldsAcrossTheFebruaryBoundary(backend:birthday:)` and `feb29BirthdayFiresOnFeb28ThenOnTheLeapDay(backend:)` (`SchedulingPassOccasionRolloverTests`).
- **Migrations:** fresh-create and v1→v2 upgrade round-trips for every table; migration tests may never be deleted, only added. Round 12 adds the v3→v4 migration tests (`DatabaseMigratorV4Tests`): `freshCreateHasANullableFiredCycle`, `v3ToV4LeavesFiredCycleNull(kind:state:)`, `v1UpgradeToLatestBackfillsTheFloorAndLeavesTheCycleNull`, `secondMigrateKeepsAStoredCycle`, and `upgradedRowStoresTheCycleThroughTheRepository`. The `firedCycle` contract tests run on both backends: `firedCycleRoundTripsTruncatedToWholeSeconds` and `transitionStatePreservesSnoozedUntil` (`ReminderRepositoryContractTests`), one row in `ScheduleFetchContractTests`, and `contractStored` (`ReminderRepositoryContractTests`, `RepositoriesTests`).
- **Repositories:** contract tests run against both `MockRepositories` and GRDB implementations (shared assertions) so mocks can't drift from production semantics (R23).
- **ViewModels:** every VM gets a unit suite. PR #42 added focused Upcoming
  coverage across three files: representative reminder seeds, stable row
  identity, and ordering live in `MockRepositoriesTests`; horizon, DST, and
  same-day boundaries live in `UpcomingViewModelBoundaryTests`; the states that
  leave the happy path live in `UpcomingViewModelStateTests` (a throwing
  contact fetch, a throwing `fetchAllPending`, a failure after a successful
  load, a zero-capacity window that keeps occasion rows, an untracked contact's
  occasion, the documented §9 contract-6 duplicate, and the spoken row label).
  `ContactDetailInteractionLabelTests` covers the Contact Detail interaction
  row's spoken label; the rest of ContactDetail and the remaining Upcoming
  behaviors stay open under R24.
- **Snapshot tests (PR34, decision #34):** adopt `pointfreeco/swift-snapshot-testing` (test-target-only dependency — it never enters app sources, so no privacy-grep implications) for the 9 screens × key states (empty / populated / all-caught-up / trial-expired / post-purchase). The `ios-ci.yml` snapshot placeholder comment becomes a real job.
- **StoreKit (PR32):** `FondestTests/StoreKit/Products.storekit` + sandbox smoke: purchase, restore-from-fresh-install, trial expiry math. `EntitlementTests` covers the trial math, `EntitlementStoreTests` the store, and `StoreKitBillingTests` (opt-in with `FONDEST_STOREKIT_TESTS=1`, because `xcodebuild test` on the iOS 26.5 runtime can't load a `.storekit` file) the real StoreKit calls.
- **Accessibility:** run the focused `FondestAccessibilityTests` cases affected by a UI or UI-test diff. Do not require a repeated local sweep for routine PRs. In CI both broad audits live off the pull-request path (see §10): the 1x audit runs on merges to main, while the 5x sweep runs nightly and on demand before a release. Use `ios/scripts/audit-stress.sh` only to investigate a reproduced flake or an explicitly requested release candidate. Test-pattern rule (learned the hard way, PR #11/#12): don't `waitForExistence` on predicate-matched queries; plain element queries for waits, predicates for read-after-known.
- **TF-11 suites (PR29, slices 1 to 5):** `ios/FondestTests/Data/ContactTrackingContractTests.swift` runs `updateTracking` on both backends and has a GRDB trigger test that only the two tracking columns change. `trackingOldImportAnchorsAtCreatedAt` pins R64. `ContactsReconcilerFieldScopedWriteTests.reconcileNeverChangesTrackingColumns` covers the reconcile side. `StarterContactsViewModelTests` and `StarterContactsViewModelSaveTests` cover the picker. `AppLaunchCoordinatorOnboardingFlowTests` (an extension of `AppLaunchCoordinatorTests`) and `AppLaunchCoordinatorCompletionTests` (an extension of `AppLaunchCoordinatorRecoveryTests`) cover the launch flow. `SettingsContactsRowTests` and `SettingsContactsReentryCoordinatorTests` cover the Settings row. XCUI: `ScreensAccessibilityTests+Onboarding.swift`, `ScreensAccessibilityTests+ContactsAccess.swift`, `ScreensAccessibilityTests+StarterRows.swift`, and `LaunchAccessibilityTests.swift`. Slice 5 adds `AppLaunchCoordinatorNotificationStepTests` (an extension of `AppLaunchCoordinatorTests`, with a recovery case in `AppLaunchCoordinatorRecoveryTests`), `OnboardingNotificationsScreenTests`, and `ScreensAccessibilityTests+NotificationStep.swift`. Nine `AppLaunchCoordinator` tests now expect the starter step. None were deleted. Scheduling (TF-11 integration): `StarterContactsViewModelRescheduleTests` (`settingsStarterSaveRunsThePassForChangedContacts`, `cadenceChangeAloneRunsThePassForThatContact`, `partialSaveFailureStillReschedulesLandedWrites`, `archivedPickIsNotRescheduled`, `skipRunsNoPass`, `onSavedFinishesBeforeSaveReturns`, `noLandedWriteRunsNoPass`); `AppRuntimeTests.settingsStarterPickerSchedulesAndCancelsThroughThePass` (production composition) and `AppRuntimeTests.settingsStarterSaveReschedulesRemainingContactsWhenOneRunThrows` (one contact's run fails, the other is still scheduled); `StarterContactsScreenAnnouncementTests` (`savingIsAnnouncedOnceWhenASaveWithWritesStarts`, `skipAndNoOpSaveAnnounceNothing`); `AppLaunchCoordinatorOnboardingFlowTests.onboardingStarterIsScheduledWhenOnboardingFinishes` and `finishOnboardingImportsContactsAddedDuringTheStarterStep`. Changed expectation: `SchedulingPassTriggerOrderTests.onboardingAfterImportRunsThePass` now expects the starter step with no cadence row after import, and `.ready` with a row after Finish. The test is kept, not deleted.
- **Manual:** VoiceOver smoke per `ios/docs/accessibility-smoke.md` in the
  pre-release device pass (owner ruling, 2026-10-28), not before each merge;
  PR21 owns the synthetic 5k-contact regression, and the
  physical A15 performance budget is confirmed at the TF-18 release gate
  (R25).

## 14. Phased roadmap — rebaselined 2026-07-01

**Execution control:** `TESTFLIGHT_PLAN.md` is the live queue and recovery
protocol. The PR labels below are stable scope aliases, not current GitHub pull
request numbers, and the 2026 dates below are historical planning anchors.
`TESTFLIGHT_PLAN.md` governs ordering and status; this section continues to
govern scope and acceptance criteria.

**History:** Phase 0 shipped on plan (PRs #1–#5, Apr 19 – May 3). Phase 1
started with GRDB wiring and Contacts plumbing, paused on 2026-05-06, and
resumed in July with the engine, accessibility, channel, namespace, and review
infrastructure work now reflected in §18. The legacy PR labels below are kept
because the remediation register cites them.

**Planning anchor:** the former 2026-08-31 launch date expired before the core
production loop existed. Do not schedule against it. `TESTFLIGHT_PLAN.md`
defines an internal-beta gate after the core loop and an external-beta gate
after V1 is feature-complete. Re-estimate a public launch from measured beta
throughput. Up to three dependency-independent implementation lanes may run in
linked worktrees under `TESTFLIGHT_PLAN.md`; true parent/child work stays in a
single stacked lane. If scope must move, cut in this order: PR35 localization
scaffolding → medium widget (ship small+lock only) → snapshot breadth (keep 4
core screens). Never cut accessibility gates, privacy invariants, or the §9
contract.

### Dedicated iOS platform modernization (owner-directed, Jul 30)

This is a standalone refactor PR stacked on TF-01 slice 1. It changes platform
composition, not product scope, persistence, notification behavior, or privacy
boundaries.

| Scope | Key acceptance criteria |
|---|---|
| Native iOS 17 baseline chrome and empty states; iOS 18 value-based tabs, search role, adaptive sidebar, and Reduce-Motion-aware zoom transitions; iOS 26 Liquid Glass control state, scroll-minimizing tab bar, and local open-section App Shortcut | Xcode 26.6 / iOS 26.5 build and metadata extraction pass; iOS 17 fallback compiles and launches; App Shortcut exposes no personal data; focused accessibility regressions and the staged accessibility review pass are needed before merge; manual smoke goes to the pre-release device pass in `TESTFLIGHT_PLAN.md`; scheduled broad audits remain green on current `main`; no iOS 27 beta API; sibling adoption matrix in `ios/docs/modern-ios.md` |

### Phase 1R — Remediation (Jul 6–10) — fix what's wrong before building on it

| PR | Scope | Key acceptance criteria |
|---|---|---|
| **PR16** | Engine contract fixes: wall-clock slot math, `Date?` return + degenerate handling, wrap/timezone rejection in `ReminderWindow` validation, never-contacted = `?? createdAt`, same-day-late occasion, eligibility-safe slot-start snapping in `batch` semantics | R1, R3–R6, R8, R47–R48 engine portions closed; all §13 engine edge-case tests green; no force-unwraps in changed paths (R26) |
| **PR17** | Channel/validation fixes: facetime email pass-through, m.me normalization, `@` stripping, custom = any-scheme URL; `isValid ⟹ build` property test for link-bearing channels; parametric covers `allCases` | R2, R7 closed |
| **PR18** | Truth pass on docs + merge the orphan: merge `origin/ios/section-header-accessibility-label` (+7 lines, likely kills the 20% audit flake); fix CLAUDE.md's 5 stale claims; README (drop `docs/DOMAIN_MODEL.md` + `android/` refs); accessibility.md (remove ghost `waitForContactDetailReady` reference, add Edit Contact row + audit test); unify simulator name (iPhone 17 Pro) across CLAUDE.md/docs/scripts | R16, R27, and R28 closed; README half of R19 closed (root link guard remains PR19); R20 was closed by GitHub PR #22; R29 was closed by PR16 plus PR20–PR22 stress runs; historical acceptance evidence passed 5/5 ×3 consecutive stress runs. Under decision #39, later UI follow-ups pass focused regressions before merge; manual smoke goes to the pre-release device pass; scheduled runs own repeated stress. |
| **PR19** | Repo + CI hygiene, delivered as bounded TF-01 slices: commit `Package.resolved`; remove placeholder tests; check root Markdown; enforce a ≥95% Domain coverage floor; remove dead SwiftLint configuration; reconcile workflow and merge-method docs. Follow with exact-target stale-worktree cleanup, representative mock seeds, stable row IDs, and dead-asset cleanup. Guard hardening (R32) was completed by the trusted-gate prerequisite. | GitHub PR #39 merged as `ade40e3`, closing R19, R21, R22, R31, and R33. GitHub PR #42 merged as `d8193ff`, closing R34/R36 and R40. GitHub PR #43 closed the TF-01 checkpoint and XcodeGen determinism repair at `8adeb0d`. R30 remains open where exact-target verification finds unique work. |

### Phase 1B — Production wiring (Jul 13–17) — the mock era ends

| PR | Scope | Key acceptance criteria |
|---|---|---|
| **PR20** | Build the file-backed `ProductionRepositoryFactory`, compose `AppRuntime.makeProduction(environment:)` through `AppLaunchCoordinator`, migrate to `v2` (§7 columns), add the first-launch import flow and `onboardingCompletedAt` gate, and keep the splash until actual load completion | Fresh install on device: onboarding → Contacts permission → import → populated All Contacts. Imported contacts remain untracked until PR29's starter selection, so Overdue and Upcoming may be empty. Mock path stays for previews/UI tests via launch argument |
| **PR21** | Reconciliation: launch/foreground + `CNContactStoreDidChange` re-import; archive-on-delete; refresh names/handles (`phonesJson`/`emailsJson`); importer per-row fault tolerance (R35); move Contacts enumeration off the cooperative pool with a synthetic 5k regression (R25) | Re-add/rename a contact, or un-archive one back into view, in the system app → Fondest reflects it next foreground. Delete one → Fondest archives it after a second `.authorized` pass confirms the miss at least `archiveDebounceFloor` (5 minutes) later, and that debounce state survives a relaunch in between (§7). History survives archive; synthetic 5k import does not block the cooperative pool. **Owner ruling 2026-10-11:** the un-archive clause and "history survives archive" can't be shown on a device (the Contacts app can't make an archived identifier reappear on demand, and archived history isn't visible in the UI), so they are accepted on unit-test evidence from PR #48: `ContactsReconcilerTests.reconcileUnarchivesReappearingContact` and `ContactsReconcilerResilienceTests.archiveSurvivesWithScheduledReminderAndInteractionLogHistory`. The owner's device pass in `TESTFLIGHT_PLAN.md` covers the rest |
| **PR22** | The core loop: Caught up / Snooze / Log-other wired everywhere (Detail buttons, Overdue+Upcoming row actions) → `InteractionRepository.append` + `lastInteractedAt` + targeted SchedulingPass stub (DB-only until PR25 — its full surface is `snooze(contactId:)`, `caughtUp(contactId:)`, and the round-7 compensation `restorePendingAfterFailedCaughtUp(contactId:)`, named here in full — staged review round 10 — so PR25's hand-off inherits all three, not just the one the row previously singled out); stable row identities (R36); Overdue/Upcoming subscribe once to `ContactRepository.observeTracked()` for live cross-screen updates, guarded against a double-subscribe race by a synchronous `Task {}` placeholder written to `observationTask` before the `await` that registers the real subscription | Marking caught-up moves the contact out of Overdue instantly and logs an interaction; snooze pushes 7 days; a Caught-up/Log-other write from one screen's reference is reflected on the other without leaving it, via `observeTracked()` — Contact-table writes only. A Snooze write touches only `ScheduledReminder`, which `observeTracked()` doesn't cover; since TF-07f, Overdue reads the `observeSchedule()` snapshot, so a Snooze reaches it live (`overdueFollowsScheduleWritesWithoutALoad`). Two concurrent `load()` calls subscribe exactly once; VM tests |
| **PR23** | Reminder-window persistence: ReminderWindows screen becomes a live editor (days/ranges/quiet-hours/occasion-time/horizon), writes via `ReminderWindowRepository`, zero-capacity refuses save; Upcoming/Overdue read the real global window + per-contact overrides (R9) | Edited windows survive relaunch and visibly re-shape Upcoming. TF-05 note: Overdue membership does not depend on the window. It is cadence-only (`overdueAt`, §9), so a window edit reshapes Upcoming rows but not which contacts Overdue lists. |

### Phase 1C — Notifications end-to-end (Jul 20–24) — the product starts existing

| PR | Scope | Key acceptance criteria |
|---|---|---|
| **PR24** | `Platform/Notifications` adapter (`NotificationScheduling`, 3 members at PR24; TF-07e3 adds 3 more (§12); tech-lead ruling 1, 2026-10-11, [rulings comment](https://github.com/consideratesoftware/FondestMobileApp/pull/62#issuecomment-6138950217), after the verifier's refutations, under the owner's R57 gate of 2026-08-22), the Settings permission row (request, status, iOS Settings link), notification categories and actions (Caught up / Snooze 1 week, both `.foreground`; the label is owner ruling 5, [rulings comment](https://github.com/consideratesoftware/FondestMobileApp/pull/62#issuecomment-6138950217); `.foreground` is the owner decision in the [PR #58 comment](https://github.com/consideratesoftware/FondestMobileApp/pull/58#issuecomment-6113801644); no custom Open action, since the OS default tap opens the app). The onboarding notification step is TF-11's (the TF-11 queue row in TESTFLIGHT_PLAN.md lists "notification ask"). | Local notification fires on device at a window boundary; actions round-trip. **Owner ruling 1, 2026-10-11** ([rulings comment](https://github.com/consideratesoftware/FondestMobileApp/pull/62#issuecomment-6138950217); also [PR #58 comment](https://github.com/consideratesoftware/FondestMobileApp/pull/58#issuecomment-6113801644)): the device checks (fires at a window boundary; actions round-trip) move to PR25 / TF-07's airplane-mode device test. TF-06's acceptance is the action decoder, the action handler on both backends, and the gate test. Trigger-instant proof and the request-building half of the round-trip move to TF-07 with R57. This follows from **owner ruling 2** ([rulings comment](https://github.com/consideratesoftware/FondestMobileApp/pull/62#issuecomment-6138950217)): G4 forbids trigger types in TF-06. |
| **PR25** | `SchedulingPass` actor: full + targeted runs, digest batching (slot-start snapping, `digest-{epoch}` identity), occasion scheduling from injected/available inputs (production Contacts/EventKit activation stays PR30), no-double-up rule, orphan sweep (due rows fired, future rows cancelled), launch/foreground reconcile; Upcoming switches to `ValueObservation` over persisted rows (R10); live digest labels (R11; closed by TF-07g) | Idempotence + reconcile tests green; airplane-mode device test: overdue contact → digest at next window open; also, moved from PR24 by owner ruling 1, 2026-10-11 ([rulings comment](https://github.com/consideratesoftware/FondestMobileApp/pull/62#issuecomment-6138950217)), a local notification fires on device at a window boundary and its Caught up and Snooze actions round-trip |
| **PR26** | Deep-link execution: `DeepLinker` adapter, channel taps wired in all 4 surfaces, notification tap-through routing (digest → Overdue; single → Contact Detail), `LSApplicationQueriesSchemes: [discord]`, `reminder_tap` interaction logging | Tapping WhatsApp row on device opens WhatsApp to the contact; R37 closed |

### Phase 1D — Editing, merging, onboarding, calendar (Jul 27–31)

| PR | Scope | Key acceptance criteria |
|---|---|---|
| **PR27** | Edit Contact: real form, dirty-field tracking, partial `CNSaveRequest` write-back via `ContactsWriter`, re-fetch after save, nav trap fixed (R13), write-denied state, `NSContactsUsageDescription` reworded (R17) | Edit phone on device → visible in system Contacts app; only touched fields written; audit test added |
| **PR28** | Merge for real: confirm→`ContactGroup` write, group-aware SchedulingPass (one reminder/group, member-max interaction), one-row-per-group in Overdue/Upcoming, unmerge, persistent skip, manual link, detector fed full handle sets (R12) | Two "Mom" entries → one reminder; unmerge restores; group chip reachable and audited |
| **PR29** | Onboarding: 3-screen flow in launch path (R14), pre-prompts (notification step: TF-11), first-3-contacts starter, denial paths | Fresh-install TestFlight-ready first-run |
| **PR30** | Calendar birthdays: `CalendarSource` (EventKit), `NSCalendarsFullAccessUsageDescription`, Settings Calendar row, re-add `CNContactBirthdayKey` to `CNContactsSource`, populate `SystemContact.birthday`, update the Contacts pre-prompt before that read begins, add the onboarding Calendar pre-prompt (moved from PR29, §10.8 item 8), the `CNContactImageDataKey` fetch and `photoRef` refresh (deferred from PR21, §7; moved to backlog by TF-12), and merge non-persisted Contacts/EventKit occasion inputs with Contacts winning; add a given-name field to `Contact` (`ContactsSource` already reads `CNContactGivenNameKey`, `ContactsSource.swift:189`), so digest names switch to first names (owner ruling, 2026-11-04); PR30's given-name column is v8, after PR #73's v4, TF-08's v5, TF-09's v6 and TF-10's v7 | Calendar-only birthday appears in Upcoming; revoking permission degrades gracefully; the `photoRef` refresh criterion moved to backlog with its work |

### Phase 2 — Widget, monetization, polish (Aug 3–14)

| PR | Scope | Key acceptance criteria |
|---|---|---|
| **PR31** | Widget target: `FondestWidget` in project.yml, App Group (`group.com.consideratesoftware.fondest`), DB relocation to group container (+ migration of existing store), read-only widget queries, small/medium/lock variants, `reloadAllTimelines()` after SchedulingPass | Widgets live on device; app-group migration preserves data across update |
| **PR32** | StoreKit 2: entitlement service (`Platform/Billing`), trial state machine (`trialStartedAt`), Paywall screen, soft-lock on expiry (read-only: a banner on every tab opens the paywall. Every control that changes data or the address book opens the paywall and writes nothing, including Caught up, Snooze and Log other in the app and on a notification. A channel open still opens the app but logs nothing. Reminders keep firing and no data is lost. Export and Delete everything are the exception: a user can always use them (TF-15). The rule lives in `EntitlementStore.isLocked` and `allowsChange()`), tip jar, Restore, StoreKitTest suite | Sandbox purchase/restore/expiry all pass; zero StoreKit imports outside `Platform/Billing` + Paywall |
| **PR33** | Settings completion: export JSON, delete-everything (+ confirmation), support mailto with diagnostics, Behind-the-App link, entitlement card | Export produces valid JSON of every table (7 at v8); delete returns to onboarding |
| **PR34** | Accessibility + visual hardening: fix sensory findings (ScaledMetric on fixed-size glyphs, contrast leftovers, hit regions), flip audit to **all** categories, snapshot tests (9 screens × states) + CI job, Dynamic Type pass to accessibility5 | Full-category audit green ×5 stress runs; snapshot job gating |
| **PR35** | Localization scaffolding (String Catalog, en at launch), final copy pass, and launch polish before accessibility and snapshot baselines freeze | String Catalog covers user-facing copy; launch surfaces contain no placeholder or clipped text |

### Phase 3 — Submission & launch (gate-based; legacy Aug 17–31 window retired)

- **Internal gate:** build 1.0.0 after `TESTFLIGHT_PLAN.md`'s `TF-08` and
  `TF-11`; run the
  first §20 verification pass and collect core-loop feedback.
- **External gate:** finish `TF-09`–`TF-18`, submit the feature-complete build
  for beta review, recruit 10–20 testers, and merge only P0/P1 fixes during the
  freeze.
- **Submission candidate:** run the full §20 checklist again, including
  listing metadata, nutrition label, PrivacyInfo required-reason entries,
  screenshots, and review notes.
- **Review and release:** submit with manual release. Choose the public date
  only after approval and beta exit criteria; publish launch material on that
  date.

### V1.1 — Holiday Pack (Sep 1 – Oct 6)

CSV/XLSX holiday-card export matched to Shutterfly/Minted/Zola/Paper Culture
address-import schemas; address-editing UI on the PR27 write-back rails;
per-contact "gets a card" flag independent of tracking. Re-estimate after V1
stabilizes in external TestFlight.

### Android track (Q4 2026, after iOS stabilizes)

Port order and estimates unchanged from v0.5 (~6 weeks: domain port driven by the Swift test suite → Compose shell → integrations → Play submission with the no-INTERNET manifest as the marquee artifact). Start gate: iOS crash-free ≥99.5% over 2 weeks and support volume < 30 min/day.

### V2 candidates (unchanged, still explicitly not V1)

Talking points / conversation queue (the surface-at-reminder-time twist stays the differentiator); email metadata integration; TDLib; share-sheet logging; device-sync via iCloud/Drive; streaks; ICS import; top-5 localization; watch/Wear companions.

## 15. Open questions

1. **Android exact-alarm permission** — measure denial in Android beta (unchanged).
2. **Discord user IDs** — V1 opens Discord generically without an ID; acceptable? Revisit with user feedback.
3. **Contacts WRITE acceptance** — iOS asks read+write in one prompt; if TestFlight shows denial spikes, split the ask (read at onboarding, write on first edit).
4. **Duplicate-heuristic tuning** — local-only accept/dismiss counters exist per §7; review after 4 weeks of real use.
5. **Widget refresh cadence** — `reloadAllTimelines()` after each SchedulingPass should suffice; verify WidgetKit budget behavior in TestFlight.
6. **Geo-tier drift** — quarterly pricing review year 1 (§21).
7. **Xcode 26 / iOS 26 timing** — decide the submission toolchain at Phase 3
   entry and smoke-test on the current GM before release (§21).
8. ~~Android launch timing~~ → resolved into the Q4 start gate above.

## 16. Decisions log

Decisions #1–#22 (2026-04-15 → 2026-04-19) are unchanged from v0.5 and remain binding; #23+ added at the v1.0 rebaseline.

| # | Decision | Date | Rationale |
|---|---|---|---|
| 1 | V1 ships with NO passive messaging integrations | 2026-04-15 | Ship the core reminder UX first; integrations are risky and can wait. |
| 2 | Native on both platforms, no KMP | 2026-04-15 | Shared logic is small; platform APIs are the interesting part. |
| 3 | Local-first, no backend | 2026-04-15 | Trust is the moat. Contacts + cadence is too personal for a server. |
| 4 | Reminder-window gating is first-class | 2026-04-15 | Unique positioning vs. Dex/Covve/Smart Contact Reminder. |
| 5 | Universal HTTPS deep links preferred over custom schemes | 2026-04-15 | Graceful web fallback; fewer Info.plist declarations. |
| 6 | Batched digest notification, not per-contact | 2026-04-15 | Per-contact nags get the app silenced. |
| 7 | One-time $4.99 + tip jar, no subscriptions, no ads ever | 2026-04-15 | Local-only app; subscription would be dishonest. |
| 8 | No free tier with contact caps; 7-day trial instead | 2026-04-15 | Caps feel punitive; trust the user with the full app. |
| 9 | Android: no `INTERNET` permission; iOS: strict ATS defaults with every exception disabled + no networking code | 2026-04-15 | Kernel-enforced guarantee on Android; source guards are the verifiable iOS enforcement because ATS is not a kernel-level denial. |
| 10 | Source-available under PolyForm Noncommercial 1.0.0 | 2026-04-15 | ~95% of the credibility of MIT/Apache with protection against commercial cloning. |
| 11 | Support via mailto:, GitHub Issues, manual diagnostics | 2026-04-15 | Backend-free; preserves zero-data-collection. |
| 12 | Named the app **Regards** | 2026-04-15 | Clarity, warmth, searchability; shortlist rejections documented in v0.5. |
| 13 | Build documented publicly on Substack, biweekly | 2026-04-15 | Acquisition channel + transparency artifact + design log. |
| 14 | Birthday & anniversary reminders in V1 | 2026-04-15 | Table stakes; modest scope on top of ScheduledReminder. |
| 15 | Calendar via local EventKit/CalendarContract only; OAuth calendar permanently out | 2026-04-15 | OAuth would collapse the verifiable-privacy guarantee. |
| 16 | Holiday card export = V1.1 (September), not V1 | 2026-04-15 | Single-season utility; better as a focused drop. |
| 17 | V1 includes contact editing with system write-back | 2026-04-15 | Needed for Holiday Pack; quality-of-life win; on-device writes keep the posture. |
| 18 | V1 includes virtual-merge duplicate detection; system contacts never modified | 2026-04-15 | Messy address books double-remind without it. |
| 19 | V1 includes widgets | 2026-04-15 | Small scope, no new permissions, retention win. |
| 20 | iOS first; Android after iOS public launch | 2026-04-15 | Apple review latency first; Swift domain becomes the port reference. |
| 21 | Geo-tiered pricing anchored $4.99 → $0.99 | 2026-04-15 | PPP tiers expand the market at zero operational cost. |
| 22 | Talking points / conversation queue deferred to V2 | 2026-04-19 | Additive to the core loop; the reminder-time surfacing twist is preserved for V2. |
| 23 | Entitlement tiers are exactly `free \| trial \| lifetime` | 2026-07-01 | §7 in v0.5 still carried subscription-era tiers; code was right since PR #2. Doc aligned to code + decision #7. |
| 24 | `DOMAIN_MODEL.md` will not exist | 2026-07-01 | The Swift domain layer + test suite is the executable spec for the Android port; a third artifact would drift. |
| 25 | Phone duplicate-matching uses the last-10-digit key, not strict E.164 | 2026-07-01 | Matches formatting/prefix variance without a parsing dependency; false-positive window within one address book is negligible. |
| 26 | Duplicate confidence: phone=high, email=medium, name-only=low | 2026-07-01 | Shared family emails make email weaker than a shared line. Resolves the shipped docstring/behavior mismatch in favor of behavior. |
| 27 | Channel validation contract: `isValid(v) ⟹ build(v) != nil`, property-tested per link-bearing channel; `in_person` is the explicit no-link exception | 2026-07-01 | Validation and building drifted independently (FaceTime email bug). One invariant kills the class without misrepresenting the no-link channel. |
| 28 | Allowed time ranges must not wrap midnight; quiet hours may | 2026-07-01 | The walk can't honor wrapping allowed ranges and the editor never offers them; make the state unrepresentable. |
| 29 | Never-contacted cadence anchor = `createdAt` | 2026-07-01 | "Instantly overdue on import" floods first-run Overdue and teaches users to ignore it. Engine aligned to the ViewModels. |
| 30 | Reminders snap to window-slot start; digest identity = `digest-{slotStartEpoch}` | 2026-07-01 | Makes batching exact-equality by construction and OS-notification dedup trivial. |
| 31 | Snooze sets the raw floor `snoozedUntil` (tap time + 7 calendar days) and moves `scheduledFor` to that floor resolved in the effective window; `lastInteractedAt` untouched, no InteractionLog row | 2026-07-01; amended 2026-10-28 | Snoozing is not talking to someone; cadence math must not think it is. The amendment anchors the snooze at the tap time (owner ruling 1) and resolves it through the window (R57). |
| 32 | Navigation is a 4-tab TabView; the Overdue/Upcoming count pill stays | 2026-07-01 | As built and shipped through audit; the pill carries live counts the tab bar can't. Supersedes v0.5's single-Home segmented design. |
| 33 | Reminder Windows is a first-class screen (`Features/ReminderWindows/`), pushed from Settings | 2026-07-01 | The editor is too rich for a Settings subsection; §12 updated to match reality. |
| 34 | Snapshot testing via pointfree swift-snapshot-testing, test targets only | 2026-07-01 | Fills the §13 commitment; test-only dependency, no privacy-grep surface. |
| 35 | Version bumps 0.1.0 → 1.0.0 at the first TestFlight feature freeze; fixed-date timing superseded by #38 | 2026-07-01 | The version rule survives; the former Aug 14 / Aug 31 anchors do not. |
| 36 | `SchedulingPass` actor is the sole writer of ScheduledReminder rows and OS notifications | 2026-07-01 | One idempotent choke point; UI is read-only over persisted reminders. |
| 37 | `Package.resolved` is committed | 2026-07-01 | Reproducible builds are part of the privacy claim; floating deps contradict it. |
| 38 | TestFlight execution uses stable `TF-##` IDs and readiness gates, not a fixed public date | 2026-07-29 | The 2026-08-31 anchor expired before the production loop existed. Durable Git/GitHub checkpoints survive agent context and capacity resets; beta throughput determines the public date. |
| 39 | The single accessibility audit runs after merge; the five-run sweep runs nightly and by manual dispatch before release; pull requests use focused regressions, manual smoke, and staged accessibility review (superseded in part by owner ruling of 2026-10-28: the manual smoke moved to the pre-release device pass) | 2026-08-03 | The former PR-time single and five-run jobs each occupied a billed macOS runner for about 33 minutes and unrelated flakes blocked feature throughput. Scheduled runs preserve broad detection; a failed current-main run must be triaged before new feature work, while `audit-stress.sh` remains available for reproduced flakes and release candidates. |
| 40 | Showcase the latest shippable iOS platform in one dedicated compatibility-gated refactor; keep iOS 17 minimum and exclude beta-only APIs | 2026-07-30 | Xcode 26.6 / iOS 26 is the stable TestFlight baseline. iOS 18 and iOS 26 enhancements can be additive without abandoning supported users; iOS 27 beta APIs would make the release branch and CI unstable. |
| 41 | Android scaffold carve-out: `ANDROID_PORT.md`, the `android/` module skeleton, the Android CI guards, and the shared golden-vector infrastructure (AN-00–AN-02) may land ahead of the §21 iOS-health gate; Kotlin domain porting and all Android feature work stay gated | 2026-08-03 | The gate protects iOS focus, not groundwork. Landing architecture and guards first keeps the no-INTERNET invariant enforced from the first Android commit, and the golden vectors pay iOS back immediately with the transition-day engine coverage §18 found missing. `ANDROID_PORT.md` owns the `AN-##` queue; promotion past the gate line is a recorded owner edit, not an agent call. |
| 42 | Starter picks: 1 to 3 imported contacts, skippable, default every 2 weeks, presets weekly / every 2 weeks / monthly / quarterly, sorted by name | 2026-10-17 | Owner ruling of 2026-10-17. |
| 43 | Settings "Onboarding preview" row is removed. Its replacements are a Contacts access row and "Choose people to keep in touch with" | 2026-10-17 | Owner ruling of 2026-10-17. The preview row was inert (R11). |
| 44 | No channel picker in onboarding. The starter list shows the importer's channel read-only until per-contact channel choice arrives in TF-09 | 2026-10-17 | Owner ruling of 2026-10-17 (R58). |
| 45 | Notification step: a conditional fourth step after the starters, shown only when at least 1 starter is tracked and permission is undecided. Its copy names the starters. Ships as TF-11 slice 5, after TF-07e (OS notification scheduling) | 2026-10-17 | Owner ruling of 2026-10-17. |
| 46 | The onboarding Calendar pre-prompt moves to PR30 (TF-12), next to the EventKit read | Undated | TF-11 plan ruling. Asking before EventKit exists would be an inert control (§10 rule). |
| 47 | `onboardingCompletedAt` is the last onboarding write. A failed completion save returns to the Contacts step's "Finish setup" retry | 2026-10-29 | Owner ruling on the retry. The completion order is from the TF-11 plan. |
| 48 | Limited Contacts access: a fresh limited install offers only the shared contacts. After a downgrade from full access, contacts imported earlier stay and are offered (§7) | 2026-10-29 | Tech-lead ruling R1 (slice 3 refutation repair). §7: a limited read never archives. |
| 49 | The starter step's limited note is text only, with no iOS Settings button | 2026-10-29 | Owner ruling of 2026-10-29. |
| 50 | Restricted Contacts access is status text only, with no button. Denied opens iOS Settings | 2026-10-29 | Owner ruling of 2026-10-29. iOS Settings cannot lift a restriction. |
| 51 | Decision #29 applies to contacts tracked long after import. They anchor at `createdAt` and can start overdue. Accepted for TF-11. The tracked-since anchor is R64, owned by TF-09 | 2026-10-17 | Owner ruling of 2026-10-17. |
| 52 | Device-only checks (VoiceOver and device steps) run in one pre-release device pass, not as merge gates | 2026-10-28 | Owner ruling of 2026-10-28. |
| 53 | TF-11 ships slices 1 to 4 in PR29 now. Slice 5 (the notification step) ships in its own PR after TF-07e (OS notification scheduling) merges | 2026-10-29 | Owner scope ruling of 2026-10-29. R14 closes with slice 5. |
| 54 | Concept, starter-picker, and Settings Contacts access copy approved as shipped, including the error and announcement strings. The archived-pick message names the contact: "Saved. Keeping in touch with 1 person. Leia is no longer in your contacts." | 2026-10-29 | Owner copy ruling of 2026-10-29. |
| 55 | Settings "Choose people" with Contacts access off explains the empty state: "Regards can't see your contacts. Turn on Contacts access above to choose people." Under Limited access the picker shows the limited note | 2026-10-29 | Owner decision in review round 1. The existing zero-contacts empty state stays for authorized access. Wording superseded by row 57. |
| 56 | The completion-failure status line names the button: "Contacts were imported, but Regards couldn't finish setup. Tap Finish setup to try again." | 2026-10-29 | Owner decision in review round 1. |
| 57 | Access-off empty state in Settings → Choose people: "Regards can't see your contacts. Go back and turn on Contacts access to choose people." Replaces the round 1 wording | 2026-10-29 | Owner decision in review round 2. |
| 58 | The concept screen keeps "Regards reminds you when it's been too long." until TF-07e ships notifications. Nothing ships to testers before notifications work | 2026-10-29 | Owner decision in review round 2. |
| 59 | Settings order: Reminders first, then People (Contacts access and Choose people) below | 2026-10-29 | Owner decision in review round 2. |
| 60 | A Settings starter save that finishes after Back and reopening the picker can pop the new copy. PR #68 ships with this gap. The per-screen token is a follow-up task, tracked as R65 | 2026-10-29 | Owner decision in review round 2 (follow-up task). |
| 61 | Renamed the app from Regards to Fondest: display name Fondest, App Store name "Fondest: Stay in Touch", bundle id `com.consideratesoftware.fondest` | 2026-11-29 | Another app with the old name reached the store first. The owner chose the name. |

## 17. Working rules for implementation agents

**Reading order for any new session:** §18 → §19 → §14 (find your PR) → the spec sections your PR touches → this section. If your task contradicts this doc, stop and say so — either the task is wrong or this doc needs a sibling change in the same PR.

**The sibling-PR rule (inherited from CLAUDE.md, still absolute):** when code and this document disagree, one of them is wrong; fixing code without updating the doc (or vice versa) is an incomplete PR. Every feature PR cites the §s it implements.

**Definition of done for every PR:**
1. `cd ios && xcodegen generate` — commit `project.yml` *and* the regenerated xcodeproj (CI diffs them).
2. `swiftlint --strict` clean.
3. Full test action green locally: `xcodebuild -project Fondest.xcodeproj -scheme Fondest -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -onlyUsePackageVersionsFromResolvedFile test`.
4. UI/test-code touched → focused affected accessibility regressions green; repeated stress is owned by nightly/pre-release automation unless investigating a reproduced flake or validating a release candidate.
5. New/changed screens → accessibility audit test + row in `ios/docs/accessibility.md` + VoiceOver smoke steps in the pre-release device pass (owner ruling, 2026-10-28).
6. §14 acceptance criteria for the PR demonstrably met (device test where the criteria say "on device"). An infra PR (org, review, CI, scripts or docs; no app code and no ios/ or android/ test code) has no §14 row; its body says "infra, no §14 row".
7. Doc siblings updated (this file, CLAUDE.md if commands/paths changed, accessibility.md).
8. No new warnings (they're errors anyway), no force-unwraps in Domain, no `@unchecked Sendable` without a written justification comment.

**Hard prohibitions (unchanged, CI-enforced where possible):**
- Hand-editing `Fondest.xcodeproj`.
- Apple-framework imports in `Domain/`.
- Any networking primitive anywhere in app sources — even wrapped — without amending §11 *first* (which should never happen; treat a failing privacy-grep as "revert my approach", not "adjust the guard").
- Loosening ATS keys, adding background modes, adding analytics/crash SDKs (they all require network anyway).
- Writing to system Contacts outside the partial-field `CNSaveRequest` pattern; deleting/merging system contacts under any circumstances.
- OAuth calendar anything.
- Renumbering §1–§17 of this document.

**Commit/PR conventions:** prefix `ios:` / `ci:` / `docs:` / `chore:` / `infra:`; PR description cites doc sections (e.g. "Implements §9a per PR25 scope"); deviations flagged in a "Deviations" section of the PR body. Branch names: `ios/<topic>`, `ci/<topic>`, `docs/<topic>`; infra PRs use `claude/<topic>`.

**Working with the guards:** the shared privacy script matches networking call sites, including `NSURLConnection` and `CFSocket*`, so user-facing copy may still name those symbols as bare tokens. The shared Domain script rejects plain, preconcurrency, and selective imports from every prohibited module. R32 records the fixture-backed GitHub PR #26 closure.

**When tests flake:** one flake across ~30 runs is noise — note it, don't "harden" (see journal post #5 for the scar). Reproduce ≥2/5 stress runs before writing a fix; prefer deleting cleverness over adding waits.

## 18. Current state — ground truth as of 2026-08-09

TF-02 merged through GitHub PR #44 as `b10f9ac`. The engine contract,
section-header accessibility fix, sample-data refresh, channel-validation
contract, bundle-namespace migration, durable TestFlight queue, and
cross-provider review parity guard have landed. The trusted staged reviewer now
uses a dedicated GitHub App check, shared source-boundary guards, and
check-output delivery. A single accessibility audit runs after merges; the 5×
stress suite runs nightly and by manual dispatch before release. Post-TF-02
iOS CI run `31334462438` passed determinism, build, unit tests, and coverage at
exact `main` = `b10f9ac`, then one of its 29 accessibility tests failed after
XCTest synthesized a launch-retry tap without reaching the destination. Its
exact failed-job rerun passed that original test and failed only after an iOS
**Ready for Apple Intelligence** notification overlaid the simulator; its
xcresult screenshot proves Apple classified system-banner text, not Fondest
UI, as potentially inaccessible. Manually dispatched exact-main 5× stress run
`31334531081` passed all five complete suites. Neither isolated failure meets
§17's ≥2/5 repair threshold, so no masking source hardening was retained. A
diagnosed failed-job rerun then passed all 29 accessibility tests on the same
exact head. `TESTFLIGHT_PLAN.md` marks TF-02 done and exposes TF-03 plus TF-04
as independent ready lanes.
PR #41 belongs to the separate Android track and does not advance or block TF.
`TESTFLIGHT_PLAN.md` records the live pull-request state and next executable
work.

### What exists and works

- **Domain layer, pure and tested:** all §7 entities; `ReminderEngine` (cadence walk, quiet hours, annual recurrence + Feb-29, batching helper); `DuplicateDetector`; `ChannelCatalog` + `DeepLinkBuilder` for all 13 channels; `MonthDay` with round-trip validation.
- **Production data layer:** file-backed GRDB `v1` + `v2` migrations, records,
  6 repository implementations, and `DatabaseFactory` with protected
  production storage plus in-memory tests. Actor-backed `MockRepositories`
  remain explicit preview and DEBUG/UI-test fixtures.
- **9-screen SwiftUI shell** on the production runtime with real `@MainActor
  @Observable` VMs for Overdue/Upcoming/ContactDetail/MergeDuplicates; per-tab
  `NavigationStack`; fresh-VM-per-push factory (regression-tested); design
  system with WCAG-verified palette pairs.
- **Modern platform composition landed in GitHub PR #24:** native navigation/empty-state semantics on
  the iOS 17 baseline; iOS 18 value-based adaptive/search tabs and
  Reduce-Motion-aware matched navigation; iOS 26 restrained Liquid Glass,
  scroll-aware tab chrome, and a local open-section App Shortcut. The exact
  adoption and fallback matrix lives in `ios/docs/modern-ios.md`.
- **Accessibility harness:** 29 XCUI audit, navigation, layout, launch-recovery, and accessibility-contract tests, audit-stress tooling (script + workflow), documented test patterns, and a smoke script. The hosted accessibility reviewer gates UI pull requests, and the manual smoke runs in the pre-release device pass (owner ruling, 2026-10-28); the 1x audit runs after merge, and the 5x sweep runs nightly and before release.
- **CI:** pull requests require xcodegen determinism, build, unit tests with coverage, strict SwiftLint, project syntax, shared privacy and Domain-purity guards, Markdown links, review-agent parity, and the App-authored `Regards staged review`, which is pinned in branch protection to the dedicated App's identity (app id `4461672`) so a same-repository Actions job cannot forge it. That check asserts a valid review ran for the current head, not that the reviewer approved: a missing, malformed or stale-head artifact fails it, while a `REQUEST_CHANGES` verdict publishes its blockers in the check output and passes, leaving the call to the author. The 1x accessibility audit runs after merges to `main`; the 5x sweep runs nightly and on demand before release.
- **Privacy posture in place:** ATS pinned, empty `LSApplicationQueriesSchemes`, `PrivacyInfo.xcprivacy` (tracking=false, nothing collected), read-only Contacts usage string, zero networking call sites (verified with CI's own pattern).

### What TF-02 activates (Phase 1B production foundation)

- `@main` now opens the file-backed GRDB database, runs the append-only `v2`
  migration, builds `AppRuntime.makeProduction`, and gates the tab root on the
  persisted profile. Debug previews and deterministic UI tests keep an
  explicit `--fondest-mock-runtime` launch argument; Release has no mock
  fallback.
- A fresh profile starts its trial timestamp once, shows the Contacts
  pre-prompt, imports the authorized or limited system-visible set additively,
  and records `onboardingCompletedAt` only after the pass succeeds. Relaunch
  resumes an interrupted pass by skipping existing `systemContactRef` values.
  Denied/restricted access has a functional browse-without-importing path, and
  database/import failures remain visible and retryable. The current import
  persists only system identifiers, names, phone numbers, and email addresses.
  TF-12 also reads `CNContactBirthdayKey` and `CNContactDatesKey` into
  `SystemContact.birthday` and `SystemContact.dates` for occasion reminders;
  neither is stored.
- The `v2` migration preserves the shipped `v1` registration and adds contact
  phone/email arrays, persisted reminder occasion time and digest horizon, and
  the profile trial timestamp. `AppRuntime` decodes the global window, but no
  production scheduling path consumes `occasionTime` yet. Its v1→v2 test
  carries representative data through all six tables, preserves a pre-v2
  per-contact override and non-null quiet-hours object, and normalizes legacy
  JSON `null` quiet hours to SQL NULL. A file-backed production-path regression
  covers protected-directory creation, migration, persistence, and reopen.
- Shared repository contracts now run against both mock and GRDB backends,
  including persistence values, ordering, validation, referential failures,
  duplicate identifiers, and timestamp normalization.
- Of 6 injected repositories the UI/runtime reads **5** (`contacts`,
  `interactions.fetchRecent`, `reminders.fetchAllPending`, `window`, and
  `profile`). The bounded
  Phase 0 mock path seeds pending birthday and anniversary reminders so those
  states remain visible and auditable; no production scheduling pass or
  reactive observation exists until TF-07. `groups` still has no direct UI
  consumer. `InteractionRepository.append` is now called from Contact
  Detail, Overdue, and Upcoming's Caught up / Log other actions (TF-04); a
  narrow `SchedulingPass` DB-only stub writes a single cadence
  `ScheduledReminder` row on Snooze, with no window/engine resolution,
  reconciliation, or batching. No notification is scheduled and no deep link
  is opened.

### What TF-05 adds (PR23)

- The global window editor (`ReminderWindowsViewModel`) saves days, time ranges, quiet hours, occasion time, and digest horizon. Save runs one validation pass before any write (§10.9).
- A per-contact override (`ContactRepository.updateReminderWindowOverride`) writes one column for an active contact. Contact Detail opens its editor, and "Use default window" clears the override.
- Upcoming reads the live global window (`updateWindow`, called after a global save) for its horizon, zone and headers. Since TF-07f the pass resolves each override into the persisted row Upcoming shows (§9).
- The Overdue footer's false "Quiet until 6:00 pm." is removed (owner ruling 3, 2026-10-11: https://github.com/consideratesoftware/FondestMobileApp/pull/63#issuecomment-6170431309). No replacement time is computed. Owner ruling 7 (2026-10-12, same comment) also removes the Overdue digest-time row and the Contact Detail "Next reminder" row. Owner ruling 12 (2026-10-15: https://github.com/consideratesoftware/FondestMobileApp/pull/63#issuecomment-6198010966) approves removing the Overdue footer sentence, which was an engineering-manager call. R11 records each removal.
- Not yet: `SchedulingPass.runFull()` and SchedulingPass-level override resolution. Both belong to TF-07.

### What TF-06 adds (lane branch, PR #62)

- **Permission and actions, no scheduling.** As built in TF-06, `NotificationScheduling` had 3 members: `requestAuthorization`, `authorizationStatus`, and `actions`. `FondestApp.init()` installs `UserNotificationsAdapter`, which sets the delegate and registers the categories. `fondest.cadence` has Caught up and Snooze 1 week, both `.foreground`. `fondest.digest` has no actions. There is no custom Open action.
- **Action consumer.** `AppLaunchCoordinator+Notifications.swift` reads the stream once per process. It applies an action only when the phase is `.ready` and the runtime exists. An action that arrives during onboarding or on the launch-failure screen is dropped, not held. Caught up from a notification calls `scheduler.recordInteraction(contactId:_:)` with `.caughtUpFromNotification`, which checks eligibility, logs the interaction, and restores the cleared snooze if logging fails. Snooze runs `scheduler.snooze`, which checks those conditions itself.
- **Settings row.** The Notifications row has 3 states (§10 item 7).

### What TF-07d adds (PR25, slice d)

- **One lock span for every interaction.** `SchedulingPass.recordInteraction(contactId:_:)` takes an `Interaction` (`caughtUp`, `caughtUpFromNotification`, `other(Channel)`). It runs the caught-up transition, the log, and the reschedule under one lock. It is the only production route to `InteractionLogging`. `caughtUp` and `restorePendingAfterFailedCaughtUp` leave the public API.
- **Notification eligibility.** The notification Caught up checks `isCadenceEligible` on the read the writes use, inside the lock. The gap is narrowed to the `isActive` window (owner ruling, 2026-10-31).
- **Dead engine API deleted.** `ReminderEngine.scheduleCadence`, `CadenceSchedulingOutcome`, and `SkipReason` had no app caller. The pass applies the anchor itself (§9 contract 3).
- **Two accepted exceptions** are stated in §9a: a double restore failure, and a log that persists when the timestamp move fails.

### What TF-11 adds (PR29, slices 1 to 5)

- **Field-scoped tracking write.** `ContactRepository.updateTracking(id:cadenceDays:) -> Bool` writes only `tracked` and `cadenceDays`, on both backends. A cadence below 1 throws before any write. Missing or archived ids return false. `lastInteractedAt` never moves, so the anchor stays `createdAt`.
- **Starter picker.** `StarterContactsViewModel` and `StarterContactsScreen` serve onboarding and Settings. Save writes only the difference from what was tracked at load. Edits are ignored while a save writes. After Done or Skip the screen is finished, and a second Save does nothing.
- **Onboarding in the launch path.** The concept screen, the Contacts step, and the starter step (§10.8 item 8). The step logic is in `AppLaunchCoordinator+Onboarding.swift`.
- **Settings re-entry.** A Contacts access row (§10.7). `ContactsAccessViewModel` takes the reconcile as a closure, which the coordinator passes as `handleSceneActivation()`. A launch with no Contacts source shows no row.
- **Scheduling.** A Settings starter save runs `run(for:)` for each contact whose tracking write landed, before Save returns (`StarterContactsViewModel.onSaved`, `FondestTabRoot+StarterContacts.swift`). An onboarding starter is scheduled by completion's `runFull()` (§9). Suites: `StarterContactsViewModelRescheduleTests` (including `noLandedWriteRunsNoPass`), `AppRuntimeTests` (including `settingsStarterSaveReschedulesRemainingContactsWhenOneRunThrows`), and `StarterContactsScreenAnnouncementTests`.
- **Notification step (slice 5).** A fourth onboarding step after the starter step (§10.8 item 8). `AppLaunchCoordinator+Onboarding.swift` derives it, and `OnboardingNotificationsScreen` shows it. Both answers complete onboarding. R14 is closed.
- **Not in this change.** The Calendar pre-prompt, built in TF-12 (PR30).

### What is broken (fix before building — full detail in §19)

Headline open P0s: Upcoming has no
production scheduling or reactive-observation pipeline; onboarding
flows do not persist. Reminder Windows is a live editor as of TF-05 (see above).

### What does not exist at all

deep-link
execution, reconciliation/re-import, write-back, calendar
ingestion, widgets,
export/delete, snapshot tests, App Store listing metadata (name/bundle/SKU
reserved 2026-04-15: `Regards: Stay in Touch`,
`com.consideratesoftware.regards`, `regards-ios`; the rename on 2026-11-29
(decision #61) needs a new record: `Fondest: Stay in Touch`,
`com.consideratesoftware.fondest`, `fondest-ios`; fields empty otherwise).

## 19. Remediation register

Every known defect, drift, or stale artifact in the repo as of 2026-07-01, numbered for cross-reference (R1…), with owner PR from §14. **P0** = wrong behavior in shipped code paths or falsified promises; **P1** = spec/doc integrity; **P2** = hygiene/hardening. An R-item is closed only when its acceptance check passes and the closing PR references it.

### P0 — behavior

| R | Defect | Where | Fix / acceptance | PR |
|---|---|---|---|---|
| R1 | **DST wall-clock bug.** Slot times built as `startOfDay + minutes` (elapsed, not wall-clock); on spring-forward a 07:00–08:00 window yields 08:00 (outside window), on fall-back 06:00 (before it). Doc comment falsely claims `Calendar.nextDate` is used. Shipped tests dodge it (2026 US transitions are Sundays; test windows are weekday-only) | `ReminderEngine.swift:141-143, 202-206` | Wall-clock materialization + post-validation per §9 contract 1; transition-day tests incl. Lord Howe 30-min zone | ✅ **closed by PR16** |
| R2 | **FaceTime-by-email broken.** Email passes validation, then gets phone-normalized into a mangled `facetime:` URL | `DeepLinkBuilder.swift:12-21`; missing param case `DeepLinkBuilderTests.swift:19` | Pass emails through verbatim; property test §8 (decision #27) | ✅ **closed by PR17** |
| R3 | **Wrapping allowed ranges silently skipped** (`range.end <= timeOfDay` treats 22:00→01:00 as past) while `TimeRange` documents wrap support | `ReminderEngine.swift:182`, `TimeOfDay.swift:30-32` | Decision #28: reject wrap in allowed ranges at validation; quiet hours stay wrap-aware; tests | ✅ **closed by PR16** |
| R4 | **Degenerate window schedules at a disallowed instant** (returns input date; comment says "caller should surface a UX error"; no caller checks; a test codifies the bad behavior) | `ReminderEngine.swift:150-154, 210-212`; `ReminderEngineTests.swift:168-183` | `nextAllowedSlot → Date?`; editor refuses zero-capacity saves; SchedulingPass skips+badges on nil; rewrite the codifying test | engine semantics ✅ **closed by PR16**; editor half ✅ **closed by TF-05 (PR23)**, evidence `zeroCapacityRefusesSave` and `validationNilIffSaveWrites` (`ReminderWindowsViewModelTests`); SchedulingPass: TF-07c (PR #67) writes no cadence row for zero capacity (occasion rows don't use capacity, §9 contract 4), cancels a pending one, and records the contact (`zeroCapacityContactIds`; evidence `zeroCapacityWithADueRowCancelsAndRecords`, `zeroCapacityContactGetsNoRow`, `zeroCapacityCancelsThePendingRow`). TF-07e slice 2 keeps a due row fired instead of cancelling it (`zeroCapacityWithADueRowKeepsItFired`, renamed from `zeroCapacityWithADueRowCancelsAndRecords`) and adds `zeroCapacityContactKeepsOccasionRows`. ✅ **closed by TF-07g**: the badge sits on Contact Detail's Reminder window row (`zeroCapacityContactShowsTheWindowBadge`), and the pass sets each contact's entry when it checks that contact (`zeroCapacityRecordFollowsEachContactTheRunReached`). |
| R5 | **Same-day-late occasion jumps a year.** Install at noon on the birthday → no birthday nudge until next year | `ReminderEngine.swift:244-248` | §9 contract 4: fire at next possible moment today; test | engine recurrence ✅ **closed by PR16**; quiet-hours application wired in TF-07c (`occasionQuietHoursUseOverride`, `SchedulingPassOccasionTests`). Plumbing ✅ **closed by TF-07e slice 4**: the fire time goes in an OS request (`sameDayLateOccasionIsScheduledOnce`). TF-07a adds the pure rule `ReminderEngine.occasionFireDate(for:in:timeZone:)` (tests in `AnnualRecurrenceTests` and `OccasionFireDateDSTTests`); the rule is in §9 contract 4, in the sentence that begins "The quiet hours are the effective window's". TF-07c wires it. |
| R6 | **Batching groups by exact Date equality**; reminders in the same window minutes apart never batch | `ReminderEngine.swift:271-275` | Decision #30 slot-start snapping; digest identity `digest-{slotStartEpoch}`; tests | ✅ **semantics closed by PR16**; plumbing ✅ **closed by TF-07e slice 4** (`threeOverdueInOneSlotGetOneDigest`) |
| R7 | **Channel validation contradicts §8:** telegram `@handle` rejected; messenger m.me URLs rejected; `custom` limited to http(s) killing `slack://` etc. | `ChannelCatalog.swift:48-55, 91-93, 133-138` | Normalize/strip per §8 table; any-scheme custom URLs; parametric + property tests | ✅ **closed by PR17** |
| R8 | **Never-contacted semantics diverge:** engine says due-now; VMs say `?? createdAt` — same contact "not overdue" on screen, "scheduled" by engine | `ReminderEngine.swift:126-129` vs `OverdueViewModel.swift:82`, `UpcomingViewModel.swift:124` | Decision #29: engine adopts `?? createdAt`; divergence test | ✅ **closed by PR16** |
| R9a | **Global window injection.** `UpcomingViewModel` has no silent default; production launch opens GRDB and `AppRuntime.makeProduction` resolves the persisted singleton before tabs appear. Missing or invalid storage produces a visible retry state, never a mock fallback | `UpcomingViewModel.swift`, `AppEnvironment.swift`, `AppLaunchCoordinator.swift` | Production launch uses the stored global window; mock launch is explicit and DEBUG-only | ✅ **closed by GitHub PR #42 and TF-02 / GitHub PR #44** |
| R9b | **Per-contact override and live refresh: ✅ closed by TF-05 (PR23).** Overrides were unresolved anywhere in the UI, a stored-window change did not refresh an open Upcoming, and the ReminderWindows screen rendered `defaultV1()` display-only with a `.constant` Toggle | `ReminderWindowsScreen.swift:7,226`, `UpcomingViewModel.swift` | Live editor + repository read/write + override resolution in SchedulingPass (§9) | closed by TF-05 (PR23). Evidence: `overrideWindowReshapesCadenceRow`, `updateWindowReshapesRowsAndHorizon`, and `editedWindowSurvivesRelaunch` (`UpcomingViewModelWindowTests`, `ReminderWindowPersistenceTests`), plus the XCUI `testReminderWindowEditReshapesUpcoming`. The SchedulingPass half of §9 resolution moves to TF-07 with R10's swap, which deletes Upcoming's interim resolution. |
| R10 | ✅ **Closed by TF-07f.** **Upcoming re-derived on the fly** instead of reading persisted reminders reactively (§9 promised an indexed read + stream) | `UpcomingViewModel.swift:118-146` | `ValueObservation` over `ScheduledReminder ⋈ Contact`. TF-07b adds `ReminderRepository.observeSchedule()` and `ScheduleSnapshot` (§9a), with contract tests on both backends. The pass reads the snapshot from TF-07c. From TF-07f Overdue and Upcoming read it and show its persisted rows (`persistedCadenceRowIsTheOnlyCadenceRow`, `upcomingFollowsScheduleWritesWithoutALoad`). | PR25 (TF-07f) |
| R11 | **Placeholder strings/stubs shipping in real screens:** hardcoded "Today, 6:30 pm" next-reminder; "next digest at 6:00 pm"; Contact Detail's Caught up/Snooze/Log-other and channel action plus Overdue channel actions are muted, unavailable content pending TF-04/TF-08; inert Merge "Skip" | `ContactDetailScreen.swift`, `ContactDetailScreen+Cards.swift:80-83, 90-93`, `ContactDetailScreen.swift:342-350`, `UpcomingScreen.swift:26`, `OverdueScreen.swift`, `MergeDuplicatesScreen.swift:108-112` | Each stub wired or removed by the PR owning its screen; **zero inert interactive controls at Phase 2 exit** (§10 rule) | Horizon/All stubs removed ✅ **closed by TF-01 modernization / GitHub PR #24**; Caught up/Snooze/Log-other ✅ **closed by TF-04 / PR22** (Snooze via `SchedulingPass`'s DB-only stub, R52). **Removed by TF-05 (PR #63):** the Overdue "Quiet until 6:00 pm." footer time (owner ruling 3, 2026-10-11: https://github.com/consideratesoftware/FondestMobileApp/pull/63#issuecomment-6170431309); the Contact Detail "Next reminder: Today, 6:30 pm" row and the Overdue "next digest at 6:00 pm" label and digest-time row (owner ruling 7, 2026-10-12: https://github.com/consideratesoftware/FondestMobileApp/pull/63#issuecomment-6170431309); the Overdue footer sentence "Reminders stay inside your chosen windows." (owner ruling 12, 2026-10-15, approving engineering-manager call 1: https://github.com/consideratesoftware/FondestMobileApp/pull/63#issuecomment-6198010966). TF-07g restored both live values from the persisted rows: Contact Detail's Next reminder (`nextReminderShowsThePersistedSlot`) and Overdue's "Next reminder" footer (`nextDigestIsTheEarliestListedSlotAhead`) ✅. **Removed by TF-05 fast-follow (owner ruling 15, PR #63):** the Contact Detail cadence card's muted "Change, unavailable" stub (`contact-detail.cadence-change-unavailable`) ✅. **Removed by TF-08 slice 1:** the preferred-channel card's "Change, unavailable" stub and the muted "Open <Channel>, unavailable" control, which is now a real button ✅. **Removed by TF-10:** the inert Merge "Skip"; Skip now stores the pair ✅. **Removed by TF-11 (PR29, slices 2 and 4):** the Settings "Onboarding preview" row, an inert control. Its replacements are the Settings Contacts access row and "Choose people to keep in touch with" ✅ |
| R12 | **Merge never persists** (no `ContactGroup` written; `env.groups` unused) and detector sees only `preferredChannelValue` instead of full handle sets | `MergeDuplicatesViewModel.swift:44-55` | PR28 scope + `phonesJson`/`emailsJson` inputs | ✅ **closed by TF-10**: Merge and Unmerge write through `SchedulingPass.regroup`, and the detector reads every handle (`detectorSeesEveryHandle`) |
| R13 | **Edit Contact shipped as a navigation trap and remains a read-only stub:** the hidden Back button and mixed navigation APIs made Edit unreachable or inescapable; the interim screen now removes inert form actions | `EditContactScreen.swift`, `ContactDetailScreen.swift` | Never-hidden escape route; real form lands in PR27; audit test added (see R16) | escape route ✅ **closed by TF-01 slice 1**; real form ✅ **closed by TF-09**, evidence `testEditContactSavesANameChange` and `testEditContactUnsavedChangesAsksBeforeLeaving` |
| R14 | **Full onboarding remains incomplete.** TF-02 adds the persisted launch gate, Contacts pre-prompt, resumable first import, denial/retry paths, and non-inert proof link. Imported contacts deliberately remain untracked, so a fresh import populates All Contacts while Overdue and Upcoming may remain empty. Starter-contact selection (including marking the chosen contacts tracked), the notification step, and Contacts re-entry after **Continue without contacts** remain absent | `OnboardingScreen.swift`, `FondestApp.swift`, `AppLaunchCoordinator.swift` | Complete the 3-screen starter-contact and notification flow, including tracking the selected starters and Settings re-entry for Contacts, per §10.8 | PR29 (notification step: TF-11, whose queue row lists "notification ask"). **Progress, TF-11 slices 1 to 4 (merged as PR #68, `a301d83`):** the starter step and the Settings Contacts re-entry are built. **Closed by TF-11 slice 5** (branch `claude/tf-11-notification-ask`): the notification step is the fourth onboarding step. |
| R15 | **Transparency screen's 3 "Open" links inert**; repo URL hardcoded — verify before launch | `TransparencyScreen.swift:123, 183-187` | Wire `openURL`; confirm `github.com/consideratesoftware/FondestMobileApp` is the public repo URL | ✅ **closed by TF-15**: the 3 rows are buttons that open the repository, `ios/README.md` and `scripts/check-no-network.sh`. Every outside address lives in `PublicLinks.swift`, and the repo URL was confirmed public on 2026-11-29 (`publicLinksAreHTTPSAndTheRepositoryLinksShareItsRoot`, `testTransparencyOpenRowsAreButtons`) |
| R49 | **Upcoming drops already-overdue contacts during an active reminder slot.** `ReminderEngine` intentionally returns the slot start for deterministic batching, but the ViewModel rejects it when that start is earlier than `now` | `UpcomingViewModel.swift` | Keep the active-slot row while preserving its slot-start identity; pin a regression at 18:30 for an 18:00–22:00 slot | ✅ **closed by TF-01 scheduled-audit follow-up** |
| R50 | **One corrupt stored Contact makes All Contacts unavailable indefinitely.** The fail-closed repository read preserves the raw row and prevents silent data loss, but the screen has no way to show healthy rows alongside a visible corruption warning | `Repositories.swift`, `AllContactsViewModel.swift` | Add a corruption-aware read path that returns healthy contacts plus surfaced diagnostic state; never delete or silently skip the corrupt row; prove healthy contacts remain usable and the raw row survives | ✅ **closed by TF-03 / PR21**: `ContactRepository.fetchAllWithDiagnostics()` returns healthy contacts plus a diagnostic per undecodable row; `AllContactsViewModel` shows the healthy set with a corruption count/banner; `fetchAll()` stays fail-closed for callers (duplicate detection, import) that need all-or-nothing. Scope note: the tolerance covers `ContactRecord.toDomain()` decode failures (malformed JSON, invalid stored enum/UUID) — GRDB row decoding of the SQLite columns themselves still throws through `fetchAllWithDiagnostics()`, since a raw type mismatch there is a schema-level integrity problem this pass doesn't try to paper over. **R50 delivers visibility, not remediation** — identifying which contact is corrupt and repairing it is deferred to R53 |
| R53 | **Corrupt-row identification and repair remain unavailable.** R50's banner tells the user a row exists that couldn't be read, but nothing lets them find out which contact it was or do anything about it — no name, no repair action, and the reconciler deliberately skips corrupt rows on both its refresh and archive paths, so a corrupt row's banner never clears on its own. The banner copy currently reads "...needs attention" while no remediation path exists to act on; that wording is this gap's responsibility to resolve, not R50's, since it shipped describing a real (if incomplete) state honestly at the time | `ContactCorruptionDiagnostic`, `AllContactsViewModel.corruptionMessage` | Viable path for whoever picks this up: `ContactCorruptionDiagnostic` already carries `systemContactRef`, and the underlying system contact stays readable via `CNContactStore` even though the *stored* row doesn't decode — resolve that ref back to a `CNContact` for display, then offer re-import (rewrite the row from the system contact) or delete (drop the corrupt row for good). Natural home is alongside TF-15's export/delete surfaces rather than a standalone PR; that same slice should revisit the banner copy once a real action exists to point it at | TF-15 (or its own follow-up) |

### P1 — spec/doc integrity

| R | Defect | Where | Fix | PR |
|---|---|---|---|---|
| R16 | Edit Contact missing from the audited-screens table AND the audit suite (violates accessibility.md rule 10) | `ios/docs/accessibility.md:76-89`, `ScreensAccessibilityTests.swift` | Add row + test | ✅ **closed by TF-01 slice 1** |
| R17 | `NSContactsUsageDescription` is read-only copy; §11 requires the edit mention before write-back ships. `NSCalendarsFullAccessUsageDescription` is absent, and `CNContactBirthdayKey` is intentionally not requested until PR30 activates birthday ingestion | `project.yml:84-86`, `ContactsSource.swift` | Reword with PR27; with PR30, add the calendar key, re-add the birthday key, and disclose that read in the Contacts pre-prompt | ✅ **closed**: PR27 half by TF-09, PR30 half by TF-12 (`InfoPlistTests.contactsPurposeMentionsBirthdaysAndDates`, `InfoPlistTests.calendarPurposeIsSpecificAndReadOnly`) |
| R18 | `PrivacyInfo.xcprivacy` has empty `NSPrivacyAccessedAPITypes`; SQLite/GRDB file-timestamp access will need required-reason entries at submission | `ios/Fondest/PrivacyInfo.xcprivacy` | Populate against Apple's current category list during Phase 3 prep | PR34/§20 |
| R19 | Root markdown was exempt from link checks, and README referenced nonexistent `docs/DOMAIN_MODEL.md` and `android/` paths | `README.md`; `guards.yml` | README references ✅ **closed by TF-01 slice 1**; root Markdown checks cover repository root and `ios/docs/` | ✅ **closed by GitHub PR #39** |
| R20 | **CLAUDE.md misroutes agents (5 stale claims):** iPhone 15 destinations (CI uses 16 Pro); "Platform/ currently empty" (has Contacts adapter); PrivacyInfo said to live in `Resources/`; `pr3AuditCategories`/"PR3 follow-ups" naming (actual: `structuralAuditCategories`, "Sensory-audit carve-outs"); "snapshot job declared `if: false`" (it's a comment, no job) | `CLAUDE.md:37,41,78,80,92,111` | Rewrite (done in the same change set as this doc v1.0); future edits follow sibling-PR rule | ✅ **closed by TF-00 / GitHub PR #22** |
| R21 | `Package.resolved` gitignored while GRDB floats `from: 6.29.0` — contradicts reproducible-build claim | `.gitignore`, `project.yml` | Commit the resolved GRDB revision | ✅ **closed by GitHub PR #39** |
| R22 | `RegardsUITests` placeholder target in no scheme/workflow; `PlaceholderTests.swift` in unit bundle | `ios/RegardsUITests/`, `RegardsTests/PlaceholderTests.swift` | Delete both placeholders and the ownerless target | ✅ **closed by GitHub PR #39** |
| R23 | Mock and GRDB repositories previously had no shared contract tests | `FondestTests/Data/RepositoriesTests.swift` | Shared contracts cover all six protocols on both backends, including failure and normalization semantics | ✅ **closed by TF-02 / GitHub PR #44** |
| R24 | Upcoming has focused representative-state, identity, ordering, boundary, failure, and transition-source tests but not its complete behavior suite. ContactDetail has spoken-label coverage only (`ContactDetailInteractionLabelTests`); its load, error, and derived-string behavior still has no unit suite. MergeDuplicates was also missing a suite at rebaseline. | `ios/FondestTests/Features/` | Add the remaining coverage with the PRs that touch each VM | ContactDetail (`ContactDetailViewModelTests`) and Overdue/Upcoming action + `observeTracked()`/snooze suites ✅ **closed by TF-04 / PR22**; MergeDuplicates ✅ **closed by TF-01 modernization / GitHub PR #24**; Upcoming reactive-pipeline suite ✅ **closed by TF-07f** (`upcomingFollowsScheduleWritesWithoutALoad`, `onlyPendingAndFiredRowsReachUpcoming`) |
| R25 | `CNContactsSource.fetchAllContacts` blocks a cooperative-pool thread for the full enumeration (5k-contact stall); `@unchecked Sendable` justified only by comment | `ContactsSource.swift:69, 98-125` | Move enumeration off the pool; synthetic 5k regression in PR21, physical A15 budget confirmation at TF-18 | ✅ **off-pool fix + synthetic 5k regression closed by TF-03 / PR21** (`runOffCooperativePool` dispatches `enumerateContacts` onto a GCD global queue instead of the calling cooperative-pool thread); physical on-device A15 budget confirmation remains TF-18 |
| R26 | Force-unwrapped calendar math in the engine (`date(byAdding:)!`) | `ReminderEngine.swift:162,203-205` | Eliminated by the R1 rewrite (incl. `resolveFeb29Fallback`) | ✅ **closed by PR16** |
| R27 | accessibility.md documents `waitForContactDetailReady` as canonical — the helper was reverted in PR #12 and doesn't exist | `ios/docs/accessibility.md:166-175` | Correct to the plain-identifier wait actually in use | ✅ **closed by TF-01 slice 1** |
| R28 | Simulator name drift: iPhone 15 (CLAUDE.md, docs), 15 Pro (`audit-stress.sh:25`), 17 Pro (CI) | multiple | Standardize on iPhone 17 Pro | ✅ **closed by TF-01 slice 1** |
| R29 | Unmerged `origin/ios/section-header-accessibility-label` (+7 lines) likely fixes the known ~20% "Label not human-readable" audit flake | branch | Merge; then 3× audit-stress to confirm flake death | ✅ **closed: branch merged in PR16; PR20–PR22 stress runs `30427994098`, `30457303394`, and `30514794147` passed 5/5 consecutively** |

### P2 — hygiene / hardening

| R | Item | Where | Fix | PR |
|---|---|---|---|---|
| R30 | Stale worktree with obsolete parallel scaffold (`generate_pbxproj.py`, old Domain, committed `.xcuserstate`) + prunable branch `claude/crazy-franklin-75fc28` + stray `.git/t9FBrGy` + ~16 merged local branches | `.claude/worktrees/`, `.git/` | Merged-branch cleanup completed (18 remote, 38 local) and automatic source-branch deletion enabled. Preserve the live worktree's 32 untracked files and the three patch-inequivalent `codex/pr24-pre-stack-rebase-20260730` commits; dry-run reports no prunable worktree. The patch-equivalent Android branch and empty `.git/t9FBrGy` are safe only after their active worktree is switched and exact targets are rechecked. | PR19 follow-up (open) |
| R31 | Domain coverage floor absent (§13 promises near-total); coverage collected but unenforced | `ios-ci.yml` | ≥95% xccov gate on the complete `Domain/**` source set (96.88% on merged head) | ✅ **closed by GitHub PR #39** |
| R32 | Guard gaps: domain-purity misses `@preconcurrency import` / `import class Contacts.X` / `import Network`; privacy-grep misses `NSURLConnection`, `CFSocket` | `guards.yml:33,46` | Shared source-boundary scripts reject every listed form, and canonical plus trusted-review workflows call those scripts | ✅ **closed by TF-01 trusted gate prerequisite (GitHub PR #26)** |
| R33 | Dead SwiftLint config: `function_body_length` threshold block while the rule is disabled | `.swiftlint.yml` | Remove the unreachable threshold block | ✅ **closed by GitHub PR #39** |
| R34 | Mock seeds miss ContactGroup/InteractionLog/occasion — merged chip, interactions card, occasion tags unreachable & unauditable; `UpcomingRowState.id = UUID()` per build breaks diffing (R36) | `MockRepositories.swift`, `UpcomingViewModel.swift` | Seed all three; stable cadence ids use `contactId+kind`, while persisted occasion rows use their reminder id to prevent same-kind collisions | ✅ **closed by GitHub PR #42** |
| R35 | Importer aborts mid-batch on first row error | `ContactsImporter.swift:56-64` | Per-row tolerance + counts | ✅ **closed by TF-03 / PR21**: `runFirstLaunchImport` catches and logs each row's write failure, counts it in `Result.failed`, and continues the pass; a failed row never joins the resolved-ref set, so a rerun retries it |
| R36 | (folded into R34) | — | — | ✅ **closed by GitHub PR #42** |
| R37 | `LSApplicationQueriesSchemes: []` while builder already emits `discord://` | `project.yml:80`, `DeepLinkBuilder.swift:43-45` | Add `discord` when deep links go live | PR26. Closed by TF-08: `project.yml` lists `discord` and `canOpen` is asked for `.discord` only. |
| R38 | `TimeOfDay` precondition bypassed by synthesized `Decodable` — corrupt DB JSON can materialize minute=2000 into calendar math | `TimeOfDay.swift:10-13` | Custom `init(from:)` enforcing range | ✅ **closed by PR16** |
| R39 | Migrator seeded top-level Optional JSON as the text `"null"` instead of SQL NULL | `DatabaseMigrator.swift`, `Records.swift` | Append-only v2 normalizes legacy rows; new writes use SQL NULL; decoding remains defensive | ✅ **closed by TF-02 / GitHub PR #44** |
| R40 | Unused asset colorsets (`Ink`,`Muted`,`Background`) + two comments describing a code↔xcassets sync that doesn't exist | `Resources/Assets.xcassets`, `FondestColors.swift`, `accessibility.md` | Delete or wire; fix comments | ✅ **closed by GitHub PR #42** |
| R41 | Contrast registry incomplete vs UI reality (white-on-accentInk CTAs, accentInk-on-surface, danger-on-surface unlisted) | `FondestColors.swift:70-83` | Extend `contrastPairs` + tests | PR34 |
| R42 | `audit-stress.yml` header described obsolete PR-trigger behavior | `audit-stress.yml` | Header ✅ **closed by TF-01 scheduling-policy commit `f563915`**; GitHub PR #39 clarifies pending-run coalescing | ✅ **closed on current `main`** |
| R43 | Stale smoke-doc step ("Phase 0 scaffold" splash subtitle that no longer exists) | `accessibility-smoke.md:19-21` | Update script | ✅ **closed by TF-01 slice 1** |
| R44 | `LSApplicationCategoryType` = social-networking in project.yml while the listing plan says Productivity primary | `project.yml:94` | Align with §20 category decision | PR34 |
| R45 | 8.4 MB `Substack_banner.png` sitting at repo root (ignored but clutter); `.DS_Store` files | repo root | Move banner to journal assets outside the repo; OS files stay ignored | anytime |
| R46 | `InteractionLog` doc comment referenced nonexistent `ContactRepository.markCaughtUp`; `Channel.isAvailableOnIOS` remains an intentionally documented Android-port seam | `InteractionLog.swift`, `Channel.swift` | Keep the comment truthful and retain `isAvailableOnIOS` only while the Android port owns the divergent implementation | comment ✅ **closed by PR16**; zero-caller `Contact.effectiveWindow` removed by TF-02. TF-04/PR22 does not touch `Channel.swift` — its Log-other channel picker uses `Channel.allCases` directly, no `isAvailableOnIOS` filter — so "owned by PR22" overstated a PR that never calls it; corrected. The property stays zero-caller on iOS by design (it's `{ true }` for every case here; Android's port returns `false` for iOS-only channels), unowned by any iOS PR. |
| R47 | Invalid persisted timezone identifiers silently fall back to the device timezone, changing reminder timing without consent | `ReminderWindow.swift`, `Records.swift` | Validate IANA identifier and reject malformed persisted windows | ✅ **closed in PR16 review** |
| R48 | Slot-start snapping can schedule a future-due contact before `overdueAt`; repeated-hour snapping can choose a boundary from the wrong UTC occurrence | `ReminderEngine.swift` | Distinguish already-overdue from future-due targets; resolve fall-back boundaries relative to the search instant; regression tests | ✅ **closed in PR16 review** |
| R51 | `ContactsReconciler.redeterminedPreferredChannelValue` only re-derives a stale `preferredChannelValue` for `.phoneCall`/`.email`. `sms`/`whatsapp`/`signal` are phone-sourced and `facetime` is phone-or-email-sourced too (`ChannelCatalog.metadata`), so they can go just as stale — not a live bug today only because nothing before PR27 lets a user set or edit `preferredChannelValue` directly (importer-derived preferreds are always `.phoneCall`/`.email`), so there's nothing yet that could diverge for those four channels | `ContactsReconciler.swift` | Extend re-derivation to `sms`/`whatsapp`/`signal`/`facetime` as part of PR27 (`EditContactScreen`), the PR that first makes `preferredChannelValue` user-editable and turns this from a scope gap into a live correctness requirement | ✅ **closed by TF-09**: the re-derivation covers every phone and email channel, and a save refreshes the mirror from the refetched card through the same rule (`EditContactViewModelTests.saveUpdatesTheLocalMirrorFromTheRefetch`) |
| R52 | **Closed, staged review round 12 — inverted from its original finding.** Originally: Overdue and Upcoming shipped Caught up / Snooze as real per-row buttons, not the swipe actions §10 describes, because both screens were `ScrollView`/`FondestCard`-based and SwiftUI's `.swipeActions` only functions inside `List`; recorded then as a deliberate, owner-approved interim deviation, not a defect requiring a fix. Owner decision, round 12: revisit it anyway, before anything shipped to a device — the icon-only row redesign that made three per-row buttons fit (the row-crowding fix this same lane had just landed) was scaffolding for a control layout being deleted, not something worth carrying forward. Both screens now render via `List(.insetGrouped)`, and Caught up / Snooze are real `.swipeActions` — Overdue keeps both (swipe right/left); Upcoming keeps only Caught up, cadence rows only, since it never had a Snooze control of its own. The `List` migration reused the app's existing tokens and the shared `SectionHeader` primitive as each `Section`'s header content, verified by screenshot against the old `FondestCard` look before proceeding (both screens' resting states and their swipe reveal), and needed one addition `ScrollView` never did: an explicit `.safeAreaInset(edge: .bottom)`, since `List` does not reserve space for the floating/minimizing tab bar the way the old `ScrollView`'s trailing `Color.clear.frame(height: 40)` implicitly assumed a bar that *did* reserve some (found by screenshot at the bottom of the scroll, not by reasoning about the number — the failure mode was content and the Overdue footer rendering underneath the bar). Tap-to-act awaits TF-08: round 12 also replaced both screens' row tap, previously a push to Contact Detail, with a native `.alert` that previews the channel action by name (`"Would call <name>"`, `"Would open WhatsApp with <name>"`) and is explicit that it is not wired yet — seeded here rather than a new R-item since it is the other half of the same swipe redesign, not an unrelated gap. VoiceOver rotor access to the swipe actions, under the same spoken names the buttons carried, and the row's combined name+overdue announcement, are pinned by `FondestAccessibilityTests` rather than left to reading the modifier chain — see that suite for the specific tests. That pinning is what caught a second, real regression the modifier chain alone did not reveal: `List` does not collapse a `Button`-rooted row to one accessibility element the way the old `ScrollView` did, even with `.accessibilityElement(children: .ignore)`/`.combine` present — Overdue leaked one child, Upcoming leaked four, confirmed by `row.children(matching: .any).count` rather than assumed from the modifier being there. Fixed with `.accessibilityRepresentation`, substituting the row's whole accessibility subtree instead of trying to hide or merge the real one; see `ios/docs/accessibility.md`'s Test patterns §4 for the full investigation and why this is a standing rule for every future `List` row, not an Overdue/Upcoming-specific patch | `OverdueScreen.swift`, `OverdueRow.swift`, `UpcomingScreen.swift`, `Channel.swift` | Closed by this round; wiring the channel-action alert into a real deep link (rather than a preview of one) remains TF-08's, unchanged from what R11/R58 already say | closed |
| R54 | ✅ **Closed, staged review round 11.** `SchedulingPass.snooze` now reads the contact first and rejects (`false`, `@discardableResult`) rather than writing for an untracked or no-cadence contact — closed at the write itself, not by guarding the two callers that happen to exist today. Widened slightly past the original finding's exact wording: `contact.isActive` is checked in the same guard too, since the contact is already in hand and the check costs nothing — both shipped callers already re-fetch and check it themselves, so this is a no-op for them and only matters for the same class of future caller the rest of this fix is about. Original finding, kept for context: neither this §14 PR22 stub nor either shipped caller (`OverdueViewModel.snooze`, `ContactDetailViewModel.snooze`) checked first, unreachable through either caller today (both only offer Snooze for a row already computed as overdue) but real for any future caller reaching `ContactDetailViewModel.snooze()` — `public`, gated only on `isActive` — some other way. `SchedulingPass` now takes a `ContactRepository` dependency it previously deliberately lacked | `SchedulingPass.swift`, `ContactDetailViewModel.swift`, `OverdueViewModel.swift`, `AppEnvironment.swift` | — | closed |
| R55 | **Corrected, round 7: the previous text here was wrong** — `SchedulingPass.snooze` already resolves its 7-day push through the persisted reminder window's own `timeZone`; `AppRuntime.init` builds the scheduler's calendar with `Self.calendar(for: window.timeZone)`, not `userCalendar` (fixed in round 6, misdiagnosed in round 6's own register entry). The real, remaining gap: `AppRuntime` — `window`, `userCalendar`, and `scheduler` alike — is constructed once at launch (`AppLaunchCoordinator.runtime` is set once and only cleared to `nil` on retry/reset) and never rebuilt. A window-timezone edit mid-session would leave `scheduler`'s calendar on the stale zone for the rest of the session. Same root cause R9b already names ("a stored-window change does not refresh"), and, before TF-05, unreachable for the identical reason R9b gives: `ReminderWindowsScreen` was the display-only mock (`.constant` Toggle, no save path). TF-05 made it a live editor, so the edit is now reachable. The editor cannot change the timezone (see the fix column) | `AppEnvironment.swift`, `AppLaunchCoordinator.swift` | **Owner ruling 2026-10-11, replacing the earlier fix (rebuild `AppRuntime` on a window edit):** that rebuild would create a second `SchedulingPass`, which voids R59's per-contact lock, so it must not happen. Until TF-07, TF-05's editor never changes a timezone: the global editor writes back the `timezoneIdentifier` it loaded, and a per-contact override copies the global window's (`saveNeverChangesTimezone`), so the scheduler's calendar can't go stale. TF-07 fixes this inside the single `SchedulingPass` it makes the sole writer. `SchedulingPass` stores `private let calendar` from its init (`SchedulingPass.swift:43`, set at lines 98-104) and `snooze` uses it directly; TF-07 must instead derive the calendar from the window's `timeZone` at the start of each pass, and must never build a second runtime or `SchedulingPass` | ✅ **closed by TF-07c** (PR #67, §14 PR25), evidence `passReadsWindowTimeZonePerRun` (`SchedulingPassSnoozeWindowTests`, both backends) and `globalSaveRunsThePassOnTheSameScheduler` (`SchedulingPassTriggerTests`, both backends). |
| R56 | **Partially closed, staged review round 11 (promoted from deferred).** `overdueSummary` half: fixed. `ContactDetailViewModel.load()` now reads `scheduler.pendingSnoozeDate(contactId:)` — a narrow read added to `SchedulingPass` itself rather than the full `ReminderRepository` dependency this row originally assumed TF-07/PR25 would need to bring first; see that method's own doc comment for why the narrower fix turned out to be enough. `overdueSummary` suppresses overdue state outright while a pending snooze is still in the future, mirroring `OverdueViewModel.makeOverdueRow`'s identical guard, and `snooze()` reloads on success so the screen reflects it immediately instead of waiting on an unrelated trigger. Same class of bug this session found four times over: Overdue claiming "all caught up" on a corrupt row, Upcoming confirming a caught-up that didn't happen, `record()` reporting success after a no-op write, and this — a screen telling a user something false on a success path. Still open, a different gap with a different owner: `nextReminderLabel`'s separately-tracked hardcoded "Today, 6:30 pm" placeholder (R11), untouched by this fix. **Removed (owner ruling 7, 2026-10-12: https://github.com/consideratesoftware/FondestMobileApp/pull/63#issuecomment-6170431309):** the hardcoded "Today, 6:30 pm" row is gone, and its real value comes with TF-07. | `ContactDetailViewModel.swift`, `SchedulingPass.swift` | Wire `nextReminderLabel` to a live persisted-reminder read the same way `overdueSummary` now is, once TF-07/PR25 gives this screen (or the app generally) that surface | TF-07 (PR25) for `nextReminderLabel` only |
| R58 | **No global default communication channel.** `UserProfile` holds only onboarding and entitlement state, and the importer derives every `Contact.preferredChannel` as `.phoneCall`/`.email` with no user input. TF-04 collapsed the row's channel icon to three symbols by action type (phone, video, message), so WhatsApp, Signal, Telegram, Messenger, Discord, Instagram, LinkedIn and email all render as one message bubble — the spoken label still names the specific channel, but a sighted user can no longer tell them apart at a glance. A global default makes the bubble unambiguous for the majority of rows. Owner decisions: the default is `.sms`, it lives in **Settings, not onboarding** (onboarding is where users are lost, and at that point they have not seen their contacts or formed a view on how they reach them), and per-contact overrides come separately via TF-09/PR27, on Contact Detail's channel card | `UserProfile.swift`, `Records.swift` (migration), `SettingsScreen.swift`, `ContactsImporter.swift` | Ship with TF-08/PR26, not before: every channel control is inert ("Open <Channel>, unavailable", no button trait) until PR26 supplies deep-link routing, so a default shipped earlier would configure behaviour that does not exist and would itself be an inert control | TF-08 / PR26. The global default, its Settings picker and the importer rule are closed by TF-08. The per-contact channel choice is closed by TF-09: Contact Detail's channel sheet, v6's `preferredChannelChosen`, and a default change that skips a chosen contact. |
| R59 | ✅ **Closed, staged review round 18 — closed on the review's trace, not on this lane's own claim.** `SchedulingPass` serialises every mutation through one shared FIFO lock (`runFull()`, `run(for:)`, `snooze`, and `recordInteraction`, which holds the caught-up transition, the log, and the restore inline), so no two mutations overlap and no decision taken before a suspension can be applied after another's write. TF-07c collapsed the earlier per-contact key to this one key, because `runFull()` touches every contact. The lock belongs to the one `SchedulingPass` that `AppRuntime` holds, and every screen reaches it through `AppRuntime.scheduler`. Round 18 traced the lock race-free end to end and asked for the promotion; the owner granted it. **Why that sequencing mattered:** this row claimed closure three times before — rounds 13, 14 and 15 — and each time the next review found a further interleaving, because the entry described the fix intended rather than the case analysis done. Rounds 14–16's compare-and-set machinery (conditional upsert, state read-back, `.userCaughtUp` marker row, and the two `ReminderRepository` methods serving them) was **removed**, not layered under the lock: it caused three of the four blockers across those rounds, and its deletion resolved two more outright. Regressions revert-verified on both backends — disabling the lock fails them — plus a twelve-way concurrent mixed-mutation test as a deadlock and starvation check. **Load-bearing premise:** the lock is actor state, so it serialises only callers sharing one `SchedulingPass`; `AppRuntime.scheduler` is a single `let` handed to every screen, and a second instance in production would void the guarantee silently. The restore-compensation window that was R60 is closed by TF-07d. **Ruling (PR #70 comment 6597810494, 2026-10-31):** R60's compensation folds into TF-07's single lock span with no schema token, so no other mutation can interleave with the caught-up transition, the log, and the restore. | `SchedulingPass.swift`, `Repositories.swift`, `GRDBMinorRepositories.swift`, `MockRepositories.swift` | — | closed |
| R60 | ✅ **Closed by TF-07d (PR #70).** `restorePendingAfterFailedCaughtUp` could revert a newer catch-up, because `caughtUp` and its compensating restore were two lock acquisitions. `recordInteraction` now runs the caught-up transition, the log, and the reschedule inside one lock span, and the caught-up and restore calls are gone from the API. Two accepted exceptions remain, stated in §9a: a double write failure leaves the row `user_caught_up`, and a log whose timestamp move fails persists its `InteractionLog`. | `SchedulingPass.swift`, `InteractionLogging.swift` | Acceptance: `compensationCannotRevertNewerCatchUp` (`SchedulingPassCaughtUpTests`, `interleave: .runFull` and `.snoozeThenCaughtUp`) fails with the lock released around the `InteractionLogging` call, and is green with the lock in place. | TF-07d (PR #70) |
| R61 | **Known-untested paths in TF-04's interaction surface, listed rather than left implicit.** Recorded at the owner's direction (staged review round 19) as a counterweight to this register having over-claimed closure four times: an explicit list of what is *not* covered is worth more than prose, and gives PR25 something concrete to inherit. ~~(a) `OverdueViewModel.snooze` has no post-generation-bump regression.~~ **Closed, round 20**: `snoozeReloadCorrectsLoadStartedAfterGenerationBump`, using the `GatedUpsertReminderRepository` this gap said would have to be built first. (b) `ObservationSubscriptionToken.deinit` is not proven to cancel its subscription Task and unregister the observer — the stated reason the type exists. (c) No end-to-end test drives a real GRDB `observeTracked()` error through to the view models clearing their token and re-subscribing on the next `load()`; `observeTrackedEndsStreamOnRealGRDBError` proves only that the stream finishes. (d) No parity test for a tracked-set emission that changes nothing. ~~(e) `SchedulingPass`'s per-contact lock (R59) is untested under task cancellation.~~ **Closed, round 20**: `cancelledWaiterDoesNotStrandTheLock`. Worth recording that **no code change was needed** — the property already held, because `unlock` hands the lock to the next waiter regardless of that waiter's cancellation state, so the chain still drains. The test was mutation-checked rather than trusted: breaking the hand-off makes the runtime report `SWIFT TASK CONTINUATION MISUSE: lock(_:) leaked its continuation` and the waiters hang, so the test is load-bearing. Do not "fix" the lock's cancellation handling on inspection alone — the missing piece was the proof, not the behaviour | `OverdueViewModel.swift`, `ObservationSubscriptionToken.swift`, `SchedulingPass.swift`, test targets | (a) and (e) are closed (round 20, at this register's own direction). (b)–(d) remain and fold naturally into TF-07/PR25, which replaces the observation and re-derivation paths they cover. TF-07b adds `observeSchedule()`, tested by `ScheduleObservationContractTests` and `ScheduleObservationSnapshotContractTests` (both in `ios/FondestTests/Data/`). Item (d) is specific to `observeTracked()`. `observeSchedule()` has its own no-op parity test (`observeScheduleNoOpWriteParity`), but that does not close (d). No screen reads `observeTracked()` after TF-07f, so (d) moves to the backlog: delete `observeTracked()` or add its parity test. **Delete each item as it gains a test; delete the row when all five are gone** | TF-07 (PR25), (d) backlog, except (a) and (e) |
| R62 | **`nextAllowedSlot` searches only 8 days, so a window whose only allowed day lands in a spring-forward gap returns nil for the week before it.** The search loops `dayOffset` over `0..<8` (`ReminderEngine.swift:199-202`). When the only allowed weekday's slot lies wholly inside the gap, that day is skipped, and the next occurrence (7 days later) is outside the loop. A slot that starts in the gap but ends after it, such as 02:00 to 04:00, resolves to 03:00 and fires, so only a slot wholly inside the gap is skipped. The result is nil for each probe date in the seven days before that weekday. §9 item 2 says nil means the window can never fire, but this window fires again the following week. `UpcomingViewModel.buildRows` then drops the cadence row (`UpcomingViewModel.swift:397-401`). The editor's save check (`canFire`, `ReminderWindowsViewModel.swift:329-334`) probes `nextAllowedSlot` at `clock()` and again 8 days later, so the editor saves that window. The engine still returns nil for the seven probe dates, so the Upcoming row drop stands. Owner ruling 14 (2026-10-15: https://github.com/consideratesoftware/FondestMobileApp/pull/63#issuecomment-6198010966) keeps the engine fix with TF-07. TF-05 keeps the editor's second probe as a workaround, to be removed when TF-07 fixes the engine search. | `ReminderEngine.swift:199-202`, `UpcomingViewModel.swift:397-401`, `ReminderWindowsViewModel.swift:329-334` | Keep searching until the first allowed weekday occurrence that exists, or bound the search by the window's own days rather than 8 days. Add a regression test: a Sunday-only window whose slot falls in the 2026-03-08 gap (America/New_York), probed from the preceding Sunday, returns the following occurrence, and the editor saves it. Owner: TF-07 (engine). | ✅ **closed by TF-07a (PR #66)**, evidence `nextAllowedSlotReachesOccurrenceAfterGapOnlySunday` and `nextAllowedSlotReachesOccurrenceAfterLordHoweGapOnlySunday` (`ReminderEngineDSTTests`), and `gapOnlyWindowSavesWithSingleProbe` (`ReminderWindowsViewModelSaveTests`). `nextAllowedSlot` searches 15 days, and the editor's `canFire` probes once. |
| R63 | **`nextAllowedSlot` can fire outside the window, and can skip a slot, in Australia/Lord_Howe's 30-minute fold.** Found by pr-correctness on PR #66. Two causes. (1) Foundation's `repeatedTimePolicy: .last` fails in two places in Lord Howe: the fall-back fold's second pass, so a slot starting inside the repeated 01:30–02:00 never yields its second-pass candidate; and real times right after the spring-forward gap (02:30–02:59 on 2026-10-04). (2) The candidate filter checked only the slot end, so a Sunday-only 02:45–03:30 window returned 02:30, an out-of-window fire (R1 class). **Accepted residuals (owner ruling 5, 2026-10-17; owner ruling 7 on PR #66).** Where a candidate's wall clock falls outside its slot, both functions skip it; other wrong instants pass through with the listed effects. Accepted residuals with pins: (a) Antarctica/Troll 2026-10-25, where an occasion in the first pass fires at the first pass's quiet end, 02:45 +02:00, although the clock re-enters quiet at 02:00 +00:00 (`trollFirstPassOccurrenceFiresAtTheFirstPassQuietEnd`); (b) the fall-back wrapping-quiet shortcut, America/Havana on 2026-11-01, where occurrence 00:10 -04:00 with quiet 00:05–00:00 returns nil although 00:00–00:04 -05:00 is allowed (`havanaWrappingQuietInTheFoldSkipsTheNotification`). Lord Howe's pre-fold occurrence is no longer a residual: it waits for its second quiet end, 01:45 +10:30 (`0f131ba`, `lordHoweOccurrenceBeforeTheFoldWaitsForTheSecondQuietEnd`). Pacific/Chatham's fall-back sub-slot is an accepted residual (c), with no repo pin (owner ruling 5: a later fire inside the window). Verifier reproduction, 2026-04-05: window 02:59–03:44, quiet 03:21–03:41; probes at 02:45, 02:50 and 02:58 +12:45, with `includingContainingSlot` true and false, all return 03:41 +12:45 instead of 02:59 +12:45, because Foundation gives the first pass for both `.first` and `.last`. The in-progress path in a fall-back fold, where Foundation's `.last` returns the first pass (Lord Howe 2026-04-05, Antarctica/Troll 2026-10-25), is covered by the fix below. There the path could return the earlier interval's slot start (Lord Howe slot 01:45–02:00, probe 01:45 +10:30 returned 01:45 +11:00), so the digest identity could collide with an earlier digest. **Fixed in TF-07c (`1aecf8f`):** an in-progress candidate is rejected when its wall clock leaves the slot before `date`. Lord Howe 2026-04-05 and Antarctica/Troll 2026-10-25 (probe 01:15Z) no longer return the earlier interval's start (`secondPassProbeStartIsNotFromTheFirstPass`, `repeatedSlotPassesDoNotShareAStart`, and `noProbeOnATransitionDayGetsAnEarlierIntervalsStart` in `ReminderEngineInProgressSlotStartTests`). **Fixed in TF-07c (`1aecf8f`) for Chatham's spring gap:** the transition instant is a quiet-end candidate, so a quiet end inside the gap fires at the 03:45 gap end, not 04:00 (`chathamQuietEndInTheGapFiresAtTheGapEnd`, `chathamQuietEndAtTheGapEnd`). Effect in every remaining case: a skipped slot or notification, or a later fire inside the window; never a fire outside the window (verifier sweep, 2026-10-17: 0 out-of-window violations across 144 zones with 2026 transitions; not repo tests). The in-progress filter (`846cdb5`) is defensive. `probeInsideASlotReturnsAnInstantInsideIt` (`94b4f73`) is a guard that the pre-fix code passes. A pr-correctness harness of 5.5M `nextAllowedSlot(includingContainingSlot: true)` calls across all 144 zones with 2026 transitions found the pre- and post-fix outputs identical (2026-10-17; not repo tests). | `ReminderEngine.swift`: `nextAllowedSlot` and its `materialize` helper | Out-of-window fires: ✅ **closed by TF-07a (PR #66)**, fix `39d45db` (out-of-window closure), and `846cdb5` is defensive. Skips and later fires inside the window remain accepted residuals. The earlier-interval slot start and Chatham's spring-gap end are ✅ **closed by TF-07c** (`1aecf8f`). Digest identity (`digest-{slotStartEpoch}`) is not closed here: TF-07e assigns it, so this row covers the slot start only. Evidence (red on `3a2e7a1`): `ReminderEngineLordHoweTests` (`slotStartingAfterTheGapDoesNotStartInsideIt`, which returns 02:45 for the Sunday-only window and never 02:30; `everyReturnedSlotStartIsInsideItsSlot`, a 15-minute sweep of 7 slot shapes across both Lord Howe transition weeks) and `OccasionFireDateDSTTests` (`lordHoweSecondPassOccurrenceFiresAfterItself`, `lordHoweQuietEndAfterTheGapIsExact` per minute, `lordHoweQuietEndBeforeTheFoldIsExact` per minute, `nuukQuietEndInsideTheGapIsDropped`, and the New York wrapping range in the gap). | TF-07 (engine); PR #66 |
| R64 | **Contacts tracked long after import start overdue.** Decision #29 anchors a never-contacted contact at `createdAt`. A contact imported months ago and tracked today, from the starter picker or Settings, is overdue at once. The owner accepted this for TF-11 (owner ruling of 2026-10-17). `ContactTrackingContractTests.trackingOldImportAnchorsAtCreatedAt` pins the current behavior | `ContactRepository.updateTracking` (`ios/Fondest/Data/Repositories.swift`); the never-contacted anchor (`ReminderEngine`, R8) | Owner-directed follow-up: a tracked-since anchor, so the first cadence counts from the tracking date. Changing the anchor changes the pin and needs a new decision-log entry | Backlog, after TF-10 (TF-10 rewrites the same never-contacted anchor) |
| R65 | **Settings starter picker: a slow save can pop a re-pushed picker.** A Done or Skip in Settings → Choose people that finishes after Back and reopening the picker can pop the new copy, because the save's pop check reads only the top route. Owner decision of 2026-10-29: ship PR #68 with this gap and follow up. The Settings save now runs the scheduling pass before Save returns, so the window is longer. | `ios/Fondest/App/FondestApp.swift` (starter picker `onFinish`) | Per-push token, so only the push that started a save can pop it. | Follow-up task (TF-11) |
| R66 | **`SchedulingPass` awaits inside its single FIFO lock.** `runFull()` and `run(for:)` await `observeSchedule()`'s first emission and the injected `occasions` closure while holding the lock. GRDB delivers observations on the main queue by default, so a slow main thread stalls every `snooze` and `recordInteraction` call; the occasions closure sits in the same span. `recordInteraction` also holds the lock across `InteractionLogging`'s reads and writes (TF-07d), so a slow contacts or interactions write stalls the same callers. Latent while production occasions are `[]`. | `SchedulingPass.swift` | Scope: TF-07e for the snapshot read (a one-shot off-main fetch for the pass's own read); TF-12 / PR30 for the occasions source (read it before the critical section). Acceptance: the lock is not held across those awaits, or a test shows a slow occasions source cannot starve `snooze` or `recordInteraction`. The lock spans the off-main `fetchSchedule()` await (§9a) and the occasions await. Slice 1 replaced the main-queue observation with that read, so the main-queue stall is history. From slice 4 the lock also spans each sync's notification center calls. TF-12 closes the occasions half: no pass entry awaits a Contacts or Calendar read while it holds the lock. `OccasionStore` is refreshed before each coordinator pass, outside the lock, and the pass reads only its cache under the lock. Each entry that reads occasions awaits the store's first load (`loadIfNeeded()`) before it takes the lock, so on a cold launch the first Caught up, Snooze, Log other, regroup, `run(for:)` or notification action waits for that read outside the lock, and a failed or pending first read is never taken for "no occasions": until a source has one good read, the pass leaves the occasion rows and OS requests that source could have written alone (§9a) (`SchedulingPassOccasionSourceTests.slowOccasionReadDoesNotBlockCaughtUpOrSnooze`, `coldStartEntryReadsOccasionsOutsideTheLock`, `SchedulingPassUnknownSourceTests`). | ✅ **closed by TF-12** |
| R67 | **TF-06 notification Caught up can log one interaction for a contact untracked mid-action (narrowed, not closed).** `recordInteraction(.caughtUpFromNotification)` checks `isCadenceEligible` on the read the writes use, inside the pass's lock, so an untrack that lands before that read is refused. A Contacts write between that read and `interactions.append` can still log one interaction, the same window the `isActive` check has. | `InteractionLogging.swift`, `SchedulingPass.swift` | Owner ruling 2026-10-31: narrowed, accepted. Acceptance: a conditional write in `Repositories.swift` closes the `isActive` window, or the gap is accepted as final. | TF-07g or later (owner); TF-11 for the conditional write |
| R68 | **A window edit after a cadence delivery, then a clock set back before the contact's overdue time, re-armed the fired row once.** As found, the no-re-nag hold (§9 "Notification fired") kept a fired cadence row at or after the start of the slot holding `overdueAt` in the current window, or, once `overdueAt <= now`, at or after its anchor (last interaction, or creation). An edit that moved that slot's start past the delivered slot defeated the first test, and a rollback before `overdueAt` defeated the second. The pass then wrote a pending row at the next slot, which delivered one extra notification for the same cycle and was held after that. Verifier probes (abc3489, both backends): delivered 06-10 18:00, window edited to 18:30-19:00, clock set to 17:00, giving a pending row at 06-10 18:30; a row that joined the 18:00 slot, window edited to 18:15-19:00, clock set to 18:20, giving a pending row at 06-11 18:15. It never missed a reminder or fires outside the window. It was rare: the iOS clock is automatic by default, so this needed a manual rollback past `overdueAt` after an edit. Production can't change the window timezone: it is set once when the database is created, and the editor copies it. A fix that read only the current snapshot couldn't tell this from a lengthened cadence (`dueRowIsRederivedWhenTheCadenceLengthens`); the fix needed the cycle's `overdueAt` stored on the row (a §7 column and a migration). v4 added that column and replaced this hold with the stored-cycle hold, `firedCycle >= overdueAt` (§9a C1). | `SchedulingPass.swift` (no-re-nag hold in `reschedule`) | Closed by v4 in round 12 (owner ruling, 2026-11-08, comment 6724676351). Both verifier probes are pinned by `windowEditThenClockRollbackDoesNotReArm(probe:)` (`SchedulingPassFiredRowTests+Cycle`). The round 12 verifier held slice 2 on all 11 criteria (PR #73 comment 6749743763). The pass still trusts the clock at the first run after a cadence edit, which stores the cycle (§9 "Notification fired"). So a cadence lengthened with no run before the clock is set back to before its new `overdueAt` gives 1 extra reminder: the second rollback exception in §9, accepted without reopening R68 (owner answer, 2026-11-09, comment 6749742961), pinned by `cadenceEditThenClockRollbackBeforeTheFirstRunReArmsOnce` (`SchedulingPassFiredRowTests+Cycle`). | TF-07e (slice 2) |
| R69 | **A clock set back across an occasion's rollover re-armed that occasion once.** As found (before v4): An occasion row had one id per contact and kind, so the first run after the occasion's day replaced the fired row with next year's pending occurrence (§9 "Annual recurrence"). If the device clock was then set back to the occasion day before its fire time, the nearest occurrence was this year's again, no fired row was left to hold it, and the pass wrote it pending. It delivered a second time and was held after that. Example (both backends): a 06-12 birthday delivered at 09:00; a run on 06-13 wrote 2027-06-12 09:00; the clock was set to 2026-06-12 08:00, which gave a pending row at 2026-06-12 09:00. It never missed an occasion or fired in quiet hours. A fix that read only the snapshot couldn't tell this from a clock that ran ahead past the occasion and was corrected before its fire time, and the 2026-11-06 ruling accepted the double to avoid a miss. The fix needed the last fired occurrence stored on the row (a §7 column and a migration). v4 added it and holds next year's row in both cases. So a clock that ran ahead and was corrected notifies at most once, while it was ahead, and misses the occasion if iOS didn't deliver it then; the owner chose that (owner answer, 2026-11-09, PR #73 comment 6749742961; test `fastClockPastAnOccasionThenCorrectedDoesNotReArm`). Latent until PR30: production occasions are `[]`. | `SchedulingPass.swift` (occasion hold in `reschedule`) | Closed by TF-07f. Narrowed in round 12. The recorded rollover case is closed by v4, pinned by `occasionRolloverThenClockRollbackDoesNotReArm` (`SchedulingPassOccasionRolloverTests`) and `firedOccasionSurvivesAClockSetBackAYear` (`SchedulingPassFiredRowTests+Cycle`). The narrowed case: an occasion whose next-year row a rollover run wrote and a later run cancelled (the contact was untracked or archived, or the occasion left its source) re-armed once after the contact returned and the clock was set back to that day or earlier. TF-07f closes it: the snapshot carries cancelled occasion rows, and a cancelled row keeps its `firedCycle`, so the pass holds the occasion (tests `cancelledNextYearOccasionRowDoesNotReArmAfterARollback`, `SchedulingPassOccasionRolloverTests`, and `observeScheduleCarriesPendingFiredAndCancelledOccasionRows`, `ScheduleObservationContractTests`, both backends). The owner asked for this case to be fixed too, in a later PR (owner answer, 2026-11-09, comment 6749742961), which replaces the 2026-11-06 acceptance for it. The fix changed the snapshot contract the screens read, so it shipped with TF-07f, which moves Overdue and Upcoming onto that snapshot (TF-07 row). | TF-07e (slice 2); TF-07f (narrowed case); TF-12 (PR30) |

## 20. Release engineering & App Store playbook

### Versioning & branching

- `main` is always releasable; feature branches → PR → a merge method allowed
  by the active main ruleset. Repository settings expose squash, rebase, and
  merge, but ruleset `15488213` currently admits only rebase and merge. Version
  `CFBundleShortVersionString` stays `0.1.0` until the internal TestFlight
  feature freeze, then becomes `1.0.0` (decision #35's version rule survives
  its expired date). `CFBundleVersion` increments every TestFlight upload
  (integer, monotonic). Tag releases `ios-v1.0.0`; release notes come from
  merged PR titles.
- Freeze rules: after the external TestFlight candidate, only P0/P1 fixes;
  every merge re-runs the full checklist below.

### App Store Connect — record state & required fields

Created 2026-04-15: name **"Regards: Stay in Touch"** (bare "Regards" was taken), bundle `com.consideratesoftware.regards`, SKU `regards-ios`, iOS platform. A record cannot change its bundle id, so create a new record: name **"Fondest: Stay in Touch"**, bundle `com.consideratesoftware.fondest`, SKU `fondest-ios`, iOS platform. Leave the old record as it is. The bundle id changed with the rename (decision #61), so the renamed app is a new install with its own container: no stored data has to stay readable and no migration is needed. Everything else is empty. Fill order:

**Before first TestFlight upload:**
1. Subtitle (30 chars): `Private personal CRM` (fallbacks: `Local-first contact reminders`, `No cloud. No account. No ads.`).
2. Keywords (100 chars): `stay in touch,friends,family,reminder,contacts,personal crm,relationships,keep in touch,private,offline`.
3. Category: **Primary Productivity, Secondary Lifestyle** (final call at entry; update `LSApplicationCategoryType` to match, R44).
4. Age rating questionnaire → 4+.
5. **Privacy Policy URL** (required even collecting nothing) — one page on GitHub Pages: "Fondest collects no data. The app has no network access by design." + contact email.
6. App Privacy section → **"Data Not Collected"** every category. This is the centerpiece; triple-check.
7. TestFlight beta app description + external group; export compliance: `ITSAppUsesNonExemptEncryption = false` in Info.plist (only OS-provided encryption) so uploads skip the crypto questionnaire.

**Before App Store submission:**
8. Description (4000 chars): lead with the emotional hook from journal post #1 ("the friend from your wedding you haven't called in a year"), then reminder windows → one-tap deep links → provable privacy → what it deliberately won't do → one-time price. Mirror the post-#1 voice; don't write marketing-speak.
9. Promotional text (170 chars, hot-editable): launch framing.
10. Support URL: GitHub Issues. Marketing URL: the Substack.
11. Screenshots: 6.9"/6.7" set (1320×2868 / 1290×2796), 3–10 shots: Overdue, Upcoming, Contact Detail (deep-link button visible), Reminder Windows editor, Transparency screen, widget. Frame with one-line captions; the Transparency shot is the differentiator — don't bury it.
12. App icon 1024×1024 (no alpha/rounded corners) — export from Bakery per the asset plan.
13. Copyright `© 2026 Considerate Software LLC`. Trade rep info (Korea) skip unless targeting KR at launch.
14. Pricing: Tier-A $4.99 anchor + auto-pricing per storefront per §4 tiers; verify IN/BR land ₹99-class/R$9.90-class. IAPs: `unlock.lifetime`, `tip.coffee`, `tip.thanks`, `tip.feature`, all non-consumable (ids in `BillingProductID.swift`), created, localized, attached to the submission build. **Small Business Program enrollment confirmed before launch.**
15. App Review notes: no account needed; no demo credentials; "This app contains no networking code by design (ATS uses strict defaults with every exception disabled; source is public at github.com/consideratesoftware/FondestMobileApp). You will observe zero outbound traffic. Contacts write access is used only for user-initiated single-field edits."

### Pre-submission verification (run at freeze AND at submission)

1. Full CI green on the release SHA; audit-stress 5/5 ×3.
2. Fresh-install device pass: onboarding → permission grants AND denials → import → windows edit → notification fires in-window → deep link opens → caught-up → digest → widget → purchase (sandbox) → restore → export → delete-everything.
3. **Network capture session (Proxyman on device): zero outbound flows** outside StoreKit/OS. Record it — this becomes the §11 transparency video.
4. `PrivacyInfo.xcprivacy` required-reason entries verified against Apple's current list (R18).
5. VoiceOver full-flow smoke; Dynamic Type accessibility5 spot pass.
6. DB migration test from a v1-schema store (simulating a Phase-0-era TestFlight install upgrading).
7. Archive builds reproducibly from a clean checkout (`xcodegen generate && xcodebuild -onlyUsePackageVersionsFromResolvedFile archive`).

### Rejection playbook

Most likely flags for this app: (a) **2.1 performance/completeness** — reviewer can't see reminder value quickly → the review notes include a 60-second "how to see a reminder fire" script (set cadence 1 day, window = now); (b) **5.1.1 permission purpose strings** — keep strings specific (R17); (c) **privacy label mismatch** — we collect nothing, labels say so, PrivacyInfo agrees; (d) IAP restore/trial confusion — Restore button visible in Paywall AND Settings. Respond in Resolution Center within 24h; if metadata-only, fix without re-review; never argue, clarify.

### Launch-day runbook

Release the approved build manually at ~9am ET → verify live in 2–3 storefronts → publish journal post #10 (launch) → Product Hunt launch → press emails (MacStories, Privacy Guides forum, 9to5Mac tips, r/privacy where rules allow) with the press kit (one-pager, screenshots, network-capture video link, source link) → pin the GitHub Discussions welcome thread → watch crash/feedback channels; hotfix bar is P0-only for week 1.

## 21. Maintenance & operations playbook

**Weekly (steady state):** triage GitHub Issues + store reviews (respond to every review, year 1); check TestFlight/App Store crash reports (organizer); scan support inbox; merge dependabot-equivalent manual checks — GRDB releases reviewed, bumped deliberately with `Package.resolved` diff + full test pass (never auto-bump; decision #37).

**Per release (any version):** the §20 pre-submission verification list, scaled to change size; sibling doc updates; refreshed Exodus report (Android, once it exists) and network-capture spot check; tag + release notes; journal post if user-visible.

**Quarterly (year 1):** geo-tier pricing review vs FX drift (document in a journal post per §15.6); competitive-landscape refresh of the §4 table; accessibility re-audit with the newest Xcode audit categories; dependency + toolchain review.

**OS-beta season (June–September, annually):** from WWDC beta 1, run the full suite + manual smoke on each beta of iOS N+1; fix deprecations before GM; re-verify ATS/privacy-manifest behavior changes and the Contacts/EventKit permission UX (Apple reshapes these regularly — iOS 17 did for Calendar; iOS 18 did for Contacts with the limited-access picker: **test limited-Contacts-authorization mode explicitly**, it's the likeliest silent breaker for this app; if `CNAuthorizationStatus.limited` exists in the target SDK, the importer and reconcile paths must handle a partial universe without archiving unseen contacts — add that test before the first fall-OS release). The same "don't archive on an ambiguous read" posture applies to `.authorized`: a ref missing from a `fetchAllContacts()` result — wholesale-empty or only partially populated — only archives once it's stayed missing for at least `ContactsReconciler.archiveDebounceFloor` (5 minutes), confirmed by a later `.authorized` pass that still doesn't see it, since a single miss (or two of them moments apart) is equally consistent with a mid-restore resync as with a genuine deletion (§7). That floor is measured across relaunches, not just within one process's uptime — `AppLaunchCoordinator` persists the "first seen missing" timestamp (hashed, in `MissingContactRefStore`) so a device restart or app kill between the two passes doesn't reset the clock and leave a genuine deletion stuck unarchived forever (§7).

**Incident response (no telemetry by design, so signals are humans):** crash spike = App Store crash organizer + review keywords + support mail. Reproduce → hotfix branch from the release tag → expedited review request if P0 (data loss / notifications dead / launch crash). The user-initiated diagnostic mailto is the only "log" pipeline; keep its payload useful (app version, OS, device, last-migration id, counts — never contact data).

**Data-integrity guarantees:** any future migration `vN` ships with an upgrade test from every prior shipped schema; the export names its schema (`"schema"`, the last migration id) and an import, when built, is tested against it (V2 sync candidate depends on it); "Delete everything" must remain instant and total.

**Community/comms:** journal cadence per §11b (biweekly floor, event posts on milestones); roadmap board updated when scope decisions happen, not after shipping; V2 candidates graduate only through a decisions-log entry with a scope cut somewhere else — the UpHabit scope-creep lesson is standing policy.

**Android start gate (from §14):** iOS crash-free ≥99.5% over 2 trailing weeks, support <30 min/day, and the §19 register at zero open P0/P1. Then the port begins with the domain test suite translation, not with UI.

---

*End of document.*
