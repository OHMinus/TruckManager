import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:shared/capsules.dart';
import 'package:firebase_core/firebase_core.dart';

import 'local_cache_storage.dart';

class OrderRecord {
  final String id;
  final OrderCapsule capsule;
  final Map<String, dynamic> raw;
  final String collection;

  OrderRecord({
    required this.id,
    required this.capsule,
    required this.raw,
    String? collection,
  }) : collection = collection ??
            (capsule.isInvoice
                ? FirestoreService.invoicesCollection
                : FirestoreService.ordersCollection);
}

class TruckOrderCandidate {
  final OrderRecord record;
  final int dayDiff;
  final bool isWithinRentalPeriod;

  const TruckOrderCandidate({
    required this.record,
    required this.dayDiff,
    this.isWithinRentalPeriod = false,
  });
}

class DuplicateOrderCandidate {
  final OrderRecord record;
  final int score;
  final List<String> matchReasons;

  const DuplicateOrderCandidate({
    required this.record,
    required this.score,
    required this.matchReasons,
  });
}

class _ParsedDateTime {
  final int year;
  final int month;
  final int day;
  final bool hasTime;
  final int hour;
  final int minute;
  final int second;
  final bool isUtc;

  const _ParsedDateTime({
    required this.year,
    required this.month,
    required this.day,
    required this.hasTime,
    this.hour = 0,
    this.minute = 0,
    this.second = 0,
    this.isUtc = false,
  });

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is _ParsedDateTime &&
            other.year == year &&
            other.month == month &&
            other.day == day &&
            other.hasTime == hasTime &&
            other.hour == hour &&
            other.minute == minute &&
            other.second == second &&
            other.isUtc == isUtc);
  }

  @override
  int get hashCode => Object.hash(
        year,
        month,
        day,
        hasTime,
        hour,
        minute,
        second,
        isUtc,
      );
}

class FirestoreService {
  static const String ordersCollection = 'orders';
  static const String invoicesCollection = 'invoices';
  static const Duration _minDynamicTtl = Duration(minutes: 1);
  static const Duration _maxDynamicTtl = Duration(days: 7);
  static const Duration _fallbackTtl = Duration(minutes: 5);

  static const int _localStorageCacheVersion = 1;
  static const String _ordersStorageKey = 'tm_cache_v1_orders';
  static const String _invoicesStorageKey = 'tm_cache_v1_invoices';
  static const String _paymentMatchedStorageKey = 'tm_cache_v1_payment_matched';
  static const String _paymentUnmatchedStorageKey =
      'tm_cache_v1_payment_unmatched';
  static const Set<String> _excludedStorageFields = {
    'invoiceImageBase64',
    'receiptImageBase64',
  };

  static bool _ordersHydrated = false;
  static bool _invoicesHydrated = false;
  static bool _paymentMatchedHydrated = false;
  static bool _paymentUnmatchedHydrated = false;

  static final Map<String, OrderRecord> _ordersCache = {};
  static final Map<String, OrderRecord> _invoicesCache = {};
  static DateTime? _ordersCacheFetchedAt;
  static DateTime? _invoicesCacheFetchedAt;
  static DateTime? _ordersLatestUpdatedAt;
  static DateTime? _invoicesLatestUpdatedAt;
  static Future<void>? _ordersFetchFuture;
  static Future<void>? _invoicesFetchFuture;

  static final Map<String, ({OrderRecord record, DateTime fetchedAt})>
      _singleOrderCache = {};

  static List<Map<String, dynamic>>? _paymentMatchedCache;
  static DateTime? _paymentMatchedFetchedAt;
  static DateTime? _paymentMatchedLatestUpdatedAt;
  static Future<void>? _paymentMatchedFetchFuture;

  static List<Map<String, dynamic>>? _paymentUnmatchedCache;
  static DateTime? _paymentUnmatchedFetchedAt;
  static DateTime? _paymentUnmatchedLatestUpdatedAt;
  static Future<void>? _paymentUnmatchedFetchFuture;

  final FirebaseFirestore _firestore = FirebaseFirestore.instanceFor(
    app: Firebase.app(),
    databaseId: 'truck',
  );

  static DateTime? _extractRecordUpdatedAt(Map<String, dynamic> data) {
    const keys = [
      'lastUpdated',
      'updatedAt',
      'matchedAt',
      'createdAt',
      'paidAt',
      'depositDate',
      'date',
    ];
    for (final key in keys) {
      final raw = data[key];
      if (raw == null) continue;
      if (raw is Timestamp) return raw.toDate();
      if (raw is DateTime) return raw;
      final parsed = parseFlexibleDate(raw.toString()) ??
          DateTime.tryParse(raw.toString().trim());
      if (parsed != null) return parsed;
    }
    return null;
  }

  static DateTime? _maxDateTime(DateTime? current, DateTime? candidate) {
    if (candidate == null) return current;
    if (current == null || candidate.isAfter(current)) return candidate;
    return current;
  }

  /// 最終更新日から閲覧日までの長さを基準に動的 TTL を算出する
  static Duration computeDynamicTtl(
    DateTime? latestUpdatedAt, {
    DateTime? now,
  }) {
    if (latestUpdatedAt == null) return _fallbackTtl;
    final current = now ?? DateTime.now();
    final age = current.difference(latestUpdatedAt);
    if (age <= _minDynamicTtl) return _minDynamicTtl;
    if (age >= _maxDynamicTtl) return _maxDynamicTtl;
    return age;
  }

  static bool _isCacheValid(DateTime? fetchedAt, DateTime? latestUpdatedAt) {
    if (fetchedAt == null) return false;
    final now = DateTime.now();
    final ttl = computeDynamicTtl(latestUpdatedAt, now: now);
    return now.difference(fetchedAt) < ttl;
  }

  static dynamic _sanitizeForLocalStorage(dynamic value) {
    if (value == null || value is num || value is bool || value is String) {
      return value;
    }
    if (value is Timestamp) {
      return value.toDate().toIso8601String();
    }
    if (value is DateTime) {
      return value.toIso8601String();
    }
    if (value is List) {
      return value.map(_sanitizeForLocalStorage).toList();
    }
    if (value is Map) {
      final result = <String, dynamic>{};
      value.forEach((k, v) {
        final key = k.toString();
        if (_excludedStorageFields.contains(key)) return;
        result[key] = _sanitizeForLocalStorage(v);
      });
      return result;
    }
    return value.toString();
  }

  static void _persistCollectionCache(String collection) {
    if (!LocalCacheStorage.isSupported) return;
    final isInvoices = collection == invoicesCollection;
    final key = isInvoices ? _invoicesStorageKey : _ordersStorageKey;
    final map = isInvoices ? _invoicesCache : _ordersCache;
    final fetchedAt =
        isInvoices ? _invoicesCacheFetchedAt : _ordersCacheFetchedAt;
    final latestUpdatedAt =
        isInvoices ? _invoicesLatestUpdatedAt : _ordersLatestUpdatedAt;

    if (fetchedAt == null) {
      LocalCacheStorage.removeItem(key);
      return;
    }

    try {
      final payload = <String, dynamic>{
        'v': _localStorageCacheVersion,
        'fetchedAt': fetchedAt.toIso8601String(),
        'latestUpdatedAt': latestUpdatedAt?.toIso8601String(),
        'items': map.values
            .map((r) => {
                  'id': r.id,
                  'raw': _sanitizeForLocalStorage(r.raw),
                })
            .toList(),
      };
      LocalCacheStorage.setItem(key, jsonEncode(payload));
    } catch (_) {
      // 容量超過やシリアライズ失敗時はインメモリキャッシュのみで継続する
    }
  }

  static void _hydrateCollectionCache(String collection) {
    final isInvoices = collection == invoicesCollection;
    if (isInvoices ? _invoicesHydrated : _ordersHydrated) return;
    if (isInvoices) {
      _invoicesHydrated = true;
    } else {
      _ordersHydrated = true;
    }
    if (!LocalCacheStorage.isSupported) return;

    final key = isInvoices ? _invoicesStorageKey : _ordersStorageKey;
    final rawJson = LocalCacheStorage.getItem(key);
    if (rawJson == null || rawJson.isEmpty) return;

    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is! Map<String, dynamic> ||
          decoded['v'] != _localStorageCacheVersion) {
        LocalCacheStorage.removeItem(key);
        return;
      }
      final fetchedAt =
          DateTime.tryParse(decoded['fetchedAt']?.toString() ?? '');
      final latestUpdatedAt =
          DateTime.tryParse(decoded['latestUpdatedAt']?.toString() ?? '');
      final items = decoded['items'];
      if (fetchedAt == null || items is! List) {
        LocalCacheStorage.removeItem(key);
        return;
      }

      final targetMap = isInvoices ? _invoicesCache : _ordersCache;
      if (targetMap.isNotEmpty) return;

      DateTime? maxUpdated = latestUpdatedAt;
      for (final entry in items) {
        if (entry is! Map) continue;
        final id = entry['id']?.toString() ?? '';
        final rawData = entry['raw'];
        if (id.isEmpty || rawData is! Map) continue;
        final record = _buildOrderRecord(
          id,
          Map<String, dynamic>.from(rawData),
          collection,
        );
        targetMap[id] = record;
        _singleOrderCache[id] = (record: record, fetchedAt: fetchedAt);
        maxUpdated = _maxDateTime(
          maxUpdated,
          _extractRecordUpdatedAt(record.raw),
        );
      }

