import 'dart:convert';

import 'package:dart/services/firestore_service.dart';
import 'package:dart/services/local_cache_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared/capsules.dart' as model;

class _InMemoryLocalStorageBackend implements LocalCacheStorageBackend {
  final Map<String, String> store = {};
  bool throwOnSet = false;

  /// このインメモリバックエンドが利用可能かどうかを返す。
  ///
  /// 戻り値: 常に `true`。
  @override
  bool get isSupported => true;

  /// 指定されたキーに対応する保存済み文字列を取得する。
  ///
  /// - [key]: 取得対象のストレージキー。
  /// 戻り値: 値が存在する場合はその文字列、存在しない場合は `null`。
  @override
  String? getItem(String key) => store[key];

  /// 指定されたキーに文字列値を保存する。
  ///
  /// - [key]: 保存先のストレージキー。
  /// - [value]: 保存する文字列値。
  /// 戻り値: 保存に成功した場合は `true`。
  /// 例外: [throwOnSet] が `true` の場合に容量超過を模擬した [Exception] をスローする。
  @override
  bool setItem(String key, String value) {
    if (throwOnSet) {
      throw Exception('QuotaExceededError');
    }
    store[key] = value;
    return true;
  }

  /// 指定されたキーのデータをストレージから削除する。
  ///
  /// - [key]: 削除対象のストレージキー。
  @override
  void removeItem(String key) {
    store.remove(key);
  }
}

/// テスト用のサンプル [OrderRecord] を生成する。
///
/// - [id]: ドキュメントID。
/// - [capsuleType]: カプセル種別（`'truck'` または `'invoice'`）。
/// - [extraRaw]: 生データマップに追加する任意フィールド。
/// 戻り値: サンプルデータを持つ [OrderRecord]。
OrderRecord _sampleOrder({
  required String id,
  String capsuleType = 'truck',
  Map<String, dynamic> extraRaw = const {},
}) {
  final raw = <String, dynamic>{
    'id': id,
    'date': '2026-12-10',
    'objectName': 'テスト行事',
    'price': '25000',
    'reserver': '山田太郎',
    'capsuleType': capsuleType,
    'state': 'unpaid',
    'lastUpdated': DateTime.now().subtract(const Duration(hours: 2)).toIso8601String(),
    ...extraRaw,
  };
  return OrderRecord(
    id: id,
    capsule: model.OrderCapsule.fromJson(raw),
    raw: raw,
    collection: capsuleType == 'invoice'
        ? FirestoreService.invoicesCollection
        : FirestoreService.ordersCollection,
  );
}

