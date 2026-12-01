# Aladin — Project Plan & Continuation Guide

> **Read this whole file before touching code.** It is written so an AI agent
> (or a human) opening this directory cold, with zero prior conversation
> history, can understand what this app is, why it's built the way it is, and
> exactly what to do next. If you are an AI agent: after reading this, also
> skim `README.md` (user-facing docs) and `lib/data/repository.dart` (the
> single source of truth for business logic) before making changes.

## 1. What this app is

**Aladin** is an internal operations app for a carpet-cleaning business
(Slovenian company). It is used **only by employees** (washers, front-desk
staff, drivers, admin) — never by customers. It replaces paper logs for:

- tracking pickups/deliveries by day (was a handwritten sheet)
- tracking each individual rug through wash → dry → measure/price → ready
- proving to a customer, with a signature, that their rugs were actually
  returned (the business had disputes about this before)

The original spec (in Slovenian, from the business owner) is preserved
verbatim at the bottom of this file in **Section 6**, because it is the
ground truth for *why* the data model and screens are shaped the way they
are. If any future requirement seems ambiguous, re-read Section 6 first.

### Core domain concept (do not violate this when extending the app)

An **order** (`WorkOrder`) is a bundle of one or more **rug items**
(`RugItem`). Each rug item:

- has its own ID like `LJ-001-2` (order id `LJ-001`, piece 2) — this exact
  string is also the QR code payload printed on its label. Order ids are
  per-location sequences (`LJ-`/`MB-` + zero-padded counter, see
  `lib/core/order_id.dart` and §4.7) chosen when the order is created and
  never changed afterward.
- moves through its own status independently:
  `awaitingPickup → awaitingWash → drying → finishing → ready → returned`
- **an order's status is NEVER set directly.** It is always *derived* from
  the statuses of its items. See `Repository._recompute()` in
  `lib/data/repository.dart` — this is the one function that decides order
  status, and it runs after every item mutation. If you add a new rug
  status or a new order status, this function must be updated, and it is the
  only place that should ever set `order.status`.

This "status is derived, not set" rule is the single most important
invariant in the codebase. Every UI action (advance, measure, finish,
override) goes through `Repository` methods that end by calling
`_recompute()`. Never add code elsewhere that sets `WorkOrder.status`
directly.

## 2. Tech stack and why

- **Flutter** (chosen over React Native / native — user asked "is Flutter a
  good idea?" and this was confirmed). One codebase for Android + iOS.
- **Riverpod** (`flutter_riverpod`) for state. `lib/data/repository.dart` is
  a `StateNotifier<AppState>`; all providers in `lib/data/providers.dart`
  derive from it.
- **mobile_scanner** for QR scanning (MLKit-backed, works well on both
  platforms).
- **signature** package for the finger-signature capture on return.
- **qr_flutter** for on-screen QR previews.
- Rug labels print directly to a **Zebra ZD230** thermal printer on the shop
  LAN: `lib/core/zpl.dart` builds raw ZPL, `lib/data/zebra_printer.dart` sends
  it over a plain TCP socket to port 9100 (no vendor SDK/plugin needed, same
  code on Android/iOS). Printer IP is a per-device setting (Nastavitve →
  Tiskalnik). Replaced the earlier A4 PDF/AirPrint flow (`pdf` + `printing`
  packages, now removed) — see 4.6.
- **Firebase (Firestore + Storage)** is the live backend as of 2026-08-26
  (`lib/data/store.dart` → `FirestoreStore`). `LocalStore` (JSON on device)
  still exists in the same file but is no longer wired up. See Section 4.1
  for exactly what is and isn't done.

Flutter SDK was cloned to `~/development/flutter` on the original dev
machine (not installed via a package manager) because Flutter wasn't
preinstalled. **On a new PC, check whether `flutter` is on PATH; if not,
either install it normally or clone stable branch as was done before:**
```bash
git clone --depth 1 -b stable https://github.com/flutter/flutter.git ~/development/flutter
export PATH="$HOME/development/flutter/bin:$PATH"
```
Android Studio + Android SDK + an emulator (`Resizable_Experimental` AVD) was
used for testing since **Xcode is NOT installed** on the original dev
machine (only Command Line Tools). iOS has never been built or tested —
only prepared for (see Section 3).

## 3. Current status: what is DONE

The app is a **fully working, locally-persisted prototype**. It has been
manually tested end-to-end on an Android emulator by simulating a real
worker's day: creating an order, scanning through wash/dry, entering
measurements, applying extras/discounts, confirming price, scanning all
items back at return time, and signing.

### Done — data model (`lib/models/`)
- `enums.dart` — `OrderChannel` (delivery/dropoff/b2b), `HandoverMode`,
  `OrderStatus`, `RugStatus`, `ExtraKind`, `CustomerType`, `UserRole`. All
  have Slovenian `.label` extensions.
- `customer.dart` — private person or company (B2B), with
  `defaultDiscountPercent` that auto-suggests at pricing time.
- `app_user.dart` — employee (worker/admin), used for "who did this scan".
- `catalog.dart` — `RugType` (price per m², min charge m²) and
  `ExtraTemplate` (named surcharge/discount: percent / per-m² / fixed).
  `AppliedExtra` is the snapshot actually attached to a rug item.
- `rug_item.dart` — the core entity. Computes `m2`, `chargeableM2` (respects
  min charge), `basePrice`, `extrasTotal`, `discountAmount`,
  `computedPrice`, `price` (uses `confirmedPrice` once set). Has `history:
  List<StatusEvent>` for full audit trail.
- `order.dart` (`WorkOrder`) — bundles items, tracks channel, handover mode,
  pickup/delivery/due dates, `returnProof`.
- `return_proof.dart` — the return fail-safe record: timestamp, employee,
  scanned item IDs, signature (base64 PNG), receiver name, or an admin
  override reason if no signature was possible.
- `status_event.dart` — one history entry (status, timestamp, user, note).

### Done — business logic (`lib/data/`)
- `app_state.dart` — immutable snapshot of everything (customers, orders,
  items, catalogs, users, `nextOrderNumber`). Has convenience lookups
  (`order(id)`, `itemsOf(orderId)`, `readyCount`, `orderTotal`, etc).
- `repository.dart` — **all mutations go through here.** Key methods:
  `createOrder` (also generates all `RugItem`s + QR IDs at once),
  `addItemToOrder`, `markOrderPickedUp`, `advance` (simple one-step
  transitions), `setMeasurements` (dry→finishing step, snapshots rug type
  price/min-charge onto the item), `finishItem` (applies extras/discount,
  confirms price, → ready), `sendBackToWash` (re-wash, clears confirmed
  price), `overrideStatus` (admin manual fix), `completeReturn` (writes
  `ReturnProof`, marks items `returned`, order `completed`). Ends every
  mutation with `_recompute()`.
- `store.dart` — `DataStore` **abstract interface** with two
  implementations: `InMemoryStore` (used by tests) and `LocalStore` (writes
  JSON to app documents directory via `path_provider`). **This is the
  abstraction point for the Firebase migration — see Section 4.**
- `seed.dart` — demo data matching the original spec's example (order
  `#1847`, customer Janez Novak, 3 items, 2 ready + 1 drying), plus several
  other orders covering every channel/status combination, and a full
  catalog (5 rug types, 8 extra templates), 3 demo users (Nal=admin,
  Marko/Ana=workers).
- `providers.dart` — Riverpod providers: `repositoryProvider`,
  `bootstrapProvider` (loads persisted state or seeds on first run),
  `currentUserProvider`, channel/status-filtered order lists for the
  dashboard, `productionCountsProvider`, `overdueOrdersProvider`, etc.

### Done — UI (`lib/ui/`)
- `login_screen.dart` — email + password sign-in (replaced the old
  `user_picker_screen.dart`, which was deleted — see Section 4.2).
- `shell.dart` — bottom nav: Danes (Today) / Naročila (Orders) / **big
  center QR scan button** / Stranke (Customers) / Več (Settings/More).
- `dashboard/dashboard_screen.dart` — "Today" view: production counts
  (waiting-wash / drying / finishing / ready), overdue orders, today's
  pickups, today's deliveries, awaiting-in-store collections. This replaces
  the paper sheet mentioned in the spec.
- `orders/` — `orders_screen.dart` (3 channel tabs, each with
  active/ready/history filter chips), `order_card.dart`, `new_order_screen.dart`
  (channel + customer search/create + item count + dates + handover mode),
  `order_detail_screen.dart` (full order view, per-item rows, totals,
  return-proof display), `labels_screen.dart` (QR label grid preview +
  print to Zebra ZD230 via raw ZPL/TCP), `return_flow_screen.dart` (the
  fail-safe: must scan every item before "POTRDI VRAČILO" appears),
  `signature_screen.dart` (finger signature + statement text + receiver
  name).
- `rugs/` — `rug_detail_screen.dart` (single item view — this is what
  opens when you scan a QR in "open item" mode; shows status, pricing
  breakdown, full history, the QR itself, and the relevant next-step
  button), `measure_sheet.dart` (width×length or manual m² + rug type
  picker + live price preview), `finish_sheet.dart` (extras checklist +
  discount + manual price override + final confirm → READY).
- `scanner/scanner_screen.dart` — camera QR scanner with two modes: "Odpri
  kos" (open item detail) and "Hitri način" (quick mode — each scan
  auto-advances the item one step, for working at the machine without
  touching the screen).
- `customers/` — `customers_screen.dart` (searchable list, filter by
  private/company), `customer_detail_screen.dart` (auto-built CRM: lifetime
  stats, active orders, history), `customer_form.dart`.
- `settings/settings_screen.dart` — signed-in employee + sign out,
  revenue/order stats, rug type price list editor, extra template editor,
  employee list (admins can edit roles/access there), and an admin-only
  "reset to demo data" button. That reset wipes the **shared** database for
  every employee, not just this phone, so it asks for typed confirmation.
- `widgets/common.dart` — shared components: `StatusChip`, `ReadyProgress`
  (the "2/3 READY" bar), `SectionHeader`, `EmptyState`, `StatTile`,
  `DetailRow`, `AppCard`.

### Done — theming & formatting
- `core/theme.dart` — `AppColors` (fixed color per status, so workers
  recognize state by color without reading), `AppIcons`, full
  `ThemeData`.
- `core/format.dart` — `Fmt` class: Slovenian date/time formatting,
  `Fmt.money`, `Fmt.m2`, `Fmt.dimensions`, `Fmt.dayHeader` (danes/jutri/
  weekday name), `Fmt.pieces(n)` (correct Slovenian plural: kos/kosa/kosi/
  kosov).

### Done — tests
`test/production_flow_test.dart` — 6 tests covering: full order lifecycle
to completion, delivery channel → awaiting-delivery transition, min-charge
area rounding up price, extras+discount math, return proof completion,
re-wash invalidating confirmed price.
`test/sync_test.dart` — 3 tests covering live sync between devices (4.1).
`test/auth_binding_test.dart` — 7 tests covering account binding and role
management (4.2). **All 16 passing.** Run with:
```bash
flutter test
```

### Done — platform prep
- Android: `applicationId "si.aladin.aladin"`, camera permission via the
  `mobile_scanner` plugin's own manifest merge (no extra permission needed
  in app manifest — verify this is still true if the plugin version
  changes).
- iOS: `NSCameraUsageDescription` added to `ios/Runner/Info.plist`
  ("Kamera se uporablja za skeniranje QR etiket na preprogah."). **iOS has
  never actually been built or run** — no Xcode on the original dev
  machine. Bundle ID is `si.aladin.aladin`.

### Verified working (manual test on Android emulator)
Full walkthrough was done and screenshotted: login as employee → dashboard
→ orders tab → order #1847 detail → open rug 1847-3 → measure (250×350cm,
Perzija type → 8.75m² × 22€/m² = 192.50€ base) → finish (added
"Odstranjevanje madežev" +20% → 231.00€) → confirmed READY → order
auto-flipped to "Čaka na prevzem" (2/3→3/3) → opened return flow → all 3
items required before POTRDI VRAČILO appeared → signature screen → order
completed → return proof (timestamp, employee, receiver name, signature
image) displayed correctly on order detail. Two UI bugs found during this
walkthrough were fixed (tab overflow on "Osebni prevzem" label; long
`DetailRow` labels overlapping values) — both already fixed in current
code.

## 4. What is NOT done yet — prioritized

### 4.1 — Firebase backend — MOSTLY DONE (2026-08-26)

Firebase project `aladin-app-d9427` is live and the app writes to it.
Verified on a real Android phone (Samsung SM A725F): first launch seeded
all collections into Firestore successfully.

**Done:**
- `flutterfire configure` run for **Android only** (see iOS caveat below).
  Generated `lib/firebase_options.dart`, `android/app/google-services.json`,
  and updated the Android Gradle files.
- Packages added: `firebase_core`, `cloud_firestore`, `firebase_storage`.
- `Firebase.initializeApp()` wired into `lib/main.dart`.
- `FirestoreStore implements DataStore` written in `lib/data/store.dart`.
  Collections: `customers`, `orders`, `items`, `rugTypes`,
  `extraTemplates`, `users`, plus a `meta/counters` doc holding
  `nextOrderNumber`. It diffs against the last saved `AppState` and writes
  only changed documents in a batch, so one item scan does not rewrite the
  whole database. `Repository` and all UI files were left untouched, as
  the abstraction intends.
- `storeProvider` in `lib/data/providers.dart` now returns `FirestoreStore()`
  instead of `LocalStore()`. `LocalStore` is still in the file, unused, as
  a working reference implementation.
- Signatures upload to Firebase Storage at `signatures/{orderId}.png`;
  `ReturnProof` gained a `signatureUrl` field and the Firestore document
  no longer carries the inline base64 PNG. `order_detail_screen.dart`
  prefers the URL and falls back to base64 for older records.
- Firestore + Storage security rules exist as `firestore.rules` /
  `storage.rules`, wired through `firebase.json` and `.firebaserc`, and
  deployed with `firebase deploy --only firestore:rules,storage`.

**Deliberate design decision — do not "fix" this without thinking:**
`currentUserId` (which employee is signed in on THIS phone) is **not**
synced to Firestore. It is stored per-device via `SharedPreferences`.
Syncing it would mean one employee picking their name on their phone
silently changes who is logged in on everyone else's phone.

**Real-time sync — DONE in code, NOT yet verified on two phones:**
`DataStore` gained `Stream<AppState> watch()`. `FirestoreStore.watch()`
opens a snapshot listener on all six collections plus `meta/counters` and
emits a combined `AppState` whenever any of them changes; stores that
cannot sync (`InMemoryStore`, `LocalStore`) return an empty stream and the
app behaves exactly as before. `Repository.init()` subscribes to it and
`dispose()` cancels it.

Two things in that code are load-bearing — read before changing it:
- The listener assigns `state` **directly and never calls `_commit`**. Going
  through `_commit` would save every received snapshot straight back to
  Firestore, and the phones would bounce writes off each other forever.
- The received state is merged as
  `remote.copyWith(currentUserId: state.currentUserId)`. Firestore never
  carries `currentUserId`, so without that merge every incoming snapshot
  would log the employee out and bounce them to the user picker.

