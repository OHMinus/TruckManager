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

  /// 内部用の [LineNotifyService] コンストラクタ。
  ///
  /// - [channelAccessToken]: LINE Messaging API のチャネルアクセストークン。
  /// - [stateTargetMap]: [State] ごとの送信先 LINE ターゲット ID マップ。
  /// - [baseUrl]: 注文詳細 URL 生成用の正規化済みベース URL。
  LineNotifyService._(
    this.channelAccessToken, {
    Map<State, String>? stateTargetMap,
    this.baseUrl = '',
  }) : stateTargetMap = stateTargetMap ?? {};

  /// 環境変数またはアセットから LINE 認証情報と送信先設定を読み込み、[LineNotifyService] を非同期生成する。
  ///
  /// - [stateTargetMap]: ステータス別送信先 ID を明示指定する場合のマップ（省略時は環境変数から解決）。
  /// - [baseUrl]: 注文詳細リンクのベース URL（省略時は `BASE_URL` から読み込み）。
  /// 戻り値: 初期化済みの [LineNotifyService] インスタンス。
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

  /// 指定された [state] に対応する送信先 LINE ターゲット ID を返す。
  ///
  /// 該当キーが未設定の場合は [State.unpaid] 用の ID へフォールバックする。
  /// - [state]: 対象の注文ステータス。
  /// 戻り値: 解決された LINE ターゲット ID（未設定時は空文字列）。
  String getTargetIdForState(State state) {
    final mapped = stateTargetMap[state];
    if (mapped != null && mapped.isNotEmpty) {
      return mapped;
    }
    return stateTargetMap[State.unpaid] ?? '';
  }

  /// 文字列が `null` または空の場合に LINE Flex Message 用の半角スペースを返す。
  ///
  /// - [value]: 検証対象の文字列。
  /// 戻り値: 非空であればそのままの値、空または `null` の場合は `' '`。
  static String _safeValue(String? value) =>
      (value == null || value.isEmpty) ? ' ' : value;

  /// 文字列を LINE Flex Message の `backgroundColor` に有効な `#RRGGBB` または `#RRGGBBAA` 形式へ正規化する。
  ///
  /// - [value]: 正規化対象のカラーコード文字列。
  /// - [fallback]: 不正な形式だった場合に返すフォールバック色（既定値 `'#27ACB2'`）。
  /// 戻り値: 正規化された `#` 付き大文字カラーコード、または [fallback]。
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

  /// 文字列を LINE Flex Message の `width` に有効なパーセンテージ（`0%`〜`100%`）へ正規化する。
  ///
  /// - [value]: 正規化対象のパーセンテージ文字列。
  /// - [fallback]: 不正な形式または範囲外の場合に返すフォールバック値（既定値 `'0%'`）。
  /// 戻り値: 有効なパーセンテージ文字列、または [fallback]。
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

  /// 文字列が LINE Flex Message の URI アクションに使用可能な `http` / `https` URL かを判定する。
  ///
  /// - [value]: 検証対象の URL 文字列。
  /// 戻り値: 有効な `http` または `https` URL であれば `true`、それ以外は `false`。
  static bool isValidFlexUri(String? value) {
    final trimmed = (value ?? '').trim();
    if (trimmed.isEmpty) return false;
    final uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.hasScheme) return false;
    return uri.scheme == 'http' || uri.scheme == 'https';
  }

  /// ベース URL 文字列から前後の空白と末尾のスラッシュを除去し、有効な `http` / `https` URL のみ返す。
  ///
  /// - [value]: 正規化対象のベース URL。
  /// 戻り値: 正規化済みのベース URL。無効な場合は空文字列。
  static String normalizeBaseUrl(String? value) {
    final trimmed = (value ?? '').trim().replaceFirst(RegExp(r'/+$'), '');
    return isValidFlexUri(trimmed) ? trimmed : '';
  }

  /// [OrderCapsule] 用の詳細画面 URL を解決する。
  ///
  /// [currentUrl] が有効な URL であればそのまま返し、未設定または不正な場合は
  /// [baseUrl] と [orderId] から詳細ページ URL を生成する。
  /// - [currentUrl]: 注文に設定されている現在の URL（任意）。
  /// - [baseUrl]: 詳細画面のベース URL（任意）。
  /// - [orderId]: 注文のドキュメント ID。
  /// 戻り値: 解決された URL 文字列。生成できない場合は空文字列。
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

  /// 単一の [OrderCapsule] とテンプレート文字列から LINE Flex Message のバブル JSON を構築する。
  ///
  /// テンプレート内のプレースホルダを置換し、有効な URL がない場合はボタンと区切り線を除去する。
  /// - [order]: 表示対象の注文カプセル。
  /// - [bubbleBaseStr]: バブル 1 件分の JSON テンプレート文字列。
  /// - [baseUrl]: 注文詳細 URL の補完に使用するベース URL（任意）。
  /// 戻り値: 構築されたバブルの JSON マップ。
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

  /// LINE Messaging API 経由でプレーンテキストメッセージをプッシュ送信する。
  ///
  /// - [text]: 送信するメッセージ本文。
  /// - [to]: 送信先の LINE ターゲット ID（省略時は [State.unpaid] 用のターゲット ID を使用）。
  /// 戻り値: HTTP ステータスコードの文字列表現。通信例外発生時は空文字列。
  /// 例外: チャネルアクセストークンまたは送信先 ID が空の場合に [Exception] をスローする。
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

  /// LINE Messaging API 経由で Flex Message をプッシュ送信する。
  ///
  /// - [to]: 送信先の LINE ターゲット ID。
  /// - [altText]: 通知プレビュー等に表示される代替テキスト。
  /// - [contents]: Flex Message の `contents` ペイロードマップ。
  /// 戻り値: HTTP ステータスコードの文字列表現。通信例外発生時は空文字列。
  /// 例外: チャネルアクセストークンが空の場合に [Exception] をスローする。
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


  /// [OrderCapsule] のリストをカルーセル形式の Flex Message に整形して LINE へ送信する。
  ///
  /// API 制限を回避するため 10 件ずつのチャンクに分割して送信する。
  /// - [orders]: 送信対象の注文カプセル一覧。
  /// - [altText]: 通知時の代替テキスト（複数ページ時はページ番号を付与）。
  /// - [to]: 送信先 LINE ターゲット ID（省略時は先頭要素の [State] から決定）。
  /// 戻り値: 最後のチャンク送信時の HTTP ステータスコード文字列（[orders] が空または例外時は空文字列）。
  /// 例外: 送信先ターゲット ID が空の場合に [Exception] をスローする。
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

  /// 未送信（`isLineSent == false`）の [OrderCapsule] を [State] ごとの送信先へまとめて LINE 送信する。
  ///
  /// 送信に成功（HTTP 200）した各カプセルの `isLineSent` を `true` に更新する。
  /// - [orders]: 送信候補の注文カプセル一覧。
  /// - [altTexts]: ステータスごとのカスタム代替テキストマップ（省略時は [defaultAltTexts] を使用）。
  /// 戻り値: 送信に成功した [OrderCapsule] のリスト。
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
