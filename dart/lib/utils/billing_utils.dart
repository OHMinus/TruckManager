import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:shared/capsules.dart' as model;

import '../services/firestore_service.dart';

const String kUnknownEventName = '未設定（イベント名なし）';
const String _kUnresolvedShiftPlaceholder = '対応した行事がわかりません';

const List<String> japaneseWeekdays = ['月', '火', '水', '木', '金', '土', '日'];

final NumberFormat _yenFormatter = NumberFormat('#,###');

String stateLabel(model.State state) {
  switch (state) {
    case model.State.reserved:
      return '予約済み';
    case model.State.outset:
      return '出発済み';
    case model.State.unpaid:
      return '未払い';
    case model.State.paid:
      return '支払済み';
    case model.State.unknown:
      return '状態不明';
  }
}

Color stateColor(model.State state) {
  switch (state) {
    case model.State.reserved:
      return const Color(0xFF2563EB);
    case model.State.outset:
      return const Color(0xFFD97706);
    case model.State.unpaid:
      return const Color(0xFFDC2626);
    case model.State.paid:
      return const Color(0xFF059669);
    case model.State.unknown:
      return const Color(0xFF64748B);
  }
}

IconData stateIcon(model.State state) {
  switch (state) {
    case model.State.reserved:
      return Icons.event_available_rounded;
    case model.State.outset:
      return Icons.local_shipping_rounded;
    case model.State.unpaid:
      return Icons.receipt_long_rounded;
    case model.State.paid:
      return Icons.check_circle_rounded;
    case model.State.unknown:
      return Icons.help_outline_rounded;
  }
}

String formatYen(int amount) => '¥${_yenFormatter.format(amount)}';

String formatDateSlash(DateTime d) {
  final y = d.year.toString().padLeft(4, '0');
  final m = d.month.toString().padLeft(2, '0');
  final day = d.day.toString().padLeft(2, '0');
  return '$y/$m/$day';
}

String formatDateIso(DateTime d) {
  final y = d.year.toString().padLeft(4, '0');
  final m = d.month.toString().padLeft(2, '0');
  final day = d.day.toString().padLeft(2, '0');
  return '$y-$m-$day';
}

String formatJapaneseMonthDay(DateTime d) {
  final wd = japaneseWeekdays[d.weekday - 1];
  return '${d.month}月${d.day}日 ($wd)';
}

/// 数値または文字列から正の整数金額を抽出する（0以下・不正値は null）
int? parsePositiveAmount(dynamic raw) {
  if (raw == null) return null;
  if (raw is int) return raw > 0 ? raw : null;
  if (raw is num) {
    final v = raw.toInt();
    return v > 0 ? v : null;
  }
  final cleaned = raw.toString().replaceAll(RegExp(r'[^0-9\-]'), '');
  if (cleaned.isEmpty || cleaned == '-') return null;
  final parsed = int.tryParse(cleaned);
  return (parsed != null && parsed > 0) ? parsed : null;
}

/// OrderRecord がレンタカー本体の請求書/領収書かどうかを判定する
bool isRentacarInvoice(OrderRecord record) {
  if (!record.capsule.isInvoice) return false;
  final cat = record.raw['invoiceCategory']?.toString().trim().toLowerCase() ?? '';
  if (cat == 'rentacar' || cat == 'truck') return true;
  if (cat == 'related' || cat == 'other') return false;

  if (record.raw['reconnectedFromDrive'] == true) return true;
  final text = [
    record.raw['myCompany']?.toString() ?? '',
    record.raw['receiptIssuer']?.toString() ?? '',
    record.capsule.objectName,
  ].join(' ');
  return text.contains('ニッポンレンタカー') || text.contains('レンタカー');
}

