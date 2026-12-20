import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/widgets.dart';
import 'package:googleapis/drive/v3.dart' as drive;
import 'package:http/http.dart' as http;
import 'package:isar/isar.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../database/models/chapter_entry.dart';
import '../database/models/manga_entry.dart';
import 'app_logger.dart';
import 'google_drive_service.dart';
import 'legacy_sources.dart';

// ── Reading sync (docs/sync-format.md) ────────────────────────────────────────
//
// Each device keeps one file, `Yomi Sync/yomi-sync-<deviceId>.json`, holding
// its full merged view. A cycle downloads the other devices' files, merges
// them into Isar group by group (later time wins), and rewrites its own file
// when the merged view changed. Remote chapters that are not listed locally
// yet are kept as "pending" and applied once the chapter list is fetched.

// ── File model ────────────────────────────────────────────────────────────────

class SyncChapter {
  SyncChapter(this.id,
      {this.number,
      this.title,
      this.isRead,
      this.readAt,
      this.lastPageRead,
      this.pageAt});

  final String id;
  double? number;
  String? title;

  /// Group "read". A null value means the file carried no information.
  bool? isRead;
  int? readAt;

  /// Group "page".
  int? lastPageRead;
  int? pageAt;

  static SyncChapter? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = _str(json['sourceChapterId']);
    if (id == null || id.isEmpty) return null;
    final page = _int(json['lastPageRead']);
    return SyncChapter(id,
        number: _num(json['number']),
        title: _str(json['title']),
        isRead: _bool(json['isRead']),
        readAt: _int(json['readAt']),
        lastPageRead: page != null && page >= 0 ? page : null,
        pageAt: _int(json['pageAt']));
  }

  SyncChapter withId(String newId) => SyncChapter(newId,
      number: number,
      title: title,
      isRead: isRead,
      readAt: readAt,
      lastPageRead: lastPageRead,
      pageAt: pageAt);

  Map<String, Object?> toJson() => {
        'sourceChapterId': id,
        if (number != null) 'number': number,
        if (title != null) 'title': title,
        if (isRead != null) 'isRead': isRead,
        if (isRead != null) 'readAt': readAt ?? 0,
        if (lastPageRead != null) 'lastPageRead': lastPageRead,
        if (lastPageRead != null) 'pageAt': pageAt ?? 0,
      };
}

class SyncManga {
  SyncManga(this.key,
      {required this.sourceMangaId,
      this.title,
      this.coverUrl,
      this.sourceUrl,
      this.author,
      this.artist,
      this.inLibrary,
      this.libraryAt,
      this.categories,
      this.categoriesAt,
      Map<String, SyncChapter>? chapters})
      : chapters = chapters ?? {};

  /// Identity: the backup v2 `sourceKey`, "{sourceId}::{sourceMangaId}".
  final String key;
  final String sourceMangaId;
  String? title, coverUrl, sourceUrl, author, artist;

  bool? inLibrary;
  int? libraryAt;
  List<String>? categories;
  int? categoriesAt;
  final Map<String, SyncChapter> chapters;

  String get sourceId {
    final i = key.indexOf('::');
    return i < 0 ? key : key.substring(0, i);
  }

  /// The identity for a file's `(sourceKey, sourceMangaId)`: the composite
  /// key; a bare source id (no "::", older files) is joined with the manga id.
  /// Legacy keys are mapped afterwards by [current].
  static String? identity(String? sourceKey, String? sourceMangaId) {
    if (sourceKey == null || sourceKey.isEmpty) return null;
    if (sourceKey.contains('::')) return sourceKey;
    if (sourceMangaId == null || sourceMangaId.isEmpty) return null;
    return '$sourceKey::$sourceMangaId';
  }

  /// This title under its current key and chapter ids ([LegacySource]), or
  /// itself when the key is not a mapped legacy key.
  SyncManga current() {
    final mapped = LegacySource.key(key);
    if (mapped == null) return this;
    final legacy = sourceId;
    final out = SyncManga(mapped.key,
        sourceMangaId: mapped.mangaId,
        title: title,
        coverUrl: coverUrl,
        sourceUrl: mapped.url,
        author: author,
        artist: artist,
        inLibrary: inLibrary,
        libraryAt: libraryAt,
        categories: categories,
        categoriesAt: categoriesAt);
    for (final c in chapters.values) {
      final id = LegacySource.chapterId(legacy, c.id) ?? c.id;
      out.chapters[id] = SyncMerge.chapter(out.chapters[id], c.withId(id));
    }
    return out;
  }

