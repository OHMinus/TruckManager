import 'dart:async';
import 'dart:convert';
import 'package:googleapis/firestore/v1.dart';
import 'package:googleapis/gmail/v1.dart' as gmail;
import 'package:http/http.dart' as http;
import 'package:shared/capsules.dart';
import 'package:truck_manager/services/asset_loader.dart';
import 'package:truck_manager/services/firestore_service.dart';
import 'package:truck_manager/services/line.dart';
import 'package:truck_manager/services/mail.dart';
import 'package:truck_manager/services/notify.dart';

class DepositRecord {
  final String institution;
  final String depositDate;
  final int amount;

  /// [DepositRecord] インスタンスを生成する。
  ///
  /// - [institution]: 入金元の金融機関・口座名。
  /// - [depositDate]: 入金日（`YYYY-MM-DD` 形式）。
  /// - [amount]: 入金額（円単位の整数）。
  const DepositRecord({
    required this.institution,
    required this.depositDate,
    required this.amount,
  });

  /// JSON マップから [DepositRecord] インスタンスを生成する。
  ///
  /// - [json]: 入金明細を表す JSON マップ。
  /// 戻り値: 日付および金額を正規化した [DepositRecord] インスタンス。
  factory DepositRecord.fromJson(Map<String, dynamic> json) {
    return DepositRecord(
      institution: json['institution']?.toString() ?? '',
      depositDate: _normalizeDate(json['depositDate']?.toString() ?? ''),
      amount: _normalizeInt(json['amount']),
    );
  }

  /// このインスタンスを JSON 形式のマップへ変換する。
  ///
  /// 戻り値: `institution`・`depositDate`・`amount` をキーに持つマップ。
  Map<String, dynamic> toJson() => {
        'institution': institution,
        'depositDate': depositDate,
        'amount': amount,
      };

  /// 任意の型の数値表現を整数へ正規化する。
  ///
  /// - [raw]: 変換対象の値（`int`・`num`・カンマや通貨記号を含む `String` など）。
  /// 戻り値: 解析された整数値。変換できない場合は `0`。
  static int _normalizeInt(dynamic raw) {
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    if (raw is String) {
      final cleaned = raw.replaceAll(RegExp(r'[^0-9\-]'), '');
      return int.tryParse(cleaned) ?? 0;
    }
    return 0;
  }

  /// 日付文字列を `YYYY-MM-DD` 形式へ正規化する。
  ///
  /// - [raw]: 正規化対象の日付文字列（ISO 形式や `YYYY年M月D日`・`YYYY/M/D` など）。
  /// 戻り値: `YYYY-MM-DD` 形式の文字列。空文字または解析不能時はトリム後の文字列。
  static String _normalizeDate(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    final iso = DateTime.tryParse(trimmed);
    if (iso != null) {
      final m = iso.month.toString().padLeft(2, '0');
      final d = iso.day.toString().padLeft(2, '0');
      return '${iso.year}-$m-$d';
    }
    final match =
        RegExp(r'(\d{4})[年/\-.](\d{1,2})[月/\-.](\d{1,2})').firstMatch(trimmed);
    if (match != null) {
      final y = match.group(1)!;
      final m = match.group(2)!.padLeft(2, '0');
      final d = match.group(3)!.padLeft(2, '0');
      return '$y-$m-$d';
    }
    return trimmed;
  }
}

class PaymentMatch {
  final int depositIndex;
  final String orderId;
  final String confidence;
  final double confidenceScore;
  final String reason;

  /// [PaymentMatch] インスタンスを生成する。
  ///
  /// - [depositIndex]: 入金明細リスト内のインデックス。
  /// - [orderId]: 対応付けられた注文または請求書の ID。
  /// - [confidence]: 照合確信度のラベル（`high` / `medium` / `low`）。
  /// - [confidenceScore]: 0.0〜1.0 の範囲で表す確信度スコア。
  /// - [reason]: AI が判定した照合理由の説明文。
  const PaymentMatch({
    required this.depositIndex,
    required this.orderId,
    required this.confidence,
    required this.confidenceScore,
    required this.reason,
  });

