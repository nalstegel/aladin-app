# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

**Aladin** is an internal Flutter app (Android + iOS) for a Slovenian carpet-cleaning
business, used only by employees. It replaces paper logs for order intake, per-rug
production tracking (wash → dry → measure/price → ready), and proof-of-return
(customer signature). The UI, docs, and domain terms are in Slovenian.

Read [plan.md](plan.md) fully before making non-trivial changes — it is a living
project log (owner decisions, exact done/not-done status, gotchas) that a fresh agent
session should read before touching code. [README.md](README.md) is the shorter
user-facing description of the domain model with a diagram of the status flow.

## Core invariant — read this before editing status logic

An **order** (`WorkOrder`) bundles one or more **rug items** (`RugItem`), each with
its own QR-coded ID (e.g. `1847-2`) and its own status
(`awaitingPickup → awaitingWash → drying → finishing → ready → returned`).

**An order's status is never set directly — it is always derived from its items'
statuses.** `Repository._recompute()` in [lib/data/repository.dart](lib/data/repository.dart)
is the *only* place allowed to set `order.status`, and every mutation method in
`Repository` ends by calling it. If you add a new rug/order status or transition,
update `_recompute()` and the corresponding tests in
[test/production_flow_test.dart](test/production_flow_test.dart).

## Commands

```bash
flutter pub get                 # install deps
flutter test                    # run all tests
flutter test test/production_flow_test.dart   # run one test file
flutter analyze                 # must report zero issues
flutter run                     # run the app (seeds demo data on first launch)
```

If `flutter analyze` crashes with a `FormatException`, the project path likely
contains a curly apostrophe (e.g. an iCloud `Desktop - Nal's MacBook Air` folder);
`dart analyze` gives the same result without crashing.

**Never boot a simulator/emulator or run `flutter run` yourself** to visually verify
UI changes — the owner checks those manually. Rely on `flutter analyze`/`flutter
test` and code review instead; if visual verification is genuinely needed, ask
first.