  static SyncManga? fromJson(Object? json) {
    if (json is! Map) return null;
    final mangaId = _str(json['sourceMangaId']);
    final key = identity(_str(json['sourceKey']), mangaId);
    if (key == null) return null;
    final chapters = <String, SyncChapter>{};
    final list = json['chapters'];
    if (list is List) {
      for (final c in list.map(SyncChapter.fromJson).whereType<SyncChapter>()) {
        chapters[c.id] = c;
      }
    }
    final cats = json['categories'];
    return SyncManga(key,
        sourceMangaId: mangaId ?? key.substring(key.indexOf('::') + 2),
        title: _str(json['title']),
        coverUrl: _str(json['coverUrl']),
        sourceUrl: _str(json['sourceUrl']),
        author: _str(json['author']),
        artist: _str(json['artist']),
        inLibrary: _bool(json['inLibrary']),
        libraryAt: _int(json['libraryAt']),
        categories: cats is List && cats.every((c) => c is String)
            ? cats.cast<String>().toList()
            : null,
        categoriesAt: _int(json['categoriesAt']),
        chapters: chapters)
        .current();
  }

  Map<String, Object?> toJson() => {
        'sourceKey': key,
        'sourceMangaId': sourceMangaId,
        if (title != null) 'title': title,
        if (coverUrl != null) 'coverUrl': coverUrl,
        if (sourceUrl != null) 'sourceUrl': sourceUrl,
        if (author != null) 'author': author,
        if (artist != null) 'artist': artist,
        if (inLibrary != null) 'inLibrary': inLibrary,
        if (inLibrary != null) 'libraryAt': libraryAt ?? 0,
        if (categories != null) 'categories': categories,
        if (categories != null) 'categoriesAt': categoriesAt ?? 0,
        'chapters': (chapters.keys.toList()..sort())
            .map((id) => chapters[id]!.toJson())
            .toList(),
      };
}

class SyncCategory {
  SyncCategory(this.name, {this.exists, this.order, this.at});
  final String name;
  bool? exists;
  int? order;
  int? at;

  static SyncCategory? fromJson(Object? json) {
    if (json is! Map) return null;
    final name = _str(json['name']);
    if (name == null || name.isEmpty) return null;
    return SyncCategory(name,
        exists: _bool(json['exists']),
        order: _int(json['order']),
        at: _int(json['at']));
  }

  Map<String, Object?> toJson() => {
        'name': name,
        if (exists != null) 'exists': exists,
        if (order != null) 'order': order,
        'at': at ?? 0,
      };
}

class SyncFile {
  SyncFile(
      {this.deviceId = '',
      this.platform = 'android',
      this.writtenAt = 0,
      Map<String, SyncCategory>? categories,
      Map<String, SyncManga>? manga})
      : categories = categories ?? {},
        manga = manga ?? {};

  static const version = 1;
  final String deviceId;
  final String platform;
  final int writtenAt;
  final Map<String, SyncCategory> categories;
  final Map<String, SyncManga> manga;

  /// Parses a sync file; unknown keys are ignored and any key may be missing.
  /// Throws [FormatException] when the body is not a v1 sync object.
  static SyncFile parse(String body) {
    final json = jsonDecode(body);
    if (json is! Map) throw const FormatException('Sync file is not an object');
    final v = json['v'];
    if (v != null && v != version) {
      throw FormatException('Unsupported sync file version $v');
    }
    final file = SyncFile(
        deviceId: _str(json['deviceId']) ?? '',
        platform: _str(json['platform']) ?? '',
        writtenAt: _int(json['writtenAt']) ?? 0);
    final cats = json['categories'];
    if (cats is List) {
      for (final c in cats.map(SyncCategory.fromJson).whereType<SyncCategory>()) {
        file.categories[c.name] = SyncMerge.category(file.categories[c.name], c);
      }
    }
    final manga = json['manga'];
    if (manga is List) {
      for (final m in manga.map(SyncManga.fromJson).whereType<SyncManga>()) {
        file.manga[m.key] = SyncMerge.manga(file.manga[m.key], m);
      }
    }
    return file;
  }