  /// JSON マップから [PaymentMatch] インスタンスを生成する。
  ///
  /// - [json]: 照合結果を表す JSON マップ。
  /// 戻り値: スコアを 0.0〜1.0 にクランプして構築した [PaymentMatch] インスタンス。
  factory PaymentMatch.fromJson(Map<String, dynamic> json) {
    final conf = (json['confidence']?.toString() ?? 'low').toLowerCase();
    final rawScore = json['confidenceScore'];
    double score;
    if (rawScore is num) {
      score = rawScore.toDouble().clamp(0.0, 1.0);
    } else if (rawScore is String) {
      score = (double.tryParse(rawScore) ?? _defaultScoreFor(conf))
          .clamp(0.0, 1.0);
    } else {
      score = _defaultScoreFor(conf);
    }

    return PaymentMatch(
      depositIndex: DepositRecord._normalizeInt(json['depositIndex']),
      orderId: json['orderId']?.toString() ?? '',
      confidence: conf,
      confidenceScore: score,
      reason: json['reason']?.toString() ?? '',
    );
  }

  /// 確信度ラベルに対応する既定の確信度スコアを返す。
  ///
  /// - [confidence]: 小文字化された確信度ラベル（`high` / `medium` / その他）。
  /// 戻り値: ラベルに応じたスコア（`high`: 0.9、`medium`: 0.6、その他: 0.3）。
  static double _defaultScoreFor(String confidence) {
    switch (confidence) {
      case 'high':
        return 0.9;
      case 'medium':
        return 0.6;
      default:
        return 0.3;
    }
  }
}

typedef AiJsonCaller = Future<String> Function(String prompt);

class PaymentSyncWorkflow {
  static const String matchedCollectionPath = 'payment/matched/records';
  static const String unmatchedCollectionPath = 'payment/unmatched/records';
  static const double _minConfidenceScore = 0.7;

  static const List<String> _geminiModels = [
    'gemini-4-hydrogen',
    'gemini-3.8-flash',
    'gemini-3.5-flash-lite',
  ];

  final GmailService _gmail;
  final FirestoreService _firestore;
  final LineNotifyService? _line;
  final AiJsonCaller? _aiCallerOverride;

  /// [PaymentSyncWorkflow] インスタンスを生成する。
  ///
  /// - [_gmail]: 入金お知らせメールを取得・既読化する Gmail サービス。
  /// - [_firestore]: 未払い注文の取得および照合結果の保存を行う Firestore サービス。
  /// - [line]: 未対応入金のエラー通知を送信する LINE 通知サービス（任意）。
  /// - [aiCaller]: テスト等で Gemini API 呼び出しを差し替えるためのコールバック（任意）。
  PaymentSyncWorkflow(
    this._gmail,
    this._firestore, {
    LineNotifyService? line,
    AiJsonCaller? aiCaller,
  })  : _line = line,
        _aiCallerOverride = aiCaller;

  /// 指定キーのアセット値を読み込み、読み込み失敗時はフォールバック値を返す。
  ///
  /// - [key]: 読み込むアセットまたは環境変数のキー名。
  /// - [fallback]: 取得に失敗した場合に返す既定値。
  /// 戻り値: 取得した文字列、または失敗時の [fallback]。
  Future<String> _readAssetOrDefault(String key, String fallback) async {
    try {
      return await AssetLoader.readAsset(key);
    } catch (_) {
      return fallback;
    }
  }