/// トラック予約に紐づく「レンタカー単体」「関連費用」「関連も含めた合計」の金額内訳
class TruckCostBreakdown {
  final int rentacarAmount;
  final int relatedAmount;
  final int totalIncludingRelated;
  final List<OrderRecord> rentacarInvoices;
  final List<OrderRecord> otherRelatedInvoices;
  final List<OrderRecord> allInvoices;
  final bool usesLegacyTruckAmountFallback;

  const TruckCostBreakdown({
    required this.rentacarAmount,
    required this.relatedAmount,
    required this.totalIncludingRelated,
    required this.rentacarInvoices,
    required this.otherRelatedInvoices,
    required this.allInvoices,
    this.usesLegacyTruckAmountFallback = false,
  });
}

/// トラック予約とそれに紐づく invoices レコードから、レンタカー単体・関連費用・合計額を算出する
TruckCostBreakdown calculateTruckCostBreakdown(
  OrderRecord truckOrder,
  List<OrderRecord> linkedInvoices,
) {
  final seenIds = <String>{};
  final uniqueInvoices = <OrderRecord>[];
  for (final inv in linkedInvoices) {
    if (inv.id == truckOrder.id) continue;
    if (seenIds.add(inv.id)) {
      uniqueInvoices.add(inv);
    }
  }

  final rentacarInvoices = <OrderRecord>[];
  final otherRelatedInvoices = <OrderRecord>[];
  int rentacarSum = 0;
  int relatedSum = 0;

  for (final inv in uniqueInvoices) {
    final amt = extractOrderAmount(inv);
    if (isRentacarInvoice(inv)) {
      rentacarInvoices.add(inv);
      rentacarSum += amt;
    } else {
      otherRelatedInvoices.add(inv);
      relatedSum += amt;
    }
  }

  bool usedLegacyFallback = false;
  if (rentacarInvoices.isEmpty) {
    final legacyTruckAmount = extractOrderAmount(truckOrder);
    if (legacyTruckAmount > 0) {
      rentacarSum = legacyTruckAmount;
      usedLegacyFallback = true;
    }
  }

  return TruckCostBreakdown(
    rentacarAmount: rentacarSum,
    relatedAmount: relatedSum,
    totalIncludingRelated: rentacarSum + relatedSum,
    rentacarInvoices: rentacarInvoices,
    otherRelatedInvoices: otherRelatedInvoices,
    allInvoices: uniqueInvoices,
    usesLegacyTruckAmountFallback: usedLegacyFallback,
  );
}

/// メモリ上の全レコード一覧から、指定トラック予約に紐づく invoices を抽出する
List<OrderRecord> findLinkedInvoicesInMemory(
  String truckOrderId,
  List<OrderRecord> allRecords,
) {
  if (truckOrderId.trim().isEmpty) return const [];
  final targetId = truckOrderId.trim();
  OrderRecord? truckRec;
  for (final r in allRecords) {
    if (r.id == targetId) {
      truckRec = r;
      break;
    }
  }
  final relatedIdSet = <String>{
    if (truckRec != null) ...truckRec.capsule.relatedInvoiceIds,
    if ((truckRec?.raw['rentacarInvoiceId']?.toString().trim() ?? '').isNotEmpty)
      truckRec!.raw['rentacarInvoiceId'].toString().trim(),
  };

  return allRecords.where((r) {
    if (!r.capsule.isInvoice || r.id == targetId) return false;
    final pId = r.capsule.parentOrderId.trim();
    final relId = (r.raw['relatedOrderId']?.toString() ?? '').trim();
    return pId == targetId ||
        relId == targetId ||
        relatedIdSet.contains(r.id);
  }).toList();
}