  /// The body without `writtenAt`, sorted, so equal views compare equal.
  Map<String, Object?> toJson({int? writtenAt}) => {
        'v': version,
        'deviceId': deviceId,
        'platform': platform,
        if (writtenAt != null) 'writtenAt': writtenAt,
        'categories': (categories.keys.toList()..sort())
            .map((n) => categories[n]!.toJson())
            .toList(),
        'manga': (manga.keys.toList()..sort())
            .map((k) => manga[k]!.toJson())
            .toList(),
      };
}

String? _str(Object? v) => v is String ? v : null;
bool? _bool(Object? v) => v is bool ? v : null;
double? _num(Object? v) => v is num && v.isFinite ? v.toDouble() : null;
int? _int(Object? v) => v is int
    ? v
    : v is double && v.isFinite
        ? v.toInt()
        : null;

// ── Merge rule ────────────────────────────────────────────────────────────────

/// Per-group merge: the later time wins; on a tie `true` beats `false`, the
/// larger page wins, and for categories the lexicographically larger JSON of
/// the sorted list. A missing group never overwrites. Order-independent and
/// idempotent.
abstract final class SyncMerge {
  static ({T? value, int? at}) group<T extends Object>(
      T? a, int? aAt, T? b, int? bAt, int Function(T a, T b) tie) {
    if (b == null) return (value: a, at: a == null ? null : aAt ?? 0);
    if (a == null) return (value: b, at: bAt ?? 0);
    final ta = aAt ?? 0, tb = bAt ?? 0;
    final aWins = ta != tb ? ta > tb : tie(a, b) >= 0;
    return aWins ? (value: a, at: ta) : (value: b, at: tb);
  }

  static int boolTie(bool a, bool b) => (a ? 1 : 0) - (b ? 1 : 0);
  static int intTie(int a, int b) => a.compareTo(b);
  static int listTie(List<String> a, List<String> b) =>
      jsonEncode([...a]..sort()).compareTo(jsonEncode([...b]..sort()));

  static SyncChapter chapter(SyncChapter? a, SyncChapter b) {
    if (a == null) return b;
    final read = group(a.isRead, a.readAt, b.isRead, b.readAt, boolTie);
    final page =
        group(a.lastPageRead, a.pageAt, b.lastPageRead, b.pageAt, intTie);
    return SyncChapter(a.id,
        number: a.number ?? b.number,
        title: a.title ?? b.title,
        isRead: read.value,
        readAt: read.at,
        lastPageRead: page.value,
        pageAt: page.at);
  }

  static SyncManga manga(SyncManga? a, SyncManga b) {
    if (a == null) return b;
    final lib = group(a.inLibrary, a.libraryAt, b.inLibrary, b.libraryAt, boolTie);
    final cats = group(
        a.categories, a.categoriesAt, b.categories, b.categoriesAt, listTie);
    final chapters = {...a.chapters};
    for (final c in b.chapters.values) {
      chapters[c.id] = chapter(chapters[c.id], c);
    }
    return SyncManga(a.key,
        sourceMangaId: a.sourceMangaId,
        title: a.title ?? b.title,
        coverUrl: a.coverUrl ?? b.coverUrl,
        sourceUrl: a.sourceUrl ?? b.sourceUrl,
        author: a.author ?? b.author,
        artist: a.artist ?? b.artist,
        inLibrary: lib.value,
        libraryAt: lib.at,
        categories: cats.value,
        categoriesAt: cats.at,
        chapters: chapters);
  }

  /// Category list entries, keyed by name. On a tie `exists: true` beats
  /// false, then the larger order wins.
  static SyncCategory category(SyncCategory? a, SyncCategory b) {
    if (a == null) return b;
    final ta = a.at ?? 0, tb = b.at ?? 0;
    if (ta != tb) return ta > tb ? a : b;
    final byExists = boolTie(a.exists ?? false, b.exists ?? false);
    if (byExists != 0) return byExists > 0 ? a : b;
    return (a.order ?? -1) >= (b.order ?? -1) ? a : b;
  }

