import 'dart:convert';
import 'dart:io';

import 'package:comic_center/core/database/models/chapter_entry.dart';
import 'package:comic_center/core/database/models/manga_entry.dart';
import 'package:comic_center/core/services/legacy_sources.dart';
import 'package:comic_center/core/services/sync_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:isar/isar.dart';

import '../../support/local_isar.dart';

const _key = 'mangadex::abc';

SyncManga _manga({
  bool? inLibrary,
  int? libraryAt,
  List<String>? categories,
  int? categoriesAt,
  List<SyncChapter> chapters = const [],
}) =>
    SyncManga(_key,
        sourceMangaId: 'abc',
        title: 'Title',
        inLibrary: inLibrary,
        libraryAt: libraryAt,
        categories: categories,
        categoriesAt: categoriesAt,
        chapters: {for (final c in chapters) c.id: c});

SyncFile _file(String device, List<SyncManga> manga,
        [List<SyncCategory> categories = const []]) =>
    SyncFile(
        deviceId: device,
        manga: {for (final m in manga) m.key: m},
        categories: {for (final c in categories) c.name: c});

String _body(SyncFile f) => jsonEncode(f.toJson());

void main() {
  group('merge', () {
    test('newer time wins per group', () {
      final a = SyncChapter('c1', isRead: true, readAt: 100, lastPageRead: 9, pageAt: 300);
      final b = SyncChapter('c1', isRead: false, readAt: 200, lastPageRead: 2, pageAt: 150);
      final m = SyncMerge.chapter(a, b);
      expect(m.isRead, false);
      expect(m.readAt, 200);
      expect(m.lastPageRead, 9);
      expect(m.pageAt, 300);
    });

    test('ties: true beats false, larger page, larger category JSON', () {
      final c = SyncMerge.chapter(
          SyncChapter('c1', isRead: false, readAt: 5, lastPageRead: 3, pageAt: 5),
          SyncChapter('c1', isRead: true, readAt: 5, lastPageRead: 7, pageAt: 5));
      expect(c.isRead, true);
      expect(c.lastPageRead, 7);

      final m = SyncMerge.manga(
          _manga(inLibrary: false, libraryAt: 1, categories: ['A'], categoriesAt: 1),
          _manga(inLibrary: true, libraryAt: 1, categories: ['B'], categoriesAt: 1));
      expect(m.inLibrary, true);
      expect(m.categories, ['B']);
    });

    test('a missing group never overwrites', () {
      final m = SyncMerge.chapter(
          SyncChapter('c1', isRead: true, readAt: 10),
          SyncChapter('c1', lastPageRead: 4, pageAt: 999));
      expect(m.isRead, true);
      expect(m.readAt, 10);
      expect(m.lastPageRead, 4);
    });

    test('idempotent and order-independent (two devices editing at once)', () {
      final mac = _file('mac', [
        _manga(inLibrary: true, libraryAt: 10, chapters: [
          SyncChapter('c1', isRead: true, readAt: 500),
          SyncChapter('c2', lastPageRead: 12, pageAt: 400),
        ])
      ], [
        SyncCategory('Action', exists: true, order: 0, at: 50)
      ]);
      final phone = _file('phone', [
        _manga(inLibrary: true, libraryAt: 20, categories: ['Action'], categoriesAt: 60, chapters: [
          SyncChapter('c1', isRead: false, readAt: 450, lastPageRead: 3, pageAt: 450),
          SyncChapter('c2', lastPageRead: 5, pageAt: 410),
        ])
      ], [
        SyncCategory('Drama', exists: true, order: 1, at: 70)
      ]);
      final ab = _body(SyncMerge.file(mac, phone));
      final ba = SyncFile.parse(_body(SyncMerge.file(phone, mac)));
      final abFile = SyncFile.parse(ab);
      // Same content regardless of order (deviceId comes from the first side).
      expect(jsonEncode(abFile.toJson()..remove('deviceId')),
          jsonEncode(ba.toJson()..remove('deviceId')));
      expect(_body(SyncMerge.file(abFile, mac)), ab);
      expect(_body(SyncMerge.file(abFile, abFile)), ab);

      final c = abFile.manga[_key]!.chapters;
      expect(c['c1']!.isRead, true); // Mac's later read wins.
      expect(c['c1']!.lastPageRead, 3); // Only the phone had a page.
      expect(c['c2']!.lastPageRead, 5); // Phone's later page wins.
      expect(abFile.categories.keys, containsAll(['Action', 'Drama']));
    });
  });

  group('file JSON', () {
    test('round trip keeps every group and time', () {
      final f = _file('dev', [
        _manga(inLibrary: false, libraryAt: 7, categories: ['X'], categoriesAt: 8, chapters: [
          SyncChapter('c1', number: 1.5, title: 'One', isRead: true, readAt: 9, lastPageRead: 4, pageAt: 10),
        ])
      ], [
        SyncCategory('Gone', exists: false, at: 11)
      ]);
      final body = jsonEncode(f.toJson(writtenAt: 12));
      final back = SyncFile.parse(body);
      expect(back.writtenAt, 12);
      expect(jsonEncode(back.toJson(writtenAt: 12)), body);
      expect(back.manga[_key]!.inLibrary, false);
      expect(back.categories['Gone']!.exists, false);
    });

    test('accepts a bare source id and ignores unknown keys', () {
      final f = SyncFile.parse(jsonEncode({
        'v': 1,
        'extra': true,
        'manga': [
          {'sourceKey': 'mangadex', 'sourceMangaId': 'abc', 'chapters': [], 'future': 1}
        ],
      }));
      expect(f.manga.keys, [_key]);
    });

    test('rejects another version', () {
      expect(() => SyncFile.parse('{"v":2}'), throwsFormatException);
    });

    test('device id is a UUID v4', () {
      expect(SyncService.newDeviceId(),
          matches(RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$')));
    });
  });

  group('legacy source keys', () {
    test('maps the three Tachiyomi sources like the Mac table', () {
      expect(LegacySource.key('${LegacySource.allManga}::/manga/boMxbrZ8AB8H7qMvv/chainsaw-man')?.key,
          'all_manga_en::boMxbrZ8AB8H7qMvv');
      expect(LegacySource.key('${LegacySource.asuraScans}::/series/dungeon-odyssey')?.key,
          'asurascans_en::dungeon-odyssey');
      expect(LegacySource.key('${LegacySource.mangaTaro}::{"id":"156247","slug":"bl%C3%A4me"}')?.key,
          'mangataro_en::bläme');
      expect(LegacySource.chapterId(LegacySource.allManga, '/read/boMx/chainsaw-man/chapter-76.1-sub'),
          'boMx|76.1');
      expect(LegacySource.chapterId(LegacySource.asuraScans, '/series/dungeon-odyssey/chapter/148'),
          'dungeon-odyssey::148::148');
      expect(LegacySource.chapterId(LegacySource.asuraScans, '/series/dungeon-odyssey/chapter/14.5'),
          'dungeon-odyssey::::14.5');
      expect(LegacySource.chapterId(LegacySource.mangaTaro, '/read/{slug}/ch10-5-50291'), '50291');
      expect(LegacySource.key('tachiyomi:1::/manga/x'), isNull);
      expect(LegacySource.key('mangadex::abc'), isNull);
    });

    test('a legacy key in a file is read as its current key', () {
      final f = SyncFile.parse(jsonEncode({
        'v': 1,
        'manga': [
          {
            'sourceKey': '${LegacySource.asuraScans}::/series/dungeon-odyssey',
            'sourceMangaId': '/series/dungeon-odyssey',
            'chapters': [
              {'sourceChapterId': '/series/dungeon-odyssey/chapter/148', 'isRead': true, 'readAt': 5}
            ],
          }
        ],
      }));
      final m = f.manga['asurascans_en::dungeon-odyssey']!;
      expect(m.sourceMangaId, 'dungeon-odyssey');
      expect(m.chapters.keys, ['dungeon-odyssey::148::148']);
    });
  });

  group('Isar apply', () {
    late Directory dir;
    late Isar isar;

    setUpAll(initializeLocalIsar);
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('yomi_sync_');
      isar = await Isar.open([MangaEntrySchema, ChapterEntrySchema],
          directory: dir.path, name: 'sync', inspector: false);
    });
    tearDown(() async {
      await isar.close(deleteFromDisk: true);
      await dir.delete(recursive: true);
    });

    Future<MangaEntry> seed({int libraryChangedAt = 0}) async {
      final m = MangaEntry()
        ..title = 'Title'
        ..sourceKey = _key
        ..sourceId = 'mangadex'
        ..sourceMangaId = 'abc'
        ..sourceUrl = ''
        ..inLibrary = true
        ..addedToLibrary = DateTime.fromMillisecondsSinceEpoch(1000)
        ..libraryChangedAt = libraryChangedAt;
      await isar.writeTxn(() async {
        await isar.mangaEntrys.put(m);
        await isar.chapterEntrys.put(ChapterEntry()
          ..mangaId = m.id
          ..sourceChapterId = 'c1'
          ..title = 'One');
      });
      return m;
    }

    Future<SyncApplyResult> apply(SyncFile f) =>
        SyncStore.apply(isar, f, categories: {}, categoryNames: []);

    test('a remote read applies with the remote time', () async {
      final m = await seed();
      final r = await apply(_file('mac', [
        _manga(chapters: [SyncChapter('c1', isRead: true, readAt: 5000)])
      ]));
      expect(r.changed, true);
      final c = (await isar.chapterEntrys.where().findFirst())!;
      expect(c.isRead, true);
      expect(c.readChangedAt, 5000);
      expect((await isar.mangaEntrys.get(m.id))!.unreadCount, 0);
      // Applying the same file again changes nothing.
      expect((await apply(_file('mac', [
        _manga(chapters: [SyncChapter('c1', isRead: true, readAt: 5000)])
      ]))).changed, false);
    });

    test('a newer remote removal (tombstone) removes from the library', () async {
      final m = await seed();
      await apply(_file('mac', [_manga(inLibrary: false, libraryAt: 2000)]));
      final local = (await isar.mangaEntrys.get(m.id))!;
      expect(local.inLibrary, false);
      expect(local.libraryChangedAt, 2000);
    });

    test('an older remote removal loses to the local add', () async {
      final m = await seed(libraryChangedAt: 3000);
      await apply(_file('mac', [_manga(inLibrary: false, libraryAt: 2000)]));
      expect((await isar.mangaEntrys.get(m.id))!.inLibrary, true);
    });

    test('a local removal is exported as a tombstone', () async {
      final m = await seed();
      await isar.writeTxn(() async {
        await isar.mangaEntrys.put(m
          ..inLibrary = false
          ..libraryChangedAt = 4000);
      });
      final view = await SyncStore.localView(isar,
          deviceId: 'me', categories: {}, categoryNames: []);
      expect(view.manga[_key]!.inLibrary, false);
      expect(view.manga[_key]!.libraryAt, 4000);
    });

    test('an unknown removed title is not created but kept pending', () async {
      final r = await apply(_file('mac', [_manga(inLibrary: false, libraryAt: 10)]));
      expect(await isar.mangaEntrys.count(), 0);
      expect(r.pending.manga.keys, [_key]);
    });

    test('an unknown library title is created from metadata', () async {
      final r = await apply(_file('mac', [
        _manga(inLibrary: true, libraryAt: 10, categories: ['A'], categoriesAt: 11,
            chapters: [SyncChapter('c9', isRead: true, readAt: 12)])
      ]));
      final m = (await isar.mangaEntrys.where().findFirst())!;
      expect(m.title, 'Title');
      expect(m.sourceId, 'mangadex');
      expect(m.categories, ['A']);
      expect(r.pending.manga[_key]!.chapters.keys, ['c9']);
    });

    test('pending progress applies once the chapter is listed', () async {
      final m = await seed();
      final r = await apply(_file('mac', [
        _manga(chapters: [SyncChapter('c2', lastPageRead: 6, pageAt: 7000)])
      ]));
      expect(r.pending.manga[_key]!.chapters.keys, ['c2']);
      await isar.writeTxn(() => isar.chapterEntrys.put(ChapterEntry()
        ..mangaId = m.id
        ..sourceChapterId = 'c2'
        ..title = 'Two'));
      final again = await apply(r.pending);
      expect(again.pending.manga, isEmpty);
      final c2 = (await isar.chapterEntrys
          .filter()
          .sourceChapterIdEqualTo('c2')
          .findFirst())!;
      expect(c2.lastPageRead, 6);
      expect(c2.pageChangedAt, 7000);
    });

    test('a tachiyomi:<n> title syncs under its current key', () async {
      final m = MangaEntry()
        ..title = 'Dungeon Odyssey'
        ..sourceKey = '${LegacySource.asuraScans}::/series/dungeon-odyssey'
        ..sourceId = LegacySource.asuraScans
        ..sourceMangaId = '/series/dungeon-odyssey'
        ..sourceUrl = ''
        ..inLibrary = true;
      await isar.writeTxn(() async {
        await isar.mangaEntrys.put(m);
        await isar.chapterEntrys.put(ChapterEntry()
          ..mangaId = m.id
          ..sourceChapterId = '/series/dungeon-odyssey/chapter/148'
          ..title = '148'
          ..lastPageRead = 3
          ..pageChangedAt = 100);
        await isar.chapterEntrys.put(ChapterEntry()
          ..mangaId = m.id
          ..sourceChapterId = '/series/dungeon-odyssey/chapter/149'
          ..title = '149');
      });
      const current = 'asurascans_en::dungeon-odyssey';

      // Written under the current key and chapter ids.
      final view = await SyncStore.localView(isar,
          deviceId: 'me', categories: {}, categoryNames: []);
      expect(view.manga.keys, [current]);
      expect(view.manga[current]!.chapters.keys, ['dungeon-odyssey::148::148']);

      // A Mac file with the current key updates the legacy row, not a new one.
      final r = await apply(SyncFile(manga: {
        current: SyncManga(current, sourceMangaId: 'dungeon-odyssey', inLibrary: true, chapters: {
          'dungeon-odyssey::149::149':
              SyncChapter('dungeon-odyssey::149::149', isRead: true, readAt: 9000),
        })
      }));
      expect(r.pending.manga, isEmpty);
      expect(await isar.mangaEntrys.count(), 1);
      final c149 = (await isar.chapterEntrys
          .filter()
          .sourceChapterIdEqualTo('/series/dungeon-odyssey/chapter/149')
          .findFirst())!;
      expect(c149.isRead, true);
      expect(c149.readChangedAt, 9000);
    });

    test('category tombstone removes the name from the list', () async {
      final r = await SyncStore.apply(isar,
          _file('mac', [], [SyncCategory('Old', exists: false, at: 50)]),
          categories: {}, categoryNames: ['Old', 'Keep']);
      expect(r.categoryNames, ['Keep']);
      expect(r.changed, true);
    });
  });
}
