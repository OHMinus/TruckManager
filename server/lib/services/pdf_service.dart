import 'dart:async';
import 'dart:io';
import 'dart:convert';
import 'dart:typed_data';
import 'package:http/http.dart' as http;
import 'package:image/image.dart' as img;
import 'package:truck_manager/services/asset_loader.dart';
import 'package:shared/capsules.dart';
import 'package:truck_manager/services/download.dart';
import 'package:path/path.dart' as path;

class MechanicalOcrResult {
  final InvoiceCapsule invoice;
  final String method; // 'pdftotext' | 'tesseract' | 'none'
  final String rawText;
  final List<String> matchedAmountLines;

  /// [MechanicalOcrResult] インスタンスを生成する。
  ///
  /// - [invoice]: 機械的 OCR テキストから解析した請求書情報。
  /// - [method]: 採用された抽出方式（`'pdftotext'`・`'tesseract'`・`'none'`）。
  /// - [rawText]: 抽出された生の全文テキスト。
  /// - [matchedAmountLines]: 金額・合計に関連する抽出行のリスト。
  const MechanicalOcrResult({
    required this.invoice,
    required this.method,
    required this.rawText,
    this.matchedAmountLines = const [],
  });

  /// 解析された請求書の合計金額を返す。
  int get totalAmount => invoice.totalAmount;
}

class PdfService {
  static const List<String> _geminiModels = [
    'gemini-4-hydrogen',
    'gemini-3.8-flash',
    'gemini-3.5-flash-lite',
  ];

  /// 内部用の [PdfService] コンストラクタ。
  PdfService._();

  /// [PdfService] インスタンスを非同期生成する。
  ///
  /// 戻り値: 新しい [PdfService] インスタンス。
  static Future<PdfService> create() async {
    return PdfService._();
  }

  /// 抽出された請求書情報が不完全であり、Gemini API によるフォールバック抽出が必要かを判定する。
  ///
  /// - [invoice]: 検証対象の [InvoiceCapsule]。
  /// - [amountBorder]: 金額の最低しきい値（既定値 `0`）。
  /// 戻り値: フォールバック抽出が必要であれば `true`、不要であれば `false`。
  static bool needsGeminiFallback(
    InvoiceCapsule invoice, {
    int amountBorder = 0,
  }) {
    return invoice.totalAmount <= 0 ||
        invoice.totalAmount < amountBorder ||
        invoice.invoiceDate.trim().isEmpty ||
        invoice.isExtractionInvalid;
  }

  /// JSON の文字列フィールドを正規化し、空値・`'不明'`・`'null'` を空文字列へ変換する。
  ///
  /// - [raw]: JSON から取得した生の値。
  /// 戻り値: トリム済みの文字列、または無効値の場合は空文字列。
  static String _cleanJsonStringField(dynamic raw) {
    if (raw == null) return '';
    final trimmed = raw.toString().trim();
    if (trimmed.isEmpty ||
        trimmed == '不明' ||
        trimmed.toLowerCase() == 'null') {
      return '';
    }
    return trimmed;
  }

  /// JSON の金額フィールド（数値または文字列）から正の整数金額を解析する。
  ///
  /// - [raw]: JSON から取得した生の金額値。
  /// 戻り値: 解析された正の整数金額。無効または 0 以下の場合は `0`。
  static int _parseAmountField(dynamic raw) {
    if (raw is num) {
      final val = raw.toInt();
      return val > 0 ? val : 0;
    }
    if (raw is String) {
      final cleaned = raw.replaceAll(RegExp(r'[^0-9\-]'), '');
      if (cleaned.isEmpty) return 0;
      final val = int.tryParse(cleaned) ?? 0;
      return val > 0 ? val : 0;
    }
    return 0;
  }

