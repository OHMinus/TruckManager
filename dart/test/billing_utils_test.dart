import 'package:dart/services/firestore_service.dart';
import 'package:dart/utils/billing_utils.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared/capsules.dart' as model;

/// テスト用の [OrderRecord] インスタンスを生成する。
///
/// - [id]: 注文または請求書のドキュメントID。
/// - [state]: 支払い・予約ステータス。
/// - [date]: 対象日付文字列。
/// - [price]: 金額文字列。
/// - [objectName]: 行事名・案件名。
/// - [capsuleType]: カプセル種別（`'truck'` または `'invoice'`）。
/// - [parentOrderId]: 紐づく親トラック注文ID。
/// - [extraRaw]: 生データマップに追加・上書きする任意フィールド。
/// 戻り値: 指定された値を持つテスト用 [OrderRecord]。
OrderRecord makeRecord({
  required String id,
  model.State state = model.State.unpaid,
  String date = '2026-12-05',
  String price = '10000',
  String objectName = 'テストイベント',
  String capsuleType = 'truck',
  String parentOrderId = '',
  Map<String, dynamic> extraRaw = const {},
}) {
  final capsule = model.OrderCapsule(
    id: id,
    state: state,
    date: date,
    price: price,
    objectName: objectName,
    capsuleType: capsuleType,
    parentOrderId: parentOrderId,
  );
  return OrderRecord(
    id: id,
    capsule: capsule,
    raw: {
      'id': id,
      'state': state.name,
      'date': date,
      'price': price,
      'objectName': objectName,
      'capsuleType': capsuleType,
      'parentOrderId': parentOrderId,
      ...extraRaw,
    },
  );
}

