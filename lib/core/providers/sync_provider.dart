import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/sync_service.dart';
import 'database_provider.dart';
import 'library_provider.dart';

/// Starts reading sync for the app's lifetime (watched from YomiApp).
final syncServiceProvider = Provider<SyncService>((ref) {
  final service = SyncService(
    isar: ref.watch(isarProvider),
    loadCategories: CategoryStore.load,
    saveCategories: (names) async {
      await CategoryStore.save(names);
      ref.invalidate(categoryNotifierProvider);
    },
  )..start();
  ref.onDispose(service.dispose);
  return service;
});
