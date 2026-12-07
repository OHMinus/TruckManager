import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:shared/capsules.dart' as model;
import 'package:url_launcher/url_launcher.dart';

import '../services/firestore_service.dart';

class _DetailData {
  final model.OrderCapsule capsule;
  final Map<String, dynamic> raw;
  final List<OrderRecord> relatedInvoices;
  final OrderRecord? parentTruckOrder;
  final List<Map<String, dynamic>> history;

  const _DetailData({
    required this.capsule,
    required this.raw,
    this.relatedInvoices = const [],
    this.parentTruckOrder,
    this.history = const [],
  });
}

class DetailPage extends StatefulWidget {
  final String id;

  const DetailPage({super.key, required this.id});

  @override
  State<DetailPage> createState() => _DetailPageState();
}

class _DetailPageState extends State<DetailPage> {
  final FirestoreService _firestoreService = FirestoreService();
  final NumberFormat _yenFormat = NumberFormat('#,###');

  late Future<_DetailData> _detailFuture;

  @override
  void initState() {
    super.initState();
    _detailFuture = _fetchDetailData(widget.id);
  }

  @override
  void didUpdateWidget(covariant DetailPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.id != widget.id) {
      setState(() {
        _detailFuture = _fetchDetailData(widget.id);
      });
    }
  }

  void _reload() {
    setState(() {
      _detailFuture = _fetchDetailData(widget.id);
    });
  }

  Future<_DetailData> _fetchDetailData(String id) async {
    final rawData = await _firestoreService.getOrderById(id);
    if (rawData == null) throw Exception("Order not found");
    final capsule = model.OrderCapsule.fromJson(rawData);
    final docId = capsule.id.isNotEmpty ? capsule.id : id;
    final history = await _firestoreService.getOrderHistory(docId);

    if (capsule.isInvoice) {
      final parentId = capsule.parentOrderId.isNotEmpty
          ? capsule.parentOrderId
          : (rawData['relatedOrderId']?.toString() ?? '');
      OrderRecord? parentRecord;
      if (parentId.isNotEmpty) {
        parentRecord = await _firestoreService.getOrderRecordById(parentId);
      }
      return _DetailData(
        capsule: capsule,
        raw: rawData,
        parentTruckOrder: parentRecord,
        history: history,
      );
    } else {
      final relatedInvoices =
          await _firestoreService.getRelatedInvoicesForOrder(
        docId,
        capsule.relatedInvoiceIds,
      );
      return _DetailData(
        capsule: capsule,
        raw: rawData,
        relatedInvoices: relatedInvoices,
        history: history,
      );
    }
  }

  Future<void> _launchUrl(String urlString) async {
    if (urlString.isEmpty) return;
    final Uri? url = Uri.tryParse(urlString);
    if (url != null) {
      if (!await launchUrl(url)) {
        debugPrint('Could not launch $urlString');
      }
    }
  }

  int? _parseAmount(dynamic raw) {
    if (raw == null) return null;
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    if (raw is String) {
      final cleaned = raw.replaceAll(RegExp(r'[^0-9\-]'), '');
      if (cleaned.isEmpty || cleaned == '-') return null;
      return int.tryParse(cleaned);
    }
    return null;
  }

  String _formatPaymentAmount(String rawPrice) {
    final parsed = _parseAmount(rawPrice);
    if (parsed != null) {
      return '¥${_yenFormat.format(parsed)}';
    }
    if (rawPrice.trim().isNotEmpty) {
      return rawPrice.trim();
    }
    return '未設定';
  }

  int _calculateRelatedInvoiceTotal(List<OrderRecord> invoices) {
    int sum = 0;
    for (final inv in invoices) {
      final amount = _parseAmount(inv.raw['totalAmount']) ??
          _parseAmount(inv.capsule.price) ??
          0;
      sum += amount;
    }
    return sum;
  }

  Uint8List? _decodeInlineImage(dynamic rawBase64) {
    if (rawBase64 is! String || rawBase64.isEmpty) return null;
    try {
      return base64Decode(rawBase64);
    } catch (_) {
      return null;
    }
  }

  // 憶測: プログレスバーの進捗度を予約済み〜支払済みの順序で進行すると仮定しています
  double _getStateProgress(model.State state) {
    switch (state) {
      case model.State.unknown:
        return 0.0;
      case model.State.reserved:
        return 0.25;
      case model.State.outset:
        return 0.50;
      case model.State.unpaid:
        return 0.75;
      case model.State.paid:
        return 1.0;
    }
  }

  String _getCarImageUrl(String carType) {
    if (carType.contains('アルミトラック')) {
      return 'https://www.nipponrentacar.co.jp/car_price/img/truck/img_syasyu_type_re01.png';
    } else if (carType.contains('平トラック')) {
      return 'https://www.nipponrentacar.co.jp/car_price/img/truck/img_syasyu_type_ts01.png';
    } else if (carType.contains('バン')) {
      return 'https://www.nipponrentacar.co.jp/car_price/img/truck/img_syasyu_type_dd01.png';
    }
    return 'https://example.com/default_car.jpg';
  }

  Future<void> _showLinkTruckDialog(
    model.OrderCapsule invoiceOrder,
    String currentParentId,
  ) async {
    final allTruckOrders = await _firestoreService.getTruckOrders();
    if (!mounted) return;

    final parsedDate = FirestoreService.parseFlexibleDate(invoiceOrder.date);
    final candidates = parsedDate != null
        ? _firestoreService.findCandidateTruckOrders(parsedDate, allTruckOrders)
        : <TruckOrderCandidate>[];
    final candidateIds = candidates.map((c) => c.record.id).toSet();
    final remainingOrders =
        allTruckOrders.where((o) => !candidateIds.contains(o.id)).toList();

    final selectedId = await showDialog<String>(
      context: context,
      builder: (dialogContext) {
        String tempSelected = currentParentId;
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return AlertDialog(
              title: const Text('連携するトラック予約を選択'),
              content: SizedBox(
                width: double.maxFinite,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      RadioListTile<String>(
                        value: '',
                        groupValue: tempSelected,
                        onChanged: (val) =>
                            setDialogState(() => tempSelected = val ?? ''),
                        title: const Text('連携を解除する'),
                        dense: true,
                      ),
                      if (candidates.isNotEmpty) ...[
                        const Padding(
                          padding: EdgeInsets.only(top: 8, bottom: 4),
                          child: Text(
                            '日時から推測された候補',
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 13,
                            ),
                          ),
                        ),
                        ...candidates.map((c) {
                          final rec = c.record;
                          final label = c.isWithinRentalPeriod
                              ? '利用期間内'
                              : (c.dayDiff == 0 ? '日付一致' : '${c.dayDiff}日差');
                          return RadioListTile<String>(
                            value: rec.id,
                            groupValue: tempSelected,
                            onChanged: (val) =>
                                setDialogState(() => tempSelected = val ?? ''),
                            title: Text(
                              rec.capsule.objectName.isNotEmpty
                                  ? rec.capsule.objectName
                                  : rec.id,
                            ),
                            subtitle: Text(
                              '${rec.capsule.date} ($label) | ${_formatPaymentAmount(rec.capsule.price)}',
                            ),
                            dense: true,
                          );
                        }),
                      ],
                      if (remainingOrders.isNotEmpty) ...[
                        const Padding(
                          padding: EdgeInsets.only(top: 8, bottom: 4),
                          child: Text(
                            'その他のトラック予約',
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 13,
                            ),
                          ),
                        ),
                        ...remainingOrders.map((rec) {
                          return RadioListTile<String>(
                            value: rec.id,
                            groupValue: tempSelected,
                            onChanged: (val) =>
                                setDialogState(() => tempSelected = val ?? ''),
                            title: Text(
                              rec.capsule.objectName.isNotEmpty
                                  ? rec.capsule.objectName
                                  : rec.id,
                            ),
                            subtitle: Text(
                              '${rec.capsule.date} | ${_formatPaymentAmount(rec.capsule.price)}',
                            ),
                            dense: true,
                          );
                        }),
                      ],
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton.icon(
                  onPressed: () =>
                      Navigator.of(dialogContext).pop('__CREATE_NEW__'),
                  icon: const Icon(Icons.add_circle_outline, size: 18),
                  label: const Text('新規予約を追加'),
                ),
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  child: const Text('キャンセル'),
                ),
                ElevatedButton(
                  onPressed: () =>
                      Navigator.of(dialogContext).pop(tempSelected),
                  child: const Text('保存'),
                ),
              ],
            );
          },
        );
      },
    );

    String? targetParentId = selectedId;
    if (targetParentId == '__CREATE_NEW__') {
      final dateParam = Uri.encodeComponent(invoiceOrder.date);
      final newTruckId =
          await context.push<String>('/truck-new?date=$dateParam');
      if (newTruckId == null || newTruckId.isEmpty || !mounted) return;
      targetParentId = newTruckId;
    }

    if (targetParentId == null || targetParentId == currentParentId) return;

    try {
      await _firestoreService.linkInvoiceToTruckOrder(
        invoiceId: invoiceOrder.id.isNotEmpty ? invoiceOrder.id : widget.id,
        newParentOrderId: targetParentId,
        previousParentOrderId: currentParentId,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            targetParentId.isEmpty ? 'トラック予約との連携を解除しました。' : 'トラック予約との連携を更新しました。',
          ),
          backgroundColor: Colors.green,
        ),
      );
      _reload();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('連携の更新に失敗しました: $e'),
          backgroundColor: Colors.red,
        ),
      );
    }
  }

  Future<void> _confirmAndDeleteOrder(_DetailData data) async {
    final order = data.capsule;
    final targetId = order.id.isNotEmpty ? order.id : widget.id;
    final label = order.isInvoice ? '請求書' : 'トラック予約';

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('$labelを削除'),
        content: Text(
          '「${order.objectName.isNotEmpty ? order.objectName : targetId}」を削除しますか？\nこの操作は取り消せません。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('キャンセル'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('削除する'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    try {
      await _firestoreService.deleteOrderCapsule(
        targetId,
        isInvoice: order.isInvoice,
        parentOrderId: order.parentOrderId,
        relatedInvoiceIds: order.relatedInvoiceIds,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('$labelを削除しました。'),
          backgroundColor: Colors.green,
        ),
      );
      if (Navigator.of(context).canPop()) {
        Navigator.of(context).pop(true);
      } else {
        context.go('/');
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('削除に失敗しました: $e'),
          backgroundColor: Colors.red,
        ),
      );
    }
  }

  Future<void> _confirmAndClearReceipt(String targetOrderId) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('領収書を削除'),
        content: const Text(
          'このトラック予約に紐づいた領収書情報（画像・金額・発行元など）を削除しますか？\n※ トラック予約自体は残ります。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('キャンセル'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('削除する'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    try {
      await _firestoreService.clearTruckReceipt(targetOrderId);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('領収書情報を削除しました。'),
          backgroundColor: Colors.green,
        ),
      );
      _reload();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('領収書の削除に失敗しました: $e'),
          backgroundColor: Colors.red,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<_DetailData>(
      future: _detailFuture,
      builder: (context, snapshot) {
        final isInvoice = snapshot.data?.capsule.isInvoice ?? false;

        return Scaffold(
          backgroundColor: Colors.grey[100],
          appBar: AppBar(
            title: Text(
              snapshot.hasData
                  ? (isInvoice ? '請求書詳細' : 'トラック予約詳細')
                  : 'Order Details',
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
            backgroundColor: Theme.of(context).colorScheme.inversePrimary,
            elevation: 0,
            actions: [
              if (snapshot.hasData && !isInvoice)
                IconButton(
                  onPressed: () async {
                    final targetOrderId =
                        snapshot.data!.capsule.id.isNotEmpty
                            ? snapshot.data!.capsule.id
                            : widget.id;
                    final result = await context
                        .push<String>('/truck-new?orderId=$targetOrderId');
                    if (result != null && mounted) {
                      _reload();
                    }
                  },
                  icon: const Icon(Icons.edit),
                  tooltip: '予約・ステータスを編集',
                ),
              IconButton(
                onPressed: _reload,
                icon: const Icon(Icons.refresh),
                tooltip: '再読み込み',
              ),
              if (snapshot.hasData)
                IconButton(
                  onPressed: () => _confirmAndDeleteOrder(snapshot.data!),
                  icon: const Icon(Icons.delete_outline),
                  tooltip: isInvoice ? '請求書を削除' : 'トラック予約を削除',
                ),
            ],
          ),
          body: _buildBody(context, snapshot),
        );
      },
    );
  }

  Widget _buildBody(
    BuildContext context,
    AsyncSnapshot<_DetailData> snapshot,
  ) {
    if (snapshot.connectionState == ConnectionState.waiting) {
      return const Center(child: CircularProgressIndicator());
    }
    if (snapshot.hasError) {
      return Center(child: Text('Error: ${snapshot.error}'));
    }
    if (!snapshot.hasData || snapshot.data == null) {
      return const Center(child: Text('Order not found'));
    }

    final data = snapshot.data!;
    final model.OrderCapsule order = data.capsule;
    final Map<String, dynamic> rawData = data.raw;

    final String? carType = rawData['carType']?.toString();
    final String carImageUrl =
        (!order.isInvoice && carType != null && carType.isNotEmpty)
            ? _getCarImageUrl(carType)
            : '';
    final bool isSemiMedium =
        !order.isInvoice && carType != null && carType.contains('2t');

    final imageUrl = rawData['imageUrl'] as String?;
    final inlineImageBytes = _decodeInlineImage(rawData['invoiceImageBase64']);

    return SingleChildScrollView(
      padding: const EdgeInsets.all(16.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (order.isInvoice)
            _buildInvoiceHeaderMedia(inlineImageBytes)
          else
            _buildTruckHeaderMedia(carImageUrl, isSemiMedium),
          const SizedBox(height: 24),

          // StateJpを使用して日本語のステータスを表示
          Text(
            'Status: ${model.StateJp[order.state] ?? "不明"}',
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(8.0),
            child: LinearProgressIndicator(
              value: _getStateProgress(order.state),
              minHeight: 12,
              backgroundColor: Colors.grey[300],
              color: Theme.of(context).colorScheme.primary,
            ),
          ),
          const SizedBox(height: 16),

          // トラック予約の場合は「支払い金額」と「関連した請求の合計額」をそれぞれ表示
          if (order.isTruckReservation) ...[
            _buildPaymentSummaryCard(order, data.relatedInvoices),
            const SizedBox(height: 16),
            _buildTruckReceiptCard(context, order, rawData),
            const SizedBox(height: 16),
            _buildRelatedInvoicesCard(context, order, data.relatedInvoices),
            const SizedBox(height: 16),
          ] else ...[
            _buildParentTruckOrderCard(context, order, data.parentTruckOrder),
            const SizedBox(height: 16),
          ],

          if (imageUrl != null && imageUrl.isNotEmpty) ...[
            ElevatedButton(
              onPressed: () async {
                final Uri url = Uri.parse(imageUrl);
                if (!await launchUrl(url)) {
                  throw Exception('Could not launch $imageUrl');
                }
              },
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.blueAccent,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 16),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
              child: const Text(
                '請求書データを閲覧',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
              ),
            ),
            const SizedBox(height: 16),
          ],

          Card(
            elevation: 2,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
            ),
            child: Padding(
              padding: const EdgeInsets.all(16.0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Basic Information',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                  ),
                  const Divider(),
                  _buildListTile(Icons.tag, 'ID', order.id),
                  _buildListTile(Icons.event, 'Event Name', order.objectName),
                  _buildListTile(Icons.calendar_today, 'Date', order.date),
                  _buildListTile(
                    Icons.attach_money,
                    order.isInvoice ? '請求金額' : '支払い金額',
                    _formatPaymentAmount(order.price),
                  ),
                  _buildListTile(Icons.percent, 'Percentage', order.percentage),
                  _buildListTile(Icons.person, 'Reserver', order.reserver),
                  if ((rawData['paidAt']?.toString() ?? '').isNotEmpty)
                    _buildListTile(
                      Icons.event_available,
                      '入金日',
                      rawData['paidAt'].toString(),
                    ),
                  if (rawData['paidAmount'] != null)
                    _buildListTile(
                      Icons.payments,
                      '入金額',
                      '¥${_yenFormat.format(_parseAmount(rawData['paidAmount']) ?? 0)}',
                    ),
                  if ((rawData['paidInstitution']?.toString() ?? '').isNotEmpty)
                    _buildListTile(
                      Icons.account_balance,
                      '入金元',
                      rawData['paidInstitution'].toString(),
                    ),
                  if ((rawData['matchedPaymentId']?.toString() ?? '')
                      .isNotEmpty)
                    _buildListTile(
                      Icons.link,
                      '入金照合ID',
                      rawData['matchedPaymentId'].toString(),
                    ),
                  if (order.isInvoice) ...[
                    if ((rawData['myCompany']?.toString() ?? '').isNotEmpty)
                      _buildListTile(
                        Icons.store,
                        '発行会社',
                        rawData['myCompany'].toString(),
                      ),
                    if ((rawData['invoiceNumber']?.toString() ?? '').isNotEmpty)
                      _buildListTile(
                        Icons.confirmation_number,
                        '請求書番号',
                        rawData['invoiceNumber'].toString(),
                      ),
                    if ((rawData['clientName']?.toString() ?? '').isNotEmpty)
                      _buildListTile(
                        Icons.business,
                        '宛先',
                        rawData['clientName'].toString(),
                      ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),

          _buildOrderHistoryCard(data.history),
          const SizedBox(height: 16),

          Card(
            elevation: 2,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
            ),
            child: Padding(
              padding: const EdgeInsets.all(16.0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Additional Details (Raw Data)',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                  ),
                  const Divider(),
                  ...rawData.entries.map((entry) {
                    final displayValue = (entry.key == 'invoiceImageBase64' ||
                            entry.key == 'receiptImageBase64')
                        ? '(Base64画像データ)'
                        : entry.value.toString();
                    return _buildRawDataRow(entry.key, displayValue);
                  }),
                ],
              ),
            ),
          ),
          const SizedBox(height: 32),
        ],
      ),
    );
  }

  Widget _buildTruckHeaderMedia(String carImageUrl, bool isSemiMedium) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (carImageUrl.isNotEmpty)
          ClipRRect(
            borderRadius: BorderRadius.circular(16.0),
            child: Image.network(
              carImageUrl,
              height: 200,
              width: double.infinity,
              fit: BoxFit.cover,
              errorBuilder: (context, error, stackTrace) => Container(
                height: 200,
                color: Colors.grey[300],
                child: const Center(
                  child: Icon(
                    Icons.directions_car,
                    size: 100,
                    color: Colors.grey,
                  ),
                ),
              ),
            ),
          )
        else
          const Card(
            child: SizedBox(
              height: 150,
              child: Center(
                child: Icon(
                  Icons.directions_car,
                  size: 80,
                  color: Colors.grey,
                ),
              ),
            ),
          ),
        if (isSemiMedium)
          Padding(
            padding: const EdgeInsets.only(top: 16.0),
            child: Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.orange.shade50,
                border: Border.all(color: Colors.orange.shade300),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.warning_amber_rounded,
                    color: Colors.orange.shade800,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'これは準中型免許が必要です',
                      style: TextStyle(
                        color: Colors.orange.shade900,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildInvoiceHeaderMedia(Uint8List? inlineImageBytes) {
    if (inlineImageBytes != null) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(16.0),
        child: Container(
          color: Colors.grey[200],
          constraints: const BoxConstraints(maxHeight: 280),
          child: Image.memory(
            inlineImageBytes,
            fit: BoxFit.contain,
          ),
        ),
      );
    }
    return const Card(
      child: SizedBox(
        height: 140,
        child: Center(
          child: Icon(Icons.receipt_long, size: 72, color: Colors.teal),
        ),
      ),
    );
  }

  Widget _buildPaymentSummaryCard(
    model.OrderCapsule order,
    List<OrderRecord> relatedInvoices,
  ) {
    final paymentDisplay = _formatPaymentAmount(order.price);
    final relatedTotal = _calculateRelatedInvoiceTotal(relatedInvoices);
    final relatedTotalDisplay = '¥${_yenFormat.format(relatedTotal)}';

    return Card(
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '金額サマリー',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),
            const Divider(),
            Row(
              children: [
                Expanded(
                  child: Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.indigo.shade50,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '支払い金額',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: Colors.indigo.shade800,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          paymentDisplay,
                          style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.bold,
                            color: Colors.indigo.shade900,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.teal.shade50,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '関連した請求の合計額 (${relatedInvoices.length}件)',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: Colors.teal.shade800,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          relatedTotalDisplay,
                          style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.bold,
                            color: Colors.teal.shade900,
                          ),
                        ),
                      ],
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

  Widget _buildTruckReceiptCard(
    BuildContext context,
    model.OrderCapsule order,
    Map<String, dynamic> rawData,
  ) {
    final targetOrderId = order.id.isNotEmpty ? order.id : widget.id;
    final receiptUrl = rawData['receiptUrl']?.toString() ?? '';
    final receiptDate = rawData['receiptDate']?.toString() ?? '';
    final receiptIssuer = rawData['receiptIssuer']?.toString() ?? '';
    final receiptAmount = _parseAmount(rawData['receiptAmount']);
    final receiptImageBytes =
        _decodeInlineImage(rawData['receiptImageBase64']);
    final hasReceipt = receiptUrl.isNotEmpty ||
        receiptImageBytes != null ||
        receiptAmount != null;

    return Card(
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Expanded(
                  child: Text(
                    'トラック領収書',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                  ),
                ),
                TextButton.icon(
                  onPressed: () async {
                    final result = await context.push<String>(
                        '/truck-new?orderId=$targetOrderId&state=paid');
                    if (result != null && mounted) {
                      _reload();
                    }
                  },
                  icon: const Icon(Icons.add_a_photo, size: 18),
                  label: Text(hasReceipt ? '領収書を更新' : '領収書を登録'),
                ),
                if (hasReceipt)
                  IconButton(
                    onPressed: () => _confirmAndClearReceipt(targetOrderId),
                    icon: const Icon(Icons.delete_outline, color: Colors.red),
                    tooltip: '領収書を削除',
                  ),
              ],
            ),
            const Divider(),
            if (!hasReceipt)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8.0),
                child: Text(
                  'このトラック予約の領収書はまだ登録されていません。',
                  style: TextStyle(color: Colors.grey[600]),
                ),
              )
            else ...[
              if (receiptImageBytes != null) ...[
                ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: Container(
                    color: Colors.grey[200],
                    constraints: const BoxConstraints(maxHeight: 220),
                    child: Image.memory(
                      receiptImageBytes,
                      fit: BoxFit.contain,
                    ),
                  ),
                ),
                const SizedBox(height: 12),
              ],
              if (receiptDate.isNotEmpty)
                _buildListTile(Icons.calendar_today, '領収日', receiptDate),
              if (receiptAmount != null)
                _buildListTile(
                  Icons.receipt,
                  '領収金額',
                  '¥${_yenFormat.format(receiptAmount)}',
                ),
              if (receiptIssuer.isNotEmpty)
                _buildListTile(Icons.store, '発行元', receiptIssuer),
              if (receiptUrl.isNotEmpty) ...[
                const SizedBox(height: 8),
                ElevatedButton.icon(
                  onPressed: () => _launchUrl(receiptUrl),
                  icon: const Icon(Icons.open_in_new),
                  label: const Text('領収書データを閲覧'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.indigo,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildRelatedInvoicesCard(
    BuildContext context,
    model.OrderCapsule order,
    List<OrderRecord> relatedInvoices,
  ) {
    final targetOrderId = order.id.isNotEmpty ? order.id : widget.id;

    return Card(
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Expanded(
                  child: Text(
                    '関連する請求書',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                  ),
                ),
                TextButton.icon(
                  onPressed: () async {
                    final result =
                        await context.push('/upload?orderId=$targetOrderId');
                    if (result == true && mounted) {
                      _reload();
                    }
                  },
                  icon: const Icon(Icons.add_a_photo, size: 18),
                  label: const Text('請求書を追加'),
                ),
              ],
            ),
            const Divider(),
            if (relatedInvoices.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8.0),
                child: Text(
                  'このトラック予約に連携された請求書はまだありません。',
                  style: TextStyle(color: Colors.grey[600]),
                ),
              )
            else
              ...relatedInvoices.map((inv) {
                final amount = _parseAmount(inv.raw['totalAmount']) ??
                    _parseAmount(inv.capsule.price);
                final amountText = amount != null
                    ? '¥${_yenFormat.format(amount)}'
                    : _formatPaymentAmount(inv.capsule.price);
                final company = inv.raw['myCompany']?.toString() ?? '';
                final title = inv.capsule.objectName.isNotEmpty
                    ? inv.capsule.objectName
                    : (company.isNotEmpty ? company : '請求書 (${inv.id})');

                return ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const CircleAvatar(
                    backgroundColor: Colors.teal,
                    foregroundColor: Colors.white,
                    child: Icon(Icons.receipt_long, size: 20),
                  ),
                  title: Text(
                    title,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  subtitle: Text(
                    '日付: ${inv.capsule.date.isNotEmpty ? inv.capsule.date : "-"}'
                    ' | ${model.StateJp[inv.capsule.state] ?? inv.capsule.state.name}',
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        amountText,
                        style: const TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 15,
                        ),
                      ),
                      const SizedBox(width: 4),
                      const Icon(Icons.chevron_right),
                    ],
                  ),
                  onTap: () {
                    context.push('/order/${inv.id}');
                  },
                );
              }),
          ],
        ),
      ),
    );
  }

  Widget _buildParentTruckOrderCard(
    BuildContext context,
    model.OrderCapsule invoiceOrder,
    OrderRecord? parentTruckOrder,
  ) {
    final currentParentId = parentTruckOrder?.id ?? invoiceOrder.parentOrderId;

    return Card(
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Expanded(
                  child: Text(
                    '関連するトラック予約',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                  ),
                ),
                TextButton.icon(
                  onPressed: () =>
                      _showLinkTruckDialog(invoiceOrder, currentParentId),
                  icon: const Icon(Icons.link, size: 18),
                  label: Text(parentTruckOrder != null ? '連携を変更' : '予約と連携'),
                ),
              ],
            ),
            const Divider(),
            if (parentTruckOrder == null)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8.0),
                child: Text(
                  '連携されているトラック予約はありません。',
                  style: TextStyle(color: Colors.grey[600]),
                ),
              )
            else
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: CircleAvatar(
                  backgroundColor: Theme.of(context).colorScheme.primary,
                  foregroundColor: Colors.white,
                  child: const Icon(Icons.local_shipping, size: 20),
                ),
                title: Text(
                  parentTruckOrder.capsule.objectName.isNotEmpty
                      ? parentTruckOrder.capsule.objectName
                      : 'トラック予約 (${parentTruckOrder.id})',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                subtitle: Text(
                  '日付: ${parentTruckOrder.capsule.date.isNotEmpty ? parentTruckOrder.capsule.date : "-"}'
                  '${(parentTruckOrder.raw['carType']?.toString() ?? '').isNotEmpty ? " | 車種: ${parentTruckOrder.raw['carType']}" : ""}'
                  '\n支払い金額: ${_formatPaymentAmount(parentTruckOrder.capsule.price)}'
                  ' | ${model.StateJp[parentTruckOrder.capsule.state] ?? parentTruckOrder.capsule.state.name}',
                ),
                trailing: const Icon(Icons.chevron_right),
                isThreeLine: true,
                onTap: () {
                  context.push('/order/${parentTruckOrder.id}');
                },
              ),
          ],
        ),
      ),
    );
  }

  String _formatHistoryTimestamp(String raw) {
    if (raw.isEmpty) return '-';
    final dt = DateTime.tryParse(raw);
    if (dt == null) return raw;
    return DateFormat('yyyy-MM-dd HH:mm').format(dt.toLocal());
  }

  String _formatStateLabel(String? stateName) {
    if (stateName == null || stateName.isEmpty) return '';
    for (final s in model.State.values) {
      if (s.name == stateName) {
        return model.StateJp[s] ?? s.name;
      }
    }
    return stateName;
  }

  Widget _buildOrderHistoryCard(List<Map<String, dynamic>> history) {
    return Card(
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Icon(Icons.history, size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '更新履歴 (${history.length}件)',
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ],
            ),
            const Divider(),
            if (history.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8.0),
                child: Text(
                  'この予約の更新履歴はまだありません。',
                  style: TextStyle(color: Colors.grey[600]),
                ),
              )
            else
              ...history.map((entry) {
                final timestamp = _formatHistoryTimestamp(
                  (entry['updatedAt'] ?? entry['lastUpdated'] ?? '').toString(),
                );
                final stateLabel = _formatStateLabel(entry['state']?.toString());
                final action = entry['action']?.toString() ?? '';
                final price = entry['price']?.toString() ?? '';
                final paidAmount = entry['paidAmount'];
                final reason = entry['paymentMatchReason']?.toString() ?? '';

                final summaryParts = <String>[
                  if (action.isNotEmpty) action,
                  if (stateLabel.isNotEmpty) '状態: $stateLabel',
                  if (paidAmount != null)
                    '入金額: ¥${_yenFormat.format(_parseAmount(paidAmount) ?? 0)}'
                  else if (price.isNotEmpty)
                    '金額: ${_formatPaymentAmount(price)}',
                  if (reason.isNotEmpty) reason,
                ];

                final visibleEntries = entry.entries
                    .where((e) =>
                        e.key != 'id' &&
                        e.key != '_subCollection' &&
                        e.key != 'invoiceImageBase64' &&
                        e.key != 'receiptImageBase64')
                    .toList();

                return ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  leading: const Icon(Icons.circle, size: 10, color: Colors.blueGrey),
                  title: Text(
                    timestamp,
                    style: const TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 14,
                    ),
                  ),
                  subtitle: Text(
                    summaryParts.isNotEmpty ? summaryParts.join(' | ') : '更新あり',
                    style: const TextStyle(fontSize: 12),
                  ),
                  childrenPadding: const EdgeInsets.only(left: 16, bottom: 8),
                  children: visibleEntries
                      .map((e) => _buildRawDataRow(e.key, e.value.toString()))
                      .toList(),
                );
              }),
          ],
        ),
      ),
    );
  }

  Widget _buildListTile(IconData icon, String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8.0),
      child: Row(
        children: [
          Icon(icon, size: 20, color: Colors.grey[600]),
          const SizedBox(width: 12),
          SizedBox(
            width: 100,
            child: Text(
              label,
              style: const TextStyle(
                fontWeight: FontWeight.bold,
                color: Colors.black87,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value.isNotEmpty ? value : '-',
              style: const TextStyle(color: Colors.black54),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRawDataRow(String label, String value) {
    final bool isUrl =
        value.startsWith('http://') || value.startsWith('https://');

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6.0),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 120,
            child: Text(
              label,
              style: const TextStyle(
                fontWeight: FontWeight.w600,
                color: Colors.black87,
              ),
            ),
          ),
          Expanded(
            child: isUrl
                ? InkWell(
                    onTap: () => _launchUrl(value),
                    child: Text(
                      value,
                      style: const TextStyle(
                        color: Colors.blue,
                        decoration: TextDecoration.underline,
                      ),
                    ),
                  )
                : Text(
                    value.isNotEmpty ? value : '-',
                    style: const TextStyle(color: Colors.black54),
                  ),
          ),
        ],
      ),
    );
  }
}
