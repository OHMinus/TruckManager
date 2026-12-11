import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:shared/capsules.dart';
import 'package:firebase_core/firebase_core.dart';

class OrderRecord {
  final String id;
  final OrderCapsule capsule;
  final Map<String, dynamic> raw;

  const OrderRecord({
    required this.id,
    required this.capsule,
    required this.raw,
  });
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

class FirestoreService {
  final FirebaseFirestore _firestore = FirebaseFirestore.instanceFor(
    app: Firebase.app(),
    databaseId: 'truck',
  );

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
  }) async {
    try {
      final historyData = Map<String, dynamic>.from(data);
      historyData.remove('invoiceImageBase64');
      historyData.remove('receiptImageBase64');
      historyData['updatedAt'] = DateTime.now().toUtc().toIso8601String();
      if (action != null && action.isNotEmpty) {
        historyData['action'] = action;
      }
      await _firestore
          .collection('orders')
          .doc(orderId)
          .collection(_historySubCollection)
          .add(historyData);
    } catch (e) {
      print('🔥 Firestore RecordHistory Error: $e');
    }
  }

  /// 予約・請求書ドキュメントの更新履歴を新しい順で取得する
  Future<List<Map<String, dynamic>>> getOrderHistory(String orderId) async {
    final Map<String, Map<String, dynamic>> byId = {};
    final candidateCollections = <String>{
      _historySubCollection,
      'history',
      'test',
    };

    for (final subCol in candidateCollections) {
      try {
        final snap = await _firestore
            .collection('orders')
            .doc(orderId)
            .collection(subCol)
            .get();
        for (final doc in snap.docs) {
          final data = _normalizeDocData(doc.id, doc.data());
          data['_subCollection'] = subCol;
          byId['$subCol/${doc.id}'] = data;
        }
      } catch (e) {
        print('🔥 Firestore GetOrderHistory ($subCol) Error: $e');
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

  Map<String, dynamic> _normalizeDocData(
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
    try {
      return _firestore.collection('orders').snapshots().map((snapshot) {
        return snapshot.docs.map((doc) {
          final data = _normalizeDocData(doc.id, doc.data());
          return OrderCapsule.fromJson(data);
        }).toList();
      });
    } catch (e, stackTrace) {
      print('🔥 Firestore Stream Error: $e');
      return Stream.value([]);
    }
  }

  Stream<List<OrderRecord>> getOrderRecordsStream() {
    try {
      return _firestore.collection('orders').snapshots().map((snapshot) {
        return snapshot.docs.map((doc) {
          final data = _normalizeDocData(doc.id, doc.data());
          return OrderRecord(
            id: doc.id,
            capsule: OrderCapsule.fromJson(data),
            raw: data,
          );
        }).toList();
      });
    } catch (e) {
      print('🔥 Firestore Record Stream Error: $e');
      return Stream.value([]);
    }
  }

  Future<Map<String, dynamic>?> getOrderById(String id) async {
    try {
      final doc = await _firestore.collection('orders').doc(id).get();
      if (doc.exists && doc.data() != null) {
        return _normalizeDocData(doc.id, doc.data()!);
      }
    } catch (e, stackTrace) {
      print('🔥 Firestore GetOrder Error: $e');
    }
    return null;
  }

  Future<OrderCapsule?> getOrderCapById(String id) async {
    return getOrderById(id).then((data) {
      if (data != null) {
        return OrderCapsule.fromJson(data);
      }
      return null;
    });
  }

  Future<OrderRecord?> getOrderRecordById(String id) async {
    final raw = await getOrderById(id);
    if (raw == null) return null;
    return OrderRecord(
      id: raw['id']?.toString() ?? id,
      capsule: OrderCapsule.fromJson(raw),
      raw: raw,
    );
  }

  /// トラック予約カプセル（capsuleType != 'invoice'）を日付降順で取得する
  Future<List<OrderRecord>> getTruckOrders() async {
    try {
      final snapshot = await _firestore.collection('orders').get();
      final records = snapshot.docs
          .map((doc) {
            final data = _normalizeDocData(doc.id, doc.data());
            return OrderRecord(
              id: doc.id,
              capsule: OrderCapsule.fromJson(data),
              raw: data,
            );
          })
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

  /// 請求書・領収書カプセルを保存（または更新）し、親トラック予約がある場合は双方向に連携する
  Future<String> saveInvoiceAndLinkToOrder({
    String? existingOrderId,
    required InvoiceCapsule invoice,
    required OrderCapsule order,
    String? parentOrderId,
    String previousParentOrderId = '',
    String? invoiceImageBase64,
    String? imageUrl,
    String? memo,
  }) async {
    final isNew = existingOrderId == null || existingOrderId.trim().isEmpty;
    final docRef = isNew
        ? _firestore.collection('orders').doc()
        : _firestore.collection('orders').doc(existingOrderId.trim());
    final docId = docRef.id;
    final effectiveParentId = (parentOrderId ?? '').trim();
    final trimmedPrevParent = previousParentOrderId.trim();
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final isPaid = order.state == State.paid;
    final effectiveDate =
        order.date.isNotEmpty ? order.date : invoice.invoiceDate;

    bool shouldResetLineSent = isNew;
    if (!isNew && isPaid) {
      final existingSnap = await docRef.get();
      final prevState = existingSnap.data()?['state']?.toString();
      if (prevState != State.paid.name) {
        shouldResetLineSent = true;
      }
    }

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
      'lastUpdated': (order.lastUpdated ?? DateTime.now()).toUtc().toIso8601String(),
      'reserver': order.reserver,
      'parentOrderId': effectiveParentId,
      'capsuleType': 'invoice',
      'clientName': invoice.clientName,
      'myCompany': invoice.myCompany,
      'invoiceDate': invoice.invoiceDate,
      'totalAmount': invoice.totalAmount,
      'invoiceNumber': invoice.invoiceNumber,
      'invoiceImgPath': invoice.invoiceImgPath,
      'relatedOrderId': effectiveParentId,
      if (shouldResetLineSent) 'isLineSent': false,
      if (isNew) ...{
        'createdAt': nowIso,
        'url': order.url,
        'BGColor': order.BGColor,
        'relatedInvoiceIds': <String>[],
      },
      if (invoiceImageBase64 != null && invoiceImageBase64.isNotEmpty)
        'invoiceImageBase64': invoiceImageBase64,
      if (imageUrl != null && imageUrl.isNotEmpty) 'imageUrl': imageUrl,
      if (memo != null && memo.trim().isNotEmpty) 'memo': memo.trim(),
      // トラックカプセルの領収書スキーマに準拠させる
      if (isPaid) ...{
        if (effectiveDate.isNotEmpty) 'receiptDate': effectiveDate,
        'receiptAmount': invoice.totalAmount,
        if (invoice.myCompany.trim().isNotEmpty)
          'receiptIssuer': invoice.myCompany.trim(),
        if (imageUrl != null && imageUrl.isNotEmpty) 'receiptUrl': imageUrl,
        if (invoiceImageBase64 != null && invoiceImageBase64.isNotEmpty)
          'receiptImageBase64': invoiceImageBase64,
      },
    };

    final batch = _firestore.batch();
    batch.set(docRef, data, SetOptions(merge: true));

    if (!isNew &&
        trimmedPrevParent.isNotEmpty &&
        trimmedPrevParent != effectiveParentId) {
      final prevRef = _firestore.collection('orders').doc(trimmedPrevParent);
      final prevSnap = await prevRef.get();
      if (prevSnap.exists) {
        batch.update(prevRef, {
          'relatedInvoiceIds': FieldValue.arrayRemove([docId]),
        });
      }
    }

    if (effectiveParentId.isNotEmpty) {
      final parentRef = _firestore.collection('orders').doc(effectiveParentId);
      batch.set(
        parentRef,
        {
          'relatedInvoiceIds': FieldValue.arrayUnion([docId]),
        },
        SetOptions(merge: true),
      );
    }

    await batch.commit();
    await _recordOrderHistory(
      docId,
      data,
      action: isNew ? '領収書・請求書を登録' : '領収書・請求書を更新',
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

    final batch = _firestore.batch();

    if (trimmedPrev.isNotEmpty && trimmedPrev != trimmedNew) {
      final prevRef = _firestore.collection('orders').doc(trimmedPrev);
      final prevSnap = await prevRef.get();
      if (prevSnap.exists) {
        batch.update(prevRef, {
          'relatedInvoiceIds': FieldValue.arrayRemove([invoiceId]),
        });
      }
    }

    final invoiceRef = _firestore.collection('orders').doc(invoiceId);
    batch.set(
      invoiceRef,
      {
        'parentOrderId': trimmedNew,
        'relatedOrderId': trimmedNew,
      },
      SetOptions(merge: true),
    );

    if (trimmedNew.isNotEmpty) {
      final newRef = _firestore.collection('orders').doc(trimmedNew);
      batch.set(
        newRef,
        {
          'relatedInvoiceIds': FieldValue.arrayUnion([invoiceId]),
        },
        SetOptions(merge: true),
      );
    }

    await batch.commit();
    await _recordOrderHistory(
      invoiceId,
      {
        'parentOrderId': trimmedNew,
        'relatedOrderId': trimmedNew,
      },
      action: trimmedNew.isEmpty ? 'トラック予約との連携を解除' : 'トラック予約と連携',
    );
  }

  /// トラック予約に紐づくすべての請求書カプセルを取得する（relatedInvoiceIds と parentOrderId クエリを統合）
  Future<List<OrderRecord>> getRelatedInvoicesForOrder(
    String truckOrderId,
    List<String> relatedInvoiceIds,
  ) async {
    final Map<String, OrderRecord> byId = {};

    try {
      final querySnap = await _firestore
          .collection('orders')
          .where('parentOrderId', isEqualTo: truckOrderId)
          .get();
      for (final doc in querySnap.docs) {
        if (doc.id == truckOrderId) continue;
        final data = _normalizeDocData(doc.id, doc.data());
        byId[doc.id] = OrderRecord(
          id: doc.id,
          capsule: OrderCapsule.fromJson(data),
          raw: data,
        );
      }
    } catch (e) {
      print('🔥 Firestore Query Related Invoices Error: $e');
    }

    for (final invoiceId in relatedInvoiceIds) {
      if (invoiceId.isEmpty ||
          invoiceId == truckOrderId ||
          byId.containsKey(invoiceId)) {
        continue;
      }
      final record = await getOrderRecordById(invoiceId);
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

  /// トラック予約カプセルに領収書情報（URL・画像・金額・支払済み状態）を紐づけて更新する
  Future<void> attachReceiptToTruckOrder({
    required String truckOrderId,
    required String receiptDate,
    required int amount,
    required String issuer,
    String? receiptUrl,
    String? receiptImageBase64,
    bool markAsPaid = true,
    bool updatePrice = true,
  }) async {
    final updateData = <String, dynamic>{
      'receiptDate': receiptDate,
      'receiptAmount': amount,
      'lastUpdated': DateTime.now().toUtc().toIso8601String(),
      if (issuer.isNotEmpty) 'receiptIssuer': issuer,
      if (receiptUrl != null && receiptUrl.isNotEmpty) 'receiptUrl': receiptUrl,
      if (receiptImageBase64 != null && receiptImageBase64.isNotEmpty)
        'receiptImageBase64': receiptImageBase64,
      if (updatePrice && amount > 0) 'price': amount.toString(),
      if (markAsPaid) ...{
        'state': State.paid.name,
        'percentage': '100%',
        'isLineSent': false,
      },
    };

    await _firestore
        .collection('orders')
        .doc(truckOrderId)
        .set(updateData, SetOptions(merge: true));
    await _recordOrderHistory(
      truckOrderId,
      updateData,
      action: '領収書を登録',
    );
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
    final newDocRef = _firestore.collection('orders').doc();
    final newId = newDocRef.id;
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final percentage = state == State.unknown
        ? '0%'
        : '${(state.index / (State.values.length - 1) * 100).toInt()}%';

    final data = <String, dynamic>{
      'id': newId,
      'state': state.name,
      'percentage': percentage,
      'date': date.trim(),
      'price': price.trim().isNotEmpty ? price.trim() : '不明',
      'objectName': objectName.trim(),
      'lastUpdated': nowIso,
      'createdAt': nowIso,
      'url': '',
      'reserver': reserver.trim(),
      'BGColor': '',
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
    return newId;
  }

  /// トラック予約カプセルを新規作成または更新し、ドキュメント ID を返す
  Future<String> upsertTruckOrder({
    String? existingOrderId,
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
    String? receiptImageBase64,
    String? imageUrl,
  }) async {
    final isNew = existingOrderId == null || existingOrderId.trim().isEmpty;
    final docRef = isNew
        ? _firestore.collection('orders').doc()
        : _firestore.collection('orders').doc(existingOrderId.trim());
    final docId = docRef.id;
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final percentage = state == State.unknown
        ? '0%'
        : '${(state.index / (State.values.length - 1) * 100).toInt()}%';

    bool shouldResetLineSent = isNew;
    if (!isNew && state == State.paid) {
      final existingSnap = await docRef.get();
      final prevState = existingSnap.data()?['state']?.toString();
      if (prevState != State.paid.name) {
        shouldResetLineSent = true;
      }
    }

    final data = <String, dynamic>{
      'id': docId,
      'state': state.name,
      'percentage': percentage,
      'date': date.trim(),
      'price': price.trim().isNotEmpty ? price.trim() : '不明',
      'objectName': objectName.trim(),
      'lastUpdated': nowIso,
      'reserver': reserver.trim(),
      'capsuleType': 'truck',
      if (shouldResetLineSent) 'isLineSent': false,
      if (isNew) ...{
        'createdAt': nowIso,
        'url': '',
        'BGColor': '',
        'parentOrderId': '',
        'relatedInvoiceIds': <String>[],
      },
      if (carType.trim().isNotEmpty) 'carType': carType.trim(),
      if (pickupLocation.trim().isNotEmpty)
        'pickupLocation': pickupLocation.trim(),
      if (departureDate.trim().isNotEmpty)
        'departureDate': departureDate.trim(),
      if (returnDate.trim().isNotEmpty) 'returnDate': returnDate.trim(),
      if (receiptDate.trim().isNotEmpty) 'receiptDate': receiptDate.trim(),
      if (receiptAmount != null) 'receiptAmount': receiptAmount,
      if (receiptIssuer.trim().isNotEmpty)
        'receiptIssuer': receiptIssuer.trim(),
      if (receiptUrl != null && receiptUrl.isNotEmpty) 'receiptUrl': receiptUrl,
      if (receiptImageBase64 != null && receiptImageBase64.isNotEmpty)
        'receiptImageBase64': receiptImageBase64,
      if (imageUrl != null && imageUrl.isNotEmpty) 'imageUrl': imageUrl,
    };

    await docRef.set(data, SetOptions(merge: true));
    await _recordOrderHistory(
      docId,
      data,
      action: isNew ? '予約を手動作成' : '予約を更新',
    );
    return docId;
  }

  /// トラック予約に紐づいた領収書情報のみを削除する（予約自体は残す）
  Future<void> clearTruckReceipt(String truckOrderId) async {
    final nowIso = DateTime.now().toUtc().toIso8601String();
    await _firestore.collection('orders').doc(truckOrderId).update({
      'receiptDate': FieldValue.delete(),
      'receiptAmount': FieldValue.delete(),
      'receiptIssuer': FieldValue.delete(),
      'receiptUrl': FieldValue.delete(),
      'receiptImageBase64': FieldValue.delete(),
      'lastUpdated': nowIso,
    });
    await _recordOrderHistory(
      truckOrderId,
      {'lastUpdated': nowIso},
      action: '領収書を削除',
    );
  }

  /// 請求書・領収書カプセルに紐づいた領収書画像・証憑情報のみを削除する（カプセル自体は残す）
  Future<void> clearInvoiceReceipt(String invoiceId) async {
    final nowIso = DateTime.now().toUtc().toIso8601String();
    await _firestore.collection('orders').doc(invoiceId).update({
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

  /// 別のトラック予約に紐づいてしまった領収書情報を、指定したトラック予約へ移動（手動連携）する
  Future<void> moveTruckReceipt({
    required String fromOrderId,
    required String toOrderId,
    bool markTargetAsPaid = true,
    bool updateTargetPrice = true,
  }) async {
    final sourceId = fromOrderId.trim();
    final targetId = toOrderId.trim();
    if (sourceId.isEmpty || targetId.isEmpty || sourceId == targetId) return;

    final sourceRef = _firestore.collection('orders').doc(sourceId);
    final targetRef = _firestore.collection('orders').doc(targetId);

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
    final receiptImageBase64 =
        sourceData['receiptImageBase64']?.toString().trim() ?? '';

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

    final nowIso = DateTime.now().toUtc().toIso8601String();
    final targetUpdate = <String, dynamic>{
      'lastUpdated': nowIso,
      if (receiptDate.isNotEmpty) 'receiptDate': receiptDate,
      if (parsedAmount != null) 'receiptAmount': parsedAmount,
      if (receiptIssuer.isNotEmpty) 'receiptIssuer': receiptIssuer,
      if (receiptUrl.isNotEmpty) 'receiptUrl': receiptUrl,
      if (receiptImageBase64.isNotEmpty)
        'receiptImageBase64': receiptImageBase64,
      if (updateTargetPrice && parsedAmount != null && parsedAmount > 0)
        'price': parsedAmount.toString(),
      if (markTargetAsPaid) ...{
        'state': State.paid.name,
        'percentage': '100%',
        'isLineSent': false,
      },
    };

    final batch = _firestore.batch();
    batch.set(targetRef, targetUpdate, SetOptions(merge: true));
    batch.update(sourceRef, {
      'receiptDate': FieldValue.delete(),
      'receiptAmount': FieldValue.delete(),
      'receiptIssuer': FieldValue.delete(),
      'receiptUrl': FieldValue.delete(),
      'receiptImageBase64': FieldValue.delete(),
      'lastUpdated': nowIso,
    });
    await batch.commit();

    await _recordOrderHistory(
      targetId,
      {...targetUpdate, 'movedFromOrderId': sourceId},
      action: '別予約から領収書を連携',
    );
    await _recordOrderHistory(
      sourceId,
      {'movedToOrderId': targetId, 'lastUpdated': nowIso},
      action: '別予約へ領収書を移動',
    );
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
        final parentRef = _firestore.collection('orders').doc(trimmedParent);
        final parentSnap = await parentRef.get();
        if (parentSnap.exists) {
          batch.update(parentRef, {
            'relatedInvoiceIds': FieldValue.arrayRemove([orderId]),
          });
        }
      }
    } else {
      final Set<String> invoiceIdsToUnlink = Set.of(
        relatedInvoiceIds.where((id) => id.isNotEmpty && id != orderId),
      );
      try {
        final querySnap = await _firestore
            .collection('orders')
            .where('parentOrderId', isEqualTo: orderId)
            .get();
        for (final doc in querySnap.docs) {
          if (doc.id != orderId) {
            invoiceIdsToUnlink.add(doc.id);
          }
        }
      } catch (e) {
        print('🔥 Firestore Query Unlink Error: $e');
      }

      for (final invId in invoiceIdsToUnlink) {
        final invRef = _firestore.collection('orders').doc(invId);
        final invSnap = await invRef.get();
        if (invSnap.exists) {
          batch.set(
            invRef,
            {
              'parentOrderId': '',
              'relatedOrderId': '',
            },
            SetOptions(merge: true),
          );
        }
      }
    }

    batch.delete(_firestore.collection('orders').doc(orderId));
    await batch.commit();
  }

  /// 通帳照合用に全 OrderRecord を取得する（未払いを優先、日付降順）
  Future<List<OrderRecord>> getAllOrdersForMatching() async {
    try {
      final snapshot = await _firestore.collection('orders').get();
      final records = snapshot.docs.map((doc) {
        final data = _normalizeDocData(doc.id, doc.data());
        return OrderRecord(
          id: doc.id,
          capsule: OrderCapsule.fromJson(data),
          raw: data,
        );
      }).toList();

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
      getExistingPaymentRecordsByKey() async {
    final Map<String, List<Map<String, dynamic>>> byKey = {};

    void addRecord(String date, int amount, Map<String, dynamic> info) {
      if (date.isEmpty || amount <= 0) return;
      final key = '${date}_$amount';
      byKey.putIfAbsent(key, () => []).add(info);
    }

    Future<void> collectFrom(String path, String sourceLabel) async {
      try {
        final snap = await _firestore.collection(path).get();
        for (final doc in snap.docs) {
          final d = doc.data();
          final date = d['depositDate']?.toString() ?? '';
          final rawAmt = d['amount'];
          final amount = rawAmt is num
              ? rawAmt.toInt()
              : int.tryParse(rawAmt?.toString() ?? '') ?? 0;
          addRecord(date, amount, {
            'id': doc.id,
            'source': sourceLabel,
            'institution': d['institution']?.toString() ?? '',
            'orderId': d['orderId']?.toString() ?? '',
            'orderObjectName': d['orderObjectName']?.toString() ?? '',
            'reason': d['reason']?.toString() ?? '',
          });
        }
      } catch (e) {
        print('🔥 Firestore Read $path Error: $e');
      }
    }

    await collectFrom('payment/matched/records', 'matched');
    await collectFrom('payment/unmatched/records', 'unmatched');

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

    final orderRef = _firestore.collection('orders').doc(order.id);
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
      final parentRef =
          _firestore.collection('orders').doc(order.capsule.parentOrderId);
      final parentSnap = await parentRef.get();
      if (parentSnap.exists) {
        batch.set(
          parentRef,
          {
            'lastPaidInvoiceId': order.id,
            'lastInvoicePaidAt': depositDate,
            'lastUpdated': nowIso,
          },
          SetOptions(merge: true),
        );
      }
    }

    batch.set(matchedRef, {
      'orderId': order.id,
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
  }

  /// payment/matched/records の一覧を新しい順で取得する
  Future<List<Map<String, dynamic>>> getPaymentMatchedRecords() async {
    try {
      final snap = await _firestore.collection('payment/matched/records').get();
      final list = snap.docs.map((doc) {
        final data = Map<String, dynamic>.from(doc.data());
        data['id'] = doc.id;
        return data;
      }).toList();
      list.sort((a, b) {
        final dateA = a['depositDate']?.toString() ?? '';
        final dateB = b['depositDate']?.toString() ?? '';
        return dateB.compareTo(dateA);
      });
      return list;
    } catch (e) {
      print('🔥 Firestore GetMatchedRecords Error: $e');
      return [];
    }
  }

  /// payment/unmatched/records の一覧を新しい順で取得する
  Future<List<Map<String, dynamic>>> getPaymentUnmatchedRecords() async {
    try {
      final snap =
          await _firestore.collection('payment/unmatched/records').get();
      final list = snap.docs.map((doc) {
        final data = Map<String, dynamic>.from(doc.data());
        data['id'] = doc.id;
        return data;
      }).toList();
      list.sort((a, b) {
        final dateA = a['depositDate']?.toString() ?? '';
        final dateB = b['depositDate']?.toString() ?? '';
        return dateB.compareTo(dateA);
      });
      return list;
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

  /// 同一オーダーの重複エントリ候補を検出し、スコア順で返す
  static List<DuplicateOrderCandidate> findPotentialDuplicateOrders(
    OrderRecord current,
    List<OrderRecord> allOrders,
  ) {
    final currentDate = parseFlexibleDate(current.capsule.date);
    final currentName = current.capsule.objectName.trim().toLowerCase();
    final currentAmount = _parsePositiveAmount(current.capsule.price) ??
        _parsePositiveAmount(current.raw['totalAmount']) ??
        _parsePositiveAmount(current.raw['receiptAmount']);
    final currentReserver = current.capsule.reserver.trim().toLowerCase();
    final currentCarType =
        (current.raw['carType']?.toString() ?? '').trim().toLowerCase();
    final depDate =
        parseFlexibleDate(current.raw['departureDate']?.toString());
    final retDate = parseFlexibleDate(current.raw['returnDate']?.toString());

    final candidates = <DuplicateOrderCandidate>[];
    for (final other in allOrders) {
      if (other.id == current.id) continue;

      int score = 0;
      final reasons = <String>[];

      if (other.capsule.capsuleType == current.capsule.capsuleType) {
        score += 10;
      }

      final otherDate = parseFlexibleDate(other.capsule.date);
      if (currentDate != null && otherDate != null) {
        final dayDiff = (currentDate.difference(otherDate).inDays).abs();
        if (dayDiff == 0) {
          score += 40;
          reasons.add('日付一致');
        } else if (dayDiff <= 3) {
          score += 20;
          reasons.add('日付近接(${dayDiff}日差)');
        }
      }
      if (depDate != null &&
          retDate != null &&
          otherDate != null &&
          !otherDate.isBefore(depDate) &&
          !otherDate.isAfter(retDate)) {
        score += 25;
        if (!reasons.contains('日付一致')) {
          reasons.add('利用期間内');
        }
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

      if (score >= 30 && reasons.isNotEmpty) {
        candidates.add(DuplicateOrderCandidate(
          record: other,
          score: score,
          matchReasons: reasons,
        ));
      }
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

    final targetRef = _firestore.collection('orders').doc(targetId);
    final sourceRef = _firestore.collection('orders').doc(sourceId);

    final targetSnap = await targetRef.get();
    if (!targetSnap.exists || targetSnap.data() == null) {
      throw Exception('統合先の注文が見つかりません ($targetId)');
    }
    final sourceSnap = await sourceRef.get();
    if (!sourceSnap.exists || sourceSnap.data() == null) {
      throw Exception('統合元の注文が見つかりません ($sourceId)');
    }

    final targetData = _normalizeDocData(targetId, targetSnap.data()!);
    final sourceData = _normalizeDocData(sourceId, sourceSnap.data()!);
    final nowIso = DateTime.now().toUtc().toIso8601String();

    final mergedData = buildMergedOrderData(
      targetData,
      sourceData,
      targetId: targetId,
      sourceId: sourceId,
      nowIso: nowIso,
    );

    final Set<String> relatedIds = Set<String>.from(
      (mergedData['relatedInvoiceIds'] as List?)
              ?.map((e) => e.toString()) ??
          const <String>[],
    );

    final batch = _firestore.batch();

    // 統合元が別の親注文に紐づいていた場合は親側の relatedInvoiceIds から除去
    final sourceParentId =
        (sourceData['parentOrderId']?.toString() ?? '').trim();
    if (sourceParentId.isNotEmpty &&
        sourceParentId != targetId &&
        sourceParentId != sourceId) {
      final oldParentRef = _firestore.collection('orders').doc(sourceParentId);
      final oldParentSnap = await oldParentRef.get();
      if (oldParentSnap.exists) {
        batch.update(oldParentRef, {
          'relatedInvoiceIds': FieldValue.arrayRemove([sourceId]),
          'lastUpdated': nowIso,
        });
      }
    }

    // 統合元を親として参照していた請求書カプセルを統合先へ付け替え
    try {
      final childInvoicesSnap = await _firestore
          .collection('orders')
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
      print('🔥 Firestore Merge Child Invoices Query Error: $e');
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
    );
  }

  // 新規ドキュメントとしてデータを追加する（ID自動生成）
  Future<void> addOrder(Map<String, dynamic> orderData,String collectionName) async {
    try {
      await _firestore.collection(collectionName).add(orderData);
    } catch (e) {
      print('Firestore AddOrder Error: $e');
    }
  }

  // 指定したIDのドキュメントを作成または上書きする
  Future<void> setOrder(String id, Map<String, dynamic> orderData,String collectionName) async {
    try {
      await _firestore.collection(collectionName).doc(id).set(orderData);
    } catch (e) {
      print('Firestore SetOrder Error: $e');
    }
  }
}