import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:shared/capsules.dart' as model;
import 'package:table_calendar/table_calendar.dart';

import '../services/firestore_service.dart';
import '../utils/billing_utils.dart';
import '../widgets/order_card.dart';

enum _OrderListViewMode { selectedDay, currentMonth, unpaid }

class CalendarPage extends StatefulWidget {
  final Stream<List<OrderRecord>>? ordersStream;
  final Stream<int>? unmatchedCountStream;

  const CalendarPage({
    super.key,
    this.ordersStream,
    this.unmatchedCountStream,
  });

  @override
  State<CalendarPage> createState() => _CalendarPageState();
}

class _CalendarPageState extends State<CalendarPage> {
  static final DateTime _firstDay = DateTime.utc(2020, 1, 1);
  static final DateTime _lastDay = DateTime.utc(2035, 12, 31);

  final TextEditingController _searchController = TextEditingController();

  StreamSubscription<List<OrderRecord>>? _ordersSub;
  StreamSubscription<int>? _unmatchedSub;

  CalendarFormat _calendarFormat = CalendarFormat.month;
  late DateTime _focusedDay;
  DateTime? _selectedDay;

  List<OrderRecord> _allRecords = [];
  Map<String, OrderRecord> _recordsById = {};
  Map<DateTime, List<OrderRecord>> _groupedByDate = {};
  int _unpaidTotalAmount = 0;
  int _unpaidCount = 0;
  int _unmatchedPaymentCount = 0;
  bool _isLoading = true;
  bool _showMobileSearch = false;

  _OrderListViewMode _viewMode = _OrderListViewMode.selectedDay;
  model.State? _statusFilter;
  String _searchQuery = '';

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _focusedDay = DateTime.utc(now.year, now.month, now.day);
    _selectedDay = _focusedDay;

    _searchController.addListener(() {
      if (!mounted) return;
      setState(() {
        _searchQuery = _searchController.text;
      });
    });

    FirestoreService? lazyService;
    FirestoreService getService() => lazyService ??= FirestoreService();

    final ordersStream =
        widget.ordersStream ?? getService().getOrderRecordsStream();
    _ordersSub = ordersStream.listen(
      (records) {
        if (!mounted) return;
        _updateRecords(records);
      },
      onError: (Object error) {
        debugPrint('🔥 Firestore Stream Error: $error');
        if (mounted) {
          setState(() => _isLoading = false);
        }
      },
    );

