import 'dart:io';
import 'package:shared/capsules.dart';
import 'package:test/test.dart';
import 'package:truck_manager/drive_pdf_reconnect_workflow.dart';
import 'package:truck_manager/services/gdrive_service.dart';

class FakeDrivePdfReconnectGateway implements DrivePdfReconnectGateway {
  final List<DrivePdfFile> drivePdfs;
  final List<DrivePdfFile> driveImages;
  final Map<String, List<String>> rentacarReservationsByDate;
  final Map<String, List<Map<String, dynamic>>> collections;
  final Map<String, InvoiceCapsule> extractedInvoicesByFileId;
  final Map<String, ShiftCapsule> shiftsByDate;
  final Set<String> failingFileIds;

  final List<String> ensuredPublicIds = [];
  final List<Map<String, dynamic>> savedWrites = [];
  final List<Map<String, String>> deletedDocs = [];
  final List<String> trashedDriveIds = [];
  int uploadImageCount = 0;

  FakeDrivePdfReconnectGateway({
    required this.drivePdfs,
    this.driveImages = const [],
    this.rentacarReservationsByDate = const {},
    required this.collections,
    this.extractedInvoicesByFileId = const {},
    this.shiftsByDate = const {},
    this.failingFileIds = const {},
  });

  @override
  Future<List<DrivePdfFile>> listPdfFiles({String? folderId}) async {
    if (folderId == null || folderId.isEmpty) return drivePdfs;
    return drivePdfs.where((f) => f.parents.contains(folderId)).toList();
  }

  @override
  Future<List<DrivePdfFile>> listImageFiles({String? folderId}) async {
    if (folderId == null || folderId.isEmpty) return driveImages;
    return driveImages.where((f) => f.parents.contains(folderId)).toList();
  }

  @override
  Future<Map<String, List<String>>> fetchRentacarReservationDictionary() async {
    return rentacarReservationsByDate;
  }

  @override
  Future<String> ensurePublicWebViewLink(String fileId) async {
    ensuredPublicIds.add(fileId);
    return 'https://drive.google.com/file/d/$fileId/view?usp=drivesdk';
  }

  @override
  Future<File> downloadPdf({
    required String fileId,
    required File destination,
  }) async {
    if (failingFileIds.contains(fileId)) {
      throw Exception('Simulated download failure for $fileId');
    }
    await destination.writeAsBytes([0x25, 0x50, 0x44, 0x46]); // %PDF
    return destination;
  }

  @override
  Future<List<Map<String, dynamic>>> listAllDocuments(String collectionId) async {
    return List<Map<String, dynamic>>.from(
      (collections[collectionId] ?? const []).map(
        (d) => Map<String, dynamic>.from(d),
      ),
    );
  }

  @override
  Future<InvoiceCapsule> extractInvoiceCapsule(File pdfFile) async {
    final fileName = pdfFile.uri.pathSegments.last;
    final fileId = fileName.replaceAll('.pdf', '');
    return extractedInvoicesByFileId[fileId] ?? InvoiceCapsule();
  }

  @override
  Future<ShiftCapsule?> retrieveShift(DateTime date) async {
    final key =
        '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
    return shiftsByDate[key];
  }

  @override
  Future<InvoiceCapsule> processToJpgWithWatermark(
    File pdfFile,
    ShiftCapsule shift,
    InvoiceCapsule invoice,
  ) async {
    return invoice;
  }

  @override
  Future<String> uploadImage({required String name, required File file}) async {
    uploadImageCount++;
    return 'https://drive.google.com/file/d/uploaded-img/view';
  }

  @override
  Future<void> saveDocument({
    required String collectionId,
    required String docId,
    required Map<String, dynamic> data,
  }) async {
    savedWrites.add({
      'collectionId': collectionId,
      'docId': docId,
      'data': Map<String, dynamic>.from(data),
    });
  }

  @override
  Future<void> deleteDocument({
    required String collectionId,
    required String docId,
  }) async {
    deletedDocs.add({'collectionId': collectionId, 'docId': docId});
  }

  @override
  Future<void> trashDriveFile(String fileId) async {
    trashedDriveIds.add(fileId);
  }
}

