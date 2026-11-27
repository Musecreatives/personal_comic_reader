# Changelog

## v1.2.2: library by last read, categories, background downloads (2026-11-27)

- **Library opens on everything you follow, last read first.** Sort by Last
  read, Latest chapter, Date added or Title (the sort now actually works on
  Suwayomi), and the app remembers your sort and category per server. The
  "Unread" filter is now **Not finished**, so it can't be mistaken for a
  category called Unread.
- **Change a title's categories** by long-pressing its poster, or from
  **⋯ → Change categories** on the title page.
- **Install an extension from an .apk file** (Sources → Extensions) for ones
  no repo lists.
- **Descriptions open in full** with Read more.
- **Recommendations:** manga posters load again, and comic picks refresh daily
  and rotate through more of your interests.
- **Downloads carry on while the app is in the background** on iPhone and
  iPad, and keep Wi-Fi awake with the screen off on Android.
- Sheets no longer hide their bottom button behind the "continue reading" bar.

## v1.2.0: offline reading, friends, Tachiyomi import (2026-11-20)

### For friends: what's new in plain words

- **Your own library and progress.** Sign in with your own account on the
  shared server: what you add, where you stopped and your categories are
  yours alone, not mixed up with anyone else's.
- **Titles with no category** show under **Default**, so nothing looks missing.
- **Pick the category when you add a title** from Search or Recommendations.
- **Backup sources are yours to switch off** for any title. If a chapter
  won't load from its main source the app tries a backup; turn that off for
  a title and it won't for you.
- **Bring your old library over** from Tachiyomi or Mihon: Settings → import
  a `.tachibk` backup.
- **Sign out** is in Settings.
- **Downloaded chapters open with no connection**, and they're listed under
  Downloads → On device. Open a title once while online after updating so
  the app can keep a copy of its chapter list.
- **No more false "you're offline" bar** on iPhone, for example while the
  VPN is reconnecting. The app asks the server before it says offline.
- **Fixed: the iPhone app stayed on a blank screen** when you had a lot of
  downloads or had read a lot of chapters. It opens normally again and your
  downloads are kept.
- **Downloads are faster, and Pause / Remove now actually stop a chapter**
  that's downloading (before, it kept going or came back).
- **Skip split chapters** when downloading: leaves out extras like 12.1 and
  12.2 when the series already has a whole chapter 12, so you don't waste
  space or time on repeats.
- **Friendlier launch:** the iPhone/iPad opening screen is navy instead of a
  white flash, and if the app ever can't start it tells you why on screen.

### Details

- **Downloads read offline**: a title's details and chapter list are saved
  each time it opens, so with no connection it opens from that copy straight
  away instead of spinning until a timeout. Offline, a title shows only the
  chapters on the device. Open a title once while online after updating so
  its copy is saved.
- **Offline banner waits for the server**: iOS reports no network before it
  has checked, and while a VPN such as Tailscale (re)connects. The banner
  now asks the active server first and looks again every 15 s while offline.
- **Downloads → On device** opens the title when you tap it, and counts only
  finished chapters. Chapter rows say ON DEVICE even after you've read them.
- **Offline bar** redrawn in the app's style: amber, under the status bar,
  no longer the default red strip with underlined text.
- **No white flash on iPhone/iPad launch**: the launch screen is midnight navy
  like Android's, leading into the logo animation.
- **Friends on the shared Suwayomi** sign in with their own account and get
  their own library and progress; uncategorized titles show under Default,
  and they can switch a title's backup sources off for themselves.
- **Import Tachiyomi/Mihon backups** (.tachibk), from Settings.
- **Sign out** from Settings.
- **Pick the category** when adding a title from Search or Recommendations.
- **Server admin overview** screen for the owner.
- **Hands-on guide**: each step is a working stand-in of the real screen.
- **Pause and Remove work on a downloading chapter**: before, the page in
  flight undid the tap, so the chapter kept going (or came back).
