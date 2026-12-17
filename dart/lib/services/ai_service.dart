import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';
import 'package:cross_file/cross_file.dart';
import 'package:shared/capsules.dart';
class NormalizedCropRect {
  final double top;
  final double left;
  final double bottom;
  final double right;

  /// 正規化済み切り抜き矩形 [NormalizedCropRect] を生成する。
  ///
  /// - [top]: 上端の正規化座標（`0.0`〜`1.0`）。
  /// - [left]: 左端の正規化座標（`0.0`〜`1.0`）。
  /// - [bottom]: 下端の正規化座標（`0.0`〜`1.0`）。
  /// - [right]: 右端の正規化座標（`0.0`〜`1.0`）。
  const NormalizedCropRect({
    required this.top,
    required this.left,
    required this.bottom,
    required this.right,
  });

  /// 任意の値を `double` 型に変換する。
  ///
  /// - [value]: 変換元の数値または数値文字列。
  ///
  /// 戻り値: 変換に成功した `double` 値。変換できない場合は `null`。
  static double? _toDouble(dynamic value) {
    if (value is num) return value.toDouble();
    if (value is String) return double.tryParse(value.trim());
    return null;
  }

  /// バウンディングボックス配列（`[ymin, xmin, ymax, xmax]`）から [NormalizedCropRect] を生成する。
  ///
  /// 0〜1 の正規化値と 0〜1000 のスケール値の双方に対応し、上下マージンと左右端の補正を行う。
  ///
  /// - [rawBox]: 4 要素以上の座標リスト。
  ///
  /// 戻り値: 有効な矩形であれば [NormalizedCropRect]、不正または極小サイズの場合は `null`。
  static NormalizedCropRect? fromBox2d(dynamic rawBox) {
    if (rawBox is! List || rawBox.length < 4) return null;
    final parsed = <double>[];
    for (var i = 0; i < 4; i++) {
      final v = _toDouble(rawBox[i]);
      if (v == null || v.isNaN || v.isInfinite) return null;
      parsed.add(v);
    }

    final isAlreadyNormalized = parsed.every((v) => v >= 0.0 && v <= 1.0);
    final scale = isAlreadyNormalized ? 1.0 : 1000.0;

    double top = (parsed[0] / scale).clamp(0.0, 1.0);
    double left = (parsed[1] / scale).clamp(0.0, 1.0);
    double bottom = (parsed[2] / scale).clamp(0.0, 1.0);
    double right = (parsed[3] / scale).clamp(0.0, 1.0);

    if (bottom <= top + 0.02 || right <= left + 0.05) {
      return null;
    }

    top = (top - 0.006).clamp(0.0, 1.0);
    bottom = (bottom + 0.006).clamp(0.0, 1.0);

    if (left < 0.08 && right > 0.92) {
      left = 0.0;
      right = 1.0;
    }

    return NormalizedCropRect(
      top: top,
      left: left,
      bottom: bottom,
      right: right,
    );
  }
}

class UsageHistoryEntry {
  final String date;
  final int amount;
  final String company;
  final String category;
  final String detail;
  final String memo;
  final String objectName;
  final NormalizedCropRect? cropRect;

  /// 利用履歴の個別明細を表す [UsageHistoryEntry] を生成する。
  ///
  /// - [date]: 利用日（`YYYY-MM-DD` 形式）。
  /// - [amount]: 利用金額（整数値）。
  /// - [company]: 店舗または会社名。
  /// - [category]: 利用種別（給油、洗車など）。
  /// - [detail]: 明細内容。
  /// - [memo]: クーポンなどの補足メモ。
  /// - [objectName]: 表示用の件名。
  /// - [cropRect]: 元画像内におけるこの明細行の切り抜き領域。
  const UsageHistoryEntry({
    required this.date,
    required this.amount,
    this.company = '',
    this.category = '',
    this.detail = '',
    this.memo = '',
    this.objectName = '',
    this.cropRect,
  });