void main() {
  group('DrivePdfReconnectWorkflow helpers', () {
    test('extractDriveFileId parses various Google Drive URL formats', () {
      expect(
        DrivePdfReconnectWorkflow.extractDriveFileId(
          'https://drive.google.com/file/d/1AbCdEfGhIjK_12345/view?usp=drivesdk',
        ),
        '1AbCdEfGhIjK_12345',
      );
      expect(
        DrivePdfReconnectWorkflow.extractDriveFileId(
          'https://drive.google.com/open?id=9ZyXwVuTsRq-67890',
        ),
        '9ZyXwVuTsRq-67890',
      );
      expect(
        DrivePdfReconnectWorkflow.extractDriveFileId(
          'https://drive.google.com/uc?export=download&id=fileIdXYZ_99',
        ),
        'fileIdXYZ_99',
      );
      expect(
        DrivePdfReconnectWorkflow.extractDriveFileId('https://example.com/a.pdf'),
        isNull,
      );
    });

    test('extractDriveFileIdsFromValue scans nested maps and lists', () {
      final ids = DrivePdfReconnectWorkflow.extractDriveFileIdsFromValue({
        'pdfUrl': 'https://drive.google.com/file/d/id-in-pdfUrl/view',
        'attachments': [
          {'url': 'https://drive.google.com/open?id=id-in-list'},
        ],
        'driveFileId': 'direct-file-id-123',
      });

      expect(
        ids,
        containsAll(['id-in-pdfUrl', 'id-in-list', 'direct-file-id-123']),
      );
    });

    test('inferDateFromPdfMeta extracts date from filename or falls back to createdTime', () {
      final fromName = DrivePdfFile(
        id: 'f1',
        name: 'Invoice_2026-05-12.pdf',
        webViewLink: 'https://drive.google.com/file/d/f1/view',
        createdTime: DateTime(2026, 6, 1),
      );
      expect(DrivePdfReconnectWorkflow.inferDateFromPdfMeta(fromName), '2026-05-12');

      final fromCreated = DrivePdfFile(
        id: 'f2',
        name: 'scan_document.pdf',
        webViewLink: 'https://drive.google.com/file/d/f2/view',
        createdTime: DateTime(2026, 6, 1, 10, 30),
      );
      expect(
        DrivePdfReconnectWorkflow.inferDateFromPdfMeta(fromCreated),
        '2026-06-01',
      );
    });

    test('findMatchingOrderWithoutPdf skips orders that already have pdfUrl', () {
      final invoice = InvoiceCapsule(
        invoiceDate: '2026-05-10',
        totalAmount: 33000,
      );

      final matched = DrivePdfReconnectWorkflow.findMatchingOrderWithoutPdf(
        ordersDocs: [
          {
            'id': 'already-linked',
            'date': '2026-05-10',
            'price': '33000',
            'capsuleType': 'invoice',
            'pdfUrl': 'https://drive.google.com/file/d/existing/view',
          },
          {
            'id': 'unlinked-invoice',
            'date': '2026-05-10',
            'price': '33000',
            'capsuleType': 'invoice',
          },
        ],
        invoice: invoice,
      );

      expect(matched?['id'], 'unlinked-invoice');
    });

    test('findMatchingOrderWithoutPdf prioritizes reservation number even when date differs', () {
      final invoice = InvoiceCapsule(
        invoiceDate: '2026-05-12',
        totalAmount: 33000,
        relatedOrderId: 'RES-99999',
      );

      final matched = DrivePdfReconnectWorkflow.findMatchingOrderWithoutPdf(
        ordersDocs: [
          {
            'id': 'other-invoice-same-date',
            'date': '2026-05-12',
            'price': '33000',
            'capsuleType': 'invoice',
          },
          {
            'id': 'inv-by-reservation',
            'date': '2026-05-10',
            'price': '不明',
            'capsuleType': 'invoice',
            'parentOrderId': 'RES-99999',
          },
        ],
        invoice: invoice,
      );

      expect(matched?['id'], 'inv-by-reservation');
    });

    test('inferReservationNumberFromPdfMeta extracts explicit label or known order ID from filename', () {
      final explicitPdf = DrivePdfFile(
        id: 'f10',
        name: '請求書_予約番号_NR-20260510.pdf',
        webViewLink: 'https://drive.google.com/file/d/f10/view',
      );
      expect(
        DrivePdfReconnectWorkflow.inferReservationNumberFromPdfMeta(explicitPdf),
        'NR-20260510',
      );

      final tokenPdf = DrivePdfFile(
        id: 'f11',
        name: 'Invoice_RES12345_2026-05-10.pdf',
        webViewLink: 'https://drive.google.com/file/d/f11/view',
      );
      expect(
        DrivePdfReconnectWorkflow.inferReservationNumberFromPdfMeta(
          tokenPdf,
          knownOrderIds: ['2026', 'RES12345'],
        ),
        'RES12345',
      );
    });

    test('findMatchingDriveImage pairs Invoice_yyyy/mm/dd.pdf with Invoice_yyyy/mm/dd.jpg', () {
      final pdf = DrivePdfFile(
        id: 'pdf-1206',
        name: 'Invoice_2025/12/6.pdf',
        webViewLink: 'https://drive.google.com/file/d/pdf-1206/view',
      );
      final exactJpg = DrivePdfFile(
        id: 'jpg-1206',
        name: 'Invoice_2025/12/6.jpg',
        webViewLink: 'https://drive.google.com/file/d/jpg-1206/view',
      );
      final otherJpg = DrivePdfFile(
        id: 'jpg-1207',
        name: 'Invoice_2025/12/7.jpg',
        webViewLink: 'https://drive.google.com/file/d/jpg-1207/view',
      );

      final matched = DrivePdfReconnectWorkflow.findMatchingDriveImage(
        pdfFile: pdf,
        driveImages: [otherJpg, exactJpg],
      );
      expect(matched?.id, 'jpg-1206');
      expect(
        DrivePdfReconnectWorkflow.inferDateFromPdfMeta(pdf),
        '2025-12-06',
      );
    });
  });

  group('DrivePdfReconnectWorkflow.run', () {
    test('skips linked PDFs, reconnects to existing order, and creates new order for orphans', () async {
      final gateway = FakeDrivePdfReconnectGateway(
        drivePdfs: [
          DrivePdfFile(
            id: 'linked-in-orders',
            name: 'Invoice_2026-04-01.pdf',
            webViewLink: 'https://drive.google.com/file/d/linked-in-orders/view',
          ),
          DrivePdfFile(
            id: 'linked-in-invoices',
            name: 'Invoice_2026-04-02.pdf',
            webViewLink: 'https://drive.google.com/file/d/linked-in-invoices/view',
          ),
          DrivePdfFile(
            id: 'orphan-match-existing',
            name: 'Invoice_2026-05-10.pdf',
            webViewLink: 'https://drive.google.com/file/d/orphan-match-existing/view',
          ),
          DrivePdfFile(
            id: 'orphan-create-new',
            name: 'Invoice_2026-05-20.pdf',
            webViewLink: 'https://drive.google.com/file/d/orphan-create-new/view',
            createdTime: DateTime.utc(2026, 5, 20),
          ),
        ],
        collections: {
          'orders': [
            {
              'id': 'ord-1',
              'date': '2026-04-01',
              'pdfUrl': 'https://drive.google.com/open?id=linked-in-orders',
              'capsuleType': 'invoice',
            },
            {
              'id': 'ord-existing-no-pdf',
              'date': '2026-05-10',
              'price': '不明',
              'capsuleType': 'invoice',
            },
            {
              'id': 'truck-0520',
              'date': '2026-05-20',
              'price': '0',
              'capsuleType': 'truck',
              'objectName': '定期演奏会',
            },
          ],
          'invoices': [
            {
              'id': 'inv-legacy',
              'pdfUrl': 'https://drive.google.com/file/d/linked-in-invoices/view?usp=sharing',
            },
          ],
          'payment/matched/records': [],
          'payment/unmatched/records': [],
        },
        extractedInvoicesByFileId: {
          'orphan-match-existing': InvoiceCapsule(
            invoiceDate: '2026-05-10',
            totalAmount: 25000,
            clientName: 'テスト楽団',
          ),
          'orphan-create-new': InvoiceCapsule(
            invoiceDate: '2026-05-20',
            totalAmount: 48000,
            clientName: 'サンプル大学',
          ),
        },
        shiftsByDate: {
          '2026-05-20': ShiftCapsule(
            client: 'サンプル大学',
            date: '2026-05-20',
            eventName: 'サンプル大学公演',
            assignment: '山田',
            reserver: '佐藤',
            id: 'shift-1',
          ),
        },
      );

      final workflow = DrivePdfReconnectWorkflow.withGateway(gateway);
      final summary = await workflow.run(
        collectionId: 'orders',
        baseUrl: 'https://example.app',
        generateWatermarkImage: false,
      );

      expect(summary.totalDrivePdfs, 4);
      expect(summary.alreadyLinkedCount, 2);
      expect(summary.orphanedCount, 2);
      expect(summary.reconnectedCount, 2);
      expect(summary.failedCount, 0);

      expect(
        gateway.ensuredPublicIds,
        containsAll(['orphan-match-existing', 'orphan-create-new']),
      );

      expect(gateway.savedWrites.length, 2);

      final firstWrite = gateway.savedWrites[0];
      expect(firstWrite['docId'], 'ord-existing-no-pdf');
      expect(
        firstWrite['data']['pdfUrl'],
        'https://drive.google.com/file/d/orphan-match-existing/view?usp=drivesdk',
      );
      expect(firstWrite['data']['price'], '25000');

      final secondWrite = gateway.savedWrites[1];
      expect(secondWrite['collectionId'], 'orders');
      expect(secondWrite['docId'], 'truck-0520');
      expect(secondWrite['data']['capsuleType'], 'truck');
      expect(secondWrite['data']['date'], '2026-05-20');
      expect(secondWrite['data']['price'], '48000');
      expect(secondWrite['data']['objectName'], 'サンプル大学公演');
      expect(secondWrite['data']['isLineSent'], isTrue);
      expect(
        secondWrite['data']['pdfUrl'],
        'https://drive.google.com/file/d/orphan-create-new/view?usp=drivesdk',
      );
    });

    test('dryRun detects orphans without writing to Firestore or modifying permissions', () async {
      final gateway = FakeDrivePdfReconnectGateway(
        drivePdfs: [
          DrivePdfFile(
            id: 'orphan-1',
            name: 'Invoice_2026-07-01.pdf',
            webViewLink: 'https://drive.google.com/file/d/orphan-1/view',
          ),
        ],
        collections: {'orders': []},
        extractedInvoicesByFileId: {
          'orphan-1': InvoiceCapsule(
            invoiceDate: '2026-07-01',
            totalAmount: 15000,
          ),
        },
      );

      final workflow = DrivePdfReconnectWorkflow.withGateway(gateway);
      final summary = await workflow.run(
        collectionId: 'orders',
        dryRun: true,
        generateWatermarkImage: false,
      );

      expect(summary.orphanedCount, 1);
      expect(summary.reconnectedCount, 0);
      expect(summary.results.single.action, ReconnectAction.dryRunWouldCreateNew);
      expect(gateway.savedWrites, isEmpty);
      expect(gateway.ensuredPublicIds, isEmpty);
    });

    test('isolates per-file errors and continues processing remaining PDFs', () async {
      final gateway = FakeDrivePdfReconnectGateway(
        drivePdfs: [
          DrivePdfFile(
            id: 'bad-pdf',
            name: 'broken.pdf',
            webViewLink: 'https://drive.google.com/file/d/bad-pdf/view',
          ),
          DrivePdfFile(
            id: 'good-pdf',
            name: 'Invoice_2026-08-01.pdf',
            webViewLink: 'https://drive.google.com/file/d/good-pdf/view',
          ),
        ],
        collections: {'orders': []},
        failingFileIds: {'bad-pdf'},
        extractedInvoicesByFileId: {
          'good-pdf': InvoiceCapsule(
            invoiceDate: '2026-08-01',
            totalAmount: 22000,
          ),
        },
      );

      final workflow = DrivePdfReconnectWorkflow.withGateway(gateway);
      final summary = await workflow.run(
        collectionId: 'orders',
        generateWatermarkImage: false,
      );

      expect(summary.orphanedCount, 2);
      expect(summary.failedCount, 1);
      expect(summary.reconnectedCount, 1);
      expect(summary.results[0].action, ReconnectAction.failed);
      expect(summary.results[1].action, ReconnectAction.createdNewEntry);
    });

    test('reconnects to matching truck reservation by reservation number even with multiple truck orders on same date', () async {
      final gateway = FakeDrivePdfReconnectGateway(
        drivePdfs: [
          DrivePdfFile(
            id: 'orphan-res-pdf',
            name: 'Invoice_RES-77777.pdf',
            webViewLink: 'https://drive.google.com/file/d/orphan-res-pdf/view',
          ),
        ],
        collections: {
          'orders': [
            {
              'id': 'RES-11111',
              'date': '2026-09-01',
              'price': '不明',
              'capsuleType': 'truck',
              'objectName': '午前便',
            },
            {
              'id': 'RES-77777',
              'date': '2026-09-01',
              'price': '不明',
              'capsuleType': 'truck',
              'objectName': '午後便',
            },
          ],
          'invoices': [],
          'payment/matched/records': [],
          'payment/unmatched/records': [],
        },
        extractedInvoicesByFileId: {
          'orphan-res-pdf': InvoiceCapsule(
            invoiceDate: '2026-09-01',
            totalAmount: 55000,
            clientName: 'テスト株式会社',
          ),
        },
      );

      final workflow = DrivePdfReconnectWorkflow.withGateway(gateway);
      final summary = await workflow.run(
        collectionId: 'orders',
        generateWatermarkImage: false,
      );

      expect(summary.reconnectedCount, 1);
      expect(summary.results.single.action, ReconnectAction.reconnectedToExisting);
      expect(summary.results.single.orderId, 'RES-77777');
      expect(gateway.savedWrites.length, 1);
      expect(gateway.savedWrites.single['docId'], 'RES-77777');
    });

    test('uses bulk Gmail Rent-A-Car dictionary to link Invoice_2026/10/3.pdf to Z15608', () async {
      final dictionary = DrivePdfReconnectWorkflow.parseRentacarEmailDictionary([
        '''
予約番号：Z15608
お名前：テスト太郎
出発日時：2026/10/03 08:00
返却日時：2026/10/03 20:00
''',
      ]);
      expect(dictionary, {'2026-10-03': ['Z15608']});

      final gateway = FakeDrivePdfReconnectGateway(
        drivePdfs: [
          DrivePdfFile(
            id: '1D8Z1Oq5WItsGDys3OQV5LGumtbQeEmUs',
            name: 'Invoice_2026/10/3.pdf',
            webViewLink: 'https://drive.google.com/file/d/1D8Z1Oq5WItsGDys3OQV5LGumtbQeEmUs/view',
          ),
        ],
        rentacarReservationsByDate: dictionary,
        collections: {
          'orders': [
            {
              'id': 'Z15608',
              'date': '2026-10-03',
              'price': '不明',
              'capsuleType': 'truck',
              'departureDate': '2026/10/03 08:00',
            },
          ],
          'invoices': [],
          'payment/matched/records': [],
          'payment/unmatched/records': [],
        },
        extractedInvoicesByFileId: {
          '1D8Z1Oq5WItsGDys3OQV5LGumtbQeEmUs': InvoiceCapsule(
            invoiceDate: '2026-10-03',
            totalAmount: 32000,
            clientName: 'テスト楽団',
          ),
        },
      );

      final workflow = DrivePdfReconnectWorkflow.withGateway(gateway);
      final summary = await workflow.run(
        collectionId: 'orders',
        dryRun: true,
        generateWatermarkImage: false,
      );

      expect(summary.orphanedCount, 1);
      expect(summary.results.single.action, ReconnectAction.dryRunMatchedExisting);
      expect(summary.results.single.orderId, 'Z15608');
    });

    test('reconnecting existing order updates OrderCapsule fields via shift and invoice like truck_manager without re-notifying LINE', () async {
      final gateway = FakeDrivePdfReconnectGateway(
        drivePdfs: [
          DrivePdfFile(
            id: 'pdf-1003',
            name: 'Invoice_2026/10/3.pdf',
            webViewLink: 'https://drive.google.com/file/d/pdf-1003/view',
          ),
        ],
        driveImages: [
          DrivePdfFile(
            id: 'jpg-1003',
            name: 'Invoice_2026/10/3.jpg',
            webViewLink: 'https://drive.google.com/file/d/jpg-1003/view',
          ),
        ],
        rentacarReservationsByDate: {
          '2026-10-03': ['Z15608'],
        },
        collections: {
          'orders': [
            {
              'id': 'Z15608',
              'date': '2026-10-03',
              'price': '不明',
              'state': 'reserved',
              'capsuleType': 'truck',
              'isLineSent': true,
            },
          ],
          'invoices': [],
          'payment/matched/records': [],
          'payment/unmatched/records': [],
        },
        extractedInvoicesByFileId: {
          'pdf-1003': InvoiceCapsule(
            invoiceDate: '2026-10-03',
            totalAmount: 32000,
            clientName: 'テスト楽団',
          ),
        },
        shiftsByDate: {
          '2026-10-03': ShiftCapsule(
            client: 'テスト楽団',
            date: '2026/10/3',
            eventName: '秋期定期演奏会',
            assignment: '佐藤',
            reserver: '田中',
            id: 'shift-1003',
          ),
        },
      );

      final workflow = DrivePdfReconnectWorkflow.withGateway(gateway);
      final summary = await workflow.run(
        collectionId: 'orders',
        baseUrl: 'https://example.app',
        generateWatermarkImage: true,
        markAsLineSent: true,
      );

      expect(summary.reconnectedCount, 1);
      expect(summary.results.single.action, ReconnectAction.reconnectedToExisting);
      expect(summary.results.single.orderId, 'Z15608');
      expect(gateway.uploadImageCount, 0);
      expect(gateway.savedWrites.length, 1);

      final saved = gateway.savedWrites.single;
      expect(saved['docId'], 'Z15608');
      expect(saved['data']['price'], '32000');
      expect(saved['data']['state'], 'unpaid');
      expect(saved['data']['percentage'], '75%');
      expect(saved['data']['objectName'], '秋期定期演奏会');
      expect(saved['data']['reserver'], '田中');
      expect(saved['data']['isLineSent'], isTrue);
      expect(saved['data']['url'], 'https://example.app/order/Z15608');
      expect(
        saved['data']['pdfUrl'],
        'https://drive.google.com/file/d/pdf-1003/view?usp=drivesdk',
      );
      expect(
        saved['data']['imageUrl'],
        'https://drive.google.com/file/d/jpg-1003/view?usp=drivesdk',
      );
    });

    test('matches order when returnDate equals Invoice_yyyy/mm/dd.pdf filename date even if departure date differs', () async {
      final dictionary = DrivePdfReconnectWorkflow.parseRentacarEmailDictionary([
        '''
予約番号：Z20001
出発日時：2026/10/02 08:00
返却日時：2026/10/03 20:00
''',
      ]);
      expect(dictionary['2026-10-02'], ['Z20001']);
      expect(dictionary['2026-10-03'], ['Z20001']);

      final matched = DrivePdfReconnectWorkflow.findMatchingOrderWithoutPdf(
        ordersDocs: [
          {
            'id': 'Z20001',
            'date': '2026-10-02',
            'returnDate': '2026/10/3 20:00',
            'price': '不明',
            'capsuleType': 'truck',
          },
        ],
        invoice: InvoiceCapsule(
          invoiceDate: '2026-10-03',
          totalAmount: 40000,
        ),
        fileNameDate: '2026-10-03',
      );

      expect(matched?['id'], 'Z20001');
    });

    test('buildReconnectHtmlReport renders summary and escaped item rows', () {
      const summary = ReconnectSummary(
        totalDrivePdfs: 3,
        alreadyLinkedCount: 2,
        orphanedCount: 1,
        results: [
          ReconnectItemResult(
            pdfFile: DrivePdfFile(
              id: 'pdf-1',
              name: 'Invoice_2026/10/3.pdf',
              webViewLink: 'https://drive.google.com/file/d/pdf-1/view',
            ),
            action: ReconnectAction.dryRunMatchedExisting,
            orderId: 'Z15608',
            pdfUrl: 'https://drive.google.com/file/d/pdf-1/view',
            invoiceDate: '2026-10-03',
            reservationNumber: 'Z15608',
            totalAmount: 32000,
          ),
        ],
      );

      final html = DrivePdfReconnectWorkflow.buildReconnectHtmlReport(
        summary,
        dryRun: true,
      );

      expect(html, contains('DRY RUN'));
      expect(html, contains('Invoice_2026/10/3.pdf'));
      expect(html, contains('Z15608'));
      expect(html, contains('¥32000'));
    });

    test('consolidates linked Rent-A-Car child invoice into parent truck capsule and deletes child', () async {
      final gateway = FakeDrivePdfReconnectGateway(
        drivePdfs: [
          DrivePdfFile(
            id: 'pdf-z15608',
            name: 'Invoice_2026/10/3.pdf',
            webViewLink: 'https://drive.google.com/file/d/pdf-z15608/view',
          ),
        ],
        collections: {
          'orders': [
            {
              'id': 'Z15608',
              'date': '2026-10-03',
              'price': '不明',
              'state': 'reserved',
              'capsuleType': 'truck',
              'departureDate': '2026/10/03 08:00',
              'relatedInvoiceIds': ['child-inv-1'],
            },
            {
              'id': 'child-inv-1',
              'date': '2026-10-03',
              'price': '32000',
              'state': 'unpaid',
              'capsuleType': 'invoice',
              'parentOrderId': 'Z15608',
              'pdfUrl': 'https://drive.google.com/file/d/pdf-z15608/view',
              'reconnectedFromDrive': true,
            },
          ],
          'invoices': [],
          'payment/matched/records': [],
          'payment/unmatched/records': [],
        },
      );

      final workflow = DrivePdfReconnectWorkflow.withGateway(gateway);
      final summary = await workflow.run(
        collectionId: 'orders',
        generateWatermarkImage: false,
      );

      expect(summary.consolidatedTruckCount, 1);
      expect(gateway.savedWrites.length, 1);
      expect(gateway.savedWrites.single['docId'], 'Z15608');
      expect(gateway.savedWrites.single['data']['price'], '32000');
      expect(gateway.savedWrites.single['data']['state'], 'unpaid');
      expect(gateway.savedWrites.single['data']['relatedInvoiceIds'], isEmpty);
      expect(
        gateway.savedWrites.single['data']['pdfUrl'],
        'https://drive.google.com/file/d/pdf-z15608/view',
      );
      expect(gateway.deletedDocs, [
        {'collectionId': 'orders', 'docId': 'child-inv-1'},
      ]);
    });

    test('discards older duplicate PDFs with same date and content, keeping only the newest', () async {
      final gateway = FakeDrivePdfReconnectGateway(
        drivePdfs: [
          DrivePdfFile(
            id: 'pdf-old',
            name: 'Invoice_2026/10/3.pdf',
            webViewLink: 'https://drive.google.com/file/d/pdf-old/view',
            modifiedTime: DateTime.utc(2026, 10, 3, 10, 0),
            md5Checksum: 'abc123',
            size: 12000,
          ),
          DrivePdfFile(
            id: 'pdf-new',
            name: 'Invoice_2026/10/3.pdf',
            webViewLink: 'https://drive.google.com/file/d/pdf-new/view',
            modifiedTime: DateTime.utc(2026, 10, 4, 10, 0),
            md5Checksum: 'abc123',
            size: 12000,
          ),
        ],
        collections: {
          'orders': [
            {
              'id': 'Z15608',
              'date': '2026-10-03',
              'pdfUrl': 'https://drive.google.com/file/d/pdf-old/view',
              'capsuleType': 'truck',
            },
          ],
          'invoices': [],
          'payment/matched/records': [],
          'payment/unmatched/records': [],
        },
      );

      final workflow = DrivePdfReconnectWorkflow.withGateway(gateway);
      final summary = await workflow.run(
        collectionId: 'orders',
        generateWatermarkImage: false,
      );

      expect(summary.discardedDuplicatesCount, 1);
      expect(gateway.trashedDriveIds, ['pdf-old']);
      expect(gateway.savedWrites.single['docId'], 'Z15608');
      expect(
        gateway.savedWrites.single['data']['pdfUrl'],
        'https://drive.google.com/file/d/pdf-new/view?usp=drivesdk',
      );
    });

    test('validateOrderCapsules detects malformed capsules and renders them in HTML report', () {
      final issues = DrivePdfReconnectWorkflow.validateOrderCapsules([
        {
          'id': 'broken-inv',
          'capsuleType': 'invoice',
          'parentOrderId': 'missing-parent',
          'state': 'invalid_state',
          'date': '',
          'price': '0',
          'objectName': '',
        },
        {
          'id': 'valid-truck',
          'capsuleType': 'truck',
          'state': 'reserved',
          'date': '2026-10-03',
          'price': '不明',
          'objectName': '定期演奏会',
        },
      ]);

      expect(issues.length, 1);
      expect(issues.single.orderId, 'broken-inv');
      expect(issues.single.severity, 'error');

      final html = DrivePdfReconnectWorkflow.buildReconnectHtmlReport(
        ReconnectSummary(
          totalDrivePdfs: 0,
          alreadyLinkedCount: 0,
          orphanedCount: 0,
          results: const [],
          capsuleIssues: issues,
        ),
        dryRun: true,
      );

      expect(html, contains('Capsule Integrity Check (1)'));
      expect(html, contains('broken-inv'));
      expect(html, contains('parentOrderId (missing-parent)'));
    });

    test('pairs Invoice_2025/12/7.pdf with Invoice_2025/12/7.jpg for orphan without touching already-linked orders', () async {
      final gateway = FakeDrivePdfReconnectGateway(
        drivePdfs: [
          DrivePdfFile(
            id: 'pdf-1206-linked',
            name: 'Invoice_2025/12/6.pdf',
            webViewLink: 'https://drive.google.com/file/d/pdf-1206-linked/view',
          ),
          DrivePdfFile(
            id: 'pdf-1207-orphan',
            name: 'Invoice_2025/12/7.pdf',
            webViewLink: 'https://drive.google.com/file/d/pdf-1207-orphan/view',
          ),
        ],
        driveImages: [
          DrivePdfFile(
            id: 'jpg-1206-linked',
            name: 'Invoice_2025/12/6.jpg',
            webViewLink: 'https://drive.google.com/file/d/jpg-1206-linked/view',
          ),
          DrivePdfFile(
            id: 'jpg-1207-orphan',
            name: 'Invoice_2025/12/7.jpg',
            webViewLink: 'https://drive.google.com/file/d/jpg-1207-orphan/view',
          ),
        ],
        collections: {
          'orders': [
            {
              'id': 'ord-1206',
              'date': '2025-12-06',
              'pdfUrl': 'https://drive.google.com/file/d/pdf-1206-linked/view',
              'capsuleType': 'invoice',
            },
          ],
          'invoices': [],
          'payment/matched/records': [],
          'payment/unmatched/records': [],
        },
        extractedInvoicesByFileId: {
          'pdf-1207-orphan': InvoiceCapsule(
            invoiceDate: '2025-12-07',
            totalAmount: 44000,
            clientName: 'サンプル株式会社',
          ),
        },
      );

      final workflow = DrivePdfReconnectWorkflow.withGateway(gateway);
      final summary = await workflow.run(
        collectionId: 'orders',
        generateWatermarkImage: true,
      );

      expect(summary.alreadyLinkedCount, 1);
      expect(summary.reconnectedCount, 1);
      expect(gateway.uploadImageCount, 0);
      expect(gateway.savedWrites.length, 1);

      // 新規作成注文にも既存 JPG が紐付き、重複アップロードされない
      expect(
        gateway.savedWrites[0]['data']['pdfUrl'],
        'https://drive.google.com/file/d/pdf-1207-orphan/view?usp=drivesdk',
      );
      expect(
        gateway.savedWrites[0]['data']['imageUrl'],
        'https://drive.google.com/file/d/jpg-1207-orphan/view?usp=drivesdk',
      );
    });

    test('runRelinkExistingOrdersFlow independently relinks missing imageUrl for existing orders', () async {
      final gateway = FakeDrivePdfReconnectGateway(
        drivePdfs: [
          DrivePdfFile(
            id: 'pdf-1206-linked',
            name: 'Invoice_2025/12/6.pdf',
            webViewLink: 'https://drive.google.com/file/d/pdf-1206-linked/view',
          ),
        ],
        driveImages: [
          DrivePdfFile(
            id: 'jpg-1206-linked',
            name: 'Invoice_2025/12/6.jpg',
            webViewLink: 'https://drive.google.com/file/d/jpg-1206-linked/view',
          ),
        ],
        collections: {
          'orders': [
            {
              'id': 'ord-1206',
              'date': '2025-12-06',
              'pdfUrl': 'https://drive.google.com/file/d/pdf-1206-linked/view',
              'capsuleType': 'invoice',
            },
          ],
        },
      );

      final workflow = DrivePdfReconnectWorkflow.withGateway(gateway);
      final relinkSummary = await workflow.runRelinkExistingOrdersFlow(
        collectionId: 'orders',
      );

      expect(relinkSummary.scannedOrdersCount, 1);
      expect(relinkSummary.updatedCount, 1);
      expect(relinkSummary.failedCount, 0);
      expect(gateway.savedWrites.length, 1);
      expect(gateway.savedWrites[0]['docId'], 'ord-1206');
      expect(
        gateway.savedWrites[0]['data']['imageUrl'],
        'https://drive.google.com/file/d/jpg-1206-linked/view?usp=drivesdk',
      );
    });
  });
}