  /// 入金お知らせメールを取得し、AI による入金抽出および未払い注文との照合・支払済み更新を実行する。
  ///
  /// 照合に成功した注文は支払済み（`paid`）へ更新して `payment/matched/records` に記録し、
  /// 照合できなかった入金は `payment/unmatched/records` へ保存して LINE および GAS にエラー通知する。
  ///
  /// - [mailQuery]: 検索対象の Gmail クエリ。未指定時は `is:unread subject:("入金のお知らせ")` を使用する。
  Future<void> run({String? mailQuery}) async {
    print('Payment sync workflow started.');
    try {
      final ordersCollectionId =
          await AssetLoader.readAsset('FIRESTORE_COLLECTION');
      final invoicesCollectionId = await _readAssetOrDefault(
          'FIRESTORE_INVOICES_COLLECTION', 'invoices');
      final query = mailQuery ?? 'is:unread subject:("入金のお知らせ")';

      final messages = await _gmail.fetchMessageList(query);
      if (messages.isEmpty) {
        print('No new deposit notification emails to process.');
        return;
      }

      print('Found ${messages.length} deposit notification emails.');

      // 1. Firestore (invoices + orders) から未払い（state == unpaid）の OrderCapsule 一覧を取得
      final fetched = await _fetchUnpaidOrders(
        ordersCollectionId: ordersCollectionId,
        invoicesCollectionId: invoicesCollectionId,
      );
      final unpaidOrders = fetched.orders;
      final collectionByOrderId = fetched.collectionByOrderId;
      final rawByOrderId = fetched.rawByOrderId;
      print('Loaded ${unpaidOrders.length} unpaid orders for matching.');

      final Set<String> alreadyMatchedOrderIds = {};

      for (final messageMeta in messages) {
        final messageId = messageMeta.id;
        if (messageId == null) continue;

        try {
          final message = await _gmail.getMessageDetails(messageId);
          final body = _extractMessageText(message);
          if (body == null || body.trim().isEmpty) {
            print('Empty body for email $messageId. Skipping.');
            continue;
          }

          // 2. AI でメール本文から入金明細をすべて抽出
          final deposits = await extractDepositsFromEmail(body);
          if (deposits.isEmpty) {
            print('No deposits extracted from email $messageId.');
            continue;
          }
          print('Extracted ${deposits.length} deposit(s) from email $messageId.');

          final remainingCandidates = unpaidOrders
              .where((o) => !alreadyMatchedOrderIds.contains(o.id))
              .toList();

          // 3. AI で入金明細と未払い OrderCapsule を照合し、最も確信度の高いものを選ぶ
          final List<PaymentMatch> allMatches = remainingCandidates.isEmpty
              ? []
              : await matchDepositsToOrders(
                  deposits: deposits,
                  unpaidOrders: remainingCandidates,
                );

          final selectedMatches = selectHighestConfidenceMatches(
            matches: allMatches,
            depositCount: deposits.length,
            validOrderIds: remainingCandidates.map((o) => o.id).toSet(),
            excludedOrderIds: alreadyMatchedOrderIds,
          );

          final Set<int> matchedDepositIndices = {};
          int updatedCount = 0;

          for (final match in selectedMatches) {
            final deposit = deposits[match.depositIndex];
            final matchedOrder = remainingCandidates
                .firstWhere((o) => o.id == match.orderId);
            final nowIso = DateTime.now().toUtc().toIso8601String();
            final matchedDocId =
                '${messageId}_${match.depositIndex}_${match.orderId}';
            final matchedDocPath = '$matchedCollectionPath/$matchedDocId';

            final targetCollection =
                collectionByOrderId[match.orderId] ?? ordersCollectionId;
            final matchedRaw = rawByOrderId[match.orderId] ?? const {};

            // 注文を支払済みに更新（payment/matched への逆引きIDも保持）
            await _firestore.saveDocument(
              collectionId: targetCollection,
              docId: match.orderId,
              data: {
                'state': State.paid.name,
                'percentage': '100%',
                'paidAt': deposit.depositDate,
                'paidAmount': deposit.amount,
                'paidInstitution': deposit.institution,
                'paymentMatchReason': match.reason,
                'matchedPaymentId': matchedDocId,
                'matchedPaymentPath': matchedDocPath,
                'isLineSent': false,
                'lastUpdated': nowIso,
              },
            );

            // 請求書が支払済みになった場合、親トラック予約にも最終入金情報を記録する
            if (matchedOrder.isInvoice &&
                matchedOrder.parentOrderId.isNotEmpty) {
              final parentDoc = await _firestore.getDocument(
                collectionId: ordersCollectionId,
                docId: matchedOrder.parentOrderId,
              );
              if (parentDoc != null) {
                final isRentacar = (matchedRaw['invoiceCategory']
                            ?.toString()
                            .trim() ==
                        'rentacar') ||
                    (matchedRaw['myCompany']?.toString() ?? '')
                        .contains('ニッポンレンタカー');
                await _firestore.saveDocument(
                  collectionId: ordersCollectionId,
                  docId: matchedOrder.parentOrderId,
                  data: {
                    'lastPaidInvoiceId': match.orderId,
                    'lastInvoicePaidAt': deposit.depositDate,
                    if (isRentacar) ...{
                      'state': State.paid.name,
                      'percentage': '100%',
                    },
                    'lastUpdated': nowIso,
                  },
                );
              }
            }

            // payment/matched/records に記録
            await _firestore.saveDocument(
              collectionId: matchedCollectionPath,
              docId: matchedDocId,
              data: {
                'orderId': match.orderId,
                'orderCollection': targetCollection,
                'orderObjectName': matchedOrder.objectName,
                'orderDate': matchedOrder.date,
                'orderPrice': matchedOrder.price,
                'depositDate': deposit.depositDate,
                'amount': deposit.amount,
                'institution': deposit.institution,
                'confidence': match.confidence,
                'confidenceScore': match.confidenceScore.toString(),
                'reason': match.reason,
                'emailMessageId': messageId,
                'matchedAt': nowIso,
              },
            );

            alreadyMatchedOrderIds.add(match.orderId);
            matchedDepositIndices.add(match.depositIndex);
            updatedCount++;
            print(
                'Marked order ${match.orderId} as paid (¥${deposit.amount} on ${deposit.depositDate}, score=${match.confidenceScore}).');
          }

          // 4. 未対応の入金は payment/unmatched/records に保存し、エラーとして LINE に通知
          final List<Map<String, dynamic>> unmatchedEntries = [];
          for (var i = 0; i < deposits.length; i++) {
            if (matchedDepositIndices.contains(i)) continue;
            final deposit = deposits[i];

            final bestRejected = allMatches
                .where((m) => m.depositIndex == i)
                .toList()
              ..sort((a, b) => b.confidenceScore.compareTo(a.confidenceScore));

            final reason = remainingCandidates.isEmpty
                ? '未払い状態の注文が存在しないため対応付けできませんでした。'
                : (bestRejected.isNotEmpty
                    ? '確信度不足または競合のため未対応 (最高候補: ${bestRejected.first.orderId}, score=${bestRejected.first.confidenceScore}, reason=${bestRejected.first.reason})'
                    : '対応する未払い注文が見つかりませんでした。');

            await _firestore.saveDocument(
              collectionId: unmatchedCollectionPath,
              docId: '${messageId}_$i',
              data: {
                'depositDate': deposit.depositDate,
                'amount': deposit.amount,
                'institution': deposit.institution,
                'reason': reason,
                'emailMessageId': messageId,
                'status': 'unmatched',
                'createdAt': DateTime.now().toUtc().toIso8601String(),
              },
            );

            unmatchedEntries.add({
              'deposit': deposit,
              'reason': reason,
            });
          }

          if (unmatchedEntries.isNotEmpty) {
            await _notifyUnmatchedToLine(
              messageId: messageId,
              unmatchedEntries: unmatchedEntries,
            );
          }

          print(
              'Email $messageId summary: matched=$updatedCount, unmatched=${unmatchedEntries.length}.');

          if (!(await AssetLoader.isDebug())) {
            await _gmail.markAsRead(messageId);
            print('Marked deposit email $messageId as read.');
          }
        } catch (e, stackTrace) {
          print('Error processing deposit email $messageId: $e');
          print(stackTrace);
          await GASNotifyService.notifyErrorToGas(
              'Failed to process deposit email $messageId: $e');
        }
      }
    } catch (e, stackTrace) {
      print('An error occurred during the payment sync workflow: $e');
      print(stackTrace);
      await GASNotifyService.notifyErrorToGas(
          'Critical error in payment sync workflow: $e');
    }
  }

