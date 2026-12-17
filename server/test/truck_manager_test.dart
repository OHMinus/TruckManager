import 'dart:io';

import 'package:googleapis/firestore/v1.dart';
import 'package:googleapis/gmail/v1.dart' as gmail;
import 'package:mockito/mockito.dart';
import 'package:path/path.dart' as p;
import 'package:shared/capsules.dart';
import 'package:test/test.dart';
import 'package:truck_manager/services/asset_loader.dart';
import 'package:truck_manager/services/firestore_service.dart';
import 'package:truck_manager/services/gdrive_service.dart';
import 'package:truck_manager/services/mail.dart';
import 'package:truck_manager/services/pdf_service.dart';
import 'package:truck_manager/services/spread_sheet.dart';
import 'package:truck_manager/truck_manager.dart';

class _FakePdfService extends Fake implements PdfService {
  final InvoiceCapsule extractedInvoice;
  final String tmpDir;

  /// 抽出結果テンプレートと一時ディレクトリを指定してフェイク PDF サービスを初期化する。
  ///
  /// - [extractedInvoice]: 抽出結果として返すテンプレート [InvoiceCapsule]。
  /// - [tmpDir]: ダミーの透かし画像を書き出す一時ディレクトリパス。
  _FakePdfService({
    required this.extractedInvoice,
    required this.tmpDir,
  });

  /// テンプレートの [InvoiceCapsule] を複製して返すテスト用スタブ。
  ///
  /// - [sourcePdf]: 読み込み元のPDFファイル（フェイクでは未使用）。
  /// - [amountBorder]: 金額の閾値（フェイクでは未使用）。
  /// 戻り値: [extractedInvoice] を複製した [InvoiceCapsule]。
  @override
  Future<InvoiceCapsule> ExtractInvoiceCapsule(
    File sourcePdf, {
    int amountBorder = 0,
  }) async {
    return InvoiceCapsule(
      clientName: extractedInvoice.clientName,
      myCompany: extractedInvoice.myCompany,
      invoiceDate: extractedInvoice.invoiceDate,
      totalAmount: extractedInvoice.totalAmount,
      invoiceNumber: extractedInvoice.invoiceNumber,
      invoiceImgPath: extractedInvoice.invoiceImgPath,
      relatedOrderId: extractedInvoice.relatedOrderId,
    );
  }

  /// ダミーの透かし入りJPEGファイルを書き出し、画像パスを設定した請求書を返す。
  ///
  /// - [sourcePdf]: 元のPDFファイル。
  /// - [shift]: 透かしに使用するシフト情報。
  /// - [invoice]: 画像パスを設定する対象の [InvoiceCapsule]。
  /// 戻り値: `invoiceImgPath` を設定した [InvoiceCapsule]。
  @override
  Future<InvoiceCapsule> processToJpgWithWatermark(
    File sourcePdf,
    ShiftCapsule shift,
    InvoiceCapsule invoice,
  ) async {
    final imgFile = File(p.join(tmpDir, 'watermarked_${invoice.invoiceDate}.jpg'));
    await imgFile.writeAsBytes([0xFF, 0xD8, 0xFF, 0xD9]);
    invoice.invoiceImgPath = imgFile.path;
    return invoice;
  }
}

class _FakeGDriveService extends Fake implements GDriveService {
  final List<String> uploadedNames = [];

  /// アップロードされたファイル名を記録し、ダミーの Google Drive URL を返す。
  ///
  /// - [name]: アップロードするファイル名。
  /// - [file]: アップロード対象のファイル。
  /// 戻り値: ファイル名を含むダミーの Google Drive URL。
  @override
  Future<String> uploadFile({
    required String name,
    required File file,
  }) async {
    uploadedNames.add(name);
    return 'https://drive.google.com/file/d/fake-$name/view';
  }
}

class _FakeFirestoreService extends FirestoreService {
  final Map<String, Map<String, Map<String, dynamic>>> store;
  final List<Map<String, dynamic>> savedWrites = [];

  /// インメモリのドキュメントマップを指定してフェイク Firestore サービスを初期化する。
  ///
  /// - [store]: コレクションIDをキーとするテスト用ドキュメントストア。
  _FakeFirestoreService(this.store) : super(null, 'test-project', '(default)');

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

  /// ドキュメントをインメモリストアにマージ保存し、書き込み履歴を記録する。
  ///
  /// - [collectionId]: 保存先のコレクションID。
  /// - [docId]: 保存先のドキュメントID。
  /// - [data]: 保存するフィールドデータ。
  /// - [fieldsToDelete]: 削除対象フィールド名一覧（フェイクでは未使用）。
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

class _FakeGmailService implements GmailService {
  final List<gmail.Message> messages;
  final Map<String, gmail.Message> detailsById;
  final Map<String, String?> senderById;
  final List<String> markedAsRead = [];