/// 既に `invoices` にレンタカー請求書/領収書が紐付いている親トラック予約 ID の集合を返す
Set<String> findTruckIdsWithRentacarInvoice(List<OrderRecord> allRecords) {
  final truckIds = <String>{};
  final rentacarInvoiceIds = <String>{};

  for (final rec in allRecords) {
    if (!rec.capsule.isInvoice) continue;
    if (!isRentacarInvoice(rec)) continue;
    rentacarInvoiceIds.add(rec.id);

    final parentId = rec.capsule.parentOrderId.trim();
    if (parentId.isNotEmpty) {
      truckIds.add(parentId);
    }
    final relatedOrderId =
        (rec.raw['relatedOrderId']?.toString() ?? '').trim();
    if (relatedOrderId.isNotEmpty) {
      truckIds.add(relatedOrderId);
    }
  }

  for (final rec in allRecords) {
    if (rec.capsule.isInvoice) continue;
    final explicitRentacarId =
        (rec.raw['rentacarInvoiceId']?.toString() ?? '').trim();
    if (explicitRentacarId.isNotEmpty &&
        rentacarInvoiceIds.contains(explicitRentacarId)) {
      truckIds.add(rec.id);
      continue;
    }
    if (rec.capsule.relatedInvoiceIds.any(rentacarInvoiceIds.contains)) {
      truckIds.add(rec.id);
    }
  }

  return truckIds;
}

/// 請求集計・未払合計で二重計上を防ぐため、レンタカー領収書が `invoices` 側に存在する親トラック予約を除外した一覧を返す
List<OrderRecord> deduplicateBilledRecords(List<OrderRecord> allRecords) {
  final truckIdsWithRentacar = findTruckIdsWithRentacarInvoice(allRecords);
  if (truckIdsWithRentacar.isEmpty) return allRecords;
  return allRecords
      .where((r) =>
          r.capsule.isInvoice || !truckIdsWithRentacar.contains(r.id))
      .toList();
}

/// OrderRecord から請求/支払金額を抽出する（不明・未設定時は 0）
int extractOrderAmount(OrderRecord record) {
  final raw = record.raw;
  final capsule = record.capsule;

  if (capsule.isInvoice) {
    return parsePositiveAmount(raw['totalAmount']) ??
        parsePositiveAmount(capsule.price) ??
        parsePositiveAmount(raw['receiptAmount']) ??
        parsePositiveAmount(raw['paidAmount']) ??
        0;
  }

  return parsePositiveAmount(capsule.price) ??
      parsePositiveAmount(raw['receiptAmount']) ??
      parsePositiveAmount(raw['totalAmount']) ??
      parsePositiveAmount(raw['paidAmount']) ??
      0;
}

/// OrderRecord から集計・カレンダー表示用の基準日付（UTC 日付）を抽出する
DateTime? extractEffectiveDate(OrderRecord record) {
  final raw = record.raw;
  final capsule = record.capsule;

  final candidates = capsule.isInvoice
      ? [
          raw['invoiceDate']?.toString(),
          capsule.date,
          raw['receiptDate']?.toString(),
        ]
      : [
          capsule.date,
          raw['departureDate']?.toString(),
          raw['receiptDate']?.toString(),
        ];

  for (final candidate in candidates) {
    final parsed = FirestoreService.parseFlexibleDate(candidate);
    if (parsed != null) return parsed;
  }
  return null;
}

/// 自身の objectName、または未設定時は親トラック予約の objectName から Event Name を解決する
String resolveEventName(
  OrderRecord record,
  Map<String, OrderRecord> recordsById,
) {
  final ownName = record.capsule.objectName.trim();
  if (ownName.isNotEmpty && ownName != _kUnresolvedShiftPlaceholder) {
    return ownName;
  }

  final parentId = record.capsule.parentOrderId.trim().isNotEmpty
      ? record.capsule.parentOrderId.trim()
      : (record.raw['relatedOrderId']?.toString() ?? '').trim();

  if (parentId.isNotEmpty) {
    final parent = recordsById[parentId];
    if (parent != null) {
      final parentName = parent.capsule.objectName.trim();
      if (parentName.isNotEmpty && parentName != _kUnresolvedShiftPlaceholder) {
        return parentName;
      }
    }
  }

  if (ownName.isNotEmpty) {
    return ownName;
  }
  return kUnknownEventName;
}

