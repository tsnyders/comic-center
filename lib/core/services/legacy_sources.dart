import 'dart:convert';

/// Dart copy of the Mac's `LegacySources.swift` table (keep the two in step).
///
/// Titles imported through Tachiyomi extensions carry `tachiyomi:<number>`
/// source ids and Tachiyomi's site paths as ids. Sync maps these three sites to
/// their current source and id formats; everything else is left alone.
abstract final class LegacySource {
  static const allManga = 'tachiyomi:4709139914729853090';
  static const asuraScans = 'tachiyomi:6247824327199706550';
  static const mangaTaro = 'tachiyomi:8358097306709528603';
  static const ids = [allManga, asuraScans, mangaTaro];

  static final _allMangaManga = RegExp(r'^/manga/([A-Za-z0-9]+)(?:/|$)');
  static final _asuraManga = RegExp(r'^/series/([A-Za-z0-9_-]+)/?$');
  static final _allMangaChapter = RegExp(
      r'^/(?:read|manga)/([A-Za-z0-9]+)/(?:[^/]+/)?chapter-([0-9]+(?:\.[0-9]+)?)-sub$');
  static final _asuraChapter =
      RegExp(r'^/series/([A-Za-z0-9_-]+)/chapter/([0-9]+(?:\.[0-9]+)?)/?$');
  static final _mangaTaroChapter = RegExp(r'^/read/[^/]+/ch[^/]*-([0-9]+)/?$');

  /// The current source, manga id and URL for a legacy title, or null when
  /// the source or id is not one we map.
  static ({String sourceId, String mangaId, String url})? manga(
      String sourceId, String mangaId) {
    switch (sourceId) {
      case allManga:
        final id = _allMangaManga.firstMatch(mangaId)?.group(1);
        if (id == null) return null;
        return (
          sourceId: 'all_manga_en',
          mangaId: id,
          url: 'https://allmanga.to/manga/$id'
        );
      case asuraScans:
        final slug = _asuraManga.firstMatch(mangaId)?.group(1);
        if (slug == null) return null;
        return (
          sourceId: 'asurascans_en',
          mangaId: slug,
          url: 'https://asurascans.com/comics/$slug'
        );
      case mangaTaro:
        // {"id":"156247","slug":"blame"}; slugs may be percent-encoded.
        Object? json;
        try {
          json = jsonDecode(mangaId);
        } on FormatException {
          return null;
        }
        final raw = json is Map ? json['slug'] : null;
        if (raw is! String || raw.isEmpty) return null;
        String slug;
        try {
          slug = Uri.decodeComponent(raw);
        } on ArgumentError {
          slug = raw;
        }
        if (slug.contains('/')) return null;
        return (
          sourceId: 'mangataro_en',
          mangaId: slug,
          url: Uri.https('mangataro.org', '/manga/$slug').toString()
        );
    }
    return null;
  }

  /// The current id for a legacy chapter id, or null when it has no known shape.
  static String? chapterId(String sourceId, String chapterId) {
    switch (sourceId) {
      case allManga:
        final m = _allMangaChapter.firstMatch(chapterId);
        return m == null ? null : '${m.group(1)}|${m.group(2)}';
      case asuraScans:
        final m = _asuraChapter.firstMatch(chapterId);
        if (m == null) return null;
        final number = m.group(2)!;
        return number.contains('.')
            ? '${m.group(1)}::::$number'
            : '${m.group(1)}::$number::$number';
      case mangaTaro:
        return _mangaTaroChapter.firstMatch(chapterId)?.group(1);
    }
    return null;
  }

  /// Maps a legacy composite `source::manga` key to the current one.
  /// Returns null when [sourceKey] is not a mapped legacy key.
  static ({String key, String sourceId, String mangaId, String url})? key(
      String sourceKey) {
    final i = sourceKey.indexOf('::');
    if (i < 0) return null;
    final m = manga(sourceKey.substring(0, i), sourceKey.substring(i + 2));
    if (m == null) return null;
    return (
      key: '${m.sourceId}::${m.mangaId}',
      sourceId: m.sourceId,
      mangaId: m.mangaId,
      url: m.url
    );
  }
}
