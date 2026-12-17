import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:shared/capsules.dart' as model;
import 'package:url_launcher/url_launcher.dart';

import '../services/firestore_service.dart';
import '../utils/billing_utils.dart';

class _DetailData {
  final model.OrderCapsule capsule;
  final Map<String, dynamic> raw;
  final String collection;
  final List<OrderRecord> relatedInvoices;
  final OrderRecord? parentTruckOrder;
  final List<OrderRecord> parentRelatedInvoices;
  final List<Map<String, dynamic>> history;
  final List<DuplicateOrderCandidate> duplicateCandidates;

  /// 詳細画面に表示するデータをまとめて初期化する。
  ///
  /// - [capsule]: 対象オーダーの [model.OrderCapsule]。
  /// - [raw]: Firestore から取得した生データマップ。
  /// - [collection]: 取得元コレクション名。
  /// - [relatedInvoices]: トラック予約に紐づく関連請求書・領収書一覧。
  /// - [parentTruckOrder]: 請求書・領収書に紐づく親トラック予約。
  /// - [parentRelatedInvoices]: 親トラック予約に紐づく関連請求書一覧。
  /// - [history]: オーダーの更新履歴一覧。
  /// - [duplicateCandidates]: 重複の可能性があるオーダー候補一覧。
  const _DetailData({
    required this.capsule,
    required this.raw,
    this.collection = FirestoreService.ordersCollection,
    this.relatedInvoices = const [],
    this.parentTruckOrder,
    this.parentRelatedInvoices = const [],
    this.history = const [],
    this.duplicateCandidates = const [],
  });
}

enum _VehicleCategory { aluminum, flatbed, van, generic }

class DetailPage extends StatefulWidget {
  final String id;

  /// 指定したオーダー ID の詳細画面を生成する。
  ///
  /// - [key]: ウィジェットのキー。
  /// - [id]: 表示対象オーダーのドキュメント ID。
  const DetailPage({super.key, required this.id});

  /// このウィジェットに対応する [_DetailPageState] を生成する。
  ///
  /// 戻り値: 新しく生成された [_DetailPageState]。
  @override
  State<DetailPage> createState() => _DetailPageState();
}

class _DetailPageState extends State<DetailPage> {
  final FirestoreService _firestoreService = FirestoreService();
  final NumberFormat _yenFormat = NumberFormat('#,###');

  late Future<_DetailData> _detailFuture;

  /// 状態を初期化し、対象オーダーの詳細データ取得を開始する。
  @override
  void initState() {
    super.initState();
    _detailFuture = _fetchDetailData(widget.id);
  }