  /// Gemini API が返却した JSON テキストから [InvoiceCapsule] を解析・生成する。
  ///
  /// - [rawText]: Gemini API の応答テキスト（前後に余分な文字が含まれていても `{...}` を抽出）。
  /// 戻り値: 解析に成功した [InvoiceCapsule]。JSON 形式でない場合や失敗時は `null`。
  static InvoiceCapsule? parseGeminiInvoiceJson(String rawText) {
    final trimmedRaw = rawText.trim();
    if (trimmedRaw.isEmpty) return null;

    var jsonText = trimmedRaw;
    final match = RegExp(r'\{[\s\S]*\}').firstMatch(jsonText);
    if (match != null) {
      jsonText = match.group(0)!;
    }

    try {
      final decoded = jsonDecode(jsonText);
      if (decoded is! Map) return null;
      final map = Map<String, dynamic>.from(decoded);

      final rawDate = _cleanJsonStringField(map['invoiceDate']);
      var normalizedDate = InvoiceCapsule.normalizePdfDate(rawDate);
      if (normalizedDate.isEmpty &&
          RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(rawDate)) {
        normalizedDate = rawDate;
      }

      return InvoiceCapsule(
        clientName: _cleanJsonStringField(map['clientName']),
        myCompany: _cleanJsonStringField(map['myCompany']),
        invoiceDate: normalizedDate,
        totalAmount: _parseAmountField(map['totalAmount']),
        invoiceNumber: _cleanJsonStringField(map['invoiceNumber']),
        relatedOrderId: _cleanJsonStringField(map['relatedOrderId']),
      );
    } catch (_) {
      return null;
    }
  }

  /// `pdftotext` による抽出結果と Gemini による抽出結果をマージし、より完全な [InvoiceCapsule] を返す。
  ///
  /// 各フィールドは [geminiResult] の有効値を優先し、空の場合は [pdfTextResult] で補完する。
  /// - [pdfTextResult]: `pdftotext` ベースの抽出結果。
  /// - [geminiResult]: Gemini ベースの抽出結果（`null` の場合は [pdfTextResult] をそのまま返す）。
  /// 戻り値: マージ後の [InvoiceCapsule]。
  static InvoiceCapsule mergeInvoices({
    required InvoiceCapsule pdfTextResult,
    required InvoiceCapsule? geminiResult,
  }) {
    if (geminiResult == null) {
      return pdfTextResult;
    }

    String pickStr(String preferred, String fallback) {
      final p = preferred.trim();
      return p.isNotEmpty ? p : fallback.trim();
    }

    return InvoiceCapsule(
      clientName: pickStr(geminiResult.clientName, pdfTextResult.clientName),
      myCompany: pickStr(geminiResult.myCompany, pdfTextResult.myCompany),
      invoiceDate: pickStr(geminiResult.invoiceDate, pdfTextResult.invoiceDate),
      totalAmount: geminiResult.totalAmount > 0
          ? geminiResult.totalAmount
          : pdfTextResult.totalAmount,
      invoiceNumber:
          pickStr(geminiResult.invoiceNumber, pdfTextResult.invoiceNumber),
      invoiceImgPath: pickStr(
          geminiResult.invoiceImgPath, pdfTextResult.invoiceImgPath),
      relatedOrderId:
          pickStr(geminiResult.relatedOrderId, pdfTextResult.relatedOrderId),
    );
  }