  static SyncFile file(SyncFile a, SyncFile b) {
    final out = SyncFile(
        deviceId: a.deviceId,
        platform: a.platform,
        writtenAt: a.writtenAt,
        categories: {...a.categories},
        manga: {...a.manga});
    for (final c in b.categories.values) {
      out.categories[c.name] = category(out.categories[c.name], c);
    }
    for (final m in b.manga.values) {
      out.manga[m.key] = manga(out.manga[m.key], m);
    }
    return out;
  }
}

// ── Isar side ─────────────────────────────────────────────────────────────────

int _ms(DateTime? d) => d?.millisecondsSinceEpoch ?? 0;
int _orFallback(int at, DateTime? fallback) => at > 0 ? at : _ms(fallback);
DateTime? _date(int at) =>
    at > 0 ? DateTime.fromMillisecondsSinceEpoch(at) : null;

class SyncApplyResult {
  SyncApplyResult(this.changed, this.pending, this.categories, this.categoryNames);

  /// Whether any local row or the category list changed.
  final bool changed;

  /// Remote data with no local row yet (unknown chapters, non-library titles).
  final SyncFile pending;
  final Map<String, SyncCategory> categories;
  final List<String> categoryNames;
}

abstract final class SyncStore {
  static SyncChapter chapterView(ChapterEntry c) => SyncChapter(c.sourceChapterId,
      number: c.number,
      title: c.title,
      isRead: c.isRead,
      readAt: _orFallback(c.readChangedAt, c.readAt),
      lastPageRead: c.lastPageRead,
      pageAt: _orFallback(c.pageChangedAt, c.readAt));

  static SyncManga mangaView(MangaEntry m, Iterable<ChapterEntry> chapters) =>
      SyncManga(m.sourceKey,
          sourceMangaId: m.sourceMangaId,
          title: m.title,
          coverUrl: m.coverUrl,
          sourceUrl: m.sourceUrl.isEmpty ? null : m.sourceUrl,
          author: m.author,
          artist: m.artist,
          inLibrary: m.inLibrary,
          libraryAt: _orFallback(m.libraryChangedAt, m.addedToLibrary),
          categories: [...m.categories],
          categoriesAt: _orFallback(m.categoriesChangedAt, m.addedToLibrary),
          chapters: {for (final c in chapters) c.sourceChapterId: chapterView(c)})
      .current();

  /// Library titles, titles with progress, and removed titles (tombstones),
  /// each with its chapters that carry progress or a change time.
  static Future<SyncFile> localView(
    Isar isar, {
    required String deviceId,
    required Map<String, SyncCategory> categories,
    required List<String> categoryNames,
  }) async {
    final chapters = await isar.chapterEntrys
        .filter()
        .isReadEqualTo(true)
        .or()
        .lastPageReadGreaterThan(0)
        .or()
        .readChangedAtGreaterThan(0)
        .or()
        .pageChangedAtGreaterThan(0)
        .findAll();
    final byManga = <int, List<ChapterEntry>>{};
    for (final c in chapters) {
      (byManga[c.mangaId] ??= []).add(c);
    }
    final listed = await isar.mangaEntrys
        .filter()
        .inLibraryEqualTo(true)
        .or()
        .libraryChangedAtGreaterThan(0)
        .findAll();
    final ids = listed.map((m) => m.id).toSet();
    final withProgress = (await isar.mangaEntrys
            .getAll(byManga.keys.where((id) => !ids.contains(id)).toList()))
        .whereType<MangaEntry>();

    final file = SyncFile(deviceId: deviceId);
    for (final m in [...listed, ...withProgress]) {
      final view = mangaView(m, byManga[m.id] ?? const []);
      file.manga[view.key] = SyncMerge.manga(file.manga[view.key], view);
    }
    file.categories.addAll(localCategories(categories, categoryNames));
    return file;
  }

