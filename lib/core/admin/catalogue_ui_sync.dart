import 'package:supabase_flutter/supabase_flutter.dart';

import 'catalogue_ui_config.dart';

/// Refresh only the existing catalogue presentation flags, never admin data.
class CatalogueUiSync {
  static DateTime? _checkedAt;
  static bool _fetching = false;

  static Future<void> refresh({bool force = false}) async {
    if (_fetching) return;
    final now = DateTime.now();
    if (!force && _checkedAt != null &&
        now.difference(_checkedAt!) < const Duration(minutes: 1)) return;
    _fetching = true;
    try {
      final row = await Supabase.instance.client
          .from('animeplex_update_config')
          .select('catalogue_ui')
          .eq('id', true)
          .maybeSingle()
          .timeout(const Duration(seconds: 8));
      if (row != null) {
        CatalogueUiConfig.apply(row['catalogue_ui']);
        _checkedAt = DateTime.now();
      }
    } catch (_) {
      // Offline or unavailable: retain the last validated presentation flags.
    } finally {
      _fetching = false;
    }
  }
}
