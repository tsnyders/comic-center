# Yomi Sync format, version 1

Shared by the Mac app (Swift) and the Android app (Dart). Both must follow it exactly.
Goal: finish a chapter on one device, open the other, and it shows as read.

## Where

- Google Drive, scope `drive.file` (both apps use GCP project 860766325005, so each sees the other's files).
- Folder `Yomi Sync` in My Drive root. Find or create it exactly like `Yomi Backups` in
  `lib/core/services/google_drive_service.dart`: q `name='Yomi Sync' and mimeType='application/vnd.google-apps.folder' and trashed=false`, spaces `drive`, take the first result, else create it.
- One file per device: `yomi-sync-<deviceId>.json`. `deviceId` is a lowercase UUID v4 made once and kept locally.
- A device only creates and updates its own file; it never edits another device's file.
  - First write: multipart upload into the folder, mime `application/json`. Keep the returned file id.
  - Later writes: `PATCH https://www.googleapis.com/upload/drive/v3/files/<id>?uploadType=media`. On 404, forget the id and create again.

## File body

Plain UTF-8 JSON, no envelope, no encryption in v1. Times are integers, milliseconds since the Unix epoch (UTC).

```json
{
  "v": 1,
  "deviceId": "3f0c…",
  "platform": "mac",
  "writtenAt": 1766215000000,
  "categories": [
    { "name": "Manga", "exists": true, "order": 0, "at": 1766210000000 }
  ],
  "manga": [
    {
      "sourceKey": "mangadex::abc-123",
      "sourceMangaId": "abc-123",
      "title": "Berserk",
      "coverUrl": "https://…",
      "sourceUrl": "https://…",
      "author": "Miura Kentarou",
      "artist": "Miura Kentarou",
      "inLibrary": true,
      "libraryAt": 1766200000000,
      "categories": ["Manga"],
      "categoriesAt": 1766200000000,
      "chapters": [
        {
          "sourceChapterId": "6310f6a1-…",
          "number": 1.0,
          "title": "The Black Swordsman",
          "isRead": true,
          "readAt": 1766214000000,
          "lastPageRead": 0,
          "pageAt": 1766213000000
        }
      ]
    }
  ]
}
```

- `platform` is `mac` or `android`. Readers ignore unknown keys and must accept any key missing.
- Identity: a manga is its `sourceKey`, the same composite `source::manga` string backup v2 writes (`title.sourceKey` on the Mac, `m.sourceKey` on Android). `sourceMangaId` is informational. A chapter is `sourceChapterId` within its manga.
- Old source names: before comparing or writing, both apps map legacy keys (such as `tachiyomi:<n>` and renamed sources) to current ones with the table in `macos-native/YomiCore/Sources/YomiCore/Storage/LegacySources.swift`. Android carries a copy of that table. Files always contain the current key.
- Which manga to include: every manga in the library, every manga with any chapter progress, and removed ones (`inLibrary: false`) as tombstones.
- Which chapters to include: those with `isRead: true`, `lastPageRead > 0`, or any recorded change time (so an un-read is carried too).
- Each device writes its full merged view (its own changes plus everything it learned), keeping the original timestamps. Any one file is enough to set up a new device.

## Merge rule

Four field groups, each with its own time:

| Group | Value | Time |
|---|---|---|
| library | `inLibrary` | `libraryAt` |
| categories (per manga) | `categories` | `categoriesAt` |
| read | `isRead` | `readAt` |
| page | `lastPageRead` | `pageAt` |

Category list entries: `exists`, `order`, time `at`, keyed by `name`.

- The value with the later time wins. On a tie: `true` beats `false`, the larger page wins, and for a manga's categories the lexicographically larger sorted JSON array wins. Category list entries on a tie: `exists: true` beats removed, then the larger `order` wins.
- Category `order` is advisory: an app that sorts categories its own way (Android sorts alphabetically) keeps and passes on `order` but needn't use it.
- A missing group means "no information"; it never overwrites.
- When a device applies a remote value it stores the remote time, not "now", so changes never bounce back and forth.
- The rule is order-independent and idempotent: merging the same file twice changes nothing.

Local change times: when the user marks read/unread, turns a page, adds/removes a title or changes its categories, record the current time for that group. Data from before sync existed: use `readAt` / `addedToLibrary` if present, otherwise 0, so any real change wins.

Remote titles and chapters not present locally:
- A manga with `inLibrary: true` that isn't local is created from the metadata, as backup restore does.
- Chapter progress for a chapter not in the local list yet is kept as pending and applied when that chapter appears (or created as a stub the way restore does; follow each app's restore code).

## Sync cycle

1. List the folder: `'<folderId>' in parents and trashed=false`, fields `files(id,name,modifiedTime)`.
2. Download each other device's file whose `modifiedTime` changed since last seen.
3. Merge into the local database (one transaction).
4. If anything local is newer than what this device last wrote, write its own file.

Triggers (only while signed in to Google; failures retry on the next trigger, no pop-ups, settings show "Last synced <time>" or the error):
- Mac: launch, app becomes active, every 60 s while active, 5 s after a local change (debounced).
- Android: launch, resume, 5 s after a local change (debounced), immediately when a chapter is marked read.
- Page turns are debounced (Android: 30 s of quiet; Mac: up to the 60 s cycle), so reading does not upload on every page.
- Files whose `v` is not 1 are skipped and logged.