  /// The category list as sync entries: every listed name exists (time 0 when
  /// it predates sync), plus the recorded removals.
  static Map<String, SyncCategory> localCategories(
      Map<String, SyncCategory> times, List<String> names) {
    final out = <String, SyncCategory>{
      for (final t in times.values)
        if (t.exists != true && !names.contains(t.name)) t.name: t,
    };
    for (final (i, name) in names.indexed) {
      final t = times[name];
      out[name] = SyncCategory(name, exists: true, order: t?.order ?? i, at: t?.at ?? 0);
    }
    return out;
  }

  /// Merges [remote] into Isar in one transaction, storing remote times.
  static Future<SyncApplyResult> apply(
    Isar isar,
    SyncFile remote, {
    required Map<String, SyncCategory> categories,
    required List<String> categoryNames,
  }) async {
    final pending = SyncFile();
    var changed = false;

    await isar.writeTxn(() async {
      // Local titles still under a legacy key, by their current key.
      final legacy = {
        for (final m in await isar.mangaEntrys
            .filter()
            .anyOf(LegacySource.ids, (q, String id) => q.sourceIdEqualTo(id))
            .findAll())
          if (LegacySource.key(m.sourceKey) case final k?) k.key: m
      };
      for (final rm in remote.manga.values) {
        var local = await isar.mangaEntrys
                .filter()
                .sourceKeyEqualTo(rm.key)
                .findFirst() ??
            legacy[rm.key];
        if (local == null) {
          if (rm.inLibrary != true) {
            pending.manga[rm.key] = rm;
            continue;
          }
          // Created from the metadata, as backup restore does.
          final libraryAt = rm.libraryAt ?? 0;
          local = MangaEntry()
            ..sourceKey = rm.key
            ..sourceId = rm.sourceId
            ..sourceMangaId = rm.sourceMangaId
            ..sourceUrl = rm.sourceUrl ?? ''
            ..title = rm.title ?? 'Unknown'
            ..coverUrl = rm.coverUrl
            ..author = rm.author
            ..artist = rm.artist
            ..inLibrary = true
            ..libraryChangedAt = libraryAt
            ..addedToLibrary = _date(libraryAt) ?? DateTime.now()
            ..categories = [...?rm.categories]
            ..categoriesChangedAt = rm.categories == null ? 0 : rm.categoriesAt ?? 0
            ..lastUpdated = DateTime.now();
          await isar.mangaEntrys.put(local);
          changed = true;
        }
        if (await _applyManga(isar, local, rm, pending)) changed = true;
      }
    });

    final merged = {...localCategories(categories, categoryNames)};
    for (final c in remote.categories.values) {
      merged[c.name] = SyncMerge.category(merged[c.name], c);
    }
    final names = [
      for (final c in merged.values)
        if (c.exists == true) c.name
    ]..sort();
    final sortedOld = [...categoryNames]..sort();
    if (jsonEncode(names) != jsonEncode(sortedOld)) changed = true;
    return SyncApplyResult(changed, pending, merged, names);
  }

