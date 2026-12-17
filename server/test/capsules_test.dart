
import 'package:test/test.dart';
import 'package:shared/capsules.dart';

/// [InvoiceCapsule] および [OrderCapsule] のパース・シリアライズ単体テストを実行する。
void main() {
  group('InvoiceCapsule', () {
    const pdfText = '''
      これはテスト用のPDFテキストです。
      発行日 : 2024/07/26
      いろいろな情報がここにあります。
      お支払い総合計
      ここに合計金額が記載されています。
      12,345円
      ありがとうございました。
    ''';

    test('fromPdfText should correctly parse date and totalAmount across lines', () {
      final invoice = InvoiceCapsule.fromPdfText(pdfText);

      expect(invoice.invoiceDate, '2024-07-26');
      expect(invoice.totalAmount, 12345);
      expect(invoice.invoiceImgPath, '');
    });

    test('toJson should correctly serialize the object', () {
      final invoice = InvoiceCapsule.fromPdfText(pdfText);
      final json = invoice.toJson();

      final expectedJson = {
        'clientName': '',
        'myCompany': '',
        'invoiceDate': '2024-07-26',
        'totalAmount': 12345,
        'invoiceNumber': '',
        'invoiceImgPath': '',
        'relatedOrderId': '',
      };

      expect(json, expectedJson);
    });

    test('fromJson should correctly deserialize the object', () {
      final sourceJson = {
        'invoiceDate': '2025-01-01',
        'totalAmount': 9876,
        'invoiceImgPath': '/path/to/image.jpg',
        'myCompany': 'テスト運送',
      };

      final invoice = InvoiceCapsule.fromJson(sourceJson);

      expect(invoice.invoiceDate, '2025-01-01');
      expect(invoice.totalAmount, 9876);
      expect(invoice.invoiceImgPath, '/path/to/image.jpg');
      expect(invoice.myCompany, 'テスト運送');
    });

    test('JSON serialization and deserialization should be consistent', () {
      final originalInvoice = InvoiceCapsule(
        invoiceDate: '2023-12-25',
        totalAmount: 5000,
        invoiceImgPath: 'test/path.png',
        myCompany: 'ニッポンレンタカー',
        relatedOrderId: 'NR-12345',
      );

      final json = originalInvoice.toJson();
      final deserializedInvoice = InvoiceCapsule.fromJson(json);

      expect(deserializedInvoice.invoiceDate, originalInvoice.invoiceDate);
      expect(deserializedInvoice.totalAmount, originalInvoice.totalAmount);
      expect(
          deserializedInvoice.invoiceImgPath, originalInvoice.invoiceImgPath);
      expect(deserializedInvoice.myCompany, originalInvoice.myCompany);
      expect(
          deserializedInvoice.relatedOrderId, originalInvoice.relatedOrderId);
    });

    test('fromPdfText ignores tax percentage on total line', () {
      const text = '''
        発行日: 2026/05/10
        小計 22,728円
        消費税 2,272円
        お支払い総合計（10%税込） 25,000円
      ''';
      final invoice = InvoiceCapsule.fromPdfText(text);
      expect(invoice.totalAmount, 25000);
    });

    test('fromPdfText supports alternative total labels, yen symbols, and spaced digits', () {
      const text1 = 'ご請求金額 ¥18,500';
      expect(InvoiceCapsule.fromPdfText(text1).totalAmount, 18500);

      const text2 = '領収金額 ￥9,800';
      expect(InvoiceCapsule.fromPdfText(text2).totalAmount, 9800);

      const text3 = 'お支払い総合計 25, 000円';
      expect(InvoiceCapsule.fromPdfText(text3).totalAmount, 25000);

      const text4 = 'お支払金額 ¥31,400';
      expect(InvoiceCapsule.fromPdfText(text4).totalAmount, 31400);

      const text5 = 'ご精算金額 22,500円';
      expect(InvoiceCapsule.fromPdfText(text5).totalAmount, 22500);

      const text6 = 'ご利用金額 14,800円';
      expect(InvoiceCapsule.fromPdfText(text6).totalAmount, 14800);
    });

    test('fromPdfText prioritizes issue/usage date over payment deadline', () {
      const text = '''
        出発日時: 2026/05/08 09:00
        発行日: 2026-05-10
        お支払期限: 2026/06/30
        ご請求金額 ¥21,192
      ''';
      final invoice = InvoiceCapsule.fromPdfText(text);
      expect(invoice.invoiceDate, '2026-05-10');
      expect(invoice.totalAmount, 21192);
    });

    test('fromPdfText parses wareki dates and ignores invalid calendar dates', () {
      const warekiText = '''
        無効日付: 2026/02/30
        発行日: 令和8年5月10日
        領収金額 15,400円
      ''';
      final invoice = InvoiceCapsule.fromPdfText(warekiText);
      expect(invoice.invoiceDate, '2026-05-10');
      expect(invoice.totalAmount, 15400);
    });

    test('fromPdfText extracts multi-line reservation number and auto-detects Nippon Rent-A-Car', () {
      const text = '''
        ニッポンレンタカーサービス株式会社
        ご利用明細書（領収書）
        発行日: 2026/10/03
        予約番号
        X66532
        お支払い総合計 19,800円
      ''';
      final invoice = InvoiceCapsule.fromPdfText(text);
      expect(invoice.relatedOrderId, 'X66532');
      expect(invoice.myCompany, 'ニッポンレンタカー');
      expect(invoice.invoiceDate, '2026-10-03');
      expect(invoice.totalAmount, 19800);
    });
  });

  group('OrderCapsule isLineSent', () {
    test('defaults isLineSent to false', () {
      final order = OrderCapsule(id: 'order-1');
      expect(order.isLineSent, isFalse);
      expect(order.toJson()['isLineSent'], isFalse);
    });

    test('fromJson reads isLineSent and defaults missing value to false', () {
      final sentOrder = OrderCapsule.fromJson({
        'id': 'order-2',
        'state': 'unpaid',
        'isLineSent': true,
      });
      expect(sentOrder.isLineSent, isTrue);

      final legacyOrder = OrderCapsule.fromJson({
        'id': 'order-3',
        'state': 'reserved',
      });
      expect(legacyOrder.isLineSent, isFalse);
    });
  });

  group('OrderCapsule & InvoiceCapsule cross-reference fields', () {
    test('OrderCapsule defaults and helpers work as expected', () {
      final truckOrder = OrderCapsule(id: 'truck-1');
      expect(truckOrder.parentOrderId, '');
      expect(truckOrder.relatedInvoiceIds, isEmpty);
      expect(truckOrder.capsuleType, 'truck');
      expect(truckOrder.isTruckReservation, isTrue);
      expect(truckOrder.isInvoice, isFalse);

      // relatedInvoiceIds should be mutable even with default initialization
      truckOrder.relatedInvoiceIds.add('inv-1');
      expect(truckOrder.relatedInvoiceIds, ['inv-1']);
    });

    test('OrderCapsule fromJson & toJson round-trip cross-reference fields', () {
      final invoiceOrder = OrderCapsule.fromJson({
        'id': 'inv-1',
        'state': 'unpaid',
        'parentOrderId': 'truck-1',
        'relatedInvoiceIds': <String>[],
        'capsuleType': 'invoice',
      });

      expect(invoiceOrder.isInvoice, isTrue);
      expect(invoiceOrder.isTruckReservation, isFalse);
      expect(invoiceOrder.parentOrderId, 'truck-1');
      expect(invoiceOrder.toJson()['capsuleType'], 'invoice');
      expect(invoiceOrder.toJson()['parentOrderId'], 'truck-1');

      final truckOrder = OrderCapsule.fromJson({
        'id': 'truck-1',
        'state': 'reserved',
        'relatedInvoiceIds': ['inv-1', 'inv-2'],
      });
      expect(truckOrder.isTruckReservation, isTrue);
      expect(truckOrder.relatedInvoiceIds, ['inv-1', 'inv-2']);
      expect(truckOrder.toJson()['relatedInvoiceIds'], ['inv-1', 'inv-2']);
    });

    test('InvoiceCapsule relatedOrderId serializes and deserializes', () {
      final invoice = InvoiceCapsule(
        myCompany: 'テスト株式会社',
        invoiceDate: '2026-12-04',
        totalAmount: 15000,
        relatedOrderId: 'truck-1',
      );
      final json = invoice.toJson();
      expect(json['relatedOrderId'], 'truck-1');

      final restored = InvoiceCapsule.fromJson(json);
      expect(restored.relatedOrderId, 'truck-1');
    });

    test('InvoiceCapsule.fromPdfText extracts reservation number into relatedOrderId', () {
      const text = '''
        ニッポンレンタカー株式会社 御中
        請求書
        発行日 : 2026/05/10
        予約番号：NR-987654
        お支払い総合計 25,000円
      ''';
      final invoice = InvoiceCapsule.fromPdfText(text);
      expect(invoice.relatedOrderId, 'NR-987654');
      expect(invoice.invoiceDate, '2026-05-10');
      expect(invoice.totalAmount, 25000);
    });
  });
}
