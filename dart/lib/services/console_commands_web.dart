import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:flutter/foundation.dart';

import 'firestore_service.dart';

/// Web ブラウザの DevTools コンソールから呼び出せるグローバル関数を登録する。
///
/// `truckManagerRefresh` / `tmRefresh`（キャッシュ強制リフレッシュ）と
/// `truckManagerCacheStats` / `tmCacheStats`（キャッシュ統計取得）を
/// `globalContext` に公開する。
void registerPlatformConsoleCommands() {
  final refreshFn = () {
    debugPrint('🔄 [ConsoleCommand] Firestore キャッシュの強制リフレッシュを開始します...');
    return FirestoreService().forceRefreshAllCache().then((result) {
      debugPrint(
        '✅ [ConsoleCommand] 強制リフレッシュ完了: ${jsonEncode(result)}',
      );
      return jsonEncode(result).toJS;
    }).catchError((Object e) {
      debugPrint('❌ [ConsoleCommand] 強制リフレッシュ失敗: $e');
      return jsonEncode({'error': e.toString()}).toJS;
    }).toJS;
  }.toJS;

  final statsFn = () {
    final stats = FirestoreService.getCacheStats();
    final encoded = jsonEncode(stats);
    debugPrint('📊 [ConsoleCommand] CacheStats: $encoded');
    return encoded.toJS;
  }.toJS;

  globalContext.setProperty('truckManagerRefresh'.toJS, refreshFn);
  globalContext.setProperty('tmRefresh'.toJS, refreshFn);
  globalContext.setProperty('truckManagerCacheStats'.toJS, statsFn);
  globalContext.setProperty('tmCacheStats'.toJS, statsFn);
}
