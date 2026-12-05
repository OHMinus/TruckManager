import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';
import 'package:cross_file/cross_file.dart';
import 'package:shared/capsules.dart';
class AiService {
  static const String _geminiApiKey = String.fromEnvironment('GEMINI_API_KEY', defaultValue: '');

  String? lastError;

  Future<InvoiceCapsule?> extractInvoiceData(XFile imageFile) async {
    lastError = null;
    if (_geminiApiKey.isEmpty) {
      lastError = "GEMINI_API_KEY が設定されていません。";
      print("Error: GEMINI_API_KEY is not set in the environment.");
      return null;
    }
    try {
      final imageBytes = await imageFile.readAsBytes();
      final imageBase64 = base64Encode(imageBytes);

      final requestBody = {
        "contents": [
          {
            "parts": [
              {
                "text": "このレシート、領収書、または請求書のスクリーンショットから、日付(invoiceDate)、合計金額(totalAmount)、発行会社/店舗名(myCompany)、宛先/クライアント名(clientName)、請求書番号(invoiceNumber)を抽出してください。日付はYYYY-MM-DD形式、金額はカンマや通貨記号なしの整数値（不明な場合は0）、不明な文字列項目は空文字\"\"にしてください。結果を以下のJSON形式で返してください。JSON以外のテキストは含めないでください。\n\n```json\n{\n  \"invoiceDate\": \"YYYY-MM-DD\",\n  \"totalAmount\": 0,\n  \"myCompany\": \"発行会社\",\n  \"clientName\": \"\",\n  \"invoiceNumber\": \"\"\n}\n```"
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

      const models = [
        'gemini-4-hydrogen',
        'gemini-3.8-flash',
        'gemini-3.5-flash-lite',
      ];
      http.Response? response;

      for (var i = 0; i < models.length; i++) {
        final modelName = models[i];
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
              i + 1 < models.length) {
            print(
                "Gemini API ($modelName) returned ${response.statusCode}; retrying with ${models[i + 1]}...");
            await Future.delayed(Duration(seconds: i + 1));
            continue;
          }
          break;
        } on TimeoutException {
          if (i + 1 < models.length) {
            print(
                "Gemini API ($modelName) timed out; retrying with ${models[i + 1]}...");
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
            responseBody['candidates'][0]['content']['parts'][0]['text'];

        // Clean up the text in case Gemini wraps it in markdown despite responseMimeType
        String jsonText = extractedText;
        final regex = RegExp(r'\{[\s\S]*\}');
        final match = regex.firstMatch(jsonText);
        if (match != null) {
          jsonText = match.group(0)!;
        }

        final Map<String, dynamic> jsonMap = jsonDecode(jsonText);
        jsonMap['totalAmount'] = _normalizeTotalAmount(jsonMap['totalAmount']);
        return InvoiceCapsule.fromJson(jsonMap);
      } else {
        if (response.statusCode == 503) {
          lastError = "Gemini API が一時的に混雑しています (503)。少し待ってから再試行してください。";
        } else if (response.statusCode == 504) {
          lastError = "Gemini API がタイムアウトしました (504)。しばらくしてから再試行してください。";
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
