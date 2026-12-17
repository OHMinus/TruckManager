import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../services/firestore_service.dart';
import '../utils/billing_utils.dart';
import '../widgets/order_card.dart';

class EventBillingPage extends StatefulWidget {
  final String? initialEventName;
  final String? initialStartDate;
  final String? initialEndDate;
  final String? initialPreset;
  final Stream<List<OrderRecord>>? ordersStream;

  /// イベント別請求集計画面のウィジェットを生成する。
  ///
  /// - [key]: ウィジェットの識別キー。
  /// - [initialEventName]: 初期表示時に設定するイベント名検索クエリ。
  /// - [initialStartDate]: 初期表示時の開始日文字列。
  /// - [initialEndDate]: 初期表示時の終了日文字列。
  /// - [initialPreset]: 初期表示時の期間プリセット名。
  /// - [ordersStream]: 注文・請求レコードのストリーム（テスト注入用、省略時は Firestore から購読）。
  const EventBillingPage({
    super.key,
    this.initialEventName,
    this.initialStartDate,
    this.initialEndDate,
    this.initialPreset,
    this.ordersStream,
  });

  /// このウィジェットに対応する状態オブジェクトを生成する。
  ///
  /// 戻り値: [_EventBillingPageState] のインスタンス。
  @override
  State<EventBillingPage> createState() => _EventBillingPageState();
}

class _EventBillingPageState extends State<EventBillingPage> {
  final TextEditingController _eventQueryController = TextEditingController();

  StreamSubscription<List<OrderRecord>>? _recordsSub;
  List<OrderRecord> _allRecords = [];
  bool _isLoading = true;
  String? _loadError;

  BillingPeriodPreset _preset = BillingPeriodPreset.thisMonth;
  DateTime? _customStart;
  DateTime? _customEnd;
  String? _selectedExactEvent;
  BillingStatusFilter _statusFilter = BillingStatusFilter.billed;
  BillingTypeFilter _typeFilter = BillingTypeFilter.all;
  EventBillingSort _sortBy = EventBillingSort.amountDesc;
  final Set<String> _expandedEvents = <String>{};

  /// 初期フィルター条件を適用し、検索リスナー登録および注文ストリーム購読を開始する。
  @override
  void initState() {
    super.initState();
    _initFiltersFromWidget();
    _eventQueryController.addListener(_onQueryChanged);

    final stream =
        widget.ordersStream ?? FirestoreService().getOrderRecordsStream();
    _recordsSub = stream.listen(
      (records) {
        if (!mounted) return;
        setState(() {
          _allRecords = records;
          _isLoading = false;
          _loadError = null;
        });
      },
      onError: (Object error) {
        if (!mounted) return;
        setState(() {
          _isLoading = false;
          _loadError = error.toString();
        });
      },
    );
  }

  /// ウィジェットの初期パラメータから期間フィルターおよびイベント名検索クエリを初期化する。
  void _initFiltersFromWidget() {
    final start = FirestoreService.parseFlexibleDate(widget.initialStartDate);
    final end = FirestoreService.parseFlexibleDate(widget.initialEndDate);

    if (start != null || end != null) {
      _preset = BillingPeriodPreset.custom;
      _customStart = start;
      _customEnd = end;
    } else {
      _preset = _parsePreset(widget.initialPreset);
    }

    final initialEvent = widget.initialEventName?.trim() ?? '';
    if (initialEvent.isNotEmpty) {
      _eventQueryController.text = initialEvent;
    }
  }

  /// プリセット文字列を対応する [BillingPeriodPreset] へ変換する。
  ///
  /// - [raw]: クエリパラメータ等で渡されたプリセット名文字列。
  /// 戻り値: 対応する [BillingPeriodPreset]（未知または未指定時は [BillingPeriodPreset.thisMonth]）。
  BillingPeriodPreset _parsePreset(String? raw) {
    switch (raw?.trim()) {
      case 'lastMonth':
        return BillingPeriodPreset.lastMonth;
      case 'last3Months':
        return BillingPeriodPreset.last3Months;
      case 'thisYear':
        return BillingPeriodPreset.thisYear;
      case 'allTime':
        return BillingPeriodPreset.allTime;
      case 'thisMonth':
      default:
        return BillingPeriodPreset.thisMonth;
    }
  }