  /// 照合候補の中から確信度が高い 1 対 1 の対応を貪欲に選択する。
  ///
  /// 閾値（[_minConfidenceScore]）未満や無効・除外済み注文をフィルタしたうえでスコア降順に並べ、
  /// 同一の入金インデックスまたは同一の注文 ID が重複しないように選出する。
  ///
  /// - [matches]: AI が返却した照合候補リスト。
  /// - [depositCount]: 入金明細の総数（有効な `depositIndex` の上限判定に使用）。
  /// - [validOrderIds]: 照合対象として有効な注文 ID の集合。
  /// - [excludedOrderIds]: 既に別メール等で照合済みのため除外する注文 ID の集合。
  /// 戻り値: 1 対 1 で採用された [PaymentMatch] のリスト。
  List<PaymentMatch> selectHighestConfidenceMatches({
    required List<PaymentMatch> matches,
    required int depositCount,
    required Set<String> validOrderIds,
    Set<String> excludedOrderIds = const {},
  }) {
    final sorted = matches
        .where((m) =>
            m.depositIndex >= 0 &&
            m.depositIndex < depositCount &&
            m.orderId.isNotEmpty &&
            validOrderIds.contains(m.orderId) &&
            !excludedOrderIds.contains(m.orderId) &&
            (m.confidence == 'high' || m.confidenceScore >= _minConfidenceScore))
        .toList()
      ..sort((a, b) {
        final scoreCmp = b.confidenceScore.compareTo(a.confidenceScore);
        if (scoreCmp != 0) return scoreCmp;
        return _confidenceRank(b.confidence)
            .compareTo(_confidenceRank(a.confidence));
      });

    final usedDeposits = <int>{};
    final usedOrders = <String>{};
    final selected = <PaymentMatch>[];

    for (final m in sorted) {
      if (usedDeposits.contains(m.depositIndex) ||
          usedOrders.contains(m.orderId)) {
        continue;
      }
      usedDeposits.add(m.depositIndex);
      usedOrders.add(m.orderId);
      selected.add(m);
    }

    return selected;
  }