  /// PDF ファイルから請求書情報を抽出し、不完全な場合は Gemini API で補完して返す。
  ///
  /// - [sourcePdf]: 解析対象の PDF ファイル。
  /// - [amountBorder]: Gemini フォールバックを発動させる金額しきい値（既定値 `0`）。
  /// 戻り値: 抽出・マージされた [InvoiceCapsule]。
  Future<InvoiceCapsule> ExtractInvoiceCapsule(File sourcePdf,
      {int amountBorder = 0}) async {
    // 1. まず pdftotext でテキストを抽出
    print(sourcePdf.path);
    final text = await _extractTextWithPdfToText(sourcePdf);

    // 2. 抽出結果から InvoiceCapsule を生成
    InvoiceCapsule invoice = InvoiceCapsule.fromPdfText(text);

    print("price : ${invoice.totalAmount}");

    // 3. 抽出が不完全・失敗していたら、GeminiでJSON抽出を再挑戦してマージ
    if (needsGeminiFallback(invoice, amountBorder: amountBorder)) {
      print("pdftotext extraction incomplete. Retrying with Gemini...");
      final geminiInvoice = await _extractInvoiceWithGemini(sourcePdf);
      invoice = mergeInvoices(
        pdfTextResult: invoice,
        geminiResult: geminiInvoice,
      );
    }

    return invoice;
  }

  /// 抽出テキストから金額・合計・請求等に関連する重複なしの行を抽出する。
  ///
  /// - [rawText]: 検索元の全文テキスト。
  /// - [maxLines]: 返す行数の上限（既定値 `8`）。
  /// 戻り値: 金額関連キーワードに一致した行文字列のリスト。
  static List<String> extractRelevantAmountLines(
    String rawText, {
    int maxLines = 8,
  }) {
    if (rawText.trim().isEmpty || maxLines <= 0) return const [];
    final pattern = RegExp(
      r'([¥￥]|円|合計|請求|領収|精算|お支払|小計|消費税)',
    );
    final result = <String>[];
    final seen = <String>{};
    for (final rawLine in rawText.split('\n')) {
      final line = rawLine.trim().replaceAll(RegExp(r'\s+'), ' ');
      if (line.isEmpty) continue;
      if (!pattern.hasMatch(line)) continue;
      if (seen.add(line)) {
        result.add(line);
        if (result.length >= maxLines) break;
      }
    }
    return result;
  }

  /// AI を使わずに `pdftotext` および必要に応じて `pdftoppm` + `tesseract` で PDF を機械的に OCR 解析する。
  ///
  /// - [sourcePdf]: 解析対象の PDF ファイル。
  /// - [enableTesseractFallback]: `pdftotext` で金額を取得できなかった場合に Tesseract OCR へフォールバックするか。
  /// 戻り値: 解析結果と採用方式を格納した [MechanicalOcrResult]。
  Future<MechanicalOcrResult> extractInvoiceMechanical(
    File sourcePdf, {
    bool enableTesseractFallback = true,
  }) async {
    final text = await _extractTextWithPdfToText(sourcePdf);
    final pdfTextInvoice = InvoiceCapsule.fromPdfText(text);
    final pdfTextLines = extractRelevantAmountLines(text);

    if (pdfTextInvoice.totalAmount > 0 || !enableTesseractFallback) {
      return MechanicalOcrResult(
        invoice: pdfTextInvoice,
        method: text.trim().isNotEmpty ? 'pdftotext' : 'none',
        rawText: text,
        matchedAmountLines: pdfTextLines,
      );
    }

    // pdftotext で金額が取得できなかった場合は、画像化 + tesseract で機械的 OCR を試みる
    Directory? ocrTmpDir;
    try {
      ocrTmpDir = await Directory.systemTemp.createTemp('pdf_mech_ocr_');
      final prefix = path.join(ocrTmpDir.path, 'page');
      final ppmResult = await Process.run('pdftoppm', [
        '-png',
        '-r',
        '300',
        sourcePdf.path,
        prefix,
      ]);

      if (ppmResult.exitCode == 0) {
        final pngFiles = ocrTmpDir
            .listSync()
            .whereType<File>()
            .where((f) => f.path.toLowerCase().endsWith('.png'))
            .toList()
          ..sort((a, b) => a.path.compareTo(b.path));

        if (pngFiles.isNotEmpty) {
          final ocrBuffer = StringBuffer();
          for (final png in pngFiles) {
            try {
              final tessResult = await Process.run('tesseract', [
                png.path,
                'stdout',
                '-l',
                'jpn+eng',
              ]);
              if (tessResult.exitCode == 0) {
                final stdoutText = (tessResult.stdout ?? '').toString();
                if (stdoutText.trim().isNotEmpty) {
                  ocrBuffer.writeln(stdoutText);
                }
              }
            } catch (_) {
              // tesseract 未導入環境ではスキップ
              break;
            }
          }

          final ocrText = ocrBuffer.toString();
          if (ocrText.trim().isNotEmpty) {
            final ocrInvoice = InvoiceCapsule.fromPdfText(ocrText);
            final ocrLines = extractRelevantAmountLines(ocrText);
            if (ocrInvoice.totalAmount > 0 || text.trim().isEmpty) {
              return MechanicalOcrResult(
                invoice: ocrInvoice,
                method: 'tesseract',
                rawText: ocrText,
                matchedAmountLines: ocrLines,
              );
            }
          }
        }
      }
    } catch (_) {
      // pdftoppm/tesseract 失敗時は pdftotext の結果へフォールバック
    } finally {
      if (ocrTmpDir != null && await ocrTmpDir.exists()) {
        try {
          await ocrTmpDir.delete(recursive: true);
        } catch (_) {}
      }
    }

    return MechanicalOcrResult(
      invoice: pdfTextInvoice,
      method: text.trim().isNotEmpty ? 'pdftotext' : 'none',
      rawText: text,
      matchedAmountLines: pdfTextLines,
    );
  }