  /// イベント名検索テキストの変更時に完全一致選択を解除して再描画する。
  void _onQueryChanged() {
    if (!mounted) return;
    setState(() {
      if (_eventQueryController.text.trim().isNotEmpty) {
        _selectedExactEvent = null;
      }
    });
  }

  /// ストリーム購読と検索用 [TextEditingController] を破棄する。
  @override
  void dispose() {
    _recordsSub?.cancel();
    _eventQueryController.removeListener(_onQueryChanged);
    _eventQueryController.dispose();
    super.dispose();
  }

  /// 現在有効な期間フィルターの UTC 日付範囲を返す。
  ///
  /// 戻り値: カスタム指定またはプリセットから解決された [DateRangeUtc]。
  DateRangeUtc _activeRange() {
    if (_preset == BillingPeriodPreset.custom) {
      return DateRangeUtc(start: _customStart, end: _customEnd);
    }
    return resolvePresetRange(_preset);
  }

  /// 現在の期間プリセットと日付範囲に応じた表示ラベルを返す。
  ///
  /// - [range]: 表示対象の日付範囲。
  /// 戻り値: サマリーカードに表示する期間ラベル文字列。
  String _activePeriodLabel(DateRangeUtc range) {
    switch (_preset) {
      case BillingPeriodPreset.thisMonth:
        return '今月 (${_rangeText(range)})';
      case BillingPeriodPreset.lastMonth:
        return '先月 (${_rangeText(range)})';
      case BillingPeriodPreset.last3Months:
        return '過去3ヶ月 (${_rangeText(range)})';
      case BillingPeriodPreset.thisYear:
        return '今年 (${_rangeText(range)})';
      case BillingPeriodPreset.allTime:
        return '全期間';
      case BillingPeriodPreset.custom:
        if (range.start == null && range.end == null) return '全期間';
        return '指定期間 (${_rangeText(range)})';
    }
  }

  /// 日付範囲を `'YYYY/MM/DD 〜 YYYY/MM/DD'` 形式の文字列へ整形する。
  ///
  /// - [range]: 整形対象の日付範囲。
  /// 戻り値: 開始日と終了日を連結した期間表記文字列。
  String _rangeText(DateRangeUtc range) {
    final s = range.start != null ? formatDateSlash(range.start!) : '指定なし';
    final e = range.end != null ? formatDateSlash(range.end!) : '指定なし';
    return '$s 〜 $e';
  }

  /// 期間プリセットを切り替え、カスタム日付範囲も同期して状態を更新する。
  ///
  /// - [preset]: 新たに選択する期間プリセット。
  void _selectPreset(BillingPeriodPreset preset) {
    setState(() {
      _preset = preset;
      if (preset != BillingPeriodPreset.custom) {
        final range = resolvePresetRange(preset);
        _customStart = range.start;
        _customEnd = range.end;
      }
    });
  }

  /// 開始日または終了日の単一日付ピッカーを表示し、カスタム期間を更新する。
  ///
  /// - [isStart]: `true` の場合は開始日、`false` の場合は終了日を選択する。
  Future<void> _pickSingleDate({required bool isStart}) async {
    final active = _activeRange();
    final now = DateTime.now();
    final initial = isStart
        ? (active.start ?? DateTime(now.year, now.month, 1))
        : (active.end ?? DateTime(now.year, now.month, now.day));

    final picked = await showDatePicker(
      context: context,
      initialDate: DateTime(initial.year, initial.month, initial.day),
      firstDate: DateTime(2020, 1, 1),
      lastDate: DateTime(2035, 12, 31),
    );
    if (picked == null || !mounted) return;

    final pickedUtc = DateTime.utc(picked.year, picked.month, picked.day);
    setState(() {
      _preset = BillingPeriodPreset.custom;
      if (isStart) {
        _customStart = pickedUtc;
        _customEnd = active.end;
        if (_customEnd != null && _customStart!.isAfter(_customEnd!)) {
          _customEnd = _customStart;
        }
      } else {
        _customStart = active.start;
        _customEnd = pickedUtc;
        if (_customStart != null && _customEnd!.isBefore(_customStart!)) {
          _customStart = _customEnd;
        }
      }
    });
  }

