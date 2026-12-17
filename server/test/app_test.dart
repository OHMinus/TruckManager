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

  /// 請求書同期ワークフローの呼び出し回数を記録するテスト用スタブ。
  @override
  Future<void> runInvoiceSyncWorkflow() async {
    runCount++;
  }
}

class _FakeRentACarWorkflow extends Fake implements RentACarWorkflow {
  int runCount = 0;

  /// レンタカーワークフローの呼び出し回数を記録するテスト用スタブ。
  @override
  Future<void> run() async {
    runCount++;
  }
}

class _FakePaymentSyncWorkflow extends Fake implements PaymentSyncWorkflow {
  String? lastMailQuery;
  int runCount = 0;

  /// 入金同期ワークフローの呼び出し回数とクエリを記録するテスト用スタブ。
  ///
  /// - [mailQuery]: 実行時に渡されたメール検索クエリ。
  @override
  Future<void> run({String? mailQuery}) async {
    runCount++;
    lastMailQuery = mailQuery;
  }
}

class _FakeDrivePdfReconnectWorkflow extends Fake
    implements DrivePdfReconnectWorkflow {
  bool? lastDryRun;

  /// Drive PDF 再紐付けワークフローの実行を模擬し、空のサマリーを返す。
  ///
  /// - [folderId]: 対象の Drive フォルダID。
  /// - [collectionId]: 注文コレクションID。
  /// - [invoicesCollectionId]: 請求書コレクションID。
  /// - [extraCollectionsToScan]: 追加スキャン対象コレクションID一覧。
  /// - [baseUrl]: 注文詳細のベースURL。
  /// - [tmpDirPath]: 一時作業ディレクトリパス。
  /// - [dryRun]: ドライラン実行フラグ。
  /// - [generateWatermarkImage]: 透かし画像生成フラグ。
  /// - [markAsLineSent]: LINE送信済みマーク付与フラグ。
  /// - [verifyPdfPrices]: PDF 金額検証フラグ。
  /// - [onPriceMismatch]: 金額不一致時の解決コールバック。
  /// 戻り値: 件数 0 の [ReconnectSummary]。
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

  /// インメモリのコレクションマップを指定してフェイク Firestore サービスを初期化する。
  ///
  /// - [store]: コレクションIDをキーとするテスト用ドキュメントストア。
  _FakeFirestoreService(this.store) : super(null, 'test-project', '(default)');

  /// 指定コレクションからドキュメントを取得する。
  ///
  /// - [collectionId]: コレクションID。
  /// - [docId]: ドキュメントID。
  /// 戻り値: ドキュメントが存在する場合はそのコピー、存在しない場合は `null`。
  @override
  Future<Map<String, dynamic>?> getDocument({
    required String collectionId,
    required String docId,
  }) async {
    final doc = store[collectionId]?[docId];
    return doc == null ? null : Map<String, dynamic>.from(doc);
  }

  /// 指定されたフィルタ条件に一致するドキュメントをインメモリストアから検索する。
  ///
  /// - [collectionId]: 検索対象のコレクションID。
  /// - [filter]: フィールド等値フィルタ条件。
  /// - [limit]: 取得件数の上限。
  /// 戻り値: 条件に一致したドキュメントのマップリスト。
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

  /// ドキュメントをインメモリストアにマージ保存し、書き込み履歴を記録する。
  ///
  /// - [collectionId]: 保存先のコレクションID。
  /// - [docId]: 保存先のドキュメントID。
  /// - [data]: 保存するフィールドデータ。
  /// - [fieldsToDelete]: 削除対象フィールド名一覧（フェイク実装では未使用）。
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

  /// 未送信注文の送信を記録し、各注文を送信済み状態に更新して返す。
  ///
  /// - [orders]: 送信対象の [OrderCapsule] リスト。
  /// - [altTexts]: ステータス別の代替テキストマップ。
  /// 戻り値: `isLineSent` を `true` に更新した [OrderCapsule] リスト。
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

/// [App] のワークフロー委譲および未送信注文通知処理の単体テストを実行する。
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