  /// テスト用メール一覧・詳細・送信者マップを指定してフェイク Gmail サービスを初期化する。
  ///
  /// - [messages]: 検索結果として返すメール一覧。
  /// - [detailsById]: メッセージIDをキーとするメール詳細マップ。
  /// - [senderById]: メッセージIDをキーとする元送信者メールアドレスマップ。
  _FakeGmailService({
    required this.messages,
    this.detailsById = const {},
    this.senderById = const {},
  });

  /// Gmail サービスの初期化を模擬する（何もしない）。
  @override
  Future<void> initialize() async {}

  /// 事前に設定されたメール一覧を返す。
  ///
  /// - [query]: 検索クエリ（フェイクでは未使用）。
  /// 戻り値: フェイクに設定された [gmail.Message] のリスト。
  @override
  Future<List<gmail.Message>> fetchMessageList(String query) async => messages;

  /// 指定されたメッセージIDのメール詳細を返す。
  ///
  /// - [id]: メッセージID。
  /// 戻り値: 対応する [gmail.Message] 詳細。
  @override
  Future<gmail.Message> getMessageDetails(String id) async => detailsById[id]!;

  /// ダミーの PDF ヘッダバイト列を添付ファイルデータとして返す。
  ///
  /// - [messageId]: メッセージID。
  /// - [attachmentId]: 添付ファイルID。
  /// 戻り値: `%PDF` を表すダミーバイト列。
  @override
  Future<List<int>> fetchAttachment(String messageId, String attachmentId) async =>
      [0x25, 0x50, 0x44, 0x46];

  /// 既読化されたメッセージIDを記録する。
  ///
  /// - [id]: 既読にするメッセージID。
  @override
  Future<void> markAsRead(String id) async {
    markedAsRead.add(id);
  }

  /// 指定されたメッセージIDに対応する元送信者メールアドレスを返す。
  ///
  /// - [id]: メッセージID。
  /// 戻り値: 登録済みの送信者メールアドレス、未登録の場合は `null`。
  @override
  Future<String?> GetOriginalSender(String id) async => senderById[id];

  /// メールのプレーンテキスト本文として空文字列を返す。
  ///
  /// - [message]: 対象のメールメッセージ。
  /// 戻り値: 空文字列 `''`。
  @override
  String? getPlainTextBody(gmail.Message message) => '';
}

class _FakeSpreadSheetService extends Fake implements SpreadSheetService {
  final Map<String, ShiftCapsule> shiftsByDate;

  /// 日付文字列をキーとするシフトマップを指定してフェイクを初期化する。
  ///
  /// - [shiftsByDate]: `'YYYY-MM-DD'` 形式の日付をキーとする [ShiftCapsule] マップ。
  _FakeSpreadSheetService(this.shiftsByDate);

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

/// PDF 添付ファイルを持つテスト用の [gmail.Message] を生成する。
///
/// - [id]: メッセージID。
/// - [filename]: 添付PDFのファイル名。
/// 戻り値: PDF 添付パートを含む [gmail.Message]。
gmail.Message _makePdfEmail(String id, String filename) {
  return gmail.Message()
    ..id = id
    ..payload = (gmail.MessagePart()
      ..parts = [
        gmail.MessagePart()
          ..filename = filename
          ..mimeType = 'application/pdf'
          ..body = (gmail.MessagePartBody()..attachmentId = 'att-$id'),
      ]);
}

/// [AppService.runInvoiceSyncWorkflow] の単体テストを実行する。
void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('truck_manager_test_');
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