- **Faster downloads**: four pages of a chapter load at once instead of one.
- **Skip split chapters** in the download sheet: leaves out 12.1, 12.2… where
  the series also has a whole chapter 12.
- **Opens again with lots of downloads**: the app read every downloaded page
  (and every page it had cached while reading) into memory at launch, so
  with enough chapters on the device iPhones ran out of memory on the launch
  screen. Pages are now read from storage only when shown; the reading
  cache keeps at most 800 pages. Existing downloads are kept.
- **Startup errors show on screen** instead of a stuck launch screen.
- Includes v1.1.9's iOS WhatsApp sharing fix, which never shipped on its own.

## v1.1.9: WhatsApp sharing on iOS, take 3 (2026-11-06)

- **Share to WhatsApp on iPhone/iPad**: v1.1.8 still didn't send. On iOS
  the pages now go with no subject either, just the image files, as when
  sharing from Photos; the caption stays on the clipboard. Android is
  unchanged: checked on the tablet, v1.1.8 sends the page with its caption
  and links in one WhatsApp message.

## v1.1.8: share what's on screen (2026-11-04)

- **Share sends what you see**: opening Share captures the reader as drawn
  (no menus), screenshot-sharp but at most 2560 px on its long side, and
  ticks it by default as "On screen". Before, Share sent the page's source
  file, which for webtoon sources is often a strip of most of the chapter;
  WhatsApp's iOS share screen ran out of memory on it and closed on Send.
- Ticked pages taller than three widths go as even phone-shaped pieces
  (`stripCuts`); Save to Photos saves the same images as Share.

## v1.1.7: WhatsApp sharing on iOS (2026-11-04)

- **Share to WhatsApp on iPhone/iPad**: WhatsApp's iOS share screen closed
  straight away when pages came with the caption text. On iOS the pages now
  go alone and the caption (title, chapter, source, links) stays on the
  clipboard, with a "paste them in the chat" message. Android is unchanged.

## v1.1.6: reader fixes, guide, screenshot reports (2026-11-01)

- **Finished chapters open again**: a finished chapter's saved spot is its
  last page, so Webtoon opened at the bottom, looked like an overscroll and
  jumped to the next chapter. Finished chapters now open at page 1, and
  Webtoon only moves on after the reader scrolls to the end themselves (this
  also stops going back a chapter from bouncing forward).
- A chapter read to the end stays marked read; Remove from library refreshes
  the Library; the reader's chapter list is newest first.
- **Double page**: Android tablets turn to landscape while in Double and go back to normal when you leave it;
  phones and iPads show a dismissible "turn sideways" banner (iOS can't lock
  orientation for apps that support split-screen).
- **Guide**: six short pages shown the first time someone reaches Home, also
  under Settings > Help > How to use Shaddai Reader.
- **Bug reports**: "Report a problem" row in Settings > Help; reports attach
  a screenshot (can be unticked) as a base64 `screenshot` field, resent
  without it if the sync server rejects the size; optional floating report
  button on every screen (tap = report, hold = Diagnostics). The server's
  `tickets.py` may need a change to save the screenshot as a file.
- Shipped by tag `v1.1.6` (Release workflow: APK, Windows, web, unsigned IPA,
  TestFlight). The release APK is installed on the tablet (versionCode 110).

## Redesign Phase 0: baseline fixes

- **Web start-up crash**: `ReadingStatsStore` made its device id with
  `Random().nextInt(1 << 32)`, and `1 << 32` is `0` on the web, so a fresh
  browser threw before the first screen. Now `1 << 31`, with a test.
- **Nav matches the canvas**: Material bar and rail use the 32% violet pill,
  white selected icon and bold selected label; the tablet rail is 96 wide
  with the 48px mascot.
- **Debug and release side by side** on Android: debug builds install as
  `com.shaddaicommunications.reader.debug`, labelled "Shaddai Reader (debug)".
- Analyzer clean again (an unawaited return, `file_picker`'s deprecated
  `allowMultiple`).

