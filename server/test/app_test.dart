import 'package:googleapis/firestore/v1.dart';
import 'package:mockito/mockito.dart';
import 'package:shared/capsules.dart';
import 'package:test/test.dart';
import 'package:truck_manager/app.dart';
import 'package:truck_manager/drive_pdf_reconnect_workflow.dart';
import 'package:truck_manager/payment_sync_workflow.dart';
import 'package:truck_manager/rentacar_workflow.dart';
import 'package:truck_manager/services/asset_loader.dart';
import 'package:truck_manager/services/firestore_service.dart';
import 'package:truck_manager/services/line.dart';
import 'package:truck_manager/truck_manager.dart';

class _FakeAppService extends Fake implements AppService {
  int runCount = 0;

  @override
  Future<void> runInvoiceSyncWorkflow() async {
    runCount++;
  }
}

class _FakeRentACarWorkflow extends Fake implements RentACarWorkflow {
  int runCount = 0;

  @override
  Future<void> run() async {
    runCount++;
  }
}

class _FakePaymentSyncWorkflow extends Fake implements PaymentSyncWorkflow {
  String? lastMailQuery;
  int runCount = 0;

  @override
  Future<void> run({String? mailQuery}) async {
    runCount++;
    lastMailQuery = mailQuery;
  }
}

class _FakeDrivePdfReconnectWorkflow extends Fake
    implements DrivePdfReconnectWorkflow {
  bool? lastDryRun;

  @override
  Future<ReconnectSummary> run({
    String? folderId,
    String? collectionId,
    String? invoicesCollectionId,
    List<String>? extraCollectionsToScan,
    String? baseUrl,
    String? tmpDirPath,
    bool dryRun = false,
    bool generateWatermarkImage = true,
    bool markAsLineSent = true,
    bool verifyPdfPrices = true,
    PriceMismatchResolver? onPriceMismatch,
  }) async {
    lastDryRun = dryRun;
    return const ReconnectSummary(
      totalDrivePdfs: 0,
      alreadyLinkedCount: 0,
      orphanedCount: 0,
      results: [],
    );
  }
}

class _FakeFirestoreService extends FirestoreService {
  final Map<String, Map<String, Map<String, dynamic>>> store;
  final List<Map<String, dynamic>> savedWrites = [];

  _FakeFirestoreService(this.store) : super(null, 'test-project', '(default)');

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
      if (val.booleanValue != null) {
        return doc[fieldPath] == val.booleanValue;
      }
      if (val.stringValue != null) {
        return doc[fieldPath]?.toString() == val.stringValue;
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
    savedWrites.add({
      'collectionId': collectionId,
      'docId': docId,
      'data': Map<String, dynamic>.from(data),
    });
    store.putIfAbsent(collectionId, () => {});
    final existing = store[collectionId]![docId] ?? <String, dynamic>{};
    store[collectionId]![docId] = {...existing, ...data};
  }
}

class _FakeLineNotifyService extends Fake implements LineNotifyService {
  final List<List<OrderCapsule>> sentBatches = [];

  @override
  Future<List<OrderCapsule>> SendUnsentOrders(
    List<OrderCapsule> orders, {
    Map<State, String>? altTexts,
  }) async {
    sentBatches.add(List<OrderCapsule>.from(orders));
    for (final order in orders) {
      order.isLineSent = true;
    }
    return orders;
  }
}

