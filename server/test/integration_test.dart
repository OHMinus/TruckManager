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

  /// PDF内容ごとのスタブ請求書マップと一時ディレクトリを指定して初期化する。
  ///
  /// - [invoicesByFileContent]: PDFファイル内容文字列をキーとする [InvoiceCapsule] のマップ。
  /// - [tmpDir]: ダミーの透かし画像を書き出す一時ディレクトリパス。
  _StubPdfService({
    required this.invoicesByFileContent,
    required this.tmpDir,
  });

  /// PDFファイル内容に対応するスタブの [InvoiceCapsule] を複製して返す。
  ///
  /// - [sourcePdf]: 読み込み元のテスト用PDFファイル。
  /// - [amountBorder]: 金額の閾値（スタブでは未使用）。
  /// 戻り値: マップから取得したテンプレートを複製した [InvoiceCapsule]。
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

  /// ダミーのJPEGファイルを生成し、そのパスを請求書に設定して返す。
  ///
  /// - [sourcePdf]: 元のPDFファイル。
  /// - [shift]: 透かし情報として使用するシフトデータ。
  /// - [invoice]: 画像パスを設定する対象の [InvoiceCapsule]。
  /// 戻り値: `invoiceImgPath` を設定した [InvoiceCapsule]。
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
  /// Google Drive へのアップロードを模擬し、ダミーの閲覧URLを返す。
  ///
  /// - [name]: アップロードするファイル名。
  /// - [file]: アップロード対象のファイル。
  /// 戻り値: ファイル名を含むダミーの Google Drive URL。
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

  /// インメモリのドキュメントマップを指定してテスト用 Firestore サービスを初期化する。
  ///
  /// - [store]: コレクションIDをキーとするテスト用ドキュメントストア。
  _InMemoryFirestoreService(this.store)
      : super(null, 'test-project', '(default)');

  /// 指定されたコレクションとドキュメントIDに一致するドキュメントを取得する。
  ///
  /// - [collectionId]: コレクションID。
  /// - [docId]: ドキュメントID。
  /// 戻り値: 存在する場合はドキュメントのコピー、存在しない場合は `null`。
  @override
  Future<Map<String, dynamic>?> getDocument({
    required String collectionId,
    required String docId,
  }) async {
    final doc = store[collectionId]?[docId];
    return doc == null ? null : Map<String, dynamic>.from(doc);
  }

  /// フィールド等値フィルタに一致するドキュメントをインメモリストアから検索する。
  ///
  /// - [collectionId]: 検索対象のコレクションID。
  /// - [filter]: フィールド等値フィルタ。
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

  /// ドキュメントをインメモリストアにマージ保存する。
  ///
  /// - [collectionId]: 保存先のコレクションID。
  /// - [docId]: 保存先のドキュメントID。
  /// - [data]: 保存するフィールドデータ。
  /// - [fieldsToDelete]: 削除対象フィールド名一覧（スタブでは未使用）。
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

  /// テスト用メール一覧・詳細・添付ファイルデータを指定してスタブ Gmail サービスを初期化する。
  ///
  /// - [messages]: 検索結果として返すメール一覧。
  /// - [detailsById]: メッセージIDをキーとするメール詳細マップ。
  /// - [attachmentBytesByMessageId]: メッセージIDをキーとする添付バイト列マップ。
  _StubGmailService({
    required this.messages,
    required this.detailsById,
    required this.attachmentBytesByMessageId,
  });

  /// Gmail サービスの初期化を模擬する（何もしない）。
  @override
  Future<void> initialize() async {}

  /// 事前に設定されたメール一覧を返す。
  ///
  /// - [query]: 検索クエリ（スタブでは未使用）。
  /// 戻り値: スタブに設定された [gmail.Message] のリスト。
  @override
  Future<List<gmail.Message>> fetchMessageList(String query) async => messages;

  /// 指定されたメッセージIDのメール詳細を返す。
  ///
  /// - [id]: メッセージID。
  /// 戻り値: 対応する [gmail.Message] 詳細。
  @override
  Future<gmail.Message> getMessageDetails(String id) async => detailsById[id]!;

  /// 指定されたメッセージの添付ファイルバイト列を返す。
  ///
  /// - [messageId]: メッセージID。
  /// - [attachmentId]: 添付ファイルID（スタブでは未使用）。
  /// 戻り値: 添付ファイルのバイト列。
  @override
  Future<List<int>> fetchAttachment(String messageId, String attachmentId) async =>
      attachmentBytesByMessageId[messageId]!;

  /// メールの既読化を模擬する（何もしない）。
  ///
  /// - [id]: 既読にするメッセージID。
  @override
  Future<void> markAsRead(String id) async {}

  /// 元の送信者メールアドレスとして固定のテストアドレスを返す。
  ///
  /// - [id]: メッセージID。
  /// 戻り値: テスト用メールアドレス `'tanaka@example.com'`。
  @override
  Future<String?> GetOriginalSender(String id) async => 'tanaka@example.com';

  /// メールのプレーンテキスト本文として空文字列を返す。
  ///
  /// - [message]: 対象のメールメッセージ。
  /// 戻り値: 空文字列 `''`。
  @override
  String? getPlainTextBody(gmail.Message message) => '';
}

class _StubSpreadSheetService extends Fake implements SpreadSheetService {
  final Map<String, ShiftCapsule> shiftsByDate;

  /// 日付文字列をキーとするシフトマップを指定してスタブを初期化する。
  ///
  /// - [shiftsByDate]: `'YYYY-MM-DD'` 形式の日付をキーとする [ShiftCapsule] マップ。
  _StubSpreadSheetService(this.shiftsByDate);

  /// 指定された日付に対応するトラックシフトデータを返す。
  ///
  /// - [date]: 検索対象の日付。
  /// 戻り値: 該当する [ShiftCapsule]、存在しない場合は `null`。
  @override
  Future<ShiftCapsule?> retriveTruckData(DateTime date) async {
    final key =
        '${date.year.toString().padLeft(4, '0')}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
    return shiftsByDate[key];
  }
}

class _CapturingLineNotifyService extends Fake implements LineNotifyService {
  final List<OrderCapsule> capturedOrders = [];

  /// 送信された注文をキャプチャし、各注文を送信済み状態にして返す。
  ///
  /// - [orders]: 送信対象の [OrderCapsule] リスト。
  /// - [altTexts]: ステータス別の代替テキストマップ。
  /// 戻り値: `isLineSent` を `true` に更新した [OrderCapsule] リスト。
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

/// PDF 添付ファイルを持つテスト用の [gmail.Message] を生成する。
///
/// - [id]: メッセージID。
/// - [filename]: 添付PDFのファイル名。
/// 戻り値: PDF 添付パートを含む [gmail.Message]。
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

/// Gmail 請求書同期から LINE Flex バブル生成までの統合テストを実行する。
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