## Native redesign: one brand, platform chrome

- **Interface style** (`lib/app/platform_style.dart`): the app resolves
  iOS, Android, Windows or web conventions from the device, and the
  choice can be forced per device in Settings > Appearance > Interface
  (kept out of the synced appearance box).
- **Navigation shell**: the iOS floating glass tab bar and iPad sidebar
  stay; Android gets a Material 3 navigation bar, rail and extended rail;
  Windows gets a Fluent-style navigation pane (compact or expanded,
  Settings pinned to the foot); the web gets a bar, rail or labelled
  sidebar by width. Ctrl+1-5 and Ctrl+F / Ctrl+K on Windows and the web.
- **Theme per platform**: system text faces (SF Pro, Roboto, Segoe UI
  Variable; Inter on the web) with JetBrains Mono metadata everywhere;
  page transitions (iOS slide, predictive back, fade forward); ripples
  only on Android; compact density and visible scrollbars on desktop;
  platform corner radii for dialogs, buttons and sheets.
- **Shared controls**: `AppBackButton` takes each platform's form (and
  three private copies now delegate to it); `showAppSheet` shows a bottom
  sheet on phones and a centred dialog on Windows and desktop web, with a
  shared `SheetGrabber`; switches are adaptive.
- **Native projects**: Android predictive back and edge-to-edge; the
  Windows title bar is dark and tinted to the pane on Windows 11; the PWA
  manifest allows any orientation, and the iOS home-screen web app draws
  under the status bar.

## Phase 5 — OPDS backend, stats, smart panel view, wide layout, iOS prep

- **`OpdsBackend`** (`lib/backends/opds/`): a fifth `ReaderBackend`,
  generic OPDS 1.2 + OPDS-PSE over any catalog, not just Komga's. A
  `Library` is whatever top-level navigation entries the root catalog
  exposes; a `Series` is a subsection entry one level in; a `Book` is an
  entry with either a PSE stream link (`pse:count` + a `{pageNumber}`
  href template) or a plain acquisition link. Page streaming prefers PSE;
  when a book has none, the whole acquisition file is downloaded once and
  unzipped in-app via `package:archive` (CBZ fallback, web-safe - no
  native unzip dependency), with pages cached in memory per book.
  Book/series identity is feed-URL-based (OPDS has no stable numeric
  IDs), cached internally as `listSeries`/`listBooks` encounter entries -
  same tradeoff already made for Kavita's and Suwayomi's location
  caches. Verified end-to-end against the live Komga OPDS catalog (root
  feed → "All libraries" → "Comics"/"Manga" library feeds all parse and
  render correctly); PSE and the CBZ fallback are unit-tested against
  synthetic feeds/zips since no currently-populated OPDS server was
  available to verify page streaming against real content.
- **Reading stats** (`lib/core/stats/`, `lib/features/stats/`): local-
  only per-day page/time tracking, a streak counter, and a weekly
  fl_chart bar chart, with a toggle to disable (record calls become a
  no-op). Wired into the reader: a page counts once per book session
  (deduped via a seen-pages set, so re-scrolling doesn't inflate the
  count) and reading time is recorded on dispose. Reachable from a new
  bar-chart icon on Home.
- **Smart panel view** (experimental): `lib/core/panels/panel_detector.dart`
  finds gutters via row/column *luminance variance* (not a fixed
  white/black threshold - a solid-color panel would otherwise be
  indistinguishable from a gutter) to split a page into a reading-order
  grid of panels. `PanelZoomView` animates between them using the same
  `BoxFit.contain` placement math for both the crop rectangle and the
  actual paint, so they agree pixel-for-pixel. Deliberately isolated
  from the normal pager widgets: it's a same-page overlay activated via
  a button in the reader overlay (single-page mode only), not a rewrite
  of `SinglePageView`. Tested via a pure-geometry function fed synthetic
  RGBA buffers (checkerboard panels, not solid color - solid rectangles
  have zero internal variance in every direction and would be
  indistinguishable from a gutter to this detector, which the test
  fixture had to account for).