`test/sync_test.dart` covers all three behaviours (remote change lands,
local user survives, no write-back loop) using a fake store. ~~Worst-case
failure mode of the save-diffing under concurrent updates is a redundant
write, never a lost one.~~ **Wrong** — a redundant write of a stale copy *is* a
lost update. That is exactly what happened on 2026-11-27, see §4.20.

**Still open under 4.1:**
1. **Sync has only been tested against a fake store, never two real
   phones.** Install on a second device and confirm a status change on one
   appears on the other within a second or two, without restarting.
2. **The signature → Storage upload path has never actually run.** It is
   written and compiles, but no return flow has been completed against
   live Firebase yet. Test a full return + signature and confirm the PNG
   appears in the Storage bucket and renders on the order detail screen.
3. Security rules — now written to require sign-in, see 4.2. **They still
   need deploying**, and the wide-open ones are live until then.
4. **iOS is not configured.** `flutterfire configure` crashed on the iOS
   step (`cannot load such file -- xcodeproj`) because the Ruby gem is
   missing and there is no Xcode on this machine. The iOS app IS
   registered in the Firebase console and `ios/Runner/GoogleService-Info.plist`
   was written, but it is not referenced from the Xcode project and
   `firebase_options.dart` throws `UnsupportedError` for iOS. Re-run
   `flutterfire configure` on a Mac with full Xcode to finish it.
5. `firebase_auth` is back in and building. It had failed with
   `:firebase_auth:compileDebugKotlin` → "Type annotation class
   `UnknownInitialization` is inaccessible". Fixed in
   `android/build.gradle.kts` by adding `checker-qual` as a `compileOnly`
   dependency to every Android library subproject. **Don't delete that
   block** — the build breaks again without it.
6. Firestore's offline persistence is on by default on mobile — the wash
   room has no signal, so do NOT disable it.

### 4.2 — Real authentication — DONE in code (2026-08-26)

Decision made by the owner: **email + password, one account per employee.**
`UserPickerScreen` (tap any name to become them) is **deleted** — do not
bring it back, it made the "who did this scan" audit trail meaningless.

- `lib/data/auth.dart` — `AuthService` (sign in, sign out, password reset)
  with Firebase's error codes translated to Slovenian, plus
  `authStateProvider`. Firebase persists the session per device, so an
  employee signs in once per phone.
- `lib/ui/login_screen.dart` — email + password form.
- `lib/main.dart` — `_AuthGate` (signed in?) wraps `_DataGate` (data
  loaded + account bound to an employee record) wraps `AppShell`.
- `Repository.bindAuthUser()` — links the Firebase UID to an `AppUser`.
  **`AppUser.id` is now the Firebase UID**, so item history points at a
  real account. `AppUser` gained an `email` field.
- **New accounts are always created as `worker`.** Nobody may assign
  themselves a role: an earlier draft made the first account admin
  automatically, which meant the rules had to permit self-assigned roles —
  and anyone could then have set `role: 'admin'` on themselves with a
  hand-written Firebase client and gained the right to wipe the database.
  See the bootstrap step in "Still to do" below.
- Admins manage everyone else in Nastavitve → Zaposleni (name, role,
  access). Employees are never deleted — item history hangs off them — they
  are deactivated with `active: false`.
- `Repository` no longer stores `currentUserId` anywhere itself, and
  `FirestoreStore` no longer keeps it in `SharedPreferences` — Firebase
  Auth is the single source of truth for who is signed in on a device.
- Settings: "Zamenjaj" (switch user) replaced by "Odjava" (sign out).
- `test/auth_binding_test.dart` — 7 tests: new accounts are workers,
  admin can change role/access, re-login doesn't overwrite an assigned
  role, re-login doesn't duplicate, name derived from email, history
  attributed to the account, sign-out clears.

**Security rules are now closed** (`firestore.rules`, `storage.rules`):
everything requires `request.auth != null`. Three deliberate details, each
guarding against a specific hole:
- On `users/{uid}`, self-`create` is allowed **only with `role: 'worker'`**
  and self-`update` **only if `role` and `active` are unchanged**. Otherwise
  any employee could promote themselves to admin.
- Admins may write any user document; this is checked with a `get()` on the
  requester's own user doc. That costs one extra read per user write, which
  is fine because role changes are rare.
- Storage grants `create, update` but **not** `delete` on signatures.
  Rules are a permissive union, so writing `write` would have silently
  re-allowed deleting the only proof a delivery happened.

**Still to do for 4.2 — in this order:**
1. **Enable Email/Password** in the Firebase console (Authentication →
   Sign-in method) and **create an account per employee** there. There is
   deliberately no self-registration in the app.
2. **Deploy the rules** — until then the wide-open ones are still live:
   `firebase deploy --only firestore:rules,storage`
3. **Bootstrap the first admin by hand.** Sign in once in the app so the
   `users/{uid}` document is created, then in the Firestore console edit
   that document and set `role` to `admin`. Only after this can anyone use
   Nastavitve → Zaposleni to manage the rest. Skipping this leaves the
   company with no admin and no way to appoint one.
4. Never run on a real device — the whole login → bind → shell path is
   unverified.
5. The seeded demo employees (`u-nal`, `u-marko`, `u-ana`) still exist with
   no account attached. Harmless, but tidy them up before going live.
6. Beyond the user documents, roles are enforced only in the UI (the
   reset-data button is admin-only). If e.g. only admins should edit the
   price list, add that to `firestore.rules` too — hiding a button is not
   access control.

### 4.3 — Distribution (no App Store / Play Store)
Business owner explicitly does NOT want to publish to public stores (this
was discussed at length in this conversation — see chat history if
available, otherwise re-derive from first principles below).

#### Android — build side DONE (2026-08-26), setup steps left for the owner

Release builds are wired up and a signed-release build has been verified to
compile with R8 minification on (the usual place release builds break).

- `android/app/build.gradle.kts` reads `android/key.properties` (gitignored)
  and signs with it. **If that file is missing it falls back to the debug
  key and prints a warning** — handy for `flutter run --release`, but such
  an APK must never reach employees: Android refuses to upgrade an install
  when the signing certificate changes, so they'd have to uninstall (losing
  nothing, since data is in Firestore, but it's avoidable friction).
- `android/app/proguard-rules.pro` keeps the Firebase and MLKit classes
  that are loaded by reflection. Without these, a release build compiles
  fine and then **silently fails at runtime** — QR scanning is the first
  thing to break. Do not trim this file casually.
- `tool/release_android.sh "opis sprememb"` builds and uploads to App
  Distribution. It refuses to run without a keystore, and re-verifies with
  `apksigner` that the output isn't debug-signed before uploading.
- It builds `--target-platform android-arm64` only: ~30 MB instead of the
  ~75 MB universal APK. Every phone from the last several years is arm64.
  If a genuinely old 32-bit device ever needs it, drop that flag.

**Owner's one-time setup, in order:**
1. Generate the keystore (choose your own passwords — never commit them):
   ```bash
   keytool -genkey -v -keystore ~/keys/aladin-release.jks \
     -keyalg RSA -keysize 2048 -validity 10000 -alias aladin
   ```
   **Back this file and its passwords up somewhere safe and permanent.**
   Losing it means no existing install can ever be updated again — every
   employee would have to uninstall and reinstall.
2. Create `android/key.properties` (already gitignored):
   ```
   storePassword=<geslo>
   keyPassword=<geslo>
   keyAlias=aladin
   storeFile=/Users/<ti>/keys/aladin-release.jks
   ```
3. In the Firebase console, enable **App Distribution** and create a tester
   group named `zaposleni`, adding each employee's email.
4. Bump the build number in `pubspec.yaml` (`1.0.0+1` → `1.0.0+2`) for
   every release — App Distribution treats an unchanged build number as
   the same release.
5. Run `./tool/release_android.sh "kaj je novega"`.
- **iOS**: no sideloading equivalent exists (Apple hard-blocks unsigned
  apps at the OS level — not a setting that can be toggled). Options
  discussed:
  - **TestFlight** (requires $99/year Apple Developer Program): internal
    testers (up to 100), no UDID collection needed, but each build
    **expires after 90 days** — needs a new build uploaded periodically
    (can literally just bump the build number with zero code changes to
    reset the 90-day clock; version stays e.g. `1.0.0+1` → `1.0.0+2`).
  - **Ad Hoc distribution** (same $99/year): requires collecting each
    iPhone's UDID into the provisioning profile once, but the resulting
    `.ipa` can be installed via a direct link (no TestFlight, no 90-day
    limit) and the profile lasts a full year.
  - Enterprise Program ($299/yr, needs 100+ employees) and the EU web
    distribution route are NOT viable for a 5-person business — ruled out.
  - **This decision (TestFlight vs Ad Hoc) has not been finalized by the
    owner yet.** Either requires an Apple Developer account, which
    requires the owner's own Apple ID — cannot be set up by an agent.
- Building for iOS at all requires a Mac with **Xcode installed** (not
  just Command Line Tools, which is all that's on the original dev
  machine). This must happen on a Mac that has Xcode before any iOS work
  can proceed.

### 4.4 — UI/UX prenova po predlogi — DONE (2026-08-29)

Lastnik je dostavil predlogo petih zaslonov (Danes, Naročila, Skeniraj,
Stranke, Več). Prenova ni bila samo kozmetična — trije od petih zaslonov so
dobili drugačno strukturo. Odločitve, sprejete ob predaji predloge:

**Oblikovni sistem**
- Pisava **Inter**, priložena v `assets/fonts/` (~2 MB). Namenoma ni prek
  `google_fonts`, ki jo prenese ob prvem zagonu — v pralnici ni zanesljivega
  signala.
- Ikone ostajajo Material Symbols, obarvane po statusu. Pravilo "ena barva na
  status" iz `core/theme.dart` je ostalo nedotaknjeno.
- `AppCard` ima zdaj `accent` — barvni trak ob levem robu.

**Preimenovanja statusov** (`models/enums.dart`, en sam vir):
`READY → Pripravljeno`, `Čaka na pranje → Na pranju`, `Sušenje → V sušenju`,
`Končna obdelava → Mere in cena`, `Osebni prevzem → Pripeljano`.
`Vrnjeno` je **namenoma ostalo** — predloga je pisala "Vračano", kar se bere
kot postopek v teku, status pa pomeni, da je preproga že vrnjena.

**Danes**
- Pet ploščic namesto štirih: Prevzem / Vračilo / Sušenje / **Mere in cena** /
  Zamude, v dveh vrstah. Peta je dodana zato, ker so bližnjice pod skenerjem
  ostale pri petih korakih brez `finishing` — brez te ploščice do čakalne
  vrste za merjenje ne bi vodilo nič.
- Ploščice so klikljive: skočijo na razdelek ali odprejo delovni seznam.
- Kartice imajo gumb: **Prevzemi** izvede prevzem z enim dotikom, **Vrni**
  pa samo odpre postopek vračila — nikoli ga ne izvede. Varovalka
  "poskeniraj vse kose + podpis" ostaja edina pot do zaključka.

**Naročila**
- Trije kanalski zavihki so zamenjani z dvema (Aktivna / Zaključena). Kanal je
  zdaj oznaka na kartici, filtrira pa se prek ikone v glavi (kanal + korak).
- Napredek na kartici meri korak, v katerem obtiči največ kosov — "3/8
  oprano", ne "5/8 na pranju". Logika je v `StageProgress` v
  `ui/widgets/common.dart`, pokrita s `test/stage_progress_test.dart`.
- FAB "Novo naročilo" je ostal; v predlogi ga ni bilo, druge poti do sprejema
  naročila pa ni. `NewOrderScreen.initialChannel` je zdaj neobvezen.

**Skeniraj**
- Zdaj je pravi zavihek z **živo kamero**, ne več potisnjen zaslon. Kamera
  teče samo, kadar je zavihek izbran (`ScannerScreen.active`) — sicer bi
  praznila baterijo ves čas.
- Pet bližnjic pod okvirjem odpre **delovne sezname** kosov v tem statusu.
  Ne nastavljajo statusa.
- Nov **ročni vnos kode** za strgane etikete.
- **Hitri način je ostal.** V predlogi zanj ni bilo gumba, a je edini razlog,
  da je skeniranje ob stroju hitro — brisanje bi upočasnilo delo v obratu.
- Celozaslonski skener živi naprej kot `ScanCaptureScreen`, ker ga postopek
  vračila potrebuje.

**Več**
- Iz enega dolgega zaslona nastal razdelilnik z desetimi vrsticami.
  `ui/settings/settings_screen.dart` je izbrisan, vsebina razdeljena v
  `ui/more/`.
- **Uporabniki** vsebuje tudi lastni račun in **Odjavo** (v predlogi ju ni
  bilo nikjer).
- **Zaključena naročila** skoči na zavihek v Naročilih (prek
  `data/navigation.dart`), namesto da bi isti seznam obstajal dvakrat.
- **Varnostne kopije** so **samo pregled stanja, brez izvoza.** Izvožena
  datoteka bi vsebovala imena, telefone in naslove vseh strank in bi v
  trenutku deljenja zapustila varnostna pravila. Razlog je zapisan tudi
  na samem zaslonu.
- **Podpora** nima vpisanih kontaktov — v projektu jih ni nikjer. Zaslon to
  odkrito pove; vrednosti so na vrhu
  `ui/more/support_screen.dart` (`_supportPhone`, `_supportEmail`).
  **To je edina stvar iz prenove, ki čaka na lastnika.**

**Obvestila — koda narejena, storitev ne deluje**
Zvonček na Danes dela že zdaj: obvestila izpelje iz podatkov v bazi
(`data/alerts.dart`), prebrana pa hrani po napravi. Potisna obvestila so
napisana (`data/push.dart`, `functions/index.js`), a **ne delujejo, dokler
lastnik ne opravi korakov v `functions/README.md`** — vklop Cloud Messaging,
preklop na Blaze, `firebase deploy --only functions`. Na iOS so blokirana
še z Apple Developer računom in APNs ključem.

### 4.5 — Nice-to-have, not urgent
- SMS/email confirmation to customer after return (spec mentions this as
  "po želji" / optional). Needs a third-party service (Twilio/SendGrid or
  similar) and the owner's account — not started, low priority.
- Admin UI polish for catalog/employee management is minimal but
  functional; could be expanded if the owner wants more control without
  code changes.

### 4.6 — Zebra ZD230 label printing — DONE in code, UNVERIFIED on real hardware (2026-09-17)
Replaced the A4 PDF label sheet with direct thermal printing on a Zebra
ZD230 that lives on the shop's LAN. Implementation:
- **SUPERSEDED (2026-10-21, see §4.11): the label is LANDSCAPE 60×40 mm, not
  portrait — a photo of a real print proved it. The paragraph below is the
  old history.**
