import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';
import 'package:cross_file/cross_file.dart';
import 'package:shared/capsules.dart';
class PassbookEntry {
  String date;
  int amount;
  String type; // 'deposit' or 'withdrawal'
  String description;

  PassbookEntry({
    required this.date,
    required this.amount,
    this.type = 'deposit',
    this.description = '',
  });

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

  static int _normalizeIntValue(dynamic raw) {
    if (raw is num) return raw.toInt();
    if (raw is String) {
      final cleaned = raw.replaceAll(RegExp(r'[^0-9\-]'), '');
      return int.tryParse(cleaned) ?? 0;
    }
    return 0;
  }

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

  const PassbookMatchSuggestion({
    required this.entryIndex,
    required this.orderId,
    required this.confidence,
    required this.confidenceScore,
    required this.reason,
  });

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
          if ((response.statusCode == 503 || response.statusCode == 504) &&
              i + 1 < _models.length) {
            print(
                "Gemini API ($modelName) returned ${response.statusCode}; retrying with ${_models[i + 1]}...");
            await Future.delayed(Duration(seconds: i + 1));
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

  Future<InvoiceCapsule?> extractInvoiceData(XFile imageFile) async {
    final imageBytes = await imageFile.readAsBytes();
    final imageBase64 = base64Encode(imageBytes);

    final requestBody = {
      "contents": [
        {
          "parts": [
            {
              "text":
                  "このレシート、領収書、または請求書のスクリーンショットから、日付(invoiceDate)、合計金額(totalAmount)、発行会社/店舗名(myCompany)、宛先/クライアント名(clientName)、請求書番号(invoiceNumber)を抽出してください。日付はYYYY-MM-DD形式、金額はカンマや通貨記号なしの整数値（不明な場合は0）、不明な文字列項目は空文字\"\"にしてください。結果を以下のJSON形式で返してください。JSON以外のテキストは含めないでください。\n\n```json\n{\n  \"invoiceDate\": \"YYYY-MM-DD\",\n  \"totalAmount\": 0,\n  \"myCompany\": \"発行会社\",\n  \"clientName\": \"\",\n  \"invoiceNumber\": \"\"\n}\n```"
            },
            {
              "inline_data": {
                "mime_type": _getMimeType(imageFile.name),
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

    jsonMap['totalAmount'] = _normalizeTotalAmount(jsonMap['totalAmount']);
    return InvoiceCapsule.fromJson(jsonMap);
  }

  /// 通帳の写真・スクリーンショットから取引明細をすべて抽出する
  Future<List<PassbookEntry>?> extractPassbookEntries(XFile imageFile) async {
    final imageBytes = await imageFile.readAsBytes();
    final imageBase64 = base64Encode(imageBytes);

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
                "mime_type": _getMimeType(imageFile.name),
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

  /// 通帳明細と未払い注文リストを AI で 1対1 照合する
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