  static Future<bool> _applyManga(
      Isar isar, MangaEntry local, SyncManga rm, SyncFile pending) async {
    final mine = mangaView(local, const []);
    final merged = SyncMerge.manga(mine, rm);
    var changed = false;
    if (merged.inLibrary != mine.inLibrary || merged.libraryAt != mine.libraryAt) {
      local
        ..inLibrary = merged.inLibrary!
        ..libraryChangedAt = merged.libraryAt!;
      if (local.inLibrary) {
        local.addedToLibrary ??= _date(local.libraryChangedAt) ?? DateTime.now();
      }
      changed = true;
    }
    if (merged.categoriesAt != mine.categoriesAt ||
        SyncMerge.listTie(merged.categories!, mine.categories!) != 0) {
      local
        ..categories = [...merged.categories!]
        ..categoriesChangedAt = merged.categoriesAt!;
      changed = true;
    }

    var chaptersChanged = false;
    ChapterEntry? latest;
    var latestAt = _ms(local.lastReadAt);
    final missing = <String, SyncChapter>{};
    final byId = {
      for (final c
          in await isar.chapterEntrys.filter().mangaIdEqualTo(local.id).findAll())
        LegacySource.chapterId(local.sourceId, c.sourceChapterId) ??
            c.sourceChapterId: c
    };
    for (final rc in rm.chapters.values) {
      final lc = byId[rc.id];
      if (lc == null) {
        missing[rc.id] = rc;
        continue;
      }
      final before = chapterView(lc);
      final after = SyncMerge.chapter(before, rc);
      var rowChanged = false;
      if (after.isRead != before.isRead || after.readAt != before.readAt) {
        lc
          ..isRead = after.isRead!
          ..readChangedAt = after.readAt!
          ..readAt = after.isRead! ? lc.readAt ?? _date(after.readAt!) : null;
        rowChanged = true;
      }
      if (after.lastPageRead != before.lastPageRead ||
          after.pageAt != before.pageAt) {
        lc
          ..lastPageRead = after.lastPageRead!
          ..pageChangedAt = after.pageAt!;
        rowChanged = true;
      }
      if (!rowChanged) continue;
      await isar.chapterEntrys.put(lc);
      chaptersChanged = true;
      final at = max(lc.isRead ? lc.readChangedAt : 0,
          lc.lastPageRead > 0 ? lc.pageChangedAt : 0);
      if (at > latestAt) {
        latestAt = at;
        latest = lc;
      }
    }
    if (missing.isNotEmpty) {
      pending.manga[rm.key] =
          SyncManga(rm.key, sourceMangaId: rm.sourceMangaId, chapters: missing);
    }
    if (chaptersChanged) {
      if (latest != null) {
        local
          ..lastReadChapterId = latest.sourceChapterId
          ..lastReadChapterNumber = latest.number
          ..lastReadPage = latest.lastPageRead
          ..lastReadAt = _date(latestAt);
      }
      local.unreadCount = await isar.chapterEntrys
          .filter()
          .mangaIdEqualTo(local.id)
          .isReadEqualTo(false)
          .count();
      changed = true;
    }
    if (changed) await isar.mangaEntrys.put(local);
    return changed;
  }
}

// ── Service: triggers, Drive I/O, status ──────────────────────────────────────

class SyncStatus {
  const SyncStatus({this.lastSyncedAt, this.error, this.running = false});
  final DateTime? lastSyncedAt;
  final String? error;
  final bool running;
}

enum SyncChange { normal, page, read }

class SyncService with WidgetsBindingObserver {
  SyncService({
    required this.isar,
    required this.loadCategories,
    required this.saveCategories,
  });

  final Isar isar;
  final Future<List<String>> Function() loadCategories;
  final Future<void> Function(List<String> names) saveCategories;

  /// The running service, or null (tests, before startup).
  static SyncService? current;
  static final status = ValueNotifier(const SyncStatus());

  static const folderName = 'Yomi Sync';
  static const _changeDelay = Duration(seconds: 5);
  static const _pageDelay = Duration(seconds: 30);
  static const _kDeviceId = 'sync.deviceId';
  static const _kOwnFileId = 'sync.ownFileId';
  static const _kSeen = 'sync.seen';
  static const _kPending = 'sync.pending';
  static const _kCategories = 'sync.categories';
  static const _kWrittenHash = 'sync.writtenHash';
  static const _kLastSynced = 'sync.lastSyncedAt';

  Timer? _timer;
  Future<void> _chain = Future.value();
  bool _queued = false;

  void start() {
    current = this;
    WidgetsBinding.instance.addObserver(this);
    unawaited(SharedPreferences.getInstance().then((p) {
      final at = p.getInt(_kLastSynced);
      if (at != null && status.value.lastSyncedAt == null) {
        status.value = SyncStatus(lastSyncedAt: _date(at));
      }
    }));
    requestSync();
  }