  /// 確信度ラベルを比較用の整数ランクへ変換する。
  ///
  /// - [confidence]: 確信度ラベル（`high` / `medium` / その他）。
  /// 戻り値: 優先度ランク（`high`: 3、`medium`: 2、その他: 1）。
  int _confidenceRank(String confidence) {
    switch (confidence) {
      case 'high':
        return 3;
      case 'medium':
        return 2;
      default:
        return 1;
    }
  }

  /// 未対応となった入金明細の一覧を整形し、LINE および GAS へエラー通知を送信する。
  ///
  /// - [messageId]: 対象となる入金お知らせメールの Gmail メッセージ ID。
  /// - [unmatchedEntries]: `deposit`（[DepositRecord]）と `reason`（[String]）を含む未対応明細マップのリスト。
  Future<void> _notifyUnmatchedToLine({
    required String messageId,
    required List<Map<String, dynamic>> unmatchedEntries,
  }) async {
    final buffer = StringBuffer()
      ..writeln('【エラー】未対応の入金が検出されました')
      ..writeln('メールID: $messageId')
      ..writeln('件数: ${unmatchedEntries.length}件');

    for (var i = 0; i < unmatchedEntries.length; i++) {
      final deposit = unmatchedEntries[i]['deposit'] as DepositRecord;
      final reason = unmatchedEntries[i]['reason'] as String;
      buffer
        ..writeln('')
        ..writeln('${i + 1}. 入金日: ${deposit.depositDate}')
        ..writeln('   金額: ¥${deposit.amount}')
        ..writeln('   金融機関: ${deposit.institution}')
        ..writeln('   理由: $reason');
    }

    final errorText = buffer.toString().trim();
    if (_line != null) {
      await _line!.sendTextMessage(text: errorText);
    } else {
      print('LineNotifyService is not configured. Unmatched alert:\n$errorText');
    }
    await GASNotifyService.notifyErrorToGas(errorText);
  }

