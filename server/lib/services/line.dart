import 'dart:io';
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:shared/capsules.dart';
import 'package:truck_manager/services/asset_loader.dart';
import 'package:truck_manager/services/notify.dart';

class LineNotifyService {
  /// State ごとに送信先 LINE ターゲットIDの環境変数キーを対応付けるディクショナリー
  static const Map<State, String> stateTargetEnvKeys = {
    State.reserved: 'LINE_TARGET_RESERVE_ID',
    State.outset: 'LINE_TARGET_USER_ID',
    State.unpaid: 'LINE_TARGET_USER_ID',
    State.paid: 'LINE_TARGET_USER_ID',
  };

  /// State ごとのデフォルト altText ディクショナリー
  static const Map<State, String> defaultAltTexts = {
    State.reserved: 'レンタカー予約のお知らせ',
    State.outset: '出発のお知らせ',
    State.unpaid: '振り込み依頼',
    State.paid: 'お支払い完了のお知らせ',
  };

  final String channelAccessToken;
  final Map<State, String> stateTargetMap;
  final String baseUrl;

  LineNotifyService._(
    this.channelAccessToken, {
    Map<State, String>? stateTargetMap,
    this.baseUrl = '',
  }) : stateTargetMap = stateTargetMap ?? {};

  static Future<LineNotifyService> create({
    Map<State, String>? stateTargetMap,
    String? baseUrl,
  }) async {
    final String channelAccessTokenTmp =
        await AssetLoader.readAsset('LINE_NOTIFY_TOKEN');
    final String targetUserIdDefault = await AssetLoader.readAsset('LINE_TARGET_USER_ID');

    final Map<State, String> resolvedTargets = Map.of(stateTargetMap ?? {});
    if (stateTargetMap == null) {
      for (final entry in stateTargetEnvKeys.entries) {
        try {
          resolvedTargets[entry.key] = await AssetLoader.readAsset(entry.value);
        } catch (_) {
          resolvedTargets[entry.key] = targetUserIdDefault;
        }
      }
    }

    String resolvedBaseUrl = (baseUrl ?? '').trim();
    if (resolvedBaseUrl.isEmpty) {
      try {
        resolvedBaseUrl = await AssetLoader.readAsset('BASE_URL');
      } catch (_) {
        resolvedBaseUrl = '';
      }
    }

    return LineNotifyService._(
      channelAccessTokenTmp,
      stateTargetMap: resolvedTargets,
      baseUrl: normalizeBaseUrl(resolvedBaseUrl),
    );
  }

  /// capsule の State に応じた送信先 LINE ターゲットIDを返す
  String getTargetIdForState(State state) {
    final mapped = stateTargetMap[state];
    if (mapped != null && mapped.isNotEmpty) {
      return mapped;
    }
    return stateTargetMap[State.unpaid] ?? '';
  }

  /// 値が空またはnullの場合に半角スペースを返すヘルパー関数
  static String _safeValue(String? value) =>
      (value == null || value.isEmpty) ? ' ' : value;

  /// LINE Flex Message の backgroundColor に使用できる有効な #RRGGBB / #RRGGBBAA 形式へ正規化する
  static String normalizeBackgroundColor(
    String? value, {
    String fallback = '#27ACB2',
  }) {
    final trimmed = (value ?? '').trim();
    final withoutHash =
        trimmed.startsWith('#') ? trimmed.substring(1).trim() : trimmed;
    final hexPattern = RegExp(r'^[0-9a-fA-F]{6}([0-9a-fA-F]{2})?$');
    if (hexPattern.hasMatch(withoutHash)) {
      return '#${withoutHash.toUpperCase()}';
    }
    return fallback;
  }

  /// LINE Flex Message の width に使用できる有効なパーセンテージ（例: 0%〜100%）へ正規化する
  static String normalizePercentage(
    String? value, {
    String fallback = '0%',
  }) {
    final trimmed = (value ?? '').trim();
    final match = RegExp(r'^(\d{1,3})%$').firstMatch(trimmed);
    if (match != null) {
      final numVal = int.tryParse(match.group(1)!);
      if (numVal != null && numVal >= 0 && numVal <= 100) {
        return '$numVal%';
      }
    }
    return fallback;
  }

