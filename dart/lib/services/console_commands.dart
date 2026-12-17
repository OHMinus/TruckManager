import 'dart:convert';
import 'dart:developer' as developer;

import 'package:flutter/foundation.dart';

import 'console_commands_stub.dart'
    if (dart.library.js_interop) 'console_commands_web.dart' as platform;
import 'firestore_service.dart';

bool _registered = false;

/// コンソールおよび DevTools からキャッシュを強制リフレッシュ・参照するための特殊コマンドを登録する。
///
/// 二重登録を防ぐため、既に登録済みの場合は何も行わずに終了する。
void registerConsoleCommands() {
  if (_registered) return;
  _registered = true;

  // Dart DevTools / VM Service 拡張コマンド
  developer.registerExtension('ext.truckManager.forceRefreshCache',
      (method, parameters) async {
    try {
      final result = await FirestoreService().forceRefreshAllCache();
      debugPrint('🔄 [ConsoleCommand] キャッシュ強制リフレッシュ完了: $result');
      return developer.ServiceExtensionResponse.result(jsonEncode(result));
    } catch (e) {
      return developer.ServiceExtensionResponse.error(
        developer.ServiceExtensionResponse.extensionError,
        e.toString(),
      );
    }
  });

  developer.registerExtension('ext.truckManager.cacheStats',
      (method, parameters) async {
    final stats = FirestoreService.getCacheStats();
    return developer.ServiceExtensionResponse.result(jsonEncode(stats));
  });

  // Web ブラウザ DevTools コンソール向けコマンド
  platform.registerPlatformConsoleCommands();

  debugPrint(
    '💡 Cache console commands ready: '
    '${kIsWeb ? "truckManagerRefresh() / tmRefresh() / truckManagerCacheStats()" : "ext.truckManager.forceRefreshCache"}',
  );
}