  /// Firestore の請求書・注文の両コレクションから未払い（`unpaid`）の注文を取得する。
  ///
  /// 請求書コレクションを優先取得し、対応する未払いレンタカー請求書が既に存在するトラック予約は重複を除外する。
  ///
  /// - [ordersCollectionId]: 注文ドキュメントを格納する Firestore コレクション ID。
  /// - [invoicesCollectionId]: 請求書ドキュメントを格納する Firestore コレクション ID。
  /// 戻り値: 未払い注文リスト（`orders`）、注文 ID ごとの所属コレクション（`collectionByOrderId`）、
  /// および生ドキュメントマップ（`rawByOrderId`）を含むレコード。
  Future<
      ({
        List<OrderCapsule> orders,
        Map<String, String> collectionByOrderId,
        Map<String, Map<String, dynamic>> rawByOrderId,
      })> _fetchUnpaidOrders({
    required String ordersCollectionId,
    required String invoicesCollectionId,
  }) async {
    final filter = Filter(
      fieldFilter: FieldFilter(
        field: FieldReference(fieldPath: 'state'),
        op: 'EQUAL',
        value: Value(stringValue: State.unpaid.name),
      ),
    );

    final byId = <String, OrderCapsule>{};
    final collectionByOrderId = <String, String>{};
    final rawByOrderId = <String, Map<String, dynamic>>{};
    final truckIdsWithUnpaidRentacarInvoice = <String>{};

    // 1. invoices コレクションを優先取得
    try {
      final invoiceDocs = await _firestore.queryDocuments(
        collectionId: invoicesCollectionId,
        filter: filter,
      );
      for (final doc in invoiceDocs) {
        final order = OrderCapsule.fromJson(doc);
        if (order.id.isEmpty) continue;
        order.capsuleType = 'invoice';
        byId[order.id] = order;
        collectionByOrderId[order.id] = invoicesCollectionId;
        rawByOrderId[order.id] = doc;

        final cat = doc['invoiceCategory']?.toString().trim() ?? '';
        final company = doc['myCompany']?.toString() ?? '';
        final isRentacar = cat == 'rentacar' ||
            company.contains('ニッポンレンタカー') ||
            company.contains('レンタカー');
        if (isRentacar && order.parentOrderId.trim().isNotEmpty) {
          truckIdsWithUnpaidRentacarInvoice.add(order.parentOrderId.trim());
        }
      }
    } catch (e) {
      print('Failed to query unpaid invoices from $invoicesCollectionId: $e');
    }

    // 2. orders コレクションを取得（対応する未払いレンタカー請求書が invoices に存在するトラックは重複除外）
    final orderDocs = await _firestore.queryDocuments(
      collectionId: ordersCollectionId,
      filter: filter,
    );
    for (final doc in orderDocs) {
      final order = OrderCapsule.fromJson(doc);
      if (order.id.isEmpty) continue;
      if (byId.containsKey(order.id)) continue;
      if (order.isTruckReservation &&
          truckIdsWithUnpaidRentacarInvoice.contains(order.id)) {
        continue;
      }
      final rentacarInvoiceId = doc['rentacarInvoiceId']?.toString().trim() ?? '';
      if (rentacarInvoiceId.isNotEmpty && byId.containsKey(rentacarInvoiceId)) {
        continue;
      }
      byId[order.id] = order;
      collectionByOrderId[order.id] = ordersCollectionId;
      rawByOrderId[order.id] = doc;
    }

    return (
      orders: byId.values.toList(),
      collectionByOrderId: collectionByOrderId,
      rawByOrderId: rawByOrderId,
    );
  }

