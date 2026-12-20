import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:isar/isar.dart';
import 'package:path_provider/path_provider.dart';

import '../database/models/chapter_entry.dart';
import '../database/models/manga_entry.dart';
import '../services/download_enqueue.dart';
import '../services/sync_service.dart';
import 'database_provider.dart';
import 'preferences_provider.dart';

// ── Category persistence ──────────────────────────────────────────────────────

class CategoryStore {
  static Future<File> _file() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/yomi_categories.json');
  }

  static Future<List<String>> load() async {
    try {
      final f = await _file();
      if (!await f.exists()) return [];
      return (jsonDecode(await f.readAsString()) as List).cast<String>();
    } catch (_) {
      return [];
    }
  }

  static Future<void> save(List<String> cats) async {
    final f = await _file();
    await f.writeAsString(jsonEncode(cats));
  }
}

// ── Category notifier ─────────────────────────────────────────────────────────

class CategoryNotifier extends AsyncNotifier<List<String>> {
  @override
  Future<List<String>> build() => CategoryStore.load();

  /// Merge backup category names in one persisted update.
  Future<void> merge(Iterable<String> names) async {
    final current = await future;
    final updated = {
      ...current,
      ...names.map((name) => name.trim()).where((name) => name.isNotEmpty),
    }.toList()
      ..sort();
    await CategoryStore.save(updated);
    state = AsyncData(updated);
  }

  Future<void> add(String name) async {
    final t = name.trim();
    if (t.isEmpty) return;
    final current = await future;
    if (current.contains(t)) return;
    final updated = [...current, t]..sort();
    await CategoryStore.save(updated);
    state = AsyncData(updated);
    await SyncService.recordCategories({t: true});
  }

  Future<void> remove(String name) async {
    final current = await future;
    final updated = current.where((c) => c != name).toList();
    await CategoryStore.save(updated);
    state = AsyncData(updated);
    final isar = ref.read(isarProvider);
    final now = DateTime.now().millisecondsSinceEpoch;
    await isar.writeTxn(() async {
      final mangas = await isar.mangaEntrys.where().findAll();
      for (final m in mangas) {
        if (m.categories.contains(name)) {
          m
            ..categories = m.categories.where((c) => c != name).toList()
            ..categoriesChangedAt = now;
          await isar.mangaEntrys.put(m);
        }
      }
    });
    await SyncService.recordCategories({name: false});
  }

  Future<void> rename(String oldName, String newName) async {
    final t = newName.trim();
    if (t.isEmpty) return;
    final current = await future;
    final updated = current.map((c) => c == oldName ? t : c).toList()..sort();
    await CategoryStore.save(updated);
    state = AsyncData(updated);
    final isar = ref.read(isarProvider);
    final now = DateTime.now().millisecondsSinceEpoch;
    await isar.writeTxn(() async {
      final mangas = await isar.mangaEntrys.where().findAll();
      for (final m in mangas) {
        if (m.categories.contains(oldName)) {
          m
            ..categories =
                m.categories.map((c) => c == oldName ? t : c).toList()
            ..categoriesChangedAt = now;
          await isar.mangaEntrys.put(m);
        }
      }
    });
    if (oldName != t) await SyncService.recordCategories({oldName: false, t: true});
  }
}

final categoryNotifierProvider =
    AsyncNotifierProvider<CategoryNotifier, List<String>>(CategoryNotifier.new);

// ── Shelf filter (Sumi chips) ─────────────────────────────────────────────────

/// Built-in chips. Any other value is a user category name.
abstract final class ShelfFilter {
  static const all = 'All';
  static const reading = 'Reading';
  static const finished = 'Finished';
  static const downloaded = 'Downloaded';
  static const builtIn = [all, reading, finished, downloaded];
}

final shelfFilterProvider = StateProvider<String>((_) => ShelfFilter.all);

/// Genre selection is independent of the built-in shelf and user categories.
final libraryGenreProvider = StateProvider<String?>((_) => null);

/// Manga ids with at least one downloaded chapter.
final downloadedMangaIdsProvider = StreamProvider<Set<int>>((ref) {
  final isar = ref.watch(isarProvider);
  return isar.chapterEntrys
      .filter()
      .isDownloadedEqualTo(true)
      .watch(fireImmediately: true)
      .map((chs) => chs.map((c) => c.mangaId).toSet());
});