- `lib/core/zpl.dart` — pure ZPL template builder (`buildLabelZpl`), no I/O,
  easy to unit-test. Label is **portrait**, 40mm wide × 60mm tall, at 203dpi
  (`labelWidthDots` = 320, `labelHeightDots` = 480 — the only resolution the
  ZD230 comes in). This went through three rounds tuned against real
  printed labels: a first landscape 60×40 draft turned out to have
  width/height backwards (confirmed from a photo of the actual print — huge
  blank space below the content because the real media is taller than
  declared), then a horizontal QR-left/text-right layout, before the owner
  gave the real physical orientation (40mm on top/bottom, 60mm on the
  sides) and asked for portrait with the QR on top instead. Current layout:
  QR centered at the top (magnification 8), order id/customer
  name/dimensions/item id stacked below it (`^FB` word-wraps the customer
  name to 2 lines). Prints: order id, customer name, carpet dimensions
  (`Fmt.dimensions`, the whole line omitted — not printed as a bare "—" —
  until the rug is measured), the QR code, and the item id as small plain
  text (needed for the existing manual-entry fallback in
  `scanner_screen.dart` when a QR won't scan — without printed text there's
  nothing to type in). Deliberately does **not** print a per-piece "KOS x/y"
  marker or a date, per the exact field list requested; worth reconsidering
  if two rugs in the same multi-item order ever need to be told apart by
  eye without scanning.
- `lib/data/zebra_printer.dart` — `ZebraPrinterService` opens a raw TCP
  socket to `zebraPrinterIp:9100` (the "raw" printing port every Zebra
  Link-OS printer listens on) and writes the ZPL bytes. No vendor SDK, no
  platform-specific plugin — this is why it works identically on Android
  and iOS.
- The printer IP is **hardcoded** as the `zebraPrinterIp` constant in
  `zebra_printer.dart` (owner's explicit choice — it's a fixed/static IP
  set in the router, and they didn't want a settings screen for it). If the
  printer ever moves to a different address, that one constant is the only
  place to change.
- `labels_screen.dart`'s "Natisni" button sends ZPL for every item in the
  order in one socket connection instead of opening the OS print dialog;
  the on-screen "Predogled" grid was updated to match exactly what prints.
  The `pdf`/`printing` packages and the old A4-grid PDF builder were
  removed since nothing else used them.

**Gotcha found on first real-device test (2026-09-17):** on iPhone, the
`Socket.connect` to the printer just hung and timed out
(`SocketException: Connection timed out, host: 192.168.1.138, port: 9100`)
even with the printer reachable — because `ios/Runner/Info.plist` had no
`NSLocalNetworkUsageDescription`. Since iOS 14, any raw socket connection to
a device on the local network (not just Bonjour) is silently blocked
without that key — no prompt, no error, connections just never complete.
Added the key; **requires a fresh install** (Info.plist changes don't apply
via hot reload/restart) and the user must grant the "find and connect to
devices on your local network" prompt on first print attempt after
reinstalling — if it was already denied once, it has to be re-enabled in
Settings → Aladin → Local Network.

**Not yet verified — check before trusting this in production:**
- `zebraPrinterIp` is set to `192.168.1.38` (the printer's real static IP;
  an earlier value of `.138` was a typo, corrected 2026-09-17) — print
  success still unconfirmed
  pending a rebuild with the Local Network permission fix above.
- Slovenian diacritics (č š ž) rely on `^CI28` (UTF-8) being honored by the
  built-in ZD230 font — print a real label with a name containing them and
  confirm before relying on it; if it renders wrong, the fix is a different
  `^A` font or a Zebra bitmap font with the right code page.
- The 40×60mm portrait size is what the owner physically measured off the
  label roll, but this specific layout (QR mag 8, portrait) hasn't itself
  been print-tested yet — confirm it actually fills the label without
  clipping before treating this as done.
- No physical ZD230 has been used to test a full-order print yet — verify
  multiple items back to back doesn't drop labels or need a delay between
  sockets.

### 4.7 — Per-location order numbering (LJ-.../MB-...) — DONE, UNVERIFIED on real hardware (2026-09-17)
Orders are no longer numbered with a single global counter (`#1847` style).
Each order is now created under a **poslovalnica** (location) the employee
picks in "Novo naročilo" — Ljubljana or Maribor — and gets a sequential id
scoped to that location:
- `lib/models/enums.dart` — `OrderLocation` enum (`ljubljana`/`maribor`)
  with `.code` ("LJ"/"MB").
- `lib/core/order_id.dart` — `buildOrderId(location, n)`, pure and unit
  tested indirectly via `zpl_test.dart`'s fixtures. Sequence: `LJ-001` …
  `LJ-999`, then `LJ1-001` … `LJ1-999`, then `LJ2-001` … — the cycle digit
  is appended directly after the location code and only appears once the
  3-digit counter has wrapped at least once. `n` never resets.
- `AppState.nextOrderSeqLjubljana`/`nextOrderSeqMaribor` replace the old
  single `nextOrderNumber` counter; `Repository.createOrder` now requires
  `location:` and computes the id from the right counter.
- `WorkOrder.id` **is** the formatted order id (e.g. `LJ-001`); `.number`
  is just `id` now (dropped the old `#` prefix). Item ids are still
  `<orderId>-<index>` (e.g. `LJ-001-2`), so the QR/scan path didn't need to
  change shape — but `RugItem.orderNumber` used to parse it back out with
  `id.split('-').first`, which broke the moment the order id itself gained
  a hyphen; fixed to just return the `orderId` field it already had.
  `core/scan.dart`'s normalizer also had to start allowing A–Z (it
  previously stripped everything but digits and `-`).
- Firestore: the `meta/counters` document now stores
  `nextOrderSeqLjubljana`/`nextOrderSeqMaribor` instead of
  `nextOrderNumber`. Old documents/local saves without these fields default
  both counters to 1 — this does **not** migrate whatever count a shop was
  already at under the old scheme, it just starts the new scheme fresh.
- Seed demo data (`lib/data/seed.dart`) was renumbered to `LJ-001`…`LJ-006`,
  all under Ljubljana, counters seeded at 7/1.