  /// 日付範囲ピッカーを表示し、選択された開始日・終了日でカスタム期間を更新する。
  Future<void> _pickDateRange() async {
    final active = _activeRange();
    final now = DateTime.now();
    final initStart = active.start != null
        ? DateTime(active.start!.year, active.start!.month, active.start!.day)
        : DateTime(now.year, now.month, 1);
    final initEnd = active.end != null
        ? DateTime(active.end!.year, active.end!.month, active.end!.day)
        : DateTime(now.year, now.month + 1, 0);

    final normalizedEnd = initEnd.isBefore(initStart) ? initStart : initEnd;

    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2020, 1, 1),
      lastDate: DateTime(2035, 12, 31),
      initialDateRange: DateTimeRange(start: initStart, end: normalizedEnd),
    );
    if (picked == null || !mounted) return;

    setState(() {
      _preset = BillingPeriodPreset.custom;
      _customStart = DateTime.utc(
          picked.start.year, picked.start.month, picked.start.day);
      _customEnd =
          DateTime.utc(picked.end.year, picked.end.month, picked.end.day);
    });
  }

  /// 期間・イベント名・ステータス・種別・並び順のすべてのフィルター条件を既定状態へリセットする。
  void _resetAllFilters() {
    setState(() {
      _preset = BillingPeriodPreset.allTime;
      _customStart = null;
      _customEnd = null;
      _selectedExactEvent = null;
      _eventQueryController.clear();
      _statusFilter = BillingStatusFilter.billed;
      _typeFilter = BillingTypeFilter.all;
      _sortBy = EventBillingSort.amountDesc;
    });
  }

  /// 現在のフィルター条件で集計したイベント別請求画面の UI を構築する。
  ///
  /// - [context]: ビルドコンテキスト。
  /// 戻り値: 画面全体の [Widget]。
  @override
  Widget build(BuildContext context) {
    final range = _activeRange();
    final summary = aggregateEventBilling(
      _allRecords,
      startDate: range.start,
      endDate: range.end,
      eventQuery: _eventQueryController.text,
      exactEventName: _selectedExactEvent,
      statusFilter: _statusFilter,
      typeFilter: _typeFilter,
      sortBy: _sortBy,
    );

    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'イベント別 請求集計',
          style: TextStyle(fontWeight: FontWeight.w700),
        ),
        actions: [
          if (_preset != BillingPeriodPreset.allTime ||
              _eventQueryController.text.isNotEmpty ||
              _selectedExactEvent != null ||
              _statusFilter != BillingStatusFilter.billed ||
              _typeFilter != BillingTypeFilter.all)
            TextButton.icon(
              onPressed: _resetAllFilters,
              icon: const Icon(Icons.restart_alt_rounded, size: 18),
              label: const Text('リセット'),
            ),
        ],
      ),
      body: LayoutBuilder(
        builder: (context, constraints) {
          final isDesktop = constraints.maxWidth >= 840;
          final horizontalPadding = isDesktop ? 24.0 : 12.0;

          if (_isLoading) {
            return const Center(child: CircularProgressIndicator());
          }
          if (_loadError != null) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.error_outline,
                        size: 44, color: Color(0xFFDC2626)),
                    const SizedBox(height: 12),
                    Text('データの取得に失敗しました: $_loadError'),
                  ],
                ),
              ),
            );
          }

          return Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1160),
              child: ListView(
                padding: EdgeInsets.fromLTRB(
                  horizontalPadding,
                  14,
                  horizontalPadding,
                  32,
                ),
                children: [
                  _buildFilterCard(summary, isDesktop),
                  const SizedBox(height: 12),
                  _buildSummaryHeroCard(summary, range, isDesktop),
                  const SizedBox(height: 16),
                  _buildBreakdownHeader(summary),
                  const SizedBox(height: 8),
                  if (summary.groups.isEmpty)
                    _buildEmptyState()
                  else
                    ...summary.groups.map(
                      (group) => _buildEventGroupCard(
                        group,
                        summary.totalAmount,
                        summary.groups.length,
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  /// 期間・イベント名・ステータス・種別・並び順を操作するフィルターカードを構築する。
  ///
  /// - [summary]: 利用可能なイベント名一覧を含む集計結果。
  /// - [isDesktop]: デスクトップ幅で表示するかどうか。
  /// 戻り値: フィルターカードの [Widget]。
  Widget _buildFilterCard(EventBillingSummary summary, bool isDesktop) {
    final activeRange = _activeRange();
    final startLabel = activeRange.start != null
        ? formatDateSlash(activeRange.start!)
        : '開始日 (指定なし)';
    final endLabel = activeRange.end != null
        ? formatDateSlash(activeRange.end!)
        : '終了日 (指定なし)';

    return Card(
      elevation: 0,
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: Color(0xFFE2E8F0)),
      ),
      child: Padding(
        padding: EdgeInsets.all(isDesktop ? 16 : 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Row(
              children: [
                Icon(Icons.date_range_rounded,
                    size: 18, color: Color(0xFF4F46E5)),
                SizedBox(width: 6),
                Text(
                  '期間フィルター',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF334155),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                _presetChip(BillingPeriodPreset.thisMonth, '今月'),
                _presetChip(BillingPeriodPreset.lastMonth, '先月'),
                _presetChip(BillingPeriodPreset.last3Months, '過去3ヶ月'),
                _presetChip(BillingPeriodPreset.thisYear, '今年'),
                _presetChip(BillingPeriodPreset.allTime, '全期間'),
              ],
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                _DateBoxButton(
                  label: startLabel,
                  icon: Icons.event_rounded,
                  onTap: () => _pickSingleDate(isStart: true),
                ),
                const Text(
                  '〜',
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    color: Color(0xFF64748B),
                  ),
                ),
                _DateBoxButton(
                  label: endLabel,
                  icon: Icons.event_rounded,
                  onTap: () => _pickSingleDate(isStart: false),
                ),
                OutlinedButton.icon(
                  onPressed: _pickDateRange,
                  icon: const Icon(Icons.calendar_month_rounded, size: 17),
                  label: const Text('期間選択'),
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                  ),
                ),
              ],
            ),
            Divider(height: isDesktop ? 22 : 14),
            const Row(
              children: [
                Icon(Icons.event_note_rounded,
                    size: 18, color: Color(0xFF4F46E5)),
                SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'Event Name (イベント名) で絞り込み',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF334155),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _eventQueryController,
              decoration: InputDecoration(
                hintText: 'Event Name (イベント名) を入力して検索',
                prefixIcon: const Icon(Icons.search_rounded, size: 20),
                suffixIcon: _eventQueryController.text.isNotEmpty
                    ? IconButton(
                        tooltip: '検索をクリア',
                        icon: const Icon(Icons.close_rounded, size: 18),
                        onPressed: () {
                          _eventQueryController.clear();
                        },
                      )
                    : null,
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
              ),
            ),
            if (summary.allAvailableEventNames.isNotEmpty) ...[
              const SizedBox(height: 8),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ChoiceChip(
                        label: const Text('すべて'),
                        visualDensity: VisualDensity.compact,
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        selected: _selectedExactEvent == null &&
                            _eventQueryController.text.trim().isEmpty,
                        onSelected: (_) {
                          setState(() {
                            _selectedExactEvent = null;
                            _eventQueryController.clear();
                          });
                        },
                      ),
                    ),
                    ...summary.allAvailableEventNames.map((name) {
                      final isSelected = _selectedExactEvent == name;
                      return Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ChoiceChip(
                          label: Text(name),
                          visualDensity: VisualDensity.compact,
                          materialTapTargetSize:
                              MaterialTapTargetSize.shrinkWrap,
                          selected: isSelected,
                          onSelected: (selected) {
                            setState(() {
                              if (selected) {
                                _selectedExactEvent = name;
                                _eventQueryController.clear();
                              } else {
                                _selectedExactEvent = null;
                              }
                            });
                          },
                        ),
                      );
                    }),
                  ],
                ),
              ),
            ],
            Divider(height: isDesktop ? 22 : 14),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    _statusChip(BillingStatusFilter.billed, '請求あり'),
                    _statusChip(BillingStatusFilter.unpaidOnly, '未払い'),
                    _statusChip(BillingStatusFilter.paidOnly, '支払済'),
                    _statusChip(BillingStatusFilter.all, 'すべて'),
                  ],
                ),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    _typeChip(BillingTypeFilter.all, '全種別'),
                    _typeChip(BillingTypeFilter.truckOnly, 'レンタカー単体'),
                    _typeChip(BillingTypeFilter.invoiceOnly, '関連費用'),
                  ],
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF8FAFC),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: const Color(0xFFCBD5E1)),
                  ),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<EventBillingSort>(
                      value: _sortBy,
                      isDense: true,
                      items: const [
                        DropdownMenuItem(
                          value: EventBillingSort.amountDesc,
                          child: Text('金額が高い順',
                              style: TextStyle(fontSize: 13)),
                        ),
                        DropdownMenuItem(
                          value: EventBillingSort.latestDateDesc,
                          child: Text('日付が新しい順',
                              style: TextStyle(fontSize: 13)),
                        ),
                        DropdownMenuItem(
                          value: EventBillingSort.nameAsc,
                          child: Text('イベント名順',
                              style: TextStyle(fontSize: 13)),
                        ),
                      ],
                      onChanged: (val) {
                        if (val != null) {
                          setState(() => _sortBy = val);
                        }
                      },
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// 期間プリセット選択用の [ChoiceChip] を構築する。
  ///
  /// - [preset]: チップに対応する期間プリセット。
  /// - [label]: チップに表示するラベル文字列。
  /// 戻り値: 期間プリセット選択用の [Widget]。
  Widget _presetChip(BillingPeriodPreset preset, String label) {
    return ChoiceChip(
      label: Text(label),
      selected: _preset == preset,
      onSelected: (_) => _selectPreset(preset),
      visualDensity: VisualDensity.compact,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 0),
      labelPadding: const EdgeInsets.symmetric(horizontal: 4),
    );
  }

  /// 支払いステータスフィルター選択用の [ChoiceChip] を構築する。
  ///
  /// - [filter]: チップに対応するステータスフィルター。
  /// - [label]: チップに表示するラベル文字列。
  /// 戻り値: ステータスフィルター選択用の [Widget]。
  Widget _statusChip(BillingStatusFilter filter, String label) {
    return ChoiceChip(
      label: Text(label),
      selected: _statusFilter == filter,
      onSelected: (_) => setState(() => _statusFilter = filter),
      visualDensity: VisualDensity.compact,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 0),
      labelPadding: const EdgeInsets.symmetric(horizontal: 4),
    );
  }

  /// 費用種別フィルター選択用の [ChoiceChip] を構築する。
  ///
  /// - [filter]: チップに対応する費用種別フィルター。
  /// - [label]: チップに表示するラベル文字列。
  /// 戻り値: 種別フィルター選択用の [Widget]。
  Widget _typeChip(BillingTypeFilter filter, String label) {
    return ChoiceChip(
      label: Text(label),
      selected: _typeFilter == filter,
      onSelected: (_) => setState(() => _typeFilter = filter),
      visualDensity: VisualDensity.compact,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 0),
      labelPadding: const EdgeInsets.symmetric(horizontal: 4),
    );
  }

  /// 請求合計・支払済み進捗バー・内訳 KPI チップを表示するヒーローサマリーカードを構築する。
  ///
  /// - [summary]: 表示対象のイベント別請求集計結果。
  /// - [range]: 現在適用中の日付範囲。
  /// - [isDesktop]: デスクトップ幅で表示するかどうか。
  /// 戻り値: サマリーヒーローカードの [Widget]。
  Widget _buildSummaryHeroCard(
    EventBillingSummary summary,
    DateRangeUtc range,
    bool isDesktop,
  ) {
    final paidRatio = summary.totalAmount > 0
        ? (summary.paidAmount / summary.totalAmount).clamp(0.0, 1.0)
        : 0.0;
    final activeEventLabel = _selectedExactEvent ??
        (_eventQueryController.text.trim().isNotEmpty
            ? '検索: "${_eventQueryController.text.trim()}"'
            : null);

    return Container(
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFF312E81), Color(0xFF4F46E5)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(18),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF4F46E5).withValues(alpha: 0.2),
            blurRadius: 14,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      padding: EdgeInsets.all(isDesktop ? 20 : 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  _activePeriodLabel(range),
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (activeEventLabel != null)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: Colors.amber.withValues(alpha: 0.25),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    activeEventLabel,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 12),
          const Text(
            '請求合計',
            style: TextStyle(
              color: Color(0xFFE0E7FF),
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 2),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              formatYen(summary.totalAmount),
              style: TextStyle(
                color: Colors.white,
                fontSize: isDesktop ? 34 : 30,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.5,
              ),
            ),
          ),
          if (summary.totalAmount > 0) ...[
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: LinearProgressIndicator(
                value: paidRatio,
                minHeight: 7,
                backgroundColor: Colors.white.withValues(alpha: 0.2),
                valueColor:
                    const AlwaysStoppedAnimation<Color>(Color(0xFF34D399)),
              ),
            ),
          ],
          const SizedBox(height: 14),
          Wrap(
            spacing: 10,
            runSpacing: 8,
            children: [
              _HeroKpiChip(
                label: 'レンタカー単体',
                value: formatYen(summary.rentacarAmount),
                dotColor: const Color(0xFF93C5FD),
              ),
              _HeroKpiChip(
                label: '関連費用',
                value: formatYen(summary.relatedAmount),
                dotColor: const Color(0xFFFDE047),
              ),
              _HeroKpiChip(
                label: '支払済み合計',
                value: formatYen(summary.paidAmount),
                dotColor: const Color(0xFF34D399),
              ),
              _HeroKpiChip(
                label: '未払い合計',
                value: formatYen(summary.unpaidAmount),
                dotColor: const Color(0xFFF87171),
              ),
              _HeroKpiChip(
                label: '対象件数',
                value: '${summary.totalItemCount}件 / ${summary.groups.length}イベント',
                dotColor: const Color(0xFFA5B4FC),
              ),
            ],
          ),
          if (summary.unknownAmountCount > 0 ||
              summary.undatedExcludedCount > 0) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 12,
              runSpacing: 4,
              children: [
                if (summary.unknownAmountCount > 0)
                  Text(
                    '※ 金額未設定の明細が ${summary.unknownAmountCount}件 含まれます',
                    style: const TextStyle(
                      color: Color(0xFFE0E7FF),
                      fontSize: 11.5,
                    ),
                  ),
                if (summary.undatedExcludedCount > 0)
                  Text(
                    '※ 日付不明のため期間外としたデータ: ${summary.undatedExcludedCount}件',
                    style: const TextStyle(
                      color: Color(0xFFE0E7FF),
                      fontSize: 11.5,
                    ),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  /// イベント別内訳セクションのタイトルとイベント件数を表示するヘッダーを構築する。
  ///
  /// - [summary]: イベント件数を参照する集計結果。
  /// 戻り値: 内訳ヘッダーの [Widget]。
  Widget _buildBreakdownHeader(EventBillingSummary summary) {
    return Row(
      children: [
        const Expanded(
          child: Text(
            'イベント別内訳',
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w800,
              color: Color(0xFF0F172A),
            ),
          ),
        ),
        Text(
          '${summary.groups.length}イベント',
          style: const TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: Color(0xFF64748B),
          ),
        ),
      ],
    );
  }

  /// 絞り込み条件に一致する請求データがない場合の空状態カードを構築する。
  ///
  /// 戻り値: 全期間表示および条件リセットボタンを備えた空状態 [Widget]。
  Widget _buildEmptyState() {
    return Card(
      elevation: 0,
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: Color(0xFFE2E8F0)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 32),
        child: Column(
          children: [
            const Icon(Icons.inbox_rounded, size: 44, color: Color(0xFF94A3B8)),
            const SizedBox(height: 10),
            const Text(
              '指定した条件に一致する請求データがありません',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                color: Color(0xFF334155),
              ),
            ),
            const SizedBox(height: 6),
            const Text(
              '期間を広げるか、イベント名の絞り込みを解除して確認してください。',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: Color(0xFF64748B)),
            ),
            const SizedBox(height: 16),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
                FilledButton.tonalIcon(
                  onPressed: () => _selectPreset(BillingPeriodPreset.allTime),
                  icon: const Icon(Icons.all_inclusive_rounded, size: 18),
                  label: const Text('全期間を表示'),
                ),
                OutlinedButton.icon(
                  onPressed: _resetAllFilters,
                  icon: const Icon(Icons.restart_alt_rounded, size: 18),
                  label: const Text('条件をリセット'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// イベント単位の請求集計と展開可能な明細一覧を表示するカードを構築する。
  ///
  /// - [group]: 表示対象のイベント別請求グループ。
  /// - [grandTotal]: 全体構成比バー算出用の総請求額（円）。
  /// - [totalGroupCount]: 表示中のイベントグループ総数。
  /// 戻り値: イベントグループカードの [Widget]。
  Widget _buildEventGroupCard(
    EventBillingGroup group,
    int grandTotal,
    int totalGroupCount,
  ) {
    final isExpanded = _expandedEvents.contains(group.eventName) ||
        totalGroupCount == 1;
    final share = grandTotal > 0
        ? (group.totalAmount / grandTotal).clamp(0.0, 1.0)
        : 0.0;

    String dateSpan = '日付未設定';
    if (group.earliestDate != null && group.latestDate != null) {
      dateSpan = group.earliestDate == group.latestDate
          ? formatDateSlash(group.earliestDate!)
          : '${formatDateSlash(group.earliestDate!)} 〜 ${formatDateSlash(group.latestDate!)}';
    }

    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      elevation: 0,
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: isExpanded
              ? const Color(0xFF4F46E5).withValues(alpha: 0.45)
              : const Color(0xFFE2E8F0),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          InkWell(
            onTap: () {
              setState(() {
                if (isExpanded) {
                  _expandedEvents.remove(group.eventName);
                } else {
                  _expandedEvents.add(group.eventName);
                }
              });
            },
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              group.eventName,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w800,
                                color: Color(0xFF0F172A),
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              '$dateSpan ・ ${group.itemCount}件 (レンタカー${group.truckCount} / 関連${group.invoiceCount})',
                              style: const TextStyle(
                                fontSize: 12,
                                color: Color(0xFF64748B),
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 10),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text(
                            formatYen(group.totalAmount),
                            style: const TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w800,
                              color: Color(0xFF0F172A),
                            ),
                          ),
                          Icon(
                            isExpanded
                                ? Icons.keyboard_arrow_up_rounded
                                : Icons.keyboard_arrow_down_rounded,
                            color: const Color(0xFF64748B),
                          ),
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      value: share,
                      minHeight: 5,
                      backgroundColor: const Color(0xFFF1F5F9),
                      valueColor: const AlwaysStoppedAnimation<Color>(
                        Color(0xFF4F46E5),
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      if (group.rentacarAmount > 0)
                        _AmountPill(
                          label: 'レンタカー ${formatYen(group.rentacarAmount)}',
                          color: const Color(0xFF4F46E5),
                        ),
                      if (group.relatedAmount > 0)
                        _AmountPill(
                          label: '関連費用 ${formatYen(group.relatedAmount)}',
                          color: const Color(0xFF0F766E),
                        ),
                      if (group.paidAmount > 0)
                        _AmountPill(
                          label: '支払済 ${formatYen(group.paidAmount)}',
                          color: const Color(0xFF059669),
                        ),
                      if (group.unpaidAmount > 0)
                        _AmountPill(
                          label: '未払い ${formatYen(group.unpaidAmount)}',
                          color: const Color(0xFFDC2626),
                        ),
                      if (group.otherAmount > 0)
                        _AmountPill(
                          label: '予定/進行 ${formatYen(group.otherAmount)}',
                          color: const Color(0xFF2563EB),
                        ),
                      if (group.unknownAmountCount > 0)
                        _AmountPill(
                          label: '金額未設定 ${group.unknownAmountCount}件',
                          color: const Color(0xFF64748B),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          if (isExpanded)
            Container(
              width: double.infinity,
              color: const Color(0xFFF8FAFC),
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Expanded(
                        child: Text(
                          '明細一覧',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF475569),
                          ),
                        ),
                      ),
                      if (totalGroupCount > 1)
                        TextButton.icon(
                          onPressed: () {
                            setState(() {
                              _selectedExactEvent = group.eventName;
                              _eventQueryController.clear();
                            });
                          },
                          icon: const Icon(Icons.filter_alt_rounded, size: 16),
                          label: const Text('このイベントだけ表示'),
                          style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                          ),
                        )
                      else if (_selectedExactEvent != null)
                        TextButton.icon(
                          onPressed: () {
                            setState(() => _selectedExactEvent = null);
                          },
                          icon: const Icon(Icons.filter_alt_off_rounded,
                              size: 16),
                          label: const Text('すべて表示'),
                          style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  ...group.items.map(
                    (item) => OrderCard(
                      record: item.record,
                      resolvedEventName: item.eventName,
                      onTap: () => context.push('/order/${item.record.id}'),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _DateBoxButton extends StatelessWidget {
  final String label;
  final IconData icon;
  final VoidCallback onTap;

  /// 開始日・終了日を選択するための日付ボックスボタンを生成する。
  ///
  /// - [label]: ボタン内に表示する日付またはプレースホルダー文字列。
  /// - [icon]: 左側に表示するアイコン。
  /// - [onTap]: タップ時のコールバック。
  const _DateBoxButton({
    required this.label,
    required this.icon,
    required this.onTap,
  });

  /// 日付ボックスボタンの UI を構築する。
  ///
  /// - [context]: ビルドコンテキスト。
  /// 戻り値: 構築されたボタン [Widget]。
  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: const Color(0xFFF8FAFC),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: const Color(0xFFCBD5E1)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 15, color: const Color(0xFF4F46E5)),
            const SizedBox(width: 6),
            Text(
              label,
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: Color(0xFF0F172A),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _HeroKpiChip extends StatelessWidget {
  final String label;
  final String value;
  final Color dotColor;

  /// サマリーヒーローカード内に表示する KPI チップを生成する。
  ///
  /// - [label]: 指標の名称ラベル。
  /// - [value]: 指標の金額または件数テキスト。
  /// - [dotColor]: ラベル先頭に表示するカラーインジケーターの色。
  const _HeroKpiChip({
    required this.label,
    required this.value,
    required this.dotColor,
  });

  /// サマリー内 KPI チップの UI を構築する。
  ///
  /// - [context]: ビルドコンテキスト。
  /// 戻り値: 構築されたチップ [Widget]。
  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  color: dotColor,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 6),
              Text(
                label,
                style: const TextStyle(
                  color: Color(0xFFE0E7FF),
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: 2),
          Text(
            value,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 15,
              fontWeight: FontWeight.w800,
            ),
          ),
        ],
      ),
    );
  }
}

class _AmountPill extends StatelessWidget {
  final String label;
  final Color color;

  /// イベントグループカード内に表示する金額内訳ピルを生成する。
  ///
  /// - [label]: 表示する内訳テキスト。
  /// - [color]: テキストおよび淡色背景のベースカラー。
  const _AmountPill({
    required this.label,
    required this.color,
  });

  /// 金額内訳ピルの UI を構築する。
  ///
  /// - [context]: ビルドコンテキスト。
  /// 戻り値: 構築されたピル [Widget]。
  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w700,
          color: color,
        ),
      ),
    );
  }
}