      if (isInvoices) {
        _invoicesCacheFetchedAt = fetchedAt;
        _invoicesLatestUpdatedAt = maxUpdated;
      } else {
        _ordersCacheFetchedAt = fetchedAt;
        _ordersLatestUpdatedAt = maxUpdated;
      }
    } catch (_) {
      LocalCacheStorage.removeItem(key);
    }
  }

  static void _persistPaymentCache({required bool matched}) {
    if (!LocalCacheStorage.isSupported) return;
    final key = matched ? _paymentMatchedStorageKey : _paymentUnmatchedStorageKey;
    final list = matched ? _paymentMatchedCache : _paymentUnmatchedCache;
    final fetchedAt =
        matched ? _paymentMatchedFetchedAt : _paymentUnmatchedFetchedAt;
    final latestUpdatedAt = matched
        ? _paymentMatchedLatestUpdatedAt
        : _paymentUnmatchedLatestUpdatedAt;

    if (list == null || fetchedAt == null) {
      LocalCacheStorage.removeItem(key);
      return;
    }

    try {
      final payload = <String, dynamic>{
        'v': _localStorageCacheVersion,
        'fetchedAt': fetchedAt.toIso8601String(),
        'latestUpdatedAt': latestUpdatedAt?.toIso8601String(),
        'items': list.map(_sanitizeForLocalStorage).toList(),
      };
      LocalCacheStorage.setItem(key, jsonEncode(payload));
    } catch (_) {
      // 容量超過時はインメモリキャッシュのみで継続する
    }
  }

  static void _hydratePaymentCache({required bool matched}) {
    if (matched ? _paymentMatchedHydrated : _paymentUnmatchedHydrated) return;
    if (matched) {
      _paymentMatchedHydrated = true;
    } else {
      _paymentUnmatchedHydrated = true;
    }
    if (!LocalCacheStorage.isSupported) return;

    final key = matched ? _paymentMatchedStorageKey : _paymentUnmatchedStorageKey;
    final rawJson = LocalCacheStorage.getItem(key);
    if (rawJson == null || rawJson.isEmpty) return;

    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is! Map<String, dynamic> ||
          decoded['v'] != _localStorageCacheVersion) {
        LocalCacheStorage.removeItem(key);
        return;
      }
      final fetchedAt =
          DateTime.tryParse(decoded['fetchedAt']?.toString() ?? '');
      final latestUpdatedAt =
          DateTime.tryParse(decoded['latestUpdatedAt']?.toString() ?? '');
      final items = decoded['items'];
      if (fetchedAt == null || items is! List) {
        LocalCacheStorage.removeItem(key);
        return;
      }

      if ((matched ? _paymentMatchedCache : _paymentUnmatchedCache) != null) {
        return;
      }

      final list = <Map<String, dynamic>>[];
      DateTime? maxUpdated = latestUpdatedAt;
      for (final item in items) {
        if (item is! Map) continue;
        final map = Map<String, dynamic>.from(item);
        list.add(map);
        maxUpdated = _maxDateTime(maxUpdated, _extractRecordUpdatedAt(map));
      }

      if (matched) {
        _paymentMatchedCache = list;
        _paymentMatchedFetchedAt = fetchedAt;
        _paymentMatchedLatestUpdatedAt = maxUpdated;
      } else {
        _paymentUnmatchedCache = list;
        _paymentUnmatchedFetchedAt = fetchedAt;
        _paymentUnmatchedLatestUpdatedAt = maxUpdated;
      }
    } catch (_) {
      LocalCacheStorage.removeItem(key);
    }
  }

  /// localStorage から全キャッシュをインメモリへ復元する
  static void hydrateAllCachesFromLocalStorage() {
    _hydrateCollectionCache(ordersCollection);
    _hydrateCollectionCache(invoicesCollection);
    _hydratePaymentCache(matched: true);
    _hydratePaymentCache(matched: false);
  }

  /// テスト用：インメモリ状態のみ破棄して「ブラウザリロード直後」を再現する
  static void resetInMemoryCacheForTest() {
    _ordersCache.clear();
    _invoicesCache.clear();
    _ordersCacheFetchedAt = null;
    _invoicesCacheFetchedAt = null;
    _ordersLatestUpdatedAt = null;
    _invoicesLatestUpdatedAt = null;
    _singleOrderCache.clear();
    _paymentMatchedCache = null;
    _paymentMatchedFetchedAt = null;
    _paymentMatchedLatestUpdatedAt = null;
    _paymentUnmatchedCache = null;
    _paymentUnmatchedFetchedAt = null;
    _paymentUnmatchedLatestUpdatedAt = null;
    _ordersHydrated = false;
    _invoicesHydrated = false;
    _paymentMatchedHydrated = false;
    _paymentUnmatchedHydrated = false;
  }

  /// テスト用：コレクションキャッシュへ直接投入し localStorage へ永続化する
  static void seedCollectionCacheForTest(
    String collection,
    List<OrderRecord> records, {
    DateTime? fetchedAt,
  }) {
    final isInvoices = collection == invoicesCollection;
    final targetMap = isInvoices ? _invoicesCache : _ordersCache;
    targetMap.clear();
    final now = fetchedAt ?? DateTime.now();
    DateTime? maxUpdated;
    for (final record in records) {
      targetMap[record.id] = record;
      _singleOrderCache[record.id] = (record: record, fetchedAt: now);
      maxUpdated = _maxDateTime(
        maxUpdated,
        _extractRecordUpdatedAt(record.raw),
      );
    }
    if (isInvoices) {
      _invoicesCacheFetchedAt = now;
      _invoicesLatestUpdatedAt = maxUpdated;
      _invoicesHydrated = true;
    } else {
      _ordersCacheFetchedAt = now;
      _ordersLatestUpdatedAt = maxUpdated;
      _ordersHydrated = true;
    }
    _persistCollectionCache(collection);
  }

  /// テスト用：入金キャッシュへ直接投入し localStorage へ永続化する
  static void seedPaymentCacheForTest({
    required bool matched,
    required List<Map<String, dynamic>> records,
    DateTime? fetchedAt,
  }) {
    final now = fetchedAt ?? DateTime.now();
    DateTime? maxUpdated;
    for (final r in records) {
      maxUpdated = _maxDateTime(maxUpdated, _extractRecordUpdatedAt(r));
    }
    if (matched) {
      _paymentMatchedCache = List<Map<String, dynamic>>.from(records);
      _paymentMatchedFetchedAt = now;
      _paymentMatchedLatestUpdatedAt = maxUpdated;
      _paymentMatchedHydrated = true;
    } else {
      _paymentUnmatchedCache = List<Map<String, dynamic>>.from(records);
      _paymentUnmatchedFetchedAt = now;
      _paymentUnmatchedLatestUpdatedAt = maxUpdated;
      _paymentUnmatchedHydrated = true;
    }
    _persistPaymentCache(matched: matched);
  }

  static void invalidateOrdersCache([Iterable<String>? ids]) {
    LocalCacheStorage.removeItem(_ordersStorageKey);
    LocalCacheStorage.removeItem(_invoicesStorageKey);
    _ordersHydrated = true;
    _invoicesHydrated = true;
    if (ids == null) {
      _ordersCache.clear();
      _invoicesCache.clear();
      _ordersCacheFetchedAt = null;
      _invoicesCacheFetchedAt = null;
      _ordersLatestUpdatedAt = null;
      _invoicesLatestUpdatedAt = null;
      _singleOrderCache.clear();
      return;
    }
    final targetIds = ids.where((id) => id.isNotEmpty).toSet();
    if (targetIds.isEmpty) return;
    for (final id in targetIds) {
      _ordersCache.remove(id);
      _invoicesCache.remove(id);
      _singleOrderCache.remove(id);
    }
    _ordersCacheFetchedAt = null;
    _invoicesCacheFetchedAt = null;
  }

  static void invalidatePaymentCache() {
    LocalCacheStorage.removeItem(_paymentMatchedStorageKey);
    LocalCacheStorage.removeItem(_paymentUnmatchedStorageKey);
    _paymentMatchedHydrated = true;
    _paymentUnmatchedHydrated = true;
    _paymentMatchedCache = null;
    _paymentMatchedFetchedAt = null;
    _paymentMatchedLatestUpdatedAt = null;
    _paymentUnmatchedCache = null;
    _paymentUnmatchedFetchedAt = null;
    _paymentUnmatchedLatestUpdatedAt = null;
  }

  static void clearAllCache() {
    invalidateOrdersCache();
    invalidatePaymentCache();
  }

  static Map<String, dynamic> getCacheStats() {
    hydrateAllCachesFromLocalStorage();
    final now = DateTime.now();
    return {
      'localStorageSupported': LocalCacheStorage.isSupported,
      'ordersStorageBytes':
          LocalCacheStorage.getItem(_ordersStorageKey)?.length ?? 0,
      'invoicesStorageBytes':
          LocalCacheStorage.getItem(_invoicesStorageKey)?.length ?? 0,
      'paymentMatchedStorageBytes':
          LocalCacheStorage.getItem(_paymentMatchedStorageKey)?.length ?? 0,
      'paymentUnmatchedStorageBytes':
          LocalCacheStorage.getItem(_paymentUnmatchedStorageKey)?.length ?? 0,
      'ordersCount': _ordersCache.length,
      'ordersFetchedAt': _ordersCacheFetchedAt?.toIso8601String(),
      'ordersLatestUpdatedAt': _ordersLatestUpdatedAt?.toIso8601String(),
      'ordersTtlMinutes':
          computeDynamicTtl(_ordersLatestUpdatedAt, now: now).inMinutes,
      'ordersValid':
          _isCacheValid(_ordersCacheFetchedAt, _ordersLatestUpdatedAt),
      'invoicesCount': _invoicesCache.length,
      'invoicesFetchedAt': _invoicesCacheFetchedAt?.toIso8601String(),
      'invoicesLatestUpdatedAt': _invoicesLatestUpdatedAt?.toIso8601String(),
      'invoicesTtlMinutes':
          computeDynamicTtl(_invoicesLatestUpdatedAt, now: now).inMinutes,
      'invoicesValid':
          _isCacheValid(_invoicesCacheFetchedAt, _invoicesLatestUpdatedAt),
      'singleCacheCount': _singleOrderCache.length,
      'paymentMatchedCount': _paymentMatchedCache?.length ?? 0,
      'paymentMatchedValid':
          _isCacheValid(_paymentMatchedFetchedAt, _paymentMatchedLatestUpdatedAt),
      'paymentUnmatchedCount': _paymentUnmatchedCache?.length ?? 0,
      'paymentUnmatchedValid': _isCacheValid(
          _paymentUnmatchedFetchedAt, _paymentUnmatchedLatestUpdatedAt),
    };
  }

  /// コンソールコマンド等から全キャッシュを破棄してサーバーから強制再取得する
  Future<Map<String, dynamic>> forceRefreshAllCache() async {
    final sw = Stopwatch()..start();
    clearAllCache();
    await Future.wait([
      _ensureCollectionCache(ordersCollection, forceRefresh: true),
      _ensureCollectionCache(invoicesCollection, forceRefresh: true),
      getPaymentMatchedRecords(forceRefresh: true),
      getPaymentUnmatchedRecords(forceRefresh: true),
    ]);
    sw.stop();
    return {
      'elapsedMs': sw.elapsedMilliseconds,
      ...getCacheStats(),
    };
  }

  Future<QuerySnapshot<Map<String, dynamic>>> _getCollectionSnapshot(
    String collection, {
    bool forceServer = false,
  }) async {
    if (forceServer) {
      try {
        return await _firestore
            .collection(collection)
            .get(const GetOptions(source: Source.server));
      } catch (_) {
        // オフライン等でサーバー取得に失敗した場合は通常取得にフォールバック
      }
    }
    return _firestore.collection(collection).get();
  }

  Future<DocumentSnapshot<Map<String, dynamic>>> _getDocumentSnapshot(
    String collection,
    String id, {
    bool forceServer = false,
  }) async {
    if (forceServer) {
      try {
        return await _firestore
            .collection(collection)
            .doc(id)
            .get(const GetOptions(source: Source.server));
      } catch (_) {
        // オフライン等でサーバー取得に失敗した場合は通常取得にフォールバック
      }
    }
    return _firestore.collection(collection).doc(id).get();
  }

  static OrderRecord _buildOrderRecord(
    String id,
    Map<String, dynamic> rawData,
    String collection,
  ) {
    final data = _normalizeDocData(id, rawData);
    if (collection == invoicesCollection) {
      data['capsuleType'] = 'invoice';
    }
    return OrderRecord(
      id: id,
      capsule: OrderCapsule.fromJson(data),
      raw: data,
      collection: collection,
    );
  }

  Future<void> _ensureCollectionCache(
    String collection, {
    bool forceRefresh = false,
  }) async {
    if (!forceRefresh) {
      _hydrateCollectionCache(collection);
    }
    final isInvoices = collection == invoicesCollection;
    final fetchedAt = isInvoices ? _invoicesCacheFetchedAt : _ordersCacheFetchedAt;
    final latestUpdated =
        isInvoices ? _invoicesLatestUpdatedAt : _ordersLatestUpdatedAt;

    if (!forceRefresh && _isCacheValid(fetchedAt, latestUpdated)) {
      return;
    }

    final existingFuture = isInvoices ? _invoicesFetchFuture : _ordersFetchFuture;
    if (existingFuture != null) {
      await existingFuture;
      if (!forceRefresh) return;
    }

    final future = () async {
      final snap = await _getCollectionSnapshot(
        collection,
        forceServer: forceRefresh,
      );
      final targetMap = isInvoices ? _invoicesCache : _ordersCache;
      targetMap.clear();
      DateTime? maxUpdated;
      final now = DateTime.now();

      for (final doc in snap.docs) {
        final record = _buildOrderRecord(doc.id, doc.data(), collection);
        targetMap[doc.id] = record;
        _singleOrderCache[doc.id] = (record: record, fetchedAt: now);
        maxUpdated = _maxDateTime(
          maxUpdated,
          _extractRecordUpdatedAt(record.raw),
        );
      }

      if (isInvoices) {
        _invoicesCacheFetchedAt = now;
        _invoicesLatestUpdatedAt = maxUpdated;
        _invoicesHydrated = true;
      } else {
        _ordersCacheFetchedAt = now;
        _ordersLatestUpdatedAt = maxUpdated;
        _ordersHydrated = true;
      }
      _persistCollectionCache(collection);
    }();

    if (isInvoices) {
      _invoicesFetchFuture = future;
    } else {
      _ordersFetchFuture = future;
    }

    try {
      await future;
    } finally {
      if (isInvoices) {
        _invoicesFetchFuture = null;
      } else {
        _ordersFetchFuture = null;
      }
    }
  }

  static String get _historySubCollection {
    const raw = String.fromEnvironment(
      'FIRESTORE_SUB_COLLECTION_NAME',
      defaultValue: 'history',
    );
    final cleaned = raw.replaceAll('"', '').trim();
    return cleaned.isNotEmpty ? cleaned : 'history';
  }

  Future<void> _recordOrderHistory(
    String orderId,
    Map<String, dynamic> data, {
    String? action,
    String? collection,
  }) async {
    final targetCol = (collection ?? ordersCollection).trim();
    try {
      final historyData = Map<String, dynamic>.from(data);
      historyData.remove('invoiceImageBase64');
      historyData.remove('receiptImageBase64');
      historyData['updatedAt'] = DateTime.now().toUtc().toIso8601String();
      if (action != null && action.isNotEmpty) {
        historyData['action'] = action;
      }
      await _firestore
          .collection(targetCol)
          .doc(orderId)
          .collection(_historySubCollection)
          .add(historyData);
    } catch (e) {
      print('🔥 Firestore RecordHistory Error: $e');
    }
  }

  /// 予約・請求書ドキュメントの更新履歴を新しい順で取得する
  Future<List<Map<String, dynamic>>> getOrderHistory(
    String orderId, {
    String? collection,
  }) async {
    final Map<String, Map<String, dynamic>> byId = {};
    final candidateParents = <String>{
      if (collection != null && collection.trim().isNotEmpty)
        collection.trim()
      else ...[invoicesCollection, ordersCollection],
    };
    final candidateCollections = <String>{
      _historySubCollection,
      'history',
      'test',
    };

    for (final parentCol in candidateParents) {
      for (final subCol in candidateCollections) {
        try {
          final snap = await _firestore
              .collection(parentCol)
              .doc(orderId)
              .collection(subCol)
              .get();
          for (final doc in snap.docs) {
            final data = _normalizeDocData(doc.id, doc.data());
            data['_subCollection'] = subCol;
            data['_parentCollection'] = parentCol;
            byId['$parentCol/$subCol/${doc.id}'] = data;
          }
        } catch (e) {
          print('🔥 Firestore GetOrderHistory ($parentCol/$subCol) Error: $e');
        }
      }
    }

    final list = byId.values.toList();
    list.sort((a, b) {
      final tA = (a['updatedAt'] ?? a['lastUpdated'] ?? '').toString();
      final tB = (b['updatedAt'] ?? b['lastUpdated'] ?? '').toString();
      return tB.compareTo(tA);
    });
    return list;
  }

  static Map<String, dynamic> _normalizeDocData(
      String docId, Map<String, dynamic> raw) {
    final data = Map<String, dynamic>.from(raw);
    if (!data.containsKey('id') || (data['id']?.toString().isEmpty ?? true)) {
      data['id'] = docId;
    }
    if (data['lastUpdated'] is Timestamp) {
      data['lastUpdated'] =
          (data['lastUpdated'] as Timestamp).toDate().toIso8601String();
    }
    return data;
  }

  /// YYYY-MM-DD / yyyy/MM/dd / YYYY年M月D日 などを UTC の日付（時刻切り捨て）としてパースする
  static DateTime? parseFlexibleDate(String? raw) {
    if (raw == null) return null;
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;

    final iso = DateTime.tryParse(trimmed);
    if (iso != null) {
      return DateTime.utc(iso.year, iso.month, iso.day);
    }

    final match =
        RegExp(r'(\d{4})[年/\-.](\d{1,2})[月/\-.](\d{1,2})').firstMatch(trimmed);
    if (match != null) {
      final year = int.tryParse(match.group(1)!);
      final month = int.tryParse(match.group(2)!);
      final day = int.tryParse(match.group(3)!);
      if (year != null &&
          month != null &&
          day != null &&
          month >= 1 &&
          month <= 12 &&
          day >= 1 &&
          day <= 31) {
        return DateTime.utc(year, month, day);
      }
    }
    return null;
  }

  Stream<List<OrderCapsule>> getOrdersStream() {
    return getOrderRecordsStream()
        .map((records) => records.map((r) => r.capsule).toList());
  }

  Stream<List<OrderRecord>> getOrderRecordsStream() {
    late StreamController<List<OrderRecord>> controller;
    StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? ordersSub;
    StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? invoicesSub;

    final Map<String, OrderRecord> ordersById = {};
    final Map<String, OrderRecord> invoicesById = {};

    void emitCombined() {
      if (controller.isClosed) return;
      final merged = <String, OrderRecord>{
        ...ordersById,
        ...invoicesById,
      };
      controller.add(merged.values.toList());
    }

    controller = StreamController<List<OrderRecord>>(
      onListen: () {
        // localStorage にキャッシュがあれば初期表示用に即時 emit する
        _hydrateCollectionCache(ordersCollection);
        _hydrateCollectionCache(invoicesCollection);
        if (_ordersCache.isNotEmpty || _invoicesCache.isNotEmpty) {
          ordersById.addAll(_ordersCache);
          invoicesById.addAll(_invoicesCache);
          emitCombined();
        }

        ordersSub = _firestore.collection(ordersCollection).snapshots().listen(
          (snapshot) {
            ordersById.clear();
            _ordersCache.clear();
            DateTime? maxUpdated;
            final now = DateTime.now();
            for (final doc in snapshot.docs) {
              final record =
                  _buildOrderRecord(doc.id, doc.data(), ordersCollection);
              ordersById[doc.id] = record;
              _ordersCache[doc.id] = record;
              _singleOrderCache[doc.id] = (record: record, fetchedAt: now);
              maxUpdated = _maxDateTime(
                maxUpdated,
                _extractRecordUpdatedAt(record.raw),
              );
            }
            _ordersCacheFetchedAt = now;
            _ordersLatestUpdatedAt = maxUpdated;
            _ordersHydrated = true;
            _persistCollectionCache(ordersCollection);
            emitCombined();
          },
          onError: (Object error, StackTrace st) {
            if (!controller.isClosed) {
              controller.addError(error, st);
            }
          },
        );

        invoicesSub =
            _firestore.collection(invoicesCollection).snapshots().listen(
          (snapshot) {
            invoicesById.clear();
            _invoicesCache.clear();
            DateTime? maxUpdated;
            final now = DateTime.now();
            for (final doc in snapshot.docs) {
              final record =
                  _buildOrderRecord(doc.id, doc.data(), invoicesCollection);
              invoicesById[doc.id] = record;
              _invoicesCache[doc.id] = record;
              _singleOrderCache[doc.id] = (record: record, fetchedAt: now);
              maxUpdated = _maxDateTime(
                maxUpdated,
                _extractRecordUpdatedAt(record.raw),
              );
            }
            _invoicesCacheFetchedAt = now;
            _invoicesLatestUpdatedAt = maxUpdated;
            _invoicesHydrated = true;
            _persistCollectionCache(invoicesCollection);
            emitCombined();
          },
          onError: (Object error) {
            print('🔥 Firestore Invoices Stream Error: $error');
          },
        );
      },
      onCancel: () async {
        await ordersSub?.cancel();
        await invoicesSub?.cancel();
      },
    );

    return controller.stream;
  }

  Future<({String collection, Map<String, dynamic> data})?>
      _getDocumentWithCollection(String id, {bool forceRefresh = false}) async {
    if (!forceRefresh) {
      _hydrateCollectionCache(invoicesCollection);
      _hydrateCollectionCache(ordersCollection);
      if (_isCacheValid(_invoicesCacheFetchedAt, _invoicesLatestUpdatedAt)) {
        final cached = _invoicesCache[id];
        if (cached != null) {
          return (collection: cached.collection, data: cached.raw);
        }
      }
      if (_isCacheValid(_ordersCacheFetchedAt, _ordersLatestUpdatedAt)) {
        final cached = _ordersCache[id];
        if (cached != null) {
          return (collection: cached.collection, data: cached.raw);
        }
      }
      final singleCached = _singleOrderCache[id];
      if (singleCached != null &&
          _isCacheValid(
            singleCached.fetchedAt,
            _extractRecordUpdatedAt(singleCached.record.raw),
          )) {
        return (
          collection: singleCached.record.collection,
          data: singleCached.record.raw,
        );
      }
    }

    for (final col in [invoicesCollection, ordersCollection]) {
      try {
        final doc = await _getDocumentSnapshot(
          col,
          id,
          forceServer: forceRefresh,
        );
        if (doc.exists && doc.data() != null) {
          final record = _buildOrderRecord(doc.id, doc.data()!, col);
          final now = DateTime.now();
          _singleOrderCache[id] = (record: record, fetchedAt: now);
          if (col == invoicesCollection && _invoicesCacheFetchedAt != null) {
            _invoicesCache[id] = record;
          } else if (col == ordersCollection && _ordersCacheFetchedAt != null) {
            _ordersCache[id] = record;
          }
          return (collection: col, data: record.raw);
        }
      } catch (e) {
        print('🔥 Firestore GetOrder ($col) Error: $e');
      }
    }
    return null;
  }

  Future<Map<String, dynamic>?> getOrderById(
    String id, {
    bool forceRefresh = false,
  }) async {
    final res = await _getDocumentWithCollection(id, forceRefresh: forceRefresh);
    return res?.data;
  }

  Future<OrderCapsule?> getOrderCapById(
    String id, {
    bool forceRefresh = false,
  }) async {
    return getOrderById(id, forceRefresh: forceRefresh).then((data) {
      if (data != null) {
        return OrderCapsule.fromJson(data);
      }
      return null;
    });
  }

  Future<OrderRecord?> getOrderRecordById(
    String id, {
    bool forceRefresh = false,
  }) async {
    final res = await _getDocumentWithCollection(id, forceRefresh: forceRefresh);
    if (res == null) return null;
    final raw = res.data;
    return OrderRecord(
      id: raw['id']?.toString() ?? id,
      capsule: OrderCapsule.fromJson(raw),
      raw: raw,
      collection: res.collection,
    );
  }

  /// 候補として絞り込んだ注文 ID 群をリアルタイム（サーバー優先）で最新取得し、キャッシュも更新する
  Future<List<OrderRecord>> refreshOrdersByIds(
    Iterable<String> ids, {
    bool serverOnly = true,
  }) async {
    final uniqueIds = ids.where((id) => id.trim().isNotEmpty).toSet().toList();
    if (uniqueIds.isEmpty) return [];
    final results = await Future.wait(
      uniqueIds.map((id) => getOrderRecordById(id, forceRefresh: serverOnly)),
    );
    return results.whereType<OrderRecord>().toList();
  }

  /// トラック予約カプセル（capsuleType != 'invoice'）を日付降順で取得する（通常はキャッシュ利用）
  Future<List<OrderRecord>> getTruckOrders({bool forceRefresh = false}) async {
    try {
      await _ensureCollectionCache(
        ordersCollection,
        forceRefresh: forceRefresh,
      );
      final records = _ordersCache.values
          .where((record) => record.capsule.isTruckReservation)
          .toList();

      records.sort((a, b) {
        final dateA = parseFlexibleDate(a.capsule.date);
        final dateB = parseFlexibleDate(b.capsule.date);
        if (dateA == null && dateB == null) return 0;
        if (dateA == null) return 1;
        if (dateB == null) return -1;
        return dateB.compareTo(dateA);
      });
      return records;
    } catch (e) {
      print('🔥 Firestore GetTruckOrders Error: $e');
      return [];
    }
  }

  /// 請求書の日時から関連するトラック予約候補を近い順に推測する
  List<TruckOrderCandidate> findCandidateTruckOrders(
    DateTime targetDate,
    List<OrderRecord> truckOrders, {
    int maxDayDiff = 7,
  }) =>
      rankCandidateTruckOrders(
        targetDate,
        truckOrders,
        maxDayDiff: maxDayDiff,
      );

  /// 請求書・領収書の日時から関連するトラック予約候補を近い順に推測する（Firebase非依存の静的ヘルパー）
  static List<TruckOrderCandidate> rankCandidateTruckOrders(
    DateTime targetDate,
    List<OrderRecord> truckOrders, {
    int maxDayDiff = 7,
  }) {
    final normalizedTarget =
        DateTime.utc(targetDate.year, targetDate.month, targetDate.day);
    final candidates = <TruckOrderCandidate>[];

    for (final record in truckOrders) {
      final departure =
          parseFlexibleDate(record.raw['departureDate']?.toString());
      final returnDate =
          parseFlexibleDate(record.raw['returnDate']?.toString());
      final mainDate = parseFlexibleDate(record.capsule.date);

      bool withinPeriod = false;
      int? bestDiff;

      if (departure != null && returnDate != null) {
        final start =
            departure.isBefore(returnDate) ? departure : returnDate;
        final end = departure.isBefore(returnDate) ? returnDate : departure;
        if (!normalizedTarget.isBefore(start) &&
            !normalizedTarget.isAfter(end)) {
          withinPeriod = true;
          bestDiff = 0;
        }
      }

      if (bestDiff == null) {
        final dates = <DateTime>[
          if (mainDate != null) mainDate,
          if (departure != null) departure,
          if (returnDate != null) returnDate,
        ];
        for (final d in dates) {
          final diff = normalizedTarget.difference(d).inDays.abs();
          if (bestDiff == null || diff < bestDiff) {
            bestDiff = diff;
          }
        }
      }

      if (bestDiff != null && bestDiff <= maxDayDiff) {
        candidates.add(TruckOrderCandidate(
          record: record,
          dayDiff: bestDiff,
          isWithinRentalPeriod: withinPeriod,
        ));
      }
    }

    candidates.sort((a, b) {
      final diffCompare = a.dayDiff.compareTo(b.dayDiff);
      if (diffCompare != 0) return diffCompare;
      if (a.isWithinRentalPeriod != b.isWithinRentalPeriod) {
        return a.isWithinRentalPeriod ? -1 : 1;
      }
      final dateA = parseFlexibleDate(a.record.capsule.date);
      final dateB = parseFlexibleDate(b.record.capsule.date);
      if (dateA == null && dateB == null) return 0;
      if (dateA == null) return 1;
      if (dateB == null) return -1;
      return dateB.compareTo(dateA);
    });

    return candidates;
  }

  static bool _isValidHttpUrl(String? value) {
    final trimmed = (value ?? '').trim();
    if (trimmed.isEmpty) return false;
    final uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) return false;
    return uri.scheme == 'http' || uri.scheme == 'https';
  }

  static bool _isLocalHost(String host) {
    final normalized = host.trim().toLowerCase();
    return normalized == 'localhost' ||
        normalized == '127.0.0.1' ||
        normalized == '::1' ||
        normalized == '0.0.0.0';
  }

  static String _resolveRuntimeWebOrigin() {
    try {
      final base = Uri.base;
      if ((base.scheme == 'http' || base.scheme == 'https') &&
          base.host.isNotEmpty &&
          !_isLocalHost(base.host)) {
        return base.origin;
      }
    } catch (_) {}
    return '';
  }

  /// カプセル詳細ページの URL を解決する（LINE Flex Message 等のリンク発行用）
  static String resolveOrderUrl({
    String? currentUrl,
    required String docId,
    String? baseUrlOverride,
  }) {
    if (_isValidHttpUrl(currentUrl)) {
      return currentUrl!.trim();
    }
    final trimmedId = docId.trim();
    if (trimmedId.isEmpty) return '';

    final configuredBase = (baseUrlOverride ??
            const String.fromEnvironment('BASE_URL', defaultValue: ''))
        .replaceAll('"', '')
        .trim();
    final baseCandidate = configuredBase.isNotEmpty
        ? configuredBase
        : _resolveRuntimeWebOrigin();
    if (!_isValidHttpUrl(baseCandidate)) return '';

    final normalizedBase = baseCandidate.replaceFirst(RegExp(r'/+$'), '');
    return '$normalizedBase/order/${Uri.encodeComponent(trimmedId)}';
  }

  static String? _normalizeHex6(String? value) {
    final cleaned = (value ?? '').trim().replaceFirst('#', '').trim();
    if (RegExp(r'^[0-9a-fA-F]{6}$').hasMatch(cleaned)) {
      return cleaned.toUpperCase();
    }
    return null;
  }

  /// カプセル保存時に有効な 6 桁 HEX BGColor を解決する（空文字保存による LINE 送信エラーを防止）
  Future<String> _resolveBGColorForOrder({
    String currentBGColor = '',
    String parentOrderId = '',
    String reserver = '',
    String fallback = '27ACB2',
  }) async {
    final direct = _normalizeHex6(currentBGColor);
    if (direct != null) return direct;

    String effectiveReserver = reserver.trim();
    String? parentColor;

    final trimmedParent = parentOrderId.trim();
    if (trimmedParent.isNotEmpty) {
      try {
        final parentSnap =
            await _firestore.collection(ordersCollection).doc(trimmedParent).get();
        final parentData = parentSnap.data();
        if (parentData != null) {
          parentColor = _normalizeHex6(parentData['BGColor']?.toString());
          if (effectiveReserver.isEmpty) {
            effectiveReserver = parentData['reserver']?.toString().trim() ?? '';
          }
        }
      } catch (_) {}
    }

    if (effectiveReserver.isNotEmpty && effectiveReserver != '予約者が不明です') {
      try {
        final userSnap = await _firestore
            .collection('user')
            .where('name', isEqualTo: effectiveReserver)
            .limit(1)
            .get();
        if (userSnap.docs.isNotEmpty) {
          final userColor =
              _normalizeHex6(userSnap.docs.first.data()['color']?.toString());
          if (userColor != null) return userColor;
        }
      } catch (_) {}
    }

    if (parentColor != null) return parentColor;

    try {
      final defaultSnap = await _firestore.collection('user').doc('default').get();
      final defaultColor = _normalizeHex6(defaultSnap.data()?['color']?.toString());
      if (defaultColor != null) return defaultColor;
    } catch (_) {}

    return fallback;
  }

  /// 請求書・領収書カプセルを `invoices` コレクションへ保存（または更新）し、親トラック予約がある場合は双方向に連携する
  Future<String> saveInvoiceAndLinkToOrder({
    String? existingOrderId,
    required InvoiceCapsule invoice,
    required OrderCapsule order,
    String? parentOrderId,
    String previousParentOrderId = '',
    String? imageUrl,
    String? pdfUrl,
    String? memo,
    String invoiceCategory = 'related',
  }) async {
    final isNew = existingOrderId == null || existingOrderId.trim().isEmpty;
    final docRef = isNew
        ? _firestore.collection(invoicesCollection).doc()
        : _firestore.collection(invoicesCollection).doc(existingOrderId.trim());
    final docId = docRef.id;
    final effectiveParentId = (parentOrderId ?? '').trim();
    final trimmedPrevParent = previousParentOrderId.trim();
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final isPaid = order.state == State.paid;
    final effectiveDate =
        order.date.isNotEmpty ? order.date : invoice.invoiceDate;
    final normalizedCategory =
        invoiceCategory.trim() == 'rentacar' ? 'rentacar' : 'related';

    bool shouldResetLineSent = isNew;
    bool legacyCopyInOrdersExists = false;
    String existingBGColor = '';
    String existingUrl = '';
    if (!isNew) {
      final existingSnap = await docRef.get();
      final existingData = existingSnap.data();
      String? prevState = existingData?['state']?.toString();
      existingBGColor = existingData?['BGColor']?.toString() ?? '';
      existingUrl = existingData?['url']?.toString() ?? '';
      final legacyOrdersRef =
          _firestore.collection(ordersCollection).doc(docId);
      final legacySnap = await legacyOrdersRef.get();
      if (legacySnap.exists) {
        legacyCopyInOrdersExists = true;
        prevState ??= legacySnap.data()?['state']?.toString();
        if (existingBGColor.trim().isEmpty) {
          existingBGColor = legacySnap.data()?['BGColor']?.toString() ?? '';
        }
        if (existingUrl.trim().isEmpty) {
          existingUrl = legacySnap.data()?['url']?.toString() ?? '';
        }
      }
      if (isPaid && prevState != State.paid.name) {
        shouldResetLineSent = true;
      }
    }

    final resolvedBGColor = await _resolveBGColorForOrder(
      currentBGColor:
          order.BGColor.trim().isNotEmpty ? order.BGColor : existingBGColor,
      parentOrderId: effectiveParentId,
      reserver: order.reserver,
    );
    final resolvedUrl = resolveOrderUrl(
      currentUrl: order.url.trim().isNotEmpty ? order.url : existingUrl,
      docId: docId,
    );

    final data = <String, dynamic>{
      'id': docId,
      'state': order.state.name,
      'percentage': order.percentage.isNotEmpty
          ? order.percentage
          : '${order.getPercentageValue()}%',
      'date': effectiveDate,
      'price':
          order.price.isNotEmpty ? order.price : invoice.totalAmount.toString(),
      'objectName': order.objectName,
      'lastUpdated':
          (order.lastUpdated ?? DateTime.now()).toUtc().toIso8601String(),
      'reserver': order.reserver,
      'parentOrderId': effectiveParentId,
      'capsuleType': 'invoice',
      'invoiceCategory': normalizedCategory,
      'clientName': invoice.clientName,
      'myCompany': invoice.myCompany,
      'invoiceDate': invoice.invoiceDate,
      'totalAmount': invoice.totalAmount,
      'invoiceNumber': invoice.invoiceNumber,
      'invoiceImgPath': invoice.invoiceImgPath,
      'relatedOrderId': effectiveParentId,
      if (shouldResetLineSent) 'isLineSent': false,
      if (isNew || _normalizeHex6(existingBGColor) == null)
        'BGColor': resolvedBGColor,
      if (isNew || (!_isValidHttpUrl(existingUrl) && resolvedUrl.isNotEmpty))
        'url': resolvedUrl,
      if (isNew) ...{
        'createdAt': nowIso,
        'relatedInvoiceIds': <String>[],
      },
      if (imageUrl != null && imageUrl.isNotEmpty) 'imageUrl': imageUrl,
      if (pdfUrl != null && pdfUrl.isNotEmpty) 'pdfUrl': pdfUrl,
      if (!isNew &&
          ((imageUrl != null && imageUrl.isNotEmpty) ||
              (pdfUrl != null && pdfUrl.isNotEmpty))) ...{
        'invoiceImageBase64': FieldValue.delete(),
        'receiptImageBase64': FieldValue.delete(),
      },
      if (memo != null && memo.trim().isNotEmpty) 'memo': memo.trim(),
      // 領収書スキーマフィールドも同期
      if (isPaid) ...{
        if (effectiveDate.isNotEmpty) 'receiptDate': effectiveDate,
        'receiptAmount': invoice.totalAmount,
        if (invoice.myCompany.trim().isNotEmpty)
          'receiptIssuer': invoice.myCompany.trim(),
        if (imageUrl != null && imageUrl.isNotEmpty) 'receiptUrl': imageUrl,
      },
    };

    final batch = _firestore.batch();
    batch.set(docRef, data, SetOptions(merge: true));

    if (legacyCopyInOrdersExists) {
      batch.delete(_firestore.collection(ordersCollection).doc(docId));
    }

    if (!isNew &&
        trimmedPrevParent.isNotEmpty &&
        trimmedPrevParent != effectiveParentId) {
      final prevRef =
          _firestore.collection(ordersCollection).doc(trimmedPrevParent);
      final prevSnap = await prevRef.get();
      if (prevSnap.exists) {
        final prevUpdate = <String, dynamic>{
          'relatedInvoiceIds': FieldValue.arrayRemove([docId]),
        };
        if (prevSnap.data()?['rentacarInvoiceId']?.toString() == docId) {
          prevUpdate['rentacarInvoiceId'] = FieldValue.delete();
        }
        batch.update(prevRef, prevUpdate);
      }
    }

    if (effectiveParentId.isNotEmpty) {
      final parentRef =
          _firestore.collection(ordersCollection).doc(effectiveParentId);
      batch.set(
        parentRef,
        {
          'relatedInvoiceIds': FieldValue.arrayUnion([docId]),
          if (normalizedCategory == 'rentacar') 'rentacarInvoiceId': docId,
          'lastUpdated': nowIso,
        },
        SetOptions(merge: true),
      );
    }

    await batch.commit();
    invalidateOrdersCache([docId, trimmedPrevParent, effectiveParentId]);
    await _recordOrderHistory(
      docId,
      data,
      action: isNew ? '領収書・請求書を登録' : '領収書・請求書を更新',
      collection: invoicesCollection,
    );
    return docId;
  }

  /// 既存の請求書カプセルの連携先トラック予約を変更・設定・解除する
  Future<void> linkInvoiceToTruckOrder({
    required String invoiceId,
    required String newParentOrderId,
    String previousParentOrderId = '',
  }) async {
    final trimmedNew = newParentOrderId.trim();
    final trimmedPrev = previousParentOrderId.trim();
    final nowIso = DateTime.now().toUtc().toIso8601String();

    final existingInv = await _getDocumentWithCollection(invoiceId);
    final invCollection = existingInv?.collection ?? invoicesCollection;
    final invRaw = existingInv?.data ?? const <String, dynamic>{};
    final isRentacar =
        (invRaw['invoiceCategory']?.toString().trim() == 'rentacar') ||
            (invRaw['myCompany']?.toString() ?? '').contains('ニッポンレンタカー') ||
            (invRaw['myCompany']?.toString() ?? '').contains('レンタカー');

    final batch = _firestore.batch();

    if (trimmedPrev.isNotEmpty && trimmedPrev != trimmedNew) {
      final prevRef = _firestore.collection(ordersCollection).doc(trimmedPrev);
      final prevSnap = await prevRef.get();
      if (prevSnap.exists) {
        final prevUpdate = <String, dynamic>{
          'relatedInvoiceIds': FieldValue.arrayRemove([invoiceId]),
        };
        if (prevSnap.data()?['rentacarInvoiceId']?.toString() == invoiceId) {
          prevUpdate['rentacarInvoiceId'] = FieldValue.delete();
        }
        batch.update(prevRef, prevUpdate);
      }
    }

    final invoiceRef = _firestore.collection(invCollection).doc(invoiceId);
    batch.set(
      invoiceRef,
      {
        'parentOrderId': trimmedNew,
        'relatedOrderId': trimmedNew,
        'lastUpdated': nowIso,
      },
      SetOptions(merge: true),
    );

    if (trimmedNew.isNotEmpty) {
      final newRef = _firestore.collection(ordersCollection).doc(trimmedNew);
      batch.set(
        newRef,
        {
          'relatedInvoiceIds': FieldValue.arrayUnion([invoiceId]),
          if (isRentacar) 'rentacarInvoiceId': invoiceId,
          'lastUpdated': nowIso,
        },
        SetOptions(merge: true),
      );
    }

    await batch.commit();
    invalidateOrdersCache([invoiceId, trimmedPrev, trimmedNew]);
    await _recordOrderHistory(
      invoiceId,
      {
        'parentOrderId': trimmedNew,
        'relatedOrderId': trimmedNew,
      },
      action: trimmedNew.isEmpty ? 'トラック予約との連携を解除' : 'トラック予約と連携',
      collection: invCollection,
    );
  }

  /// トラック予約に紐づくすべての請求書カプセルを取得する（invoices と orders 双方の parentOrderId / relatedInvoiceIds を統合）
  Future<List<OrderRecord>> getRelatedInvoicesForOrder(
    String truckOrderId,
    List<String> relatedInvoiceIds, {
    bool forceRefresh = false,
  }) async {
    final Map<String, OrderRecord> byId = {};

    if (!forceRefresh) {
      _hydrateCollectionCache(ordersCollection);
      _hydrateCollectionCache(invoicesCollection);
    }

    if (!forceRefresh &&
        _isCacheValid(_ordersCacheFetchedAt, _ordersLatestUpdatedAt) &&
        _isCacheValid(_invoicesCacheFetchedAt, _invoicesLatestUpdatedAt)) {
      for (final record in [..._ordersCache.values, ..._invoicesCache.values]) {
        if (record.id == truckOrderId) continue;
        if (record.capsule.parentOrderId == truckOrderId ||
            relatedInvoiceIds.contains(record.id)) {
          byId[record.id] = record;
        }
      }
      final results = byId.values.toList();
      results.sort((a, b) {
        final dateA = parseFlexibleDate(a.capsule.date);
        final dateB = parseFlexibleDate(b.capsule.date);
        if (dateA == null && dateB == null) return 0;
        if (dateA == null) return 1;
        if (dateB == null) return -1;
        return dateB.compareTo(dateA);
      });
      return results;
    }

    for (final col in [ordersCollection, invoicesCollection]) {
      try {
        final querySnap = await _firestore
            .collection(col)
            .where('parentOrderId', isEqualTo: truckOrderId)
            .get();
        for (final doc in querySnap.docs) {
          if (doc.id == truckOrderId) continue;
          final record = _buildOrderRecord(doc.id, doc.data(), col);
          byId[doc.id] = record;
          _singleOrderCache[doc.id] = (record: record, fetchedAt: DateTime.now());
        }
      } catch (e) {
        print('🔥 Firestore Query Related Invoices ($col) Error: $e');
      }
    }

    for (final invoiceId in relatedInvoiceIds) {
      if (invoiceId.isEmpty ||
          invoiceId == truckOrderId ||
          byId.containsKey(invoiceId)) {
        continue;
      }
      final record =
          await getOrderRecordById(invoiceId, forceRefresh: forceRefresh);
      if (record != null) {
        byId[record.id] = record;
      }
    }

    final results = byId.values.toList();
    results.sort((a, b) {
      final dateA = parseFlexibleDate(a.capsule.date);
      final dateB = parseFlexibleDate(b.capsule.date);
      if (dateA == null && dateB == null) return 0;
      if (dateA == null) return 1;
      if (dateB == null) return -1;
      return dateB.compareTo(dateA);
    });
    return results;
  }

  /// トラック予約カプセルに紐づくレンタカー領収書を `invoices` コレクションへ保存・更新する
  Future<String> attachReceiptToTruckOrder({
    required String truckOrderId,
    required String receiptDate,
    required int amount,
    required String issuer,
    String? receiptUrl,
    bool markAsPaid = true,
    bool updatePrice = true,
  }) async {
    final truckRecord = await getOrderRecordById(truckOrderId);
    final linked = await getRelatedInvoicesForOrder(
      truckOrderId,
      truckRecord?.capsule.relatedInvoiceIds ?? const [],
    );
    final existingRentacar = linked.where((inv) {
      final cat = inv.raw['invoiceCategory']?.toString().trim() ?? '';
      final company = inv.raw['myCompany']?.toString() ?? '';
      return cat == 'rentacar' ||
          company.contains('ニッポンレンタカー') ||
          company.contains('レンタカー');
    }).firstOrNull;

    final targetState = markAsPaid ? State.paid : State.unpaid;
    final effectiveIssuer =
        issuer.trim().isNotEmpty ? issuer.trim() : 'ニッポンレンタカー';
    final effectiveDate = receiptDate.trim().isNotEmpty
        ? receiptDate.trim()
        : (truckRecord?.capsule.date ?? '');
    final objectName = (truckRecord?.capsule.objectName.trim().isNotEmpty == true)
        ? truckRecord!.capsule.objectName.trim()
        : '$effectiveIssuer 領収書';

    final invoice = InvoiceCapsule(
      myCompany: effectiveIssuer,
      invoiceDate: effectiveDate,
      totalAmount: amount,
      invoiceImgPath: receiptUrl ?? '',
      relatedOrderId: truckOrderId,
    );
    final order = OrderCapsule(
      id: existingRentacar?.id ?? '',
      state: targetState,
      percentage: '${(targetState.index / (State.values.length - 1) * 100).toInt()}%',
      date: effectiveDate,
      price: (updatePrice && amount > 0)
          ? amount.toString()
          : (existingRentacar?.capsule.price ?? amount.toString()),
      objectName: objectName,
      lastUpdated: DateTime.now(),
      reserver: truckRecord?.capsule.reserver ?? '',
      parentOrderId: truckOrderId,
      capsuleType: 'invoice',
    );

    final invId = await saveInvoiceAndLinkToOrder(
      existingOrderId: existingRentacar?.id,
      invoice: invoice,
      order: order,
      parentOrderId: truckOrderId,
      previousParentOrderId: existingRentacar?.capsule.parentOrderId ?? '',
      imageUrl: receiptUrl,
      invoiceCategory: 'rentacar',
    );

    // 親トラック予約上の古い埋め込み領収書フィールドを除去し、状態を同期
    final truckRef = _firestore.collection(ordersCollection).doc(truckOrderId);
    final truckUpdate = <String, dynamic>{
      'lastUpdated': DateTime.now().toUtc().toIso8601String(),
      'receiptDate': FieldValue.delete(),
      'receiptAmount': FieldValue.delete(),
      'receiptIssuer': FieldValue.delete(),
      'receiptUrl': FieldValue.delete(),
      'receiptImageBase64': FieldValue.delete(),
      'imageUrl': FieldValue.delete(),
      'pdfUrl': FieldValue.delete(),
      if (markAsPaid) ...{
        'state': State.paid.name,
        'percentage': '100%',
      },
    };
    await truckRef.set(truckUpdate, SetOptions(merge: true));
    invalidateOrdersCache([truckOrderId, invId]);
    return invId;
  }

  /// 手動で新しいトラック予約カプセルを作成し、そのドキュメント ID を返す
  Future<String> createTruckOrder({
    required String objectName,
    required String date,
    State state = State.reserved,
    String price = '',
    String reserver = '',
    String carType = '',
    String pickupLocation = '',
    String departureDate = '',
    String returnDate = '',
  }) async {
    final newDocRef = _firestore.collection(ordersCollection).doc();
    final newId = newDocRef.id;
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final percentage = state == State.unknown
        ? '0%'
        : '${(state.index / (State.values.length - 1) * 100).toInt()}%';

    final resolvedBGColor = await _resolveBGColorForOrder(
      reserver: reserver,
    );

    final data = <String, dynamic>{
      'id': newId,
      'state': state.name,
      'percentage': percentage,
      'date': date.trim(),
      'price': price.trim().isNotEmpty ? price.trim() : '不明',
      'objectName': objectName.trim(),
      'lastUpdated': nowIso,
      'createdAt': nowIso,
      'url': resolveOrderUrl(docId: newId),
      'reserver': reserver.trim(),
      'BGColor': resolvedBGColor,
      'isLineSent': false,
      'parentOrderId': '',
      'relatedInvoiceIds': <String>[],
      'capsuleType': 'truck',
      if (carType.trim().isNotEmpty) 'carType': carType.trim(),
      if (pickupLocation.trim().isNotEmpty)
        'pickupLocation': pickupLocation.trim(),
      if (departureDate.trim().isNotEmpty)
        'departureDate': departureDate.trim(),
      if (returnDate.trim().isNotEmpty) 'returnDate': returnDate.trim(),
    };

    await newDocRef.set(data);
    invalidateOrdersCache([newId]);
    return newId;
  }

  /// トラック予約カプセルを `orders` に新規作成・更新し、請求・領収書情報がある場合は `invoices` へ保存して連携する
  Future<String> upsertTruckOrder({
    String? existingOrderId,
    String? existingRentacarInvoiceId,
    required String objectName,
    required String date,
    required State state,
    String price = '',
    String reserver = '',
    String carType = '',
    String pickupLocation = '',
    String departureDate = '',
    String returnDate = '',
    String receiptDate = '',
    int? receiptAmount,
    String receiptIssuer = '',
    String? receiptUrl,
    String? imageUrl,
  }) async {
    final isNew = existingOrderId == null || existingOrderId.trim().isEmpty;
    final docRef = isNew
        ? _firestore.collection(ordersCollection).doc()
        : _firestore.collection(ordersCollection).doc(existingOrderId.trim());
    final docId = docRef.id;
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final percentage = state == State.unknown
        ? '0%'
        : '${(state.index / (State.values.length - 1) * 100).toInt()}%';

    final parsedPriceAmount = _parsePositiveAmount(price);
    final effectiveAmount = receiptAmount ?? parsedPriceAmount ?? 0;
    final effectiveReceiptUrl =
        (receiptUrl != null && receiptUrl.trim().isNotEmpty)
            ? receiptUrl.trim()
            : ((imageUrl != null && imageUrl.trim().isNotEmpty)
                ? imageUrl.trim()
                : null);

    String? targetRentacarInvoiceId =
        existingRentacarInvoiceId?.trim().isNotEmpty == true
            ? existingRentacarInvoiceId!.trim()
            : null;
    bool shouldResetLineSent = isNew;
    String existingUrl = '';

    if (!isNew) {
      final existingSnap = await docRef.get();
      final existingData = existingSnap.data();
      final prevState = existingData?['state']?.toString();
      existingUrl = existingData?['url']?.toString() ?? '';
      if (state == State.paid && prevState != State.paid.name) {
        shouldResetLineSent = true;
      }
      targetRentacarInvoiceId ??=
          existingData?['rentacarInvoiceId']?.toString().trim();
      if (targetRentacarInvoiceId != null && targetRentacarInvoiceId.isEmpty) {
        targetRentacarInvoiceId = null;
      }
    }

    final bool hasInvoicePayload = state == State.unpaid ||
        state == State.paid ||
        effectiveReceiptUrl != null ||
        targetRentacarInvoiceId != null;

    final resolvedTruckBGColor = isNew
        ? await _resolveBGColorForOrder(reserver: reserver)
        : '';
    final resolvedTruckUrl = resolveOrderUrl(
      currentUrl: existingUrl,
      docId: docId,
    );

    final data = <String, dynamic>{
      'id': docId,
      'state': state.name,
      'percentage': percentage,
      'date': date.trim(),
      'price': hasInvoicePayload
          ? '不明'
          : (price.trim().isNotEmpty ? price.trim() : '不明'),
      'objectName': objectName.trim(),
      'lastUpdated': nowIso,
      'reserver': reserver.trim(),
      'capsuleType': 'truck',
      if (shouldResetLineSent) 'isLineSent': false,
      if (isNew ||
          (!_isValidHttpUrl(existingUrl) && resolvedTruckUrl.isNotEmpty))
        'url': resolvedTruckUrl,
      if (isNew) ...{
        'createdAt': nowIso,
        'BGColor': resolvedTruckBGColor,
        'parentOrderId': '',
        'relatedInvoiceIds': <String>[],
      },
      if (!isNew) ...{
        'receiptDate': FieldValue.delete(),
        'receiptAmount': FieldValue.delete(),
        'receiptIssuer': FieldValue.delete(),
        'receiptUrl': FieldValue.delete(),
        'receiptImageBase64': FieldValue.delete(),
        'imageUrl': FieldValue.delete(),
        'pdfUrl': FieldValue.delete(),
      },
      if (carType.trim().isNotEmpty) 'carType': carType.trim(),
      if (pickupLocation.trim().isNotEmpty)
        'pickupLocation': pickupLocation.trim(),
      if (departureDate.trim().isNotEmpty)
        'departureDate': departureDate.trim(),
      if (returnDate.trim().isNotEmpty) 'returnDate': returnDate.trim(),
    };

    await docRef.set(data, SetOptions(merge: true));
    invalidateOrdersCache([docId]);
    await _recordOrderHistory(
      docId,
      data,
      action: isNew ? '予約を手動作成' : '予約を更新',
      collection: ordersCollection,
    );

    if (hasInvoicePayload) {
      final invDate = receiptDate.trim().isNotEmpty
          ? receiptDate.trim()
          : date.trim();
      final invCompany = receiptIssuer.trim().isNotEmpty
          ? receiptIssuer.trim()
          : 'ニッポンレンタカー';
      final invState =
          state == State.paid ? State.paid : State.unpaid;

      final invoice = InvoiceCapsule(
        myCompany: invCompany,
        invoiceDate: invDate,
        totalAmount: effectiveAmount,
        invoiceImgPath: effectiveReceiptUrl ?? '',
        relatedOrderId: docId,
      );
      final invoiceOrder = OrderCapsule(
        id: targetRentacarInvoiceId ?? '',
        state: invState,
        percentage:
            '${(invState.index / (State.values.length - 1) * 100).toInt()}%',
        date: invDate,
        price: effectiveAmount > 0 ? effectiveAmount.toString() : '不明',
        objectName: objectName.trim().isNotEmpty
            ? objectName.trim()
            : '$invCompany 領収書',
        lastUpdated: DateTime.now(),
        reserver: reserver.trim(),
        parentOrderId: docId,
        capsuleType: 'invoice',
      );

      await saveInvoiceAndLinkToOrder(
        existingOrderId: targetRentacarInvoiceId,
        invoice: invoice,
        order: invoiceOrder,
        parentOrderId: docId,
        previousParentOrderId: docId,
        imageUrl: effectiveReceiptUrl,
        invoiceCategory: 'rentacar',
      );
    }

    return docId;
  }

  /// トラック予約に紐づいた領収書情報のみを削除する（予約自体は残し、invoices と legacy フィールドを清掃）
  Future<void> clearTruckReceipt(
    String truckOrderId, {
    String? rentacarInvoiceId,
  }) async {
    final nowIso = DateTime.now().toUtc().toIso8601String();
    await _firestore.collection(ordersCollection).doc(truckOrderId).update({
      'receiptDate': FieldValue.delete(),
      'receiptAmount': FieldValue.delete(),
      'receiptIssuer': FieldValue.delete(),
      'receiptUrl': FieldValue.delete(),
      'receiptImageBase64': FieldValue.delete(),
      'imageUrl': FieldValue.delete(),
      'pdfUrl': FieldValue.delete(),
      'lastUpdated': nowIso,
    });
    await _recordOrderHistory(
      truckOrderId,
      {'lastUpdated': nowIso},
      action: '領収書を削除',
      collection: ordersCollection,
    );

    if (rentacarInvoiceId != null && rentacarInvoiceId.trim().isNotEmpty) {
      await clearInvoiceReceipt(rentacarInvoiceId.trim());
    } else {
      final related = await getRelatedInvoicesForOrder(truckOrderId, const []);
      for (final inv in related) {
        final cat = inv.raw['invoiceCategory']?.toString().trim() ?? '';
        final company = inv.raw['myCompany']?.toString() ?? '';
        if (cat == 'rentacar' ||
            company.contains('ニッポンレンタカー') ||
            company.contains('レンタカー')) {
          await clearInvoiceReceipt(inv.id);
        }
      }
    }
  }

  /// 請求書・領収書カプセルに紐づいた領収書画像・証憑情報のみを削除する（カプセル自体は残す）
  Future<void> clearInvoiceReceipt(String invoiceId) async {
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final existing = await _getDocumentWithCollection(invoiceId);
    final targetCol = existing?.collection ?? invoicesCollection;
    await _firestore.collection(targetCol).doc(invoiceId).update({
      'receiptDate': FieldValue.delete(),
      'receiptAmount': FieldValue.delete(),
      'receiptIssuer': FieldValue.delete(),
      'receiptUrl': FieldValue.delete(),
      'receiptImageBase64': FieldValue.delete(),
      'invoiceImageBase64': FieldValue.delete(),
      'imageUrl': FieldValue.delete(),
      'invoiceImgPath': FieldValue.delete(),
      'lastUpdated': nowIso,
    });
    await _recordOrderHistory(
      invoiceId,
      {'lastUpdated': nowIso},
      action: '領収書・証憑を削除',
      collection: targetCol,
    );
  }

  /// 生データに領収書情報が含まれているか判定する
  static bool hasReceiptData(Map<String, dynamic> raw) {
    final url = raw['receiptUrl']?.toString().trim() ?? '';
    final image = raw['receiptImageBase64']?.toString().trim() ?? '';
    final date = raw['receiptDate']?.toString().trim() ?? '';
    final issuer = raw['receiptIssuer']?.toString().trim() ?? '';
    final amountRaw = raw['receiptAmount'];
    final hasAmount = amountRaw != null && amountRaw.toString().trim().isNotEmpty;
    return url.isNotEmpty ||
        image.isNotEmpty ||
        date.isNotEmpty ||
        issuer.isNotEmpty ||
        hasAmount;
  }

  /// 別のトラック予約に紐づいてしまった領収書（invoices または legacy 埋め込み）を、指定したトラック予約へ移動する
  Future<void> moveTruckReceipt({
    required String fromOrderId,
    required String toOrderId,
    String? invoiceId,
    bool markTargetAsPaid = true,
    bool updateTargetPrice = true,
  }) async {
    final sourceId = fromOrderId.trim();
    final targetId = toOrderId.trim();
    if (sourceId.isEmpty || targetId.isEmpty || sourceId == targetId) return;

    // 1. invoices コレクション上のレンタカー領収書が指定/紐付けされている場合は親リンクを付け替える
    String? targetInvoiceId =
        invoiceId?.trim().isNotEmpty == true ? invoiceId!.trim() : null;
    if (targetInvoiceId == null) {
      final related = await getRelatedInvoicesForOrder(sourceId, const []);
      final rentacarInv = related.where((inv) {
        final cat = inv.raw['invoiceCategory']?.toString().trim() ?? '';
        final company = inv.raw['myCompany']?.toString() ?? '';
        return cat == 'rentacar' ||
            company.contains('ニッポンレンタカー') ||
            company.contains('レンタカー');
      }).firstOrNull;
      targetInvoiceId = rentacarInv?.id;
    }

    if (targetInvoiceId != null && targetInvoiceId.isNotEmpty) {
      await linkInvoiceToTruckOrder(
        invoiceId: targetInvoiceId,
        newParentOrderId: targetId,
        previousParentOrderId: sourceId,
      );
      if (markTargetAsPaid) {
        await _firestore.collection(ordersCollection).doc(targetId).set(
          {
            'state': State.paid.name,
            'percentage': '100%',
            'lastUpdated': DateTime.now().toUtc().toIso8601String(),
          },
          SetOptions(merge: true),
        );
      }
      return;
    }

    // 2. 旧スキーマで orders に埋め込まれていた領収書データを invoices へ移行しつつ targetId へ連携
    final sourceRef = _firestore.collection(ordersCollection).doc(sourceId);
    final targetRef = _firestore.collection(ordersCollection).doc(targetId);

    final sourceSnap = await sourceRef.get();
    if (!sourceSnap.exists || sourceSnap.data() == null) {
      throw Exception('移動元のトラック予約が見つかりません ($sourceId)');
    }
    final targetSnap = await targetRef.get();
    if (!targetSnap.exists || targetSnap.data() == null) {
      throw Exception('移動先のトラック予約が見つかりません ($targetId)');
    }

    final sourceData = sourceSnap.data()!;
    if (!hasReceiptData(sourceData)) {
      throw Exception('移動元の予約に領収書情報が登録されていません。');
    }

    final receiptDate = sourceData['receiptDate']?.toString().trim() ?? '';
    final receiptIssuer = sourceData['receiptIssuer']?.toString().trim() ?? '';
    final receiptUrl = sourceData['receiptUrl']?.toString().trim() ?? '';

    int? parsedAmount;
    final rawAmount = sourceData['receiptAmount'];
    if (rawAmount is int) {
      parsedAmount = rawAmount;
    } else if (rawAmount is num) {
      parsedAmount = rawAmount.toInt();
    } else if (rawAmount != null) {
      parsedAmount =
          int.tryParse(rawAmount.toString().replaceAll(RegExp(r'[^0-9]'), ''));
    }

    final targetData = targetSnap.data()!;
    final targetState = markTargetAsPaid ? State.paid : State.unpaid;
    final effectiveDate = receiptDate.isNotEmpty
        ? receiptDate
        : (targetData['date']?.toString().trim() ?? '');
    final effectiveIssuer =
        receiptIssuer.isNotEmpty ? receiptIssuer : 'ニッポンレンタカー';
    final targetObjName = targetData['objectName']?.toString().trim() ?? '';

    await saveInvoiceAndLinkToOrder(
      invoice: InvoiceCapsule(
        myCompany: effectiveIssuer,
        invoiceDate: effectiveDate,
        totalAmount: parsedAmount ?? 0,
        invoiceImgPath: receiptUrl,
        relatedOrderId: targetId,
      ),
      order: OrderCapsule(
        state: targetState,
        percentage:
            '${(targetState.index / (State.values.length - 1) * 100).toInt()}%',
        date: effectiveDate,
        price: (updateTargetPrice && parsedAmount != null && parsedAmount > 0)
            ? parsedAmount.toString()
            : '不明',
        objectName: targetObjName.isNotEmpty
            ? targetObjName
            : '$effectiveIssuer 領収書',
        lastUpdated: DateTime.now(),
        reserver: targetData['reserver']?.toString().trim() ?? '',
        parentOrderId: targetId,
        capsuleType: 'invoice',
      ),
      parentOrderId: targetId,
      imageUrl: receiptUrl.isNotEmpty ? receiptUrl : null,
      invoiceCategory: 'rentacar',
    );

    final nowIso = DateTime.now().toUtc().toIso8601String();
    await sourceRef.update({
      'receiptDate': FieldValue.delete(),
      'receiptAmount': FieldValue.delete(),
      'receiptIssuer': FieldValue.delete(),
      'receiptUrl': FieldValue.delete(),
      'receiptImageBase64': FieldValue.delete(),
      'lastUpdated': nowIso,
    });
    invalidateOrdersCache([sourceId, targetId]);
  }

  /// トラック予約または請求書カプセルを削除し、相互参照もクリーンアップする
  Future<void> deleteOrderCapsule(
    String orderId, {
    required bool isInvoice,
    String parentOrderId = '',
    List<String> relatedInvoiceIds = const [],
  }) async {
    final batch = _firestore.batch();

    if (isInvoice) {
      final trimmedParent = parentOrderId.trim();
      if (trimmedParent.isNotEmpty) {
        final parentRef =
            _firestore.collection(ordersCollection).doc(trimmedParent);
        final parentSnap = await parentRef.get();
        if (parentSnap.exists) {
          final parentUpdate = <String, dynamic>{
            'relatedInvoiceIds': FieldValue.arrayRemove([orderId]),
          };
          if (parentSnap.data()?['rentacarInvoiceId']?.toString() == orderId) {
            parentUpdate['rentacarInvoiceId'] = FieldValue.delete();
          }
          batch.update(parentRef, parentUpdate);
        }
      }
      final invRef = _firestore.collection(invoicesCollection).doc(orderId);
      final invSnap = await invRef.get();
      if (invSnap.exists) {
        batch.delete(invRef);
      }
      final legacyOrdersRef =
          _firestore.collection(ordersCollection).doc(orderId);
      final legacySnap = await legacyOrdersRef.get();
      if (legacySnap.exists) {
        batch.delete(legacyOrdersRef);
      }
    } else {
      final Map<String, String> invoiceCollectionsById = {};
      for (final id in relatedInvoiceIds) {
        if (id.isNotEmpty && id != orderId) {
          final existing = await _getDocumentWithCollection(id);
          if (existing != null) {
            invoiceCollectionsById[id] = existing.collection;
          }
        }
      }

      for (final col in [invoicesCollection, ordersCollection]) {
        try {
          final querySnap = await _firestore
              .collection(col)
              .where('parentOrderId', isEqualTo: orderId)
              .get();
          for (final doc in querySnap.docs) {
            if (doc.id != orderId) {
              invoiceCollectionsById[doc.id] = col;
            }
          }
        } catch (e) {
          print('🔥 Firestore Query Unlink ($col) Error: $e');
        }
      }

      for (final entry in invoiceCollectionsById.entries) {
        final invRef =
            _firestore.collection(entry.value).doc(entry.key);
        batch.set(
          invRef,
          {
            'parentOrderId': '',
            'relatedOrderId': '',
          },
          SetOptions(merge: true),
        );
      }

      batch.delete(_firestore.collection(ordersCollection).doc(orderId));
    }

    await batch.commit();
    invalidateOrdersCache([orderId]);
  }

  /// 通帳照合用に全 OrderRecord（orders + invoices）を取得する（未払いを優先、日付降順・通常はキャッシュ利用）
  Future<List<OrderRecord>> getAllOrdersForMatching({
    bool forceRefresh = false,
  }) async {
    try {
      await Future.wait([
        _ensureCollectionCache(ordersCollection, forceRefresh: forceRefresh),
        _ensureCollectionCache(invoicesCollection, forceRefresh: forceRefresh),
      ]);

      final byId = <String, OrderRecord>{
        ..._ordersCache,
        ..._invoicesCache,
      };

      final records = byId.values.toList();
      records.sort((a, b) {
        final aUnpaid = a.capsule.state == State.unpaid ? 0 : 1;
        final bUnpaid = b.capsule.state == State.unpaid ? 0 : 1;
        if (aUnpaid != bUnpaid) return aUnpaid.compareTo(bUnpaid);

        final dateA = parseFlexibleDate(a.capsule.date);
        final dateB = parseFlexibleDate(b.capsule.date);
        if (dateA == null && dateB == null) return 0;
        if (dateA == null) return 1;
        if (dateB == null) return -1;
        return dateB.compareTo(dateA);
      });
      return records;
    } catch (e) {
      print('🔥 Firestore GetAllOrdersForMatching Error: $e');
      return [];
    }
  }

  /// 重複判定用に既存の入金記録（payment/matched/records と payment/unmatched/records）を日付_金額キーで取得する
  Future<Map<String, List<Map<String, dynamic>>>>
      getExistingPaymentRecordsByKey({bool forceRefresh = false}) async {
    final Map<String, List<Map<String, dynamic>>> byKey = {};

    void addRecord(String date, int amount, Map<String, dynamic> info) {
      if (date.isEmpty || amount <= 0) return;
      final key = '${date}_$amount';
      byKey.putIfAbsent(key, () => []).add(info);
    }

    final results = await Future.wait([
      getPaymentMatchedRecords(forceRefresh: forceRefresh),
      getPaymentUnmatchedRecords(forceRefresh: forceRefresh),
    ]);

    void collectList(List<Map<String, dynamic>> records, String sourceLabel) {
      for (final d in records) {
        final date = d['depositDate']?.toString() ?? '';
        final rawAmt = d['amount'];
        final amount = rawAmt is num
            ? rawAmt.toInt()
            : int.tryParse(rawAmt?.toString() ?? '') ?? 0;
        addRecord(date, amount, {
          'id': d['id']?.toString() ?? '',
          'source': sourceLabel,
          'institution': d['institution']?.toString() ?? '',
          'orderId': d['orderId']?.toString() ?? '',
          'orderObjectName': d['orderObjectName']?.toString() ?? '',
          'reason': d['reason']?.toString() ?? '',
        });
      }
    }

    collectList(results[0], 'matched');
    collectList(results[1], 'unmatched');

    return byKey;
  }

  /// 通帳明細と注文を 1対1 で確定し、orders と payment/matched/records を更新する
  Future<void> savePassbookMatch({
    required OrderRecord order,
    required String depositDate,
    required int amount,
    required String description,
    required String reason,
    required bool isManual,
    String? passbookImageUrl,
  }) async {
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final matchedRef = _firestore.collection('payment/matched/records').doc();
    final matchedDocId = matchedRef.id;
    final matchedDocPath = 'payment/matched/records/$matchedDocId';

    final batch = _firestore.batch();

    final orderRef = _firestore.collection(order.collection).doc(order.id);
    batch.set(
      orderRef,
      {
        'state': State.paid.name,
        'percentage': '100%',
        'paidAt': depositDate,
        'paidAmount': amount,
        'paidInstitution': description,
        'paymentMatchReason': reason,
        'matchedPaymentId': matchedDocId,
        'matchedPaymentPath': matchedDocPath,
        'isLineSent': false,
        'lastUpdated': nowIso,
      },
      SetOptions(merge: true),
    );

    if (order.capsule.isInvoice && order.capsule.parentOrderId.isNotEmpty) {
      final parentRef = _firestore
          .collection(ordersCollection)
          .doc(order.capsule.parentOrderId);
      final parentSnap = await parentRef.get();
      if (parentSnap.exists) {
        final cat = order.raw['invoiceCategory']?.toString().trim() ?? '';
        final company = order.raw['myCompany']?.toString() ?? '';
        final isRentacar = cat == 'rentacar' ||
            company.contains('ニッポンレンタカー') ||
            company.contains('レンタカー');
        batch.set(
          parentRef,
          {
            'lastPaidInvoiceId': order.id,
            'lastInvoicePaidAt': depositDate,
            if (isRentacar) ...{
              'state': State.paid.name,
              'percentage': '100%',
            },
            'lastUpdated': nowIso,
          },
          SetOptions(merge: true),
        );
      }
    }

    batch.set(matchedRef, {
      'orderId': order.id,
      'orderCollection': order.collection,
      'orderObjectName': order.capsule.objectName,
      'orderDate': order.capsule.date,
      'orderPrice': order.capsule.price,
      'depositDate': depositDate,
      'amount': amount,
      'institution': description,
      'confidence': isManual ? 'manual' : 'high',
      'confidenceScore': isManual ? '1.0' : '0.9',
      'reason': reason,
      'source': 'passbook',
      'matchedAt': nowIso,
      if (passbookImageUrl != null && passbookImageUrl.isNotEmpty)
        'passbookImageUrl': passbookImageUrl,
    });

    await batch.commit();
    invalidateOrdersCache([order.id, order.capsule.parentOrderId]);
    invalidatePaymentCache();
    await _recordOrderHistory(
      order.id,
      {
        'state': State.paid.name,
        'percentage': '100%',
        'paidAt': depositDate,
        'paidAmount': amount,
        'paidInstitution': description,
        'paymentMatchReason': reason,
        'matchedPaymentId': matchedDocId,
      },
      action: isManual ? '通帳照合（手動連携）' : '通帳照合（AI自動連携）',
      collection: order.collection,
    );
  }

  /// 未対応の通帳明細を payment/unmatched/records に保存する
  Future<void> savePassbookUnmatched({
    required String depositDate,
    required int amount,
    required String description,
    required String type,
    required String reason,
    String? passbookImageUrl,
  }) async {
    final nowIso = DateTime.now().toUtc().toIso8601String();
    await _firestore.collection('payment/unmatched/records').add({
      'depositDate': depositDate,
      'amount': amount,
      'institution': description,
      'type': type,
      'reason': reason,
      'source': 'passbook',
      'status': 'unmatched',
      'createdAt': nowIso,
      if (passbookImageUrl != null && passbookImageUrl.isNotEmpty)
        'passbookImageUrl': passbookImageUrl,
    });
    invalidatePaymentCache();
  }

  /// payment/matched/records の一覧を新しい順で取得する（通常はキャッシュ利用）
  Future<List<Map<String, dynamic>>> getPaymentMatchedRecords({
    bool forceRefresh = false,
  }) async {
    try {
      if (!forceRefresh) {
        _hydratePaymentCache(matched: true);
      }
      if (!forceRefresh &&
          _paymentMatchedCache != null &&
          _isCacheValid(
            _paymentMatchedFetchedAt,
            _paymentMatchedLatestUpdatedAt,
          )) {
        return List<Map<String, dynamic>>.from(_paymentMatchedCache!);
      }
      if (_paymentMatchedFetchFuture != null) {
        await _paymentMatchedFetchFuture;
        if (!forceRefresh && _paymentMatchedCache != null) {
          return List<Map<String, dynamic>>.from(_paymentMatchedCache!);
        }
      }

      final future = () async {
        final snap = await _getCollectionSnapshot(
          'payment/matched/records',
          forceServer: forceRefresh,
        );
        DateTime? maxUpdated;
        final list = snap.docs.map((doc) {
          final data = Map<String, dynamic>.from(doc.data());
          data['id'] = doc.id;
          maxUpdated = _maxDateTime(
            maxUpdated,
            _extractRecordUpdatedAt(data),
          );
          return data;
        }).toList();
        list.sort((a, b) {
          final dateA = a['depositDate']?.toString() ?? '';
          final dateB = b['depositDate']?.toString() ?? '';
          return dateB.compareTo(dateA);
        });
        _paymentMatchedCache = list;
        _paymentMatchedFetchedAt = DateTime.now();
        _paymentMatchedLatestUpdatedAt = maxUpdated;
        _paymentMatchedHydrated = true;
        _persistPaymentCache(matched: true);
      }();

      _paymentMatchedFetchFuture = future;
      try {
        await future;
      } finally {
        _paymentMatchedFetchFuture = null;
      }
      return List<Map<String, dynamic>>.from(_paymentMatchedCache ?? const []);
    } catch (e) {
      print('🔥 Firestore GetMatchedRecords Error: $e');
      return [];
    }
  }

  /// payment/unmatched/records の一覧を新しい順で取得する（通常はキャッシュ利用）
  Future<List<Map<String, dynamic>>> getPaymentUnmatchedRecords({
    bool forceRefresh = false,
  }) async {
    try {
      if (!forceRefresh) {
        _hydratePaymentCache(matched: false);
      }
      if (!forceRefresh &&
          _paymentUnmatchedCache != null &&
          _isCacheValid(
            _paymentUnmatchedFetchedAt,
            _paymentUnmatchedLatestUpdatedAt,
          )) {
        return List<Map<String, dynamic>>.from(_paymentUnmatchedCache!);
      }
      if (_paymentUnmatchedFetchFuture != null) {
        await _paymentUnmatchedFetchFuture;
        if (!forceRefresh && _paymentUnmatchedCache != null) {
          return List<Map<String, dynamic>>.from(_paymentUnmatchedCache!);
        }
      }

      final future = () async {
        final snap = await _getCollectionSnapshot(
          'payment/unmatched/records',
          forceServer: forceRefresh,
        );
        DateTime? maxUpdated;
        final list = snap.docs.map((doc) {
          final data = Map<String, dynamic>.from(doc.data());
          data['id'] = doc.id;
          maxUpdated = _maxDateTime(
            maxUpdated,
            _extractRecordUpdatedAt(data),
          );
          return data;
        }).toList();
        list.sort((a, b) {
          final dateA = a['depositDate']?.toString() ?? '';
          final dateB = b['depositDate']?.toString() ?? '';
          return dateB.compareTo(dateA);
        });
        _paymentUnmatchedCache = list;
        _paymentUnmatchedFetchedAt = DateTime.now();
        _paymentUnmatchedLatestUpdatedAt = maxUpdated;
        _paymentUnmatchedHydrated = true;
        _persistPaymentCache(matched: false);
      }();

      _paymentUnmatchedFetchFuture = future;
      try {
        await future;
      } finally {
        _paymentUnmatchedFetchFuture = null;
      }
      return List<Map<String, dynamic>>.from(_paymentUnmatchedCache ?? const []);
    } catch (e) {
      print('🔥 Firestore GetUnmatchedRecords Error: $e');
      return [];
    }
  }

  /// 未照合（payment/unmatched/records）の件数をリアルタイムで取得する
  Stream<int> getUnmatchedPaymentCountStream() {
    try {
      return _firestore
          .collection('payment/unmatched/records')
          .snapshots()
          .map((snap) => snap.docs.length);
    } catch (e) {
      print('🔥 Firestore Unmatched Count Stream Error: $e');
      return Stream.value(0);
    }
  }

  /// 未対応の入金記録を手動で1つまたは複数の注文へ紐づけ、matched へ移行する
  Future<void> promoteUnmatchedPaymentToOrders({
    required String unmatchedDocId,
    required List<OrderRecord> orders,
    required String depositDate,
    required int amount,
    required String institution,
    String? passbookImageUrl,
  }) async {
    if (orders.isEmpty) return;

    final reason = orders.length > 1
        ? '支払い履歴から手動で複数紐づけ (${orders.length}件)'
        : '支払い履歴から手動で紐づけ';

    for (final order in orders) {
      await savePassbookMatch(
        order: order,
        depositDate: depositDate,
        amount: amount,
        description: institution,
        reason: reason,
        isManual: true,
        passbookImageUrl: passbookImageUrl,
      );
    }
    await _firestore
        .collection('payment/unmatched/records')
        .doc(unmatchedDocId)
        .delete();
    invalidateOrdersCache(orders.map((o) => o.id));
    invalidatePaymentCache();
  }

  static State _parseState(dynamic raw) {
    final name = raw?.toString().trim() ?? '';
    return State.values.firstWhere(
      (s) => s.name == name,
      orElse: () => State.unknown,
    );
  }

  static int? _parsePositiveAmount(dynamic raw) {
    if (raw == null) return null;
    if (raw is int) return raw > 0 ? raw : null;
    if (raw is num) {
      final v = raw.toInt();
      return v > 0 ? v : null;
    }
    final cleaned = raw.toString().replaceAll(RegExp(r'[^0-9]'), '');
    if (cleaned.isEmpty) return null;
    final parsed = int.tryParse(cleaned);
    return (parsed != null && parsed > 0) ? parsed : null;
  }

  static bool _isMeaningfulValue(String key, dynamic val) {
    if (val == null) return false;
    if (val is String) {
      final trimmed = val.trim();
      if (trimmed.isEmpty) return false;
      if (key == 'price' && (trimmed == '不明' || trimmed == '0')) {
        return false;
      }
      return true;
    }
    if (val is num) {
      if (key == 'totalAmount' ||
          key == 'receiptAmount' ||
          key == 'paidAmount') {
        return val > 0;
      }
      return true;
    }
    if (val is List) return val.isNotEmpty;
    if (val is Map) return val.isNotEmpty;
    return true;
  }

  static _ParsedDateTime? _parseExactDateTime(String? raw) {
    if (raw == null) return null;
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;

    if (RegExp(r'(?:Z|[+-]\d{2}:?\d{2})$', caseSensitive: false)
        .hasMatch(trimmed)) {
      final dt = DateTime.tryParse(trimmed);
      if (dt == null) return null;
      final utc = dt.toUtc();
      return _ParsedDateTime(
        year: utc.year,
        month: utc.month,
        day: utc.day,
        hasTime: true,
        hour: utc.hour,
        minute: utc.minute,
        second: utc.second,
        isUtc: true,
      );
    }

    final match = RegExp(
      r'^(\d{4})[年/\-.](\d{1,2})[月/\-.](\d{1,2})日?(?:(?:[T\s]+)(\d{1,2}):(\d{2})(?::(\d{2})(?:\.\d+)?)?)?$',
    ).firstMatch(trimmed);
    if (match == null) return null;

    final year = int.tryParse(match.group(1)!);
    final month = int.tryParse(match.group(2)!);
    final day = int.tryParse(match.group(3)!);
    if (year == null || month == null || day == null) return null;

    final dateCheck = DateTime.utc(year, month, day);
    if (dateCheck.year != year ||
        dateCheck.month != month ||
        dateCheck.day != day) {
      return null;
    }

    final hourStr = match.group(4);
    final minuteStr = match.group(5);
    if (hourStr == null || minuteStr == null) {
      return _ParsedDateTime(
        year: year,
        month: month,
        day: day,
        hasTime: false,
      );
    }

    final hour = int.tryParse(hourStr);
    final minute = int.tryParse(minuteStr);
    final second = match.group(6) != null ? int.tryParse(match.group(6)!) : 0;
    if (hour == null ||
        minute == null ||
        second == null ||
        hour < 0 ||
        hour > 23 ||
        minute < 0 ||
        minute > 59 ||
        second < 0 ||
        second > 59) {
      return null;
    }

    return _ParsedDateTime(
      year: year,
      month: month,
      day: day,
      hasTime: true,
      hour: hour,
      minute: minute,
      second: second,
    );
  }

  static bool _hasExactSameDateTimeFields({
    required String? aDate,
    required String? bDate,
    String? aDeparture,
    String? bDeparture,
    String? aReturn,
    String? bReturn,
  }) {
    final parsedA = _parseExactDateTime(aDate);
    final parsedB = _parseExactDateTime(bDate);
    if (parsedA == null || parsedB == null || parsedA != parsedB) {
      return false;
    }

    bool matchesOptionalField(String? valA, String? valB) {
      final trimmedA = valA?.trim() ?? '';
      final trimmedB = valB?.trim() ?? '';
      if (trimmedA.isEmpty || trimmedB.isEmpty) {
        return true;
      }
      final pA = _parseExactDateTime(trimmedA);
      final pB = _parseExactDateTime(trimmedB);
      if (pA != null && pB != null) {
        return pA == pB;
      }
      return trimmedA == trimmedB;
    }

    if (!matchesOptionalField(aDeparture, bDeparture)) return false;
    if (!matchesOptionalField(aReturn, bReturn)) return false;
    return true;
  }

  /// 2つのレコードの日時が完全に一致しているかを判定する
  static bool hasExactSameDateTime(OrderRecord a, OrderRecord b) {
    final aDate = a.capsule.date.trim().isNotEmpty
        ? a.capsule.date
        : a.raw['date']?.toString();
    final bDate = b.capsule.date.trim().isNotEmpty
        ? b.capsule.date
        : b.raw['date']?.toString();
    return _hasExactSameDateTimeFields(
      aDate: aDate,
      bDate: bDate,
      aDeparture: a.raw['departureDate']?.toString(),
      bDeparture: b.raw['departureDate']?.toString(),
      aReturn: a.raw['returnDate']?.toString(),
      bReturn: b.raw['returnDate']?.toString(),
    );
  }

  /// 2つのドキュメントデータの日時が完全に一致しているかを判定する
  static bool hasExactSameDateTimeRaw(
    Map<String, dynamic> a,
    Map<String, dynamic> b,
  ) {
    return _hasExactSameDateTimeFields(
      aDate: a['date']?.toString(),
      bDate: b['date']?.toString(),
      aDeparture: a['departureDate']?.toString(),
      bDeparture: b['departureDate']?.toString(),
      aReturn: a['returnDate']?.toString(),
      bReturn: b['returnDate']?.toString(),
    );
  }

  /// 同一オーダーの重複エントリ候補を検出し、スコア順で返す（日時が完全に一致する場合のみ対象）
  static List<DuplicateOrderCandidate> findPotentialDuplicateOrders(
    OrderRecord current,
    List<OrderRecord> allOrders,
  ) {
    final currentName = current.capsule.objectName.trim().toLowerCase();
    final currentAmount = _parsePositiveAmount(current.capsule.price) ??
        _parsePositiveAmount(current.raw['totalAmount']) ??
        _parsePositiveAmount(current.raw['receiptAmount']);
    final currentReserver = current.capsule.reserver.trim().toLowerCase();
    final currentCarType =
        (current.raw['carType']?.toString() ?? '').trim().toLowerCase();

    final candidates = <DuplicateOrderCandidate>[];
    for (final other in allOrders) {
      if (other.id == current.id) continue;
      if (!hasExactSameDateTime(current, other)) continue;

      int score = 40;
      final reasons = <String>['日時一致'];

      if (other.capsule.capsuleType == current.capsule.capsuleType) {
        score += 10;
      }

      final otherName = other.capsule.objectName.trim().toLowerCase();
      if (currentName.isNotEmpty && otherName.isNotEmpty) {
        if (currentName == otherName) {
          score += 40;
          reasons.add('案件名一致');
        } else if (currentName.contains(otherName) ||
            otherName.contains(currentName)) {
          score += 25;
          reasons.add('案件名類似');
        }
      }

      final otherAmount = _parsePositiveAmount(other.capsule.price) ??
          _parsePositiveAmount(other.raw['totalAmount']) ??
          _parsePositiveAmount(other.raw['receiptAmount']);
      if (currentAmount != null &&
          otherAmount != null &&
          currentAmount == otherAmount) {
        score += 30;
        reasons.add('金額一致');
      }

      final otherReserver = other.capsule.reserver.trim().toLowerCase();
      if (currentReserver.isNotEmpty &&
          otherReserver.isNotEmpty &&
          currentReserver == otherReserver) {
        score += 10;
        reasons.add('予約者一致');
      }

      final otherCarType =
          (other.raw['carType']?.toString() ?? '').trim().toLowerCase();
      if (currentCarType.isNotEmpty &&
          otherCarType.isNotEmpty &&
          currentCarType == otherCarType) {
        score += 10;
      }

      candidates.add(DuplicateOrderCandidate(
        record: other,
        score: score,
        matchReasons: reasons,
      ));
    }

    candidates.sort((a, b) => b.score.compareTo(a.score));
    return candidates;
  }

  /// 2つのオーダードキュメントをマージしたデータを構築する（targetData を優先し、欠損項目を sourceData で補完）
  static Map<String, dynamic> buildMergedOrderData(
    Map<String, dynamic> targetData,
    Map<String, dynamic> sourceData, {
    required String targetId,
    String? sourceId,
    String? nowIso,
  }) {
    final effectiveNow = nowIso ?? DateTime.now().toUtc().toIso8601String();
    final merged = Map<String, dynamic>.from(targetData);

    const skippedKeys = <String>{
      'id',
      'createdAt',
      'lastUpdated',
      'relatedInvoiceIds',
      'parentOrderId',
      'relatedOrderId',
      'state',
      'percentage',
      'isLineSent',
    };

    for (final entry in sourceData.entries) {
      if (skippedKeys.contains(entry.key)) continue;
      if (!_isMeaningfulValue(entry.key, merged[entry.key]) &&
          _isMeaningfulValue(entry.key, entry.value)) {
        merged[entry.key] = entry.value;
      }
    }

    final targetState = _parseState(targetData['state']);
    final sourceState = _parseState(sourceData['state']);
    final mergedState =
        targetState.index >= sourceState.index ? targetState : sourceState;
    final percentage = mergedState == State.unknown
        ? '0%'
        : '${(mergedState.index / (State.values.length - 1) * 100).toInt()}%';

    final Set<String> relatedIds = <String>{};
    for (final rawList in [
      targetData['relatedInvoiceIds'],
      sourceData['relatedInvoiceIds'],
    ]) {
      if (rawList is List) {
        for (final item in rawList) {
          final s = item?.toString().trim() ?? '';
          if (s.isNotEmpty && s != targetId && s != sourceId) {
            relatedIds.add(s);
          }
        }
      }
    }

    String pickRef(String key) {
      final t = (targetData[key]?.toString() ?? '').trim();
      if (t.isNotEmpty && t != targetId && t != sourceId) return t;
      final s = (sourceData[key]?.toString() ?? '').trim();
      if (s.isNotEmpty && s != targetId && s != sourceId) return s;
      return '';
    }

    final bool shouldResetLineSent = mergedState != targetState &&
        (mergedState == State.unpaid || mergedState == State.paid);

    merged['id'] = targetId;
    merged['state'] = mergedState.name;
    merged['percentage'] = percentage;
    merged['lastUpdated'] = effectiveNow;
    merged['relatedInvoiceIds'] = relatedIds.toList();
    merged['parentOrderId'] = pickRef('parentOrderId');
    merged['relatedOrderId'] = pickRef('relatedOrderId');
    merged['isLineSent'] = shouldResetLineSent
        ? false
        : (targetData['isLineSent'] ?? sourceData['isLineSent'] ?? false);

    return merged;
  }

  /// 同一オーダーに対して作成された2つのエントリ（sourceOrderId -> targetOrderId）をマージし、統合元を削除する
  Future<void> mergeOrders({
    required String targetOrderId,
    required String sourceOrderId,
  }) async {
    final targetId = targetOrderId.trim();
    final sourceId = sourceOrderId.trim();
    if (targetId.isEmpty || sourceId.isEmpty || targetId == sourceId) {
      throw ArgumentError('マージ対象とマージ先の注文IDが不正です。');
    }

    final targetFound = await _getDocumentWithCollection(targetId);
    if (targetFound == null) {
      throw Exception('統合先の注文が見つかりません ($targetId)');
    }
    final sourceFound = await _getDocumentWithCollection(sourceId);
    if (sourceFound == null) {
      throw Exception('統合元の注文が見つかりません ($sourceId)');
    }

    final targetRef =
        _firestore.collection(targetFound.collection).doc(targetId);
    final sourceRef =
        _firestore.collection(sourceFound.collection).doc(sourceId);

    final targetData = targetFound.data;
    final sourceData = sourceFound.data;
    if (!hasExactSameDateTimeRaw(targetData, sourceData)) {
      throw ArgumentError('日時が完全に一致するエントリのみマージできます。');
    }
    final nowIso = DateTime.now().toUtc().toIso8601String();

    final mergedData = buildMergedOrderData(
      targetData,
      sourceData,
      targetId: targetId,
      sourceId: sourceId,
      nowIso: nowIso,
    );

    final Set<String> relatedIds = Set<String>.from(
      (mergedData['relatedInvoiceIds'] as List?)?.map((e) => e.toString()) ??
          const <String>[],
    );

    final batch = _firestore.batch();

    // 統合元が別の親注文に紐づいていた場合は親側の relatedInvoiceIds から除去
    final sourceParentId =
        (sourceData['parentOrderId']?.toString() ?? '').trim();
    if (sourceParentId.isNotEmpty &&
        sourceParentId != targetId &&
        sourceParentId != sourceId) {
      final oldParentRef =
          _firestore.collection(ordersCollection).doc(sourceParentId);
      final oldParentSnap = await oldParentRef.get();
      if (oldParentSnap.exists) {
        final parentUpdate = <String, dynamic>{
          'relatedInvoiceIds': FieldValue.arrayRemove([sourceId]),
          'lastUpdated': nowIso,
        };
        if (oldParentSnap.data()?['rentacarInvoiceId']?.toString() ==
            sourceId) {
          parentUpdate['rentacarInvoiceId'] = FieldValue.delete();
        }
        batch.update(oldParentRef, parentUpdate);
      }
    }

    // 統合元を親として参照していた請求書カプセルを統合先へ付け替え（invoices + orders 双方）
    for (final col in [invoicesCollection, ordersCollection]) {
      try {
        final childInvoicesSnap = await _firestore
            .collection(col)
            .where('parentOrderId', isEqualTo: sourceId)
            .get();
        for (final doc in childInvoicesSnap.docs) {
          if (doc.id == targetId || doc.id == sourceId) continue;
          relatedIds.add(doc.id);
          batch.set(
            doc.reference,
            {
              'parentOrderId': targetId,
              'relatedOrderId': targetId,
              'lastUpdated': nowIso,
            },
            SetOptions(merge: true),
          );
        }
      } catch (e) {
        print('🔥 Firestore Merge Child Invoices ($col) Query Error: $e');
      }
    }

    // 統合元に紐づいていた入金照合レコードを統合先へ付け替え
    try {
      final paymentSnap = await _firestore
          .collection('payment/matched/records')
          .where('orderId', isEqualTo: sourceId)
          .get();
      for (final doc in paymentSnap.docs) {
        batch.set(
          doc.reference,
          {
            'orderId': targetId,
            'orderCollection': targetFound.collection,
            'orderObjectName': mergedData['objectName']?.toString() ?? '',
            'lastUpdated': nowIso,
          },
          SetOptions(merge: true),
        );
      }
    } catch (e) {
      print('🔥 Firestore Merge Payment Records Query Error: $e');
    }

    mergedData['relatedInvoiceIds'] = relatedIds.toList();
    batch.set(targetRef, mergedData, SetOptions(merge: true));
    batch.delete(sourceRef);
    await batch.commit();
    invalidateOrdersCache([targetId, sourceId]);
    invalidatePaymentCache();

    await _recordOrderHistory(
      targetId,
      {
        'mergedFromOrderId': sourceId,
        'mergedSourceObjectName': sourceData['objectName']?.toString() ?? '',
        'mergedSourceDate': sourceData['date']?.toString() ?? '',
        'state': mergedData['state'],
        'price': mergedData['price'],
        'lastUpdated': nowIso,
      },
      action: '重複エントリをマージ',
      collection: targetFound.collection,
    );
  }

  // 新規ドキュメントとしてデータを追加する（ID自動生成）
  Future<void> addOrder(Map<String, dynamic> orderData,String collectionName) async {
    try {
      await _firestore.collection(collectionName).add(orderData);
      invalidateOrdersCache();
    } catch (e) {
      print('Firestore AddOrder Error: $e');
    }
  }

  // 指定したIDのドキュメントを作成または上書きする
  Future<void> setOrder(String id, Map<String, dynamic> orderData,String collectionName) async {
    try {
      await _firestore.collection(collectionName).doc(id).set(orderData);
      invalidateOrdersCache([id]);
    } catch (e) {
      print('Firestore SetOrder Error: $e');
    }
  }
}