enum BillingPeriodPreset {
  thisMonth,
  lastMonth,
  last3Months,
  thisYear,
  allTime,
  custom,
}

class DateRangeUtc {
  final DateTime? start;
  final DateTime? end;

  const DateRangeUtc({this.start, this.end});
}

/// プリセット期間を UTC 日付の閉区間 [start, end] に解決する
DateRangeUtc resolvePresetRange(
  BillingPeriodPreset preset, {
  DateTime? now,
}) {
  final base = now ?? DateTime.now();
  switch (preset) {
    case BillingPeriodPreset.thisMonth:
      return DateRangeUtc(
        start: DateTime.utc(base.year, base.month, 1),
        end: DateTime.utc(base.year, base.month + 1, 0),
      );
    case BillingPeriodPreset.lastMonth:
      return DateRangeUtc(
        start: DateTime.utc(base.year, base.month - 1, 1),
        end: DateTime.utc(base.year, base.month, 0),
      );
    case BillingPeriodPreset.last3Months:
      return DateRangeUtc(
        start: DateTime.utc(base.year, base.month - 2, 1),
        end: DateTime.utc(base.year, base.month + 1, 0),
      );
    case BillingPeriodPreset.thisYear:
      return DateRangeUtc(
        start: DateTime.utc(base.year, 1, 1),
        end: DateTime.utc(base.year, 12, 31),
      );
    case BillingPeriodPreset.allTime:
    case BillingPeriodPreset.custom:
      return const DateRangeUtc();
  }
}

enum BillingStatusFilter {
  billed,
  unpaidOnly,
  paidOnly,
  all,
}

enum BillingTypeFilter {
  all,
  truckOnly,
  invoiceOnly,
}

enum EventBillingSort {
  amountDesc,
  latestDateDesc,
  nameAsc,
}

class BillingItem {
  final OrderRecord record;
  final String eventName;
  final int amount;
  final DateTime? effectiveDate;

  const BillingItem({
    required this.record,
    required this.eventName,
    required this.amount,
    required this.effectiveDate,
  });
}

class EventBillingGroup {
  final String eventName;
  final int totalAmount;
  final int rentacarAmount;
  final int relatedAmount;
  final int paidAmount;
  final int unpaidAmount;
  final int otherAmount;
  final int itemCount;
  final int unknownAmountCount;
  final int truckCount;
  final int invoiceCount;
  final DateTime? earliestDate;
  final DateTime? latestDate;
  final List<BillingItem> items;

  const EventBillingGroup({
    required this.eventName,
    required this.totalAmount,
    this.rentacarAmount = 0,
    this.relatedAmount = 0,
    required this.paidAmount,
    required this.unpaidAmount,
    required this.otherAmount,
    required this.itemCount,
    required this.unknownAmountCount,
    required this.truckCount,
    required this.invoiceCount,
    required this.earliestDate,
    required this.latestDate,
    required this.items,
  });
}

class EventBillingSummary {
  final int totalAmount;
  final int rentacarAmount;
  final int relatedAmount;
  final int paidAmount;
  final int unpaidAmount;
  final int totalItemCount;
  final int unknownAmountCount;
  final int undatedExcludedCount;
  final List<EventBillingGroup> groups;
  final List<String> allAvailableEventNames;

  const EventBillingSummary({
    required this.totalAmount,
    this.rentacarAmount = 0,
    this.relatedAmount = 0,
    required this.paidAmount,
    required this.unpaidAmount,
    required this.totalItemCount,
    required this.unknownAmountCount,
    required this.undatedExcludedCount,
    required this.groups,
    required this.allAvailableEventNames,
  });
}

bool _matchesStatusFilter(
  model.State state,
  int amount,
  BillingStatusFilter filter,
) {
  switch (filter) {
    case BillingStatusFilter.billed:
      return state == model.State.unpaid ||
          state == model.State.paid ||
          amount > 0;
    case BillingStatusFilter.unpaidOnly:
      return state == model.State.unpaid;
    case BillingStatusFilter.paidOnly:
      return state == model.State.paid;
    case BillingStatusFilter.all:
      return true;
  }
}

