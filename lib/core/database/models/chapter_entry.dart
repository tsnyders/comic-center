import 'package:isar/isar.dart';

part 'chapter_entry.g.dart';

@Collection()
class ChapterEntry {
  Id id = Isar.autoIncrement;

  @Index()
  late int mangaId;

  late String sourceChapterId;
  late String title;

  double? number;
  double? volume;
  String? scanlator;
  String? language;

  @Index()
  bool isRead = false;

  @Index()
  bool isDownloaded = false;

  String? downloadPath;
  int pageCount = 0;
  int lastPageRead = 0;

  DateTime? uploadDate;
  DateTime? readAt;
  DateTime? downloadedAt;

  // Sync change times (ms since epoch, 0 = before sync existed) for the read
  // flag and lastPageRead. See docs/sync-format.md.
  int readChangedAt = 0;
  int pageChangedAt = 0;

  /// When this row was first inserted from a source fetch. Drives the
  /// Updates tab; null on rows created before the field existed.
  DateTime? dateFetched;
}