  void dispose() {
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    if (current == this) current = null;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) requestSync();
  }

  /// Call after every local change to a synced field. Read marks sync at once,
  /// page turns after 30 s of quiet, everything else after 5 s.
  static void changed([SyncChange kind = SyncChange.normal]) =>
      current?._changed(kind);

  void _changed(SyncChange kind) {
    if (kind == SyncChange.read) return requestSync();
    _timer?.cancel();
    _timer = Timer(kind == SyncChange.page ? _pageDelay : _changeDelay, requestSync);
  }

  /// Runs one cycle now (or right after the one in progress).
  void requestSync() {
    _timer?.cancel();
    if (_queued) return;
    _queued = true;
    _chain = _chain.then((_) async {
      _queued = false;
      await _cycle();
    });
  }

  /// Applies stored pending progress after new chapters were listed locally.
  static void chaptersListed() => current?._applyPendingLater();

  void _applyPendingLater() {
    _chain = _chain.then((_) async {
      try {
        final prefs = await SharedPreferences.getInstance();
        await _merge(prefs, SyncFile());
      } catch (e, st) {
        AppLogger.instance.error('Sync: applying pending progress failed', e, st);
      }
    });
  }

  /// Records local category list edits ({name: exists}) for sync.
  static Future<void> recordCategories(Map<String, bool> edits) async {
    final prefs = await SharedPreferences.getInstance();
    final times = _loadCategories(prefs);
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final MapEntry(key: name, value: exists) in edits.entries) {
      times[name] = SyncCategory(name,
          exists: exists, order: times[name]?.order, at: now);
    }
    await prefs.setString(
        _kCategories, jsonEncode(times.values.map((c) => c.toJson()).toList()));
    changed();
  }

  Future<void> _cycle() async {
    final client = await _client();
    if (client == null) return; // Not signed in: nothing to do, no error.
    status.value = SyncStatus(
        lastSyncedAt: status.value.lastSyncedAt, error: status.value.error, running: true);
    try {
      await _syncWith(client);
      final now = DateTime.now();
      (await SharedPreferences.getInstance())
          .setInt(_kLastSynced, now.millisecondsSinceEpoch);
      status.value = SyncStatus(lastSyncedAt: now);
    } catch (e, st) {
      AppLogger.instance.error('Sync failed', e, st);
      final text = '$e'.split('\n').first;
      status.value = SyncStatus(
          lastSyncedAt: status.value.lastSyncedAt,
          error: text.length > 80 ? '${text.substring(0, 80)}…' : text);
    }
  }

  Future<http.Client?> _client() async {
    try {
      return await GoogleDriveService.authClient();
    } catch (e) {
      AppLogger.instance.info('Sync: no Google session ($e)');
      return null;
    }
  }

  Future<void> _syncWith(http.Client client) async {
    final prefs = await SharedPreferences.getInstance();
    final api = drive.DriveApi(client);
    final deviceId = deviceIdFor(prefs);
    final ownName = 'yomi-sync-$deviceId.json';

    // 1. List the folder.
    final folderId = await GoogleDriveService.findOrCreateFolder(api, folderName);
    final files = <drive.File>[];
    String? pageToken;
    do {
      final list = await api.files.list(
          q: "'$folderId' in parents and trashed=false",
          $fields: 'nextPageToken,files(id,name,modifiedTime)',
          pageSize: 1000,
          pageToken: pageToken);
      files.addAll(list.files ?? const []);
      pageToken = list.nextPageToken;
    } while (pageToken != null);

    // 2. Download other devices' files whose modifiedTime changed.
    final seen = _jsonMap(prefs.getString(_kSeen));
    final nextSeen = <String, Object?>{};
    var remote = SyncFile();
    String? ownId;
    for (final f in files) {
      final name = f.name ?? '', id = f.id;
      if (id == null) continue;
      if (name == ownName) {
        ownId ??= id;
        continue;
      }
      if (!name.startsWith('yomi-sync-') || !name.endsWith('.json')) continue;
      final stamp = f.modifiedTime?.toUtc().toIso8601String() ?? '';
      nextSeen[id] = stamp;
      if (seen[id] == stamp) continue;
      final media = await api.files
          .get(id, downloadOptions: drive.DownloadOptions.fullMedia) as drive.Media;
      final body = await utf8.decoder.bind(media.stream).join();
      try {
        remote = SyncMerge.file(remote, SyncFile.parse(body));
      } on FormatException catch (e) {
        AppLogger.instance.warn('Sync: skipped $name ($e)');
      }
    }

    // 3. Merge into Isar (one transaction), then remember what was seen.
    final names = await _merge(prefs, remote);
    await prefs.setString(_kSeen, jsonEncode(nextSeen));

    // 4. Write our own file when the merged view changed.
    final view = SyncMerge.file(
        await SyncStore.localView(isar,
            deviceId: deviceId,
            categories: _loadCategories(prefs),
            categoryNames: names),
        _loadPending(prefs));
    final hash = sha256.convert(utf8.encode(jsonEncode(view.toJson()))).toString();
    ownId ??= prefs.getString(_kOwnFileId);
    if (ownId != null && prefs.getString(_kWrittenHash) == hash) return;
    final bytes = utf8.encode(jsonEncode(
        view.toJson(writtenAt: DateTime.now().millisecondsSinceEpoch)));
    if (ownId == null || !await _patch(client, ownId, bytes)) {
      final created = await api.files.create(
          drive.File()
            ..name = ownName
            ..parents = [folderId]
            ..mimeType = 'application/json',
          uploadMedia: drive.Media(Stream.value(bytes), bytes.length,
              contentType: 'application/json'),
          $fields: 'id');
      ownId = created.id;
    }
    if (ownId != null) await prefs.setString(_kOwnFileId, ownId);
    await prefs.setString(_kWrittenHash, hash);
  }

  /// Applies [remote] plus stored pending data; returns the category names.
  Future<List<String>> _merge(SharedPreferences prefs, SyncFile remote) async {
    final names = await loadCategories();
    final result = await SyncStore.apply(
        isar, SyncMerge.file(remote, _loadPending(prefs)),
        categories: _loadCategories(prefs), categoryNames: names);
    await prefs.setString(_kPending, jsonEncode(result.pending.toJson()));
    await prefs.setString(_kCategories,
        jsonEncode(result.categories.values.map((c) => c.toJson()).toList()));
    final sorted = [...names]..sort();
    if (jsonEncode(sorted) != jsonEncode(result.categoryNames)) {
      await saveCategories(result.categoryNames);
    }
    if (result.changed) AppLogger.instance.info('Sync: merged remote changes');
    return result.categoryNames;
  }

  /// PATCH `uploadType=media`; false on 404 so the caller creates the file.
  Future<bool> _patch(http.Client client, String id, List<int> bytes) async {
    final res = await client.patch(
        Uri.parse(
            'https://www.googleapis.com/upload/drive/v3/files/$id?uploadType=media'),
        headers: {'Content-Type': 'application/json; charset=utf-8'},
        body: bytes);
    if (res.statusCode == 404) return false;
    if (res.statusCode >= 300) {
      throw http.ClientException('Drive upload failed (${res.statusCode})');
    }
    return true;
  }

  // ── Local state ────────────────────────────────────────────────────────────

  static String deviceIdFor(SharedPreferences prefs) {
    final existing = prefs.getString(_kDeviceId);
    if (existing != null) return existing;
    final id = newDeviceId();
    prefs.setString(_kDeviceId, id);
    return id;
  }

  /// A lowercase random UUID v4.
  static String newDeviceId([Random? random]) {
    final r = random ?? Random.secure();
    final b = List<int>.generate(16, (_) => r.nextInt(256));
    b[6] = (b[6] & 0x0f) | 0x40;
    b[8] = (b[8] & 0x3f) | 0x80;
    final h = b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
    return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-'
        '${h.substring(16, 20)}-${h.substring(20)}';
  }

  static Map<String, SyncCategory> _loadCategories(SharedPreferences prefs) {
    final raw = prefs.getString(_kCategories);
    if (raw == null) return {};
    try {
      final list = jsonDecode(raw);
      return {
        for (final c in (list as List)
            .map(SyncCategory.fromJson)
            .whereType<SyncCategory>())
          c.name: c
      };
    } catch (_) {
      return {};
    }
  }

  static SyncFile _loadPending(SharedPreferences prefs) {
    final raw = prefs.getString(_kPending);
    if (raw == null) return SyncFile();
    try {
      return SyncFile.parse(raw);
    } on FormatException {
      return SyncFile();
    }
  }

  static Map<String, Object?> _jsonMap(String? raw) {
    if (raw == null) return {};
    try {
      final v = jsonDecode(raw);
      return v is Map<String, Object?> ? v : {};
    } on FormatException {
      return {};
    }
  }
}