  /// 会社名・種別・明細からデフォルトの件名（objectName）を組み立てる。
  ///
  /// - [company]: 店舗または会社名。
  /// - [category]: 利用種別。
  /// - [detail]: 明細内容。
  ///
  /// 戻り値: 組み立てられた件名文字列。すべて空の場合は `'領収書'`。
  static String buildDefaultObjectName({
    required String company,
    required String category,
    required String detail,
  }) {
    final comp = company.trim();
    final cat = category.trim();
    final det = detail.trim();

    final baseParts = <String>[
      if (comp.isNotEmpty) comp,
      if (cat.isNotEmpty) cat,
    ];
    final base = baseParts.join(' ');
    if (base.isNotEmpty && det.isNotEmpty) {
      return '$base（$det）';
    }
    if (base.isNotEmpty) {
      return base;
    }
    if (det.isNotEmpty) {
      return det;
    }
    return '領収書';
  }

  /// 利用履歴の日付文字列を `YYYY-MM-DD` 形式へ正規化する。
  ///
  /// 年が省略された月日のみの表記には [contextYear]（未指定時は現在年）を補完する。
  ///
  /// - [raw]: パース対象の日付文字列。
  /// - [contextYear]: 年が省略されている場合に補完する西暦年。
  ///
  /// 戻り値: 正規化された日付文字列。解釈できない場合はトリム済み文字列をそのまま返す。
  static String _normalizeUsageDate(String raw, {int? contextYear}) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';

    final fullMatch =
        RegExp(r'(\d{4})[年/\-.](\d{1,2})[月/\-.](\d{1,2})').firstMatch(trimmed);
    if (fullMatch != null) {
      final y = fullMatch.group(1)!;
      final m = fullMatch.group(2)!.padLeft(2, '0');
      final d = fullMatch.group(3)!.padLeft(2, '0');
      return '$y-$m-$d';
    }

    final iso = DateTime.tryParse(trimmed);
    if (iso != null) {
      final m = iso.month.toString().padLeft(2, '0');
      final d = iso.day.toString().padLeft(2, '0');
      return '${iso.year}-$m-$d';
    }

    final monthDayMatch =
        RegExp(r'(\d{1,2})[月/\-.](\d{1,2})').firstMatch(trimmed);
    if (monthDayMatch != null) {
      final y = (contextYear ?? DateTime.now().year).toString();
      final m = monthDayMatch.group(1)!.padLeft(2, '0');
      final d = monthDayMatch.group(2)!.padLeft(2, '0');
      return '$y-$m-$d';
    }

    return trimmed;
  }

  /// JSON マップから [UsageHistoryEntry] インスタンスを生成する。
  ///
  /// - [json]: AI 応答から取得した 1 件分の明細 JSON マップ。
  /// - [contextYear]: 日付に年が含まれない場合に補完する西暦年。
  /// - [contextServiceName]: 会社名が空の場合にフォールバックとして使うサービス名。
  ///
  /// 戻り値: 正規化済みの [UsageHistoryEntry] インスタンス。
  factory UsageHistoryEntry.fromJson(
    Map<String, dynamic> json, {
    int? contextYear,
    String contextServiceName = '',
  }) {
    final rawCompany = (json['company']?.toString() ?? '').trim();
    final company =
        rawCompany.isNotEmpty ? rawCompany : contextServiceName.trim();
    final category = (json['category']?.toString() ?? '').trim();
    final detail = (json['detail']?.toString() ?? '').trim();
    final memo = (json['memo']?.toString() ?? '').trim();
    final rawObjectName = (json['objectName']?.toString() ?? '').trim();
    final objectName = rawObjectName.isNotEmpty
        ? rawObjectName
        : buildDefaultObjectName(
            company: company,
            category: category,
            detail: detail,
          );

    return UsageHistoryEntry(
      date: _normalizeUsageDate(
        json['date']?.toString() ?? '',
        contextYear: contextYear,
      ),
      amount: PassbookEntry._normalizeIntValue(json['amount']),
      company: company,
      category: category,
      detail: detail,
      memo: memo,
      objectName: objectName,
      cropRect: NormalizedCropRect.fromBox2d(json['box_2d'] ?? json['bbox']),
    );
  }
}

class UsageHistoryExtractionResult {
  final int? contextYear;
  final int? contextMonth;
  final String serviceName;
  final List<UsageHistoryEntry> entries;