  /// PDF を `pdftoppm` で JPG 画像へ変換し、シフト・金額の透かしを描画して保存する。
  ///
  /// 生成された画像パスは [invoice.invoiceImgPath] に設定される。
  /// - [sourcePdf]: 変換元の PDF ファイル。
  /// - [shift]: 透かしに表示するシフト情報。
  /// - [invoice]: 透かしに表示する請求書情報およびパス設定先。
  /// 戻り値: `invoiceImgPath` が更新された [InvoiceCapsule]。
  /// 例外: `pdftoppm` 変換や透かし描画に失敗した場合に [Exception] をスローする。
  Future<InvoiceCapsule> processToJpgWithWatermark(
      File sourcePdf, ShiftCapsule shift, InvoiceCapsule invoice) async {
    // 4. 外部コマンド pdftoppm でJPGに変換
    final tmpDir = await AssetLoader.readAsset("TMP_DIR");
    final outputJpgBase =
        path.join(tmpDir, 'edited_${DateTime.now().millisecondsSinceEpoch}');
    final outputJpgPath = '$outputJpgBase.jpg';

    final result = await Process.run('pdftoppm', [
      '-jpeg',
      '-singlefile',
      '-r',
      '150',
      sourcePdf.path,
      outputJpgBase,
    ]);

    if (result.exitCode != 0) {
      print('pdftoppm stdout: ${result.stdout}');
      print('pdftoppm stderr: ${result.stderr}');
      throw Exception("PDF to JPG conversion failed: ${result.stderr}");
    }

    // 5. JPGにウォーターマークを追加
    final watermarkedJpgBytes =
        await _addWatermarkToJpg(File(outputJpgPath), shift, invoice);
    await File(outputJpgPath).writeAsBytes(watermarkedJpgBytes);

    invoice.invoiceImgPath = outputJpgPath;
    return invoice;
  }