/// Started and nothing left unread.
bool isFinished(MangaEntry m) =>
    m.lastReadAt != null && m.chapterCount > 0 && m.unreadCount == 0;

// ── Library stream ─────────────────────────────────────────────────────────────

final libraryStreamProvider = StreamProvider<List<MangaEntry>>((ref) {
  final isar = ref.watch(isarProvider);
  return isar.mangaEntrys
      .filter()
      .inLibraryEqualTo(true)
      .sortByLastUpdatedDesc()
      .watch(fireImmediately: true);
});

// ── Filtered view ──────────────────────────────────────────────────────────────

final filteredLibraryProvider = Provider<AsyncValue<List<MangaEntry>>>((ref) {
  final library = ref.watch(libraryStreamProvider);
  final filter = ref.watch(shelfFilterProvider);
  final genre = ref.watch(libraryGenreProvider)?.trim().toLowerCase();
  final downloaded =
      ref.watch(downloadedMangaIdsProvider).valueOrNull ?? const <int>{};
  final sort = ref.watch(librarySortProvider);
  final ascending = ref.watch(librarySortAscendingProvider);

  return library.whenData((mangas) {
    final shelf = switch (filter) {
      ShelfFilter.all => mangas,
      ShelfFilter.reading =>
        mangas.where((m) => m.lastReadAt != null && !isFinished(m)).toList(),
      ShelfFilter.finished => mangas.where(isFinished).toList(),
      ShelfFilter.downloaded =>
        mangas.where((m) => downloaded.contains(m.id)).toList(),
      _ => mangas.where((m) => m.categories.contains(filter)).toList(),
    };
    if (genre == null || genre.isEmpty) return shelf;
    return shelf
        .where((m) => m.genres.any((g) => g.trim().toLowerCase() == genre))
        .toList();
  }).whenData((shelf) =>
      [...shelf]..sort((a, b) => compareLibrary(sort, ascending, a, b)));
});

// ── Continue reading (recently read, in-progress titles) ──────────────────────

final continueReadingProvider = Provider<List<MangaEntry>>((ref) {
  final library = ref.watch(libraryStreamProvider).valueOrNull ?? [];
  final reading = library.where((m) => m.lastReadAt != null).toList()
    ..sort((a, b) => b.lastReadAt!.compareTo(a.lastReadAt!));
  return reading.take(12).toList();
});

// ── Categories derived from library + custom list ──────────────────────────────

final libraryCategoriesProvider = Provider<List<String>>((ref) {
  final library = ref.watch(libraryStreamProvider).valueOrNull ?? [];
  final customCats = ref.watch(categoryNotifierProvider).valueOrNull ?? [];
  final fromManga = library.expand((m) => m.categories).toSet();
  final all = {...customCats, ...fromManga}.toList()..sort();
  return ['All', ...all];
});

// ── All genres across the library (for filter chip panel) ─────────────────────

final libraryGenresProvider = Provider<List<String>>((ref) {
  final library = ref.watch(libraryStreamProvider).valueOrNull ?? [];
  final byName = <String, String>{};
  for (final genre in library.expand((m) => m.genres)) {
    final name = genre.trim();
    if (name.isNotEmpty) byName.putIfAbsent(name.toLowerCase(), () => name);
  }
  final genres = byName.values.toList()
    ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
  return genres;
});

// ── Library notifier ──────────────────────────────────────────────────────────

class LibraryNotifier extends AsyncNotifier<void> {
  @override
  Future<void> build() async {}

  Future<void> addToLibrary(MangaEntry manga) async {
    final isar = ref.read(isarProvider);
    await isar.writeTxn(() async {
      manga
        ..inLibrary = true
        ..addedToLibrary = DateTime.now()
        ..libraryChangedAt = DateTime.now().millisecondsSinceEpoch;
      await isar.mangaEntrys.put(manga);
    });
    SyncService.changed();
  }

  Future<void> removeFromLibrary(int mangaId) async {
    final isar = ref.read(isarProvider);
    await isar.writeTxn(() async {
      final manga = await isar.mangaEntrys.get(mangaId);
      if (manga == null) return;
      manga
        ..inLibrary = false
        ..libraryChangedAt = DateTime.now().millisecondsSinceEpoch;
      await isar.mangaEntrys.put(manga);
    });
    SyncService.changed();
  }