Release builds (Android only, signed + minified):
```bash
./tool/release_android.sh "opis sprememb"   # builds arm64 release, uploads to Firebase App Distribution
```
Requires `android/key.properties` (gitignored) pointing at a real keystore — see
plan.md §4.3 for one-time owner setup. Never let a debug-signed APK reach employees
(Android can't upgrade an install across signing keys).

Firebase console actions (`flutterfire configure`, `firebase login`, `firebase
deploy`, enabling Auth providers) require the owner's Google login and cannot be
done by an agent — surface the exact command for the human to run instead.

## Architecture

```
lib/
  models/      immutable data classes (WorkOrder, RugItem, Customer, AppUser,
               catalog types, ReturnProof, StatusEvent) — no logic beyond
               computed getters (e.g. RugItem.m2/basePrice/computedPrice)
  data/
    repository.dart   StateNotifier<AppState>; ALL mutations go through here
    app_state.dart     immutable snapshot of the whole app + lookup helpers
    store.dart         DataStore abstract interface — the backend abstraction
    auth.dart          AuthService (Firebase email/password sign-in)
    alerts.dart        bell alerts derived from order state; seen-state per device
    stats.dart         pure `computeStats()` behind Več → Statistika (plan.md §4.18):
                       production counts by date a piece FIRST became ready,
                       revenue by return date — keep those two timelines apart
    push.dart          FCM, topic-based: `zaposleni` (all) + `admini` (revenue summaries)
    navigation.dart    shell/orders tab providers, for cross-tab deep links
    seed.dart          demo data
    providers.dart     Riverpod providers built on repositoryProvider
  ui/
    dashboard/     "Danes" (Today) — Hiter vnos + 4 collapsed accordion blocks
                   (Prevzemi danes / Vračila danes / Delavnica / Potrebna akcija)
    orders/        5 top-level tabs (Naročila/Čaka pranje/Sušenje/Pripravljeno/
                   Dostave) with counters, search, channel filter — tab logic in
                   data/order_phases.dart; pickup_sheet.dart (surcharges at
                   physical pickup), ready_lists.dart (Pripravljeno + Dostave)
    rugs/          single rug: measure sheet, finish sheet (extras/discount/price)
    scanner/       scanner TAB (live camera) + work lists + ScanCaptureScreen
    customers/     CRM (auto-built from order history)
    notifications/ bell alert list
    more/          menu hub: rug types, extras, stats, users, settings, backup, help
  core/          theme (Inter, fixed color per status), Fmt, scan-code normalization
functions/       Cloud Functions for push — NOT deployed, see functions/README.md
```

Bottom nav has 5 tabs; the scanner is tab index 2 (the centre button), not a
pushed route. Its camera only runs while that tab is selected — `ScannerScreen`
takes an `active` flag from the shell for exactly this reason. The pushed
full-screen scanner still exists as `ScanCaptureScreen`, used by the return flow.

**Backend is Firebase** (Firestore + Storage), behind the `DataStore` interface in
`store.dart`. `FirestoreStore` is the live implementation; `LocalStore` (device JSON)
and `InMemoryStore` (tests) remain as reference/test implementations. `Repository`
and all UI code are backend-agnostic by design — never make them depend on which
`DataStore` is active.

Non-obvious things in the live-sync path (`FirestoreStore.watch()` /
`Repository.init()` / `FirestoreStore.save()`), don't touch without understanding why:
- The incoming remote snapshot is assigned to `state` directly, never through
  `_commit` — otherwise every received snapshot would get written straight back to
  Firestore and phones would bounce writes off each other forever.
- The remote state is merged as `remote.copyWith(currentUserId: state.currentUserId)`
  — `currentUserId` (which employee is signed in on *this* phone) is deliberately
  device-local (`SharedPreferences`/Firebase Auth session), never synced, so an
  incoming snapshot doesn't log other phones' employees out.
- `DataStore.save(next, previous:)` — `_commit` passes the state the change was
  derived from, and the store writes **only entities that differ between the two**
  (identity diff, so every mutation must keep untouched entities as the same
  instance). The store must never keep its own "last saved" memory: it drifts from
  the phone's real state after every snapshot, and the next save then rewrote the
  whole collection with that phone's possibly stale copies — able to wipe other
  phones' work. Covered by `test/firestore_store_test.dart`.
- **No `await` before the first `commit()` in `FirestoreStore.save`.** It used to wait
  for the signature upload first; when that hung, nothing reached even Firestore's own
  queue, the phone showed the work from memory only, and the next snapshot erased it
  and reissued the order number (the most likely cause of the 25–27 Nov 2026 loss,
  plan.md §4.20). The signature is saved inline with the return and moved to Storage
  afterwards (`_moveSignature`).
- `FirestoreStore.save` writes a new document whole but an existing one only as an
  `update` of the changed fields (`changedFields`) — never `set`/`merge` for existing
  docs: a doc deleted by another phone must fail the write, not come back half-empty.
- Failed, pending and stalled (20 s unconfirmed) saves and lost connection are surfaced by `SyncStatus` →
  `SyncBanner` (above the bottom bar). Don't swallow a `save()` error again.
- **Every save is copied to disk first** (`Outbox`, synchronous, no `await`) and removed
  on server ack; `recoverUnsent` resends leftovers. Its `history` entry must stay in the
  SAME batch as the data: history is create-only, so that is what makes a resend apply
  at most once. A resend never overwrites a newer value — it becomes a conflict shown in
  Več → Varnostne kopije. Offline orders wait in `OrderDraftsNotifier` for a number.
- Forms that hold work use `FormMemory` (`ui/widgets/form_memory.dart`): change fields
  through `setState`, give it a `formVersion` that changes when the record does.
- Every changed doc is also appended to the Firestore `history` collection
  (append-only, full snapshot + before values + user; `functions/restore-history.js`
  can roll back to a time). Every new `RugItem.history` event carries the full rug
  data (`StatusEvent.data`, stamped centrally in `Repository._commit`). The `history`
  list is written with `arrayUnion`, never replaced.
- **Order numbers and new rug numbers come from the server**, never from a phone's own
  counter: UI calls `tryReserveOrderSeq` / `reserveItemIndexOrExplain`
  (`ui/orders/number_reservation.dart`) and passes the result to
  `createOrder(reservedSeq:)` / `addItemToOrder(index:)`. It is a Firestore transaction
  that also checks the id is free, so it fails offline on purpose (a new order then
  becomes a draft). Numbers only grow: gaps of deleted orders are never refilled. The counters doc is
  written only by that transaction (and the first-run seed) — never by `save()`.
- **Edit screens must pass `base:`** to `updateOrder` / `updateCustomer` (the object
  they opened with) so only the user's own changes are merged onto the latest record —
  never save a stale copy of a whole order/customer.
- Order status is derived on receive too (`_withDerivedStatus`, in memory only); the
  stored `status` is a cache. Derivation lives only in `Repository.derivedStatus`.
- A dead snapshot listener is restarted (`Repository._watchRemote`, on
  `bindAuthUser` and on a timer) — Firestore never revives a listener that errored.

Auth: one Firebase account per employee, email + password, no self-registration.
New accounts are always created as `worker` — nobody can self-assign `admin` (see
`firestore.rules`, and plan.md §4.2 for why an earlier draft was unsafe). Admins
manage roles in Nastavitve → Zaposleni. `AppUser.id` is the Firebase UID.

`main.dart` wires `_AuthGate` (signed in?) → `_DataGate` (data loaded + account
bound to an `AppUser` via `Repository.bindAuthUser`) → `AppShell`.

## V8 rules (plan.md §4.11) — don't undo these by accident

- **Print ≠ pickup.** Label print/reprint never changes status. Items leave
  `awaitingPickup` only via `Repository.confirmPickup` (the "Prevzeto pri
  stranki" sheet); scanning an `awaitingPickup` item opens that sheet.
- **Vnos/Iznos are order-level, entered at pickup** (`WorkOrder.orderExtras`);
  they never appear in Hitri obračun. Urin/Dlake are marked per item at pickup
  and arrive pre-selected in Hitri obračun.
- **V kombi is a flag** (`WorkOrder.inVanAt`), not a status — the order stays
  `awaitingDelivery`; `_recompute` clears it when the order leaves that state.
  Same for `calledAt` (Klicano). It is now only the manual way into Dostave —
  see "Planirana dostava" below.
- **Planirana dostava (plan.md §4.16).** Dostave = `WorkOrder.isInDeliveries(now)`:
  an `awaitingDelivery` order whose agreed return day (`deliveryAt`, set via
  Rok → Uredi / `Repository.setReturnTerm`) is today or earlier, **or** one
  marked V kombi. There is no "planned" status: the move out of Pripravljeno is
  derived from the date, so any list or counter that splits Pripravljeno from
  Dostave must use `containsOrder(…, now:)` / `isInDeliveries`, never `isInVan`
  alone. "Stranka pride po preproge" orders never get a term. A widget test that
  renders Pripravljeno, Dostave, Naročila or Danes must override
  `minuteClockProvider` with `Stream.value(...)` (else "Timer is still pending").
- **Order total = `billingFor()`** (`data/billing.dart`): items + order extras
  + delivery fee + minimum-50 € top-up (only channel `delivery`, only once all
  items are priced). Use it, never sum `item.price` by hand.
- **No red for "Zamuja".** Red is only for a late own pickup. Return deadline
  is a grey reminder (`returnReminderDays = 10`).
- Label kind comes from the order (`labelKindFor`): region (MB/CE/DOL) first,
  then LJ delivery vs Pripeljano.

## V10 rules (plan.md §4.12) — don't undo these by accident

- **Every call goes through `callCustomer`** (`ui/orders/call_customer.dart`) so
  `calledAt` is recorded whichever screen starts it. Don't call `callPhone`
  directly for a customer phone number.
- **Any `SnackBar` with an action uses `showUndoSnackBar`.** Flutter's default
  is `persist: true` when an action is present, so a plain one never goes away.
- **Dostave order is stored data** (`WorkOrder.vanOrder`, written only by
  `Repository.reorderVan`; unset = by ID), sorted with `sortedForVan`. There is
  no route generation — "Odpri pot" was removed on purpose.
- **Quick-finish type/extra order is by name keyword** (`sortedRugTypes`,
  `sortedQuickExtras`) because the Firestore catalog has no order field.
- **Labels are one layout** (`buildLabelLayout`) used by both the printer and
  the preview, and the Google-review label (`buildReviewZpl`) reuses it. The
  link lives in `lib/core/review.dart` and is empty until the owner supplies it.
- **Counters name their unit** ("46 naročil" / "68 kosov") — `Fmt.orders`,
  `Fmt.pieces`, `UnitCaption`.

## UI conventions (added in the 2026-08-29 redesign, plan.md §4.4)

- **Status labels live only in `enums.dart`.** Never hardcode a status string in
  a screen — the redesign renamed several (READY → Pripravljeno, Sušenje →
  V sušenju, Osebni prevzem → Pripeljano) and hardcoded copies would drift.
- `RugStatus.doneLabel` is the *past-participle* form ("oprano"), separate from
  `.label` ("Na pranju"). Order-card progress uses `StageProgress` in
  `ui/widgets/common.dart`: it measures how many rugs have *passed* the step
  most of them are stuck in, which is why it reads "3/8 oprano" and not
  "5/8 na pranju". Covered by `test/stage_progress_test.dart`.
- Shared widgets to reuse rather than re-roll: `AppCard` (has an `accent` left
  bar), `PageHeader`, `MenuGroup`/`MenuRow`, `FilterPill`, `SearchField`,
  `AvatarCircle`, `StatusChip`, `StageProgressBar`, `PlainProgressBar`.
- **Orders and items are listed by ID, smallest first** (plan.md §4.14). Sort
  with `compareOrderIds` (`core/order_id.dart`), never `id.compareTo` or a
  timestamp: ids are parsed (`LJ10-001` after `LJ2-001`, `-10` after `-2`), and a
  mixed list groups by region in filter order (LJ, MB, CE, DOL). The only
  exceptions are Dostave and Naročila, whose manual drag order (`vanOrder` /
  `intakeOrder`, `sortedForVan` / `sortedForIntake`) wins once set.
- Any button that completes a return must go through `ReturnFlowScreen`. The
  dashboard's "Vrni" only opens it — the scan-every-item-then-sign gate is the
  feature, not an obstacle to route around.

## Current known-incomplete areas (check plan.md §4 for the current state)

- iOS Firebase config was written on a machine without Xcode and has never been
  built/run — verify before assuming it works.
- Real-time sync across two physical phones and the signature→Storage upload path
  are implemented and tested against a fake store, but not yet verified against
  live Firebase on real devices.
- Firestore/Storage security rules exist but must be deployed
  (`firebase deploy --only firestore:rules,storage`) — treat them as not-yet-live
  until confirmed.
- Push notifications are written but **not functional**: the project isn't on
  Blaze and `functions/` has never been deployed (that includes the daily /
  weekly / monthly summaries, plan.md §4.17 — admins only, they carry revenue).
  See `functions/README.md`; `npm test` in `functions/` runs its tests. The in-app bell works regardless — it derives
  alerts from data already in the database.
- `ui/more/support_screen.dart` has empty contact constants. Nobody has supplied
  a support phone/email; the screen says so rather than inventing one.