  /// ウィジェット更新時にオーダー ID が変更されていれば詳細データを再取得する。
  ///
  /// - [oldWidget]: 更新前の [DetailPage] インスタンス。
  @override
  void didUpdateWidget(covariant DetailPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.id != widget.id) {
      setState(() {
        _detailFuture = _fetchDetailData(widget.id);
      });
    }
  }

  /// 現在のオーダー ID で詳細データを再読み込みする。
  void _reload() {
    setState(() {
      _detailFuture = _fetchDetailData(widget.id);
    });
  }

  /// Firestore からオーダー詳細・更新履歴・重複候補・関連レコードを一括取得する。
  ///
  /// - [id]: 取得対象オーダーのドキュメント ID。
  /// 戻り値: 詳細画面の描画に必要な情報をまとめた [_DetailData]。
  /// 例外: 該当するオーダーが存在しない場合に [Exception] をスローする。
  Future<_DetailData> _fetchDetailData(String id) async {
    final record = await _firestoreService.getOrderRecordById(id);
    if (record == null) throw Exception("Order not found");
    final capsule = record.capsule;
    final rawData = record.raw;
    final docId = capsule.id.isNotEmpty ? capsule.id : id;
    final history = await _firestoreService.getOrderHistory(
      docId,
      collection: record.collection,
    );

    List<DuplicateOrderCandidate> duplicateCandidates = const [];
    try {
      final allOrders = await _firestoreService.getAllOrdersForMatching();
      final cachedCandidates = FirestoreService.findPotentialDuplicateOrders(
        record,
        allOrders,
      );
      if (cachedCandidates.isNotEmpty) {
        final refreshed = await _firestoreService.refreshOrdersByIds(
          cachedCandidates.map((c) => c.record.id),
        );
        final refreshedMap = {for (final r in refreshed) r.id: r};
        final updatedOrders = allOrders
            .map((o) => refreshedMap[o.id] ?? o)
            .toList();
        duplicateCandidates = FirestoreService.findPotentialDuplicateOrders(
          record,
          updatedOrders,
        );
      }
    } catch (e) {
      debugPrint('Failed to check duplicate orders: $e');
    }

    if (capsule.isInvoice) {
      final parentId = capsule.parentOrderId.isNotEmpty
          ? capsule.parentOrderId
          : (rawData['relatedOrderId']?.toString() ?? '');
      OrderRecord? parentRecord;
      List<OrderRecord> parentRelated = const [];
      if (parentId.isNotEmpty) {
        parentRecord = await _firestoreService.getOrderRecordById(parentId);
        if (parentRecord != null) {
          parentRelated = await _firestoreService.getRelatedInvoicesForOrder(
            parentRecord.id,
            parentRecord.capsule.relatedInvoiceIds,
          );
        }
      }
      return _DetailData(
        capsule: capsule,
        raw: rawData,
        collection: record.collection,
        parentTruckOrder: parentRecord,
        parentRelatedInvoices: parentRelated,
        history: history,
        duplicateCandidates: duplicateCandidates,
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
        collection: record.collection,
        relatedInvoices: relatedInvoices,
        history: history,
        duplicateCandidates: duplicateCandidates,
      );
    }
  }

  /// 指定した URL 文字列を外部ブラウザまたは対応アプリで開く。
  ///
  /// - [urlString]: 起動対象の URL 文字列。空文字や不正な URL の場合は何もしない。
  Future<void> _launchUrl(String urlString) async {
    if (urlString.isEmpty) return;
    final Uri? url = Uri.tryParse(urlString);
    if (url != null) {
      if (!await launchUrl(url)) {
        debugPrint('Could not launch $urlString');
      }
    }
  }

  /// 動的型の金額データから整数値を抽出してパースする。
  ///
  /// - [raw]: `int`、`num`、または通貨記号等を含む金額文字列。
  /// 戻り値: パースできた整数値。解析できない場合は `null`。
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

  /// 金額文字列を日本円表示（`¥#,###`）に整形する。
  ///
  /// - [rawPrice]: 生の金額文字列。
  /// 戻り値: 整形済みの金額文字列。数値化できない場合はトリム済み文字列、空の場合は `'未設定'`。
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

  /// Base64 エンコードされた画像文字列をバイト配列にデコードする。
  ///
  /// - [rawBase64]: Base64 文字列（文字列以外や空文字の場合は無視される）。
  /// 戻り値: デコードされた [Uint8List]。無効またはデコード失敗時は `null`。
  Uint8List? _decodeInlineImage(dynamic rawBase64) {
    if (rawBase64 is! String || rawBase64.isEmpty) return null;
    try {
      return base64Decode(rawBase64);
    } catch (_) {
      return null;
    }
  }

  /// 注文ステータスに応じたプログレスバーの進捗率（0.0〜1.0）を返す。
  ///
  /// 予約済み〜支払済みの順序で段階的に進捗する前提で算出する。
  ///
  /// - [state]: 対象の注文ステータス。
  /// 戻り値: `0.0`〜`1.0` の進捗値。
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

  /// 車種文字列がアルミトラックに該当するかを判定する。
  ///
  /// - [carType]: 判定対象の車種文字列。
  /// 戻り値: アルミトラックの場合は `true`、それ以外は `false`。
  bool _isAluminumTruck(String? carType) =>
      _classifyCarType(carType) == _VehicleCategory.aluminum;

  /// 車種文字列にパワーゲート（PG）装備を示す表記が含まれるかを判定する。
  ///
  /// - [carType]: 判定対象の車種文字列。
  /// 戻り値: パワーゲート付きと判定された場合は `true`、それ以外は `false`。
  bool _hasPowerGate(String? carType) {
    final t = (carType ?? '').toUpperCase();
    return t.contains('ロング') ||
        t.contains('PG') ||
        t.contains('パワーゲート') ||
        t.contains('ゲート');
  }

  /// 車種文字列から表示用の車両カテゴリを分類する。
  ///
  /// - [carType]: 分類対象の車種文字列。
  /// 戻り値: 該当する [_VehicleCategory]。判別できない場合は [_VehicleCategory.generic]。
  _VehicleCategory _classifyCarType(String? carType) {
    final t = (carType ?? '').toUpperCase();
    if (t.contains('アルミ') || t.contains('R-') || t.contains('RE')) {
      return _VehicleCategory.aluminum;
    }
    if (t.contains('平') ||
        t.contains('標準') ||
        t.contains('1T') ||
        t.contains('T-') ||
        t.contains('TS') ||
        t.contains('軽トラ')) {
      return _VehicleCategory.flatbed;
    }
    if (t.contains('バン') || t.contains('ハイエース') || t.contains('D-') || t.contains('DD')) {
      return _VehicleCategory.van;
    }
    return _VehicleCategory.generic;
  }

  /// 請求書・領収書に連携するトラック予約を選択するダイアログを表示し、連携を更新する。
  ///
  /// - [invoiceOrder]: 連携元の請求書・領収書カプセル。
  /// - [currentParentId]: 現在連携されている親トラック予約の ID（未連携時は空文字）。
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

  /// 削除確認ダイアログを表示し、承認された場合にオーダーを削除する。
  ///
  /// - [data]: 削除対象オーダーを含む [_DetailData]。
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

  /// 領収書情報の削除確認ダイアログを表示し、承認された場合に証憑データをクリアする。
  ///
  /// - [targetOrderId]: 対象オーダーのドキュメント ID。
  /// - [isInvoice]: 請求書・領収書カプセル自体を対象とする場合は `true`。
  /// - [rentacarInvoiceId]: トラック予約に紐づくレンタカー領収書ドキュメント ID（存在する場合）。
  Future<void> _confirmAndClearReceipt(
    String targetOrderId, {
    bool isInvoice = false,
    String? rentacarInvoiceId,
  }) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('領収書を削除'),
        content: Text(
          isInvoice
              ? 'この領収書・請求書カプセルに紐づいた画像・証憑情報を削除しますか？\n※ カプセル自体は残ります。'
              : 'このトラック予約に紐づいた領収書情報（画像・金額・発行元など）を削除しますか？\n※ トラック予約自体は残ります。',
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
      if (isInvoice) {
        await _firestoreService.clearInvoiceReceipt(targetOrderId);
      } else {
        await _firestoreService.clearTruckReceipt(
          targetOrderId,
          rentacarInvoiceId: rentacarInvoiceId,
        );
      }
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

  /// トラック予約に紐づく領収書を別のトラック予約へ移動するダイアログを表示し、移動を実行する。
  ///
  /// - [sourceOrder]: 移動元トラック予約の [model.OrderCapsule]。
  /// - [rawData]: 移動元トラック予約の生データマップ。
  /// - [rentacarInvoice]: 移動対象のレンタカー領収書レコード（別ドキュメント管理の場合）。
  Future<void> _showMoveReceiptToOrderDialog(
    model.OrderCapsule sourceOrder,
    Map<String, dynamic> rawData, {
    OrderRecord? rentacarInvoice,
  }) async {
    final sourceOrderId = sourceOrder.id.isNotEmpty ? sourceOrder.id : widget.id;
    final allTruckOrders = await _firestoreService.getTruckOrders();
    if (!mounted) return;

    final otherOrders =
        allTruckOrders.where((o) => o.id != sourceOrderId).toList();
    final receiptDateStr = rawData['receiptDate']?.toString() ?? '';
    final parsedDate = FirestoreService.parseFlexibleDate(
      receiptDateStr.isNotEmpty ? receiptDateStr : sourceOrder.date,
    );
    final candidates = parsedDate != null
        ? _firestoreService.findCandidateTruckOrders(parsedDate, otherOrders)
        : <TruckOrderCandidate>[];
    final candidateIds = candidates.map((c) => c.record.id).toSet();
    final remainingOrders =
        otherOrders.where((o) => !candidateIds.contains(o.id)).toList();

    final selectedId = await showDialog<String>(
      context: context,
      builder: (dialogContext) {
        String tempSelected = '';
        return StatefulBuilder(
          builder: (context, setDialogState) {
            Widget buildOrderTile(OrderRecord rec, {String? extraLabel}) {
              final hasExistingReceipt =
                  FirestoreService.hasReceiptData(rec.raw);
              final stateLabel =
                  model.StateJp[rec.capsule.state] ?? rec.capsule.state.name;
              final datePart = extraLabel != null
                  ? '${rec.capsule.date} ($extraLabel)'
                  : rec.capsule.date;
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
                  '$datePart | ${_formatPaymentAmount(rec.capsule.price)} | $stateLabel'
                  '${hasExistingReceipt ? ' | ※領収書登録済' : ''}',
                ),
                dense: true,
              );
            }

            return AlertDialog(
              title: const Text('領収書を別の予約へ移動'),
              content: SizedBox(
                width: double.maxFinite,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (otherOrders.isEmpty)
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 8),
                          child: Text('移動先のトラック予約がありません。新規予約を作成してください。'),
                        ),
                      if (candidates.isNotEmpty) ...[
                        const Padding(
                          padding: EdgeInsets.only(top: 4, bottom: 4),
                          child: Text(
                            '日時から推測された候補',
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 13,
                            ),
                          ),
                        ),
                        ...candidates.map((c) {
                          final label = c.isWithinRentalPeriod
                              ? '利用期間内'
                              : (c.dayDiff == 0 ? '日付一致' : '${c.dayDiff}日差');
                          return buildOrderTile(c.record, extraLabel: label);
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
                        ...remainingOrders.map((rec) => buildOrderTile(rec)),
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
                  label: const Text('新規予約を作成して移動'),
                ),
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  child: const Text('キャンセル'),
                ),
                ElevatedButton(
                  onPressed: tempSelected.isEmpty
                      ? null
                      : () => Navigator.of(dialogContext).pop(tempSelected),
                  child: const Text('移動する'),
                ),
              ],
            );
          },
        );
      },
    );

    if (selectedId == null || !mounted) return;

    String targetOrderId = selectedId;
    if (targetOrderId == '__CREATE_NEW__') {
      final dateParam = Uri.encodeComponent(
        receiptDateStr.isNotEmpty ? receiptDateStr : sourceOrder.date,
      );
      final newTruckId =
          await context.push<String>('/truck-new?date=$dateParam');
      if (newTruckId == null || newTruckId.isEmpty || !mounted) return;
      targetOrderId = newTruckId;
    }

    final matchedTarget =
        otherOrders.where((o) => o.id == targetOrderId).toList();
    if (matchedTarget.isNotEmpty &&
        FirestoreService.hasReceiptData(matchedTarget.first.raw)) {
      final overwriteConfirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('領収書の上書き確認'),
          content: Text(
            '「${matchedTarget.first.capsule.objectName.isNotEmpty ? matchedTarget.first.capsule.objectName : targetOrderId}」には既に領収書が登録されています。\n上書きして移動しますか？',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('キャンセル'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('上書きして移動'),
            ),
          ],
        ),
      );
      if (overwriteConfirmed != true || !mounted) return;
    }

    try {
      await _firestoreService.moveTruckReceipt(
        fromOrderId: sourceOrderId,
        toOrderId: targetOrderId,
        invoiceId: rentacarInvoice?.id,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('領収書を別の予約へ移動しました。'),
          backgroundColor: Colors.green,
          action: SnackBarAction(
            label: '移動先を開く',
            textColor: Colors.white,
            onPressed: () {
              if (mounted) {
                context.push('/order/$targetOrderId');
              }
            },
          ),
        ),
      );
      _reload();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('領収書の移動に失敗しました: $e'),
          backgroundColor: Colors.red,
        ),
      );
    }
  }

  /// 別のトラック予約に登録された領収書を選択し、この予約へ移動・連携するダイアログを表示する。
  ///
  /// - [targetOrder]: 領収書の連携先となるトラック予約の [model.OrderCapsule]。
  Future<void> _showPullReceiptFromOrderDialog(
    model.OrderCapsule targetOrder,
  ) async {
    final targetOrderId = targetOrder.id.isNotEmpty ? targetOrder.id : widget.id;
    final allRecords = await _firestoreService.getAllOrdersForMatching();
    if (!mounted) return;

    final allTruckOrders = allRecords
        .where((r) => r.capsule.isTruckReservation && r.id != targetOrderId)
        .toList();

    final Map<String, OrderRecord> rentacarInvByTruckId = {};
    for (final truck in allTruckOrders) {
      final linked = findLinkedInvoicesInMemory(truck.id, allRecords);
      final breakdown = calculateTruckCostBreakdown(truck, linked);
      if (breakdown.rentacarInvoices.isNotEmpty) {
        rentacarInvByTruckId[truck.id] = breakdown.rentacarInvoices.first;
      }
    }

    final ordersWithReceipt = allTruckOrders
        .where((o) =>
            rentacarInvByTruckId.containsKey(o.id) ||
            FirestoreService.hasReceiptData(o.raw))
        .toList();

    if (ordersWithReceipt.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('領収書が登録されている他の予約がありません。'),
        ),
      );
      return;
    }

    final parsedTargetDate =
        FirestoreService.parseFlexibleDate(targetOrder.date);
    final candidates = parsedTargetDate != null
        ? _firestoreService.findCandidateTruckOrders(
            parsedTargetDate,
            ordersWithReceipt,
          )
        : <TruckOrderCandidate>[];
    final candidateIds = candidates.map((c) => c.record.id).toSet();
    final remainingOrders = ordersWithReceipt
        .where((o) => !candidateIds.contains(o.id))
        .toList();

    final selectedSourceId = await showDialog<String>(
      context: context,
      builder: (dialogContext) {
        String tempSelected = '';
        return StatefulBuilder(
          builder: (context, setDialogState) {
            Widget buildSourceTile(OrderRecord rec, {String? extraLabel}) {
              final linkedInv = rentacarInvByTruckId[rec.id];
              final rDate = linkedInv != null
                  ? (linkedInv.raw['receiptDate']?.toString().trim() ??
                      linkedInv.capsule.date)
                  : (rec.raw['receiptDate']?.toString() ?? '');
              final rIssuer = linkedInv != null
                  ? (linkedInv.raw['receiptIssuer']?.toString().trim() ??
                      linkedInv.raw['myCompany']?.toString() ??
                      '')
                  : (rec.raw['receiptIssuer']?.toString() ?? '');
              final rAmount = linkedInv != null
                  ? extractOrderAmount(linkedInv)
                  : _parseAmount(rec.raw['receiptAmount']);
              final amountText = (rAmount != null && rAmount > 0)
                  ? '¥${_yenFormat.format(rAmount)}'
                  : _formatPaymentAmount(rec.capsule.price);
              final details = <String>[
                '領収日: ${rDate.isNotEmpty ? rDate : (rec.capsule.date.isNotEmpty ? rec.capsule.date : "-")}',
                '金額: $amountText',
                if (rIssuer.isNotEmpty) '発行: $rIssuer',
                if (extraLabel != null) extraLabel,
              ];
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
                subtitle: Text(details.join(' | ')),
                dense: true,
              );
            }

            return AlertDialog(
              title: const Text('別予約の領収書を連携'),
              content: SizedBox(
                width: double.maxFinite,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        '別の予約に誤って登録された領収書を選択すると、この予約へ移動します。',
                        style: TextStyle(fontSize: 12, color: Colors.black54),
                      ),
                      const SizedBox(height: 8),
                      if (candidates.isNotEmpty) ...[
                        const Padding(
                          padding: EdgeInsets.only(top: 4, bottom: 4),
                          child: Text(
                            '日時が近い候補',
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 13,
                            ),
                          ),
                        ),
                        ...candidates.map((c) {
                          final label = c.isWithinRentalPeriod
                              ? '利用期間内'
                              : (c.dayDiff == 0 ? '日付一致' : '${c.dayDiff}日差');
                          return buildSourceTile(c.record, extraLabel: label);
                        }),
                      ],
                      if (remainingOrders.isNotEmpty) ...[
                        const Padding(
                          padding: EdgeInsets.only(top: 8, bottom: 4),
                          child: Text(
                            'その他の領収書付き予約',
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 13,
                            ),
                          ),
                        ),
                        ...remainingOrders.map((rec) => buildSourceTile(rec)),
                      ],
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
                  onPressed: tempSelected.isEmpty
                      ? null
                      : () => Navigator.of(dialogContext).pop(tempSelected),
                  child: const Text('この予約に連携'),
                ),
              ],
            );
          },
        );
      },
    );

    if (selectedSourceId == null || selectedSourceId.isEmpty || !mounted) {
      return;
    }

    try {
      await _firestoreService.moveTruckReceipt(
        fromOrderId: selectedSourceId,
        toOrderId: targetOrderId,
        invoiceId: rentacarInvByTruckId[selectedSourceId]?.id,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('別予約から領収書を連携しました。'),
          backgroundColor: Colors.green,
        ),
      );
      _reload();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('領収書の連携に失敗しました: $e'),
          backgroundColor: Colors.red,
        ),
      );
    }
  }

  /// 同一日時の重複候補を選択して2つのオーダーをマージするダイアログを表示し、統合を実行する。
  ///
  /// - [data]: 現在表示中オーダーの [_DetailData]。
  /// - [preselectedOrderId]: ダイアログ初期表示時に選択状態にする候補オーダーの ID。
  Future<void> _showMergeOrderDialog(
    _DetailData data, {
    String? preselectedOrderId,
  }) async {
    final currentId = data.capsule.id.isNotEmpty ? data.capsule.id : widget.id;
    final allOrders = await _firestoreService.getAllOrdersForMatching();
    if (!mounted) return;

    final currentRecord = OrderRecord(
      id: currentId,
      capsule: data.capsule,
      raw: data.raw,
      collection: data.collection,
    );
    final sameDateTimeOrders = allOrders
        .where((o) =>
            o.id != currentId &&
            FirestoreService.hasExactSameDateTime(currentRecord, o))
        .toList();

    if (sameDateTimeOrders.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('日時が完全に一致するマージ対象のエントリがありません。')),
      );
      return;
    }

    final candidates = FirestoreService.findPotentialDuplicateOrders(
      currentRecord,
      sameDateTimeOrders,
    );
    final candidateIds = candidates.map((c) => c.record.id).toSet();

    String selectedId =
        (preselectedOrderId != null && candidateIds.contains(preselectedOrderId))
            ? preselectedOrderId
            : (candidates.isNotEmpty ? candidates.first.record.id : '');
    bool keepCurrent = true;
    String searchQuery = '';

    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            final q = searchQuery.trim().toLowerCase();

            bool matchesQuery(OrderRecord rec) {
              if (q.isEmpty) return true;
              return rec.id.toLowerCase().contains(q) ||
                  rec.capsule.objectName.toLowerCase().contains(q) ||
                  rec.capsule.date.toLowerCase().contains(q) ||
                  rec.capsule.reserver.toLowerCase().contains(q);
            }

            final filteredCandidates =
                candidates.where((c) => matchesQuery(c.record)).toList();

            Widget buildOrderTile(OrderRecord rec, {String? extraLabel}) {
              final stateLabel =
                  model.StateJp[rec.capsule.state] ?? rec.capsule.state.name;
              final typeLabel = rec.capsule.isInvoice ? '請求書/領収書' : 'トラック予約';
              final datePart =
                  rec.capsule.date.isNotEmpty ? rec.capsule.date : '日付不明';
              final titleText = rec.capsule.objectName.isNotEmpty
                  ? rec.capsule.objectName
                  : rec.id;

              return RadioListTile<String>(
                value: rec.id,
                groupValue: selectedId,
                onChanged: (val) =>
                    setDialogState(() => selectedId = val ?? ''),
                title: Row(
                  children: [
                    Expanded(
                      child: Text(
                        titleText,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (extraLabel != null && extraLabel.isNotEmpty)
                      Container(
                        margin: const EdgeInsets.only(left: 6),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: Colors.amber.shade100,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          extraLabel,
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.bold,
                            color: Colors.amber.shade900,
                          ),
                        ),
                      ),
                  ],
                ),
                subtitle: Text(
                  '$typeLabel | $datePart | ${_formatPaymentAmount(rec.capsule.price)} | $stateLabel',
                ),
                dense: true,
              );
            }

            return AlertDialog(
              title: const Text('重複エントリをマージ'),
              content: SizedBox(
                width: double.maxFinite,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        '日時が完全に一致する2つのエントリを1つに統合します。\n残す側の欠損項目・より進んだステータス・関連請求書・入金履歴が引き継がれ、統合元は削除されます。',
                        style: TextStyle(fontSize: 12, color: Colors.black54),
                      ),
                      const SizedBox(height: 10),
                      const Text(
                        '統合方向',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 13,
                        ),
                      ),
                      RadioListTile<bool>(
                        value: true,
                        groupValue: keepCurrent,
                        onChanged: (v) =>
                            setDialogState(() => keepCurrent = v ?? true),
                        title: const Text('このエントリを残して相手を統合する'),
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                      ),
                      RadioListTile<bool>(
                        value: false,
                        groupValue: keepCurrent,
                        onChanged: (v) =>
                            setDialogState(() => keepCurrent = v ?? true),
                        title: const Text('選択したエントリを残してこのエントリを統合する'),
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        decoration: const InputDecoration(
                          isDense: true,
                          prefixIcon: Icon(Icons.search, size: 18),
                          hintText: '案件名・日付・IDで検索',
                          border: OutlineInputBorder(),
                        ),
                        onChanged: (val) =>
                            setDialogState(() => searchQuery = val),
                      ),
                      const SizedBox(height: 8),
                      if (filteredCandidates.isNotEmpty) ...[
                        const Padding(
                          padding: EdgeInsets.only(top: 4, bottom: 4),
                          child: Text(
                            '同一日時のマージ候補',
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 13,
                            ),
                          ),
                        ),
                        ...filteredCandidates.map(
                          (c) => buildOrderTile(
                            c.record,
                            extraLabel: c.matchReasons.join('・'),
                          ),
                        ),
                      ],
                      if (filteredCandidates.isEmpty)
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 12),
                          child: Text('該当するエントリが見つかりません。'),
                        ),
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  child: const Text('キャンセル'),
                ),
                ElevatedButton.icon(
                  onPressed: selectedId.isEmpty
                      ? null
                      : () => Navigator.of(dialogContext).pop({
                            'selectedId': selectedId,
                            'keepCurrent': keepCurrent,
                          }),
                  icon: const Icon(Icons.call_merge, size: 18),
                  label: const Text('マージを実行'),
                ),
              ],
            );
          },
        );
      },
    );

    if (result == null || !mounted) return;

    final chosenId = result['selectedId'] as String? ?? '';
    final shouldKeepCurrent = result['keepCurrent'] as bool? ?? true;
    if (chosenId.isEmpty) return;

    final targetId = shouldKeepCurrent ? currentId : chosenId;
    final sourceId = shouldKeepCurrent ? chosenId : currentId;

    final chosenOrder =
        sameDateTimeOrders.firstWhere((o) => o.id == chosenId);
    final targetLabel = shouldKeepCurrent
        ? (data.capsule.objectName.isNotEmpty
            ? data.capsule.objectName
            : currentId)
        : (chosenOrder.capsule.objectName.isNotEmpty
            ? chosenOrder.capsule.objectName
            : chosenId);
    final sourceLabel = shouldKeepCurrent
        ? (chosenOrder.capsule.objectName.isNotEmpty
            ? chosenOrder.capsule.objectName
            : chosenId)
        : (data.capsule.objectName.isNotEmpty
            ? data.capsule.objectName
            : currentId);

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('マージの最終確認'),
        content: Text(
          '以下の内容でマージを実行します。\n\n'
          '残すエントリ: $targetLabel ($targetId)\n'
          '統合・削除するエントリ: $sourceLabel ($sourceId)\n\n'
          'この操作は取り消せません。実行しますか？',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('キャンセル'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.deepOrange,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('マージして統合元を削除'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    try {
      await _firestoreService.mergeOrders(
        targetOrderId: targetId,
        sourceOrderId: sourceId,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('2つのエントリをマージしました。'),
          backgroundColor: Colors.green,
        ),
      );
      if (shouldKeepCurrent) {
        _reload();
      } else {
        context.go('/order/$targetId');
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('マージに失敗しました: $e'),
          backgroundColor: Colors.red,
        ),
      );
    }
  }

  /// オーダー詳細画面のルート [Scaffold] を構築する。
  ///
  /// - [context]: ビルドコンテキスト。
  /// 戻り値: AppBar と詳細ボディを含む [Widget]。
  @override
  Widget build(BuildContext context) {
    return FutureBuilder<_DetailData>(
      future: _detailFuture,
      builder: (context, snapshot) {
        final isInvoice = snapshot.data?.capsule.isInvoice ?? false;
        final isPaidOrReceipt = isInvoice &&
            (snapshot.data!.capsule.state == model.State.paid ||
                FirestoreService.hasReceiptData(snapshot.data!.raw));

        return Scaffold(
          backgroundColor: Colors.grey[100],
          appBar: AppBar(
            title: Text(
              snapshot.hasData
                  ? (isInvoice
                      ? (isPaidOrReceipt ? '領収書詳細' : '請求書詳細')
                      : 'トラック予約詳細')
                  : 'Order Details',
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
            backgroundColor: Theme.of(context).colorScheme.inversePrimary,
            elevation: 0,
            actions: [
              if (snapshot.hasData)
                IconButton(
                  onPressed: () async {
                    final targetOrderId =
                        snapshot.data!.capsule.id.isNotEmpty
                            ? snapshot.data!.capsule.id
                            : widget.id;
                    final route = isInvoice
                        ? '/upload?editId=$targetOrderId'
                        : '/truck-new?orderId=$targetOrderId';
                    final result = await context.push<String>(route);
                    if (result != null && mounted) {
                      _reload();
                    }
                  },
                  icon: const Icon(Icons.edit),
                  tooltip: isInvoice ? '領収書・請求書を編集' : '予約・ステータスを編集',
                ),
              if (snapshot.hasData)
                IconButton(
                  onPressed: () => _showMergeOrderDialog(snapshot.data!),
                  icon: const Icon(Icons.call_merge),
                  tooltip: '重複エントリをマージ',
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
                  tooltip: isInvoice
                      ? (isPaidOrReceipt ? '領収書を削除' : '請求書を削除')
                      : 'トラック予約を削除',
                ),
            ],
          ),
          body: _buildBody(context, snapshot),
        );
      },
    );
  }

  /// 非同期取得した [_DetailData] の状態に応じて画面本体を構築する。
  ///
  /// - [context]: ビルドコンテキスト。
  /// - [snapshot]: [_detailFuture] の非同期スナップショット。
  /// 戻り値: ローディング・エラー・またはオーダー詳細コンテンツを表示する [Widget]。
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
    final currentRecord = OrderRecord(
      id: order.id.isNotEmpty ? order.id : widget.id,
      capsule: order,
      raw: rawData,
      collection: data.collection,
    );
    final TruckCostBreakdown? truckBreakdown = order.isTruckReservation
        ? calculateTruckCostBreakdown(currentRecord, data.relatedInvoices)
        : null;

    final String? carType = rawData['carType']?.toString();
    final bool isSemiMedium =
        !order.isInvoice && carType != null && carType.contains('2t');

    final imageUrl = rawData['imageUrl'] as String?;
    final inlineImageBytes = _decodeInlineImage(rawData['invoiceImageBase64']) ??
        _decodeInlineImage(rawData['receiptImageBase64']);

    return SingleChildScrollView(
      padding: const EdgeInsets.all(16.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (order.isInvoice)
            _buildInvoiceHeaderMedia(inlineImageBytes)
          else
            _buildTruckHeaderMedia(carType, isSemiMedium),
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
          if (data.duplicateCandidates.isNotEmpty) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.amber.shade50,
                border: Border.all(color: Colors.amber.shade400),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                children: [
                  Icon(Icons.call_merge, color: Colors.amber.shade900),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      '同一オーダーの重複候補が ${data.duplicateCandidates.length} 件あります'
                      '（${data.duplicateCandidates.first.matchReasons.join('・')}）',
                      style: TextStyle(
                        color: Colors.amber.shade900,
                        fontWeight: FontWeight.bold,
                        fontSize: 13,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  ElevatedButton(
                    onPressed: () => _showMergeOrderDialog(
                      data,
                      preselectedOrderId:
                          data.duplicateCandidates.first.record.id,
                    ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.amber.shade800,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 8),
                    ),
                    child: const Text('マージ'),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 16),

          // トラック予約の場合は「レンタカー単体」「関連費用」「関連も含めた合計」をそれぞれ表示
          if (order.isTruckReservation) ...[
            _buildPaymentSummaryCard(currentRecord, truckBreakdown!),
            const SizedBox(height: 16),
            _buildTruckReceiptCard(
              context,
              currentRecord,
              rawData,
              truckBreakdown,
            ),
            const SizedBox(height: 16),
            _buildRelatedInvoicesCard(
              context,
              order,
              truckBreakdown.otherRelatedInvoices,
            ),
            const SizedBox(height: 16),
          ] else ...[
            _buildInvoiceSummaryCard(
              order,
              data.parentTruckOrder,
              data.parentRelatedInvoices,
            ),
            const SizedBox(height: 16),
            _buildInvoiceReceiptCard(context, order, rawData),
            const SizedBox(height: 16),
            _buildParentTruckOrderCard(
              context,
              order,
              data.parentTruckOrder,
              data.parentRelatedInvoices,
            ),
            const SizedBox(height: 16),
          ],

          if (order.isTruckReservation &&
              imageUrl != null &&
              imageUrl.isNotEmpty) ...[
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
                    order.isInvoice
                        ? (order.state == model.State.paid ? '領収金額' : '請求金額')
                        : '支払い金額',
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

  /// トラック予約向けの車両ヘッダー（イラストバナーおよび PG・準中型免許の注意喚起）を構築する。
  ///
  /// - [carType]: 車種文字列。
  /// - [isSemiMedium]: 準中型免許が必要な車両（2t など）の場合は `true`。
  /// 戻り値: ヘッダーメディアの [Widget]。
  Widget _buildTruckHeaderMedia(
    String? carType,
    bool isSemiMedium,
  ) {
    final isAluminum = _isAluminumTruck(carType);
    final hasPg = _hasPowerGate(carType);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildVehicleSchematicBanner(carType, isSemiMedium, isAluminum, hasPg),
        if (isAluminum)
          Padding(
            padding: const EdgeInsets.only(top: 12.0),
            child: Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: hasPg ? Colors.teal.shade50 : Colors.amber.shade50,
                border: Border.all(
                  color: hasPg ? Colors.teal.shade300 : Colors.amber.shade400,
                ),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: [
                  Icon(
                    hasPg ? Icons.check_circle_outline : Icons.warning_amber_rounded,
                    color: hasPg ? Colors.teal.shade800 : Colors.amber.shade900,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      hasPg
                          ? 'パワーゲート付きのロング車両です。'
                          : 'パワーゲートなしの車両です。',
                      style: TextStyle(
                        color: hasPg ? Colors.teal.shade900 : Colors.amber.shade900,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        if (isSemiMedium)
          Padding(
            padding: const EdgeInsets.only(top: 12.0),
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

  /// 車種カテゴリ・装備バッジ・車両シルエットを描画するグラデーションバナーを構築する。
  ///
  /// - [carType]: 車種文字列。
  /// - [isSemiMedium]: 準中型免許バッジを表示する場合は `true`。
  /// - [isAluminum]: アルミトラックの場合は `true`。
  /// - [hasPg]: パワーゲート装備車両の場合は `true`。
  /// 戻り値: 車両イラストバナーの [Widget]。
  Widget _buildVehicleSchematicBanner(
    String? carType,
    bool isSemiMedium,
    bool isAluminum,
    bool hasPg,
  ) {
    final category = _classifyCarType(carType);
    final label = (carType != null && carType.trim().isNotEmpty)
        ? carType.trim()
        : '車種未設定';

    final List<Color> gradientColors;
    final String categoryTitle;
    switch (category) {
      case _VehicleCategory.aluminum:
        gradientColors = hasPg
            ? [Colors.indigo.shade800, Colors.blue.shade600]
            : [Colors.indigo.shade600, Colors.blueGrey.shade600];
        categoryTitle = hasPg ? 'アルミトラック（ロング・PG付）' : 'アルミトラック（標準・PGなし）';
        break;
      case _VehicleCategory.flatbed:
        gradientColors = [Colors.teal.shade700, Colors.green.shade500];
        categoryTitle = '平トラック（オープン荷台）';
        break;
      case _VehicleCategory.van:
        gradientColors = [Colors.deepOrange.shade600, Colors.amber.shade600];
        categoryTitle = 'バンタイプ';
        break;
      case _VehicleCategory.generic:
        gradientColors = [Colors.blueGrey.shade700, Colors.blueGrey.shade500];
        categoryTitle = 'トラック予約';
        break;
    }

    return ClipRRect(
      borderRadius: BorderRadius.circular(16.0),
      child: Container(
        height: 196,
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: gradientColors,
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
        ),
        padding: const EdgeInsets.all(16),
        child: Stack(
          children: [
            Positioned.fill(
              child: CustomPaint(
                painter: _VehicleSilhouettePainter(
                  category: category,
                  hasPowerGate: isAluminum && hasPg,
                  isLongBody: isAluminum && hasPg,
                ),
              ),
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.28),
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Text(
                        categoryTitle,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    if (isAluminum)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: hasPg
                              ? Colors.tealAccent.shade700
                              : Colors.amber.shade800,
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Text(
                          hasPg ? 'PG付' : 'PGなし',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    if (isSemiMedium)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.orange.shade700,
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: const Text(
                          '準中型',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                  ],
                ),
                Text(
                  label,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 20,
                    fontWeight: FontWeight.bold,
                    shadows: [
                      Shadow(
                        offset: Offset(0, 1),
                        blurRadius: 4,
                        color: Colors.black45,
                      ),
                    ],
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// 請求書・領収書向けのヘッダーメディア（インライン画像または代替アイコン）を構築する。
  ///
  /// - [inlineImageBytes]: 表示する画像のバイト配列。未設定時はプレースホルダーを表示する。
  /// 戻り値: ヘッダーメディアの [Widget]。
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

  /// トラック予約の金額サマリーカード（レンタカー単体・関連費用・合計）を構築する。
  ///
  /// - [truckRecord]: 対象のトラック予約レコード。
  /// - [breakdown]: 算出済みの [TruckCostBreakdown]。
  /// 戻り値: 金額サマリーを表示する [Card] ウィジェット。
  Widget _buildPaymentSummaryCard(
    OrderRecord truckRecord,
    TruckCostBreakdown breakdown,
  ) {
    final rentacarDisplay = breakdown.rentacarAmount > 0
        ? '¥${_yenFormat.format(breakdown.rentacarAmount)}'
        : _formatPaymentAmount(truckRecord.capsule.price);
    final relatedDisplay = '¥${_yenFormat.format(breakdown.relatedAmount)}';
    final totalDisplay = breakdown.totalIncludingRelated > 0
        ? '¥${_yenFormat.format(breakdown.totalIncludingRelated)}'
        : _formatPaymentAmount(truckRecord.capsule.price);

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
                          'レンタカー単体 (${breakdown.rentacarInvoices.length}件)',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: Colors.indigo.shade800,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          rentacarDisplay,
                          style: TextStyle(
                            fontSize: 19,
                            fontWeight: FontWeight.bold,
                            color: Colors.indigo.shade900,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 10),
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
                          '関連費用 (${breakdown.otherRelatedInvoices.length}件)',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: Colors.teal.shade800,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          relatedDisplay,
                          style: TextStyle(
                            fontSize: 19,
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
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              decoration: BoxDecoration(
                color: Colors.deepPurple.shade50,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Colors.deepPurple.shade100),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    '関連も含めた合計 (${breakdown.allInvoices.length}件)',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.bold,
                      color: Colors.deepPurple.shade900,
                    ),
                  ),
                  Text(
                    totalDisplay,
                    style: TextStyle(
                      fontSize: 21,
                      fontWeight: FontWeight.w800,
                      color: Colors.deepPurple.shade900,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 請求書・領収書の金額サマリーカード（請求/領収金額および連携トラックの金額）を構築する。
  ///
  /// - [order]: 対象の請求書・領収書カプセル。
  /// - [parentTruckOrder]: 連携されている親トラック予約（未連携時は `null`）。
  /// - [parentRelatedInvoices]: 親トラック予約に紐づく関連請求書一覧。
  /// 戻り値: 金額サマリーを表示する [Card] ウィジェット。
  Widget _buildInvoiceSummaryCard(
    model.OrderCapsule order,
    OrderRecord? parentTruckOrder,
    List<OrderRecord> parentRelatedInvoices,
  ) {
    final isPaid = order.state == model.State.paid;
    final amountDisplay = _formatPaymentAmount(order.price);
    final String parentAmountDisplay;
    final String parentTotalDisplay;
    if (parentTruckOrder != null) {
      final parentBreakdown =
          calculateTruckCostBreakdown(parentTruckOrder, parentRelatedInvoices);
      parentAmountDisplay = parentBreakdown.rentacarAmount > 0
          ? '¥${_yenFormat.format(parentBreakdown.rentacarAmount)}'
          : _formatPaymentAmount(parentTruckOrder.capsule.price);
      parentTotalDisplay = parentBreakdown.totalIncludingRelated > 0
          ? '¥${_yenFormat.format(parentBreakdown.totalIncludingRelated)}'
          : parentAmountDisplay;
    } else {
      parentAmountDisplay = '未連携';
      parentTotalDisplay = '未連携';
    }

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
                          isPaid ? '領収金額' : '請求金額',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: Colors.indigo.shade800,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          amountDisplay,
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
                          '連携トラック（単体 / 合計）',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: Colors.teal.shade800,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          parentTruckOrder != null &&
                                  parentTotalDisplay != parentAmountDisplay
                              ? '$parentAmountDisplay (計 $parentTotalDisplay)'
                              : parentAmountDisplay,
                          style: TextStyle(
                            fontSize: 17,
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

  /// 請求書・領収書カプセルに紐づく領収書・証憑情報カードを構築する。
  ///
  /// - [context]: ビルドコンテキスト。
  /// - [order]: 対象の請求書・領収書カプセル。
  /// - [rawData]: Firestore から取得した生データマップ。
  /// 戻り値: 領収書・証憑カードを表示する [Card] ウィジェット。
  Widget _buildInvoiceReceiptCard(
    BuildContext context,
    model.OrderCapsule order,
    Map<String, dynamic> rawData,
  ) {
    final targetOrderId = order.id.isNotEmpty ? order.id : widget.id;
    final receiptUrl = (rawData['receiptUrl']?.toString().trim() ?? '').isNotEmpty
        ? rawData['receiptUrl'].toString().trim()
        : (rawData['imageUrl']?.toString().trim() ?? '');
    final receiptDate =
        (rawData['receiptDate']?.toString().trim() ?? '').isNotEmpty
            ? rawData['receiptDate'].toString().trim()
            : ((rawData['invoiceDate']?.toString().trim() ?? '').isNotEmpty
                ? rawData['invoiceDate'].toString().trim()
                : order.date);
    final receiptIssuer =
        (rawData['receiptIssuer']?.toString().trim() ?? '').isNotEmpty
            ? rawData['receiptIssuer'].toString().trim()
            : (rawData['myCompany']?.toString().trim() ?? '');
    final receiptAmount = _parseAmount(rawData['receiptAmount']) ??
        _parseAmount(rawData['totalAmount']) ??
        _parseAmount(order.price);
    final receiptImageBytes =
        _decodeInlineImage(rawData['receiptImageBase64']) ??
            _decodeInlineImage(rawData['invoiceImageBase64']);
    final hasReceipt = FirestoreService.hasReceiptData(rawData) ||
        receiptUrl.isNotEmpty ||
        receiptImageBytes != null;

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
                    '領収書・証憑',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                  ),
                ),
                TextButton.icon(
                  onPressed: () async {
                    final result = await context.push<String>(
                        '/upload?editId=$targetOrderId&state=paid');
                    if (result != null && mounted) {
                      _reload();
                    }
                  },
                  icon: const Icon(Icons.add_a_photo, size: 18),
                  label: Text(hasReceipt ? '領収書を更新' : '領収書を登録'),
                ),
                if (hasReceipt)
                  IconButton(
                    onPressed: () =>
                        _confirmAndClearReceipt(targetOrderId, isInvoice: true),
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
                  'この領収書・請求書カプセルにはまだ画像・証憑が登録されていません。',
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

  /// トラック予約に紐づくレンタカー領収書・請求書カードを構築する。
  ///
  /// - [context]: ビルドコンテキスト。
  /// - [truckRecord]: 対象のトラック予約レコード。
  /// - [rawData]: Firestore から取得した生データマップ。
  /// - [breakdown]: レンタカー領収書情報を含む [TruckCostBreakdown]。
  /// 戻り値: トラック領収書カードを表示する [Card] ウィジェット。
  Widget _buildTruckReceiptCard(
    BuildContext context,
    OrderRecord truckRecord,
    Map<String, dynamic> rawData,
    TruckCostBreakdown breakdown,
  ) {
    final order = truckRecord.capsule;
    final targetOrderId = order.id.isNotEmpty ? order.id : widget.id;
    final rentacarInvoices = breakdown.rentacarInvoices;
    final firstRentacar =
        rentacarInvoices.isNotEmpty ? rentacarInvoices.first : null;
    final legacyHasReceipt = FirestoreService.hasReceiptData(rawData);
    final hasReceipt = firstRentacar != null || legacyHasReceipt;

    final String receiptUrl;
    final String pdfUrl;
    final String receiptDate;
    final String receiptIssuer;
    final int? receiptAmount;
    final Uint8List? receiptImageBytes;

    if (firstRentacar != null) {
      final r = firstRentacar.raw;
      receiptUrl = (r['receiptUrl']?.toString().trim() ?? '').isNotEmpty
          ? r['receiptUrl'].toString().trim()
          : (r['imageUrl']?.toString().trim() ?? '');
      pdfUrl = r['pdfUrl']?.toString().trim() ?? '';
      receiptDate = (r['receiptDate']?.toString().trim() ?? '').isNotEmpty
          ? r['receiptDate'].toString().trim()
          : ((r['invoiceDate']?.toString().trim() ?? '').isNotEmpty
              ? r['invoiceDate'].toString().trim()
              : firstRentacar.capsule.date);
      receiptIssuer = (r['receiptIssuer']?.toString().trim() ?? '').isNotEmpty
          ? r['receiptIssuer'].toString().trim()
          : (r['myCompany']?.toString().trim() ?? '');
      receiptAmount = extractOrderAmount(firstRentacar);
      receiptImageBytes = _decodeInlineImage(r['receiptImageBase64']) ??
          _decodeInlineImage(r['invoiceImageBase64']);
    } else {
      receiptUrl = (rawData['receiptUrl']?.toString().trim() ?? '').isNotEmpty
          ? rawData['receiptUrl'].toString().trim()
          : (rawData['imageUrl']?.toString().trim() ?? '');
      pdfUrl = rawData['pdfUrl']?.toString().trim() ?? '';
      receiptDate = rawData['receiptDate']?.toString() ?? '';
      receiptIssuer = rawData['receiptIssuer']?.toString() ?? '';
      receiptAmount = _parseAmount(rawData['receiptAmount']);
      receiptImageBytes = _decodeInlineImage(rawData['receiptImageBase64']);
    }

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
                    'トラック領収書・請求書 (invoices)',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                  ),
                ),
                TextButton.icon(
                  onPressed: () async {
                    final route = firstRentacar != null
                        ? '/upload?editId=${firstRentacar.id}&category=rentacar'
                        : '/upload?orderId=$targetOrderId&category=rentacar&state=paid';
                    final result = await context.push<String>(route);
                    if (result != null && mounted) {
                      _reload();
                    }
                  },
                  icon: const Icon(Icons.add_a_photo, size: 18),
                  label: Text(hasReceipt ? '領収書を更新' : '領収書を登録'),
                ),
                if (hasReceipt)
                  IconButton(
                    onPressed: () => _confirmAndClearReceipt(
                      targetOrderId,
                      rentacarInvoiceId: firstRentacar?.id,
                    ),
                    icon: const Icon(Icons.delete_outline, color: Colors.red),
                    tooltip: '領収書を削除',
                  ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.only(bottom: 4.0),
              child: Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  if (hasReceipt)
                    OutlinedButton.icon(
                      onPressed: () => _showMoveReceiptToOrderDialog(
                        order,
                        rawData,
                        rentacarInvoice: firstRentacar,
                      ),
                      icon: const Icon(Icons.swap_horiz, size: 18),
                      label: const Text('別の予約へ移動'),
                    )
                  else
                    OutlinedButton.icon(
                      onPressed: () => _showPullReceiptFromOrderDialog(order),
                      icon: const Icon(Icons.link, size: 18),
                      label: const Text('別予約の領収書を連携'),
                    ),
                  if (firstRentacar != null)
                    OutlinedButton.icon(
                      onPressed: () =>
                          context.push('/order/${firstRentacar.id}'),
                      icon: const Icon(Icons.open_in_new, size: 18),
                      label: const Text('領収書詳細を開く'),
                    ),
                ],
              ),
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
              if (receiptAmount != null && receiptAmount > 0)
                _buildListTile(
                  Icons.receipt,
                  '領収金額',
                  '¥${_yenFormat.format(receiptAmount)}',
                ),
              if (receiptIssuer.isNotEmpty)
                _buildListTile(Icons.store, '発行元', receiptIssuer),
              if (rentacarInvoices.length > 1)
                ...rentacarInvoices.skip(1).map((extra) {
                  final amt = extractOrderAmount(extra);
                  return ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.receipt_long, color: Colors.indigo),
                    title: Text(extra.capsule.objectName.isNotEmpty
                        ? extra.capsule.objectName
                        : extra.id),
                    subtitle: Text(
                        '${extra.capsule.date} | ¥${_yenFormat.format(amt)}'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => context.push('/order/${extra.id}'),
                  );
                }),
              if (receiptUrl.isNotEmpty || pdfUrl.isNotEmpty) ...[
                const SizedBox(height: 8),
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  children: [
                    if (receiptUrl.isNotEmpty)
                      ElevatedButton.icon(
                        onPressed: () => _launchUrl(receiptUrl),
                        icon: const Icon(Icons.open_in_new),
                        label: const Text('画像・領収書を閲覧'),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.indigo,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(
                              horizontal: 16, vertical: 12),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                        ),
                      ),
                    if (pdfUrl.isNotEmpty)
                      ElevatedButton.icon(
                        onPressed: () => _launchUrl(pdfUrl),
                        icon: const Icon(Icons.picture_as_pdf),
                        label: const Text('PDFを閲覧'),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.teal,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(
                              horizontal: 16, vertical: 12),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }

  /// トラック予約に紐づくその他の関連請求書一覧カードを構築する。
  ///
  /// - [context]: ビルドコンテキスト。
  /// - [order]: 対象のトラック予約カプセル。
  /// - [relatedInvoices]: 関連する請求書レコードの一覧。
  /// 戻り値: 関連請求書一覧を表示する [Card] ウィジェット。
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
            Wrap(
              spacing: 8,
              runSpacing: 4,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                const Text(
                  '関連する請求書',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                ),
                Wrap(
                  spacing: 4,
                  children: [
                    TextButton.icon(
                      onPressed: () async {
                        final dateParam = Uri.encodeComponent(order.date);
                        final result = await context.push(
                          '/usage-history-upload?orderId=$targetOrderId&date=$dateParam',
                        );
                        if (result != null && mounted) {
                          _reload();
                        }
                      },
                      icon: const Icon(Icons.content_cut_rounded, size: 18),
                      label: const Text('履歴を分割'),
                    ),
                    TextButton.icon(
                      onPressed: () async {
                        final result =
                            await context.push('/upload?orderId=$targetOrderId');
                        if (result != null && mounted) {
                          _reload();
                        }
                      },
                      icon: const Icon(Icons.add_a_photo, size: 18),
                      label: const Text('請求書を追加'),
                    ),
                  ],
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

  /// 請求書・領収書に連携されている親トラック予約の表示・変更カードを構築する。
  ///
  /// - [context]: ビルドコンテキスト。
  /// - [invoiceOrder]: 対象の請求書・領収書カプセル。
  /// - [parentTruckOrder]: 連携中の親トラック予約（未連携時は `null`）。
  /// - [parentRelatedInvoices]: 親トラック予約に紐づく関連請求書一覧。
  /// 戻り値: 関連トラック予約カードを表示する [Card] ウィジェット。
  Widget _buildParentTruckOrderCard(
    BuildContext context,
    model.OrderCapsule invoiceOrder,
    OrderRecord? parentTruckOrder,
    List<OrderRecord> parentRelatedInvoices,
  ) {
    final currentParentId = parentTruckOrder?.id ?? invoiceOrder.parentOrderId;
    final parentBreakdown = parentTruckOrder != null
        ? calculateTruckCostBreakdown(parentTruckOrder, parentRelatedInvoices)
        : null;
    final parentPriceDisplay = parentBreakdown != null &&
            parentBreakdown.rentacarAmount > 0
        ? '¥${_yenFormat.format(parentBreakdown.rentacarAmount)}'
        : (parentTruckOrder != null
            ? _formatPaymentAmount(parentTruckOrder.capsule.price)
            : '未設定');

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
                  '\nレンタカー金額: $parentPriceDisplay'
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

  /// 履歴エントリのタイムスタンプ文字列をローカル時刻の `yyyy-MM-dd HH:mm` 形式に整形する。
  ///
  /// - [raw]: 生の日時文字列（ISO 8601 等）。
  /// 戻り値: 整形済みの日時文字列。空文字の場合は `'-'`、パース不可時は元の文字列を返す。
  String _formatHistoryTimestamp(String raw) {
    if (raw.isEmpty) return '-';
    final dt = DateTime.tryParse(raw);
    if (dt == null) return raw;
    return DateFormat('yyyy-MM-dd HH:mm').format(dt.toLocal());
  }

  /// ステータス名文字列を対応する日本語ラベルに変換する。
  ///
  /// - [stateName]: [model.State] の列挙名文字列。
  /// 戻り値: 日本語のステータスラベル。一致しない場合は元の文字列、空または `null` の場合は空文字。
  String _formatStateLabel(String? stateName) {
    if (stateName == null || stateName.isEmpty) return '';
    for (final s in model.State.values) {
      if (s.name == stateName) {
        return model.StateJp[s] ?? s.name;
      }
    }
    return stateName;
  }

  /// オーダーの更新履歴を折りたたみ可能なリストで表示するカードを構築する。
  ///
  /// - [history]: 更新履歴エントリのマップ一覧。
  /// 戻り値: 更新履歴カードを表示する [Card] ウィジェット。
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

  /// アイコン・ラベル・値を1行で表示する基本情報用の行ウィジェットを構築する。
  ///
  /// - [icon]: 先頭に表示するアイコン。
  /// - [label]: 項目名ラベル。
  /// - [value]: 表示する値（空文字の場合は `'-'` を表示）。
  /// 戻り値: 整形された行 [Widget]。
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

  /// 生データのキーと値を1行で表示するウィジェットを構築する（URL 値はタップで起動可能）。
  ///
  /// - [label]: フィールド名。
  /// - [value]: フィールド値の文字列表現。
  /// 戻り値: キーと値を表示する行 [Widget]。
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


class _VehicleSilhouettePainter extends CustomPainter {
  final _VehicleCategory category;
  final bool hasPowerGate;
  final bool isLongBody;

  /// 車両シルエット描画用の [_VehicleSilhouettePainter] を生成する。
  ///
  /// - [category]: 描画する車両のカテゴリ。
  /// - [hasPowerGate]: パワーゲート（昇降プラットフォーム・油圧アーム）を描画する場合は `true`。
  /// - [isLongBody]: ロングボディ仕様で描画する場合は `true`。
  const _VehicleSilhouettePainter({
    required this.category,
    this.hasPowerGate = false,
    this.isLongBody = false,
  });

  /// バナー領域の右側に車両カテゴリのシルエット（必要に応じてパワーゲート含む）を描画する。
  ///
  /// - [canvas]: 描画先キャンバス。
  /// - [size]: 描画領域のサイズ。
  @override
  void paint(Canvas canvas, Size size) {
    final fillPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.18)
      ..style = PaintingStyle.fill;
    final accentPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.30)
      ..style = PaintingStyle.fill;
    final pgPaint = Paint()
      ..color = Colors.tealAccent.withValues(alpha: 0.85)
      ..strokeWidth = 3.5
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;

    // バナー右側に車両全体が余裕を持って収まるよう配置
    final double pgMargin = hasPowerGate ? 24.0 : 8.0;
    final double baseRight = size.width - pgMargin;
    final double baseBottom = size.height - 10;
    final double truckW = isLongBody
        ? (size.width * 0.52).clamp(130.0, 235.0)
        : (size.width * 0.45).clamp(115.0, 200.0);
    final double left = baseRight - truckW;
    final double wheelR = truckW * 0.08;
    final double chassisY = baseBottom - wheelR * 1.15;

    if (category == _VehicleCategory.van) {
      // バンタイプ（一体型ボディ）
      final bodyTop = chassisY - truckW * 0.35;
      final vanPath = Path()
        ..moveTo(left, chassisY)
        ..lineTo(left, bodyTop + 10)
        ..quadraticBezierTo(left, bodyTop, left + 10, bodyTop)
        ..lineTo(left + truckW * 0.72, bodyTop)
        ..lineTo(left + truckW * 0.94, bodyTop + truckW * 0.16)
        ..lineTo(left + truckW, bodyTop + truckW * 0.19)
        ..lineTo(left + truckW, chassisY)
        ..close();
      canvas.drawPath(vanPath, fillPaint);

      final windowRect = RRect.fromRectAndRadius(
        Rect.fromLTWH(
          left + truckW * 0.68,
          bodyTop + truckW * 0.05,
          truckW * 0.22,
          truckW * 0.11,
        ),
        const Radius.circular(3),
      );
      canvas.drawRRect(windowRect, accentPaint);
    } else {
      // キャブ（運転席）
      final cabLeft = left + truckW * 0.70;
      final cabTop = chassisY - truckW * 0.33;
      final cabPath = Path()
        ..moveTo(cabLeft, chassisY)
        ..lineTo(cabLeft, cabTop + 6)
        ..quadraticBezierTo(cabLeft, cabTop, cabLeft + 6, cabTop)
        ..lineTo(cabLeft + truckW * 0.19, cabTop)
        ..lineTo(baseRight, cabTop + truckW * 0.15)
        ..lineTo(baseRight, chassisY)
        ..close();
      canvas.drawPath(cabPath, fillPaint);

      // キャブ窓
      final cabWin = RRect.fromRectAndRadius(
        Rect.fromLTWH(
          cabLeft + truckW * 0.04,
          cabTop + truckW * 0.05,
          truckW * 0.14,
          truckW * 0.10,
        ),
        const Radius.circular(2),
      );
      canvas.drawRRect(cabWin, accentPaint);

      if (category == _VehicleCategory.flatbed) {
        // 平トラック（低いアオリ荷台）
        final bedRect = RRect.fromRectAndRadius(
          Rect.fromLTWH(
            left,
            chassisY - truckW * 0.13,
            truckW * 0.67,
            truckW * 0.13,
          ),
          const Radius.circular(3),
        );
        canvas.drawRRect(bedRect, accentPaint);
      } else {
        // アルミトラック / 標準トラック（箱型荷台）
        final boxHeight = category == _VehicleCategory.aluminum
            ? truckW * 0.42
            : truckW * 0.36;
        final boxRect = RRect.fromRectAndRadius(
          Rect.fromLTWH(
            left,
            chassisY - boxHeight,
            truckW * 0.67,
            boxHeight,
          ),
          const Radius.circular(4),
        );
        canvas.drawRRect(boxRect, accentPaint);

        // PG（パワーゲート）付の場合は荷台後端に昇降プラットフォーム＋油圧アームを描画
        if (hasPowerGate) {
          final double pgTopY = chassisY - boxHeight * 0.45;
          final double pgBottomY = chassisY + 4;
          // 昇降ゲート板（後端から少し開いた状態）
          canvas.drawLine(
            Offset(left - 4, pgTopY),
            Offset(left - 16, pgBottomY),
            pgPaint,
          );
          // プラットフォーム先端
          canvas.drawLine(
            Offset(left - 16, pgBottomY),
            Offset(left - 2, pgBottomY),
            pgPaint,
          );
          // 油圧アーム
          canvas.drawLine(
            Offset(left + 4, chassisY - 4),
            Offset(left - 10, (pgTopY + pgBottomY) / 2),
            pgPaint,
          );
        }
      }
    }

    // 車輪（前後）
    canvas.drawCircle(
      Offset(left + truckW * 0.22, chassisY + wheelR * 0.15),
      wheelR,
      accentPaint,
    );
    canvas.drawCircle(
      Offset(left + truckW * 0.82, chassisY + wheelR * 0.15),
      wheelR,
      accentPaint,
    );
  }

  /// カテゴリや装備フラグが変化した場合にのみ再描画が必要か判定する。
  ///
  /// - [oldDelegate]: 前回の [_VehicleSilhouettePainter] インスタンス。
  /// 戻り値: 再描画が必要な場合は `true`、不要な場合は `false`。
  @override
  bool shouldRepaint(covariant _VehicleSilhouettePainter oldDelegate) =>
      oldDelegate.category != category ||
      oldDelegate.hasPowerGate != hasPowerGate ||
      oldDelegate.isLongBody != isLongBody;
}