  /// 入金お知らせメール本文からすべての入金明細を AI（Gemini）で抽出する。
  ///
  /// - [emailBody]: 解析対象のメール本文テキスト。
  /// 戻り値: 金額が 1 円以上の [DepositRecord] リスト。
  /// 例外: Gemini API 呼び出しや JSON パースに失敗した場合に例外をスローする。
  Future<List<DepositRecord>> extractDepositsFromEmail(String emailBody) async {
    final prompt = '''
以下の入金お知らせメール本文から、すべての入金明細を抽出して JSON で返してください。
注意:
- 1通のメールに複数の入金明細が含まれる場合があります。すべて漏らさず配列に入れてください。
- 同じ日付・同じ金額の入金が複数回ある場合も、それぞれ別の要素として出力してください。
- depositDate は YYYY-MM-DD 形式にしてください。
- amount はカンマや「円」を除いた整数値にしてください。
- JSON以外のテキストは出力しないでください。

出力フォーマット:
{
  "deposits": [
    {
      "institution": "金融機関・口座名",
      "depositDate": "YYYY-MM-DD",
      "amount": 21192
    }
  ]
}

メール本文:
$emailBody
''';

    final jsonText = await _callGeminiJson(prompt);
    final decoded = jsonDecode(_extractJsonObject(jsonText));
    final rawList = (decoded is Map<String, dynamic>)
        ? (decoded['deposits'] as List<dynamic>? ?? const [])
        : const [];

    return rawList
        .whereType<Map>()
        .map((e) => DepositRecord.fromJson(Map<String, dynamic>.from(e)))
        .where((d) => d.amount > 0)
        .toList();
  }

  /// 抽出された入金明細と Firestore の未払い [OrderCapsule] を AI（Gemini）で照合する。
  ///
  /// - [deposits]: 照合対象となる入金明細リスト。
  /// - [unpaidOrders]: 照合候補となる未払い注文・請求書リスト。
  /// 戻り値: AI が判定した [PaymentMatch] のリスト。入力のいずれかが空の場合は空リストを返す。
  /// 例外: Gemini API 呼び出しや JSON パースに失敗した場合に例外をスローする。
  Future<List<PaymentMatch>> matchDepositsToOrders({
    required List<DepositRecord> deposits,
    required List<OrderCapsule> unpaidOrders,
  }) async {
    if (deposits.isEmpty || unpaidOrders.isEmpty) return [];

    final depositsJson = [
      for (var i = 0; i < deposits.length; i++)
        {
          'depositIndex': i,
          ...deposits[i].toJson(),
        },
    ];

    final ordersJson = unpaidOrders
        .map((o) => {
              'id': o.id,
              'date': o.date,
              'price': o.price,
              'objectName': o.objectName,
              'reserver': o.reserver,
              'capsuleType': o.capsuleType,
            })
        .toList();

    final prompt = '''
以下の「入金明細リスト (deposits)」と「未払い注文リスト (unpaidOrders)」を照合し、どの入金がどの未払い注文に対応するかを判定してください。

判定ルール:
- 金額 (amount と price) が一致しているか、振込手数料等によるわずかな差（数百円程度）かを考慮してください。
- 入金日 (depositDate) は、通常、請求日・利用日 (date) と同日またはそれ以降になります。
- 1つの入金 (depositIndex) ごとに最も確信度が高い対応候補を返し、confidence ("high" / "medium" / "low") と confidenceScore (0.0〜1.0の数値) を付けてください。
- 確実に一致すると判断できる場合のみ confidence を "high"（confidenceScore は 0.85〜1.0）にしてください。
- JSON以外のテキストは出力しないでください。

入金明細リスト:
${jsonEncode(depositsJson)}

未払い注文リスト:
${jsonEncode(ordersJson)}

出力フォーマット:
{
  "matches": [
    {
      "depositIndex": 0,
      "orderId": "注文ID",
      "confidence": "high",
      "confidenceScore": 0.95,
      "reason": "金額と日付が一致"
    }
  ]
}
''';

    final jsonText = await _callGeminiJson(prompt);
    final decoded = jsonDecode(_extractJsonObject(jsonText));
    final rawList = (decoded is Map<String, dynamic>)
        ? (decoded['matches'] as List<dynamic>? ?? const [])
        : const [];

    return rawList
        .whereType<Map>()
        .map((e) => PaymentMatch.fromJson(Map<String, dynamic>.from(e)))
        .where((m) => m.orderId.isNotEmpty)
        .toList();
  }

