import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:shared/capsules.dart' as model;
import 'package:url_launcher/url_launcher.dart';

import '../services/firestore_service.dart';

class PaymentHistoryPage extends StatefulWidget {
  const PaymentHistoryPage({super.key});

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
  List<OrderRecord> _paidOrders = [];

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 3, vsync: this);
    _loadAll();
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  Future<void> _loadAll() async {
    setState(() => _isLoading = true);
    final results = await Future.wait([
      _firestoreService.getPaymentMatchedRecords(),
      _firestoreService.getPaymentUnmatchedRecords(),
      _firestoreService.getAllOrdersForMatching(),
    ]);
    if (!mounted) return;

    final allOrders = results[2] as List<OrderRecord>;
    final paidOrders = allOrders
        .where((o) => o.capsule.state == model.State.paid)
        .toList();

    setState(() {
      _matched = results[0] as List<Map<String, dynamic>>;
      _unmatched = results[1] as List<Map<String, dynamic>>;
      _allOrders = allOrders;
      _paidOrders = paidOrders;
      _isLoading = false;
    });
  }

  int _parseAmount(dynamic raw) {
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    if (raw is String) {
      final cleaned = raw.replaceAll(RegExp(r'[^0-9\-]'), '');
      return int.tryParse(cleaned) ?? 0;
    }
    return 0;
  }

  Future<void> _launchUrl(String urlString) async {
    final uri = Uri.tryParse(urlString);
    if (uri != null && !await launchUrl(uri)) {
      debugPrint('Could not launch $urlString');
    }
  }

  Future<void> _linkUnmatchedRecord(Map<String, dynamic> record) async {
    final docId = record['id']?.toString() ?? '';
    final depositDate = record['depositDate']?.toString() ?? '';
    final amount = _parseAmount(record['amount']);
    final institution = record['institution']?.toString() ?? '';
    final passbookImageUrl = record['passbookImageUrl']?.toString();

    final selectedOrder = await showDialog<OrderRecord>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('未対応の入金を注文に紐づける'),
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
                const Divider(),
                if (_allOrders.isEmpty)
                  const Text('紐づけ可能な注文がありません。')
                else
                  ..._allOrders.map((rec) {
                    final title = rec.capsule.objectName.isNotEmpty
                        ? rec.capsule.objectName
                        : rec.id;
                    final stateLabel =
                        model.StateJp[rec.capsule.state] ?? rec.capsule.state.name;
                    return ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(title),
                      subtitle: Text(
                        '${rec.capsule.date} | 金額: ${rec.capsule.price} | $stateLabel',
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => Navigator.of(dialogContext).pop(rec),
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
        ],
      ),
    );

    if (selectedOrder == null || docId.isEmpty) return;

    try {
      await _firestoreService.promoteUnmatchedPaymentToOrder(
        unmatchedDocId: docId,
        order: selectedOrder,
        depositDate: depositDate,
        amount: amount,
        institution: institution,
        passbookImageUrl: passbookImageUrl,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('注文を支払済みに更新し、照合済み履歴へ移動しました。'),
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

  @override
  Widget build(BuildContext context) {
    final matchedTotal = _matched.fold<int>(
      0,
      (sum, item) => sum + _parseAmount(item['amount']),
    );
    final paidOrdersTotal = _paidOrders.fold<int>(
      0,
      (sum, o) => sum + _parseAmount(o.raw['paidAmount'] ?? o.capsule.price),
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
            Tab(text: '照合済み (${_matched.length})'),
            Tab(text: '未対応 (${_unmatched.length})'),
            Tab(text: '支払済み注文 (${_paidOrders.length})'),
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
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                '支払済み注文合計',
                                style: TextStyle(
                                    fontSize: 12, color: Colors.black54),
                              ),
                              Text(
                                '¥${_yenFormat.format(paidOrdersTotal)}',
                                style: TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.bold,
                                  color: Colors.green.shade800,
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
                      _buildMatchedList(),
                      _buildUnmatchedList(),
                      _buildPaidOrdersList(),
                    ],
                  ),
                ),
              ],
            ),
    );
  }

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

  Widget _buildUnmatchedList() {
    if (_unmatched.isEmpty) {
      return const Center(child: Text('未対応の入金記録はありません。'));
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

  Widget _buildPaidOrdersList() {
    if (_paidOrders.isEmpty) {
      return const Center(child: Text('支払済みの注文はありません。'));
    }
    return ListView.builder(
      padding: const EdgeInsets.all(12),
      itemCount: _paidOrders.length,
      itemBuilder: (context, index) {
        final rec = _paidOrders[index];
        final amount = _parseAmount(rec.raw['paidAmount'] ?? rec.capsule.price);
        final paidDate = rec.raw['paidAt']?.toString() ??
            rec.raw['receiptDate']?.toString() ??
            rec.capsule.date;
        final title = rec.capsule.objectName.isNotEmpty
            ? rec.capsule.objectName
            : rec.id;

        return Card(
          margin: const EdgeInsets.only(bottom: 10),
          child: ListTile(
            leading: CircleAvatar(
              backgroundColor: Colors.green.shade100,
              child: Icon(
                rec.capsule.isInvoice
                    ? Icons.receipt_long
                    : Icons.local_shipping,
                color: Colors.green.shade800,
              ),
            ),
            title: Text(
              title,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            subtitle: Text(
              '支払/入金日: ${paidDate.isNotEmpty ? paidDate : "-"}'
              ' | ${rec.capsule.isInvoice ? "請求書" : "トラック予約"}',
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '¥${_yenFormat.format(amount)}',
                  style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 15,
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
}