  /// 利用履歴スクリーンショットの抽出結果 [UsageHistoryExtractionResult] を生成する。
  ///
  /// - [contextYear]: 画面ヘッダー等から読み取った西暦年。
  /// - [contextMonth]: 画面ヘッダー等から読み取った月。
  /// - [serviceName]: 検出されたサービスまたは店舗名。
  /// - [entries]: 抽出された個別利用明細のリスト。
  const UsageHistoryExtractionResult({
    this.contextYear,
    this.contextMonth,
    this.serviceName = '',
    this.entries = const [],
  });

  /// 任意の値から非負整数を抽出する。
  ///
  /// - [raw]: 変換対象の数値または文字列。
  ///
  /// 戻り値: パースに成功した整数値。変換できない場合は `null`。
  static int? _parseOptionalInt(dynamic raw) {
    if (raw == null) return null;
    if (raw is num) return raw.toInt();
    final cleaned = raw.toString().replaceAll(RegExp(r'[^0-9]'), '');
    if (cleaned.isEmpty) return null;
    return int.tryParse(cleaned);
  }

  /// JSON マップから [UsageHistoryExtractionResult] を生成する。
  ///
  /// 金額が 0 以下の明細は自動的に除外される。
  ///
  /// - [json]: AI 応答の JSON マップ。
  /// - [fallbackYear]: `contextYear` が取得できない場合に使用する代替の西暦年。
  ///
  /// 戻り値: 生成された [UsageHistoryExtractionResult] インスタンス。
  factory UsageHistoryExtractionResult.fromJson(
    Map<String, dynamic> json, {
    int? fallbackYear,
  }) {
    final contextYear = _parseOptionalInt(json['contextYear']) ?? fallbackYear;
    final contextMonth = _parseOptionalInt(json['contextMonth']);
    final serviceName = (json['serviceName']?.toString() ?? '').trim();
    final rawEntries = json['entries'] as List<dynamic>? ?? const [];

    final entries = rawEntries
        .whereType<Map>()
        .map((e) => UsageHistoryEntry.fromJson(
              Map<String, dynamic>.from(e),
              contextYear: contextYear,
              contextServiceName: serviceName,
            ))
        .where((e) => e.amount > 0)
        .toList();

    return UsageHistoryExtractionResult(
      contextYear: contextYear,
      contextMonth: contextMonth,
      serviceName: serviceName,
      entries: entries,
    );
  }
}

class PassbookEntry {
  String date;
  int amount;
  String type; // 'deposit' or 'withdrawal'
  String description;

  /// 通帳取引明細を表す [PassbookEntry] を生成する。
  ///
  /// - [date]: 取引日（`YYYY-MM-DD` 形式）。
  /// - [amount]: 取引金額（整数値）。
  /// - [type]: 取引種別（`'deposit'` または `'withdrawal'`）。
  /// - [description]: 摘要・振込人名義・メモ。
  PassbookEntry({
    required this.date,
    required this.amount,
    this.type = 'deposit',
    this.description = '',
  });

  /// JSON マップから [PassbookEntry] を生成する。
  ///
  /// - [json]: AI 応答から取得した 1 行分の通帳明細 JSON マップ。
  ///
  /// 戻り値: 日付・金額・種別が正規化された [PassbookEntry] インスタンス。
  factory PassbookEntry.fromJson(Map<String, dynamic> json) {
    final rawType = (json['type']?.toString() ?? 'deposit').toLowerCase();
    final normalizedType =
        (rawType.contains('withdraw') || rawType.contains('出金'))
            ? 'withdrawal'
            : 'deposit';
    return PassbookEntry(
      date: _normalizeDateString(json['date']?.toString() ?? ''),
      amount: _normalizeIntValue(json['amount']),
      type: normalizedType,
      description: json['description']?.toString() ?? '',
    );
  }

  /// 数値またはカンマ・記号付き文字列を整数値へ正規化する。
  ///
  /// - [raw]: 変換対象の値。
  ///
  /// 戻り値: 変換後の整数値。変換できない場合は `0`。
  static int _normalizeIntValue(dynamic raw) {
    if (raw is num) return raw.toInt();
    if (raw is String) {
      final cleaned = raw.replaceAll(RegExp(r'[^0-9\-]'), '');
      return int.tryParse(cleaned) ?? 0;
    }
    return 0;
  }

