import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:shared/capsules.dart' as model;
import 'package:url_launcher/url_launcher.dart';

import '../services/firestore_service.dart';
import '../utils/billing_utils.dart';

class PaymentHistoryPage extends StatefulWidget {
  /// 支払い履歴ページを生成する。
  ///
  /// - [key]: ウィジェットの識別キー。
  const PaymentHistoryPage({super.key});

  /// このウィジェットの状態を生成する。
  ///
  /// 戻り値: [_PaymentHistoryPageState] のインスタンス。
  @override
  State<PaymentHistoryPage> createState() => _PaymentHistoryPageState();
}

class _PaymentHistoryPageState extends State<PaymentHistoryPage>
    with SingleTickerProviderStateMixin {
  final FirestoreService _firestoreService = FirestoreService();
  final NumberFormat _yenFormat = NumberFormat('#,###');

  late final TabController _tabController;
  bool _isLoading = true;
  List<Map<String, dynamic>> _matched = [];
  List<Map<String, dynamic>> _unmatched = [];
  List<OrderRecord> _allOrders = [];
  List<OrderRecord> _unpaidOrders = [];

  /// タブコントローラーを初期化し、支払い履歴データを読み込む。
  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 3, vsync: this);
    _loadAll();
  }

  /// タブコントローラーを破棄してリソースを解放する。
  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  /// 照合済み・未照合の入金記録および全注文データを並行取得し、画面状態を更新する。
  Future<void> _loadAll() async {
    setState(() => _isLoading = true);
    final results = await Future.wait([
      _firestoreService.getPaymentMatchedRecords(),
      _firestoreService.getPaymentUnmatchedRecords(),
      _firestoreService.getAllOrdersForMatching(),
    ]);
    if (!mounted) return;

    final allOrders = results[2] as List<OrderRecord>;
    final unpaidOrders = deduplicateBilledRecords(allOrders)
        .where((o) => o.capsule.state == model.State.unpaid)
        .toList();

    setState(() {
      _matched = results[0] as List<Map<String, dynamic>>;
      _unmatched = results[1] as List<Map<String, dynamic>>;
      _allOrders = allOrders;
      _unpaidOrders = unpaidOrders;
      _isLoading = false;
    });
  }

  /// 任意の型の金額値を整数に変換する。
  ///
  /// - [raw]: 変換対象の金額値（数値または文字列）。
  ///
  /// 戻り値: 変換後の金額。変換できない場合は `0`。
  int _parseAmount(dynamic raw) {
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    if (raw is String) {
      final cleaned = raw.replaceAll(RegExp(r'[^0-9\-]'), '');
      return int.tryParse(cleaned) ?? 0;
    }
    return 0;
  }

  /// 指定された URL 文字列を外部ブラウザ等で開く。
  ///
  /// - [urlString]: 起動する URL 文字列。
  Future<void> _launchUrl(String urlString) async {
    final uri = Uri.tryParse(urlString);
    if (uri != null && !await launchUrl(uri)) {
      debugPrint('Could not launch $urlString');
    }
  }

  /// 未照合の入金記録を、ダイアログで選択した注文（複数可）に手動で紐づけて支払済みに更新する。
  ///
  /// - [record]: 紐づけ対象となる未照合の入金レコード。
  Future<void> _linkUnmatchedRecord(Map<String, dynamic> record) async {
    final docId = record['id']?.toString() ?? '';
    final depositDate = record['depositDate']?.toString() ?? '';
    final amount = _parseAmount(record['amount']);
    final institution = record['institution']?.toString() ?? '';
    final passbookImageUrl = record['passbookImageUrl']?.toString();

    final selectedOrders = await showDialog<List<OrderRecord>>(
      context: context,
      builder: (dialogContext) {
        final selectedIds = <String>{};
        return StatefulBuilder(
          builder: (context, setDialogState) => AlertDialog(
            title: const Text('未照合の入金を注文に紐づける（複数可）'),
            content: SizedBox(
              width: double.maxFinite,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '入金日: $depositDate / ¥${_yenFormat.format(amount)}\n$institution',
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '選択中: ${selectedIds.length}件',
                      style: TextStyle(
                        fontSize: 12,
                        color: Colors.teal.shade800,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const Divider(),
                    if (_allOrders.isEmpty)
                      const Text('紐づけ可能な注文がありません。')
                    else
                      ..._allOrders.map((rec) {
                        final title = rec.capsule.objectName.isNotEmpty
                            ? rec.capsule.objectName
                            : rec.id;
                        final stateLabel = model.StateJp[rec.capsule.state] ??
                            rec.capsule.state.name;
                        final typeLabel =
                            rec.capsule.isInvoice ? '請求書' : 'トラック';
                        return CheckboxListTile(
                          value: selectedIds.contains(rec.id),
                          onChanged: (checked) {
                            setDialogState(() {
                              if (checked == true) {
                                selectedIds.add(rec.id);
                              } else {
                                selectedIds.remove(rec.id);
                              }
                            });
                          },
                          title: Text(
                            '[$typeLabel] $title',
                            style: TextStyle(
                              fontWeight: rec.capsule.state == model.State.unpaid
                                  ? FontWeight.bold
                                  : FontWeight.normal,
                            ),
                          ),
                          subtitle: Text(
                            '${rec.capsule.date} | 金額: ${rec.capsule.price} | $stateLabel',
                          ),
                          controlAffinity: ListTileControlAffinity.leading,
                          dense: true,
                        );
                      }),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('キャンセル'),
              ),
              ElevatedButton(
                onPressed: selectedIds.isEmpty
                    ? null
                    : () {
                        final chosen = _allOrders
                            .where((o) => selectedIds.contains(o.id))
                            .toList();
                        Navigator.of(dialogContext).pop(chosen);
                      },
                child: const Text('紐づけて確定'),
              ),
            ],
          ),
        );
      },
    );

    if (selectedOrders == null || selectedOrders.isEmpty || docId.isEmpty) {
      return;
    }

    try {
      await _firestoreService.promoteUnmatchedPaymentToOrders(
        unmatchedDocId: docId,
        orders: selectedOrders,
        depositDate: depositDate,
        amount: amount,
        institution: institution,
        passbookImageUrl: passbookImageUrl,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '${selectedOrders.length}件の注文を支払済みに更新し、照合済み履歴へ移動しました。',
          ),
          backgroundColor: Colors.green,
        ),
      );
      _loadAll();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('紐づけに失敗しました: $e'),
          backgroundColor: Colors.red,
        ),
      );
    }
  }

  /// 支払い履歴ページの UI を構築する。
  ///
  /// - [context]: ビルドコンテキスト。
  ///
  /// 戻り値: 未払い・未照合・照合済みの各タブと合計サマリーを含むウィジェット。
  @override
  Widget build(BuildContext context) {
    final unpaidTotal = _unpaidOrders.fold<int>(
      0,
      (sum, o) => sum + extractOrderAmount(o),
    );
    final matchedTotal = _matched.fold<int>(
      0,
      (sum, item) => sum + _parseAmount(item['amount']),
    );

    return Scaffold(
      backgroundColor: Colors.grey[100],
      appBar: AppBar(
        title: const Text(
          '支払い履歴',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        backgroundColor: Theme.of(context).colorScheme.inversePrimary,
        actions: [
          IconButton(
            onPressed: _loadAll,
            icon: const Icon(Icons.refresh),
            tooltip: '再読み込み',
          ),
        ],
        bottom: TabBar(
          controller: _tabController,
          tabs: [
            Tab(text: '未払い (${_unpaidOrders.length})'),
            Tab(text: '未照合 (${_unmatched.length})'),
            Tab(text: '照合済み (${_matched.length})'),
          ],
        ),
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                Card(
                  margin: const EdgeInsets.fromLTRB(12, 12, 12, 6),
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                '未払金合計',
                                style: TextStyle(
                                    fontSize: 12, color: Colors.black54),
                              ),
                              Text(
                                '¥${_yenFormat.format(unpaidTotal)}',
                                style: TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.bold,
                                  color: Colors.red.shade700,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                '照合済み入金合計',
                                style: TextStyle(
                                    fontSize: 12, color: Colors.black54),
                              ),
                              Text(
                                '¥${_yenFormat.format(matchedTotal)}',
                                style: TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.bold,
                                  color: Colors.teal.shade800,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                Expanded(
                  child: TabBarView(
                    controller: _tabController,
                    children: [
                      _buildUnpaidOrdersList(),
                      _buildUnmatchedList(),
                      _buildMatchedList(),
                    ],
                  ),
                ),
              ],
            ),
    );
  }

  /// 未払いの注文一覧を表示するリストウィジェットを構築する。
  ///
  /// 戻り値: 未払い注文のリスト、または空メッセージを表示するウィジェット。
  Widget _buildUnpaidOrdersList() {
    if (_unpaidOrders.isEmpty) {
      return const Center(child: Text('未払いの注文はありません。'));
    }
    return ListView.builder(
      padding: const EdgeInsets.all(12),
      itemCount: _unpaidOrders.length,
      itemBuilder: (context, index) {
        final rec = _unpaidOrders[index];
        final amount = extractOrderAmount(rec);
        final title = rec.capsule.objectName.isNotEmpty
            ? rec.capsule.objectName
            : rec.id;

        return Card(
          margin: const EdgeInsets.only(bottom: 10),
          child: ListTile(
            leading: CircleAvatar(
              backgroundColor: Colors.red.shade100,
              child: Icon(
                rec.capsule.isInvoice
                    ? Icons.receipt_long
                    : Icons.local_shipping,
                color: Colors.red.shade800,
              ),
            ),
            title: Text(
              title,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            subtitle: Text(
              '日付: ${rec.capsule.date.isNotEmpty ? rec.capsule.date : "-"}'
              ' | ${rec.capsule.isInvoice ? "請求書" : "トラック予約"}',
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  amount > 0
                      ? '¥${_yenFormat.format(amount)}'
                      : (rec.capsule.price.isNotEmpty
                          ? rec.capsule.price
                          : '-'),
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 15,
                    color: Colors.red.shade700,
                  ),
                ),
                const SizedBox(width: 4),
                const Icon(Icons.chevron_right),
              ],
            ),
            onTap: () => context.push('/order/${rec.id}'),
          ),
        );
      },
    );
  }

  /// 未照合の入金記録一覧を表示するリストウィジェットを構築する。
  ///
  /// 戻り値: 未照合入金記録のリスト、または空メッセージを表示するウィジェット。
  Widget _buildUnmatchedList() {
    if (_unmatched.isEmpty) {
      return const Center(child: Text('未照合の入金記録はありません。'));
    }
    return ListView.builder(
      padding: const EdgeInsets.all(12),
      itemCount: _unmatched.length,
      itemBuilder: (context, index) {
        final item = _unmatched[index];
        final amount = _parseAmount(item['amount']);
        final depositDate = item['depositDate']?.toString() ?? '-';
        final institution = item['institution']?.toString() ?? '';
        final reason = item['reason']?.toString() ?? '';
        final passbookImageUrl = item['passbookImageUrl']?.toString() ?? '';

        return Card(
          margin: const EdgeInsets.only(bottom: 10),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.warning_amber_rounded,
                        color: Colors.orange.shade800),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '$depositDate   ¥${_yenFormat.format(amount)}',
                        style: const TextStyle(
                            fontWeight: FontWeight.bold, fontSize: 16),
                      ),
                    ),
                    if (passbookImageUrl.isNotEmpty)
                      IconButton(
                        icon: const Icon(Icons.image_outlined),
                        tooltip: '通帳画像を開く',
                        onPressed: () => _launchUrl(passbookImageUrl),
                      ),
                  ],
                ),
                if (institution.isNotEmpty) Text('入金元/摘要: $institution'),
                if (reason.isNotEmpty)
                  Text(
                    '理由: $reason',
                    style: TextStyle(color: Colors.grey[700], fontSize: 12),
                  ),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerRight,
                  child: OutlinedButton.icon(
                    onPressed: () => _linkUnmatchedRecord(item),
                    icon: const Icon(Icons.link, size: 16),
                    label: const Text('手動で注文に紐づける'),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// 照合済みの支払い履歴一覧を表示するリストウィジェットを構築する。
  ///
  /// 戻り値: 照合済み支払い履歴のリスト、または空メッセージを表示するウィジェット。
  Widget _buildMatchedList() {
    if (_matched.isEmpty) {
      return const Center(child: Text('照合済みの支払い履歴はありません。'));
    }
    return ListView.builder(
      padding: const EdgeInsets.all(12),
      itemCount: _matched.length,
      itemBuilder: (context, index) {
        final item = _matched[index];
        final amount = _parseAmount(item['amount']);
        final depositDate = item['depositDate']?.toString() ?? '-';
        final institution = item['institution']?.toString() ?? '';
        final orderId = item['orderId']?.toString() ?? '';
        final orderName = item['orderObjectName']?.toString() ?? orderId;
        final reason = item['reason']?.toString() ?? '';
        final source = item['source']?.toString() ?? 'email';
        final passbookImageUrl = item['passbookImageUrl']?.toString() ?? '';

        return Card(
          margin: const EdgeInsets.only(bottom: 10),
          child: ListTile(
            leading: CircleAvatar(
              backgroundColor: Colors.teal.shade100,
              child: Icon(
                source == 'passbook' ? Icons.menu_book : Icons.mail_outline,
                color: Colors.teal.shade900,
              ),
            ),
            title: Text(
              '$depositDate   ¥${_yenFormat.format(amount)}',
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
            subtitle: Text(
              '対象: $orderName'
              '${institution.isNotEmpty ? "\n入金元/摘要: $institution" : ""}'
              '${reason.isNotEmpty ? "\n理由: $reason" : ""}',
            ),
            isThreeLine: true,
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (passbookImageUrl.isNotEmpty)
                  IconButton(
                    icon: const Icon(Icons.image_outlined),
                    tooltip: '通帳画像を開く',
                    onPressed: () => _launchUrl(passbookImageUrl),
                  ),
                if (orderId.isNotEmpty) const Icon(Icons.chevron_right),
              ],
            ),
            onTap: orderId.isNotEmpty
                ? () => context.push('/order/$orderId')
                : null,
          ),
        );
      },
    );
  }
}