/// ローカルキャッシュ永続化と復元・無効化処理の単体テストを実行する。
void main() {
  late _InMemoryLocalStorageBackend backend;

  setUp(() {
    backend = _InMemoryLocalStorageBackend();
    LocalCacheStorage.setBackendForTest(backend);
    FirestoreService.clearAllCache();
    FirestoreService.resetInMemoryCacheForTest();
  });

  tearDown(() {
    FirestoreService.clearAllCache();
    FirestoreService.resetInMemoryCacheForTest();
    LocalCacheStorage.resetBackendForTest();
  });

  test('orders and invoices persist to localStorage and hydrate after reload', () {
    final order = _sampleOrder(
      id: 'ord-1',
      extraRaw: {
        'invoiceImageBase64': 'VERY_LARGE_BASE64_DATA',
        'receiptImageBase64': 'VERY_LARGE_RECEIPT_DATA',
      },
    );
    final invoice = _sampleOrder(id: 'inv-1', capsuleType: 'invoice');

    FirestoreService.seedCollectionCacheForTest(
      FirestoreService.ordersCollection,
      [order],
    );
    FirestoreService.seedCollectionCacheForTest(
      FirestoreService.invoicesCollection,
      [invoice],
    );

    // Base64 フィールドが localStorage に含まれていないことを検証
    final persistedOrdersJson = backend.store['tm_cache_v1_orders']!;
    expect(persistedOrdersJson, isNot(contains('invoiceImageBase64')));
    expect(persistedOrdersJson, isNot(contains('receiptImageBase64')));
    expect(persistedOrdersJson, isNot(contains('VERY_LARGE_BASE64_DATA')));

    // リロード再現（インメモリのみ消去）
    FirestoreService.resetInMemoryCacheForTest();

    final stats = FirestoreService.getCacheStats();
    expect(stats['localStorageSupported'], isTrue);
    expect(stats['ordersCount'], 1);
    expect(stats['ordersValid'], isTrue);
    expect(stats['invoicesCount'], 1);
    expect(stats['invoicesValid'], isTrue);
    expect(stats['ordersStorageBytes'], greaterThan(0));
    expect(stats['invoicesStorageBytes'], greaterThan(0));
  });

  test('payment caches persist to localStorage and hydrate after reload', () {
    final nowIso = DateTime.now().subtract(const Duration(hours: 1)).toIso8601String();
    FirestoreService.seedPaymentCacheForTest(
      matched: true,
      records: [
        {'id': 'pm-1', 'depositDate': '2026-12-10', 'amount': 25000, 'matchedAt': nowIso},
      ],
    );
    FirestoreService.seedPaymentCacheForTest(
      matched: false,
      records: [
        {'id': 'pu-1', 'depositDate': '2026-12-11', 'amount': 12000, 'createdAt': nowIso},
      ],
    );

    FirestoreService.resetInMemoryCacheForTest();

    final stats = FirestoreService.getCacheStats();
    expect(stats['paymentMatchedCount'], 1);
    expect(stats['paymentMatchedValid'], isTrue);
    expect(stats['paymentUnmatchedCount'], 1);
    expect(stats['paymentUnmatchedValid'], isTrue);
  });

  test('invalidateOrdersCache and invalidatePaymentCache clear localStorage', () {
    FirestoreService.seedCollectionCacheForTest(
      FirestoreService.ordersCollection,
      [_sampleOrder(id: 'ord-1')],
    );
    FirestoreService.seedPaymentCacheForTest(
      matched: true,
      records: [
        {'id': 'pm-1', 'depositDate': '2026-12-10'},
      ],
    );

    expect(backend.store.containsKey('tm_cache_v1_orders'), isTrue);
    expect(backend.store.containsKey('tm_cache_v1_payment_matched'), isTrue);

    FirestoreService.invalidateOrdersCache(['ord-1']);
    expect(backend.store.containsKey('tm_cache_v1_orders'), isFalse);
    expect(backend.store.containsKey('tm_cache_v1_invoices'), isFalse);

    FirestoreService.invalidatePaymentCache();
    expect(backend.store.containsKey('tm_cache_v1_payment_matched'), isFalse);
    expect(backend.store.containsKey('tm_cache_v1_payment_unmatched'), isFalse);
  });

  test('corrupted or outdated localStorage payload is safely removed', () {
    backend.store['tm_cache_v1_orders'] = '{invalid json';
    backend.store['tm_cache_v1_invoices'] = jsonEncode({
      'v': 999,
      'fetchedAt': DateTime.now().toIso8601String(),
      'items': [],
    });

    final stats = FirestoreService.getCacheStats();
    expect(stats['ordersCount'], 0);
    expect(stats['invoicesCount'], 0);
    expect(backend.store.containsKey('tm_cache_v1_orders'), isFalse);
    expect(backend.store.containsKey('tm_cache_v1_invoices'), isFalse);
  });

  test('quota exceeded error on localStorage does not break in-memory cache', () {
    backend.throwOnSet = true;

    FirestoreService.seedCollectionCacheForTest(
      FirestoreService.ordersCollection,
      [_sampleOrder(id: 'ord-1')],
    );

    final stats = FirestoreService.getCacheStats();
    expect(stats['ordersCount'], 1);
    expect(stats['ordersValid'], isTrue);
    expect(stats['ordersStorageBytes'], 0);
  });
}