- **iPad/wide layout**: `LibraryScreen` grows a persistent sidebar
  (every library) next to the series grid at ≥800px width, so switching
  libraries doesn't need a round trip back through Home. Library
  selection is in-place state, not a new route push.
- **iOS prep**: bundle ID changed to `home.shaddai.reader` (was
  `home.shaddai.shaddaiReader`) across the Xcode project;
  `NSLocalNetworkUsageDescription` and an `NSAppTransportSecurity`
  arbitrary-loads exception added to Info.plist (self-hosted servers are
  plain HTTP on a private network, not public HTTPS domains ATS's
  per-domain exceptions are designed for); `codemagic.yaml` with a
  TestFlight-publishing workflow (placeholders - needs a real App Store
  Connect API key configured in Codemagic itself) and an unsigned-build
  sanity-check workflow. None of this could be executed locally (no Mac/
  Xcode toolchain in this environment) - it's configuration, not a
  verified build.
- Tests: `OpdsBackend` (navigation/series/book mapping, PSE URL
  substitution, CBZ download+unzip+sort, the unseen-book-id error path),
  `ReadingStatsStore` (accumulation, disabled-is-a-no-op, `lastDays`
  ordering, streak counting including the gap and today-not-required-yet
  cases), `panelsFromRgba` (grid splitting, rtl reversal, whole-page
  fallback), and a new wide-layout sidebar test for `LibraryScreen`. 64
  tests total, all passing; `flutter analyze` clean.

### A real bug found and fixed during manual verification

Every `context.push('/library/${lib.id}')`-style navigation call used
the entity ID as a raw path segment. That's fine for Komga/Kavita/
Suwayomi's plain string/numeric IDs, but `OpdsBackend`'s IDs are full
feed URLs containing literal slashes and colons - tapping "All
libraries" threw `GoException: no routes for location:
/library/http://192.0.2.10:8081/opds/v1.2/libraries`, since
go_router's `/library/:id` pattern matches exactly one path segment.
Fixed by `Uri.encodeComponent`-ing every entity ID at every navigation
call site (`home_screen.dart`, `library_screen.dart`, `series_screen.dart`,
`reader_screen.dart`); go_router decodes `pathParameters` back
automatically, so no change was needed on the receiving end in
`router.dart`. This is a no-op for the other three backends' plain IDs,
so nothing about their behavior changed - confirmed by the full test
suite and by re-driving Komga/Kavita/Suwayomi navigation manually after
the fix. Found by actually clicking through the live Komga OPDS catalog
rather than trusting the unit tests' synthetic feeds alone, which is
exactly the kind of thing synthetic feeds can't catch (they never
happen to contain a URL as an "id").

## Phase 4 — Offline downloads + Caddy hosting

- **Download queue** (`lib/core/downloads/`): `DownloadManager` runs up
  to 2 books downloading at once, pulling from a Hive-persisted queue
  (`DownloadStore`). Pause/resume/cancel just flip queue state; the pump
  loop picks up the next queued task whenever a slot frees. Wi-Fi-only
  mode (checked via `connectivity_plus` before each page, no-op on web
  per the original spec) pauses a task rather than failing it when it's
  on cellular. Downloaded page bytes live in their own Hive box, kept
  separate from the reader's opportunistic LRU/disk cache - a deliberate
  download should survive an app restart and never get silently evicted
  the way a "just read recently" page can.
- **Offline-first page resolution**: `PageCache.getPage()` now checks
  the download store before its own cache or the network. The reader
  doesn't need to know or care whether a page came from a download or a
  live fetch.
- **Download UI**: a download button per book (and one for the whole
  series) on the series screen, with a live state icon (spinner/done/
  paused/error) driven by a `StreamProvider` over `DownloadManager`'s
  change notifications; a Downloads screen (queue, pause/resume/cancel,
  Wi-Fi-only toggle); a Storage screen (total size, size per series,
  clear one series / all downloads / the opportunistic page cache, plus
  a Safari storage-eviction warning on web).
