import 'dart:io';

import 'package:comic_center/core/database/models/source_entry.dart';
import 'package:comic_center/core/extensions/extension_factory.dart';
import 'package:comic_center/core/services/extension_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:isar/isar.dart';

import '../../support/local_isar.dart';

void main() {
  late Directory dir;
  late Isar isar;

  setUpAll(initializeLocalIsar);
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('yomi_ext_manager_');
    isar = await Isar.open([SourceEntrySchema],
        directory: dir.path, name: 'ext', inspector: false);
  });
  tearDown(() async {
    await isar.close(deleteFromDisk: true);
    await dir.delete(recursive: true);
  });

  test('hidden dead sources are not loaded or installed, but keep their code',
      () async {
    await isar.writeTxn(() async {
      for (final id in ['mangadex_en_v5', ...ExtensionFactory.hiddenSourceIds]) {
        await isar.sourceEntrys.put(SourceEntry()
          ..sourceId = id
          ..name = id
          ..baseUrl = ''
          ..language = 'en'
          ..version = '1');
      }
    });

    final loaded = await ExtensionManager.loadInstalled(isar);
    expect(loaded.map((s) => s.id), ['mangadex_en_v5']);
    // The install rows stay, so the sources come back if un-hidden.
    expect(await isar.sourceEntrys.count(), 4);

    for (final id in ExtensionFactory.hiddenSourceIds) {
      expect(ExtensionFactory.create(id), isNotNull);
      expect(
          await ExtensionManager.install(isar,
              sourceId: id, name: id, version: '1', language: 'en'),
          isNull);
    }
  });
}