  /// 日付文字列を `YYYY-MM-DD` 形式に正規化する。
  ///
  /// - [raw]: パース対象の日付文字列。
  ///
  /// 戻り値: 正規化された日付文字列。解釈できない場合はトリム済み文字列をそのまま返す。
  static String _normalizeDateString(String raw) {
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

class PassbookMatchSuggestion {
  final int entryIndex;
  final String orderId;
  final String confidence;
  final double confidenceScore;
  final String reason;

  /// 通帳明細と未払い注文の照合候補 [PassbookMatchSuggestion] を生成する。
  ///
  /// - [entryIndex]: 対象となる通帳明細のインデックス。
  /// - [orderId]: 紐づけ候補となる注文 ID。
  /// - [confidence]: 確信度ラベル（`'high'` / `'medium'` / `'low'`）。
  /// - [confidenceScore]: 0.0〜1.0 の確信度スコア。
  /// - [reason]: 照合根拠の説明テキスト。
  const PassbookMatchSuggestion({
    required this.entryIndex,
    required this.orderId,
    required this.confidence,
    required this.confidenceScore,
    required this.reason,
  });

  /// JSON マップから [PassbookMatchSuggestion] を生成する。
  ///
  /// - [json]: AI 応答の照合結果 JSON マップ。
  ///
  /// 戻り値: 確信度スコアを 0.0〜1.0 にクランプした [PassbookMatchSuggestion]。
  factory PassbookMatchSuggestion.fromJson(Map<String, dynamic> json) {
    final conf = (json['confidence']?.toString() ?? 'low').toLowerCase();
    final rawScore = json['confidenceScore'];
    double score;
    if (rawScore is num) {
      score = rawScore.toDouble().clamp(0.0, 1.0);
    } else if (rawScore is String) {
      score = (double.tryParse(rawScore) ?? (conf == 'high' ? 0.9 : 0.4))
          .clamp(0.0, 1.0);
    } else {
      score = conf == 'high' ? 0.9 : (conf == 'medium' ? 0.6 : 0.3);
    }

    return PassbookMatchSuggestion(
      entryIndex: PassbookEntry._normalizeIntValue(json['entryIndex']),
      orderId: json['orderId']?.toString() ?? '',
      confidence: conf,
      confidenceScore: score,
      reason: json['reason']?.toString() ?? '',
    );
  }
}

class AiService {
  static const String _geminiApiKey =
      String.fromEnvironment('GEMINI_API_KEY', defaultValue: '');

  static const List<String> _models = [
    'gemini-4-hydrogen',
    'gemini-3.8-flash',
    'gemini-3.5-flash-lite',
  ];

  String? lastError;

  /// Gemini API を呼び出し、応答テキストから JSON オブジェクトを抽出して返す。
  ///
  /// 404 / 429 / 503 / 504 エラーやタイムアウト時は [_models] の次候補モデルへ
  /// フォールバックしながらリトライする。失敗時は [lastError] にメッセージを設定する。
  ///
  /// - [requestBody]: Gemini `generateContent` エンドポイントへ送信するリクエストボディ。
  ///
  /// 戻り値: デコードされた JSON マップ。失敗時は `null`。
  Future<Map<String, dynamic>?> _callGeminiJson(
    Map<String, dynamic> requestBody,
  ) async {
    lastError = null;
    if (_geminiApiKey.isEmpty) {
      lastError = "GEMINI_API_KEY が設定されていません。";
      print("Error: GEMINI_API_KEY is not set in the environment.");
      return null;
    }

    try {
      http.Response? response;

      for (var i = 0; i < _models.length; i++) {
        final modelName = _models[i];
        final url = Uri.parse(
            'https://generativelanguage.googleapis.com/v1beta/models/$modelName:generateContent');

        try {
          response = await http
              .post(
                url,
                headers: {
                  "x-goog-api-key": _geminiApiKey,
                  'Content-Type': 'application/json'
                },
                body: jsonEncode(requestBody),
              )
              .timeout(const Duration(seconds: 45));

          if (response.statusCode == 200) {
            break;
          }
          if ((response.statusCode == 404 ||
                  response.statusCode == 429 ||
                  response.statusCode == 503 ||
                  response.statusCode == 504) &&
              i + 1 < _models.length) {
            print(
                "Gemini API ($modelName) returned ${response.statusCode}; retrying with ${_models[i + 1]}...");
            if (response.statusCode != 404) {
              await Future.delayed(Duration(seconds: i + 1));
            }
            continue;
          }
          break;
        } on TimeoutException {
          if (i + 1 < _models.length) {
            print(
                "Gemini API ($modelName) timed out; retrying with ${_models[i + 1]}...");
            continue;
          }
          lastError = "Gemini API がタイムアウトしました。時間をおいて再試行してください。";
          return null;
        }
      }

      if (response == null) {
        lastError = "Gemini API から応答を取得できませんでした。";
        return null;
      }

      if (response.statusCode == 200) {
        final responseBody = jsonDecode(response.body);
        final extractedText =
            responseBody['candidates'][0]['content']['parts'][0]['text']
                as String;

        String jsonText = extractedText;
        final regex = RegExp(r'\{[\s\S]*\}');
        final match = regex.firstMatch(jsonText);
        if (match != null) {
          jsonText = match.group(0)!;
        }
        return jsonDecode(jsonText) as Map<String, dynamic>;
      } else {
        if (response.statusCode == 503) {
          lastError =
              "Gemini API が一時的に混雑しています (503)。少し待ってから再試行してください。";
        } else if (response.statusCode == 504) {
          lastError =
              "Gemini API がタイムアウトしました (504)。しばらくしてから再試行してください。";
        } else {
          lastError = "Gemini API エラー (${response.statusCode})";
        }
        print("Gemini API error: ${response.statusCode} - ${response.body}");
        return null;
      }
    } catch (e) {
      lastError = "AI 解析中にエラーが発生しました: $e";
      print("Error calling Gemini API: $e");
      return null;
    }
  }

  /// 請求書・領収書・レシート画像を Gemini API で解析し [InvoiceCapsule] を抽出する。
  ///
  /// - [imageFile]: 解析対象の画像ファイル。
  ///
  /// 戻り値: 抽出・正規化された [InvoiceCapsule]。解析に失敗した場合は `null`。
  Future<InvoiceCapsule?> extractInvoiceData(XFile imageFile) async {
    final imageBytes = await imageFile.readAsBytes();
    final imageBase64 = base64Encode(imageBytes);
    final mimeType = _detectImageMimeType(imageBytes, imageFile.name);

    final requestBody = {
      "contents": [
        {
          "parts": [
            {
              "text":
                  "これはトラック・レンタカー等のレシート、領収書、または請求書の画像・スクリーンショットです。以下の項目を読み取り、JSON形式で返してください。JSON以外のテキストは含めないでください。\n\n重要ルール:\n- invoiceDate: 発行日・領収日・利用日・出発日を優先し、和暦は西暦に変換して YYYY-MM-DD 形式にしてください（支払期限・印刷日は使わないでください）。不明な場合は空文字 \"\"。\n- totalAmount: 小計・税抜金額・消費税額・お預り・お釣りではなく、最終的な税込合計金額（「お支払い総合計」「ご請求金額」「領収金額」「合計」など）をカンマや通貨記号なしの整数値で返してください（不明な場合は 0）。\n- myCompany: 発行会社・店舗名（例: ニッポンレンタカー、ENEOS）。不明な場合は \"\"。\n- clientName: 宛先・クライアント名。不明な場合は \"\"。\n- invoiceNumber: 請求書番号・伝票番号。不明な場合は \"\"。\n- relatedOrderId: 予約番号・契約番号・貸渡番号。不明な場合は \"\"。\n\n```json\n{\n  \"invoiceDate\": \"YYYY-MM-DD\",\n  \"totalAmount\": 0,\n  \"myCompany\": \"\",\n  \"clientName\": \"\",\n  \"invoiceNumber\": \"\",\n  \"relatedOrderId\": \"\"\n}\n```"
            },
            {
              "inline_data": {
                "mime_type": mimeType,
                "data": imageBase64
              }
            }
          ]
        }
      ],
      "generationConfig": {
        "responseMimeType": "application/json",
      }
    };

    final jsonMap = await _callGeminiJson(requestBody);
    if (jsonMap == null) return null;

    final rawDate = _cleanStringValue(jsonMap['invoiceDate']);
    var normalizedDate = InvoiceCapsule.normalizePdfDate(rawDate);
    if (normalizedDate.isEmpty && rawDate.isNotEmpty) {
      normalizedDate = PassbookEntry._normalizeDateString(rawDate);
    }

    jsonMap['invoiceDate'] = normalizedDate;
    jsonMap['totalAmount'] = _normalizeTotalAmount(jsonMap['totalAmount']);
    jsonMap['myCompany'] = _cleanStringValue(jsonMap['myCompany']);
    jsonMap['clientName'] = _cleanStringValue(jsonMap['clientName']);
    jsonMap['invoiceNumber'] = _cleanStringValue(jsonMap['invoiceNumber']);
    jsonMap['relatedOrderId'] = _cleanStringValue(jsonMap['relatedOrderId']);
    return InvoiceCapsule.fromJson(jsonMap);
  }

  /// 利用履歴スクリーンショットから個別の利用明細と切り抜き領域 (`box_2d`) を抽出する。
  ///
  /// - [imageFile]: 解析対象の利用履歴スクリーンショット画像。
  /// - [fallbackYear]: 画面から年が読み取れない場合に使用するフォールバック年。
  ///
  /// 戻り値: 抽出結果の [UsageHistoryExtractionResult]。失敗時は `null`。
  Future<UsageHistoryExtractionResult?> extractUsageHistoryEntries(
    XFile imageFile, {
    int? fallbackYear,
  }) async {
    final imageBytes = await imageFile.readAsBytes();
    final imageBase64 = base64Encode(imageBytes);
    final mimeType = _detectImageMimeType(imageBytes, imageFile.name);

    final requestBody = {
      "contents": [
        {
          "parts": [
            {
              "text":
                  "これはアプリやWebの「利用履歴」画面（例: ENEOSアプリの給油履歴など）のスクリーンショットです。\n画面上部の年・月ヘッダー（例: 2026年 12月）から年(contextYear)・月(contextMonth)およびアプリ/店舗名(serviceName)を読み取り、下部に並んでいる個別の取引行だけを上から順にすべて抽出して、1件ずつの領収書データに分割してください。\n\n重要ルール:\n- 「ご利用額合計」「給油平均単価」「ご利用回数」などの月間サマリー・集計カードは絶対に含めず、個別の取引行のみを抽出してください。\n- 同じ日付・同じ会社名の取引が複数あっても、それぞれ別の要素としてすべて出力してください。\n- 画面最下部などで一部が途切れて見えている行も、日付と金額が確認できれば抽出してください。\n- 各行の日付(date)は、ヘッダーの年と各行の月日を組み合わせて必ず西暦 YYYY-MM-DD 形式にしてください。\n- 金額(amount)はカンマや「円」を除いた正の整数値にしてください。\n- company には店舗・会社名（例: ENEOS）、category には種別（例: 給油、洗車、その他）、detail には明細（例: 軽油 / 4.39L）、memo にはクーポンや補足（例: 5円/Lアプリ限定クーポン、なければ空文字\"\"）を入れてください。\n- box_2d には、その1件の取引行全体（種別・日付・金額・店舗名・内訳を含むブロック）をぴったり囲む正規化バウンディングボックス [ymin, xmin, ymax, xmax] を 0〜1000 の整数で必ず出力してください（上端 ymin=0、左端 xmin=0、下端 ymax=1000、右端 xmax=1000）。\n- JSON以外のテキストは出力しないでください。\n\n{\n  \"contextYear\": 2026,\n  \"contextMonth\": 12,\n  \"serviceName\": \"ENEOS\",\n  \"entries\": [\n    {\n      \"date\": \"2026-12-05\",\n      \"amount\": 663,\n      \"company\": \"ENEOS\",\n      \"category\": \"給油\",\n      \"detail\": \"軽油 / 4.39L\",\n      \"memo\": \"5円/Lアプリ限定クーポン\",\n      \"box_2d\": [595, 0, 812, 1000]\n    }\n  ]\n}"
            },
            {
              "inline_data": {
                "mime_type": mimeType,
                "data": imageBase64
              }
            }
          ]
        }
      ],
      "generationConfig": {
        "responseMimeType": "application/json",
      }
    };

    final jsonMap = await _callGeminiJson(requestBody);
    if (jsonMap == null) return null;

    return UsageHistoryExtractionResult.fromJson(
      jsonMap,
      fallbackYear: fallbackYear,
    );
  }

  /// 通帳の写真・スクリーンショットから取引明細をすべて抽出する。
  ///
  /// 金額が 0 以下の行は結果から除外される。
  ///
  /// - [imageFile]: 解析対象の通帳または入出金明細画像。
  ///
  /// 戻り値: 抽出された [PassbookEntry] のリスト。API 呼び出しに失敗した場合は `null`。
  Future<List<PassbookEntry>?> extractPassbookEntries(XFile imageFile) async {
    final imageBytes = await imageFile.readAsBytes();
    final imageBase64 = base64Encode(imageBytes);
    final mimeType = _detectImageMimeType(imageBytes, imageFile.name);

    final requestBody = {
      "contents": [
        {
          "parts": [
            {
              "text":
                  "これは日本の銀行通帳または入出金明細の撮影画像です。写っているすべての取引行から、日付(date)、金額(amount)、種別(type: 入金/お預りなら\"deposit\"、出金/お支払なら\"withdrawal\")、摘要・振込人・メモ(description)を抽出してください。\n注意:\n- 日付は西暦YYYY-MM-DD形式（通帳の和暦・令和表記は西暦に変換）にしてください。\n- 金額はカンマや記号を除いた正の整数値にしてください。\n- 同じ日付・同じ金額の行が複数ある場合も、それぞれ別の要素としてすべて出力してください。\n- JSON以外のテキストは含めないでください。\n\n{\n  \"entries\": [\n    {\n      \"date\": \"YYYY-MM-DD\",\n      \"amount\": 21192,\n      \"type\": \"deposit\",\n      \"description\": \"フリコミ タロウ\"\n    }\n  ]\n}"
            },
            {
              "inline_data": {
                "mime_type": mimeType,
                "data": imageBase64
              }
            }
          ]
        }
      ],
      "generationConfig": {
        "responseMimeType": "application/json",
      }
    };

    final jsonMap = await _callGeminiJson(requestBody);
    if (jsonMap == null) return null;

    final rawList = jsonMap['entries'] as List<dynamic>? ?? const [];
    return rawList
        .whereType<Map>()
        .map((e) => PassbookEntry.fromJson(Map<String, dynamic>.from(e)))
        .where((e) => e.amount > 0)
        .toList();
  }

  /// 通帳明細と未払い注文リストを AI で 1 対 1 照合し、対応候補を返す。
  ///
  /// - [entries]: 照合対象の通帳明細リスト。
  /// - [ordersJson]: 未払い注文情報の JSON マップリスト。
  ///
  /// 戻り値: 注文 ID が空でない [PassbookMatchSuggestion] のリスト。
  Future<List<PassbookMatchSuggestion>> matchPassbookEntriesToOrders({
    required List<PassbookEntry> entries,
    required List<Map<String, dynamic>> ordersJson,
  }) async {
    if (entries.isEmpty || ordersJson.isEmpty) return [];

    final entriesJson = [
      for (var i = 0; i < entries.length; i++)
        {
          'entryIndex': i,
          'date': entries[i].date,
          'amount': entries[i].amount,
          'type': entries[i].type,
          'description': entries[i].description,
        },
    ];

    final prompt = '''
以下の「通帳明細リスト (entries)」と「未払い注文リスト (orders)」を照合し、最も確信度の高い1対1の対応候補を返してください。
ルール:
- 金額 (amount と price) が一致、または振込手数料程度のわずかな差かを考慮してください。
- 日付 (date) は通常、請求日・予約日と同日またはそれ以降になります。
- 摘要 (description) と案件名 (objectName) や予約者 (reserver) に関連があれば考慮してください。
- 各明細 (entryIndex) に対して最も確信度の高い候補を返し、confidence ("high"/"medium"/"low") と confidenceScore (0.0〜1.0) を付けてください。
- JSON以外のテキストは出力しないでください。

通帳明細リスト:
${jsonEncode(entriesJson)}

未払い注文リスト:
${jsonEncode(ordersJson)}

{
  "matches": [
    {
      "entryIndex": 0,
      "orderId": "注文ID",
      "confidence": "high",
      "confidenceScore": 0.95,
      "reason": "金額と日付が一致"
    }
  ]
}
''';

    final requestBody = {
      "contents": [
        {
          "parts": [
            {"text": prompt}
          ]
        }
      ],
      "generationConfig": {
        "responseMimeType": "application/json",
      }
    };

    final jsonMap = await _callGeminiJson(requestBody);
    if (jsonMap == null) return [];

    final rawList = jsonMap['matches'] as List<dynamic>? ?? const [];
    return rawList
        .whereType<Map>()
        .map((e) =>
            PassbookMatchSuggestion.fromJson(Map<String, dynamic>.from(e)))
        .where((m) => m.orderId.isNotEmpty)
        .toList();
  }

  /// AI 応答の文字列値をトリムし、`'不明'` や `'null'` を空文字へ正規化する。
  ///
  /// - [raw]: 正規化対象の値。
  ///
  /// 戻り値: クリーンアップ後の文字列。無効値の場合は空文字 `''`。
  String _cleanStringValue(dynamic raw) {
    if (raw == null) return '';
    final trimmed = raw.toString().trim();
    if (trimmed.isEmpty ||
        trimmed == '不明' ||
        trimmed.toLowerCase() == 'null') {
      return '';
    }
    return trimmed;
  }

  /// 合計金額の値を整数へ正規化する。
  ///
  /// - [rawAmount]: 数値またはカンマ・記号を含む金額文字列。
  ///
  /// 戻り値: パースされた整数金額。解釈できない場合は `0`。
  int _normalizeTotalAmount(dynamic rawAmount) {
    if (rawAmount is num) {
      return rawAmount.toInt();
    }
    if (rawAmount is String) {
      final cleaned = rawAmount.replaceAll(RegExp(r'[^0-9\-]'), '');
      return int.tryParse(cleaned) ?? 0;
    }
    return 0;
  }

  /// 画像バイト列のマジックバイトから MIME タイプを判定する。
  ///
  /// バイト列から判別できない場合は [fileName] の拡張子による判定へフォールバックする。
  ///
  /// - [bytes]: 画像のバイナリデータ。
  /// - [fileName]: フォールバック判定に使用するファイル名。
  ///
  /// 戻り値: 判定された MIME タイプ文字列（例: `'image/png'`）。
  String _detectImageMimeType(Uint8List bytes, String fileName) {
    if (bytes.length >= 8 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47) {
      return 'image/png';
    }
    if (bytes.length >= 3 &&
        bytes[0] == 0xFF &&
        bytes[1] == 0xD8 &&
        bytes[2] == 0xFF) {
      return 'image/jpeg';
    }
    if (bytes.length >= 6 &&
        bytes[0] == 0x47 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46) {
      return 'image/gif';
    }
    if (bytes.length >= 12 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return 'image/webp';
    }
    if (bytes.length >= 12 &&
        bytes[4] == 0x66 &&
        bytes[5] == 0x74 &&
        bytes[6] == 0x79 &&
        bytes[7] == 0x70) {
      final brand = String.fromCharCodes(bytes.sublist(8, 12)).toLowerCase();
      if (brand == 'heic' ||
          brand == 'heix' ||
          brand == 'hevc' ||
          brand == 'hevx') {
        return 'image/heic';
      }
      if (brand == 'mif1' || brand == 'msf1' || brand == 'heif') {
        return 'image/heif';
      }
    }
    return _getMimeType(fileName);
  }

  /// ファイルパスの拡張子から画像の MIME タイプを推定する。
  ///
  /// - [path]: 判定対象のファイル名またはパス。
  ///
  /// 戻り値: 拡張子に対応する MIME タイプ。該当しない場合は `'image/jpeg'`。
  String _getMimeType(String path) {
    final lowerPath = path.toLowerCase();
    if (lowerPath.endsWith('.png')) {
      return 'image/png';
    } else if (lowerPath.endsWith('.webp')) {
      return 'image/webp';
    } else if (lowerPath.endsWith('.heic')) {
       return 'image/heic';
    } else if (lowerPath.endsWith('.heif')) {
       return 'image/heif';
    } else {
      return 'image/jpeg'; // Default assumption
    }
  }
}
