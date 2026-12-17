import 'dart:convert';
import 'dart:io';

import 'package:googleapis/firestore/v1.dart';
import 'package:googleapis/gmail/v1.dart' as gmail;
import 'package:mockito/mockito.dart';
import 'package:path/path.dart' as p;
import 'package:shared/capsules.dart';
import 'package:test/test.dart';
import 'package:truck_manager/app.dart';
import 'package:truck_manager/drive_pdf_reconnect_workflow.dart';
import 'package:truck_manager/payment_sync_workflow.dart';
import 'package:truck_manager/rentacar_workflow.dart';
import 'package:truck_manager/services/asset_loader.dart';
import 'package:truck_manager/services/firestore_service.dart';
import 'package:truck_manager/services/gdrive_service.dart';
import 'package:truck_manager/services/line.dart';
import 'package:truck_manager/services/mail.dart';
import 'package:truck_manager/services/pdf_service.dart';
import 'package:truck_manager/services/spread_sheet.dart';
import 'package:truck_manager/truck_manager.dart';

class _StubPdfService extends Fake implements PdfService {
  final Map<String, InvoiceCapsule> invoicesByFileContent;
  final String tmpDir;
  int _counter = 0;

  _StubPdfService({
    required this.invoicesByFileContent,
    required this.tmpDir,
  });

  @override
  Future<InvoiceCapsule> ExtractInvoiceCapsule(
    File sourcePdf, {
    int amountBorder = 0,
  }) async {
    final key = await sourcePdf.readAsString();
    final template = invoicesByFileContent[key]!;
    return InvoiceCapsule(
      clientName: template.clientName,
      myCompany: template.myCompany,
      invoiceDate: template.invoiceDate,
      totalAmount: template.totalAmount,
      invoiceNumber: template.invoiceNumber,
      relatedOrderId: template.relatedOrderId,
    );
  }

  @override
  Future<InvoiceCapsule> processToJpgWithWatermark(
    File sourcePdf,
    ShiftCapsule shift,
    InvoiceCapsule invoice,
  ) async {
    _counter++;
    final imgFile = File(p.join(tmpDir, 'edited_$_counter.jpg'));
    await imgFile.writeAsBytes([0xFF, 0xD8, 0xFF, 0xD9]);
    invoice.invoiceImgPath = imgFile.path;
    return invoice;
  }
}

class _StubGDriveService extends Fake implements GDriveService {
  @override
  Future<String> uploadFile({
    required String name,
    required File file,
  }) async {
    return 'https://drive.google.com/file/d/$name/view';
  }
}

class _InMemoryFirestoreService extends FirestoreService {
  final Map<String, Map<String, Map<String, dynamic>>> store;

  _InMemoryFirestoreService(this.store)
      : super(null, 'test-project', '(default)');

  @override
  Future<Map<String, dynamic>?> getDocument({
    required String collectionId,
    required String docId,
  }) async {
    final doc = store[collectionId]?[docId];
    return doc == null ? null : Map<String, dynamic>.from(doc);
  }

  @override
  Future<List<Map<String, dynamic>>> queryDocuments({
    required String collectionId,
    required Filter filter,
    int? limit,
  }) async {
    final docs = store[collectionId]?.values ?? const Iterable.empty();
    final fieldPath = filter.fieldFilter?.field?.fieldPath;
    final val = filter.fieldFilter?.value;
    if (fieldPath == null || val == null) return [];

    final matched = docs.where((doc) {
      if (val.stringValue != null) {
        return doc[fieldPath]?.toString() == val.stringValue;
      }
      if (val.booleanValue != null) {
        return doc[fieldPath] == val.booleanValue;
      }
      return false;
    }).map((d) => Map<String, dynamic>.from(d)).toList();

    if (limit != null && matched.length > limit) {
      return matched.sublist(0, limit);
    }
    return matched;
  }

  @override
  Future<void> saveDocument({
    required String collectionId,
    required String docId,
    required Map<String, dynamic> data,
    List<String> fieldsToDelete = const [],
  }) async {
    store.putIfAbsent(collectionId, () => {});
    final existing = store[collectionId]![docId] ?? <String, dynamic>{};
    store[collectionId]![docId] = {...existing, ...data};
  }
}

class _StubGmailService implements GmailService {
  final List<gmail.Message> messages;
  final Map<String, gmail.Message> detailsById;
  final Map<String, List<int>> attachmentBytesByMessageId;

  _StubGmailService({
    required this.messages,
    required this.detailsById,
    required this.attachmentBytesByMessageId,
  });

  @override
  Future<void> initialize() async {}

  @override
  Future<List<gmail.Message>> fetchMessageList(String query) async => messages;

  @override
  Future<gmail.Message> getMessageDetails(String id) async => detailsById[id]!;

  @override
  Future<List<int>> fetchAttachment(String messageId, String attachmentId) async =>
      attachmentBytesByMessageId[messageId]!;

  @override
  Future<void> markAsRead(String id) async {}

  @override
  Future<String?> GetOriginalSender(String id) async => 'tanaka@example.com';

  @override
  String? getPlainTextBody(gmail.Message message) => '';
}

class _StubSpreadSheetService extends Fake implements SpreadSheetService {
  final Map<String, ShiftCapsule> shiftsByDate;

  _StubSpreadSheetService(this.shiftsByDate);

  @override
  Future<ShiftCapsule?> retriveTruckData(DateTime date) async {
    final key =
        '${date.year.toString().padLeft(4, '0')}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
    return shiftsByDate[key];
  }
}

class _CapturingLineNotifyService extends Fake implements LineNotifyService {
  final List<OrderCapsule> capturedOrders = [];

