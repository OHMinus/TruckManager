
import 'package:test/test.dart';
import 'package:shared/capsules.dart';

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

    test('fromPdfText should correctly parse date and price', () {
      final invoice = InvoiceCapsule.fromPdfText(pdfText);

      expect(invoice.date, '2024-07-26');
      expect(invoice.price, '¥12,345');
      expect(invoice.invoiceImgPath, isNull);
    });

    test('toJson should correctly serialize the object', () {
      final invoice = InvoiceCapsule.fromPdfText(pdfText);
      final json = invoice.toJson();

      final expectedJson = {
        'date': '2024-07-26',
        'price': '¥12,345',
        'invoiceImgPath': null,
      };

      expect(json, expectedJson);
    });

    test('fromJson should correctly deserialize the object', () {
       final sourceJson = {
        'date': '2025-01-01',
        'price': '¥9,876',
        'invoiceImgPath': '/path/to/image.jpg',
      };

      final invoice = InvoiceCapsule.fromJson(sourceJson);

      expect(invoice.date, '2025-01-01');
      expect(invoice.price, '¥9,876');
      expect(invoice.invoiceImgPath, '/path/to/image.jpg');
    });

    test('JSON serialization and deserialization should be consistent', () {
      final originalInvoice = InvoiceCapsule(
        date: '2023-12-25',
        price: '¥5,000',
        invoiceImgPath: 'test/path.png'
      );

      final json = originalInvoice.toJson();
      final deserializedInvoice = InvoiceCapsule.fromJson(json);

      expect(deserializedInvoice.date, originalInvoice.date);
      expect(deserializedInvoice.price, originalInvoice.price);
      expect(deserializedInvoice.invoiceImgPath, originalInvoice.invoiceImgPath);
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