    final unmatchedStream = widget.unmatchedCountStream ??
        getService().getUnmatchedPaymentCountStream();
    _unmatchedSub = unmatchedStream.listen(
      (count) {
        if (!mounted) return;
        setState(() {
          _unmatchedPaymentCount = count;
        });
      },
      onError: (Object error) {
        debugPrint('🔥 Firestore Unmatched Count Error: $error');
      },
    );
  }

  @override
  void dispose() {
    _ordersSub?.cancel();
    _unmatchedSub?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  void _updateRecords(List<OrderRecord> records) {
    final byId = <String, OrderRecord>{for (final r in records) r.id: r};
    final grouped = <DateTime, List<OrderRecord>>{};
    final dedupedForBilling = deduplicateBilledRecords(records);
    int unpaidSum = 0;
    int unpaidCount = 0;

    for (final rec in dedupedForBilling) {
      if (rec.capsule.state == model.State.unpaid) {
        unpaidCount++;
        unpaidSum += extractOrderAmount(rec);
      }
    }

    for (final rec in records) {
      final date = extractEffectiveDate(rec);
      if (date != null) {
        grouped.putIfAbsent(date, () => []).add(rec);
      }
    }

    setState(() {
      _allRecords = records;
      _recordsById = byId;
      _groupedByDate = grouped;
      _unpaidTotalAmount = unpaidSum;
      _unpaidCount = unpaidCount;
      _isLoading = false;
    });
  }

  DateTime _normalizeUtc(DateTime d) => DateTime.utc(d.year, d.month, d.day);

  List<OrderRecord> _getEventsForDay(DateTime day) {
    return _groupedByDate[_normalizeUtc(day)] ?? const [];
  }

  DateRangeUtc _focusedMonthRange() {
    return DateRangeUtc(
      start: DateTime.utc(_focusedDay.year, _focusedDay.month, 1),
      end: DateTime.utc(_focusedDay.year, _focusedDay.month + 1, 0),
    );
  }

  int _focusedMonthBilledTotal() {
    final range = _focusedMonthRange();
    final summary = aggregateEventBilling(
      _allRecords,
      startDate: range.start,
      endDate: range.end,
      statusFilter: BillingStatusFilter.billed,
    );
    return summary.totalAmount;
  }

  List<OrderRecord> _recordsForCurrentMonth() {
    final list = _allRecords.where((rec) {
      final d = extractEffectiveDate(rec);
      return d != null &&
          d.year == _focusedDay.year &&
          d.month == _focusedDay.month;
    }).toList();
    list.sort((a, b) {
      final da = extractEffectiveDate(a);
      final db = extractEffectiveDate(b);
      if (da == null && db == null) return 0;
      if (da == null) return 1;
      if (db == null) return -1;
      return db.compareTo(da);
    });
    return list;
  }

  int? _resolveDisplayOverrideAmount(OrderRecord rec) {
    if (!rec.capsule.isTruckReservation) return null;
    if (extractOrderAmount(rec) > 0) return null;
    final linked = findLinkedInvoicesInMemory(rec.id, _allRecords);
    if (linked.isEmpty) return null;
    final breakdown = calculateTruckCostBreakdown(rec, linked);
    return breakdown.rentacarAmount > 0 ? breakdown.rentacarAmount : null;
  }

  List<OrderRecord> _unpaidRecords() {
    final list = deduplicateBilledRecords(_allRecords)
        .where((rec) => rec.capsule.state == model.State.unpaid)
        .toList();
    list.sort((a, b) {
      final da = extractEffectiveDate(a);
      final db = extractEffectiveDate(b);
      if (da == null && db == null) return 0;
      if (da == null) return 1;
      if (db == null) return -1;
      return db.compareTo(da);
    });
    return list;
  }

  List<OrderRecord> _filteredDisplayRecords() {
    final List<OrderRecord> base;
    switch (_viewMode) {
      case _OrderListViewMode.selectedDay:
        base = _getEventsForDay(_selectedDay ?? _focusedDay);
        break;
      case _OrderListViewMode.currentMonth:
        base = _recordsForCurrentMonth();
        break;
      case _OrderListViewMode.unpaid:
        base = _unpaidRecords();
        break;
    }

    final query = _searchQuery.trim().toLowerCase();
    return base.where((rec) {
      if (_viewMode != _OrderListViewMode.unpaid &&
          _statusFilter != null &&
          rec.capsule.state != _statusFilter) {
        return false;
      }
      if (query.isNotEmpty) {
        final eventName = resolveEventName(rec, _recordsById).toLowerCase();
        final company =
            (rec.raw['myCompany']?.toString() ?? '').toLowerCase();
        final reserver = rec.capsule.reserver.toLowerCase();
        if (!eventName.contains(query) &&
            !company.contains(query) &&
            !reserver.contains(query)) {
          return false;
        }
      }
      return true;
    }).toList();
  }

  String _selectedDateIso() {
    return formatDateIso(_selectedDay ?? _focusedDay);
  }

  void _openFocusedMonthBilling() {
    final range = _focusedMonthRange();
    final start = formatDateIso(range.start!);
    final end = formatDateIso(range.end!);
    context.push('/event-billing?start=$start&end=$end');
  }

  void _shiftCalendarPage(int delta) {
    DateTime next;
    switch (_calendarFormat) {
      case CalendarFormat.month:
        next = DateTime.utc(_focusedDay.year, _focusedDay.month + delta, 1);
        break;
      case CalendarFormat.twoWeeks:
        next = _focusedDay.add(Duration(days: 14 * delta));
        break;
      case CalendarFormat.week:
        next = _focusedDay.add(Duration(days: 7 * delta));
        break;
    }
    if (next.isBefore(_firstDay)) next = _firstDay;
    if (next.isAfter(_lastDay)) next = _lastDay;
    setState(() {
      _focusedDay = next;
    });
  }

  void _jumpToToday() {
    final now = DateTime.now();
    final today = DateTime.utc(now.year, now.month, now.day);
    setState(() {
      _focusedDay = today;
      _selectedDay = today;
      _viewMode = _OrderListViewMode.selectedDay;
    });
  }

  Future<void> _showCreateActionSheet() async {
    final dateStr = _selectedDateIso();
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) {
        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                  child: Text(
                    '操作を選択（基準日: $dateStr）',
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w800,
                      color: Color(0xFF0F172A),
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                _SheetActionTile(
                  icon: Icons.receipt_long_rounded,
                  iconColor: const Color(0xFF0F766E),
                  title: '請求書・領収書アップロード',
                  subtitle: 'AI解析して請求書を登録・トラック予約と連携',
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    context.push('/upload?date=$dateStr');
                  },
                ),
                _SheetActionTile(
                  icon: Icons.content_cut_rounded,
                  iconColor: const Color(0xFFEA580C),
                  title: '利用履歴から領収書を分割登録',
                  subtitle: '給油などの利用履歴スクショを1件ずつ切り出して領収書化',
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    context.push('/usage-history-upload?date=$dateStr');
                  },
                ),
                _SheetActionTile(
                  icon: Icons.local_shipping_rounded,
                  iconColor: const Color(0xFF4F46E5),
                  title: 'トラック領収書・更新',
                  subtitle: '支払済みのトラック領収書を登録・既存予約を更新',
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    context.push('/truck-new?date=$dateStr&state=paid');
                  },
                ),
                _SheetActionTile(
                  icon: Icons.add_circle_outline_rounded,
                  iconColor: const Color(0xFF2563EB),
                  title: 'トラック予約を追加',
                  subtitle: '選択日の新しいトラック予約を手動登録',
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    context.push('/truck-new?date=$dateStr');
                  },
                ),
                _SheetActionTile(
                  icon: Icons.menu_book_rounded,
                  iconColor: const Color(0xFF7C3AED),
                  title: '通帳照合',
                  subtitle: '通帳画像を読み取って入金と請求を照合',
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    context.push('/passbook-upload');
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final isDesktop = constraints.maxWidth >= 840;
        return Scaffold(
          appBar: _buildAppBar(isDesktop),
          floatingActionButton: isDesktop
              ? null
              : FloatingActionButton(
                  heroTag: 'mobile_add_fab',
                  onPressed: _showCreateActionSheet,
                  tooltip: '登録・照合メニュー',
                  child: const Icon(Icons.add_rounded),
                ),
          body: _isLoading
              ? const Center(child: CircularProgressIndicator())
              : isDesktop
                  ? _buildDesktopBody()
                  : _buildMobileBody(),
        );
      },
    );
  }

  PreferredSizeWidget _buildAppBar(bool isDesktop) {
    if (isDesktop) {
      return AppBar(
        title: const Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.local_shipping_rounded, color: Color(0xFF4F46E5)),
            SizedBox(width: 10),
            Text(
              'TruckManager',
              style: TextStyle(fontWeight: FontWeight.w800),
            ),
          ],
        ),
        actions: [
          TextButton.icon(
            onPressed: () => context.push('/event-billing'),
            icon: const Icon(Icons.analytics_outlined, size: 19),
            label: const Text('イベント別請求'),
          ),
          TextButton.icon(
            onPressed: () => context.push('/payment-history'),
            icon: Badge(
              isLabelVisible: _unmatchedPaymentCount > 0,
              label: Text('$_unmatchedPaymentCount'),
              child: const Icon(Icons.history_rounded, size: 19),
            ),
            label: const Text('支払い履歴'),
          ),
          TextButton.icon(
            onPressed: () => context.push('/passbook-upload'),
            icon: const Icon(Icons.menu_book_rounded, size: 19),
            label: const Text('通帳照合'),
          ),
          const SizedBox(width: 8),
          Padding(
            padding: const EdgeInsets.only(right: 16),
            child: FilledButton.icon(
              onPressed: _showCreateActionSheet,
              icon: const Icon(Icons.add_rounded, size: 18),
              label: const Text('新規登録'),
            ),
          ),
        ],
      );
    }

    return AppBar(
      title: const Text(
        'TruckManager',
        style: TextStyle(fontWeight: FontWeight.w800, fontSize: 19),
      ),
      actions: [
        IconButton(
          tooltip: 'イベント別請求',
          onPressed: () => context.push('/event-billing'),
          icon: const Icon(Icons.analytics_outlined),
        ),
        IconButton(
          tooltip: '支払い履歴',
          onPressed: () => context.push('/payment-history'),
          icon: Badge(
            isLabelVisible: _unmatchedPaymentCount > 0,
            label: Text('$_unmatchedPaymentCount'),
            child: const Icon(Icons.history_rounded),
          ),
        ),
        PopupMenuButton<String>(
          tooltip: 'その他メニュー',
          onSelected: (value) {
            final dateStr = _selectedDateIso();
            switch (value) {
              case 'passbook':
                context.push('/passbook-upload');
                break;
              case 'truck_new':
                context.push('/truck-new?date=$dateStr');
                break;
              case 'truck_receipt':
                context.push('/truck-new?date=$dateStr&state=paid');
                break;
              case 'upload':
                context.push('/upload?date=$dateStr');
                break;
              case 'usage_history':
                context.push('/usage-history-upload?date=$dateStr');
                break;
            }
          },
          itemBuilder: (context) => const [
            PopupMenuItem(
              value: 'passbook',
              child: ListTile(
                leading: Icon(Icons.menu_book_rounded),
                title: Text('通帳照合'),
                dense: true,
                contentPadding: EdgeInsets.zero,
              ),
            ),
            PopupMenuItem(
              value: 'truck_new',
              child: ListTile(
                leading: Icon(Icons.add_circle_outline_rounded),
                title: Text('予約追加'),
                dense: true,
                contentPadding: EdgeInsets.zero,
              ),
            ),
            PopupMenuItem(
              value: 'truck_receipt',
              child: ListTile(
                leading: Icon(Icons.local_shipping_rounded),
                title: Text('トラック領収書・更新'),
                dense: true,
                contentPadding: EdgeInsets.zero,
              ),
            ),
            PopupMenuItem(
              value: 'upload',
              child: ListTile(
                leading: Icon(Icons.receipt_long_rounded),
                title: Text('請求書アップロード'),
                dense: true,
                contentPadding: EdgeInsets.zero,
              ),
            ),
            PopupMenuItem(
              value: 'usage_history',
              child: ListTile(
                leading: Icon(Icons.content_cut_rounded),
                title: Text('利用履歴から分割登録'),
                dense: true,
                contentPadding: EdgeInsets.zero,
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildMobileBody() {
    final monthTotal = _focusedMonthBilledTotal();
    final filtered = _filteredDisplayRecords();

    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 96),
      children: [
        Row(
          children: [
            Expanded(
              child: _KpiTileCard(
                label: '未払金合計',
                value: formatYen(_unpaidTotalAmount),
                subLabel: '$_unpaidCount件',
                accentColor: const Color(0xFFDC2626),
                icon: Icons.payments_outlined,
                onTap: () {
                  setState(() {
                    _viewMode = _OrderListViewMode.unpaid;
                    _statusFilter = null;
                  });
                },
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _KpiTileCard(
                label: '${_focusedDay.month}月の請求',
                value: formatYen(monthTotal),
                subLabel: 'イベント別集計 →',
                accentColor: const Color(0xFF4F46E5),
                icon: Icons.analytics_outlined,
                onTap: _openFocusedMonthBilling,
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              _QuickActionPill(
                icon: Icons.analytics_outlined,
                label: 'イベント別請求',
                color: const Color(0xFF4F46E5),
                onTap: () => context.push('/event-billing'),
              ),
              const SizedBox(width: 8),
              _QuickActionPill(
                icon: Icons.history_rounded,
                label: _unmatchedPaymentCount > 0
                    ? '支払い履歴 (未照合 $_unmatchedPaymentCount件)'
                    : '支払い履歴',
                color: _unmatchedPaymentCount > 0
                    ? const Color(0xFF7C3AED)
                    : const Color(0xFF334155),
                onTap: () => context.push('/payment-history'),
              ),
              const SizedBox(width: 8),
              _QuickActionPill(
                icon: Icons.menu_book_rounded,
                label: '通帳照合',
                color: const Color(0xFF0F766E),
                onTap: () => context.push('/passbook-upload'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        _buildCalendarCard(isCompact: true),
        const SizedBox(height: 8),
        _buildOrdersControls(isDesktop: false),
        const SizedBox(height: 8),
        _buildOrdersSectionHeader(filtered.length),
        const SizedBox(height: 6),
        if (filtered.isEmpty)
          _buildOrdersEmptyState()
        else
          ...filtered.map(
            (rec) => OrderCard(
              record: rec,
              resolvedEventName: resolveEventName(rec, _recordsById),
              overrideAmount: _resolveDisplayOverrideAmount(rec),
              showDate: _viewMode != _OrderListViewMode.selectedDay,
              onTap: () => context.push('/order/${rec.id}'),
            ),
          ),
      ],
    );
  }

  Widget _buildDesktopBody() {
    final monthTotal = _focusedMonthBilledTotal();
    final filtered = _filteredDisplayRecords();

    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1320),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 16, 24, 20),
          child: Column(
            children: [
              Row(
                children: [
                  Expanded(
                    child: _KpiTileCard(
                      label: '未払金合計',
                      value: formatYen(_unpaidTotalAmount),
                      subLabel: '未払い $_unpaidCount件（クリックで一覧）',
                      accentColor: const Color(0xFFDC2626),
                      icon: Icons.payments_outlined,
                      onTap: () {
                        setState(() {
                          _viewMode = _OrderListViewMode.unpaid;
                          _statusFilter = null;
                        });
                      },
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: _KpiTileCard(
                      label: '${_focusedDay.month}月の請求合計',
                      value: formatYen(monthTotal),
                      subLabel: 'この月の内訳を見る →',
                      accentColor: const Color(0xFF4F46E5),
                      icon: Icons.calendar_month_rounded,
                      onTap: _openFocusedMonthBilling,
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: _KpiTileCard(
                      label: '未照合入金',
                      value: '$_unmatchedPaymentCount件',
                      subLabel: '支払い履歴で確認 →',
                      accentColor: const Color(0xFF7C3AED),
                      icon: Icons.link_off_rounded,
                      onTap: () => context.push('/payment-history'),
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: _KpiTileCard(
                      label: 'イベント別・期間別',
                      value: '請求集計',
                      subLabel: 'Event Name と期間で検索 →',
                      accentColor: const Color(0xFF0F766E),
                      icon: Icons.analytics_outlined,
                      onTap: () => context.push('/event-billing'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 18),
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      flex: 5,
                      child: SingleChildScrollView(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _buildCalendarCard(isCompact: false),
                            const SizedBox(height: 12),
                            _buildDesktopQuickActionsCard(),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 20),
                    Expanded(
                      flex: 7,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _buildOrdersControls(isDesktop: true),
                          const SizedBox(height: 10),
                          _buildOrdersSectionHeader(filtered.length),
                          const SizedBox(height: 8),
                          Expanded(
                            child: filtered.isEmpty
                                ? SingleChildScrollView(
                                    child: _buildOrdersEmptyState(),
                                  )
                                : ListView.builder(
                                    itemCount: filtered.length,
                                    itemBuilder: (context, index) {
                                      final rec = filtered[index];
                                      return OrderCard(
                                        record: rec,
                                        resolvedEventName:
                                            resolveEventName(rec, _recordsById),
                                        overrideAmount:
                                            _resolveDisplayOverrideAmount(rec),
                                        showDate: _viewMode !=
                                            _OrderListViewMode.selectedDay,
                                        onTap: () =>
                                            context.push('/order/${rec.id}'),
                                      );
                                    },
                                  ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDesktopQuickActionsCard() {
    final dateStr = _selectedDateIso();
    return Card(
      elevation: 0,
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: Color(0xFFE2E8F0)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'クイック登録（基準日: $dateStr）',
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: Color(0xFF475569),
              ),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.tonalIcon(
                  onPressed: () => context.push('/upload?date=$dateStr'),
                  icon: const Icon(Icons.receipt_long_rounded, size: 18),
                  label: const Text('請求書アップロード'),
                ),
                FilledButton.tonalIcon(
                  onPressed: () =>
                      context.push('/usage-history-upload?date=$dateStr'),
                  icon: const Icon(Icons.content_cut_rounded, size: 18),
                  label: const Text('利用履歴を分割'),
                ),
                FilledButton.tonalIcon(
                  onPressed: () =>
                      context.push('/truck-new?date=$dateStr&state=paid'),
                  icon: const Icon(Icons.local_shipping_rounded, size: 18),
                  label: const Text('トラック領収書・更新'),
                ),
                OutlinedButton.icon(
                  onPressed: () => context.push('/truck-new?date=$dateStr'),
                  icon: const Icon(Icons.add_circle_outline_rounded, size: 18),
                  label: const Text('予約追加'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCalendarCard({required bool isCompact}) {
    return Card(
      elevation: 0,
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: Color(0xFFE2E8F0)),
      ),
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          isCompact ? 8 : 14,
          isCompact ? 6 : 12,
          isCompact ? 8 : 14,
          isCompact ? 8 : 12,
        ),
        child: Column(
          children: [
            Row(
              children: [
                IconButton(
                  tooltip: '前の期間',
                  onPressed: () => _shiftCalendarPage(-1),
                  icon: const Icon(Icons.chevron_left_rounded),
                  visualDensity: VisualDensity.compact,
                ),
                Expanded(
                  child: Text(
                    '${_focusedDay.year}年${_focusedDay.month}月',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      color: Color(0xFF0F172A),
                    ),
                  ),
                ),
                IconButton(
                  tooltip: '次の期間',
                  onPressed: () => _shiftCalendarPage(1),
                  icon: const Icon(Icons.chevron_right_rounded),
                  visualDensity: VisualDensity.compact,
                ),
                TextButton(
                  onPressed: _jumpToToday,
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  child: const Text('今日'),
                ),
                PopupMenuButton<CalendarFormat>(
                  tooltip: '表示切替',
                  initialValue: _calendarFormat,
                  onSelected: (format) {
                    setState(() => _calendarFormat = format);
                  },
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF1F5F9),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      _calendarFormatLabel(_calendarFormat),
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFF334155),
                      ),
                    ),
                  ),
                  itemBuilder: (context) => const [
                    PopupMenuItem(
                      value: CalendarFormat.month,
                      child: Text('月表示'),
                    ),
                    PopupMenuItem(
                      value: CalendarFormat.twoWeeks,
                      child: Text('2週間表示'),
                    ),
                    PopupMenuItem(
                      value: CalendarFormat.week,
                      child: Text('週表示'),
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 6),
            TableCalendar<OrderRecord>(
              firstDay: _firstDay,
              lastDay: _lastDay,
              focusedDay: _focusedDay,
              calendarFormat: _calendarFormat,
              headerVisible: false,
              rowHeight: isCompact ? 34 : 46,
              daysOfWeekHeight: isCompact ? 20 : 24,
              availableGestures: AvailableGestures.horizontalSwipe,
              startingDayOfWeek: StartingDayOfWeek.sunday,
              eventLoader: _getEventsForDay,
              selectedDayPredicate: (day) => isSameDay(_selectedDay, day),
              onDaySelected: (selectedDay, focusedDay) {
                setState(() {
                  _selectedDay = _normalizeUtc(selectedDay);
                  _focusedDay = _normalizeUtc(focusedDay);
                  _viewMode = _OrderListViewMode.selectedDay;
                });
              },
              onFormatChanged: (format) {
                if (_calendarFormat != format) {
                  setState(() => _calendarFormat = format);
                }
              },
              onPageChanged: (focusedDay) {
                setState(() {
                  _focusedDay = _normalizeUtc(focusedDay);
                });
              },
              calendarStyle: CalendarStyle(
                outsideDaysVisible: true,
                cellMargin: const EdgeInsets.all(2),
                todayDecoration: BoxDecoration(
                  color: const Color(0xFF4F46E5).withValues(alpha: 0.16),
                  shape: BoxShape.circle,
                ),
                todayTextStyle: const TextStyle(
                  color: Color(0xFF312E81),
                  fontWeight: FontWeight.w800,
                ),
                selectedDecoration: const BoxDecoration(
                  color: Color(0xFF4F46E5),
                  shape: BoxShape.circle,
                ),
                selectedTextStyle: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w800,
                ),
              ),
              calendarBuilders: CalendarBuilders<OrderRecord>(
                dowBuilder: (context, day) {
                  const labels = ['日', '月', '火', '水', '木', '金', '土'];
                  final idx = day.weekday % 7;
                  Color color = const Color(0xFF475569);
                  if (idx == 0) color = const Color(0xFFDC2626);
                  if (idx == 6) color = const Color(0xFF2563EB);
                  return Center(
                    child: Text(
                      labels[idx],
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: color,
                      ),
                    ),
                  );
                },
                markerBuilder: (context, day, events) {
                  if (events.isEmpty) return null;
                  final dots = events.take(4).toList();
                  return Positioned(
                    bottom: 3,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: dots
                          .map(
                            (e) => Container(
                              width: 5.5,
                              height: 5.5,
                              margin:
                                  const EdgeInsets.symmetric(horizontal: 1.2),
                              decoration: BoxDecoration(
                                color: stateColor(e.capsule.state),
                                shape: BoxShape.circle,
                              ),
                            ),
                          )
                          .toList(),
                    ),
                  );
                },
              ),
            ),
            const SizedBox(height: 8),
            const Wrap(
              spacing: 12,
              runSpacing: 4,
              alignment: WrapAlignment.center,
              children: [
                _LegendDot(label: '未払い', color: Color(0xFFDC2626)),
                _LegendDot(label: '支払済', color: Color(0xFF059669)),
                _LegendDot(label: '予約済', color: Color(0xFF2563EB)),
                _LegendDot(label: '出発済', color: Color(0xFFD97706)),
              ],
            ),
          ],
        ),
      ),
    );
  }

  String _calendarFormatLabel(CalendarFormat format) {
    switch (format) {
      case CalendarFormat.month:
        return '月';
      case CalendarFormat.twoWeeks:
        return '2週';
      case CalendarFormat.week:
        return '週';
    }
  }

  Widget _buildOrdersControls({required bool isDesktop}) {
    final dayCount = _getEventsForDay(_selectedDay ?? _focusedDay).length;
    final monthCount = _recordsForCurrentMonth().length;

    ChoiceChip modeChip({
      required String label,
      required _OrderListViewMode mode,
      required VoidCallback onSelected,
    }) {
      return ChoiceChip(
        label: Text(label),
        selected: _viewMode == mode,
        showCheckmark: false,
        visualDensity: VisualDensity.compact,
        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 0),
        labelPadding: const EdgeInsets.symmetric(horizontal: 2),
        labelStyle: const TextStyle(fontSize: 12),
        onSelected: (_) => onSelected(),
      );
    }

    final modeChips = <Widget>[
      modeChip(
        label: '選択日 ($dayCount)',
        mode: _OrderListViewMode.selectedDay,
        onSelected: () {
          setState(() => _viewMode = _OrderListViewMode.selectedDay);
        },
      ),
      modeChip(
        label: '表示月 ($monthCount)',
        mode: _OrderListViewMode.currentMonth,
        onSelected: () {
          setState(() => _viewMode = _OrderListViewMode.currentMonth);
        },
      ),
      modeChip(
        label: '未払い ($_unpaidCount)',
        mode: _OrderListViewMode.unpaid,
        onSelected: () {
          setState(() {
            _viewMode = _OrderListViewMode.unpaid;
            _statusFilter = null;
          });
        },
      ),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (isDesktop)
          Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: modeChips,
          )
        else
          Row(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      modeChips[0],
                      const SizedBox(width: 6),
                      modeChips[1],
                      const SizedBox(width: 6),
                      modeChips[2],
                    ],
                  ),
                ),
              ),
              IconButton(
                tooltip: 'イベント名で検索',
                visualDensity: VisualDensity.compact,
                constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
                padding: EdgeInsets.zero,
                onPressed: () {
                  setState(() => _showMobileSearch = !_showMobileSearch);
                },
                icon: Icon(
                  _showMobileSearch || _searchQuery.isNotEmpty
                      ? Icons.search_off_rounded
                      : Icons.search_rounded,
                  color: const Color(0xFF4F46E5),
                ),
              ),
            ],
          ),
        if (isDesktop || _showMobileSearch || _searchQuery.isNotEmpty) ...[
          const SizedBox(height: 8),
          TextField(
            controller: _searchController,
            decoration: InputDecoration(
              hintText: 'Event Name・会社名・予約者で絞り込み',
              prefixIcon: const Icon(Icons.search_rounded, size: 19),
              suffixIcon: _searchQuery.isNotEmpty
                  ? IconButton(
                      icon: const Icon(Icons.close_rounded, size: 18),
                      onPressed: () => _searchController.clear(),
                    )
                  : null,
              isDense: true,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 12,
                vertical: 10,
              ),
            ),
          ),
        ],
        if (_viewMode != _OrderListViewMode.unpaid) ...[
          const SizedBox(height: 8),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                _statusFilterChip(null, 'すべて'),
                const SizedBox(width: 6),
                _statusFilterChip(model.State.unpaid, '未払い'),
                const SizedBox(width: 6),
                _statusFilterChip(model.State.paid, '支払済み'),
                const SizedBox(width: 6),
                _statusFilterChip(model.State.reserved, '予約済み'),
                const SizedBox(width: 6),
                _statusFilterChip(model.State.outset, '出発済み'),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _statusFilterChip(model.State? state, String label) {
    final selected = _statusFilter == state;
    return ChoiceChip(
      label: Text(label),
      selected: selected,
      visualDensity: VisualDensity.compact,
      onSelected: (_) {
        setState(() => _statusFilter = state);
      },
    );
  }

  Widget _buildOrdersSectionHeader(int count) {
    final String title;
    switch (_viewMode) {
      case _OrderListViewMode.selectedDay:
        final d = _selectedDay ?? _focusedDay;
        title = '${formatJapaneseMonthDay(d)} の予定・請求 ($count件)';
        break;
      case _OrderListViewMode.currentMonth:
        title = '${_focusedDay.year}年${_focusedDay.month}月の予定・請求 ($count件)';
        break;
      case _OrderListViewMode.unpaid:
        title = '未払いの予定・請求 ($count件)';
        break;
    }

    return Row(
      children: [
        Expanded(
          child: Text(
            title,
            style: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w800,
              color: Color(0xFF0F172A),
            ),
          ),
        ),
        TextButton.icon(
          onPressed: () {
            final dateStr = _selectedDateIso();
            context.push('/truck-new?date=$dateStr');
          },
          icon: const Icon(Icons.add_rounded, size: 17),
          label: const Text('予約追加'),
          style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
        ),
      ],
    );
  }

  Widget _buildOrdersEmptyState() {
    final dateStr = _selectedDateIso();
    return Card(
      elevation: 0,
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: Color(0xFFE2E8F0)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 28),
        child: Column(
          children: [
            const Icon(
              Icons.event_busy_rounded,
              size: 40,
              color: Color(0xFF94A3B8),
            ),
            const SizedBox(height: 10),
            Text(
              _viewMode == _OrderListViewMode.unpaid
                  ? '未払いの請求はありません'
                  : '該当する予定・請求はありません',
              style: const TextStyle(
                fontSize: 14.5,
                fontWeight: FontWeight.w700,
                color: Color(0xFF334155),
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
                if (_statusFilter != null || _searchQuery.isNotEmpty)
                  OutlinedButton.icon(
                    onPressed: () {
                      setState(() {
                        _statusFilter = null;
                        _searchController.clear();
                      });
                    },
                    icon: const Icon(Icons.filter_alt_off_rounded, size: 17),
                    label: const Text('絞り込みを解除'),
                  )
                else
                  FilledButton.tonalIcon(
                    onPressed: () => context.push('/truck-new?date=$dateStr'),
                    icon: const Icon(Icons.add_rounded, size: 17),
                    label: const Text('この日に予約を追加'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _KpiTileCard extends StatelessWidget {
  final String label;
  final String value;
  final String subLabel;
  final Color accentColor;
  final IconData icon;
  final VoidCallback? onTap;

  const _KpiTileCard({
    required this.label,
    required this.value,
    required this.subLabel,
    required this.accentColor,
    required this.icon,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      elevation: 0,
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: accentColor.withValues(alpha: 0.22)),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(icon, size: 16, color: accentColor),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFF475569),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(
                  value,
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    color: accentColor,
                    letterSpacing: -0.3,
                  ),
                ),
              ),
              const SizedBox(height: 2),
              Text(
                subLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: Color(0xFF64748B),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _QuickActionPill extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;

  const _QuickActionPill({
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(22),
        side: BorderSide(color: color.withValues(alpha: 0.28)),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 16, color: color),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: color,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _LegendDot extends StatelessWidget {
  final String label;
  final Color color;

  const _LegendDot({required this.label, required this.color});

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 7,
          height: 7,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 4),
        Text(
          label,
          style: const TextStyle(
            fontSize: 11,
            color: Color(0xFF64748B),
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }
}

class _SheetActionTile extends StatelessWidget {
  final IconData icon;
  final Color iconColor;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  const _SheetActionTile({
    required this.icon,
    required this.iconColor,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return ListTile(
      onTap: onTap,
      leading: Container(
        width: 42,
        height: 42,
        decoration: BoxDecoration(
          color: iconColor.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Icon(icon, color: iconColor),
      ),
      title: Text(
        title,
        style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14.5),
      ),
      subtitle: Text(
        subtitle,
        style: const TextStyle(fontSize: 12, color: Color(0xFF64748B)),
      ),
      trailing: const Icon(Icons.chevron_right_rounded),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    );
  }
}