/// 請求集計・金額抽出・重複排除ユーティリティの単体テストを実行する。
void main() {
  group('extractOrderAmount', () {
    test('extracts invoice totalAmount before capsule price', () {
      final rec = makeRecord(
        id: 'inv1',
        capsuleType: 'invoice',
        price: '12,000',
        extraRaw: {'totalAmount': 25000},
      );
      expect(extractOrderAmount(rec), 25000);
    });

    test('falls back to receiptAmount and formatted string for truck order', () {
      final truckFromPrice = makeRecord(
        id: 't1',
        price: '¥33,000',
      );
      expect(extractOrderAmount(truckFromPrice), 33000);

      final truckFromReceipt = makeRecord(
        id: 't2',
        price: '不明',
        extraRaw: {'receiptAmount': 18500},
      );
      expect(extractOrderAmount(truckFromReceipt), 18500);
    });

    test('returns 0 for unknown or zero amounts', () {
      final rec = makeRecord(id: 't3', price: '不明');
      expect(extractOrderAmount(rec), 0);
    });
  });

  group('extractEffectiveDate', () {
    test('prefers invoiceDate for invoice and parses flexible formats', () {
      final inv = makeRecord(
        id: 'inv1',
        capsuleType: 'invoice',
        date: '2026-12-01',
        extraRaw: {'invoiceDate': '2026年12月8日'},
      );
      expect(extractEffectiveDate(inv), DateTime.utc(2026, 12, 8));
    });

    test('falls back to departureDate for truck orders', () {
      final truck = makeRecord(
        id: 't1',
        date: '',
        extraRaw: {'departureDate': '2026/12/03'},
      );
      expect(extractEffectiveDate(truck), DateTime.utc(2026, 12, 3));
    });
  });

  group('resolveEventName', () {
    test('inherits parent objectName when child has unresolved placeholder', () {
      final parent = makeRecord(
        id: 'truck-1',
        objectName: '夏フェス 2026',
        capsuleType: 'truck',
      );
      final child = makeRecord(
        id: 'inv-1',
        objectName: '対応した行事がわかりません',
        capsuleType: 'invoice',
        parentOrderId: 'truck-1',
      );
      final map = {'truck-1': parent, 'inv-1': child};
      expect(resolveEventName(child, map), '夏フェス 2026');
    });

    test('returns fallback label when no event name exists', () {
      final rec = makeRecord(id: 'x1', objectName: '');
      expect(resolveEventName(rec, {'x1': rec}), kUnknownEventName);
    });
  });

  group('resolvePresetRange', () {
    final now = DateTime(2026, 12, 9);

    test('resolves thisMonth, lastMonth, last3Months, thisYear, allTime', () {
      final thisMonth = resolvePresetRange(BillingPeriodPreset.thisMonth, now: now);
      expect(thisMonth.start, DateTime.utc(2026, 12, 1));
      expect(thisMonth.end, DateTime.utc(2026, 12, 31));

      final lastMonth = resolvePresetRange(BillingPeriodPreset.lastMonth, now: now);
      expect(lastMonth.start, DateTime.utc(2026, 11, 1));
      expect(lastMonth.end, DateTime.utc(2026, 11, 30));

      final last3 = resolvePresetRange(BillingPeriodPreset.last3Months, now: now);
      expect(last3.start, DateTime.utc(2026, 10, 1));
      expect(last3.end, DateTime.utc(2026, 12, 31));

      final thisYear = resolvePresetRange(BillingPeriodPreset.thisYear, now: now);
      expect(thisYear.start, DateTime.utc(2026, 1, 1));
      expect(thisYear.end, DateTime.utc(2026, 12, 31));

      final allTime = resolvePresetRange(BillingPeriodPreset.allTime, now: now);
      expect(allTime.start, isNull);
      expect(allTime.end, isNull);
    });
  });

  group('aggregateEventBilling', () {
    final sampleRecords = [
      makeRecord(
        id: '1',
        objectName: '年末ライブ',
        date: '2026-12-05',
        price: '50000',
        state: model.State.unpaid,
        capsuleType: 'truck',
      ),
      makeRecord(
        id: '2',
        objectName: '年末ライブ',
        date: '2026-12-06',
        price: '20000',
        state: model.State.paid,
        capsuleType: 'invoice',
        extraRaw: {'totalAmount': 20000},
      ),
      makeRecord(
        id: '3',
        objectName: '秋ツアー',
        date: '2026-11-20',
        price: '80000',
        state: model.State.paid,
        capsuleType: 'truck',
      ),
      makeRecord(
        id: '4',
        objectName: '未来フェス',
        date: '2026-12-15',
        price: '不明',
        state: model.State.reserved,
        capsuleType: 'truck',
      ),
      makeRecord(
        id: '5',
        objectName: '日付なし請求',
        date: '',
        price: '12000',
        state: model.State.unpaid,
        capsuleType: 'invoice',
        extraRaw: {'totalAmount': 12000},
      ),
    ];

    test('filters inclusively by date range and counts undated exclusions', () {
      final summary = aggregateEventBilling(
        sampleRecords,
        startDate: DateTime.utc(2026, 12, 1),
        endDate: DateTime.utc(2026, 12, 31),
      );

      expect(summary.totalAmount, 70000);
      expect(summary.paidAmount, 20000);
      expect(summary.unpaidAmount, 50000);
      expect(summary.totalItemCount, 2);
      expect(summary.undatedExcludedCount, 1);
      expect(summary.groups.length, 1);
      expect(summary.groups.first.eventName, '年末ライブ');
      expect(summary.groups.first.truckCount, 1);
      expect(summary.groups.first.invoiceCount, 1);
    });

    test('supports event query, status, type, and sorting', () {
      final byQuery = aggregateEventBilling(
        sampleRecords,
        eventQuery: 'ツアー',
      );
      expect(byQuery.totalAmount, 80000);
      expect(byQuery.groups.single.eventName, '秋ツアー');

      final unpaidOnly = aggregateEventBilling(
        sampleRecords,
        statusFilter: BillingStatusFilter.unpaidOnly,
      );
      expect(unpaidOnly.totalAmount, 62000);

      final invoicesOnly = aggregateEventBilling(
        sampleRecords,
        typeFilter: BillingTypeFilter.invoiceOnly,
      );
      expect(invoicesOnly.totalAmount, 32000);

      final includeReserved = aggregateEventBilling(
        sampleRecords,
        statusFilter: BillingStatusFilter.all,
        sortBy: EventBillingSort.nameAsc,
      );
      expect(includeReserved.unknownAmountCount, 1);
      expect(
        includeReserved.groups.map((g) => g.eventName).toList(),
        ['年末ライブ', '日付なし請求', '未来フェス', '秋ツアー'],
      );
    });
  });

  group('Rent-A-Car vs Related cost breakdown & deduplication', () {
    test('calculateTruckCostBreakdown separates rentacar standalone and related expenses', () {
      final truck = makeRecord(
        id: 'Z10001',
        objectName: '春フェス運搬',
        date: '2026-12-10',
        price: '不明',
        state: model.State.paid,
        capsuleType: 'truck',
      );
      final rentacarInvoice = makeRecord(
        id: 'inv-rc-1',
        objectName: '春フェス運搬',
        date: '2026-12-10',
        price: '32000',
        state: model.State.paid,
        capsuleType: 'invoice',
        parentOrderId: 'Z10001',
        extraRaw: {
          'invoiceCategory': 'rentacar',
          'myCompany': 'ニッポンレンタカー',
          'totalAmount': 32000,
        },
      );
      final fuelInvoice = makeRecord(
        id: 'inv-fuel-1',
        objectName: 'ENEOS 軽油',
        date: '2026-12-10',
        price: '2400',
        state: model.State.paid,
        capsuleType: 'invoice',
        parentOrderId: 'Z10001',
        extraRaw: {
          'invoiceCategory': 'related',
          'myCompany': 'ENEOS',
          'totalAmount': 2400,
        },
      );
      final etcInvoice = makeRecord(
        id: 'inv-etc-1',
        objectName: '高速道路ETC',
        date: '2026-12-10',
        price: '1850',
        state: model.State.unpaid,
        capsuleType: 'invoice',
        parentOrderId: 'Z10001',
        extraRaw: {
          'invoiceCategory': 'related',
          'totalAmount': 1850,
        },
      );

      final breakdown = calculateTruckCostBreakdown(
        truck,
        [rentacarInvoice, fuelInvoice, etcInvoice],
      );
      expect(breakdown.rentacarAmount, 32000);
      expect(breakdown.relatedAmount, 4250);
      expect(breakdown.totalIncludingRelated, 36250);
      expect(breakdown.rentacarInvoices.length, 1);
      expect(breakdown.otherRelatedInvoices.length, 2);
      expect(breakdown.usesLegacyTruckAmountFallback, isFalse);
    });

    test('calculateTruckCostBreakdown falls back to legacy truck price when no rentacar invoice exists', () {
      final legacyTruck = makeRecord(
        id: 'Z10002',
        objectName: '旧データ案件',
        date: '2026-12-10',
        price: '45000',
        state: model.State.paid,
        capsuleType: 'truck',
      );
      final fuelInvoice = makeRecord(
        id: 'inv-fuel-2',
        objectName: 'ENEOS',
        date: '2026-12-10',
        price: '3000',
        state: model.State.paid,
        capsuleType: 'invoice',
        parentOrderId: 'Z10002',
        extraRaw: {'invoiceCategory': 'related', 'totalAmount': 3000},
      );

      final breakdown = calculateTruckCostBreakdown(legacyTruck, [fuelInvoice]);
      expect(breakdown.rentacarAmount, 45000);
      expect(breakdown.relatedAmount, 3000);
      expect(breakdown.totalIncludingRelated, 48000);
      expect(breakdown.usesLegacyTruckAmountFallback, isTrue);
    });

    test('aggregateEventBilling avoids double-counting truck with linked rentacar invoice in invoices collection', () {
      final records = [
        makeRecord(
          id: 'Z20001',
          objectName: '冬公演',
          date: '2026-12-10',
          price: '30000', // legacy copy if present on orders
          state: model.State.paid,
          capsuleType: 'truck',
          extraRaw: {'rentacarInvoiceId': 'inv-rc-20001'},
        ),
        makeRecord(
          id: 'inv-rc-20001',
          objectName: '冬公演',
          date: '2026-12-10',
          price: '30000',
          state: model.State.paid,
          capsuleType: 'invoice',
          parentOrderId: 'Z20001',
          extraRaw: {
            'invoiceCategory': 'rentacar',
            'myCompany': 'ニッポンレンタカー',
            'totalAmount': 30000,
          },
        ),
        makeRecord(
          id: 'inv-rel-20001',
          objectName: '冬公演 軽油',
          date: '2026-12-10',
          price: '2500',
          state: model.State.unpaid,
          capsuleType: 'invoice',
          parentOrderId: 'Z20001',
          extraRaw: {
            'invoiceCategory': 'related',
            'myCompany': 'ENEOS',
            'totalAmount': 2500,
          },
        ),
      ];

      final deduped = deduplicateBilledRecords(records);
      expect(deduped.map((r) => r.id).toList(), ['inv-rc-20001', 'inv-rel-20001']);

      final allSummary = aggregateEventBilling(records);
      expect(allSummary.totalAmount, 32500);
      expect(allSummary.rentacarAmount, 30000);
      expect(allSummary.relatedAmount, 2500);
      expect(allSummary.paidAmount, 30000);
      expect(allSummary.unpaidAmount, 2500);

      final truckOnly = aggregateEventBilling(
        records,
        typeFilter: BillingTypeFilter.truckOnly,
      );
      expect(truckOnly.totalAmount, 30000);

      final relatedOnly = aggregateEventBilling(
        records,
        typeFilter: BillingTypeFilter.invoiceOnly,
      );
      expect(relatedOnly.totalAmount, 2500);
    });
  });
}
