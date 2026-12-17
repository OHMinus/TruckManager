import 'package:shared/capsules.dart';
import 'package:test/test.dart';
import 'package:truck_manager/services/pdf_service.dart';

/// [PdfService] の Gemini JSON パース・フォールバック判定・マージ処理の単体テストを実行する。
void main() {
  group('PdfService.parseGeminiInvoiceJson', () {
    test('parses valid JSON response', () {
      const raw = '''
      {
        "invoiceDate": "2026-11-15",
        "totalAmount": 24800,
        "myCompany": "ニッポンレンタカー",
        "clientName": "テスト株式会社",
        "invoiceNumber": "INV-001",
        "relatedOrderId": "T78483"
      }
      ''';

      final parsed = PdfService.parseGeminiInvoiceJson(raw);
      expect(parsed, isNotNull);
      expect(parsed!.invoiceDate, '2026-11-15');
      expect(parsed.totalAmount, 24800);
      expect(parsed.myCompany, 'ニッポンレンタカー');
      expect(parsed.clientName, 'テスト株式会社');
      expect(parsed.invoiceNumber, 'INV-001');
      expect(parsed.relatedOrderId, 'T78483');
    });

    test('parses markdown-wrapped JSON with formatted amount, wareki date, and "不明" cleanup', () {
      const raw = '''
      ```json
      {
        "invoiceDate": "令和8年5月10日",
        "totalAmount": "¥18,500円",
        "myCompany": "不明",
        "clientName": "null",
        "invoiceNumber": "  A-123 ",
        "relatedOrderId": ""
      }
      ```
      ''';

      final parsed = PdfService.parseGeminiInvoiceJson(raw);
      expect(parsed, isNotNull);
      expect(parsed!.invoiceDate, '2026-05-10');
      expect(parsed.totalAmount, 18500);
      expect(parsed.myCompany, '');
      expect(parsed.clientName, '');
      expect(parsed.invoiceNumber, 'A-123');
      expect(parsed.relatedOrderId, '');
    });

    test('returns null on invalid JSON', () {
      expect(PdfService.parseGeminiInvoiceJson('not json at all'), isNull);
      expect(PdfService.parseGeminiInvoiceJson('{invalid: json}'), isNull);
      expect(PdfService.parseGeminiInvoiceJson(''), isNull);
    });
  });

  group('PdfService.needsGeminiFallback', () {
    test('triggers when amount is 0, missing date, below border, or invalid (<10000)', () {
      expect(
        PdfService.needsGeminiFallback(
          InvoiceCapsule(invoiceDate: '2026-05-10', totalAmount: 0),
        ),
        isTrue,
      );
      expect(
        PdfService.needsGeminiFallback(
          InvoiceCapsule(invoiceDate: '', totalAmount: 25000),
        ),
        isTrue,
      );
      expect(
        PdfService.needsGeminiFallback(
          InvoiceCapsule(invoiceDate: '2026-05-10', totalAmount: 15000),
          amountBorder: 20000,
        ),
        isTrue,
      );
      expect(
        PdfService.needsGeminiFallback(
          InvoiceCapsule(invoiceDate: '2026-05-10', totalAmount: 8500),
        ),
        isTrue,
      );
    });

    test('does not trigger when date is present and amount >= 10000 and >= border', () {
      expect(
        PdfService.needsGeminiFallback(
          InvoiceCapsule(invoiceDate: '2026-05-10', totalAmount: 25000),
          amountBorder: 10000,
        ),
        isFalse,
      );
    });
  });

  group('PdfService.mergeInvoices', () {
    test('keeps pdftotext result when Gemini result is null', () {
      final pdfResult = InvoiceCapsule(
        invoiceDate: '2026-05-10',
        totalAmount: 9500,
        myCompany: 'ニッポンレンタカー',
        relatedOrderId: 'X66532',
      );
      final merged = PdfService.mergeInvoices(
        pdfTextResult: pdfResult,
        geminiResult: null,
      );
      expect(merged.invoiceDate, '2026-05-10');
      expect(merged.totalAmount, 9500);
      expect(merged.myCompany, 'ニッポンレンタカー');
      expect(merged.relatedOrderId, 'X66532');
    });

    test('merges partial Gemini result without clobbering existing pdftotext fields', () {
      final pdfResult = InvoiceCapsule(
        invoiceDate: '2026-05-10',
        totalAmount: 0,
        myCompany: 'ニッポンレンタカー',
        relatedOrderId: 'X66532',
      );
      final geminiResult = InvoiceCapsule(
        invoiceDate: '',
        totalAmount: 21192,
        myCompany: '',
        clientName: '顧客A',
      );
      final merged = PdfService.mergeInvoices(
        pdfTextResult: pdfResult,
        geminiResult: geminiResult,
      );
      expect(merged.invoiceDate, '2026-05-10');
      expect(merged.totalAmount, 21192);
      expect(merged.myCompany, 'ニッポンレンタカー');
      expect(merged.clientName, '顧客A');
      expect(merged.relatedOrderId, 'X66532');
    });

    test('prefers valid Gemini fields over bad pdftotext values', () {
      final pdfResult = InvoiceCapsule(
        invoiceDate: '2026-06-30',
        totalAmount: 10,
      );
      final geminiResult = InvoiceCapsule(
        invoiceDate: '2026-05-10',
        totalAmount: 25000,
      );
      final merged = PdfService.mergeInvoices(
        pdfTextResult: pdfResult,
        geminiResult: geminiResult,
      );
      expect(merged.invoiceDate, '2026-05-10');
      expect(merged.totalAmount, 25000);
    });
  });

  group('PdfService.extractRelevantAmountLines & MechanicalOcrResult', () {
    test('extractRelevantAmountLines filters and deduplicates currency/total lines', () {
      const sample = '''
        ニッポンレンタカーサービス株式会社
        領収書
        日付: 2026-10-03
        小計 20,000円
        小計 20,000円
        消費税 2,000円
        お支払い総合計 ¥22,000
        ありがとうございました
      ''';
      final lines = PdfService.extractRelevantAmountLines(sample);
      expect(lines, [
        '領収書',
        '小計 20,000円',
        '消費税 2,000円',
        'お支払い総合計 ¥22,000',
      ]);
    });

    test('MechanicalOcrResult exposes totalAmount from invoice', () {
      final res = MechanicalOcrResult(
        invoice: InvoiceCapsule(totalAmount: 19800),
        method: 'pdftotext',
        rawText: 'お支払い総合計 19,800円',
        matchedAmountLines: const ['お支払い総合計 19,800円'],
      );
      expect(res.totalAmount, 19800);
      expect(res.method, 'pdftotext');
      expect(res.matchedAmountLines, ['お支払い総合計 19,800円']);
    });
  });
}