**Not yet verified:**
- No real multi-employee/multi-phone test of two people creating orders in
  the same location at the same moment — the counter write in
  `store.dart` is a plain doc read + batched set, not a Firestore
  transaction, so it inherits whatever race-condition exposure the
  original single-counter version already had (out of scope for this
  change; flagging so it isn't assumed fixed).
- References to the old `#1847`-style numbering elsewhere in this file
  (§3 "Verified working", the original spec in §6) describe **past**
  manual test sessions that genuinely used that numbering at the time —
  left as accurate history, not updated to the new scheme.

### 4.8 — Third location: Celje (CE-...) + "Poslovalnica" → "Območje" — DONE (2026-09-20)
Added a third pickup location alongside Ljubljana/Maribor, and renamed the
user-facing label from "Poslovalnica" to "Območje" everywhere it appears
(quick order card, "Novo naročilo", "Uredi naročilo").
- `lib/models/enums.dart` — `OrderLocation` gained `celje`, with
  `.label` "Celje" and `.code` "CE". `buildOrderId`/the QR-etiquette path
  needed no changes since they already key off `.code` generically (e.g.
  `CE-001-1`).
- `AppState` gained `nextOrderSeqCelje` (mirrors the Ljubljana/Maribor
  counters) — threaded through `Repository.createOrder`,
  `FirestoreStore.load/watch/save` (`meta/counters` doc), and
  `seed.dart` (seeded at 1). Old counter docs without this field default
  to 1, same pattern as the original LJ/MB rollout in §4.7.
- The "Poslovalnica"/"Območje" toggles in `quick_order_card.dart` and
  `new_order_screen.dart` already looped over `OrderLocation.values`, so
  Celje shows up there with no extra UI code — only the section label
  text needed renaming.

### 4.9 — Naročila: 4 fazni zavihki namesto Aktivna/Zaključena — DONE (2026-09-21)
Zavihka *Aktivna*/*Zaključena* iz §4.4 sta zamenjana s štirimi zavihki, ki so
neposredno koraki proizvodnje: **Naročila** (še ni šlo v proces) →
**Čaka pranje** → **Sušenje** → **Pripravljeno**. Odločitve, potrjene z
lastnikom pred implementacijo:

- **Mešani koraki znotraj enega naročila** (npr. 2 kosa čakata pranje, 3 so
  že v sušenju) — naročilo se pokaže v **vseh** ustreznih zavihkih hkrati, ne
  samo v enem. Prvi zavihek ("Naročila") je izjema in ostaja izključujoč:
  naročilo je tam samo, dokler *noben* kos še ni zapustil `awaitingPickup`
  (`OrderStatus.scheduledPickup`). Logika je v `OrderPhase.matches()` v
  `orders_screen.dart`.
- **`RugStatus.finishing`** ("Mere in cena") nima lastnega zavihka — kos v tem
  stanju šteje pod "Sušenje", skladno z obstoječim komentarjem ob
  `finishRugFromDrying()` v `repository.dart`, da ta status namenoma ni
  ločena čakalna vrsta.
- **Zaključena naročila so povsem umaknjena s te strani** — ko so vsi kosi
  naročila `returned`, naročilo izgine iz vseh štirih zavihkov. Zgodovina je
  dostopna samo še prek profila stranke (`CustomerDetailScreen`, razdelek
  "Zgodovina"), ki to že prikazoval pred to spremembo — ni bilo treba graditi
  novega zaslona.
- Zato je bila **"Zaključena naročila" vrstica v meniju Več odstranjena**
  (skakala je na zavihek, ki ne obstaja več) in `ordersTabProvider` v
  `data/navigation.dart` ukinjen, ker ga zunaj `orders_screen.dart` ni
  uporabljal nihče drug. `stats_screen.dart` (skupni promet zaključenih
  naročil) je neodvisen od tega providerja in ni bil prizadet.
- Filter za "korak" (`OrderFilter.step`) je odstranjen iz ikone filtra v
  glavi — zavihki zdaj pokrivajo isto potrebo. Filter za kanal je ostal.
- `OrderCard`: naročila v statusu `scheduledPickup` zdaj vedno dobijo enak
  opozorilni videz (rdeč rob, ikona opozorila, vrstica "Čaka prevzem v
  delavnici.") kot zamujena naročila, ne glede na to, ali je rok dejansko
  že mimo — ker čakanje na prevzem v delavnico samo po sebi zahteva akcijo.
  Dejansko zamujena naročila (`isOverdue`) imajo prednost in še vedno kažejo
  "Zamuja X dni".

### 4.10 — QA popravki v4 (PDF "ALADIN_APP_QA_popravki_v4_FINAL") — DONE v kodi (2026-09-28)
Lastnikov QA dokument (v2 + v3 checklist, točke 1–15). Odločitve, potrjene z
lastnikom pred implementacijo, so označene z ✔.

**Vstop v proces**
- ✔ **Vsako** novo naročilo (tudi Pripeljano) začne v `awaitingPickup` → zavihek
  Naročila. V Čaka pranje gre šele ob uspešnem tisku etiket
  (`Repository.markLabelsPrinted`, kliče ga `labels_screen.dart`) ali ob
  "Prevzeto pri stranki". Ponovni tisk premakne samo še neprevzete kose.
  Kos, dodan naročilu pred prevzemom, prav tako počaka v `awaitingPickup`.
- Etikete po ustvarjanju imajo X (Zapri) — vrne tja, od koder je bilo
  naročilo ustvarjeno.
- Območje: `showSelectedIcon: false`, da se "Ljubljana" ne prelomi.

**Stran Naročila** (logika v `lib/data/order_phases.dart`, testi v
`test/order_phases_test.dart`; `OrderPhase` se je preselil sem iz
`orders_screen.dart`)
- Čaka pranje / Sušenje prikazujeta **posamezne kose**, grupirane po naročilu,
  skupine razvrščene po prihodu (`RugItem.arrivedAt` = prvi prehod v
  `awaitingWash`), najstarejši zgoraj. Tap na kos v Sušenju odpre Hitri
  obračun neposredno.
- ✔ Pripravljeno prikaže **samo v celoti pripravljena** naročila. Že
  obračunani kosi nedokončanega naročila ostanejo sivo vidni v njegovi skupini
  v Sušenju. Sub-taba **Pripeljano / Dostave** se razdelita po `handover`
  (stranka pride / mi dostavimo) — to je natanko "kaj čaka osebni prevzem in
  kaj moramo peljati na naslov".
- Iskanje na vrhu (ID naročila ali kosa, ime brez šumnikov, telefon po
  števkah, naslov) čez vse štiri zavihke; vsak zadetek pove, v katerem zavihku je.
- `OrderCard`: naročilo pred prevzemom je nevtralno (rdeče samo, ko je termin
  dejansko mimo — `WorkOrder.isPickupOverdue`), kaže termin, naslov in telefon,
  brez vrstice "Čaka prevzem v delavnici." in brez "0/n prevzeto". To
  **nadomešča** pravilo iz §4.9, da je vsako naročilo pred prevzemom rdeče.

**Podrobnosti naročila / termin**
- Blok Podatki ima stolpec label enake širine; telefon `Fmt.phone`
  ("031 353 517"), tap = klic; tap na naslov = Apple Maps (iOS) / Google Maps.
  Nov paket `url_launcher` + `<queries>` za `tel`/`https` v AndroidManifest.
- `PickupWindowPicker`: namesto preset gumbov ena vrstica "Od [09:00] Do
  [11:00]", tap odpre kolo (korak 30 min). Enaka ura Od/Do je dovoljena
  (točna ura).

**Hitri obračun**
- Mere: 1/2/3 m² + Drugo, dodane standardne 1,2×1,7 / 2,3×1,7 / 3×2 / 3,5×2,5
  (4 v vrsto, ker so oznake kratke); vrste in doplačila 2 v vrsto, nižji gumbi.
- ✔ `ExtraTemplate.choices`: postavka z izbiro zneska ob obračunu ("Dlake"
  5 € ali 10 €). Ureja se v Več → Doplačila (polje "Izbira ob obračunu", npr.
  `5; 10`).

**Etikete** (`lib/core/zpl.dart` + predogled)
- Dostave: velik ID kosa (LJ-021-1). Pripeljano: največ ime + telefon + KOS x/y.
  QR in interni ID ostaneta na obeh. `orderId` ni več parameter
  `buildLabelZpl` (vsebovan je v ID-ju kosa). **Še ni natisnjeno na pravem
  ZD230** — preveri, da se dolgo ime v 2 vrsticah + telefon + KOS + ID prilegajo
  60 mm brez rezanja.

**Vračilo**
- Podpis se odpre kot sheet (brez vlečenja za zapiranje, da poteza podpisa ne
  zapre okna); po podpisu ali administratorskem zaključku se aplikacija vrne na
  seznam (`popUntil(isFirst)`).

**✔ Šifrant ureja lastnik v aplikaciji, ne koda** — vrste in doplačila so v
Firestoreju, seed je samo demo. Administrator v Več naredi:
1. Vrste preprog: izbriši **Gumi tepihi** (ostale ostanejo).
2. Doplačila: izbriši vse obstoječe in dodaj:
   `Dodatno pranje` +30 %, `Urin` 3 €/m², `Dlake` 5 € z izbiro `5; 10`,
   `Vnos` 5 €, `Iznos` 5 €. Ročni popust na kos je del zaslona, ne šifranta.

**Ni preverjeno na napravi** (lastnik preverja ročno): vse zgoraj je pokrito z
`flutter analyze` + testi, ne pa vizualno.

### 4.11 — Clean UX V8 (PDF "ALADIN_APP_CLEAN_UX_V8_FINAL") — DONE v kodi (2026-10-18)
Veja `feature/ux-v8` (V4 je commitan na `fix/qa-v4`). Odločitve, potrjene z
lastnikom pred implementacijo, so označene z ✔.

**Potek:** Danes / Hiter vnos → Naročila → Čaka pranje → Sušenje →
Pripravljeno → Dostave → Predaja / podpis.

- ✔ **Regija DOL** je četrta `OrderLocation` (`dolenjska`, koda `DOL`) z lastnim
  števcem (`nextOrderSeqDolenjska`, `meta/counters` v Firestoreju, stari
  dokumenti brez polja → 1). ID-ji `DOL-001-1`. V Hitrem vnosu in Novem naročilu
  se regija izbira s kodami LJ/MB/CE/DOL (napis "Regija", ne več "Območje").
- ✔ **Tisk ni prevzem** (obrne QA v4 §2): `markLabelsPrinted` je odstranjen.
  Kosi gredo iz `awaitingPickup` samo prek `Repository.confirmPickup` — sheet
  `ui/orders/pickup_sheet.dart` ("Prevzeto pri stranki"). `nextStatusFor`
  za `awaitingPickup` vrne null, skeniranje takega kosa odpre sheet.
  Pripeljano: ustvari → sheet → etikete (`continueAfterOrderCreated`); Naš
  prevzem: ustvari → etikete.
- ✔ **Doplačila ob prevzemu:** Vnos/Iznos +5 € na naročilo
  (`WorkOrder.orderExtras`), Urin (3 €/m²) in Dlake (5/10 €) kot oznaka na
  kosu (`RugItem.extras`) — znesek Urina se izračuna šele ob obračunu po
  izmerjenih m². Prepoznava po imenu iz šifranta (`orderLevelExtraNames`,
  `itemPickupExtraNames`, vgrajeni `fallback*` če jih lastnik izbriše).
  Vnos/Iznos sta skrita v Hitrem obračunu (`ExtraTemplate.isOrderLevel`).
- ✔ **Dostavno doplačilo** (`WorkOrder.deliveryFee`, 10–50 € po 5 €, 0 = brez):
  stepper pri Našem prevzemu v Hitrem vnosu, Novem naročilu in Uredi naročilo.
- ✔ **Obračun naročila** (`lib/data/billing.dart`, `AppState.billing/orderTotal`):
  kosi + Vnos/Iznos + dostava + **minimum 50 €** (samo kanal `delivery`, šele ko
  so vsi kosi obračunani; razlika je ločena vrstica, cena kosa ostane ročno
  popravljiva). Prikazano v Hitrem obračunu (povzetek naročila) in v podrobnostih.
- **Home (Danes):** Hiter vnos + štirje privzeto zaprti bloki s števcem —
  Prevzemi danes, Vračila danes (V kombiju ali termin danes), Delavnica
  (števci Čaka pranje/Sušenje/Pripravljeno/Dostave → odpre zavihek prek
  `ordersPhaseRequestProvider`), Potrebna akcija (prevzem zamuja, Ni klicano,
  kosi obtičali v "Mere in cena"). Največ 5 vrstic na blok. Stare ploščice in
  seznami odstranjeni. Hiter vnos ima povezavo na polni obrazec (B2B…), ker
  FAB na Naročilih ne obstaja več.
- **5 top-level zavihkov** (`OrderPhase.deliveries` dodan), števci ob zavihkih
  (`phaseCounts`): kosi pri Čaka pranje/Sušenje, naročila drugje. Brez + gumba.
- ✔ **Pripravljeno** je en seznam brez pod-zavihkov: *Ni klicano* → klik na
  telefon/Pokliči zabeleži `calledAt` (prvi klic) → *Klicano · čaka stranko*;
  *Za dostavo* z gumbom **V kombi**. Rok vračila = `readyAt` + 10 dni
  (`returnReminderDays`), siva opomba.
- ✔ **V kombi** je zastavica `WorkOrder.inVanAt` (ne status): `_recompute` jo (in
  `calledAt`) počisti, ko naročilo ni več pripravljeno za predajo. **Dostave** =
  samo `isInVan` (*preklicano v §4.16: zdaj tudi dogovorjen dan vračila*); filtri Vse/LJ/MB/CE/DOL, telefon = klic, naslov = Maps,
  ~~**Odpri pot**~~ (odstranjeno v V10 §4.12), Vrni (ReturnFlow) in Iz kombija
  (undo).
- **Brez "Zamuja":** odstranjeno z OrderCard, Home in iz zvonca (`AlertKind`
  ima samo `readyForHandover`). Rdeče je samo še zamujen naš prevzem.
- **Skeniranje:** hitri način je privzeto vklopljen; premik ima haptic +
  **Razveljavi** (`Repository.undoAdvance`). V Sušenju QR še vedno odpre Hitri
  obračun (nikoli ne preskoči).
- **Etikete — popravek 2026-10-21: medij je LEŽEČ 60×40 mm** (`labelWidthDots`
  = 480, `labelHeightDots` = 320). Fotografija prave natisnjene nalepke je
  pokazala, da QR in besedilo tečejo vzdolž DALJŠE stranice; prejšnja pokončna
  predpostavka 40×60 (§4.6) je natisnila samo zgornjih ~40 mm in odrezala
  x/y, ime in ID. Prva (60×40) različica je imela samo premajhno vsebino, ne
  napačnega medija. Postavitev je zdaj en opis (`buildLabelLayout` →
  `LabelLayout`), ki ga uporabljata tisk (ZPL) in predogled v aplikaciji.
  Zgoraj velika oznaka (+ x/y desno na isti črti), spodaj levo QR (mag. 7),
  desno besedilo; varni rob 20 pik; ID kosa je na vseh vrstah natisnjen
  majhno (ročni vnos). Širina pisave 0 ≈ 0.57 × višina na znak
  (`estimateTextWidth`, izmerjeno na fotografiji) — testi preverjajo, da se
  velika oznaka in x/y ne prekrivata. Vrste: regija (MB/CE/DOL,
  ne glede na način) = velika oznaka + x/4 + ime/telefon + QR; LJ dostava =
  velik ID naročila (LJ-099) + 3/4 + QR, manjše ime; LJ Pripeljano = veliko ime
  + telefon + 3/4 + QR. Brez prevzemne točke in brez mer. QR vsebuje še vedno
  polni ID kosa. **Print all** + **Natisni izbrane** (izbira kosov na
  predogledu) + ponatis iz podrobnosti kosa. **Nova ležeča postavitev še ni
  natisnjena** — natisni po eno nalepko vsake vrste in preveri rob/sponke.
- ✔ Seed: vrste "Navadna / sintetika", Shaggy, Volna, "Perzijska / ročno
  vozlana", doplačilo "Ponovno pranje" (+30 %). Šifrant v Firestoreju
  (lastnik v aplikaciji) se NE spremeni sam — preimenuj ročno v Več.
- ✔ Izpuščeno ("Kasneje" v PDF): autocomplete naslovov, review QR + SMS,
  plačano/neplačano.

**Testi:** `test/v8_flow_test.dart` (DOL, prevzem z doplačili, obračun +
minimum, V kombi/Dostave, Klicano, Undo), `test/zpl_test.dart` prepisan.
**Ni preverjeno na napravi** (lastnik preverja ročno): vse zgoraj je pokrito z
`flutter analyze` + testi, ne pa vizualno.

### 4.12 — Post-live QA V10 (PDF "ALADIN_APP_POST_LIVE_QA_V10_FINAL") — DONE v kodi (2026-10-22)
Veja `fix/post-live-qa-v10` (iz `development`). Core flow ostane nespremenjen:
brez novih statusov in brez dodatnih korakov. Odločitve, ki jih PDF ne določa in
sem jih izbral sam, so označene z ⚑ — preveri jih.

**P1**
- **Klicano iz vseh vstopnih točk.** Vsak klic gre skozi
  `ui/orders/call_customer.dart` (`callCustomer`): zabeleži `calledAt` in šele
  nato odpre klicalnik. Uporabljajo ga seznam Pripravljeno, telefon na podrobnostih
  naročila in telefon na kartici v Dostavah. `Repository.markCalled` sam preveri
  `status == awaitingCollection` (pri naročilu v proizvodnji bi ga `_recompute`
  tako ali tako pobrisal). **Nov vstopni kanal za klic mora uporabiti
  `callCustomer`, ne `callPhone`.**
- **Direktno urejanje.** Podrobnosti kosa: „Uredi mere in ceno“
  (`ui/rugs/edit_pricing_sheet.dart` → `Repository.editItemPricing`): vrsta,
  širina/dolžina (ali m² pri ročnem vnosu), doplačila, popust (oboje dodano v
  §4.13) in končna cena; status se ne
  spremeni, površina/osnova/obračun naročila se izpeljejo sami. Cena sledi
  izračunu, dokler je ne spremeniš sam; že prej ročno določena cena se ob
  popravku mer ne povozi tiho (ponudi se „Uporabi izračun“). Podrobnosti
  naročila: „Uredi“ pri Podatkih (`ui/orders/edit_customer_sheet.dart`): ime /
  podjetje (+ kontaktna oseba pri podjetju), telefon, naslov. ⚑ Popravek
  gre skozi `Repository.updateCustomer`, torej velja za stranko in vsa njena
  naročila (že obstoječe obnašanje: podvojeni podatki na naročilih se uskladijo).
  „Zamenjaj stranko“ (Uredi naročilo) je samo še prava menjava.
- **Hitri obračun.** Vrste: Sintetika, Shaggy, Volna, Perzija (`sortedRugTypes`
  v `models/catalog.dart`; šifrant v Firestoreju nima vrstnega reda, zato se
  razvrsti po imenu — neznane vrste na konec). Mere: 1/2/3 m², Drugo, 1,2×1,7,
  1,35×1,95, 2,3×1,7, 3×2, 3,5×2,5, 4×3. Doplačila so ena tipka na znesek:
  „Urin +3 €/m²“, „Dlake +5 €“, „Dlake +10 €“, „Ponovno pranje +30 %“
  (`sortedQuickExtras`); izbirnik za Dlake je odpravljen. Vnos/Iznos ostajata
  samo na prevzemu. Seed je preimenovan (Sintetika / tanki tepihi, Shaggy /
  kosmati-debelejši, Volna, Perzija / ročno vozlana). **Šifrant v Firestoreju se
  ne spremeni sam** — imena, ki jih lastnik že ima, delujejo (razvrščanje je po
  ključnih besedah), vendar preimenovanje v Več naredi lastnik.

**P2**
- **Pripravljeno.** Filtri Vse / LJ / MB / CE / DOL (`RegionFilterBar`, regije
  iz `OrderLocation.values`, zato nova regija dobi filter sama; manjši
  `FilterPill(dense)`), nato zložljive sekcije Za dostavo → Ni klicano →
  Klicano · čaka stranko s številom; prazna sekcija je skrita. ⚑ Vse sekcije so
  privzeto ZAPRTE (kot bloki na Danes); stanje drži `readyOpenSectionsProvider`,
  da ostane ob menjavi zavihka. Če želiš odprto Ni klicano, spremeni privzeto
  vrednost tega providerja.
- **Dostave.** „Odpri pot“ je odstranjen (gumb in `openMapsRoute`). Ročni
  vrstni red: ročaj ali dolg pritisk na kartici, `ReorderableListView`. ⚑ Shranjen je
  v bazi kot `WorkOrder.vanOrder` (ne na napravi), torej ga vidijo vsi telefoni in
  preživi ponovni zagon. `Repository.sendToVan` doda naročilo na konec,
  `removeFromVan` ga počisti, `reorderVan` pri filtriranem seznamu (npr. samo
  MB) premakne samo prikazana naročila na njihova prejšnja mesta. Razvrščanje:
  `sortedForVan` v `order_phases.dart` (naročila brez številke so pred urejenimi).
- **Skener: Google ocena.** Gumb „Natisni Google oceno“ med pripomočki
  (`buildReviewZpl`): generična nalepka brez podatkov stranke — „Hvala za
  zaupanje! Ste zadovoljni? Ocenite nas na Googlu“ + velik QR. ⚑ **Povezave nihče
  ni sporočil**, zato je `googleReviewUrl` v `lib/core/review.dart` PRAZEN in
  gumb pove „Povezava za Google oceno še ni nastavljena.“ — vpiši jo (ena
  konstanta) in je v redu. Velikost QR-ja se prilagodi dolžini povezave.

**Mali QA fixi**
- Snackbar z Razveljavi je izginjal prepočasi, ker Flutterjev `SnackBar` z
  akcijo privzeto sploh ne izgine (`persist` = true). Vsi taki gredo zdaj skozi
  `showUndoSnackBar` (`ui/widgets/undo_snackbar.dart`): 5 s, `persist: false`.
  **Nov SnackBar z akcijo mora uporabiti ta helper.**
- Enote števcev: Čaka pranje / Sušenje / skener štejejo kose, ostalo naročila.
  Zavihki imajo podnapis (`UnitCaption`: „46 naročil“ / „68 kosov“), skener in
  Danes izpišeta enoto ob številki (`Fmt.pieces`, novi `Fmt.orders`).
- Območje ostane zaklenjeno po ustvarjanju naročila (brez spremembe).

**Obvestila (zvonec, `data/alerts.dart`)** — samo tri, vsako ena združena
vrstica: po 24 h „3 pripravljena naročila še niso klicana.“; po koncu delovnika
„2 naročili sta še v kombiju.“; dnevni povzetek „Danes: 6 prevzemov, 4 dostave.“
⚑ Konec delovnika je konstanta `workdayEndHour = 17` — PDF ure ne navaja.
⚑ Prejšnja obvestila „LJ-001 je pripravljeno“ (ena na naročilo) so odstranjena,
ker jih PDF prepoveduje („ne ena na stranko“, „brez notification spama“). Obvestila
so še vedno samo v aplikaciji (push je še vedno nedelujoč, glej §4.1);
`alertsProvider` se osvežuje vsako minuto, ker so odvisna od časa.

**Etikete po predlogi** (`lib/core/zpl.dart`, `LabelLayout` + predogled): vse na
sredini, QR (mag. 7) zgoraj na sredini, pod njim velika vrstica in manjša:
Pripeljano = „Remec  2/4“ + telefon; LJ dostava = „LJ-021  3/4“ + ime;
regije = „MB-001  2/4“ + ime. Predpona ID-ja naročila je že regija, zato
`regionCode` ni več parameter in posebne oznake regije ni. Velikost velike
vrstice se prilagodi širini (66 → 34), predolgo ime se skrajša, x/y ostane cel.
⚑ ID naročila je natisnjen s polnimi ničlami („LJ-021“, ne „LJ-21“ kot na skici),
da je enak kot povsod v aplikaciji. ⚑ Majhen ID kosa ni več natisnjen (skica ga
nima) — za ročni vnos zadošča „LJ-021  3/4“ → `LJ-021-3`. **Še ni natisnjeno na
pravem ZD230** (geometrija je izračunana iz ocene širine pisave 0,57 × višina).

**Testi:** `test/v10_test.dart` (Klicano, urejanje po obračunu, vrstni red
Dostav, vrstni red Hitrega obračuna, množina, obvestila),
`test/v10_widgets_test.dart` (Pripravljeno, Dostave z vlečenjem, klic in urejanje
na podrobnostih, snackbar), `test/zpl_test.dart` prepisan. `flutter analyze`
čist. **Ni preverjeno na napravi** (lastnik preverja ročno): vizualno (razmik,
velikost tipk, občutek vlečenja) ni preverjeno.

### 4.13 — Brisanje naročil, urejanje kosov, Hiter vnos vedno odprt — DONE v kodi (2026-10-26)
Veja `feature/delete-and-edit-orders` (v `development` s PR #12) je bila namenoma
narejena iz `development` brez V10. 2026-10-28 je bil `development` združen v
`fix/post-live-qa-v10`; ker sta obe veji dodali `EditPricingSheet` /
`editItemPricing`, velja ena različica — spodaj opisana, ki je nadmnožica V10 §1.
⚑ = odločitev, ki je ni podal lastnik.

- **Izbris naročila.** Koš v glavi podrobnosti naročila → potrditev → vrne na
  prvi zaslon (`Repository.deleteOrder`). ⚑ Briše se samo **odprto** naročilo:
  zaključeno hrani dokazilo o vračilu (podpis), zato gumba nima in
  `deleteOrder` vrne false. Briše se naročilo + vsi njegovi kosi; stranka ostane
  (CRM). Števec številk se ne zmanjša — natisnjena etiketa izbrisanega naročila
  je lahko še na preprogi, številka se ne ponovi.
  **Past, ki je bila v `FirestoreStore.save`:** zbirke so se brisale prek
  `diff()`, naročila pa imajo svojo zanko (zaradi podpisa) in so se samo pisala —
  izbrisano naročilo bi ostalo v bazi in se ob naslednjem posnetku vrnilo brez
  kosov. Zanka zdaj briše tudi naročila, ki jih ni več v stanju.
  **Ni preverjeno proti živemu Firebase** (v testih ga ni mogoče pognati).
- **Uredi kos** (`ui/rugs/edit_pricing_sheet.dart` → `Repository.editItemPricing`):
  vrsta, mere (ali m² pri ročnem vnosu), doplačila, popust in končna cena že
  obračunanega kosa; status se ne spremeni. Dostop: ⋮ ob kosu na podrobnostih
  naročila ali „Uredi mere in ceno“ v bloku Mere in cena na kosu. Vrste in
  doplačila so urejena kot v Hitrem obračunu (`sortedRugTypes`,
  `sortedQuickExtras`), doplačila z izbiro pa imajo tipko za vsak znesek
  („Dlake +5 €“ / „Dlake +10 €“). Pravila: cena sledi
  izračunu, dokler je ne spremeniš sam (ročno določena se ne povozi); vrsta, ki
  je ne spremeniš, obdrži ceno na m², zapisano na kosu (sicer bi popravek tiho
  prečenil kos po današnjem ceniku); doplačilo, ki ga šifrant ne pozna več, ostane.
  Zgodovina kosa dobi vrstico „Popravljeno (vrsta, cena): 154.44 €“ s tem, kar se
  je res spremenilo; popravek brez sprememb ne zapiše nič. Neobračunan kos (še
  brez vrste in mer) se ne ureja — vrsto in mere dobi v Hitrem obračunu.
- **Vnos / Iznos naknadno:** „Uredi naročilo“ ima razdelek „Doplačila prevzema“.
  Že zapisano doplačilo ohrani svoj znesek, tudi če je lastnik ceno v šifrantu
  medtem spremenil. `templateOrFallback` (`models/catalog.dart`) je skupen s
  `PickupSheet`.
- **Hiter vnos** na Danes je vedno odprt (brez zložljive glave); štirje bloki pod
  njim ostanejo zaprti.
- ⚑ Zgodovina kosa po popravku našteje spremenjeno („Popravljeno (vrsta, cena)“);
  V10 je zapisal vedno „Mere in cena popravljene“. `test/v10_test.dart` je
  prilagojen.
- **Testi:** `test/delete_and_edit_test.dart` (25 testov: repozitorij + zasloni).
  **Ni preverjeno na napravi:** vizualno (velikost mrežnih gumbov v sheetu,
  meni ⋮ na ozkih telefonih) ni preverjeno.
- **Statistika in promet samo za administratorja (2026-10-29).** Vrstica v meniju
  Več (`more_screen.dart`) se zaposlenemu (`UserRole.worker`) sploh ne pokaže;
  `StatsScreen` je dosegljiv samo od tam. Skrita je v UI — podatki (naročila) so
  v Firestoreu še vedno berljivi za vse prijavljene, torej to ni varnostna meja.
  Test: `test/more_screen_test.dart`.

### 4.14 — Sortiranje naročil po ID-ju — DONE v kodi (2026-11-01)
Ticket „Sortiranje naročil“: povsod so naročila privzeto od najmanjšega ID-ja
(manjši ID = starejše naročilo = višje). Prej je imel vsak seznam svoj ključ
(termin prevzema, `readyAt`, čas prihoda, `createdAt` padajoče).

- **Ena primerjalna funkcija:** `compareOrderIds(a, b)` v `lib/core/order_id.dart`
  deluje na ID-ju naročila (`LJ-005`) in kosa (`LJ-100-2`). Ne primerja besedila
  (`LJ-100-10` bi bil pred `LJ-100-2`, `LJ10-001` pred `LJ2-001`), ampak razčleni
  ID: območje → krog (`LJ1-…`) → številka → kos. Nov seznam naročil ali kosov
  uporabi njo, ne `id.compareTo`.
- ⚑ **Mešani seznam („Vse“):** najprej po območju v vrstnem redu filtrov
  (LJ, MB, CE, DOL = vrstni red `OrderLocation.values`), znotraj območja po
  številki. Števci območij so neodvisni, zato bi razvrstitev samo po številki
  premešala `MB-538` in `LJ-540`. Ko je filter regije izbran, je to ista razvrstitev.
- **Kje velja:** Naročila (prej po terminu prevzema), Čaka pranje / Sušenje
  (`groupsFor`, prej po prihodu), Pripravljeno z vsemi tremi sekcijami (prej po
  `readyAt`), Dostave, rezultati iskanja (prej `createdAt` padajoče), delovni
  seznami pod skenerjem (`work_list_screen`), zvonec („še niso klicana“), vsi
  bloki na Danes (`todayPickupsProvider`, `todayDeliveriesProvider`,
  `actionNeededProvider`). ⚑ Blok „Prevzemi danes“ je bil po uri prevzema; ura je
  še vedno izpisana v vrstici, vrstni red pa je po ID-ju, ker ticket pravi
  „povsod“. Če ga lastnik želi po uri, je to ena vrstica v `todayPickupsProvider`.
- **Namenoma ne:** zgodovina stranke (`AppState.ordersOf`) ostane od
  najnovejšega, ker je kronološki pregled; šifrant, stranke in uporabniki so po
  imenu.
- **Dostave:** privzeto po ID-ju. `Repository.sendToVan` ne dodeli več
  `vanOrder` (prej: na konec po času nalaganja). `reorderVan` ga dodeli vsem
  naročilom v kombiju, torej ročni vrstni red obstaja šele po prvem vlečenju.
  `sortedForVan`: najprej ročno urejena (`vanOrder`), za njimi ostala po ID-ju —
  naročilo, ki gre v kombi po ročnem urejanju, torej pristane na koncu. Kar je
  bilo v kombiju ob nadgradnji, ima še staro `vanOrder` (po času nalaganja) in ga
  vidi kot ročni vrstni red; to se samo izprazni, ko naročila zapustijo kombi.
- **Past v zvoncu:** obvestilo „še niso klicana“ je vzelo čas iz `uncalled.last`,
  kar je bilo zadnje po `readyAt`. Po razvrstitvi po ID-ju to ni več res, zato je
  zdaj največji `readyAt` izračunan izrecno.
- **Testi:** `order_id_test.dart` (primerjava), `order_phases_test.dart`,
  `v10_test.dart` (Dostave, zvonec), `v10_widgets_test.dart` (Pripravljeno,
  Naročila + iskanje). **Ni preverjeno na napravi.**

### 4.15 — Archive (Več → Arhiv) — DONE in code (2026-11-01)
Branch `feature/KAN4-add-archive`. For old orders that were handed back in
practice but never completed in the app: instead of deleting them they are moved
out of the live flow. Nothing is lost — items, prices, history and QR codes stay.
⚑ = decision the owner did not make.

- **A flag, not a status.** `WorkOrder.archivedAt` (same family as `inVanAt` /
  `calledAt`). The order status is still derived from the items by `_recompute`,
  so restoring is lossless (V kombi, Klicano, `vanOrder` come back untouched).
  `WorkOrder.isArchived`, and `isActive` = `status.isOpen && !isArchived`.
- **Rule for new code:** any list, counter or alert that shows work in progress
  uses `order.isActive` (or `OrderPhase.containsOrder`, `phaseCounts`,
  `groupsFor`, which already do) — **never `status.isOpen` on its own**, it knows
  nothing about the archive. `isInVan`, `isPickupOverdue` and `isOverdue` return
  false for archived orders. `AppState.ordersOf` (customer history) leaves them
  out; `AppState.archivedOrders` lists them (by ID, `compareOrderIds`).
- **Repository:** `archiveOrder` / `unarchiveOrder` (both return bool). `advance`
  and `markCalled` ignore archived orders, so a scan can't move their items.
- **Gone from:** all five Naročila tabs and their counters, the Danes blocks
  (`todayPickups`, `todayDeliveries`, `actionNeeded`), the bell (`buildAlerts`
  filters at its entry), the scanner work lists, `productionCountsProvider`,
  Statistika (revenue and active count), customer history and counters.
- **UI:** order detail → small grey **Premakni v arhiv** at the very bottom of the
  scroll (styled like "Zaključi brez podpisa"), dialog "Premakni naročilo v
  arhiv?", then back to the first screen with an undo snackbar
  (`archive_actions.dart`; written only after the detail screen has closed, same
  pattern as delete). An archived order's detail is read-only with a banner and
  **Vrni iz arhiva**. **Več → Arhiv** (`ui/more/archive_screen.dart`) has search
  (reuses `matchesSearch`: ID, name, phone — and also address and rug ID) and a
  **Vrni iz arhiva** per row (no confirm: restoring is harmless; undo snackbar).
  Scanning a rug of an archived order flashes "… je v arhivu (Več → Arhiv)" and
  does nothing else. `showUndoSnackBarOn` is a new variant taking a messenger.
- ⚑ **Every employee can archive and restore**, not only admins — the ticket asks
  for admin-*style*, not admin-only. To restrict it, gate the button in
  `order_detail_screen.dart` and the `Arhiv` row in `more_screen.dart` on
  `isAdmin`.
- ⚑ **Only open orders can be archived.** A completed order is already in no
  list, and archiving it would only subtract its revenue from Statistika.
- ⚑ Archived orders also disappear from the customer profile (history, order
  count, "Vrednost zaključenih"). `BackupScreen` still counts them: it is a
  database overview, not a workflow view.
- ⚑ Only `archivedAt` is stored — not *who* archived. Say so if the owner wants
  that audit trail (a `archivedByName`, like `createdByName`).
- **Firestore:** no migration and no rules change — old order documents have no
  `archivedAt` and read as not archived; `orders/{id}` is already writable by any
  signed-in employee. **Not verified against live Firebase.**
- **Tests:** `test/archive_test.dart` (18: repository behaviour, every live view,
  alerts, persistence, Arhiv screen incl. search/restore/undo, order detail,
  Statistika). **Not verified on a device** — visually unchecked: the bottom
  action's spacing, the banner, the archived tile.
- **Found while testing, not touched:** `RugDetailScreen`'s "Etiketa" card (a
  `QrImageView`, which uses `LayoutBuilder`, inside `AppCard`'s `IntrinsicHeight`)
  trips a debug-mode assertion ("LayoutBuilder does not support returning
  intrinsic dimensions"). It fires without any archive involved, and no existing
  test pumps that screen. Release builds skip the assert; check the QR size there.
  For that reason the rug-detail archived banner / hidden action bar is untested.

### 4.16 — Planirana dostava iz Pripravljeno — DONE v kodi (2026-11-01)
Ticket „Planirana dostava": ko stranko pokličemo in se dogovorimo za konkreten
termin vračila, je naročilo na pravi dan samo v Dostavah — brez V kombi in brez
dodatnega planiranja. **Brez novega statusa**: premik je izpeljan iz datuma.
⚑ = odločitev, ki je ni podal lastnik.

- **Pravilo** (`WorkOrder.isDeliveryDay` / `isInDeliveries`, `models/order.dart`):
  naročilo je v Dostavah, če je `awaitingDelivery`, ni arhivirano in ima
  `deliveryAt` na današnji dan ali prej, ALI je ročno V kombi. Šteje koledarski
  dan, ne ura (zjutraj mora biti na seznamu vse za danes). Pripravljeno =
  pripravljeno za predajo in ne v Dostavah. Isti predikat uporabljajo
  `OrderPhase.containsOrder`, `phaseCounts`, `todayDeliveriesProvider` (Danes →
  Vračila danes), dnevni povzetek v zvoncu in `Repository.reorderVan`, zato se
  seznami ne razhajajo. `containsOrder` / `phasesOf` / `phaseCounts` imajo
  neobvezen `now` (testi).
- **Podatki:** `WorkOrder.deliveryAt` (obstoječe polje „Dogovorjeno vračilo",
  začetek okna) + novo `deliveryWindowEnd` (isti dan, null = samo ura). Brez
  migracije: stari dokumenti brez polja berejo kot brez konca okna.
  `Repository.setReturnTerm(orderId, start:, end:)` — `start == null` termin
  odstrani. Neveljaven konec (pred začetkom, drug dan) se zavrže.
- **Rok → Uredi** (`order_detail_screen.dart`): pri naročilu, ki ga vračamo mi,
  vrstica Rok pokaže dogovorjen termin („Jutri, 3. 11. · 08:00–10:00") in ima
  Uredi → `ReturnTermSheet` (`return_term_sheet.dart`: datum + Od/Do, Shrani /
  Odstrani termin). Sheet samo vrne izbiro; `editReturnTerm` jo zapiše in pokaže
  potrditev. Isti izbirnik (`ReturnTermTile`) je zdaj tudi v Novo / Uredi
  naročilo namesto prejšnje vrstice datum+ura, da dva vnosa istega polja ne
  razhajata (stari je pustil zastarel konec okna).
- ⚑ **Rok je zdaj dogovorjen termin, ne `dueAt`.** „Obljubljeni rok" (`dueAt`,
  privzeto +7 dni) ostane v bazi in se ureja v Uredi naročilo; ko termin obstaja,
  Rok kaže termin. Če bi `dueAt` postal termin, bi se vsako naročilo samo
  premaknilo v Dostave 7 dni po sprejemu. Stara vrstica „Vračilo" je združena z
  Rokom; pri zaključenih naročilih ostane.
- **Stranka pride po preproge:** `setReturnTerm` vrne false, Rok nima Uredi, in
  ker je status `awaitingCollection`, `isDeliveryDay` nikoli ne drži. Menjava
  načina na „Stranka" v Uredi naročilo termin pobriše.
- **V kombi ni več pogoj**, a ostane kot ročna pot za naročilo brez termina
  (obstoječi testi). Naročilo, ki je v Dostavah zaradi dne, nima „Iz kombija"
  (nima pomena — termin spremeniš v Rok → Uredi), na podrobnostih pa je na ta dan
  glavna akcija vračilo namesto V kombi.
- ⚑ **Zamujen dan:** naročilo z dnevom v preteklosti ostane v Dostavah, dokler ni
  predano (drugače bi se po polnoči tiho vrnilo v Pripravljeno); v Dostavah je
  okno izpisano z datumom („Včeraj, 31. 10. · 09:00–11:00"), današnje samo z uro.
- ⚑ **Ura je obvezna** (Shrani je onemogočen, dokler ni izbrana; datum privzeto
  jutri, preteklih dni sheet ne ponudi). Dostave so razvrščene kot prej (ID /
  ročno vlečenje, `sortedForVan`), ne po uri okna — če jih lastnik želi po uri, je
  to ena primerjava v `sortedForVan`.
- **`reorderVan`** zdaj razvršča vsa naročila v Dostavah (ne samo V kombi), sicer
  bi vlečenje planiranega naročila tiho ne naredilo nič. `vanOrder` se pobriše, ko
  se dan termina spremeni in naročilo ni V kombiju (nov dan = nova pot).
- **Premik ob polnoči:** Pripravljeno, Dostave, števci in Danes opazujejo
  `todayProvider` (polnoč, spremeni se enkrat na dan; izpeljan iz
  `minuteClockProvider`, ki ga je prej imel samo zvonec in je zdaj v
  `providers.dart`). **Test widgeta, ki izriše te zaslone, mora nadomestiti
  `minuteClockProvider` s `Stream.value(...)`**, sicer periodični časovnik ostane
  viseti („A Timer is still pending").
- `Fmt.timeRange`: enaka začetna in končna ura se izpiše kot ena ura („08:00", ne
  „08:00–08:00") — velja tudi za prevzem. Novo `Fmt.dayWindow`.
  `PickupWindowPicker` ima neobvezna `dateLabel` in `firstDate`.
- **Seed:** demo naročilo `awaitingDelivery` z `deliveryAt` danes je zdaj tudi v
  Dostavah (prej samo v Vračila danes). `test/v10_test.dart` (ročni vrstni red) ga
  izbriše, da šteje samo svoja naročila.
- **Testi:** `test/return_term_test.dart` (43: premik po datumu, meja dneva in
  meseca, sprememba/odstranitev termina, Stranka pride, okno, števci, Danes,
  vrstni red, zasloni Rok/sheet/Pripravljeno/Dostave/Uredi naročilo).
  **Ni preverjeno na napravi:** vizualno ni preverjeno — vrstica Uredi pri Roku
  na ozkih telefonih, sheet z urnim kolesom, vrstica z oknom na kartici Dostav.
  Izbira ure v sheetu (kolo `CupertinoDatePicker`) ni pokrita s testom widgeta;
  sheet z že izbranim terminom je.

### 4.17 — Dnevni / tedenski / mesečni povzetek (potisna obvestila) — DONE v kodi (2026-11-01)
Ticket „Add notifications (firebase)": trije nivoji povzetkov kot FCM obvestila iz
Cloud Functions. **Ne deluje, dokler lastnik ne opravi korakov v
`functions/README.md`** (Blaze, uvedba funkcij, nova Android različica).
⚑ = odločitev, ki je ni podal lastnik.

- **Kje:** `functions/summaries.js` (čist izračun, brez Firebase) + `index.js`
  (`dailySummary` pon–sob 18:00, `weeklySummary` pon 8:00, `monthlySummary` 1. v
  mesecu 8:30; vse `Europe/Ljubljana`, `europe-west3`). Seznam vrstic in točne
  definicije so v `functions/README.md` („Povzetki: kaj točno se šteje").
- ⚑ **Samo administratorji.** Povzetki vsebujejo promet in cene, Statistika pa je
  skrita zaposlenim (PR #15), zato gredo na novo temo `admini`, ne na `zaposleni`.
  `PushService.setEnabled/restore` zdaj vzameta `isAdmin` in ob vsakem zagonu
  uskladita naročnino z vlogo (povišanje doda, degradacija odvzame). Ob odjavi se
  telefon odjavi z obeh tem. Če lastnik hoče dnevni povzetek za vse: `ADMIN_TOPIC`
  → `TOPIC` v `sendSummary` (vidni bodo zneski).
- ⚑ **„Pripeljano" = kanal Pripeljano** (`OrderChannel.dropoff`, naročilo
  ustvarjeno danes), ne „vse, kar je danes prišlo v obrat" — ker tudi mesečni
  povzetek v ticketu govori „dostav vs pripeljano". Prevzemi z našim kombijem v
  dnevni vrstici niso. Ena primerjava v `dailyStats`, če lastnik misli drugače.
- ⚑ **m² je ob „Pripravljeno", ne ob „Oprano".** m² je znan šele ob merjenju po
  sušenju, torej ko kos postane Pripravljeno; ob pranju ga ni. Dnevni „Oprano"
  zato kaže samo kose, m² je v vrstici „Pripravljeno". Tedenski/mesečni „Oprano
  m²" = m² kosov, ki so v obdobju prvič postali Pripravljeno.
- ⚑ **Tok, ne kohorta.** Prejeto (po `createdAt`), vrnjeno/promet (po
  `completedAt`), oprano (po prvem dogodku `ready` v `history`). Vsak podatek je
  ob koncu obdobja dokončen, zato je primerjava s prejšnjim obdobjem poštena;
  kohorta („naročila tega tedna, od tega vrnjenih") bi bila pristranska, ker bi
  imel prejšnji teden več časa za dokončanje. „Še odprtih" je stanje zdaj.
  Kos se šteje samo ob PRVEM dogodku (ročni popravek ga ne podvoji).
- ⚑ **„Potrjena vrednost"** = cene kosov, potrjene v obdobju (brez dostave,
  Vnos/Iznos in minimuma 50 €); „promet" je `billingFor` zaključenih naročil kot
  v Statistiki. „Povprečna cena" = potrjene cene / m² istih kosov.
- ⚑ **„DL" iz ticketa je v aplikaciji „DOL"** (`OrderLocation.code`).
- ⚑ **Dnevni ne gre ob nedeljah** (kot ostali urniki, 1–6) in ga ni, če se ni
  zgodilo nič in nič ne čaka. Tedenski je v ponedeljek zjutraj (cel teden pon–ned).
- **Past: čas.** Telefoni zapišejo lokalni čas BREZ odmika (`toIso8601String()` na
  lokalnem `DateTime`), strežnik teče v UTC. `summaries.js` vse pretvori v
  „stensko uro" Ljubljane in računa samo na njej; datum ob polnoči bi bil sicer
  napačen.
- **Past: dva obračuna.** `orderTotal` v JS je prepis `billingFor()`. Isti primeri
  (`functions/test/fixtures/pricing_cases.json`) tečejo v obeh jezikih:
  `test/summary_pricing_test.dart` in `npm test`. Če spremeniš obračun, spremeni
  oboje.
- **Branje iz baze** (`loadSince`): vsa odprta naročila + zaključena od začetka
  prejšnjega obdobja naprej + njihovi kosi (`orderId in`, po 30). Ne beremo vseh
  zaključenih. Samo enopoljne poizvedbe — indeksov ni treba uvajati.
- **Popravljeno ob tem v obstoječih funkcijah** (nikoli uvedene):
  `orderReady`/`overdueCheck` sta brala `o.number`, ki v bazi ne obstaja (v Dartu
  je getter; shranjen je `id`) — obvestilo bi se glasilo „undefined je
  pripravljeno". Obe zdaj preskočita arhivirana naročila.
- **Testi:** `functions/test/summaries.test.js` + `index.test.js` (17; lažni
  Firestore, zamrznjena ura), `test/summary_pricing_test.dart` (8),
  `test/push_topics_test.dart` (7, lažni `FirebaseMessaging`). **Ni preverjeno
  na živem Firebase ali napravi:** nobena funkcija ni bila uvedena, nobeno
  obvestilo ni prišlo na telefon, besedilo ni bilo videti na zaklenjenem zaslonu.
- **Ni narejeno (po potrebi):** tap na obvestilo ne odpre ničesar posebnega;
  povzetek se ne hrani v bazi (ni zgodovine, ni zaslona v aplikaciji). Prikaz
  povzetka v aplikaciji bi pomenil zbirko `summaries/{id}` + pravila.

### 4.18 — Statistika kot pregledna plošča (Več → Statistika in promet) — DONE v kodi (2026-11-01)
Ticket „Razširi Statistika in promet v en dashboard". Ena stran, brez podstrani, pet
blokov: Pregled, Pripravljeno na policah, Proizvodnja (s filtrom obdobja), Trenutno
delo, Dodatna statistika. Še vedno samo za administratorje (vrstica v Več).
⚑ = odločitev, ki je ni podal lastnik.

- **Kje:** `lib/data/stats.dart` (čista funkcija `computeStats(state, now:, period:)`,
  brez Fluttra — vse testirano brez zaslona) + `lib/ui/more/stats_screen.dart` (samo
  prikaz in filter). Nič se ne shranjuje; vse se izpelje iz naročil in zgodovine kosov.
- **Dve časovnici, ne mešaj** (pravilo 6 iz ticketa): *proizvodnja* je po datumu, ko
  kos preide v Pripravljeno; *realiziran promet* po datumu vračila (`completedAt`).
  Naročilo, dokončano 30. 10. in vrnjeno 2. 11., je oktobrska proizvodnja in novembrski
  promet — test v `stats_test.dart`.
- **Kos je dokončan ob PRVEM dogodku `ready` v `history`** (isto kot `functions/
  summaries.js`), ne ob zadnjem: kos, ki gre v ponovno pranje in nazaj, se ne šteje
  dvakrat. **Naročilo je dokončano**, ko je to storil zadnji kos (datum = največji
  prvi `ready`). Kosi so po obdobju, naročila po zadnjem kosu — zato je lahko v mesecu
  več kosov kot naročil.
- **Obdobje:** Danes / Ta teden (pon–ned) / Ta mesec / Po meri datuma. Po meri = dve
  vrstici Od / Do na isti strani (`showDatePicker`, ne nova stran); privzeto od 1. v
  mesecu do danes, Od > Do se zamenja. Obdobje velja za Proizvodnjo IN Dodatno
  statistiko (njen podnaslov izpiše obdobje). Pregled, Police in Trenutno delo so
  vedno „zdaj".
- ⚑ **Pripravljeno = kosi, ne naročila.** Police štejejo vse kose v statusu `ready` v
  odprtih, nearhiviranih naročilih — tudi iz delno pripravljenega naročila in tudi
  tiste v Dostavah (še niso vrnjeni). „Naročil" = naročila z vsaj enim takim kosom, zato
  se lahko razlikuje od števca zavihka Pripravljeno (ta šteje cela naročila, ki niso v
  Dostavah). Vrednost = vsota cen kosov (brez dostave, Vnos/Iznos in minimuma 50 €, kot
  „Potrjena vrednost" v §4.17); realiziran promet je `billingFor`, torej z njimi.
- ⚑ **Starost zaloge** = koledarski dnevi od ZADNJEGA prehoda kosa v Pripravljeno
  (ponovno pranje starost ponastavi): 0–3 / 4–7 / 8+ (3 dni = še 0–3). Brez rdeče barve
  (V8) — samo 8+ je jantarna, ko ni prazna.
- ⚑ **V teku € = vrednost odprtih naročil minus Pripravljeno €**, tako da V teku +
  Pripravljeno = „Skupna vrednost odprtih naročil" (isti `billingFor` kot prej). Stara
  vrstica „V teku (še ni obračunano)" je bila celotna odprta vrednost. Ker m² in cena
  nastaneta šele pri Hitrem obračunu, je V teku pogosto blizu 0 (dostava, Vnos/Iznos,
  ceniki že vnesenih mer).
- **Trenutno delo:** Čaka pranje in Sušenje po kosih, z istima predikatoma kot zavihka
  (`OrderPhase.washing/drying.containsItem`; „Mere in cena" je pod Sušenje). m² tam
  namenoma ni (ticket) — na strani piše zakaj.
- ⚑ **Dodatna statistika je na proizvodni osnovi** (kosi, ki so v obdobju prešli v
  Pripravljeno): razrez po vrsti (kosi, m², €), regiji in kanalu (naročila, €). Vsota
  vsakega razreza je enaka Proizvodnji (preverja test), zato se števila ujemajo. Če bi
  lastnik rad razrez prometa po datumu vračila (z dostavo, Vnos/Iznos), je to druga
  osnova in nova funkcija.
  - **Vrste preprog** so iz šifranta (vse, tudi z 0, v vrstnem redu cenika) + imena
    na kosih, ki jih šifrant ne pozna več (preimenovana vrsta). Ne trdo kodirane
    Sintetika/Shaggy/Volna/Perzijska — lastnik jih lahko preimenuje.
  - **Regije** LJ / MB / CE / DOL — „DL" iz ticketa je v aplikaciji „DOL" (kot §4.17).
  - **Kanal:** `delivery` se tu imenuje „Naš prevzem" (kot v Hitrem vnosu), `dropoff`
    „Pripeljano"; B2B vrstica se pokaže samo, če ima podatke.
- ⚑ **Povprečni časi so po kosih.** Prevzeto → Pripravljeno: od prvega dogodka
  `awaitingWash` (potrditev prevzema; kos brez njega se izpusti) do prvega `ready`, za
  kose, dokončane v obdobju. Pripravljeno → Vrnjeno: od zadnjega `ready` pred vračilom
  do `returned`, za kose, vrnjene v obdobju (to je čas čakanja na polici, ne čas, ko je
  celo naročilo čakalo na sosede). Prikaz „18 h" / „3,5 d" (`Fmt.duration`).
- **Izključeno povsod:** arhivirana (§4.15) in preklicana naročila.
- **Odstranjeno s strani** (ticket jih ne našteva): števci Aktivnih / Zaključenih /
  Strank, „Oprano skupaj m²" in seznam kosov po vseh statusih (V prevzemu, Mere in
  cena). Števci naročil so zdaj podnapisi na ploščicah. Če jih lastnik pogreša, je to
  ena vrstica v `computeStats`.
- **Skupni deli:** `StatTile` ima neobvezen `caption`, znesek pa je v `FittedBox`, da
  velik znesek na ozkem telefonu ne odrezuje; `Fmt.duration`.
- **Zaslon opazuje `todayProvider`** → test widgeta mora nadomestiti
  `minuteClockProvider` s `Stream.value(...)` (kot §4.16). `archive_test.dart` je zato
  dobil ta override, njegov test statistike pa zdaj bere ploščico „Pripravljeno:
  naročil / kosov" namesto odstranjene „aktivnih".
- **Testi:** `test/stats_test.dart` (29: obdobja, promet, primer 30. 10. → 2. 11.,
  prvi `ready`, naročilo po zadnjem kosu, meja polnoči, police in starost, V teku +
  Pripravljeno, pipeline, povprečja, razrezi seštejejo v Proizvodnjo, zaslon, filter,
  Po meri s pravim izbirnikom datuma, 360 px širok zaslon z velikimi zneski brez
  prelivanja). **Ni preverjeno na napravi:** vizualno nič — razmik ploščic, videz
  celic starosti, vrstice razrezov z deležem.

### 4.19 — Regijski filtri v Naročila, trije zavihki v Pripravljeno — DONE v kodi (2026-11-01)
Ticket „Naročila / Pripravljeno". Samo UI (`ui/orders/orders_screen.dart`,
`ui/orders/ready_lists.dart`); modeli, `Repository` in `order_phases.dart` se niso
spremenili. ⚑ = odločitev, ki je ni podal lastnik.

- **Naročila** (prvi zavihek strani, `_IntakeList`): zgoraj iste pilule Vse / LJ / MB /
  CE / DOL kot v Pripravljeno in Dostave (`RegionFilterBar`). Filter samo omeji seznam;
  stanje je lokalno v zavihku (kot v Pripravljeno), ne v `orderFilterProvider`. „DL" iz
  ticketa je v aplikaciji „DOL" (kot §4.17 in §4.18).
- **Pripravljeno** (`ReadyList`): regijski filtri ostanejo na vrhu, pod njimi so namesto
  accordion sekcij trije zavihki **Za dostavo | Ni klicano | Klicano** (`ReadyTab`).
  Tap zamenja seznam takoj; vsak zavihek ima števec; prazen zavihek ni skrit (števec 0).
  `readyOpenSectionsProvider` in `_ReadySection` sta odstranjena.
  - **Regija × zavihek:** števci zavihkov so števci *izbrane regije*, da število
    ustreza temu, kar se po tapu pokaže (LJ + Ni klicano = samo neklicane LJ stranke).
    Števci pri regijskih pilulah pa so še vedno čez vse tri zavihke.
  - ⚑ **Ni `TabBar`/`TabBarView`**: zunanji `TabBarView` strani Naročila bi se pri
    vodoravnem drsanju tepel z notranjim. Zavihki so tap-only segmentirana vrstica
    (`_ReadyTabBar`). Izbran zavihek je v `readyTabProvider` in ostane, ko zamenjaš
    zavihek strani; regija pa se (kot prej) ponastavi.
  - ⚑ Privzeto je izbran **Za dostavo** (prvi v ticketu). Zavihek *Klicano* je prej
    imel napis „Klicano · čaka stranko"; vrstica naročila to še vedno izpiše.
  - Vrstice so zdaj samostojne kartice (`AppCard`) v lenem `ListView`, ne ena kartica
    z razdelilniki. Znotraj zavihka velja ID, najmanjši zgoraj (§4.14).
  - Celotna praznina (nobenega pripravljenega naročila) ostane „Nič ni pripravljeno" brez
    filtrov; prazen zavihek / regija pove „Ni neklicanih strank" ... / „V regiji CE ni
    takih naročil.", filtri in zavihki pa ostanejo, da lahko takoj zamenjaš.
- **Testi:** `test/v10_widgets_test.dart` — skupina Pripravljeno prepisana (števci,
  takojšnja zamenjava, vrstni red filtri → zavihki → seznam, zavihek ostane, regija ×
  zavihek, prazno v regiji, klic premakne iz Ni klicano v Klicano, ID-red, Razveljavi);
  v skupini Naročila nov test regijskih filtrov. **Ni preverjeno na napravi:** videz
  segmentirane vrstice na ozkem telefonu.

1. Read this file fully.
2. Check `flutter --version` works; if not, see Section 2 for how Flutter
   was installed on the original machine.
3. Run `flutter pub get`, then `flutter test` to confirm the baseline
   still passes before changing anything.
4. Run `flutter analyze` — should report **zero issues**; keep it that way.
   If it crashes with a `FormatException` from the analysis server, the
   project path contains a curly apostrophe (the iCloud
   `Desktop - Nal’s MacBook Air` folder). `dart analyze` works fine and
   gives the same result; moving the project out of iCloud fixes it.
5. Firebase is already set up and live — read 4.1 for the exact state
   before touching it. Anything needing the owner's Google login
   (`flutterfire configure`, `firebase login`, enabling billing, changing
   console settings) **cannot be done by an agent — ask the human.**
   Note `firebase deploy` may also be blocked for agents; hand the human
   the command instead.
6. Never make `Repository` or UI files depend on which `DataStore` is
   active — that separation is intentional and is the main thing that
   makes this codebase easy to extend.
7. If adding new rug/order statuses or transitions, update
   `Repository._recompute()` and the corresponding tests in
   `test/production_flow_test.dart`.

### 4.20 — Izguba podatkov (25.–27. 11. 2026) — POPRAVLJENO v kodi (2026-11-27, dopolnjeno 2026-12-01)

**Kaj se je zgodilo.** Lastnik je 4 ure sesal in vpisoval dolžine; vse se je naenkrat
vrnilo za en korak nazaj. Prej se je že 2–4-krat zgodilo, da se je cel Arhiv
„odarhiviral". 1. 12. je sken stare etikete LJ-295 (Darja Renčelj) odprl drugo
stranko (Miran Kepic).

**Pregled žive baze 1. 12. (PITR, `updateTime`, `history`).** Med 25. 11. 12:14 in
27. 11. 12:29 strežnik NI prejel nobenega zapisa, ki bi bil še viden. Noben kos v tem
oknu ni bil spremenjen in vrnjen, torej ni bil povožen: delo ni zapustilo telefona.
Naročilo LJ-295 je na strežniku od nastanka Miranovo.

**Najverjetnejši mehanizem (ponovljen v testu na stari kodi; sprožilec 25. 11. ni
dokazan).** Stari `save()` je PRED zapisom čakal na nalaganje podpisa v Storage. Če je
nalaganje obstalo, zapis ni prišel niti v čakalno vrsto Firestora, vsak naslednji
zapis pa je isto naročilo spet štel za spremenjeno in spet čakal. Telefon je vse
kazal samo iz pomnilnika; ob prvem posnetku je `state` zamenjalo stanje iz baze. Z
naročilom je izginila tudi nova stranka, števec se je vrnil in **ista številka je bila
izdana drugič** — zato sta LJ-295 dobila Darja (etiketa) in Miran (baza).

**Prvotna razlaga z 27. 11. je bila za ta dogodek napačna.** Trdila je, da je zastarel
telefon povozil delo drugih. Ta napaka je bila resnična (spodaj, potrjena v testu) in
je popravljena, vendar te izgube ne pojasni. Za odarhiviranje dokaza ni; možna razloga
sta zastarel telefon in „Uredi naročilo" (točka 10).

**Od 28. 11. (nova različica)** v bazi ne manjka nobeno izdano naročilo razen v
aplikaciji izbrisanega MB-017; zapisov brez vnosa v `history` pregled ni našel.

⚠ **Etikete, natisnjene pred 28. 11., s številko od LJ-295, MB-014 ali CE-008 naprej**
lahko pripadajo izgubljenemu naročilu. Sken take etikete premakne kos druge stranke.

**Napaka z zastarelim telefonom.** `FirestoreStore.save()` je
primerjal novo stanje z lastnim spominom `_lastSaved`. Ta se je postavljal na dveh
mestih (ob vsakem prejetem posnetku in ob koncu vsakega zapisa) in se je razšel s
stanjem, ki ga je telefon dejansko imel: vsak posnetek ustvari NOVE instance vseh
dokumentov zbirke, `identical()` jih potem ni več prepoznal. Naslednja sprememba
*enega* kosa je zato **zapisala celotno zbirko** (v testu: 17 od 17 kosov) z
vrednostmi, ki jih je telefon imel v pomnilniku — tudi zastarelimi.

**Popravki:**
1. `DataStore.save(next, previous:)` — Repository poda stanje pred spremembo,
   shramba piše samo razliko. `_lastSaved` je odstranjen.
2. Več kot 400 zapisov gre v več paketov (Firestore sprejme 500 na paket).
3. `Repository._watchRemote()` — poslušalca, ki ga Firestore zaklene ob napaki
   (npr. po odjavi pravila zavrnejo branje), ponovno postavi `bindAuthUser` in
   časovnik (15 s). Prej je telefon po odjavi/prijavi vse do zagona delal gluh.
4. `FirestoreStore.load()`: prazen predpomnilnik brez povezave ni „prazna baza".
   Prej bi na novo nameščen telefon brez signala zapisal demo podatke in
   ponastavil števce naročil; zdaj strežnik to potrdi, sicer zaslon z napako.

5. **Zapis samo spremenjenih polj** (`changedFields()` v `store.dart`): nov dokument
   se zapiše v celoti, obstoječ se **posodobi** (`update`) samo v poljih, ki jih je
   ta sprememba spremenila. Zastarel telefon, ki popravi opombo kosa, ne povozi
   statusa ali mer, ki jih je vnesel drug telefon. `update`, ne `set` z `merge`:
   če je dokument medtem izbrisal drug telefon, `update` ne uspe, `set` pa bi ga
   vrnil kot napol prazen dokument, ki ga `fromJson` ne zna prebrati. Seznami
   (`history`, `extras`) in gnezdeni zapisi se zamenjajo v celoti.
6. **Stanje shranjevanja je vidno** (`data/sync_status.dart`, `ui/widgets/sync_banner.dart`,
   trak nad spodnjo vrstico v `AppShell`): `Repository._track` šteje čakajoče zapise
   in zapomni zavrnjene (trak ostane, dokler ga zaposleni ne potrdi); `DataStore.watchConnection()`
   (Firestore `metadata.isFromCache` na `meta/counters`) pokaže „Brez povezave" po
   5 s izpada. Trak zavrnjenega zapisa je namenoma temen in ne rdeč: rdeča je po V8
   rezervirana za zamujen lasten prevzem.

Testi: `test/firestore_store_test.dart` (ponarejen Firestore z lokalnim pogledom,
zakasnjeno potrditvijo, načinom brez povezave, `update` in zavrnitvijo zapisa),
`test/sync_test.dart`, `test/sync_banner_test.dart`.

7. **Zgodovina sprememb v Firebase — zbirka `history`** (`FirestoreStore.save`,
   `_historyEntry`): za VSAK zapisan dokument (kos, naročilo, stranka, uporabnik,
   cenik …) se doda nov, nikoli spremenjen zapis: `collection`, `id`, `orderId`,
   `op` (create/update/delete), `userName`, `at` + `serverAt`, `fields` (kaj se je
   spremenilo), `before` (stare vrednosti teh polj; pri brisanju ves dokument),
   `snapshot` (ves dokument po spremembi — mere, vrsta, cene, doplačila, zgodovina,
   vsa polja) in `computed` (m², osnovna cena, cena, kot jih vidi zaposleni). ID
   zapisa se začne s časom, zato jih konzola našteje po vrsti. Podpis (base64) se
   izpusti. Piše se v LOČENIH paketih za glavnimi zapisi: če pravila še niso
   nameščena, to ne ustavi dela (samo `debugPrint`). **Pravila v `firestore.rules`
   je treba namestiti**: `firebase deploy --only firestore:rules` (samo ustvarjanje,
   ne spreminjanja/brisanja). Zgodovine ne pišejo stare različice aplikacije.
8. **Vsak dogodek v zgodovini kosa nosi vse podatke kosa** (`StatusEvent.data`,
   `Repository._stampHistory` v `_commit` — eno mesto za vse metode): mere, vrsta,
   cena/m², doplačila, popust, potrjena cena, opombe, stanje + izračunano (m², cena).
   Starejši dogodki polja nimajo (ostanejo veljavni). Prikaz: `historyDataSummary`
   v zgodovini kosa. Dogodki, ki jih dodata dva telefona hkrati (`arrayUnion`), se
   ob branju uredijo po času (`RugItem.fromJson`).
9. **`history` kosa se zapisuje z `arrayUnion`/`arrayRemove`** (samo to polje, ne
   doplačil — `arrayUnion` bi enak element pogoltnil): dogodek drugega telefona se
   ne zbriše.
10. **Zaslon za urejanje ne povozi nedavnih sprememb** (`Repository.updateOrder/
    updateCustomer(…, base:)`, `mergeEdit` v `json_diff.dart`): zaslon drži kopijo ob
    odprtju; ob shranjevanju se prenesejo samo polja, ki jih je uporabnik spremenil.
    Prej je „Uredi naročilo", odprto med delom drugih, ob shranjevanju vrnilo status,
    **arhiv**, Klicano in V kombi na stanje ob odprtju. Pokriva `edit_order_screen`,
    `edit_customer_sheet`, `customer_form`.
11. **Status naročila se izpelje ob prejemu** (`Repository.derivedStatus`,
    `_withDerivedStatus`; samo v pomnilniku, ne zapisuje se): če dva telefona hkrati
    opravita zadnja dva kosa istega naročila, vsak vidi samo svojega in v bazi ostane
    „V delu" — naročilo bi za vedno manjkalo v Pripravljeno. Zdaj vsak telefon status
    izračuna sam iz kosov. Shranjen status je zato le predpomnilnik; bere ga edino
    `functions/` (`orderReady`) — tam bi tak primer ostal brez obvestila.
12. **Zapis, ki ga baza zavrne, ne odnese ostalih** (`FirestoreStore._commitChunk`):
    zavrnjen paket se ponovi po en zapis in izpadejo samo tisti, ki so res slabi
    (`SaveFailure`, viden kot trak). **Podpis** gre v bazo
    takoj z vračilom (točka 16).
13. **Vračanje iz zgodovine**: `functions/restore-history.js --at <čas>` (suho
    zaganjanje, `--apply` za zapis) razveljavi spremembe po času T od najnovejše
    proti najstarejši (`functions/history_restore.js`, `npm test`). Potrebuje
    `gcloud auth application-default login`. Zgodovina je samo od uvedbe popravka.

14. **Številke naročil in kosov dodeli strežnik** (`DataStore.reserveOrderSeq` /
    `reserveItemIndex`, transakcija v `FirestoreStore`; `Repository.reserveOrderSeq`,
    `createOrder(reservedSeq:)`, `addItemToOrder(index:)`, UI v
    `ui/orders/number_reservation.dart`). Prej je vsak telefon vzel naslednjo številko
    iz SVOJEGA števca: dva telefona (ali telefon brez signala) sta lahko izdala isto
    številko (`LJ-010`), drugi zapis pa je prvo naročilo in njegove kose povozil.
    Zdaj transakcija prebere števec in **preveri, da naročilo s to številko ne
    obstaja** (zaostal števec ne more povoziti obstoječega), nato števec poveča. Števca
    ne piše več noben navaden zapis (stari zapis vseh štirih števcev ga je lahko
    vrnil nazaj); izjema je prvi zagon z demo podatki. Brez povezave novo
    naročilo počaka na telefonu (točka 19) (sporočilo v aplikaciji; Hiter vnos in Novo
    naročilo; med čakanjem je gumb onemogočen). Enako „Dodaj kos“.
    Številka kosa ni več `število + 1`: po odstranitvi srednjega kosa je ta povozil
    obstoječega (`-3`). Zdaj je prva številka, ki je v naročilu ni imel noben kos, tudi
    odstranjen ne (`WorkOrder.lastItemIndex`, ki ne pade). Pri naročilih, nastalih
    pred to spremembo, polja ni: tam štejejo obstoječi kosi (številka zadnjega,
    odstranjenega kosa se lahko ponovi).

15. **„Ponastavi demo podatke“ je odstranjen** (Več → Nastavitve → Podatki,
    `Repository.resetToSeed`, `DataStore.clear`): ob vpisu PONASTAVI je admin pobrisal
    celotno skupno bazo vseh zaposlenih; v živi aplikaciji je to naložena puška. Demo
    podatki se naložijo še vedno, a samo ob prvem zagonu na prazni bazi.

16. **Vračilo se zapiše pred nalaganjem podpisa** (2026-12-01). `save()` pred prvim
    `commit()` nima nobenega `await`: vračilo gre v bazo takoj s podpisom v dokumentu
    (`signatureBase64`), `_moveSignature` ga v ozadju naloži v Storage in zamenja z
    URL-jem (samo ti dve polji). Če ne uspe, podpis ostane v naročilu. Vmesna
    različica (27. 11.) je na podpis še čakala do 30 s.
17. **Obstal zapis je viden** (2026-12-01): zapis, ki ga strežnik ne potrdi v 20 s,
    čeprav je telefon povezan, pokaže trak „Spremembe še niso v bazi"
    (`SyncStatus.stalled`). Šteje tudi zapise izpred ponovnega zagona
    (`DataStore.pendingWrites` → `waitForPendingWrites`).

18. **Kopija vsega nepotrjenega na telefonu** (2026-12-01, `outbox.dart`,
    `local_files.dart`). Vsako shranjevanje gre PRED pošiljanjem (sinhrono) v datoteko
    v mapi aplikacije in izgine, ko ga strežnik potrdi. Ob zagonu/prijavi/vrnitvi
    povezave `recoverUnsent` pošlje ostanek, najprej pa počaka Firestorovo vrsto.
    Zapis v `history` gre zdaj v ISTEM paketu kot sprememba; ker pravila zgodovine ne
    dovolijo prepisati, baza isto spremembo sprejme največ enkrat (tudi če jo pozneje
    pošlje še Firestore). Zadržana sprememba nikoli ne povozi novejše vrednosti: taka
    ostane v Več → Varnostne kopije kot `conflict`. Pošiljajo se samo spremembe
    prijavljenega uporabnika. Napaka diska dela ne ustavi.
19. **Naročilo brez povezave** (`order_drafts.dart`): shrani se na telefon in čaka na
    številko; ko se povezava vrne, dobi naslednjo in se pokaže na Danes („natisnite
    etikete"). ⚑ Odločitev agenta (lastnik ni odgovoril): brez vnaprej rezerviranih
    številk, zato brez povezave ni etikete, številke pa so po vrsti. „Dodaj kos" še
    vedno potrebuje povezavo.
20. **Številke nikoli ne padejo in ne zapolnjujejo vrzeli**: rezervacija začne za
    najvišjim znanim naročilom, pravila (`match /meta`) števcu ne dovolijo padca,
    `removeItemFromOrder` si zapomni najvišjo številko kosa. **Pravila je treba
    namestiti.** Brisanje drugih ID-jev ne spremeni.
21. **Trakovi sinhronizacije**: pošiljam (moder), uspelo (zelen, 6 s), ni uspelo
    (temen, ostane, „Preglej"). Odjava opozori, če kaj še čaka.
22. X za brisanje v iskalnih poljih (`ClearTextButton`); pošta in kraj sledita območju
    (LJ 1000, MB 2000, CE 3000; DOL prazno), ročnega vnosa ne povozita.

23. **Nedokončan vnos preživi ugasnjeno aplikacijo** (`FormMemory`, mapa `forms`): Hitri
    obračun, cena, Uredi kos, doplačila ob prevzemu, poskenirani kosi vračila, Hiter
    vnos. Zapiše se ob vsakem `setState`, izbriše, ko obrazec zaposleni sam zapre; star
    vnos (3 dni) ali vnos za kos, ki se je medtem spremenil, se zavrže. Celotni Novo
    naročilo, Uredi naročilo, obrazec stranke in sam podpis niso zajeti.
24. **Opozorilo, če telefon ne more pisati** (`Outbox.check` ob zagonu in vsako
    shranjevanje; `SyncStatus.storageFailing`). Delo gre kljub temu v Firestore.
25. **Stalna oznaka** nad spodnjo vrstico: „Vse s tega telefona je v bazi" /
    „Shranjujem" / „Preverjam"; ob vsaki težavi jo zamenja trak.

Testi: `test/firestore_store_test.dart` (ponarejen Firestore z lokalnim pogledom,
zakasnjeno potrditvijo, načinom brez povezave, `update`, `arrayUnion`, zavrnitvijo
zapisa in zbirko `history`), `test/sync_test.dart`, `test/sync_banner_test.dart`,
`test/history_and_merge_test.dart`, `functions/test/history_restore.test.js`.

**Še odprto — namenoma ni popravljeno (odločitev lastnika):**
- Pravila: vsak prijavljen zaposleni sme brisati/spreminjati vse dokumente.
- Nenaložene spremembe brez signala (trak „V čakalni vrsti: N") se izgubijo, če se
  aplikacija odstrani ali se izbrišejo njeni podatki, preden se povezava vrne.
- `undoAdvance` razveljavi ZADNJI dogodek kosa, tudi če je medtem drug telefon dodal
  svojega (okno ~4 s snackbara).
- Dva telefona, ki hkrati spremenita **isto polje** istega dokumenta (razen
  `history`), še vedno „zadnji zapis zmaga" — a vsaka sprememba je v `history`.
- Shranjen status naročila lahko ostane zastarel v bazi (izpeljava je samo lokalna).
- Point-in-time recovery (7 dni) in dnevne varnostne kopije (30 dni) so vklopljene
  (preverjeno 2026-12-01). Povrnejo samo to, kar je prišlo na strežnik.

### 4.21 — Hiter vnos: obstoječe stranke in naslovi — DONE v kodi (2026-12-01)
Po lastnikovem opisu „Hiter vnos naročila – obstoječe stranke". ⚑ = odločitev agenta.

- **Iskanje** (`data/customer_search.dart`): po telefonu (od 3 števk, +386/00386/0 je
  isto) ali imenu (od 2 znakov, brez šumnikov, poljuben vrstni red); do 5 zadetkov.
  Klik izbere: „Izbrana stranka: …", Zamenjaj. ⚑ Nove stranke z natanko isto številko
  ni mogoče ustvariti, dokler ni potrjeno „To je nova stranka".
- **Naš prevzem**: naslov stranke je v poljih in ga je mogoče spremeniti. Več naslovov
  (`Customer.otherAddresses`, naslovi s prejšnjih naročil): izbira + „Drug naslov".
  Nov naslov se doda stranki; profilnega ne zamenja (prazen profil ga dobi).
- **Naslov je last naročila**: `createOrder(address:)`, `OrderDraft.address`, polje v Uredi
  naročilo. `updateCustomer` ga uskladi samo, če je enak staremu naslovu profila.
- **Pripeljano**: polj za naslov ni.
- **Termin**: v bazi je imelo 24 od 123 Naših prevzemov prazen `pickupAt`, ker se je dan
  brez ure zavrgel; taka naročila so bila videti kot Pripeljano in jih ni bilo v
  Prevzemi danes. Izbran dan se zdaj shrani (00:00–23:59 = „ura ni dogovorjena",
  `allDaySlot`). ⚑ Če dneva nihče ne izbere, naročilo ostane brez termina, kartica pa
  pove „Naš prevzem · termin ni dogovorjen". Starih 24 naročil ni spremenjenih.
- Celotni obrazec Novo naročilo ni spremenjen. Testi: `test/quick_order_customer_test.dart`.

### 4.22 — Vlečenje kartic v Naročila in Dostave — DONE v kodi (2026-12-01)
- Ročaj ≡ levo na kartici (`CardDragHandle`); dolg pritisk na kartico dela enako.
- **Naročila**: `WorkOrder.intakeOrder`, `sortedForIntake`, `Repository.reorderIntake`.
  Dostave ostanejo pri `vanOrder`. Shranjeno v bazi, torej skupno vsem telefonom.
  Brez vlečenja velja ID; novo naročilo gre za ročno urejena.
- ⚑ Filter regije: premik spremeni samo prikazane kartice, druge obdržijo svoja mesta.
  Vrstni red je en sam (premik v Vse se pozna tudi v filtru regije).
- Ročno mesto v Naročilih velja, dokler je naročilo tam (`_recompute` ga počisti).

### 4.23 — Statistika: nič se ne šteje dvakrat — DONE v kodi (2026-12-01)
Po lastnikovem opisu „Statistika in promet – popravi logiko". **Nadomešča** v §4.18:
Pripravljeno = kosi, starost po kosih, „Skupna vrednost odprtih naročil", razrez regije
in kanala po kosih. ⚑ = odločitev agenta.

- **Eno naročilo, ena vrednost** (`billingFor`), v celoti na enem mestu: V teku →
  Pripravljeno → Realiziran promet. Arhivirana in preklicana niso nikjer.
- **Pripravljeno** = cela pripravljena naročila (tudi v Dostavah). Pripravljeni kosi
  necelih naročil so posebna vrstica v Trenutno delo (⚑, `readyWaitingPieces`).
- **Proizvodnja** nespremenjena: kos ob PRVEM `ready`, naročilo ob zadnjem kosu. ⚑
  Proizvedena vrednost = cene kosov (seštevek = po tipu preproge).
- **Regija in kanal**: naročila, dokončana v obdobju, vsako enkrat s končno vrednostjo
  (z dostavo, doplačili, minimumom). Zato se ne seštejejo v proizvedeno vrednost.
- Popravek cene pripravljenega kosa doda nov dogodek `ready`; starost in čas do vrnitve
  zdaj štejeta od PREHODA v Pripravljeno (`lastEventAt`), ne od popravka.
- Dvojnik naročila/kosa, kos brez naročila in dve vrsti preprog z istim imenom se ne
  štejejo dvakrat. Vrnitev brez `completedAt` šteje po kosih. Stranka: „promet" brez
  preklicanih.
- **Preverjeno na živih številkah 1. 12.:** promet 18.162,70 € / 246 (enako kot prej —
  dvojnega štetja v prometu ni bilo), Pripravljeno 792,04 → 741,70 €, V teku 12,76 →
  63,10 €, regije 6.976,30 → 7.022,00 € (november). Ujema se z neodvisnim izračunom.

## 6. Original spec (verbatim, Slovenian) — ground truth for requirements

Evo, ta slika je približno vizualizacija tega, kar imam v mislih. Na izi bi
sistem deloval tako:

**1. ZGORAJ = NAROČILA / OFFICE**
Imamo 3 glavne kategorije:
- DOSTAVA – stranke, kjer mi pobiramo in vračamo preproge. Tukaj bi imel po
  dnevih napisano, kdo je za prevzem in kdo za vračanje, naslov, okvirno uro
  in št. kosov. To bi mi zamenjalo list, kamor zdaj pišem vse prevzeme in
  dostave.
- OSEBNI PREVZEM – ljudje, ki sami pripeljejo preproge. Ko pride stranka,
  naredimo naročilo, vpišemo podatke in koliko kosov je pustila. Ko so vsi
  tepihi končani, se naročilo avtomatsko pojavi pod ČAKA NA PREVZEM.
- B2B – hoteli, firme, ustanove itd. Isti princip, samo da ima firma svoj
  profil, aktivna naročila in zgodovino.

Vse troje so v bistvu samo različni načini, kako naročilo pride v isti
sistem.

**2. SPODAJ = POSAMEZNA PREPROGA / PROIZVODNJA**
Vsak tepih znotraj naročila ima svojo QR etiketo. Primer, če ima Novak 3
tepihe: #1847-1, #1847-2, #1847-3. Na etiketi bi bilo ime, št. naročila,
npr. KOS 2/3 in QR. Ko skeniraš QR, se vedno odpre direktno ta konkretni
tepih, ne samo celo naročilo. Po pranju ga skeniraš → SUŠENJE. Ko pride iz
sušilnice, ga spet skeniraš in vneseš mere + vrsto/material. App iz tega
izračuna m² in osnovno ceno. Na končnem sesanju pa dodamo še morebitna
doplačila/popuste glede na to, kaj se je dejansko delalo, potrdimo končno
ceno in damo READY.

**3. APP SAM SESTAVLJA NAROČILO**
Če ima Novak 3 kose in je stanje: 1847-1 READY, 1847-2 READY, 1847-3
SUŠENJE — kaže 2/3 READY in celo naročilo še ni pripravljeno. Ko je 3/3
READY, se avtomatsko prestavi: če je stranka sama pripeljala → ČAKA NA
PREVZEM; če smo mi pobrali → ČAKA NA VRAČILO; če je B2B → pod ustrezno B2B
naročilo. Tako vedno vemo, kateri konkretni tepih manjka.

**4. FAIL-SAFE PRI VRAČILU**
To bi rad še zaradi dokazila, da smo preproge dejansko vrnili. Ko stranka
pride po preproge oziroma jih dostavimo, odpremo naročilo in pred
zaključkom poskeniramo QR-je vseh kosov: 1/3 ✓, 2/3 ✓, 3/3 ✓. Šele ko so
vsi poskenirani, se pojavi POTRDI VRAČILO. Potem se na telefonu odpre mini
okno: "Potrjujem prevzem 3 preprog iz naročila #1847." Stranka se s prstom
podpiše direktno na telefon. Sistem potem shrani: datum in uro vračila, 3/3
vrnjene kose, kdo od zaposlenih je izvedel vračilo, podpis stranke. Po
želji lahko stranka avtomatsko dobi še SMS/email potrdilo, da je bilo
naročilo vrnjeno. Če podpisa iz nekega razloga noče/ne more dati, bi imeli
admin override z razlogom, da nikoli ne blokiramo naročila. Tako imamo
dejanski digitalni dokaz vračila in ni več situacije, da čez en mesec
nekdo reče, da tepihov ni dobil nazaj.

**5. GLAVNA LOGIKA**
```
WAITING FOR PICKUP
        ↓
ČAKA NA PRANJE
        ↓
SUŠENJE
        ↓
MERE + VRSTA + KONČNA OBDELAVA/CENA
        ↓
READY
        ↓
ČAKA NA PREVZEM / VRAČILO
        ↓
SCAN VSEH KOSOV + PODPIS
        ↓
VRNJENO / ZAKLJUČENO
```

Poanta je, da s tem zamenjamo praktično vse sedanje liste in ročno
evidenco, hkrati pa se v ozadju avtomatsko gradi še CRM in zgodovina vsake
stranke.
