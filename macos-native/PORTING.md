# Porting the engine to Swift (step 1 plan)

The Dart engine under `lib/` is the reference. It is read, not translated line by line: the Swift
version keeps its behaviour and data formats, and drops what macOS does not need.
Sizes are rough Swift line counts.

## Where code lives

| Layer | Target | May import |
|---|---|---|
| Models, sources, storage, backup import | `YomiCore` (Swift package) | Foundation, FoundationNetworking, GRDB, swift-crypto |
| Browser fetch (Cloudflare, AllManga pages), UI | `Yomi` (app) | SwiftUI, AppKit, WebKit |

YomiCore must build and test on Linux. Anything that needs a WebView sits behind a protocol in
YomiCore and is implemented in the app.

## 1. Models (`YomiCore/Models`, ~200)

Plain `Codable, Sendable, Hashable` structs, same fields as the Dart models:

- `MangaSummary { id, title, coverURL?, url? }`
- `MangaDetail { id, title, coverURL?, url?, authors, artists, description?, genres, status }`, `enum MangaStatus { ongoing, completed, hiatus, cancelled, unknown }`
- `ChapterInfo { id, title, number: Double?, volume?, scanlator?, language?, uploadDate: Date?, url? }`
- `GenreOption { id, name }`
- `struct Page<T> { items: [T], hasNextPage: Bool }`

## 2. Source protocol (`YomiCore/Sources`, ~250)

```swift
public protocol MangaSource: Sendable {
    var id: String { get }              // "mangadex_en_v5", "all_manga_en", "asurascans_en"
    var name: String { get }
    var baseURL: URL { get }
    var language: String { get }
    var imageHeaders: [String: String] { get }
    var needsBrowserForPages: Bool { get }
    var preferences: [SourcePreference] { get }
    var filters: [SourceFilter] { get }

    func popular(page: Int) async throws -> Page<MangaSummary>
    func latest(page: Int) async throws -> Page<MangaSummary>
    func search(_ query: String, page: Int, filters: [SourceFilter]) async throws -> Page<MangaSummary>
    func genres() async throws -> [GenreOption]
    func byGenre(_ genre: GenreOption, page: Int) async throws -> Page<MangaSummary>
    func detail(mangaID: String) async throws -> MangaDetail
    func chapters(mangaID: String) async throws -> [ChapterInfo]
    func pageURLs(chapterID: String) async throws -> [URL]
}
```

- `SourceFilter` is an enum: `.text`, `.select`, `.triState`, `.sort`, `.group([SourceFilter])`.
- `SourcePreference` is an enum: `.toggle`, `.text`, `.select`, `.multiSelect`; values are stored in
  `source_setting` and read through a `SourceSettings` value passed to each source at creation.
- A `SourceRegistry` holds the three sources by id.
- Shared: `HTTPClient` (exists), JSON decoding helpers, a per-host rate limiter (actor, token bucket).

## 3. The three sources (~1,200 together, plus fixture tests)

| Source | Dart | Swift plan |
|---|---|---|
| MangaDex `mangadex_en_v5` | 431 lines, REST | `api.mangadex.org`, offset paging of 20, `includes[]=cover_art`, content rating and language from preferences; chapters from the feed (limit 96, paged); pages from `/at-home/server/{id}` with data-saver option; covers `uploads.mangadex.org/covers/{id}/{file}.512.jpg`. **Add** the rate limiter (5 req/s; at-home 40/min) and retry on 429 with `Retry-After`. ~400 |
| AllManga `all_manga_en` | 467 lines, GraphQL + WebView | `POST https://api.allanime.day/api` with Origin/Referer `allmanga.to` and a desktop UA; queries `mangas`, `queryPopular`, `manga`; chapters from `availableChaptersDetail.sub`, id `"{mangaId}\|{n}"`. Pages need the browser bridge (section 6). ~450 |
| Asura Scans `asurascans_en` | 356 lines, REST | `api.asurascans.com/api` with a mobile UA; `/series?order=rating\|updated`, `/series/{slug}`, `/series/{slug}/chapters`; three page-extraction fallbacks. Chapter id `slug::uuid::number` keeps the **exact** number (Dart rounds it, see Bugs). ~350 |

Tests: decode recorded JSON fixtures per endpoint; no live network in `swift test`.

## 4. Storage: GRDB schema (`YomiCore/Storage`, ~300)

One migration `v1` in `AppDatabase.migrator`:

```sql
manga(id INTEGER PK, sourceKey TEXT UNIQUE NOT NULL,      -- "{sourceId}::{mangaId}"
      sourceId, mangaId, title, coverURL, url, author, artist, description, genres JSON, status,
      inLibrary BOOL, dateAdded, lastReadAt, lastChapterID, lastPage, updatedAt)
chapter(id INTEGER PK, mangaRowID REFERENCES manga ON DELETE CASCADE,
        sourceChapterID TEXT, title, number REAL, volume, scanlator, language, uploadDate, url,
        isRead BOOL, lastPageRead INT, readAt, UNIQUE(mangaRowID, sourceChapterID))
category(id INTEGER PK, name TEXT UNIQUE, sortOrder INT)
manga_category(mangaRowID, categoryID, PRIMARY KEY(mangaRowID, categoryID))
download(id INTEGER PK, chapterRowID UNIQUE REFERENCES chapter ON DELETE CASCADE,
         status TEXT, pageURLs JSON, progress INT, error TEXT, createdAt)
source_setting(sourceId, key, value JSON, PRIMARY KEY(sourceId, key))
```