  group('AppService.runInvoiceSyncWorkflow', () {
    test('exits cleanly when there are no unread invoice emails', () async {
      final pdf = _FakePdfService(
        extractedInvoice: InvoiceCapsule(),
        tmpDir: tempDir.path,
      );
      final drive = _FakeGDriveService();
      final firestore = _FakeFirestoreService({});
      final gmailService = _FakeGmailService(messages: []);
      final spreadsheet = _FakeSpreadSheetService({});

      final service = AppService(
        pdf,
        drive,
        firestore,
        gmailService,
        spreadsheet,
      );

      await service.runInvoiceSyncWorkflow();

      expect(drive.uploadedNames, isEmpty);
      expect(firestore.savedWrites, isEmpty);
      expect(gmailService.markedAsRead, isEmpty);
    });

    test('processes PDF attachment, links parent truck order, and saves invoice',
        () async {
      final pdf = _FakePdfService(
        extractedInvoice: InvoiceCapsule(
          clientName: 'テスト株式会社',
          myCompany: 'ニッポンレンタカー',
          invoiceDate: '2026-11-15',
          totalAmount: 24800,
          invoiceNumber: 'INV-100',
          relatedOrderId: 'T78483',
        ),
        tmpDir: tempDir.path,
      );
      final drive = _FakeGDriveService();
      final firestore = _FakeFirestoreService({
        'orders': {
          'T78483': {
            'id': 'T78483',
            'date': '2026-11-15',
            'objectName': '定期演奏会',
            'reserver': '佐藤',
            'BGColor': '3366CC',
            'capsuleType': 'truck',
            'relatedInvoiceIds': <String>[],
          },
        },
        'invoices': {},
        'user': {
          'u1': {
            'name': '佐藤',
            'address': 'sato@example.com',
            'color': '3366CC',
          },
        },
      });
      final msgMeta = gmail.Message()..id = 'msg-1';
      final gmailService = _FakeGmailService(
        messages: [msgMeta],
        detailsById: {'msg-1': _makePdfEmail('msg-1', 'invoice.pdf')},
        senderById: {'msg-1': 'sato@example.com'},
      );
      final spreadsheet = _FakeSpreadSheetService({
        '2026-11-15': ShiftCapsule(
          client: 'テスト株式会社',
          date: '2026-11-15',
          eventName: '定期演奏会',
          assignment: '山田',
          reserver: '佐藤',
          id: 'shift-1',
        ),
      });

      final service = AppService(
        pdf,
        drive,
        firestore,
        gmailService,
        spreadsheet,
      );

      await service.runInvoiceSyncWorkflow();

      expect(drive.uploadedNames, ['Invoice_2026-11-15.pdf', 'Invoice_2026-11-15.jpg']);
      expect(gmailService.markedAsRead, ['msg-1']);
      expect(firestore.store['invoices']!.length, 1);

      final savedInvoice = firestore.store['invoices']!.values.first;
      expect(savedInvoice['capsuleType'], 'invoice');
      expect(savedInvoice['invoiceCategory'], 'rentacar');
      expect(savedInvoice['parentOrderId'], 'T78483');
      expect(savedInvoice['totalAmount'], 24800);
      expect(savedInvoice['state'], 'unpaid');
      expect(savedInvoice['isLineSent'], isFalse);
      expect(
        savedInvoice['url'],
        'https://cuwo-order-manager.web.app/order/${savedInvoice['id']}',
      );

      final updatedParent = firestore.store['orders']!['T78483']!;
      expect(updatedParent['rentacarInvoiceId'], savedInvoice['id']);
      expect(updatedParent['relatedInvoiceIds'], contains(savedInvoice['id']));
    });

    test('updates existing paid rentacar invoice without reverting to unpaid',
        () async {
      final pdf = _FakePdfService(
        extractedInvoice: InvoiceCapsule(
          myCompany: 'ニッポンレンタカー',
          invoiceDate: '2026-11-15',
          totalAmount: 24800,
          invoiceNumber: 'INV-100',
          relatedOrderId: 'T78483',
        ),
        tmpDir: tempDir.path,
      );
      final drive = _FakeGDriveService();
      final firestore = _FakeFirestoreService({
        'orders': {
          'T78483': {
            'id': 'T78483',
            'date': '2026-11-15',
            'objectName': '定期演奏会',
            'reserver': '佐藤',
            'BGColor': '3366CC',
            'capsuleType': 'truck',
            'relatedInvoiceIds': ['existing-inv-1'],
          },
        },
        'invoices': {
          'existing-inv-1': {
            'id': 'existing-inv-1',
            'parentOrderId': 'T78483',
            'invoiceCategory': 'rentacar',
            'myCompany': 'ニッポンレンタカー',
            'state': 'paid',
            'capsuleType': 'invoice',
          },
        },
        'user': {
          'default': {'name': 'default', 'color': '27ACB2'},
        },
      });
      final msgMeta = gmail.Message()..id = 'msg-2';
      final gmailService = _FakeGmailService(
        messages: [msgMeta],
        detailsById: {'msg-2': _makePdfEmail('msg-2', 'invoice.pdf')},
      );
      final spreadsheet = _FakeSpreadSheetService({});

      final service = AppService(
        pdf,
        drive,
        firestore,
        gmailService,
        spreadsheet,
      );

      await service.runInvoiceSyncWorkflow();

      expect(firestore.store['invoices']!.keys, ['existing-inv-1']);
      final updatedInvoice = firestore.store['invoices']!['existing-inv-1']!;
      expect(updatedInvoice['state'], 'paid');
      expect(updatedInvoice['objectName'], '定期演奏会');
      expect(updatedInvoice['reserver'], '佐藤');
    });
  });
}