  /// JPG 画像の下部に担当・予約者・イベント名・金額の透かしテキストを描画し、JPG バイト列を返す。
  ///
  /// 必要に応じて TTF フォントのダウンロードおよび `msdf-bmfont` によるビットマップフォント生成を行う。
  /// - [jpgFile]: 透かし描画対象の元 JPG ファイル。
  /// - [shift]: 透かしに含めるシフト情報。
  /// - [invoice]: 透かしに含める金額情報。
  /// 戻り値: 透かし描画済みの JPG バイト列。
  /// 例外: フォント生成または画像デコードに失敗した場合に [Exception] をスローする。
  Future<Uint8List> _addWatermarkToJpg(
      File jpgFile, ShiftCapsule shift, InvoiceCapsule invoice) async {
    final watermark = [
      '担当: ${shift.assignment}',
      '予約: ${shift.reserver}',
      'イベント: ${shift.eventName}',
      '金額: ¥${invoice.totalAmount}'
    ];

    //フォント設定
    final fontDir = await AssetLoader.readAsset("FONT_DIR");
    final ttfPath = '$fontDir/font.ttf';
    if (await File(ttfPath).exists() != true) {
      final fontUrl = await AssetLoader.readAsset("FONT_URL");
      await RetriveService.downloadFile(fontUrl, ttfPath);
    }

    String rawText = "";
    for (var s in watermark) {
      rawText = "$rawText$s";
    }
    final uniqueChars = rawText.split('').toSet().join(''); // 重複削除

    final charsetFile = await File('$fontDir/charset.txt').create();
    await charsetFile.writeAsString(uniqueChars);
    ProcessResult? result;
    // 2. シェルスクリプトを実行してフォント生成
    for (var i = 0; i < 2; i++) {
      try {
        result = await Process.run('msdf-bmfont', [
          "-f", "xml",
          '-i', charsetFile.path,
          '-s', '32', // 文字サイズ
          '-t', 'sdf',
          ttfPath, // 元となるTTFのパス
          '-o', '$fontDir/font.fnt'
        ]);
      } catch (e) {
        if (i == 1) {
          rethrow;
        }
        print("installing msdf-bmfont-xml...");
        await Process.run("npm", ["install", "msdf-bmfont-xml"]);
        result = await Process.run("which", ["msdf-bmfont"]);
        print("msdf-bmfont-xml : ${result.stdout}");
        print("font.ttf : ${await File('$fontDir/font.ttf').exists()}");
        print("charset : ${await File(charsetFile.path).exists()}");
      }
    }

    if (result == null || result.exitCode != 0) {
      throw Exception(
          "Font generation failed: ${result?.stderr ?? "result is null"}");
    }

    await Process.run('zip', [
      '-j',
      '$fontDir/font.zip',
      '$fontDir/font.fnt',
      '$fontDir/font.png'
    ]);

    // ビットマップフォントとして読み込み

    final zip = await File("$fontDir/font.zip").readAsBytes();
    final font = img.BitmapFont.fromZip(zip);
    // 5. 画像描画処理
    final imageBytes = await jpgFile.readAsBytes();
    final image = img.decodeImage(imageBytes);
    if (image == null) throw Exception("Decode failed");

    for (var i = 0; i < watermark.length; i++) {
      img.drawString(
        image,
        watermark[i],
        font: font,
        x: (image.width / 2).toInt(),
        y: image.height - 150 + (i * 40),
        color: img.ColorRgb8(255, 255, 255),
      );
    }

    await File('$fontDir/font.zip').delete();

    return Uint8List.fromList(img.encodeJpg(image));
  }

  /// 外部コマンド `pdftotext -layout` を実行して PDF からテキストを抽出する。
  ///
  /// - [pdfFile]: テキスト抽出対象の PDF ファイル。
  /// 戻り値: 抽出されたテキスト。コマンド失敗時は空文字列。
  Future<String> _extractTextWithPdfToText(File pdfFile) async {
    try {
      final result =
          await Process.run('pdftotext', ['-layout', pdfFile.path, '-']);
      if (result.exitCode != 0) {
        print("pdftotext stderr: ${result.stderr}");
        return "";
      }
      return (result.stdout ?? '').toString();
    } catch (e) {
      print("pdftotext execution failed ($e), falling back to Gemini OCR.");
      return "";
    }
  }