bool _matchesTypeFilter(
  OrderRecord record,
  BillingTypeFilter filter,
) {
  switch (filter) {
    case BillingTypeFilter.all:
      return true;
    case BillingTypeFilter.truckOnly:
      return record.capsule.isTruckReservation || isRentacarInvoice(record);
    case BillingTypeFilter.invoiceOnly:
      return record.capsule.isInvoice && !isRentacarInvoice(record);
  }
}

/// 注文・請求書レコードを期間および Event Name で絞り込み、Event Name 別に集計する
EventBillingSummary aggregateEventBilling(
  List<OrderRecord> allRecords, {
  DateTime? startDate,
  DateTime? endDate,
  String eventQuery = '',
  String? exactEventName,
  BillingStatusFilter statusFilter = BillingStatusFilter.billed,
  BillingTypeFilter typeFilter = BillingTypeFilter.all,
  EventBillingSort sortBy = EventBillingSort.amountDesc,
}) {
  final Map<String, OrderRecord> recordsById = {
    for (final rec in allRecords) rec.id: rec,
  };
  final Set<String> truckIdsWithRentacar =
      findTruckIdsWithRentacarInvoice(allRecords);

  final DateTime? normStart = startDate != null
      ? DateTime.utc(startDate.year, startDate.month, startDate.day)
      : null;
  final DateTime? normEnd = endDate != null
      ? DateTime.utc(endDate.year, endDate.month, endDate.day)
      : null;

  final bool hasDateRange = normStart != null || normEnd != null;
  final String trimmedQuery = eventQuery.trim().toLowerCase();
  final String? trimmedExact =
      exactEventName != null && exactEventName.trim().isNotEmpty
          ? exactEventName.trim()
          : null;

  final Map<String, int> availableNameTotals = {};
  final Map<String, List<BillingItem>> groupedItems = {};
  int undatedExcludedCount = 0;

  for (final record in allRecords) {
    // レンタカー領収書が invoices 側に存在する親トラック予約は二重計上防止のため除外
    if (record.capsule.isTruckReservation &&
        truckIdsWithRentacar.contains(record.id)) {
      continue;
    }

    final eventName = resolveEventName(record, recordsById);
    final amount = extractOrderAmount(record);
    availableNameTotals[eventName] =
        (availableNameTotals[eventName] ?? 0) + amount;

    if (!_matchesStatusFilter(record.capsule.state, amount, statusFilter)) {
      continue;
    }
    if (!_matchesTypeFilter(record, typeFilter)) {
      continue;
    }

    final effectiveDate = extractEffectiveDate(record);
    if (hasDateRange) {
      if (effectiveDate == null) {
        undatedExcludedCount++;
        continue;
      }
      if (normStart != null && effectiveDate.isBefore(normStart)) {
        continue;
      }
      if (normEnd != null && effectiveDate.isAfter(normEnd)) {
        continue;
      }
    }

    if (trimmedExact != null) {
      if (eventName != trimmedExact) continue;
    } else if (trimmedQuery.isNotEmpty) {
      if (!eventName.toLowerCase().contains(trimmedQuery)) continue;
    }

    groupedItems.putIfAbsent(eventName, () => []).add(
          BillingItem(
            record: record,
            eventName: eventName,
            amount: amount,
            effectiveDate: effectiveDate,
          ),
        );
  }

  final allAvailableEventNames = availableNameTotals.keys.toList()
    ..sort((a, b) {
      final totalDiff =
          (availableNameTotals[b] ?? 0).compareTo(availableNameTotals[a] ?? 0);
      if (totalDiff != 0) return totalDiff;
      return a.compareTo(b);
    });

  final groups = <EventBillingGroup>[];
  int grandTotal = 0;
  int grandRentacar = 0;
  int grandRelated = 0;
  int grandPaid = 0;
  int grandUnpaid = 0;
  int grandItemCount = 0;
  int grandUnknownAmountCount = 0;

  for (final entry in groupedItems.entries) {
    final items = entry.value;
    items.sort((a, b) {
      final da = a.effectiveDate;
      final db = b.effectiveDate;
      if (da == null && db == null) return b.amount.compareTo(a.amount);
      if (da == null) return 1;
      if (db == null) return -1;
      final cmp = db.compareTo(da);
      if (cmp != 0) return cmp;
      return b.amount.compareTo(a.amount);
    });

    int groupTotal = 0;
    int groupRentacar = 0;
    int groupRelated = 0;
    int groupPaid = 0;
    int groupUnpaid = 0;
    int groupOther = 0;
    int unknownAmountCount = 0;
    int truckCount = 0;
    int invoiceCount = 0;
    DateTime? earliest;
    DateTime? latest;

    for (final item in items) {
      groupTotal += item.amount;
      if (item.amount <= 0) {
        unknownAmountCount++;
      }
      switch (item.record.capsule.state) {
        case model.State.paid:
          groupPaid += item.amount;
          break;
        case model.State.unpaid:
          groupUnpaid += item.amount;
          break;
        case model.State.reserved:
        case model.State.outset:
        case model.State.unknown:
          groupOther += item.amount;
          break;
      }
      final isRentacar = item.record.capsule.isTruckReservation ||
          isRentacarInvoice(item.record);
      if (isRentacar) {
        truckCount++;
        groupRentacar += item.amount;
      } else {
        invoiceCount++;
        groupRelated += item.amount;
      }
      final d = item.effectiveDate;
      if (d != null) {
        if (earliest == null || d.isBefore(earliest)) earliest = d;
        if (latest == null || d.isAfter(latest)) latest = d;
      }
    }

    grandTotal += groupTotal;
    grandRentacar += groupRentacar;
    grandRelated += groupRelated;
    grandPaid += groupPaid;
    grandUnpaid += groupUnpaid;
    grandItemCount += items.length;
    grandUnknownAmountCount += unknownAmountCount;

    groups.add(
      EventBillingGroup(
        eventName: entry.key,
        totalAmount: groupTotal,
        rentacarAmount: groupRentacar,
        relatedAmount: groupRelated,
        paidAmount: groupPaid,
        unpaidAmount: groupUnpaid,
        otherAmount: groupOther,
        itemCount: items.length,
        unknownAmountCount: unknownAmountCount,
        truckCount: truckCount,
        invoiceCount: invoiceCount,
        earliestDate: earliest,
        latestDate: latest,
        items: items,
      ),
    );
  }

  groups.sort((a, b) {
    switch (sortBy) {
      case EventBillingSort.amountDesc:
        final cmp = b.totalAmount.compareTo(a.totalAmount);
        if (cmp != 0) return cmp;
        return a.eventName.compareTo(b.eventName);
      case EventBillingSort.latestDateDesc:
        final da = a.latestDate;
        final db = b.latestDate;
        if (da == null && db == null) {
          return b.totalAmount.compareTo(a.totalAmount);
        }
        if (da == null) return 1;
        if (db == null) return -1;
        final cmp = db.compareTo(da);
        if (cmp != 0) return cmp;
        return b.totalAmount.compareTo(a.totalAmount);
      case EventBillingSort.nameAsc:
        return a.eventName.compareTo(b.eventName);
    }
  });

  return EventBillingSummary(
    totalAmount: grandTotal,
    rentacarAmount: grandRentacar,
    relatedAmount: grandRelated,
    paidAmount: grandPaid,
    unpaidAmount: grandUnpaid,
    totalItemCount: grandItemCount,
    unknownAmountCount: grandUnknownAmountCount,
    undatedExcludedCount: undatedExcludedCount,
    groups: groups,
    allAvailableEventNames: allAvailableEventNames,
  );
}