  Future<void> updateCategories(int mangaId, List<String> categories) async {
    final isar = ref.read(isarProvider);
    await isar.writeTxn(() async {
      final manga = await isar.mangaEntrys.get(mangaId);
      if (manga == null) return;
      manga
        ..categories = categories
        ..categoriesChangedAt = DateTime.now().millisecondsSinceEpoch;
      await isar.mangaEntrys.put(manga);
    });
    SyncService.changed();
  }

  Future<void> markChapterRead({
    required int mangaId,
    required int chapterId,
    required int lastPage,
  }) async {
    final isar = ref.read(isarProvider);
    await isar.writeTxn(() async {
      final manga = await isar.mangaEntrys.get(mangaId);
      final chapter = await isar.chapterEntrys.get(chapterId);
      if (manga == null || chapter == null) return;
      if (!chapter.isRead) {
        final now = DateTime.now();
        chapter
          ..isRead = true
          ..readAt = now
          ..readChangedAt = now.millisecondsSinceEpoch
          ..lastPageRead = lastPage
          ..pageChangedAt = now.millisecondsSinceEpoch;
        await isar.chapterEntrys.put(chapter);

        final unread = await isar.chapterEntrys
            .filter()
            .mangaIdEqualTo(mangaId)
            .isReadEqualTo(false)
            .count();
        manga
          ..unreadCount = unread
          ..lastReadChapterId = chapter.sourceChapterId
          ..lastReadChapterNumber = chapter.number
          ..lastReadPage = lastPage
          ..lastReadAt = DateTime.now();

        await isar.mangaEntrys.put(manga);
      }
    });
    SyncService.changed(SyncChange.read);
    await deleteReadDownloads(isar, mangaId);
  }

  /// Marks every chapter of [mangaId] as read and zeroes the unread count.
  Future<void> markAllChaptersRead(int mangaId) async {
    final isar = ref.read(isarProvider);
    await isar.writeTxn(() async {
      final chapters =
          await isar.chapterEntrys.filter().mangaIdEqualTo(mangaId).findAll();
      final now = DateTime.now();
      for (final c in chapters) {
        if (!c.isRead) {
          c
            ..isRead = true
            ..readAt = now
            ..readChangedAt = now.millisecondsSinceEpoch;
          await isar.chapterEntrys.put(c);
        }
      }
      final manga = await isar.mangaEntrys.get(mangaId);
      final unread = await isar.chapterEntrys
          .filter()
          .mangaIdEqualTo(mangaId)
          .isReadEqualTo(false)
          .count();
      if (manga != null) {
        manga.unreadCount = unread;
        await isar.mangaEntrys.put(manga);
      }
    });
    SyncService.changed(SyncChange.read);
  }

  // Legacy alias kept for callers that use the old name.
  Future<void> updateCategory(int mangaId, List<String> categories) =>
      updateCategories(mangaId, categories);

  /// Sets [chapterIds] of [mangaId] read or unread in one transaction and
  /// recounts the title's unread total. Unread also resets page progress.
  Future<void> setChaptersRead(
    int mangaId,
    Iterable<int> chapterIds, {
    required bool read,
  }) async {
    final isar = ref.read(isarProvider);
    await isar.writeTxn(() async {
      final now = DateTime.now();
      for (final id in chapterIds) {
        final c = await isar.chapterEntrys.get(id);
        if (c == null || c.mangaId != mangaId || c.isRead == read) continue;
        c
          ..isRead = read
          ..readAt = read ? now : null
          ..readChangedAt = now.millisecondsSinceEpoch;
        if (!read && c.lastPageRead != 0) {
          c
            ..lastPageRead = 0
            ..pageChangedAt = now.millisecondsSinceEpoch;
        }
        await isar.chapterEntrys.put(c);
      }
      final manga = await isar.mangaEntrys.get(mangaId);
      if (manga == null) return;
      manga.unreadCount = await isar.chapterEntrys
          .filter()
          .mangaIdEqualTo(mangaId)
          .isReadEqualTo(false)
          .count();
      await isar.mangaEntrys.put(manga);
    });
    SyncService.changed(read ? SyncChange.read : SyncChange.normal);
  }

  Future<void> markChapterUnread(int mangaId, int chapterId) =>
      setChaptersRead(mangaId, [chapterId], read: false);