  /// PDF ファイルを Base64 エンコードして Gemini API へ送信し、構造化 JSON として請求書情報を抽出する。
  ///
  /// 複数モデル（[_geminiModels]）に対してタイムアウトや一部 HTTP エラー時のリトライを行う。
  /// - [pdfFile]: 解析対象の PDF ファイル。
  /// 戻り値: 抽出された [InvoiceCapsule]。API エラーや例外発生時は `null`。
  Future<InvoiceCapsule?> _extractInvoiceWithGemini(File pdfFile) async {
    try {
      final apiKey = await AssetLoader.readAsset('GEMINI_API_KEY');
      if (apiKey.isEmpty) throw Exception("GEMINI_API_KEY is not set.");

      final pdfBytes = await pdfFile.readAsBytes();
      final pdfBase64 = base64Encode(pdfBytes);

      final requestBody = {
        "contents": [
          {
            "parts": [
              {
                "text":
                    "これはトラック・レンタカー等の「ご利用明細書（領収書）」「請求書」「領収書」PDFです。内容を読み取り、以下のJSON形式で正確に返してください。JSON以外のテキストは出力しないでください。\n\nルール:\n- invoiceDate: 発行日・領収日・利用日・出発日を優先して西暦 YYYY-MM-DD 形式にしてください（和暦は西暦に変換し、支払期限・印刷日は使わないでください）。不明な場合は空文字 \"\"。\n- totalAmount: 小計・税抜金額・消費税額・お預り・お釣りではなく、最終的な税込合計金額（「お支払い総合計」「ご請求金額」「領収金額」など）の整数値（カンマや円記号なし）。不明な場合は 0。\n- myCompany: 発行会社・店舗名（例: ニッポンレンタカー）。不明な場合は \"\"。\n- clientName: 宛先・御中の名前。不明な場合は \"\"。\n- invoiceNumber: 請求書番号・伝票番号。不明な場合は \"\"。\n- relatedOrderId: 予約番号・契約番号・貸渡番号。不明な場合は \"\"。\n\n{\n  \"invoiceDate\": \"YYYY-MM-DD\",\n  \"totalAmount\": 0,\n  \"myCompany\": \"\",\n  \"clientName\": \"\",\n  \"invoiceNumber\": \"\",\n  \"relatedOrderId\": \"\"\n}"
              },
              {
                "inline_data": {
                  "mime_type": "application/pdf",
                  "data": pdfBase64
                }
              }
            ]
          }
        ],
        "generationConfig": {
          "responseMimeType": "application/json",
        }
      };

      http.Response? response;
      for (var i = 0; i < _geminiModels.length; i++) {
        final modelName = _geminiModels[i];
        final url = Uri.parse(
            'https://generativelanguage.googleapis.com/v1beta/models/$modelName:generateContent');
        try {
          response = await http
              .post(
                url,
                headers: {
                  "x-goog-api-key": apiKey,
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
              i + 1 < _geminiModels.length) {
            print(
                "Gemini API ($modelName) returned ${response.statusCode}; retrying with ${_geminiModels[i + 1]}...");
            if (response.statusCode != 404) {
              await Future.delayed(Duration(seconds: i + 1));
            }
            continue;
          }
          break;
        } on TimeoutException {
          if (i + 1 < _geminiModels.length) {
            print(
                "Gemini API ($modelName) timed out; retrying with ${_geminiModels[i + 1]}...");
            continue;
          }
          rethrow;
        }
      }

      if (response != null && response.statusCode == 200) {
        final responseBody = jsonDecode(response.body);
        final extractedText =
            responseBody['candidates'][0]['content']['parts'][0]['text']
                as String;
        final parsed = parseGeminiInvoiceJson(extractedText);
        if (parsed != null) {
          return parsed;
        }
        return InvoiceCapsule.fromPdfText(extractedText);
      } else {
        print(
            "Gemini API error: ${response?.statusCode} - ${response?.body}");
        return null;
      }
    } catch (e) {
      print("Error calling Gemini API: $e");
      return null;
    }
  }
}