  /// LINE Flex Message の uri アクションに使用できる有効な URL か判定する
  static bool isValidFlexUri(String? value) {
    final trimmed = (value ?? '').trim();
    if (trimmed.isEmpty) return false;
    final uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.hasScheme) return false;
    return uri.scheme == 'http' || uri.scheme == 'https';
  }

  /// BASE_URL を正規化する（前後の空白・末尾スラッシュを除去し、有効な http/https URL のみ返す）
  static String normalizeBaseUrl(String? value) {
    final trimmed = (value ?? '').trim().replaceFirst(RegExp(r'/+$'), '');
    return isValidFlexUri(trimmed) ? trimmed : '';
  }

  /// OrderCapsule 用の詳細画面 URL を解決する。
  /// 既存の url が有効ならそれを返し、未設定・不正な場合は baseUrl と orderId から発行する。
  static String resolveOrderUrl({
    String? currentUrl,
    String? baseUrl,
    required String orderId,
  }) {
    if (isValidFlexUri(currentUrl)) {
      return currentUrl!.trim();
    }
    final trimmedId = orderId.trim();
    if (trimmedId.isEmpty) return '';
    final normalizedBase = normalizeBaseUrl(baseUrl);
    if (normalizedBase.isEmpty) return '';
    return '$normalizedBase/order/${Uri.encodeComponent(trimmedId)}';
  }

  /// 単一の OrderCapsule から LINE Flex Message のバブル JSON を構築する
  static Map<String, dynamic> buildOrderBubble(
    OrderCapsule order,
    String bubbleBaseStr, {
    String? baseUrl,
  }) {
    String replaced = bubbleBaseStr;

    order.lastUpdated ??= DateTime.now();

    String displayDate = order.date;
    try {
      DateTime created = DateTime.parse(order.date);
      displayDate = "${created.month} / ${created.day}";
    } catch (e) {
      print(e);
    }

    final percentage = normalizePercentage(
      order.percentage,
      fallback: '${order.getPercentageValue()}%',
    );
    final resolvedUrl = resolveOrderUrl(
      currentUrl: order.url,
      baseUrl: baseUrl,
      orderId: order.id,
    );
    final bgColor = normalizeBackgroundColor(order.BGColor);

    replaced = replaced.replaceAll('{{State}}', _safeValue(StateJp[order.state]));
    replaced = replaced.replaceAll('{{percentage}}', percentage);
    replaced = replaced.replaceAll('{{date}}', _safeValue(displayDate));
    replaced = replaced.replaceAll('{{price}}', _safeValue(order.price));
    replaced = replaced.replaceAll('{{Object}}', _safeValue(order.objectName));
    replaced = replaced.replaceAll(
      '{{Last}}',
      _safeValue("${order.lastUpdated!.month}/${order.lastUpdated!.day}"),
    );
    replaced = replaced.replaceAll('{{url}}', _safeValue(resolvedUrl));
    replaced = replaced.replaceAll('{{reserver}}', _safeValue(order.reserver));
    replaced = replaced.replaceAll('{{bgColor}}', bgColor);

    Map<String, dynamic> bubble = jsonDecode(replaced) as Map<String, dynamic>;

    // URLが不正（null、空文字、空白のみ、または http/https 以外）か判定
    if (!isValidFlexUri(resolvedUrl)) {
      List<dynamic> bodyContents = bubble['body']['contents'];
      bodyContents.removeWhere(
        (item) => item['type'] == 'button' || item['type'] == 'separator',
      );
    }

    return bubble;
  }

  /// 汎用的なテキストメッセージ送信メソッド（エラー通知等に使用）
  Future<String> sendTextMessage({
    required String text,
    String? to,
  }) async {
    if (channelAccessToken.isEmpty) {
      throw Exception('LINEの認証情報（環境変数）が不足しています。');
    }
    final destinationId =
        (to != null && to.isNotEmpty) ? to : getTargetIdForState(State.unpaid);
    if (destinationId.isEmpty) {
      throw Exception('LINEのターゲットユーザーIDが設定されていません。');
    }

    final body = {
      "to": destinationId,
      "messages": [
        {
          "type": "text",
          "text": text,
        }
      ]
    };

    try {
      final response = await http.post(
        Uri.parse('https://api.line.me/v2/bot/message/push'),
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $channelAccessToken',
        },
        body: jsonEncode(body),
      );

      if (response.statusCode == 200) {
        print('LINEテキスト通知が正常に送信されました。');
      } else {
        print('LINEテキスト送信エラー: ${response.statusCode} - ${response.body}');
        await GASNotifyService.notifyErrorToGas(
            "Faital Error in LineNotifyService.sendTextMessage : \n${response.statusCode}\n${response.body}");
      }
      return response.statusCode.toString();
    } catch (e, stackTrace) {
      print('LINEテキスト送信内でエラーが発生しました: $e');
      await GASNotifyService.notifyErrorToGas(
          "Faital Error in sendTextMessage: \n $e \n Stack: $stackTrace");
      return "";
    }
  }

  /// 汎用的なFlex Message送信メソッド
  Future<String> sendFlexMessage({
    required String to,
    required String altText,
    required Map<String, dynamic> contents,
  }) async {
    if (channelAccessToken.isEmpty) {
      throw Exception('LINEの認証情報（環境変数）が不足しています。');
    }

    final body = {
      "to": to,
      "messages": [
        {
          "type": "flex",
          "altText": altText,
          "contents": contents,
        }
      ]
    };

    try {
      final response = await http.post(
        Uri.parse('https://api.line.me/v2/bot/message/push'),
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $channelAccessToken',
        },
        body: jsonEncode(body),
      );

      if (response.statusCode == 200) {
        print('LINE通知が正常に送信されました。');
      } else {
        print('LINE送信エラー: ${response.statusCode} - ${response.body}');
        await GASNotifyService.notifyErrorToGas(
            "Faital Error in LineNotifyService : \n${response.statusCode}\n${response.body}");
      }
      return response.statusCode.toString();
    } catch (e, stackTrace) {
      print('LINEサービス内でエラーが発生しました: $e');
      await GASNotifyService.notifyErrorToGas(
          "Faital Error in sendFlexMessage: \n $e \n Stack: $stackTrace");
      return "";
    }
  }


  /// OrderCapsuleのリストを受け取って、LINEへカルーセル形式で送信する
  Future<String> sendOrderNotifications(
    List<OrderCapsule> orders,
    String altText, {
    String? to,
  }) async {
    final destinationId = (to != null && to.isNotEmpty) ? to : getTargetIdForState(orders.first.state);
    if (destinationId.isEmpty) {
      throw Exception('LINEのターゲットユーザーIDが設定されていません。');
    }
    if (orders.isEmpty) {
      return '';
    }

    try {
      // 1. JSONテンプレートの読み込みと「バブル部分」の抽出
      final file = File('assets/template.json');
      final templateString = await file.readAsString();
      final Map<String, dynamic> fullTemplate = jsonDecode(templateString);

      // JSONの "contents" 配列の最初の要素（バブル1個分）を文字列として抽出
      final String bubbleBaseStr = jsonEncode(fullTemplate['contents'][0]);

      // 2. 各オーダーデータをテンプレートに流し込む（マッピング）
      List<Map<String, dynamic>> carouselContents = orders
          .map((order) => buildOrderBubble(order, bubbleBaseStr, baseUrl: baseUrl))
          .toList();

      // 3. APIの制限（最大12個）を回避するため、リストを分割して送信
      const int maxBubblesPerCarousel = 10; // 安全マージンを取って10個ずつ（最大12個まで可）
      String lastStatusCode = "200";

      for (int i = 0; i < carouselContents.length; i += maxBubblesPerCarousel) {
        // 部分リスト（チャンク）の終了インデックスを計算
        final end = (i + maxBubblesPerCarousel < carouselContents.length)
            ? i + maxBubblesPerCarousel
            : carouselContents.length;
        
        final chunk = carouselContents.sublist(i, end);

        // 複数回送信される場合、altTextにページ数をつけてあげると親切です
        final int currentPage = (i ~/ maxBubblesPerCarousel) + 1;
        final int totalPages = (carouselContents.length / maxBubblesPerCarousel).ceil();
        final displayAltText = totalPages > 1 ? "$altText ($currentPage/$totalPages)" : altText;

        lastStatusCode = await sendFlexMessage(
          to: destinationId,
          altText: displayAltText,
          contents: {
            "type": "carousel",
            "contents": chunk
          },
        );
      }

      return lastStatusCode;
    } catch (e, stackTrace) {
      print('LINEサービス内でエラーが発生しました: $e');
      await GASNotifyService.notifyErrorToGas(
          "Faital Error in AppService: \n $e \n Stack: $stackTrace");
      return "";
    }
  }

  /// 未送信の OrderCapsule を State に応じた送信先ごとにまとめて LINE 送信し、
  /// 送信成功した OrderCapsule の isLineSent を true に更新して返す
  Future<List<OrderCapsule>> SendUnsentOrders(
    List<OrderCapsule> orders, {
    Map<State, String>? altTexts,
  }) async {
    final unsentOrders = orders.where((order) => !order.isLineSent).toList();
    if (unsentOrders.isEmpty) {
      return [];
    }

    // State の送信先ディクショナリーを使ってターゲットIDごとにグルーピング
    final Map<String, List<OrderCapsule>> groupedByTarget = {};
    for (final order in unsentOrders) {
      final targetId = getTargetIdForState(order.state);
      if (targetId.isEmpty) {
        print('Warning: State ${order.state} に対応する LINE ターゲットIDが設定されていません。');
        continue;
      }
      if (!groupedByTarget.containsKey(targetId) || groupedByTarget[targetId] == null) {
        groupedByTarget[targetId] = [];
      }
      groupedByTarget[targetId]!.add(order);
    }

    final List<OrderCapsule> sentOrders = [];
    const int maxCarouselSize = 12;

    for (final entry in groupedByTarget.entries) {
      final targetId = entry.key;
      final groupOrders = entry.value;

      for (var i = 0; i < groupOrders.length; i += maxCarouselSize) {
        final chunk = groupOrders.sublist(
          i,
          (i + maxCarouselSize < groupOrders.length)
              ? i + maxCarouselSize
              : groupOrders.length,
        );
        final primaryState = chunk.first.state;
        final altText = altTexts?[primaryState] ??
            defaultAltTexts[primaryState] ??
            'お知らせ';

        final statusCode = await sendOrderNotifications(
          chunk,
          altText,
          to: targetId,
        );

        if (statusCode == '200') {
          for (final order in chunk) {
            order.isLineSent = true;
          }
          sentOrders.addAll(chunk);
        }
      }
    }

    return sentOrders;
  }
}
