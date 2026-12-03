/// The installed app's version as the build set it (`--build-name` and
/// `--build-number`: a release's tag and commit count), from the Android
/// side; null where there is none (tests, other platforms).
library;

import 'package:flutter/services.dart';

class AppVersion {
  AppVersion._();

  static const _channel = MethodChannel('dev.artiz.az_budget/app');
  static Future<String?>? _cached;

  /// "1.1.8 (412)", read once.
  static Future<String?> load() => _cached ??= _load();

  /// Forget the cached value (tests).
  static void reset() => _cached = null;

  static Future<String?> _load() async {
    try {
      final m = await _channel.invokeMapMethod<String, Object?>('version');
      return format(m?['name'] as String?, m?['code'] as String?);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  static String? format(String? name, String? code) {
    final n = name?.trim() ?? '';
    final c = code?.trim() ?? '';
    if (n.isEmpty) return null;
    return c.isEmpty || c == '0' ? n : '$n ($c)';
  }
}
