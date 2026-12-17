import 'dart:io';
import 'package:shared/capsules.dart';
import 'package:test/test.dart';
import 'package:truck_manager/drive_pdf_reconnect_workflow.dart';
import 'package:truck_manager/services/gdrive_service.dart';
import 'package:truck_manager/services/pdf_service.dart';

class FakeDrivePdfReconnectGateway implements DrivePdfReconnectGateway {
  final List<DrivePdfFile> drivePdfs;
  final List<DrivePdfFile> driveImages;
  final Map<String, List<String>> rentacarReservationsByDate;
  final Map<String, List<Map<String, dynamic>>> collections;
  final Map<String, InvoiceCapsule> extractedInvoicesByFileId;
  final Map<String, MechanicalOcrResult> mechanicalOcrByFileId;
  final Map<String, ShiftCapsule> shiftsByDate;
  final Set<String> failingFileIds;

  final List<String> ensuredPublicIds = [];
  final List<Map<String, dynamic>> savedWrites = [];
  final List<Map<String, String>> deletedDocs = [];
  final List<String> trashedDriveIds = [];
  int uploadImageCount = 0;

  /// テスト用の擬似ゲートウェイを生成する。
  ///
  /// - [drivePdfs]: Google Drive 上の PDF ファイル一覧。
  /// - [driveImages]: Google Drive 上の画像ファイル一覧。
  /// - [rentacarReservationsByDate]: 日付ごとのレンタカー予約番号辞書。
  /// - [collections]: Firestore コレクション名ごとのドキュメント一覧。
  /// - [extractedInvoicesByFileId]: ファイル ID ごとの請求書抽出結果。
  /// - [mechanicalOcrByFileId]: ファイル ID ごとの機械 OCR 結果。
  /// - [shiftsByDate]: 日付キーごとのシフト情報。
  /// - [failingFileIds]: ダウンロード失敗をシミュレートするファイル ID の集合。
  FakeDrivePdfReconnectGateway({
    required this.drivePdfs,
    this.driveImages = const [],
    this.rentacarReservationsByDate = const {},
    required this.collections,
    this.extractedInvoicesByFileId = const {},
    this.mechanicalOcrByFileId = const {},
    this.shiftsByDate = const {},
    this.failingFileIds = const {},
  });

  /// 指定フォルダまたは全体から PDF ファイル一覧を取得する。
  ///
  /// - [folderId]: 絞り込み対象のフォルダ ID。省略または空の場合は全件を返す。
  /// 戻り値: 条件に一致する [DrivePdfFile] のリスト。
  @override
  Future<List<DrivePdfFile>> listPdfFiles({String? folderId}) async {
    if (folderId == null || folderId.isEmpty) return drivePdfs;
    return drivePdfs.where((f) => f.parents.contains(folderId)).toList();
  }

  /// 指定フォルダまたは全体から画像ファイル一覧を取得する。
  ///
  /// - [folderId]: 絞り込み対象のフォルダ ID。省略または空の場合は全件を返す。
  /// 戻り値: 条件に一致する [DrivePdfFile] のリスト。
  @override
  Future<List<DrivePdfFile>> listImageFiles({String? folderId}) async {
    if (folderId == null || folderId.isEmpty) return driveImages;
    return driveImages.where((f) => f.parents.contains(folderId)).toList();
  }

  /// 日付ごとのレンタカー予約番号辞書を返す。
  ///
  /// 戻り値: 日付文字列をキー、予約番号リストを値とするマップ。
  @override
  Future<Map<String, List<String>>> fetchRentacarReservationDictionary() async {
    return rentacarReservationsByDate;
  }

  /// 指定ファイルの公開閲覧リンクを確定し、対象 ID を記録する。
  ///
  /// - [fileId]: 公開設定を行う Google Drive ファイル ID。
  /// 戻り値: 生成された Google Drive 閲覧用 URL。
  @override
  Future<String> ensurePublicWebViewLink(String fileId) async {
    ensuredPublicIds.add(fileId);
    return 'https://drive.google.com/file/d/$fileId/view?usp=drivesdk';
  }

  /// 指定した PDF ファイルを擬似的にダウンロードし、保存先へダミーの PDF ヘッダを書き込む。
  ///
  /// - [fileId]: ダウンロード対象の Google Drive ファイル ID。
  /// - [destination]: 書き込み先のローカルファイル。
  /// 戻り値: 書き込み完了後の [destination]。
  /// 例外: [fileId] が [failingFileIds] に含まれる場合に [Exception] をスローする。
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

  /// 指定コレクション内の全ドキュメントを複製して返す。
  ///
  /// - [collectionId]: 取得対象の Firestore コレクション ID。
  /// 戻り値: ドキュメントデータのマップ一覧。
  @override
  Future<List<Map<String, dynamic>>> listAllDocuments(String collectionId) async {
    return List<Map<String, dynamic>>.from(
      (collections[collectionId] ?? const []).map(
        (d) => Map<String, dynamic>.from(d),
      ),
    );
  }

  /// ローカル PDF ファイル名からファイル ID を特定し、対応する請求書カプセルを返す。
  ///
  /// - [pdfFile]: 解析対象のローカル PDF ファイル。
  /// 戻り値: 登録済みの [InvoiceCapsule]。未登録の場合は空の [InvoiceCapsule]。
  @override
  Future<InvoiceCapsule> extractInvoiceCapsule(File pdfFile) async {
    final fileName = pdfFile.uri.pathSegments.last;
    final fileId = fileName.replaceAll('.pdf', '').replaceFirst('verify_', '');
    return extractedInvoicesByFileId[fileId] ?? InvoiceCapsule();
  }

  /// ローカル PDF ファイルに対する機械 OCR の擬似結果を返す。
  ///
  /// - [pdfFile]: OCR 対象のローカル PDF ファイル。
  /// - [enableTesseractFallback]: Tesseract フォールバックを有効にするかどうかのフラグ。
  /// 戻り値: 登録済みの [MechanicalOcrResult]、または抽出済み請求書から生成したフォールバック結果。
  @override
  Future<MechanicalOcrResult> extractInvoiceMechanical(
    File pdfFile, {
    bool enableTesseractFallback = true,
  }) async {
    final fileName = pdfFile.uri.pathSegments.last;
    final fileId = fileName.replaceAll('.pdf', '').replaceFirst('verify_', '');
    final override = mechanicalOcrByFileId[fileId];
    if (override != null) return override;
    final fallback = extractedInvoicesByFileId[fileId] ?? InvoiceCapsule();
    return MechanicalOcrResult(
      invoice: fallback,
      method: fallback.totalAmount > 0 ? 'pdftotext' : 'none',
      rawText: fallback.totalAmount > 0
          ? 'お支払い総合計 ¥${fallback.totalAmount}'
          : '',
      matchedAmountLines: fallback.totalAmount > 0
          ? ['お支払い総合計 ¥${fallback.totalAmount}']
          : const [],
    );
  }

  /// 指定日付に対応するシフト情報を取得する。
  ///
  /// - [date]: 検索対象の日付。
  /// 戻り値: 該当する [ShiftCapsule]。存在しない場合は `null`。
  @override
  Future<ShiftCapsule?> retrieveShift(DateTime date) async {
    final key =
        '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
    return shiftsByDate[key];
  }

  /// PDF から透かし入り JPG を生成する処理のスタブとして請求書カプセルをそのまま返す。
  ///
  /// - [pdfFile]: 変換元の PDF ファイル。
  /// - [shift]: 透かし生成に用いるシフト情報。
  /// - [invoice]: 処理対象の請求書カプセル。
  /// 戻り値: 引数で受け取った [invoice]。
  @override
  Future<InvoiceCapsule> processToJpgWithWatermark(
    File pdfFile,
    ShiftCapsule shift,
    InvoiceCapsule invoice,
  ) async {
    return invoice;
  }

  /// 画像アップロード回数を加算し、ダミーのアップロード先 URL を返す。
  ///
  /// - [name]: アップロードする画像ファイル名。
  /// - [file]: アップロード対象の画像ファイル。
  /// 戻り値: ダミーの Google Drive 閲覧用 URL。
  @override
  Future<String> uploadImage({required String name, required File file}) async {
    uploadImageCount++;
    return 'https://drive.google.com/file/d/uploaded-img/view';
  }