Migration `v2` (title screen) adds `chapter.isRemoved BOOL NOT NULL DEFAULT 0` (the source no
longer lists the chapter; its read state is kept) and `manga.readingMode TEXT` (leftToRight,
rightToLeft or vertical; NULL follows the source's default).

- Records: `MangaRecord`, `ChapterRecord`, … as `FetchableRecord & PersistableRecord`.
- The Isar `(mangaId, sourceChapterId)` uniqueness, enforced in Dart code, becomes a real `UNIQUE` constraint.
- Categories become a join table instead of a string list on the manga.
- Observation for the UI through GRDB `ValueObservation` (the app wraps it in `@Observable` models).

## 5. Backup import (`YomiCore/Backup`, ~700)

The library arrives from the Android app's backup file.

**Yomi JSON (`yomi_backup_YYYYMMDD_HHmm.json`)**, from `backup_service.dart`:

- v2 envelope: first line `{"v":2,"enc":"none"}` or
  `{"v":2,"enc":"pbkdf2-aes256-cbc","salt","iter","iv"}`, newline, then the payload
  (base64 AES-256-CBC with PKCS7 when encrypted; key = PBKDF2-HMAC-SHA256(password, salt, iter)).
  Reject `iter > 1_000_000` as Dart does.
- Payload `version == 1`: `{version, app, createdAt, categories, manga[{…, chapters[]}], settings}`;
  accept `readChapters` as a synonym for `chapters`.
- Merge, never replace: `isRead` OR-ed, `lastPageRead` max, newer `lastReadAt` wins.
  Dates without a `Z` are local time.
- Legacy v1 encrypted files use a per-device key and cannot be read on the Mac: show a clear message
  asking for a new backup from the phone.

**Tachiyomi / Mihon `.tachibk`**, from `tachiyomi_backup.dart`:

- gzip or raw protobuf. A ~150-line hand-written protobuf reader (varint, length-delimited, fixed32)
  for the fields used: root 1 manga, 2 categories, 100/101 sources; manga 1 source, 2 url, 3 title,
  4 artist, 5 author, 6 description, 7 genre, 8 status, 9 thumbnail, 13 dateAdded, 16 chapters,
  17 categories, 100 favorite, 102/104 history; chapter 1 url, 2 name, 3 scanlator, 4 read,
  6 lastPageRead, 8 dateUpload, 9 chapterNumber (float32).
- gzip via zlib (`import zlib` on Linux, `Compression` is Apple-only), behind `#if canImport`.
- Source mapping by normalised source name (mangadex, allmanga); unmapped titles keep
  `tachiyomi:<sourceId>` and show as "unknown source" in the library.

Crypto: CommonCrypto and CryptoKit are Apple-only. Use `swift-crypto` (`_CryptoExtras` has AES-CBC
and PBKDF2) so the same code runs in Linux tests; see Open questions.

Tests: one fixture per format (plain v2, encrypted v2, gzip tachibk, raw tachibk) and merge cases.

## 6. Browser bridge and Cloudflare (`Yomi/Browser`, ~400, plus a protocol in YomiCore ~40)

```swift
// YomiCore
public protocol BrowserFetching: Sendable {
    func clearance(for url: URL) async throws -> BrowserSession      // cookies + UA after a challenge
    func capturePages(url: URL, script: String, timeout: Duration) async throws -> [URL]
}
public struct BrowserSession: Sendable { cookies: [HTTPCookie]; userAgent: String }
```

- App side: an `@MainActor` `WKWebView` host with a non-persistent `WKWebsiteDataStore`; cookies read
  from `httpCookieStore` and applied to `HTTPClient` requests together with the WebView's UA.
- Cloudflare: `HTTPClient` detects a challenge (403/503 with `cf-mitigated` or the challenge page),
  asks `BrowserFetching.clearance`, retries once. If the challenge needs a human, the app shows the
  WebView in a sheet.
- AllManga pages: load the reader page on mkissa.to with a `WKUserScript` at document start that
  hooks the `chapterPages` response and posts it through a `WKScriptMessageHandler`; 90 s timeout;
  `NEED_CAPTCHA` opens the sheet for an interactive retry. Image requests then carry Referer + that UA.
- Of the three first sources only AllManga needs this; MangaDex and Asura are plain HTTP.

## 7. Order of work

1. Models + protocol + registry, with MangaDex (simplest, best API) end to end into Browse.
2. GRDB schema v1 + library and chapter read state; Library and History screens.
3. Backup import (Yomi JSON first, then `.tachibk`).
4. Asura, then AllManga with the browser bridge.
5. Downloads and Updates.

## Bugs seen in the Dart engine (not fixed there; avoid in Swift)

- Asura chapter ids round the chapter number (`slug::uuid::roundedNumber`), so chapter 10.5 and
  10 can collide or read as the wrong chapter. Keep the exact number.
- MangaDex has no rate limiting or 429 handling; MangaDex bans clients that ignore its limits.
