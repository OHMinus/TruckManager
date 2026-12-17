import 'dart:convert';
import 'package:googleapis/gmail/v1.dart' as gmail;
import 'package:googleapis_auth/auth_io.dart';
import 'package:truck_manager/services/asset_loader.dart';
import 'package:http/http.dart' as http;

/// Gmail API との通信を抽象化するインターフェース
abstract class GmailService {
  /// Gmail API クライアントを初期化する。
  Future<void> initialize();

  /// 検索クエリに一致するメッセージ一覧を取得する。
  ///
  /// - [query]: Gmail 検索クエリ文字列。
  /// 戻り値: 一致した [gmail.Message] のリスト。
  Future<List<gmail.Message>> fetchMessageList(String query);

  /// 指定されたメッセージ ID の詳細情報を取得する。
  ///
  /// - [id]: 取得対象の Gmail メッセージ ID。
  /// 戻り値: メッセージ詳細を含む [gmail.Message]。
  Future<gmail.Message> getMessageDetails(String id);

  /// 指定メッセージの添付ファイルデータをバイト列として取得する。
  ///
  /// - [messageId]: 対象のメッセージ ID。
  /// - [attachmentId]: 添付ファイルの ID。
  /// 戻り値: デコード済みの添付ファイルバイト列。
  Future<List<int>> fetchAttachment(String messageId, String attachmentId);

  /// 指定されたメッセージを既読（`UNREAD` ラベル除去）に更新する。
  ///
  /// - [id]: 既読にする Gmail メッセージ ID。
  Future<void> markAsRead(String id);

  /// 指定されたメッセージの元の送信元メールアドレスを推定して取得する。
  ///
  /// - [id]: 対象の Gmail メッセージ ID。
  /// 戻り値: 抽出されたメールアドレス。見つからない場合は `null`。
  Future<String?> GetOriginalSender(String id);

  /// メッセージ本体からプレーンテキスト本文を抽出して返す。
  ///
  /// - [message]: 本文抽出対象の [gmail.Message]。
  /// 戻り値: 抽出された本文テキスト。本文が存在しない場合は `null`。
  String? getPlainTextBody(gmail.Message message);
}


/// Gmail API との実際の通信を担うクラス
class GmailServiceImpl implements GmailService {
  gmail.GmailApi? _api;

  /// アセット設定から OAuth 認証情報を読み込み、Gmail API クライアントを初期化する。
  @override
  Future<void> initialize() async {
    final String clientId = await AssetLoader.readAsset("OAUTH_ID");
    final String clientSecret = await AssetLoader.readAsset("OAUTH_SECRET");
    final String refreshToken = await AssetLoader.readAsset("G_REFRESH_TOKEN");

    await init(
      clientId: clientId,
      clientSecret: clientSecret,
      refreshToken: refreshToken,
    );
  }

  /// 指定された OAuth 認証情報を用いて自動リフレッシュ対応の Gmail API クライアントを初期化する。
  ///
  /// - [clientId]: OAuth クライアント ID。
  /// - [clientSecret]: OAuth クライアントシークレット。
  /// - [refreshToken]: OAuth リフレッシュトークン。
  /// 戻り値: 生成された認証クライアントの実行時型名文字列。
  Future<String> init({
    required String clientId,
    required String clientSecret,
    required String refreshToken,
  }) async {
    final id = ClientId(clientId, clientSecret);
    final scopes = [gmail.GmailApi.gmailModifyScope];

    // 修正ポイント: AccessToken の第1引数(type)を "Bearer" に、第2引数(data)を空文字にする
    final credentials = AccessCredentials(
      AccessToken(
        'Bearer', // ← ここを "Bearer" に変更
        '', // アクセストークン自体は空でOK（後でリフレッシュされるため）
        DateTime.now().toUtc().subtract(const Duration(hours: 1)), // 期限切れの状態にする
      ),
      refreshToken,
      scopes,
    );

    final authClient = autoRefreshingClient(id, credentials, http.Client());

    _api = gmail.GmailApi(authClient);
    print(authClient.runtimeType.toString());
    return authClient.runtimeType.toString();
  }

  /// Gmail 検索クエリに一致するメッセージ一覧をページネーションで全件取得する。
  ///
  /// - [query]: Gmail 検索クエリ文字列。
  /// 戻り値: 取得した [gmail.Message] のリスト。
  /// 例外: [initialize] または [init] が未実行の場合に [StateError] をスローする。
  @override
  Future<List<gmail.Message>> fetchMessageList(String query) async {
    if (_api == null) throw StateError("GmailApi is not initialized");
    final messages = <gmail.Message>[];
    String? pageToken;
    do {
      final response = await _api!.users.messages.list(
        'me',
        q: query,
        maxResults: 100,
        pageToken: pageToken,
      );
      if (response.messages != null) {
        messages.addAll(response.messages!);
      }
      pageToken = response.nextPageToken;
    } while (pageToken != null && pageToken.isNotEmpty);
    return messages;
  }

  /// 指定されたメッセージ ID の詳細情報を Gmail API から取得する。
  ///
  /// - [id]: 取得対象の Gmail メッセージ ID。
  /// 戻り値: メッセージ詳細を含む [gmail.Message]。
  /// 例外: Gmail API が未初期化の場合に [StateError] をスローする。
  @override
  Future<gmail.Message> getMessageDetails(String id) async {
    if (_api == null) throw StateError("GmailApi is not initialized");
    return await _api!.users.messages.get('me', id);
  }