  /// Marks every chapter numbered below [chapterId]'s number as read.
  Future<void> markPreviousChaptersRead(int mangaId, int chapterId) async {
    final isar = ref.read(isarProvider);
    final number = (await isar.chapterEntrys.get(chapterId))?.number;
    if (number == null) return;
    final all =
        await isar.chapterEntrys.filter().mangaIdEqualTo(mangaId).findAll();
    final previous = [
      for (final c in all)
        if (c.number != null && c.number! < number) c.id,
    ];
    await setChaptersRead(mangaId, previous, read: true);
  }

  /// Mid-chapter progress. Leaves `isRead` alone — [markChapterRead] flips
  /// that when the last page is reached.
  Future<void> saveChapterProgress({
    required int mangaId,
    required int chapterId,
    required int page,
  }) async {
    final isar = ref.read(isarProvider);
    await isar.writeTxn(() async {
      final manga = await isar.mangaEntrys.get(mangaId);
      final chapter = await isar.chapterEntrys.get(chapterId);
      if (manga == null || chapter == null) return;
      chapter
        ..lastPageRead = page
        ..pageChangedAt = DateTime.now().millisecondsSinceEpoch;
      await isar.chapterEntrys.put(chapter);
      manga
        ..lastReadChapterId = chapter.sourceChapterId
        ..lastReadChapterNumber = chapter.number
        ..lastReadPage = page
        ..lastReadAt = DateTime.now();
      await isar.mangaEntrys.put(manga);
    });
    SyncService.changed(SyncChange.page);
  }
}

final libraryNotifierProvider =
    AsyncNotifierProvider<LibraryNotifier, void>(LibraryNotifier.new);

// ── Library sort / display (persisted) ────────────────────────────────────────

enum LibrarySort {
  alphabetical('Alphabetical'),
  lastRead('Last read'),
  lastUpdated('Last updated'),
  unreadCount('Unread count'),
  totalChapters('Total chapters'),
  dateAdded('Date added');

  const LibrarySort(this.label);
  final String label;

  /// Direction a freshly chosen sort starts in.
  bool get defaultAscending => this == LibrarySort.alphabetical;
}

final librarySortProvider = StateProvider<LibrarySort>((ref) {
  final prefs = ref.watch(sharedPreferencesProvider);
  // ignore: deprecated_member_use
  ref.listenSelf((_, next) => prefs.setInt('library.sort', next.index));
  return readEnumPref(
      prefs, 'library.sort', LibrarySort.values, LibrarySort.lastUpdated);
});

final librarySortAscendingProvider = StateProvider<bool>((ref) {
  final prefs = ref.watch(sharedPreferencesProvider);
  // ignore: deprecated_member_use
  ref.listenSelf((_, next) => prefs.setBool('library.sortAsc', next));
  return prefs.getBool('library.sortAsc') ?? false;
});

/// Orders [a] against [b] by [sort]; missing dates sort as oldest and ties
/// fall back to title so the order is deterministic.
int compareLibrary(LibrarySort sort, bool ascending, MangaEntry a, MangaEntry b) {
  int byDate(DateTime? x, DateTime? y) =>
      (x ?? DateTime(0)).compareTo(y ?? DateTime(0));
  int byTitle() => a.title.toLowerCase().compareTo(b.title.toLowerCase());
  final r = switch (sort) {
    LibrarySort.alphabetical => byTitle(),
    LibrarySort.lastRead => byDate(a.lastReadAt, b.lastReadAt),
    LibrarySort.lastUpdated => byDate(a.lastUpdated, b.lastUpdated),
    LibrarySort.unreadCount => a.unreadCount.compareTo(b.unreadCount),
    LibrarySort.totalChapters => a.chapterCount.compareTo(b.chapterCount),
    LibrarySort.dateAdded => byDate(a.addedToLibrary, b.addedToLibrary),
  };
  if (r != 0) return ascending ? r : -r;
  return sort == LibrarySort.alphabetical ? 0 : byTitle();
}

enum LibraryDisplay { grid, list }

final libraryDisplayProvider = StateProvider<LibraryDisplay>((ref) {
  final prefs = ref.watch(sharedPreferencesProvider);
  // ignore: deprecated_member_use
  ref.listenSelf((_, next) => prefs.setInt('library.display', next.index));
  return readEnumPref(
      prefs, 'library.display', LibraryDisplay.values, LibraryDisplay.grid);
});
