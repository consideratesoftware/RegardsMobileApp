# Regards — iOS

Native iOS app built against ARCHITECTURE.md §6 (Swift 6 / SwiftUI / GRDB,
iOS 17+). Source of truth for the Xcode project is [`project.yml`](project.yml);
the `Regards.xcodeproj` is regenerated from it.

## One-time setup

```bash
brew install xcodegen
```

You need Xcode 16 or newer. Swift 6 strict concurrency is on by default.

## Regenerate the Xcode project

Any time `project.yml` changes:

```bash
cd ios
xcodegen generate
```

Commit both `project.yml` and the regenerated `Regards.xcodeproj/`.

CI runs `xcodegen generate && git diff --exit-code` on every push — if the
committed xcodeproj drifts from `project.yml`, the build fails.

## Build + test

```bash
cd ios
xcodebuild \
  -project Regards.xcodeproj \
  -scheme Regards \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -onlyUsePackageVersionsFromResolvedFile \
  build

xcodebuild \
  -project Regards.xcodeproj \
  -scheme Regards \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -onlyUsePackageVersionsFromResolvedFile \
  test
```

The `test` action runs:

- **`RegardsTests`** — `swift-testing` unit suite for Domain, Data, Platform,
  and feature behavior.
- **`RegardsAccessibilityTests`** — XCUITest suite that launches the app and
  calls `XCUIApplication.performAccessibilityAudit()`. The one-run audit runs
  after merges to `main`; the five-run sweep runs nightly and by manual
  dispatch before release. UI pull requests require the staged accessibility
  reviewer and focused regressions; the manual VoiceOver smoke goes to the
  pre-release device pass (owner ruling, 2026-10-28). Releases require a
  green five-run sweep. See
  [`docs/accessibility.md`](docs/accessibility.md) for the standing rules.

## Purchases in Debug builds

A Debug build has no billing unless `REGARDS_BILLING=storekit` is set, so a
Debug build installed on a device never locks and shows no purchase cards.
Running from Xcode with the Regards scheme sets it and uses the local
`RegardsTests/StoreKit/Products.storekit`. To test real purchases on a device
without Xcode, create the products in App Store Connect and use a TestFlight
(Release) build.

## Execution plan

See [`../TESTFLIGHT_PLAN.md`](../TESTFLIGHT_PLAN.md) for the live queue and
restart checkpoint. `ARCHITECTURE.md` §14 remains the canonical scope and
acceptance-criteria map.