  /// 指定メッセージの添付ファイルを取得し、Base64URL デコードしたバイト列を返す。
  ///
  /// - [messageId]: 対象の Gmail メッセージ ID。
  /// - [attachmentId]: 取得対象の添付ファイル ID。
  /// 戻り値: デコード済みの添付ファイルバイト列。
  /// 例外: Gmail API が未初期化の場合に [StateError]、添付データが空の場合に [Exception] をスローする。
  @override
  Future<List<int>> fetchAttachment(
      String messageId, String attachmentId) async {
    if (_api == null) throw StateError("GmailApi is not initialized");
    final attachment = await _api!.users.messages.attachments
        .get('me', messageId, attachmentId);
    if (attachment.data == null) {
      throw Exception("Attachment data is null");
    }
    return base64Url.decode(attachment.data!);
  }

  /// 指定メッセージから `UNREAD` ラベルを除去して既読状態にする。
  ///
  /// - [id]: 既読にする Gmail メッセージ ID。
  /// 例外: Gmail API が未初期化の場合に [StateError] をスローする。
  @override
  Future<void> markAsRead(String id) async {
    if (_api == null) throw StateError("GmailApi is not initialized");
    final request = gmail.ModifyMessageRequest(removeLabelIds: ['UNREAD']);
    await _api!.users.messages.modify(request, 'me', id);
  }

  /// メッセージのヘッダー一覧から指定したヘッダー名（大文字小文字区別なし）の値を抽出する。
  ///
  /// - [message]: 対象の [gmail.Message]。
  /// - [name]: 検索するヘッダー名。
  /// 戻り値: 該当ヘッダーの値。存在しない場合は `null`。
  String? GetHeader(gmail.Message message, String name) {
    // 引用元：https://pub.dev/documentation/googleapis/latest/gmail/v1/MessagePart-class.html (公式)
    final headers = message.payload?.headers;
    if (headers == null) return null;

    final header = headers.firstWhere(
      (h) => h.name?.toLowerCase() == name.toLowerCase(),
      orElse: () => gmail.MessagePartHeader(),
    );
    return header.value;
  }

  /// メッセージの転送ヘッダーや `From` ヘッダーから送信元メールアドレスを推定して抽出する。
  ///
  /// - [id]: 対象の Gmail メッセージ ID。
  /// 戻り値: 抽出されたメールアドレス。検出できない場合は `null`。
  @override
  Future<String?> GetOriginalSender(String id) async {
    final message = await getMessageDetails(id);
    String input = "";
    // 1. X-Forwarded-For ヘッダーを確認
    final forwardedFor = GetHeader(message, 'X-Forwarded-For');
    if (forwardedFor != null) input = forwardedFor;

    // 2. 本文が 'Fwd:' の場合、Return-Path などを確認（憶測：環境により異なる）
    // 通常の From は転送した人のアドレスになっているため、
    // 転送設定による転送なら 'X-Forwarded-From' が存在する場合もあります。
    final forwardedFrom = GetHeader(message, 'X-Forwarded-From');
    if (forwardedFrom != null) input = forwardedFrom;

    // 3. 見つからない場合は通常の From を返すか、null を返す
    input = GetHeader(message, 'From') ?? input;

    // 一般的なメールアドレスの形式にマッチする正規表現
    RegExp emailRegExp = RegExp(r'[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}');
    
    // 最初のマッチを検索
    Match? match = emailRegExp.firstMatch(input);
  
    if (match != null) return match.group(0)!;
    return null;
  }

  /// メッセージペイロードからプレーンテキスト本文を抽出して返す。
  ///
  /// `text/plain` が存在しない場合は `text/html` から HTML タグを除去したテキストを返す。
  /// - [message]: 本文を抽出する [gmail.Message]。
  /// 戻り値: 抽出された本文テキスト。取得できない場合は `null`。
  @override
  String? getPlainTextBody(gmail.Message message) {
    final payload = message.payload;
    if (payload == null) return null;

    final plainBuffer = StringBuffer();
    final htmlBuffer = StringBuffer();
    _collectBodyParts(payload, plainBuffer, htmlBuffer);

    final plain = plainBuffer.toString();
    if (plain.isNotEmpty) return plain;

    final html = htmlBuffer.toString();
    if (html.isNotEmpty) {
      return html
          .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
          .replaceAll(RegExp(r'</p>|</div>|</tr>|</li>', caseSensitive: false), '\n')
          .replaceAll(RegExp(r'<[^>]+>'), '');
    }
    return null;
  }

  /// マルチパート構成の [gmail.MessagePart] を再帰的に走査し、テキスト本文と HTML 本文を各バッファへ収集する。
  ///
  /// - [part]: 走査対象のメッセージパート。
  /// - [plainBuffer]: `text/plain` 本文を追記するバッファ。
  /// - [htmlBuffer]: `text/html` 本文を追記するバッファ。
  void _collectBodyParts(
    gmail.MessagePart part,
    StringBuffer plainBuffer,
    StringBuffer htmlBuffer,
  ) {
    final mime = part.mimeType?.toLowerCase() ?? '';
    final data = part.body?.data;
    if (data != null && (mime == 'text/plain' || mime == 'text/html' || part.parts == null)) {
      try {
        final decoded = utf8.decode(base64Url.decode(base64Url.normalize(data)));
        if (mime == 'text/html') {
          htmlBuffer.write(decoded);
        } else {
          plainBuffer.write(decoded);
        }
      } catch (e) {
        print('Error decoding body: $e');
      }
    }
    if (part.parts != null) {
      for (final child in part.parts!) {
        _collectBodyParts(child, plainBuffer, htmlBuffer);
      }
    }
  }
}