  @override
  Future<List<OrderCapsule>> SendUnsentOrders(
    List<OrderCapsule> orders, {
    Map<State, String>? altTexts,
  }) async {
    capturedOrders.addAll(orders);
    for (final order in orders) {
      order.isLineSent = true;
    }
    return orders;
  }
}

class _NoopRentACarWorkflow extends Fake implements RentACarWorkflow {}

class _NoopPaymentSyncWorkflow extends Fake implements PaymentSyncWorkflow {}

class _NoopDrivePdfReconnectWorkflow extends Fake
    implements DrivePdfReconnectWorkflow {}

gmail.Message _buildEmailDetail(String id, String filename) {
  return gmail.Message()
    ..id = id
    ..payload = (gmail.MessagePart()
      ..parts = [
        gmail.MessagePart()
          ..mimeType = 'application/pdf'
          ..filename = filename
          ..body = (gmail.MessagePartBody()..attachmentId = 'att-$id'),
      ]);
}

void main() {
  late Directory tempDir;
  late String bubbleBaseStr;

  setUpAll(() async {
    final templateStr = await File('assets/template.json').readAsString();
    final fullTemplate = jsonDecode(templateStr) as Map<String, dynamic>;
    bubbleBaseStr = jsonEncode(fullTemplate['contents'][0]);
  });

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('integration_test_');
    AssetLoader.testOverrides = {
      'BASE_URL': 'https://cuwo-order-manager.web.app',
      'TMP_DIR': tempDir.path,
      'FIRESTORE_COLLECTION': 'orders',
      'FIRESTORE_INVOICES_COLLECTION': 'invoices',
      'TARGET': 'ニッポンレンタカー',
    };
    AssetLoader.testDebugOverride = false;
  });

  tearDown(() async {
    AssetLoader.testOverrides = null;
    AssetLoader.testDebugOverride = null;
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('Integration Test with Mock Data', () {
    test('syncs invoices from Gmail and builds valid LINE Flex bubbles',
        () async {
      final firestore = _InMemoryFirestoreService({
        'orders': {},
        'invoices': {},
        'user': {
          'u1': {
            'name': '田中',
            'address': 'tanaka@example.com',
            'color': '27ACB2',
          },
        },
      });

      final pdfService = _StubPdfService(
        tmpDir: tempDir.path,
        invoicesByFileContent: {
          'PDF_1': InvoiceCapsule(
            myCompany: 'ニッポンレンタカー',
            invoiceDate: '2026-05-20',
            totalAmount: 50000,
            invoiceNumber: 'INV-001',
          ),
          'PDF_2': InvoiceCapsule(
            myCompany: 'ニッポンレンタカー',
            invoiceDate: '2026-05-21',
            totalAmount: 32000,
            invoiceNumber: 'INV-002',
          ),
        },
      );

      final gmailService = _StubGmailService(
        messages: [
          gmail.Message()..id = 'm1',
          gmail.Message()..id = 'm2',
        ],
        detailsById: {
          'm1': _buildEmailDetail('m1', 'invoice1.pdf'),
          'm2': _buildEmailDetail('m2', 'invoice2.pdf'),
        },
        attachmentBytesByMessageId: {
          'm1': utf8.encode('PDF_1'),
          'm2': utf8.encode('PDF_2'),
        },
      );

      final spreadsheet = _StubSpreadSheetService({
        '2026-05-20': ShiftCapsule(
          client: 'CUWO',
          date: '2026-05-20',
          eventName: 'テスト運搬1',
          assignment: 'Truck-A',
          reserver: '田中',
          id: 's1',
        ),
        '2026-05-21': ShiftCapsule(
          client: 'CUWO',
          date: '2026-05-21',
          eventName: 'テスト運搬2',
          assignment: 'Truck-B',
          reserver: '田中',
          id: 's2',
        ),
      });

      final appService = AppService(
        pdfService,
        _StubGDriveService(),
        firestore,
        gmailService,
        spreadsheet,
      );
      final lineService = _CapturingLineNotifyService();
      final app = App(
        appService,
        _NoopRentACarWorkflow(),
        _NoopPaymentSyncWorkflow(),
        _NoopDrivePdfReconnectWorkflow(),
        firestore,
        lineService,
      );

      await app.runInvoiceSyncWorkflow();
      await app.sendUnsentOrders();

      expect(lineService.capturedOrders, hasLength(2));

      final bubbles = lineService.capturedOrders
          .map(
            (order) => LineNotifyService.buildOrderBubble(
              order,
              bubbleBaseStr,
              baseUrl: 'https://cuwo-order-manager.web.app',
            ),
          )
          .toList();

      expect(bubbles, hasLength(2));

      final firstBubble = bubbles.first;
      final headerContents = firstBubble['header']['contents'] as List<dynamic>;
      final statusText = headerContents[0]['text'] as String;
      expect(statusText, StateJp[State.unpaid]);
      expect(statusText, isNot('unpaid'));
      expect(
        firstBubble['header']['backgroundColor'],
        matches(RegExp(r'^#[0-9A-F]{6}$')),
      );

      final bodyContents = firstBubble['body']['contents'] as List<dynamic>;
      final buttons = bodyContents.where((e) => e['type'] == 'button').toList();
      expect(buttons, hasLength(1));
      expect(
        buttons.first['action']['uri'],
        startsWith('https://cuwo-order-manager.web.app/order/'),
      );

      // Firestore 上も送信済みフラグが立っていることを確認
      for (final doc in firestore.store['invoices']!.values) {
        expect(doc['isLineSent'], isTrue);
      }
    });
  });
}