void main() {
  tearDown(() {
    AssetLoader.testOverrides = null;
    AssetLoader.testDebugOverride = null;
  });

  group('App workflow delegation', () {
    test('delegates workflow methods to injected services', () async {
      final appService = _FakeAppService();
      final rentACar = _FakeRentACarWorkflow();
      final paymentSync = _FakePaymentSyncWorkflow();
      final reconnect = _FakeDrivePdfReconnectWorkflow();
      final firestore = _FakeFirestoreService({});
      final line = _FakeLineNotifyService();

      final app = App(
        appService,
        rentACar,
        paymentSync,
        reconnect,
        firestore,
        line,
      );

      await app.runInvoiceSyncWorkflow();
      await app.runRentACarWorkflow();
      await app.runPaymentSyncWorkflow(mailQuery: 'label:bank');
      final summary = await app.runDrivePdfReconnectWorkflow(dryRun: true);

      expect(appService.runCount, 1);
      expect(rentACar.runCount, 1);
      expect(paymentSync.runCount, 1);
      expect(paymentSync.lastMailQuery, 'label:bank');
      expect(reconnect.lastDryRun, isTrue);
      expect(summary.failedCount, 0);
    });
  });

  group('App.sendUnsentOrders', () {
    test('does nothing when no unsent orders exist', () async {
      AssetLoader.testOverrides = {
        'FIRESTORE_COLLECTION': 'orders',
        'FIRESTORE_INVOICES_COLLECTION': 'invoices',
        'BASE_URL': 'https://example.app',
      };
      AssetLoader.testDebugOverride = false;

      final firestore = _FakeFirestoreService({
        'orders': {
          'ord-1': {
            'id': 'ord-1',
            'state': 'reserved',
            'isLineSent': true,
          },
        },
        'invoices': {},
      });
      final line = _FakeLineNotifyService();

      final app = App(
        _FakeAppService(),
        _FakeRentACarWorkflow(),
        _FakePaymentSyncWorkflow(),
        _FakeDrivePdfReconnectWorkflow(),
        firestore,
        line,
      );

      await app.sendUnsentOrders();

      expect(line.sentBatches, isEmpty);
      expect(firestore.savedWrites, isEmpty);
    });

    test('backfills missing url and BGColor and marks orders as sent', () async {
      AssetLoader.testOverrides = {
        'FIRESTORE_COLLECTION': 'orders',
        'FIRESTORE_INVOICES_COLLECTION': 'invoices',
        'BASE_URL': 'https://cuwo-order-manager.web.app/',
      };
      AssetLoader.testDebugOverride = false;

      final firestore = _FakeFirestoreService({
        'orders': {
          'truck-1': {
            'id': 'truck-1',
            'state': 'reserved',
            'date': '2026-11-10',
            'price': '0',
            'objectName': '秋合宿',
            'reserver': '田中',
            'BGColor': '3366CC',
            'url': 'https://cuwo-order-manager.web.app/order/truck-1',
            'isLineSent': true,
            'capsuleType': 'truck',
          },
        },
        'invoices': {
          'inv-1': {
            'id': 'inv-1',
            'state': 'unpaid',
            'percentage': '75%',
            'date': '2026-11-10',
            'price': '24000',
            'objectName': '秋合宿',
            'reserver': '',
            'BGColor': '',
            'url': '',
            'parentOrderId': 'truck-1',
            'isLineSent': false,
            'capsuleType': 'invoice',
          },
        },
        'user': {
          'default': {'name': 'default', 'color': '27ACB2'},
        },
      });
      final line = _FakeLineNotifyService();

      final app = App(
        _FakeAppService(),
        _FakeRentACarWorkflow(),
        _FakePaymentSyncWorkflow(),
        _FakeDrivePdfReconnectWorkflow(),
        firestore,
        line,
      );

      await app.sendUnsentOrders();

      expect(line.sentBatches, hasLength(1));
      expect(line.sentBatches.first, hasLength(1));
      final sent = line.sentBatches.first.first;
      expect(sent.id, 'inv-1');
      expect(sent.url, 'https://cuwo-order-manager.web.app/order/inv-1');
      expect(sent.BGColor, isNotEmpty);

      expect(firestore.savedWrites, hasLength(1));
      final write = firestore.savedWrites.first;
      expect(write['collectionId'], 'invoices');
      expect(write['docId'], 'inv-1');
      expect(write['data']['isLineSent'], isTrue);
      expect(
        write['data']['url'],
        'https://cuwo-order-manager.web.app/order/inv-1',
      );
      expect(write['data']['BGColor'], sent.BGColor);
    });
  });
}