  /// ドキュメントの保存操作を [savedWrites] に記録する。
  ///
  /// - [collectionId]: 保存先の Firestore コレクション ID。
  /// - [docId]: 保存対象のドキュメント ID。
  /// - [data]: 保存するフィールドデータ。
  /// - [fieldsToDelete]: 削除指定するフィールド名のリスト。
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
      'fieldsToDelete': List<String>.from(fieldsToDelete),
    });
  }

  /// ドキュメントの削除操作を [deletedDocs] に記録する。
  ///
  /// - [collectionId]: 削除対象の Firestore コレクション ID。
  /// - [docId]: 削除対象のドキュメント ID。
  @override
  Future<void> deleteDocument({
    required String collectionId,
    required String docId,
  }) async {
    deletedDocs.add({'collectionId': collectionId, 'docId': docId});
  }

  /// Google Drive ファイルのゴミ箱移動操作を [trashedDriveIds] に記録する。
  ///
  /// - [fileId]: ゴミ箱へ移動する Google Drive ファイル ID。
  @override
  Future<void> trashDriveFile(String fileId) async {
    trashedDriveIds.add(fileId);
  }
}

/// [DrivePdfReconnectWorkflow] のヘルパーおよび実行フロー全体を検証するテストスイートを実行する。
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
        invoicesCollectionId: 'invoices',
        baseUrl: 'https://example.app',
        generateWatermarkImage: false,
        verifyPdfPrices: false,
      );

      expect(summary.totalDrivePdfs, 4);
      expect(summary.alreadyLinkedCount, 2);
      expect(summary.orphanedCount, 2);
      expect(summary.migratedToInvoicesCount, 2);
      expect(summary.reconnectedCount, 2);
      expect(summary.failedCount, 0);

      expect(
        gateway.ensuredPublicIds,
        containsAll(['orphan-match-existing', 'orphan-create-new']),
      );

      final migratedWrite = gateway.savedWrites
          .firstWhere((w) => w['collectionId'] == 'invoices' && w['docId'] == 'ord-existing-no-pdf');
      expect(migratedWrite['data']['capsuleType'], 'invoice');
      expect(
        gateway.deletedDocs,
        contains(equals({'collectionId': 'orders', 'docId': 'ord-existing-no-pdf'})),
      );

      final matchedWrite = gateway.savedWrites.lastWhere(
          (w) => w['collectionId'] == 'invoices' && w['docId'] == 'ord-existing-no-pdf');
      expect(
        matchedWrite['data']['pdfUrl'],
        'https://drive.google.com/file/d/orphan-match-existing/view?usp=drivesdk',
      );
      expect(matchedWrite['data']['price'], '25000');

      final newInvoiceWrite = gateway.savedWrites.firstWhere(
        (w) =>
            w['collectionId'] == 'invoices' &&
            w['data']['parentOrderId'] == 'truck-0520',
      );
      expect(newInvoiceWrite['data']['capsuleType'], 'invoice');
      expect(newInvoiceWrite['data']['invoiceCategory'], 'rentacar');
      expect(newInvoiceWrite['data']['date'], '2026-05-20');
      expect(newInvoiceWrite['data']['price'], '48000');
      expect(newInvoiceWrite['data']['totalAmount'], 48000);
      expect(newInvoiceWrite['data']['objectName'], 'サンプル大学公演');
      expect(newInvoiceWrite['data']['isLineSent'], isTrue);
      expect(
        newInvoiceWrite['data']['pdfUrl'],
        'https://drive.google.com/file/d/orphan-create-new/view?usp=drivesdk',
      );

      final truckLinkWrite = gateway.savedWrites.firstWhere(
        (w) => w['collectionId'] == 'orders' && w['docId'] == 'truck-0520',
      );
      expect(
        truckLinkWrite['data']['relatedInvoiceIds'],
        contains(newInvoiceWrite['docId']),
      );
      expect(
        truckLinkWrite['data']['rentacarInvoiceId'],
        newInvoiceWrite['docId'],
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
        invoicesCollectionId: 'invoices',
        generateWatermarkImage: false,
        verifyPdfPrices: false,
      );

      expect(summary.reconnectedCount, 1);
      expect(summary.results.single.action, ReconnectAction.createdNewEntry);
      final newInvId = summary.results.single.orderId!;
      final invWrite = gateway.savedWrites.firstWhere(
        (w) => w['collectionId'] == 'invoices' && w['docId'] == newInvId,
      );
      expect(invWrite['data']['parentOrderId'], 'RES-77777');
      expect(invWrite['data']['invoiceCategory'], 'rentacar');
      final truckWrite = gateway.savedWrites.firstWhere(
        (w) => w['collectionId'] == 'orders' && w['docId'] == 'RES-77777',
      );
      expect(truckWrite['data']['rentacarInvoiceId'], newInvId);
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
        invoicesCollectionId: 'invoices',
        dryRun: true,
        generateWatermarkImage: false,
        verifyPdfPrices: false,
      );

      expect(summary.orphanedCount, 1);
      expect(summary.results.single.action, ReconnectAction.dryRunWouldCreateNew);
    });

    test('reconnects Drive PDF to invoices collection and links parent truck Z15608 in orders without re-notifying LINE', () async {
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
        invoicesCollectionId: 'invoices',
        baseUrl: 'https://example.app',
        generateWatermarkImage: true,
        markAsLineSent: true,
        verifyPdfPrices: true,
      );

      expect(summary.reconnectedCount, 1);
      expect(summary.results.single.action, ReconnectAction.createdNewEntry);
      final invoiceId = summary.results.single.orderId!;
      expect(gateway.uploadImageCount, 0);
      expect(summary.priceCheckResults.length, 1);
      expect(summary.priceCheckResults.single.action, PriceCheckAction.matched);

      final invSaved = gateway.savedWrites.firstWhere(
        (w) => w['collectionId'] == 'invoices' && w['docId'] == invoiceId,
      );
      expect(invSaved['data']['capsuleType'], 'invoice');
      expect(invSaved['data']['invoiceCategory'], 'rentacar');
      expect(invSaved['data']['parentOrderId'], 'Z15608');
      expect(invSaved['data']['price'], '32000');
      expect(invSaved['data']['totalAmount'], 32000);
      expect(invSaved['data']['state'], 'unpaid');
      expect(invSaved['data']['percentage'], '75%');
      expect(invSaved['data']['objectName'], '秋期定期演奏会');
      expect(invSaved['data']['reserver'], '田中');
      expect(invSaved['data']['isLineSent'], isTrue);
      expect(invSaved['data']['url'], 'https://example.app/order/$invoiceId');
      expect(
        invSaved['data']['pdfUrl'],
        'https://drive.google.com/file/d/pdf-1003/view?usp=drivesdk',
      );
      expect(
        invSaved['data']['imageUrl'],
        'https://drive.google.com/file/d/jpg-1003/view?usp=drivesdk',
      );

      final truckSaved = gateway.savedWrites.firstWhere(
        (w) => w['collectionId'] == 'orders' && w['docId'] == 'Z15608',
      );
      expect(truckSaved['data']['relatedInvoiceIds'], contains(invoiceId));
      expect(truckSaved['data']['rentacarInvoiceId'], invoiceId);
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

    test('migrates legacy capsuleType=invoice from orders to invoices and deletes old orders doc', () async {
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
        invoicesCollectionId: 'invoices',
        generateWatermarkImage: false,
        verifyPdfPrices: false,
      );

      expect(summary.migratedToInvoicesCount, 1);
      expect(summary.migratedResults.single.action, MigrationAction.movedInvoiceFromOrders);
      expect(summary.migratedResults.single.invoiceId, 'child-inv-1');
      expect(summary.migratedResults.single.invoiceCategory, 'rentacar');

      final invWrite = gateway.savedWrites.firstWhere(
        (w) => w['collectionId'] == 'invoices' && w['docId'] == 'child-inv-1',
      );
      expect(invWrite['data']['price'], '32000');
      expect(invWrite['data']['state'], 'unpaid');
      expect(invWrite['data']['invoiceCategory'], 'rentacar');
      expect(invWrite['data']['parentOrderId'], 'Z15608');
      expect(gateway.deletedDocs, [
        {'collectionId': 'orders', 'docId': 'child-inv-1'},
      ]);
      final truckWrite = gateway.savedWrites.firstWhere(
        (w) => w['collectionId'] == 'orders' && w['docId'] == 'Z15608',
      );
      expect(truckWrite['data']['rentacarInvoiceId'], 'child-inv-1');
    });

    test('extracts embedded receipt fields from truck order in orders into invoices and cleans orders fields', () async {
      final gateway = FakeDrivePdfReconnectGateway(
        drivePdfs: [
          DrivePdfFile(
            id: 'pdf-embedded',
            name: 'Invoice_2026/11/1.pdf',
            webViewLink: 'https://drive.google.com/file/d/pdf-embedded/view',
          ),
        ],
        collections: {
          'orders': [
            {
              'id': 'T-9001',
              'date': '2026-11-01',
              'price': '42000',
              'state': 'paid',
              'capsuleType': 'truck',
              'objectName': '文化祭搬入',
              'pdfUrl': 'https://drive.google.com/file/d/pdf-embedded/view',
              'imageUrl': 'https://drive.google.com/file/d/img-embedded/view',
              'receiptAmount': 42000,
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
        invoicesCollectionId: 'invoices',
        generateWatermarkImage: false,
        verifyPdfPrices: false,
      );

      expect(summary.migratedToInvoicesCount, 1);
      expect(summary.migratedResults.single.action,
          MigrationAction.extractedTruckReceiptToInvoices);
      final newInvId = summary.migratedResults.single.invoiceId;

      final invWrite = gateway.savedWrites.firstWhere(
        (w) => w['collectionId'] == 'invoices' && w['docId'] == newInvId,
      );
      expect(invWrite['data']['capsuleType'], 'invoice');
      expect(invWrite['data']['invoiceCategory'], 'rentacar');
      expect(invWrite['data']['parentOrderId'], 'T-9001');
      expect(invWrite['data']['totalAmount'], 42000);
      expect(invWrite['data']['pdfUrl'],
          'https://drive.google.com/file/d/pdf-embedded/view');

      final truckCleanWrite = gateway.savedWrites.firstWhere(
        (w) => w['collectionId'] == 'orders' && w['docId'] == 'T-9001',
      );
      expect(truckCleanWrite['data']['rentacarInvoiceId'], newInvId);
      expect(
        truckCleanWrite['fieldsToDelete'],
        containsAll(['pdfUrl', 'imageUrl', 'receiptAmount']),
      );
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
        invoicesCollectionId: 'invoices',
        generateWatermarkImage: false,
        verifyPdfPrices: false,
      );

      expect(summary.discardedDuplicatesCount, 1);
      expect(summary.migratedToInvoicesCount, 1);
      expect(gateway.trashedDriveIds, ['pdf-old']);
      final newInvId = summary.migratedResults.single.invoiceId;
      final relinkedWrite = gateway.savedWrites.lastWhere(
        (w) => w['collectionId'] == 'invoices' && w['docId'] == newInvId,
      );
      expect(
        relinkedWrite['data']['pdfUrl'],
        'https://drive.google.com/file/d/pdf-new/view?usp=drivesdk',
      );
    });

    test('validateOrderCapsules detects malformed capsules across orders and invoices', () {
      final issues = DrivePdfReconnectWorkflow.validateOrderCapsules(
        [
          {
            'id': 'valid-truck',
            'capsuleType': 'truck',
            'state': 'reserved',
            'date': '2026-10-03',
            'price': '不明',
            'objectName': '定期演奏会',
          },
        ],
        invoicesDocs: [
          {
            'id': 'broken-inv',
            'capsuleType': 'invoice',
            'parentOrderId': 'missing-parent',
            'state': 'invalid_state',
            'date': '',
            'price': '0',
            'objectName': '',
          },
        ],
      );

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
          'orders': [],
          'invoices': [
            {
              'id': 'ord-1206',
              'date': '2025-12-06',
              'pdfUrl': 'https://drive.google.com/file/d/pdf-1206-linked/view',
              'capsuleType': 'invoice',
            },
          ],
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
        invoicesCollectionId: 'invoices',
        generateWatermarkImage: true,
        verifyPdfPrices: false,
      );

      expect(summary.alreadyLinkedCount, 1);
      expect(summary.reconnectedCount, 1);
      expect(gateway.uploadImageCount, 0);
      expect(gateway.savedWrites.length, 1);

      // 新規作成請求書にも既存 JPG が紐付き、重複アップロードされない
      expect(gateway.savedWrites[0]['collectionId'], 'invoices');
      expect(
        gateway.savedWrites[0]['data']['pdfUrl'],
        'https://drive.google.com/file/d/pdf-1207-orphan/view?usp=drivesdk',
      );
      expect(
        gateway.savedWrites[0]['data']['imageUrl'],
        'https://drive.google.com/file/d/jpg-1207-orphan/view?usp=drivesdk',
      );
    });

    test('runRelinkExistingOrdersFlow independently relinks missing imageUrl for existing invoices', () async {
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
          'orders': [],
          'invoices': [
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
        invoicesCollectionId: 'invoices',
      );

      expect(relinkSummary.scannedOrdersCount, 1);
      expect(relinkSummary.updatedCount, 1);
      expect(relinkSummary.failedCount, 0);
      expect(gateway.savedWrites.length, 1);
      expect(gateway.savedWrites[0]['collectionId'], 'invoices');
      expect(gateway.savedWrites[0]['docId'], 'ord-1206');
      expect(
        gateway.savedWrites[0]['data']['imageUrl'],
        'https://drive.google.com/file/d/jpg-1206-linked/view?usp=drivesdk',
      );
    });

    test('mechanical OCR price check detects mismatches and applies user decision (useOcr, keepExisting, manual, useOcrForAll)', () async {
      final gateway = FakeDrivePdfReconnectGateway(
        drivePdfs: [
          DrivePdfFile(
            id: 'pdf-match',
            name: 'Invoice_2026-01-01.pdf',
            webViewLink: 'https://drive.google.com/file/d/pdf-match/view',
          ),
          DrivePdfFile(
            id: 'pdf-ocr-fix',
            name: 'Invoice_2026-01-02.pdf',
            webViewLink: 'https://drive.google.com/file/d/pdf-ocr-fix/view',
          ),
          DrivePdfFile(
            id: 'pdf-keep',
            name: 'Invoice_2026-01-03.pdf',
            webViewLink: 'https://drive.google.com/file/d/pdf-keep/view',
          ),
          DrivePdfFile(
            id: 'pdf-manual',
            name: 'Invoice_2026-01-04.pdf',
            webViewLink: 'https://drive.google.com/file/d/pdf-manual/view',
          ),
          DrivePdfFile(
            id: 'pdf-all-1',
            name: 'Invoice_2026-01-05.pdf',
            webViewLink: 'https://drive.google.com/file/d/pdf-all-1/view',
          ),
          DrivePdfFile(
            id: 'pdf-all-2',
            name: 'Invoice_2026-01-06.pdf',
            webViewLink: 'https://drive.google.com/file/d/pdf-all-2/view',
          ),
        ],
        collections: {
          'orders': [],
          'invoices': [
            {
              'id': 'inv-match',
              'date': '2026-01-01',
              'price': '20000',
              'totalAmount': 20000,
              'capsuleType': 'invoice',
              'pdfUrl': 'https://drive.google.com/file/d/pdf-match/view',
            },
            {
              'id': 'inv-ocr-fix',
              'date': '2026-01-02',
              'price': '10000',
              'totalAmount': 10000,
              'capsuleType': 'invoice',
              'pdfUrl': 'https://drive.google.com/file/d/pdf-ocr-fix/view',
            },
            {
              'id': 'inv-keep',
              'date': '2026-01-03',
              'price': '15000',
              'totalAmount': 15000,
              'capsuleType': 'invoice',
              'pdfUrl': 'https://drive.google.com/file/d/pdf-keep/view',
            },
            {
              'id': 'inv-manual',
              'date': '2026-01-04',
              'price': '12000',
              'totalAmount': 12000,
              'capsuleType': 'invoice',
              'pdfUrl': 'https://drive.google.com/file/d/pdf-manual/view',
            },
            {
              'id': 'inv-all-1',
              'date': '2026-01-05',
              'price': '11000',
              'totalAmount': 11000,
              'capsuleType': 'invoice',
              'pdfUrl': 'https://drive.google.com/file/d/pdf-all-1/view',
            },
            {
              'id': 'inv-all-2',
              'date': '2026-01-06',
              'price': '13000',
              'totalAmount': 13000,
              'capsuleType': 'invoice',
              'pdfUrl': 'https://drive.google.com/file/d/pdf-all-2/view',
            },
          ],
        },
        mechanicalOcrByFileId: {
          'pdf-match': MechanicalOcrResult(
            invoice: InvoiceCapsule(totalAmount: 20000),
            method: 'pdftotext',
            rawText: '合計 20,000円',
          ),
          'pdf-ocr-fix': MechanicalOcrResult(
            invoice: InvoiceCapsule(totalAmount: 24500),
            method: 'pdftotext',
            rawText: 'お支払い総合計 24,500円',
          ),
          'pdf-keep': MechanicalOcrResult(
            invoice: InvoiceCapsule(totalAmount: 15500),
            method: 'pdftotext',
            rawText: '合計 15,500円',
          ),
          'pdf-manual': MechanicalOcrResult(
            invoice: InvoiceCapsule(totalAmount: 19000),
            method: 'tesseract',
            rawText: '合計 19,000円',
          ),
          'pdf-all-1': MechanicalOcrResult(
            invoice: InvoiceCapsule(totalAmount: 21000),
            method: 'pdftotext',
            rawText: '合計 21,000円',
          ),
          'pdf-all-2': MechanicalOcrResult(
            invoice: InvoiceCapsule(totalAmount: 23000),
            method: 'pdftotext',
            rawText: '合計 23,000円',
          ),
        },
      );

      final promptedIds = <String>[];
      final workflow = DrivePdfReconnectWorkflow.withGateway(gateway);
      final results = await workflow.runVerifyPdfPricesFlow(
        collectionId: 'orders',
        invoicesCollectionId: 'invoices',
        onPriceMismatch: (ctx) async {
          promptedIds.add(ctx.invoiceId);
          switch (ctx.invoiceId) {
            case 'inv-ocr-fix':
              return const PriceMismatchResolution(PriceMismatchDecision.useOcr);
            case 'inv-keep':
              return const PriceMismatchResolution(
                  PriceMismatchDecision.keepExisting);
            case 'inv-manual':
              return const PriceMismatchResolution(
                PriceMismatchDecision.manual,
                manualAmount: 18200,
              );
            case 'inv-all-1':
              return const PriceMismatchResolution(
                  PriceMismatchDecision.useOcrForAll);
            default:
              return const PriceMismatchResolution(PriceMismatchDecision.skip);
          }
        },
      );

      expect(results.length, 6);
      // inv-match は一致のためプロンプトされない。inv-all-2 は useOcrForAll で自動適用。
      expect(promptedIds, ['inv-ocr-fix', 'inv-keep', 'inv-manual', 'inv-all-1']);

      expect(results[0].action, PriceCheckAction.matched);
      expect(results[1].action, PriceCheckAction.updatedToOcr);
      expect(results[1].appliedAmount, 24500);
      expect(results[2].action, PriceCheckAction.keptExisting);
      expect(results[3].action, PriceCheckAction.updatedToManual);
      expect(results[3].appliedAmount, 18200);
      expect(results[4].action, PriceCheckAction.updatedToOcr);
      expect(results[4].appliedAmount, 21000);
      expect(results[5].action, PriceCheckAction.updatedToOcr);
      expect(results[5].appliedAmount, 23000);

      expect(gateway.savedWrites.length, 4);
      expect(gateway.savedWrites[0]['docId'], 'inv-ocr-fix');
      expect(gateway.savedWrites[0]['data']['totalAmount'], 24500);
      expect(gateway.savedWrites[1]['docId'], 'inv-manual');
      expect(gateway.savedWrites[1]['data']['totalAmount'], 18200);
    });

    test('promptPriceMismatchWithIo handles manual input and validation in console', () async {
      final inputs = <String>['9', '3', 'abc', '27500'];
      var inputIndex = 0;
      final output = <String>[];

      final res = await DrivePdfReconnectWorkflow.promptPriceMismatchWithIo(
        const PriceMismatchContext(
          invoiceId: 'inv-1',
          collectionId: 'invoices',
          objectName: 'テスト演奏会',
          date: '2026-10-03',
          pdfName: 'Invoice_2026-10-03.pdf',
          pdfUrl: 'https://drive.google.com/file/d/pdf-1/view',
          recordedAmount: 20000,
          recordedPriceRaw: '20000',
          ocrAmount: 27000,
          ocrMethod: 'pdftotext',
          matchedAmountLines: ['お支払い総合計 ¥27,000'],
        ),
        readLine: () => inputIndex < inputs.length ? inputs[inputIndex++] : null,
        writeLine: output.add,
      );

      expect(res.decision, PriceMismatchDecision.manual);
      expect(res.manualAmount, 27500);
      expect(output.join('\n'), contains('現在の記録値 : ¥20000'));
      expect(output.join('\n'), contains('機械OCR抽出値: ¥27000'));
      expect(output.join('\n'), contains('正の整数を入力してください'));
    });

    test('migrates orders invoice with reverse parentOrderId lookup, url relink, and payment/matched/records update', () async {
      final gateway = FakeDrivePdfReconnectGateway(
        drivePdfs: const [],
        collections: {
          'orders': [
            {
              'id': 'TRUCK-REV-1',
              'capsuleType': 'truck',
              'state': 'reserved',
              'date': '2026-06-01',
              'price': '20000',
              'objectName': '名古屋公演',
              'relatedInvoiceIds': ['inv-from-orders-1'],
            },
            {
              'id': 'TRUCK-DATE-2',
              'capsuleType': 'truck',
              'state': 'paid',
              'date': '2026-06-15',
              'price': '21000',
              'objectName': '福岡公演',
            },
            {
              'id': 'inv-from-orders-1',
              'capsuleType': 'invoice',
              'state': 'paid',
              'date': '2026-06-01',
              'price': '20000',
              'myCompany': 'ニッポンレンタカー',
              'objectName': '名古屋公演',
              'url': 'https://old.example/wrong-path',
            },
            {
              'id': 'inv-from-orders-2',
              'capsuleType': 'invoice',
              'state': 'paid',
              'date': '2026-06-15',
              'price': '21000',
              'myCompany': 'ニッポンレンタカー',
              'objectName': '福岡公演',
              'pdfUrl': 'https://drive.google.com/file/d/pdf-date-2/view',
            },
          ],
          'invoices': [],
          'payment/matched/records': [
            {
              'id': 'pm-1',
              'orderId': 'inv-from-orders-1',
              'orderCollection': 'orders',
              'amount': 20000,
            },
          ],
          'payment/unmatched/records': [],
        },
      );

      final workflow = DrivePdfReconnectWorkflow.withGateway(gateway);
      final summary = await workflow.run(
        collectionId: 'orders',
        invoicesCollectionId: 'invoices',
        baseUrl: 'https://truck.example.com/',
        verifyPdfPrices: false,
      );

      expect(summary.migratedToInvoicesCount, 2);
      expect(summary.failedCount, 0);

      final savedInv1 = gateway.savedWrites.firstWhere(
        (w) => w['collectionId'] == 'invoices' && w['docId'] == 'inv-from-orders-1',
      );
      expect(savedInv1['data']['parentOrderId'], 'TRUCK-REV-1');
      expect(savedInv1['data']['relatedOrderId'], 'TRUCK-REV-1');
      expect(
        savedInv1['data']['url'],
        'https://truck.example.com/order/inv-from-orders-1',
      );

      final savedInv2 = gateway.savedWrites.firstWhere(
        (w) => w['collectionId'] == 'invoices' && w['docId'] == 'inv-from-orders-2',
      );
      expect(savedInv2['data']['parentOrderId'], 'TRUCK-DATE-2');
      expect(savedInv2['data']['relatedOrderId'], 'TRUCK-DATE-2');
      expect(
        savedInv2['data']['url'],
        'https://truck.example.com/order/inv-from-orders-2',
      );

      final savedTruck2 = gateway.savedWrites.firstWhere(
        (w) => w['collectionId'] == 'orders' && w['docId'] == 'TRUCK-DATE-2',
      );
      expect(savedTruck2['data']['rentacarInvoiceId'], 'inv-from-orders-2');
      expect(
        savedTruck2['data']['relatedInvoiceIds'],
        contains('inv-from-orders-2'),
      );

      final savedPm = gateway.savedWrites.firstWhere(
        (w) => w['collectionId'] == 'payment/matched/records' && w['docId'] == 'pm-1',
      );
      expect(savedPm['data']['orderCollection'], 'invoices');

      expect(
        gateway.deletedDocs.map((d) => '${d['collectionId']}/${d['docId']}'),
        containsAll(['orders/inv-from-orders-1', 'orders/inv-from-orders-2']),
      );
    });

    test('validateOrderCapsules does not emit truck embedded-receipt warning on invoice docs in orders', () {
      final issues = DrivePdfReconnectWorkflow.validateOrderCapsules([
        {
          'id': 'legacy-inv',
          'capsuleType': 'invoice',
          'state': 'paid',
          'date': '2026-06-01',
          'price': '15000',
          'objectName': '札幌公演',
          'pdfUrl': 'https://drive.google.com/file/d/pdf-1/view',
        },
      ]);

      expect(issues.length, 1);
      expect(
        issues.first.issues,
        contains('orders に capsuleType=invoice が残っています（invoices へ移行推奨）'),
      );
      expect(
        issues.first.issues,
        isNot(contains('orders のトラック予約に領収書/PDFフィールドが埋め込まれています')),
      );
    });

    test('extractPdfRentalMetadata and carTypesCompatible parse PR03 and SR03 formats', () {
      const pr03Van = '''
レンタカーご利用明細書（領収書） 発行日 / Date of issue : 2026/10/17
R_NO / Slip No. : VBP12946
出発日 / Pick up date 2026/10/17 07:49  ｸﾗｽ･ﾀｲﾌﾟ / Class･type
営業所 / Office 稲毛駅前                    バン（ DB ）
                                         車種 / Car Model DBV (DB ) ﾊｲｴ-ｽV
帰着予定 / Plan to return 2026/10/17 19:30
帰着日 / Return date 2026/10/17 18:55
''';
      final metaVan = DrivePdfReconnectWorkflow.extractPdfRentalMetadata(pr03Van);
      expect(metaVan.slipNo, 'VBP12946');
      expect(metaVan.departureDate, '2026-10-17');
      expect(metaVan.departureTime, '07:49');
      expect(metaVan.returnDate, '2026-10-17');
      expect(metaVan.classCode, 'DB');
      expect(
        DrivePdfReconnectWorkflow.carTypesCompatible('バン', metaVan),
        isTrue,
      );
      expect(
        DrivePdfReconnectWorkflow.carTypesCompatible('平トラック（1t）', metaVan),
        isFalse,
      );
      expect(
        DrivePdfReconnectWorkflow.carTypesCompatible('コンパクトミニバン(禁煙車)', metaVan),
        isFalse,
      );

      const sr03Truck = '''
R_NO / Slip No. : VAS80942
出発日 / Pick up date 2025/12/06 08:13  クラス･車種 / Car class model REV (RE ) ｴﾙﾌ
帰着日 / Return date 2025/12/06 16:42
''';
      final metaRe = DrivePdfReconnectWorkflow.extractPdfRentalMetadata(sr03Truck);
      expect(metaRe.slipNo, 'VAS80942');
      expect(metaRe.classCode, 'RE');
      expect(
        DrivePdfReconnectWorkflow.carTypesCompatible('RE', metaRe),
        isTrue,
      );
      expect(
        DrivePdfReconnectWorkflow.carTypesCompatible('アルミトラック（2t）', metaRe),
        isTrue,
      );
      expect(
        DrivePdfReconnectWorkflow.carTypesCompatible('アルミトラック（2tロング）', metaRe),
        isFalse,
      );
    });

    test('skips non-invoice Drive PDFs (blueprints/manuals) without creating bogus invoices', () async {
      final gateway = FakeDrivePdfReconnectGateway(
        drivePdfs: [
          DrivePdfFile(
            id: 'cad-1',
            name: 'ライト小組み立て図.pdf',
            webViewLink: 'https://drive.google.com/file/d/cad-1/view',
          ),
        ],
        collections: {
          'orders': [],
          'invoices': [],
          'payment/matched/records': [],
          'payment/unmatched/records': [],
        },
        mechanicalOcrByFileId: {
          'cad-1': MechanicalOcrResult(
            invoice: InvoiceCapsule(),
            method: 'pdftotext',
            rawText: '部品組み立て図面 寸法 120mm',
          ),
        },
      );

      final workflow = DrivePdfReconnectWorkflow.withGateway(gateway);
      final summary = await workflow.run(
        collectionId: 'orders',
        invoicesCollectionId: 'invoices',
        verifyPdfPrices: false,
      );

      expect(summary.reconnectedCount, 0);
      expect(summary.failedCount, 0);
      expect(summary.results.single.action, ReconnectAction.skippedNonInvoice);
      expect(gateway.savedWrites, isEmpty);
      expect(gateway.ensuredPublicIds, isEmpty);
    });

    test('relinks rentacar invoices by carType, rental departure/return date, and Slip No across multi-truck dates', () async {
      const pdfFlat1 = '''
R_NO / Slip No. : VBP14151
出発日 / Pick up date 2026/10/17 08:47  ｸﾗｽ･ﾀｲﾌﾟ / Class･type
営業所 / Office 稲毛駅前                   平トラック（ 1t ）（ TB ）
                                        車種 / Car Model TBV (TB ) ﾎﾞﾝｺﾞT
帰着日 / Return date 2026/10/17 18:34
お支払い総合計 / Total amount 10,970 円
''';
      const pdfFlat2 = '''
R_NO / Slip No. : VBP14173
出発日 / Pick up date 2026/10/17 08:49  ｸﾗｽ･ﾀｲﾌﾟ / Class･type
営業所 / Office 稲毛駅前                   平トラック（ 1t ）（ TB ）
帰着日 / Return date 2026/10/17 18:40
お支払い総合計 / Total amount 10,920 円
''';
      const pdfVan = '''
R_NO / Slip No. : VBP12946
出発日 / Pick up date 2026/10/17 07:49  ｸﾗｽ･ﾀｲﾌﾟ / Class･type
営業所 / Office 稲毛駅前                   バン（ DB ）
                                        車種 / Car Model DBV (DB ) ﾊｲｴ-ｽV
帰着日 / Return date 2026/10/17 18:55
お支払い総合計 / Total amount 16,342 円
''';
      const pdfMultiday2tLong = '''
R_NO / Slip No. : VBS00744
出発日 / Pick up date 2026/12/01 10:21  ｸﾗｽ･ﾀｲﾌﾟ / Class･type
営業所 / Office 千葉西口                   アルミトラック（ 2t ロング）（ RB ）
帰着日 / Return date 2026/12/04 09:52
お支払い総合計 / Total amount 60,500 円
''';
      const pdfAug17Dup1 = '''
R_NO / Slip No. : VBK04233
出発日 / Pick up date 2026/08/17 08:20  ｸﾗｽ･ﾀｲﾌﾟ / Class･type
営業所 / Office 稲毛駅前                   アルミトラック（ 2t ロング）（ RB ）
帰着日 / Return date 2026/08/20 17:00
お支払い総合計 / Total amount 79,931 円
''';
      const pdfAug17Dup2 = '''
R_NO / Slip No. : VBK04233
出発日 / Pick up date 2026/08/17 08:20  ｸﾗｽ･ﾀｲﾌﾟ / Class･type
営業所 / Office 稲毛駅前                   アルミトラック（ 2t ロング）（ RB ）
帰着日 / Return date 2026/08/20 16:46
お支払い総合計 / Total amount 79,931 円
''';
      const pdfAug17Other = '''
R_NO / Slip No. : VBK04185
出発日 / Pick up date 2026/08/17 08:18  ｸﾗｽ･ﾀｲﾌﾟ / Class･type
営業所 / Office 稲毛駅前                   アルミトラック（ 2t ロング）（ RB ）
帰着日 / Return date 2026/08/20 18:41
お支払い総合計 / Total amount 76,120 円
''';

      final gateway = FakeDrivePdfReconnectGateway(
        drivePdfs: const [],
        collections: {
          'orders': [
            {
              'id': 'Z23732',
              'capsuleType': 'truck',
              'state': 'reserved',
              'date': '2026-10-17',
              'departureDate': '2026/10/17 7:30',
              'returnDate': '2026/10/17 19:30',
              'carType': 'バン',
              'objectName': '定演',
            },
            {
              'id': 'Z23669',
              'capsuleType': 'truck',
              'state': 'reserved',
              'date': '2026-10-17',
              'departureDate': '2026/10/17 8:00',
              'returnDate': '2026/10/17 20:00',
              'carType': '平トラック（1t）',
              'objectName': '定演',
            },
            {
              'id': 'Z23682',
              'capsuleType': 'truck',
              'state': 'reserved',
              'date': '2026-10-17',
              'departureDate': '2026/10/17 8:00',
              'returnDate': '2026/10/17 20:00',
              'carType': '平トラック（1t）',
              'objectName': '定演',
            },
            {
              'id': 'H11849',
              'capsuleType': 'truck',
              'state': 'reserved',
              'date': '2026-12-01',
              'departureDate': '2026/12/01 10:00',
              'returnDate': '2026/12/04 10:00',
              'carType': 'アルミトラック（2tロング）(指定なし)',
              'objectName': '定期公演',
            },
            {
              'id': 'H53531',
              'capsuleType': 'truck',
              'state': 'paid',
              'date': '2026-12-04',
              'departureDate': '2026/12/04 12:00',
              'returnDate': '2026/12/04 20:00',
              'carType': 'アルミトラック（2tロング）',
              'objectName': '別案件',
            },
            {
              'id': 'W14297',
              'capsuleType': 'truck',
              'state': 'reserved',
              'date': '2026-08-17',
              'departureDate': '2026/08/17 8:00',
              'returnDate': '2026/08/20 20:00',
              'carType': 'アルミトラック（2tロング）(指定なし)',
              'objectName': 'サマコン',
            },
            {
              'id': 'Y76200',
              'capsuleType': 'truck',
              'state': 'reserved',
              'date': '2026-08-17',
              'departureDate': '2026/08/17 8:00',
              'returnDate': '2026/08/20 20:00',
              'carType': 'アルミトラック（2tロング）(指定なし)',
              'objectName': 'サマコン',
            },
            {
              'id': 'inv-van',
              'capsuleType': 'invoice',
              'state': 'paid',
              'date': '2026-10-17',
              'price': '16342',
              'myCompany': 'ニッポンレンタカー',
              'objectName': '定演',
              'pdfUrl': 'https://drive.google.com/file/d/pdf-van/view',
            },
            {
              'id': 'inv-flat-1',
              'capsuleType': 'invoice',
              'state': 'paid',
              'date': '2026-10-17',
              'price': '10970',
              'myCompany': 'ニッポンレンタカー',
              'objectName': '定演',
              'pdfUrl': 'https://drive.google.com/file/d/pdf-flat-1/view',
            },
            {
              'id': 'inv-flat-2',
              'capsuleType': 'invoice',
              'state': 'paid',
              'date': '2026-10-17',
              'price': '10920',
              'myCompany': 'ニッポンレンタカー',
              'objectName': '定演',
              'pdfUrl': 'https://drive.google.com/file/d/pdf-flat-2/view',
            },
            {
              'id': 'inv-multiday-wrong',
              'capsuleType': 'invoice',
              'invoiceCategory': 'rentacar',
              'state': 'paid',
              'date': '2026-12-04',
              'parentOrderId': 'H53531',
              'price': '60500',
              'myCompany': 'ニッポンレンタカー',
              'objectName': 'Invoice_2026/12/4.pdf',
              'pdfUrl': 'https://drive.google.com/file/d/pdf-multiday/view',
            },
            {
              'id': 'inv-aug-dup1',
              'capsuleType': 'invoice',
              'state': 'paid',
              'date': '2026-08-20',
              'price': '79931',
              'myCompany': 'ニッポンレンタカー',
              'objectName': 'サマコン',
              'pdfUrl': 'https://drive.google.com/file/d/pdf-aug-dup1/view',
            },
            {
              'id': 'inv-aug-dup2',
              'capsuleType': 'invoice',
              'state': 'paid',
              'date': '2026-08-20',
              'price': '79931',
              'myCompany': 'ニッポンレンタカー',
              'objectName': 'サマコン',
              'pdfUrl': 'https://drive.google.com/file/d/pdf-aug-dup2/view',
            },
            {
              'id': 'inv-aug-other',
              'capsuleType': 'invoice',
              'state': 'paid',
              'date': '2026-08-20',
              'price': '76120',
              'myCompany': 'ニッポンレンタカー',
              'objectName': 'サマコン',
              'pdfUrl': 'https://drive.google.com/file/d/pdf-aug-other/view',
            },
          ],
          'invoices': [],
          'payment/matched/records': [],
          'payment/unmatched/records': [],
        },
        mechanicalOcrByFileId: {
          'pdf-van': MechanicalOcrResult(
            invoice: InvoiceCapsule(totalAmount: 16342),
            method: 'pdftotext',
            rawText: pdfVan,
          ),
          'pdf-flat-1': MechanicalOcrResult(
            invoice: InvoiceCapsule(totalAmount: 10970),
            method: 'pdftotext',
            rawText: pdfFlat1,
          ),
          'pdf-flat-2': MechanicalOcrResult(
            invoice: InvoiceCapsule(totalAmount: 10920),
            method: 'pdftotext',
            rawText: pdfFlat2,
          ),
          'pdf-multiday': MechanicalOcrResult(
            invoice: InvoiceCapsule(totalAmount: 60500),
            method: 'pdftotext',
            rawText: pdfMultiday2tLong,
          ),
          'pdf-aug-dup1': MechanicalOcrResult(
            invoice: InvoiceCapsule(totalAmount: 79931),
            method: 'pdftotext',
            rawText: pdfAug17Dup1,
          ),
          'pdf-aug-dup2': MechanicalOcrResult(
            invoice: InvoiceCapsule(totalAmount: 79931),
            method: 'pdftotext',
            rawText: pdfAug17Dup2,
          ),
          'pdf-aug-other': MechanicalOcrResult(
            invoice: InvoiceCapsule(totalAmount: 76120),
            method: 'pdftotext',
            rawText: pdfAug17Other,
          ),
        },
      );

      final workflow = DrivePdfReconnectWorkflow.withGateway(gateway);
      final summary = await workflow.run(
        collectionId: 'orders',
        invoicesCollectionId: 'invoices',
        verifyPdfPrices: false,
      );

      expect(summary.failedCount, 0);
      expect(summary.migratedToInvoicesCount, 7);

      /// 指定した請求書 ID に対して最後に記録された `parentOrderId` を取得する。
      ///
      /// - [invId]: 検索対象の請求書ドキュメント ID。
      /// 戻り値: 最新の `parentOrderId`。未設定の場合は空文字。
      String latestParentFor(String invId) {
        final writes = gateway.savedWrites
            .where((w) => w['collectionId'] == 'invoices' && w['docId'] == invId)
            .toList();
        for (var i = writes.length - 1; i >= 0; i--) {
          final p = writes[i]['data']['parentOrderId']?.toString() ?? '';
          if (p.isNotEmpty) return p;
        }
        return '';
      }

      // バン領収書 -> Z23732（バン）、平トラック2枚 -> Z23669 / Z23682 に1対1分配
      expect(latestParentFor('inv-van'), 'Z23732');
      expect(
        {latestParentFor('inv-flat-1'), latestParentFor('inv-flat-2')},
        {'Z23669', 'Z23682'},
      );

      // 12/01〜12/04 は誤リンク先 H53531 から外れて H11849 に再紐付け
      expect(latestParentFor('inv-multiday-wrong'), 'H11849');

      // 8/17 は同一 Slip No (VBK04233) の2枚が同じ1台へ、もう1台へ VBK04185 が割り当て
      final augDupParent1 = latestParentFor('inv-aug-dup1');
      final augDupParent2 = latestParentFor('inv-aug-dup2');
      final augOtherParent = latestParentFor('inv-aug-other');
      expect(augDupParent1, augDupParent2);
      expect({augDupParent1, augOtherParent}, {'W14297', 'Y76200'});
    });

    test(
        'reconciles stale cross-truck references and pairs orphaned Drive PDF by carType in dryRun and live',
        () async {
      const pdfVanSlip = '''
R_NO / Slip No. : H54001
出発日 / Pick up date 2026/12/06 09:00  ｸﾗｽ･ﾀｲﾌﾟ / Class･type
営業所 / Office 稲毛駅前                   バン（ DB ）
                                        車種 / Car Model DBV (DB ) ﾊｲｴ-ｽV
帰着日 / Return date 2026/12/06 18:00
お支払い総合計 / Total amount 14,410 円
''';
      const pdf2tOrphan = '''
R_NO / Slip No. : H54002
出発日 / Pick up date 2026/12/06 09:00  ｸﾗｽ･ﾀｲﾌﾟ / Class･type
営業所 / Office 稲毛駅前                   アルミトラック（ 2t ）（ RE ）
                                        車種 / Car Model REV (RE ) ｴﾙﾌ2T
帰着日 / Return date 2026/12/06 18:00
お支払い総合計 / Total amount 15,639 円
''';
      const pdf2tLong = '''
R_NO / Slip No. : C32001
出発日 / Pick up date 2026/12/07 08:00  ｸﾗｽ･ﾀｲﾌﾟ / Class･type
営業所 / Office 稲毛駅前                   アルミトラック（ 2t ロング）（ RB ）
                                        車種 / Car Model RBV (RB ) ｴﾙﾌ2Tﾛﾝｸﾞ
帰着日 / Return date 2026/12/07 19:00
お支払い総合計 / Total amount 24,592 円
''';

      /// dryRun と live 実行の双方で再利用するテスト用ゲートウェイを生成する。
      ///
      /// 戻り値: 初期データが設定された [FakeDrivePdfReconnectGateway]。
      FakeDrivePdfReconnectGateway createGateway() =>
          FakeDrivePdfReconnectGateway(
            drivePdfs: [
              DrivePdfFile(
                id: 'pdf-existing-van',
                name: 'Invoice_20261206_van.pdf',
                webViewLink:
                    'https://drive.google.com/file/d/pdf-existing-van/view',
              ),
              DrivePdfFile(
                id: 'pdf-orphan-2t',
                name: 'Invoice_2026_12_6_2t.pdf',
                webViewLink:
                    'https://drive.google.com/file/d/pdf-orphan-2t/view',
              ),
              DrivePdfFile(
                id: 'pdf-shared-long',
                name: 'Invoice_20261207_long.pdf',
                webViewLink:
                    'https://drive.google.com/file/d/pdf-shared-long/view',
              ),
            ],
            collections: {
              'orders': [
                {
                  'id': 'H54220',
                  'capsuleType': 'order',
                  'carType': 'バン',
                  'date': '2026-12-06',
                  'departureDate': '2026-12-06 09:00',
                  'returnDate': '2026-12-06 18:00',
                  'objectName': '12月行事A',
                  'price': '0',
                  'relatedInvoiceIds': ['inv-van'],
                  'rentacarInvoiceId': 'inv-van',
                },
                {
                  'id': 'H54221',
                  'capsuleType': 'order',
                  'carType': '2t',
                  'date': '2026-12-06',
                  'departureDate': '2026-12-06 09:00',
                  'returnDate': '2026-12-06 18:00',
                  'objectName': '12月行事B',
                  'price': '0',
                  // 古い重複参照
                  'relatedInvoiceIds': ['inv-van'],
                  'rentacarInvoiceId': 'inv-van',
                },
                {
                  'id': 'C31997',
                  'capsuleType': 'order',
                  'carType': '2t',
                  'date': '2026-12-07',
                  'departureDate': '2026-12-07 08:00',
                  'returnDate': '2026-12-07 19:00',
                  'objectName': '12月行事C1',
                  'price': '0',
                  // C32007 側の 2tロング請求書を誤って重複参照
                  'relatedInvoiceIds': ['inv-c32-long'],
                  'rentacarInvoiceId': 'inv-c32-long',
                },
                {
                  'id': 'C32007',
                  'capsuleType': 'order',
                  'carType': '2tロング',
                  'date': '2026-12-07',
                  'departureDate': '2026-12-07 08:00',
                  'returnDate': '2026-12-07 19:00',
                  'objectName': '12月行事C2',
                  'price': '0',
                  'relatedInvoiceIds': ['inv-c32-long'],
                  'rentacarInvoiceId': 'inv-c32-long',
                },
              ],
              'invoices': [
                {
                  'id': 'inv-van',
                  'capsuleType': 'invoice',
                  'invoiceCategory': 'rentacar',
                  'parentOrderId': 'H54220',
                  'relatedOrderId': 'H54220',
                  'date': '2026-12-06',
                  'invoiceDate': '2026-12-06',
                  'price': '14410',
                  'totalAmount': 14410,
                  'pdfUrl':
                      'https://drive.google.com/file/d/pdf-existing-van/view',
                },
                {
                  'id': 'inv-c32-long',
                  'capsuleType': 'invoice',
                  'invoiceCategory': 'rentacar',
                  'parentOrderId': 'C32007',
                  'relatedOrderId': 'C32007',
                  'date': '2026-12-07',
                  'invoiceDate': '2026-12-07',
                  'price': '24592',
                  'totalAmount': 24592,
                  'pdfUrl':
                      'https://drive.google.com/file/d/pdf-shared-long/view',
                },
              ],
              'payment/matched/records': [],
              'payment/unmatched/records': [],
            },
            extractedInvoicesByFileId: {
              'pdf-orphan-2t': InvoiceCapsule(
                invoiceDate: '2026-12-06',
                totalAmount: 15639,
                myCompany: 'ニッポンレンタカー',
                clientName: 'テスト株式会社',
              ),
            },
            mechanicalOcrByFileId: {
              'pdf-existing-van': MechanicalOcrResult(
                invoice: InvoiceCapsule(totalAmount: 14410),
                method: 'pdftotext',
                rawText: pdfVanSlip,
              ),
              'pdf-orphan-2t': MechanicalOcrResult(
                invoice: InvoiceCapsule(
                  invoiceDate: '2026-12-06',
                  totalAmount: 15639,
                ),
                method: 'pdftotext',
                rawText: pdf2tOrphan,
              ),
              'pdf-shared-long': MechanicalOcrResult(
                invoice: InvoiceCapsule(totalAmount: 24592),
                method: 'pdftotext',
                rawText: pdf2tLong,
              ),
            },
          );

      // 1. dryRun でも孤立 PDF が正しい車型トラック (H54221) にシミュレート割り当てされること
      final dryGateway = createGateway();
      final dryWorkflow = DrivePdfReconnectWorkflow.withGateway(dryGateway);
      final drySummary = await dryWorkflow.run(
        collectionId: 'orders',
        invoicesCollectionId: 'invoices',
        dryRun: true,
        verifyPdfPrices: false,
      );
      expect(drySummary.failedCount, 0);
      expect(dryGateway.savedWrites, isEmpty);
      expect(
        drySummary.vehicleRelinkResults
            .any((r) => r.newParentOrderId == 'H54221' && r.dryRun),
        isTrue,
      );

      // 2. live 実行で新規 invoice 作成 + 重複参照 (C31997 / H54221) 掃除が完了すること
      final liveGateway = createGateway();
      final liveWorkflow = DrivePdfReconnectWorkflow.withGateway(liveGateway);
      final liveSummary = await liveWorkflow.run(
        collectionId: 'orders',
        invoicesCollectionId: 'invoices',
        dryRun: false,
        verifyPdfPrices: false,
      );
      expect(liveSummary.failedCount, 0);

      final createdWrites = liveGateway.savedWrites
          .where((w) =>
              w['collectionId'] == 'invoices' &&
              (w['data']['pdfUrl']?.toString().contains('pdf-orphan-2t') ??
                  false))
          .toList();
      expect(createdWrites, isNotEmpty);
      final createdInvId = createdWrites.last['docId'] as String;
      final invState = <String, dynamic>{};
      for (final w in liveGateway.savedWrites.where((w) =>
          w['collectionId'] == 'invoices' && w['docId'] == createdInvId)) {
        invState.addAll(w['data'] as Map<String, dynamic>);
      }
      expect(invState['parentOrderId'], 'H54221');
      expect(invState['carType'], contains('アルミトラック'));

      final c31997Writes = liveGateway.savedWrites
          .where(
              (w) => w['collectionId'] == 'orders' && w['docId'] == 'C31997')
          .toList();
      expect(c31997Writes, isNotEmpty);
      expect(c31997Writes.last['data']['relatedInvoiceIds'], isEmpty);
      expect(c31997Writes.last['fieldsToDelete'], contains('rentacarInvoiceId'));

      final h54221Writes = liveGateway.savedWrites
          .where(
              (w) => w['collectionId'] == 'orders' && w['docId'] == 'H54221')
          .toList();
      expect(h54221Writes, isNotEmpty);
      expect(
        h54221Writes.last['data']['relatedInvoiceIds'],
        [createdInvId],
      );
      expect(h54221Writes.last['data']['rentacarInvoiceId'], createdInvId);
    });

    test(
        'skips orphaned Drive PDF whose Slip No matches an existing invoice without trashing Drive or creating duplicate',
        () async {
      const pdfSlipVas = '''
R_NO / Slip No. : VAS80942
出発日 / Pick up date 2025/12/06 08:00  ｸﾗｽ･ﾀｲﾌﾟ / Class･type
営業所 / Office 稲毛駅前                   アルミトラック（ 2t ）（ RE ）
帰着日 / Return date 2025/12/06 20:00
お支払い総合計 / Total amount 22,891 円
''';

      final gateway = FakeDrivePdfReconnectGateway(
        drivePdfs: [
          DrivePdfFile(
            id: 'linked-vas-pdf',
            name: 'ご利用明細書（領収書）.pdf',
            webViewLink: 'https://drive.google.com/file/d/linked-vas-pdf/view',
          ),
          DrivePdfFile(
            id: 'orphan-vas-pdf',
            name: 'Invoice_2025_12_6.pdf',
            webViewLink: 'https://drive.google.com/file/d/orphan-vas-pdf/view',
          ),
        ],
        driveImages: [
          DrivePdfFile(
            id: 'matching-vas-jpg',
            name: 'Invoice_2025_12_6.jpg',
            webViewLink:
                'https://drive.google.com/file/d/matching-vas-jpg/view',
          ),
        ],
        collections: {
          'orders': [
            {
              'id': 'F22043',
              'capsuleType': 'truck',
              'carType': 'アルミトラック（2t）',
              'date': '2025-12-06',
              'departureDate': '2025-12-06 08:00',
              'returnDate': '2025-12-06 20:00',
              'objectName': '冬行事',
              'relatedInvoiceIds': ['existing-vas-inv'],
              'rentacarInvoiceId': 'existing-vas-inv',
            },
          ],
          'invoices': [
            {
              'id': 'existing-vas-inv',
              'capsuleType': 'invoice',
              'invoiceCategory': 'rentacar',
              'parentOrderId': 'F22043',
              'relatedOrderId': 'F22043',
              'date': '2025-12-06',
              'price': '22891',
              'totalAmount': 22891,
              'pdfUrl':
                  'https://drive.google.com/file/d/linked-vas-pdf/view',
            },
          ],
          'payment/matched/records': [],
          'payment/unmatched/records': [],
        },
        extractedInvoicesByFileId: {
          'orphan-vas-pdf': InvoiceCapsule(
            invoiceDate: '2025-12-06',
            totalAmount: 22891,
            myCompany: 'ニッポンレンタカー',
          ),
        },
        mechanicalOcrByFileId: {
          'linked-vas-pdf': MechanicalOcrResult(
            invoice: InvoiceCapsule(totalAmount: 22891),
            method: 'pdftotext',
            rawText: pdfSlipVas,
          ),
          'orphan-vas-pdf': MechanicalOcrResult(
            invoice: InvoiceCapsule(
              invoiceDate: '2025-12-06',
              totalAmount: 22891,
            ),
            method: 'pdftotext',
            rawText: pdfSlipVas,
          ),
        },
      );

      final workflow = DrivePdfReconnectWorkflow.withGateway(gateway);
      final summary = await workflow.run(
        collectionId: 'orders',
        invoicesCollectionId: 'invoices',
        dryRun: false,
        verifyPdfPrices: false,
      );

      expect(summary.failedCount, 0);
      expect(summary.reconnectedCount, 0);
      expect(summary.results.single.action, ReconnectAction.skippedDuplicateSlip);
      expect(summary.results.single.orderId, 'existing-vas-inv');
      expect(gateway.trashedDriveIds, isEmpty);
      expect(gateway.ensuredPublicIds, isNot(contains('orphan-vas-pdf')));
      // 重複 invoice は新規作成されず、既存 invoice に不足していた imageUrl だけ補完されること
      final invoiceWrites = gateway.savedWrites
          .where((w) => w['collectionId'] == 'invoices')
          .toList();
      expect(invoiceWrites.length, 1);
      expect(invoiceWrites.single['docId'], 'existing-vas-inv');
      expect(
        invoiceWrites.single['data']['imageUrl'],
        'https://drive.google.com/file/d/matching-vas-jpg/view?usp=drivesdk',
      );
    });

    test(
        'assigns Pass-2 2t-class fallback 1-to-1 when a 2t reservation was upgraded to 2t-long at pickup',
        () async {
      const pdfSlip91991 = '''
R_NO / Slip No. : VBQ91991
出発日 / Pick up date 2026/11/14 09:30  ｸﾗｽ･ﾀｲﾌﾟ / Class･type
営業所 / Office 稲毛駅前                   アルミトラック( 2t ロング)( RB )
帰着日 / Return date 2026/11/14 20:00
お支払い総合計 / Total amount 21,072 円
''';
      const pdfSlip91976 = '''
R_NO / Slip No. : VBQ91976
出発日 / Pick up date 2026/11/14 12:00  ｸﾗｽ･ﾀｲﾌﾟ / Class･type
営業所 / Office 稲毛駅前                   アルミトラック( 2t ロング)( RB )
帰着日 / Return date 2026/11/14 20:00
お支払い総合計 / Total amount 20,963 円
''';

      final gateway = FakeDrivePdfReconnectGateway(
        drivePdfs: [
          DrivePdfFile(
            id: 'pdf-vbq91991',
            name: 'vbq91991.pdf',
            webViewLink: 'https://drive.google.com/file/d/pdf-vbq91991/view',
          ),
          DrivePdfFile(
            id: 'pdf-vbq91976',
            name: 'Invoice_2026_11_14.pdf',
            webViewLink: 'https://drive.google.com/file/d/pdf-vbq91976/view',
          ),
        ],
        collections: {
          'orders': [
            {
              'id': 'C31997',
              'capsuleType': 'truck',
              'carType': 'アルミトラック（2t）',
              'date': '2026-11-14',
              'departureDate': '2026/11/14 9:30',
              'returnDate': '2026/11/14 20:00',
              'price': '21072',
              'objectName': '外部施設',
              'relatedInvoiceIds': ['3b15f960-inv'],
              'rentacarInvoiceId': '3b15f960-inv',
            },
            {
              'id': 'C32007',
              'capsuleType': 'truck',
              'carType': 'アルミトラック（2tロング）',
              'date': '2026-11-14',
              'departureDate': '2026/11/14 12:00',
              'returnDate': '2026/11/15 12:00',
              'price': '0',
              'objectName': '外部施設',
              'relatedInvoiceIds': ['3b15f960-inv'],
              'rentacarInvoiceId': '3b15f960-inv',
            },
          ],
          'invoices': [
            {
              'id': '3b15f960-inv',
              'capsuleType': 'invoice',
              'invoiceCategory': 'rentacar',
              'migratedFromOrderId': 'C31997',
              'parentOrderId': 'C32007',
              'relatedOrderId': 'C32007',
              'date': '2026-11-14',
              'invoiceDate': '2026-11-14',
              'price': '21072',
              'totalAmount': 21072,
              'pdfUrl': 'https://drive.google.com/file/d/pdf-vbq91991/view',
            },
          ],
          'payment/matched/records': [],
          'payment/unmatched/records': [],
        },
        extractedInvoicesByFileId: {
          'pdf-vbq91976': InvoiceCapsule(
            invoiceDate: '2026-11-14',
            totalAmount: 20963,
            myCompany: 'ニッポンレンタカー',
          ),
        },
        mechanicalOcrByFileId: {
          'pdf-vbq91991': MechanicalOcrResult(
            invoice: InvoiceCapsule(totalAmount: 21072),
            method: 'pdftotext',
            rawText: pdfSlip91991,
          ),
          'pdf-vbq91976': MechanicalOcrResult(
            invoice: InvoiceCapsule(
              invoiceDate: '2026-11-14',
              totalAmount: 20963,
            ),
            method: 'pdftotext',
            rawText: pdfSlip91976,
          ),
        },
      );

      final workflow = DrivePdfReconnectWorkflow.withGateway(gateway);
      final summary = await workflow.run(
        collectionId: 'orders',
        invoicesCollectionId: 'invoices',
        dryRun: false,
        verifyPdfPrices: false,
      );

      expect(summary.failedCount, 0);

      final newInvWrite = gateway.savedWrites.firstWhere(
        (w) =>
            w['collectionId'] == 'invoices' &&
            (w['data']['pdfUrl']?.toString().contains('pdf-vbq91976') ?? false),
      );
      final newInvId = newInvWrite['docId'] as String;

      final oldInvWrite = gateway.savedWrites
          .where((w) =>
              w['collectionId'] == 'invoices' && w['docId'] == '3b15f960-inv')
          .toList();
      expect(oldInvWrite, isNotEmpty);
      expect(oldInvWrite.last['data']['parentOrderId'], 'C31997');

      final newInvRelink = summary.vehicleRelinkResults
          .where((r) => r.invoiceId == newInvId)
          .single;
      expect(newInvRelink.newParentOrderId, 'C32007');

      final c31997Writes = gateway.savedWrites
          .where((w) => w['collectionId'] == 'orders' && w['docId'] == 'C31997')
          .toList();
      expect(c31997Writes, isEmpty); // 既存の ['3b15f960-inv'] 参照がそのまま維持される

      final c32007Writes = gateway.savedWrites
          .where((w) => w['collectionId'] == 'orders' && w['docId'] == 'C32007')
          .toList();
      expect(c32007Writes, isNotEmpty);
      final c32007State = <String, dynamic>{};
      for (final w in c32007Writes) {
        c32007State.addAll(w['data'] as Map<String, dynamic>);
        for (final del in (w['fieldsToDelete'] as List<dynamic>)) {
          c32007State.remove(del.toString());
        }
      }
      expect(c32007State['relatedInvoiceIds'], [newInvId]);
      expect(c32007State['rentacarInvoiceId'], newInvId);
    });
  });
}