- **PWA hardening**:
  - `ConnectivityBanner` (`lib/app/connectivity_banner.dart`) shows a
    slim "offline - showing downloaded content" banner and flushes the
    progress-sync queue the moment connectivity returns.
  - `LastRouteStore` persists the current route (skipping the reader and
    any add/edit form, which can't safely replay without their original
    state) so a cold start - especially while offline - reopens where
    you left off instead of always landing on Home. `router.dart`'s
    `appRouter` constant became `buildRouter({initialLocation,
    onRouteChange})` to make this possible; `main.dart` now constructs
    the router after reading the saved route.
  - Flutter's own release-build service worker already caches the app
    shell precache-first; no custom service worker was needed on top of
    that for this phase.
- **Same-origin defaults**: when the app detects it's being served from
  its own host (`Uri.base.host`), a new Komga/Kavita server's
  URL field defaults to `/komga` or `/kavita` off that same origin -
  side-stepping the CORS block a bare server IP always hits from a
  browser (see Phase 2/3). Direct-IP entry still works for local dev.
- Tests: `DownloadManager` (full download to completion, pause mid-flight
  then resume to completion, cancel clears task + pages, re-enqueueing an
  already-downloaded book doesn't re-fetch) and offline-first page
  resolution (a downloaded page is returned without the backend ever
  being called, a missing download correctly falls through to the
  network, a downloaded page wins over a *different* page already
  sitting in the opportunistic cache). 45 tests total, all passing;
  `flutter analyze` clean.

## Phase 3 — Kavita backend, Suwayomi backend, Kapowarr status view

Scope expanded mid-phase at the user's request: Suwayomi (Tachidesk) is
now a full fourth `ReaderBackend`, and Kapowarr gets a lightweight,
read-only status view (not a backend - it's an acquisition tool, not a
source of readable content).

- **`KavitaBackend`** (`lib/backends/kavita/kavita_backend.dart`): real
  implementation replacing the Phase 1 stub. JWT login via
  `/api/Account/login`, lazy auth (first request triggers login) with
  automatic re-login on a 401, `Series`/`Chapter` mapped from
  `/api/Series/all-v2`, `/api/Series/volumes`, `/api/Chapter`. Progress
  updates require Kavita's full `ProgressDto` (chapterId, pageNum,
  seriesId, volumeId, libraryId), so the backend caches chapter→series
  and series→library lookups as it encounters them, backfilling with an
  extra request only on a cache miss. Verified against a live instance
  for auth, routing, the `Pagination` response header shape, and error
  responses; the account had zero series indexed in any library, so
  populated-response field names are best-effort from Kavita's known API
  conventions rather than confirmed against real content - worth a
  revisit once the library has something scanned in. The `all-v2` filter
  DTO shape specifically wasn't verified, so `listSeries` fetches
  unfiltered pages and filters library/unread/search client-side rather
  than risk a malformed filter silently returning nothing.
- **`SuwayomiBackend`** (`lib/backends/suwayomi/suwayomi_backend.dart`):
  GraphQL implementation against `/api/graphql`. No login required (runs
  open on a private network). Maps a `Library` to a Suwayomi
  Category, a `Series` to a Manga, and a `Book` to a Chapter. Page bytes
  require calling the `fetchChapterPages` mutation first (Suwayomi
  fetches a chapter's page list from its source lazily, hence
  `pageCount: -1` until then) before hitting the predictable
  `/api/v1/manga/{id}/chapter/{id}/page/{n}` REST route. Verified
  end-to-end against a live instance with real content (see Manual
  verification below) - this is the most confidently-tested of the four
  backends. Collections and reading lists return empty lists; Suwayomi
  has no concept distinct from categories, which are already used as
  libraries.