  /// Gemini API を呼び出して JSON 形式のレスポンステキストを取得する。
  ///
  /// [_aiCallerOverride] が設定されている場合はそちらを優先呼び出しする。
  /// 503/504 エラーやタイムアウト発生時は [_geminiModels] のフォールバックモデルへ順次リトライする。
  ///
  /// - [prompt]: Gemini へ送信するプロンプト文字列。
  /// 戻り値: モデルが生成した JSON 文字列。
  /// 例外: API キー未設定時、全モデルでエラーとなった場合、または最終モデルでタイムアウトした場合に [Exception] や [TimeoutException] をスローする。
  Future<String> _callGeminiJson(String prompt) async {
    if (_aiCallerOverride != null) {
      return await _aiCallerOverride!(prompt);
    }

    final apiKey = await AssetLoader.readAsset('GEMINI_API_KEY');
    if (apiKey.isEmpty) {
      throw Exception('GEMINI_API_KEY is not set.');
    }

    final requestBody = {
      'contents': [
        {
          'parts': [
            {'text': prompt}
          ]
        }
      ],
      'generationConfig': {
        'responseMimeType': 'application/json',
      },
    };

    http.Response? lastResponse;
    for (var i = 0; i < _geminiModels.length; i++) {
      final modelName = _geminiModels[i];
      final url = Uri.parse(
          'https://generativelanguage.googleapis.com/v1beta/models/$modelName:generateContent');
      try {
        final response = await http
            .post(
              url,
              headers: {
                'x-goog-api-key': apiKey,
                'Content-Type': 'application/json',
              },
              body: jsonEncode(requestBody),
            )
            .timeout(const Duration(seconds: 45));

        lastResponse = response;
        if (response.statusCode == 200) {
          final responseBody =
              jsonDecode(response.body) as Map<String, dynamic>;
          return responseBody['candidates'][0]['content']['parts'][0]['text']
              as String;
        }
        if ((response.statusCode == 503 || response.statusCode == 504) &&
            i + 1 < _geminiModels.length) {
          await Future.delayed(Duration(seconds: i + 1));
          continue;
        }
        break;
      } on TimeoutException {
        if (i + 1 < _geminiModels.length) {
          continue;
        }
        rethrow;
      }
    }

    throw Exception(
        'Gemini API error: ${lastResponse?.statusCode} - ${lastResponse?.body}');
  }

  /// 文字列から最初に見つかった JSON オブジェクト部分（`{ ... }`）を抽出する。
  ///
  /// - [raw]: マークダウン装飾などを含む可能性がある生のレスポンス文字列。
  /// 戻り値: 抽出された JSON オブジェクト文字列。一致しない場合は [raw] をそのまま返す。
  String _extractJsonObject(String raw) {
    final regex = RegExp(r'\{[\s\S]*\}');
    final match = regex.firstMatch(raw);
    return match != null ? match.group(0)! : raw;
  }

  /// Gmail メッセージから本文テキストを抽出する。
  ///
  /// まずプレーンテキスト本文の取得を試み、空の場合は再帰的にパートを走査して
  /// `text/plain` および HTML タグを除去した `text/html` の内容を結合して返す。
  ///
  /// - [message]: 本文抽出対象の Gmail メッセージ。
  /// 戻り値: 抽出された本文テキスト。本文が空の場合は `null`。
  String? _extractMessageText(gmail.Message message) {
    final plain = _gmail.getPlainTextBody(message);
    if (plain != null && plain.trim().isNotEmpty) {
      return plain;
    }

    final buffer = StringBuffer();
    void collectParts(List<gmail.MessagePart>? parts) {
      if (parts == null) return;
      for (final part in parts) {
        if (part.mimeType == 'text/plain' && part.body?.data != null) {
          try {
            buffer.writeln(utf8.decode(
                base64Url.decode(base64Url.normalize(part.body!.data!))));
          } catch (_) {}
        } else if (part.mimeType == 'text/html' && part.body?.data != null) {
          try {
            final html = utf8.decode(
                base64Url.decode(base64Url.normalize(part.body!.data!)));
            final stripped = html
                .replaceAll(RegExp(r'<[^>]*>'), ' ')
                .replaceAll(RegExp(r'\s+'), ' ')
                .trim();
            buffer.writeln(stripped);
          } catch (_) {}
        }
        if (part.parts != null) {
          collectParts(part.parts);
        }
      }
    }

    collectParts(message.payload?.parts);
    final result = buffer.toString().trim();
    return result.isEmpty ? null : result;
  }
}
