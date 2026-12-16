import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:flutter/foundation.dart';

import 'firestore_service.dart';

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