- Server type selector (`ServerEditScreen`) now offers Komga/Kavita/
  Suwayomi; username/password are optional (and labeled as such) when
  Suwayomi is selected, since it needs neither.
- **Kapowarr status view** (`lib/core/kapowarr/`,
  `lib/features/kapowarr/`): a separate, minimal connection (URL + API
  key, not folded into the server list) with a read-only screen showing
  volume/issue/file stats, the current download queue, and recent
  download history. Shaddai Reader never triggers downloads or edits
  volumes through this - it's a status mirror, not a Kapowarr client.
  Reachable from Settings.
- `series_screen.dart`'s book-list `FutureBuilder` now surfaces errors
  instead of spinning forever on failure - found via a real bug (see
  below) where it was silently masking a broken Suwayomi query.
- Tests: `KavitaBackend` (lazy login + bearer header, library/series
  mapping, the full progress DTO round-trip via the location-cache
  lookup) and `SuwayomiBackend` (category/manga/chapter mapping,
  progress mutation) against mocked dio, plus `KapowarrClient` (stats/
  queue/history parsing, including the `file_title` fallback when
  `web_title` is absent). 46 tests total, all passing; `flutter analyze`
  clean.

### A real bug found and fixed during manual verification

`SuwayomiBackend.listBooks()` originally queried
`manga(id) { chapters(orderBy: SOURCE_ORDER) { ... } }`, but Suwayomi's
`Manga.chapters` field takes **no arguments at all** - confirmed via
GraphQL introspection after the fact. The invalid argument made every
`listBooks()` call return a GraphQL error, which `series_screen.dart`'s
`FutureBuilder` silently swallowed into an infinite loading spinner
(only visible as a generic unhandled-JS-error in the browser console,
not surfaced in the UI). Fixed by dropping the argument - the result
list is already sorted client-side by chapter number afterward, so
server-side ordering wasn't load-bearing. This is exactly the kind of
mismatch the "verified against a live instance" claims below are meant
to catch; it shipped once, and the fix for *why* it went unnoticed
(the swallowed-error FutureBuilder) is arguably more important than the
one-line GraphQL fix itself.

## Phase 2 — Reader core + progress sync

- Reader settings model (`lib/core/reader/reader_settings.dart`): mode
  (single/double/vertical continuous), direction (ltr/rtl), fit
  (width/height/screen/original), double-page cover-alone + offset,
  tap zones, keep-screen-on, background color, page gap, upscale,
  brightness, color filter. Persisted in Hive via
  `ReaderSettingsStore` as a global default plus an optional
  per-series override ("remember these settings").
- `PageCache`: in-memory LRU (12 pages) + Hive disk cache for page
  bytes, with fire-and-forget prefetch of the next few pages as the
  reader advances.
- `ProgressSync`: debounces `updateProgress` calls by 1s, collapsing
  rapid page changes into one request; failed sends are queued in
  Hive and retried on the next successful call or flush.
- Reader screen at `/read/:bookId?page=n`
  (`lib/features/reader/reader_screen.dart`), wired up from the
  series book list (tapping a book now opens the reader instead of
  the Phase 1 placeholder snackbar):
  - **Single-page mode**: `PageView` with pinch zoom and double-tap
    zoom-to-point via `InteractiveViewer`; page-turn swipes are
    disabled while zoomed so panning takes over.
  - **Double-page mode**: pages paired into spreads honoring
    direction, cover-alone, and offset (`lib/core/reader/spread_logic.dart`,
    pure and unit-tested); landscape pages (aspect ratio > 1.15,
    detected from decoded image dimensions) are never paired and get
    their own spread, with the spread list reflowing live as
    dimensions become known.
  - **Vertical continuous mode**: fixed-extent `ListView` for
    reliable programmatic scroll/seek, wrapped in an `InteractiveViewer`
    for whole-list pinch zoom, with scroll position mapped back to a
    "current page" for progress tracking.
  - Tap zones (left third / right third / center), RTL-aware on all
    three axes: swipe direction, tap-zone-to-navigation mapping, and
    the page slider (`displayPositionForPage`/`pageForDisplayPosition`
    in `spread_logic.dart`, unit-tested for both directions).
  - Panels-style overlay: blurred translucent top/bottom bars that
    fade in/out on center tap, with a page slider, mode/direction
    toggle buttons, and a settings icon. Slide-up settings sheet
    covers every `ReaderSettings` field plus the remember-for-series
    toggle.
  - End-of-book card: "Next: `<title>`" / "Back to series" / "Keep
    reading", auto-derived from the series' book order.
  - Keyboard arrow-key navigation (web), `wakelock_plus` tied to the
    keep-screen-on setting, per-page error state with a retry button
    that doesn't take down the rest of the reader.
- Tests: spread pairing (cover-alone, no-cover-alone, odd trailing
  page, offset, landscape exclusion, empty book), spread display
  order (ltr/rtl/single-page), RTL slider position mapping
  (including round-trip inverse), and progress-sync debounce/queue/
  flush behavior against a fake backend. 41 tests total, all passing;
  `flutter analyze` clean.

### Performance notes

- Debug-mode `flutter run -d web-server` hung indefinitely on first
  load in this environment (DWDS/DDC boot never completed, likely
  because the Dart Debug Chrome extension isn't installed here) -
  release builds loaded normally. Not expected to affect a normal
  `flutter run -d chrome` workflow, which use the debug extension
  path Chrome installs automatically; worth a quick check if a
  similar hang shows up there.

## Phase 1 — Scaffold, backend adapter, Komga auth + library browse

- Project scaffolded for web + iOS targets (Windows dev machine, no iOS
  toolchain here — iOS build deferred to Codemagic/Mac per project
  context).
- `ReaderBackend` abstract interface defined in `lib/core/backend/`,
  covering auth, libraries, series, books, pages, progress, continue
  reading, recently added, collections, and read lists.
- `KomgaBackend` implemented against the live Komga REST v1 API
  (endpoints and response shapes verified against a running instance
  at `192.0.2.10:8081`, not guessed from docs).
- `KavitaBackend` stub — throws `BackendNotImplemented` on every method;
  exists so the server-type selector works without crashing. Real
  implementation is Phase 3.
- Server management: add/edit/delete servers, test-connection button,
  select active server. Configs in Hive, passwords in
  `flutter_secure_storage` (web-safe via its bundled IndexedDB/WebCrypto
  backend — no shared_preferences fallback needed).
- Screens: `/home` (continue reading + recently added rows, library
  shortcuts), `/library/:id` (paginated series grid/list, sort, search,
  unread filter), `/series/:id` (cover, summary, book list with
  progress), `/settings`, `/settings/servers`.
- Dark theme by default; wide-screen two-column layout on series detail.
- `RetryInterceptor` added to dio: retries 5xx/timeout/connection errors
  up to twice with backoff; never retries 4xx.
- Tests: `KomgaBackend` unit tests against a mocked dio adapter
  (auth success/failure, library/series parsing incl. the Spring
  Pageable envelope and title fallback, progress update, thumbnail URL
  building) and a widget test asserting the library grid renders one
  tile per series with correct unread badges.
- PWA manifest and `index.html` updated with the app's actual name,
  description, and dark theme color (icons still placeholders — no
  branding art yet).

### Known Komga API field mismatches vs. the original plan

None found — every endpoint listed in the Phase 1 prompt (`/api/v1/series/list`,
`/api/v1/books/ondeck`, `/api/v1/books/latest`, `/api/v1/books/{id}/pages/{n}`,
`/api/v1/books/{id}/read-progress`, thumbnail routes) was verified against
the live OpenAPI spec and matches exactly.

### Stubbed / deferred

- Kavita backend (Phase 3).
- Reader screen itself — `/series/:id` book taps currently show a
  placeholder snackbar (Phase 2).
- Collections/read lists have data-layer support but no dedicated
  screens yet (Phase 3 per the original plan).
