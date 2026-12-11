import 'dart:io';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as path;
import 'package:shared/capsules.dart';
import 'package:truck_manager/services/asset_loader.dart';
import 'package:truck_manager/services/firestore_service.dart';
import 'package:truck_manager/services/gdrive_service.dart';
import 'package:truck_manager/services/mail.dart';
import 'package:truck_manager/services/notify.dart';
import 'package:truck_manager/services/pdf_service.dart';
import 'package:truck_manager/services/spread_sheet.dart';
import 'package:uuid/uuid.dart';

enum ReconnectAction {
  reconnectedToExisting,
  createdNewEntry,
  discardedDuplicate,
  dryRunMatchedExisting,
  dryRunWouldCreateNew,
  dryRunWouldDiscardDuplicate,
  failed,
}

class ReconnectItemResult {
  final DrivePdfFile pdfFile;
  final ReconnectAction action;
  final String? orderId;
  final String? pdfUrl;
  final String? imageUrl;
  final String? invoiceDate;
  final String? reservationNumber;
  final int? totalAmount;
  final String? error;

  const ReconnectItemResult({
    required this.pdfFile,
    required this.action,
    this.orderId,
    this.pdfUrl,
    this.imageUrl,
    this.invoiceDate,
    this.reservationNumber,
    this.totalAmount,
    this.error,
  });
}

enum MigrationAction {
  movedInvoiceFromOrders,
  extractedTruckReceiptToInvoices,
  mergedTruckReceiptIntoExistingInvoice,
}

class MigratedInvoiceResult {
  final String invoiceId;
  final String? sourceOrderId;
  final MigrationAction action;
  final bool dryRun;
  final String invoiceCategory;
  final String? pdfUrl;
  final String? imageUrl;
  final String? price;

  const MigratedInvoiceResult({
    required this.invoiceId,
    this.sourceOrderId,
    required this.action,
    required this.dryRun,
    required this.invoiceCategory,
    this.pdfUrl,
    this.imageUrl,
    this.price,
  });
}

class ConsolidatedTruckResult {
  final String childOrderId;
  final String parentTruckOrderId;
  final bool dryRun;
  final String? pdfUrl;
  final String? imageUrl;
  final String? price;

  const ConsolidatedTruckResult({
    required this.childOrderId,
    required this.parentTruckOrderId,
    required this.dryRun,
    this.pdfUrl,
    this.imageUrl,
    this.price,
  });
}

enum PriceMismatchDecision {
  useOcr,
  keepExisting,
  manual,
  skip,
  useOcrForAll,
  keepExistingForAll,
}

class PriceMismatchResolution {
  final PriceMismatchDecision decision;
  final int? manualAmount;

  const PriceMismatchResolution(this.decision, {this.manualAmount});
}

class PriceMismatchContext {
  final String invoiceId;
  final String collectionId;
  final String objectName;
  final String date;
  final String pdfName;
  final String pdfUrl;
  final int recordedAmount;
  final String recordedPriceRaw;
  final int ocrAmount;
  final String ocrMethod;
  final List<String> matchedAmountLines;

  const PriceMismatchContext({
    required this.invoiceId,
    required this.collectionId,
    required this.objectName,
    required this.date,
    required this.pdfName,
    required this.pdfUrl,
    required this.recordedAmount,
    required this.recordedPriceRaw,
    required this.ocrAmount,
    required this.ocrMethod,
    this.matchedAmountLines = const [],
  });
}

typedef PriceMismatchResolver = Future<PriceMismatchResolution> Function(
  PriceMismatchContext context,
);

enum PriceCheckAction {
  matched,
  updatedToOcr,
  updatedToManual,
  keptExisting,
  skipped,
  dryRunWouldUpdateToOcr,
  dryRunWouldUpdateToManual,
  mismatchUnresolved,
  ocrUnavailable,
  failed,
}

class PriceCheckItemResult {
  final String invoiceId;
  final String pdfFileId;
  final String pdfName;
  final String? pdfUrl;
  final int recordedAmount;
  final int ocrAmount;
  final int? appliedAmount;
  final String ocrMethod;
  final PriceCheckAction action;
  final String? error;

  const PriceCheckItemResult({
    required this.invoiceId,
    required this.pdfFileId,
    required this.pdfName,
    this.pdfUrl,
    required this.recordedAmount,
    required this.ocrAmount,
    this.appliedAmount,
    required this.ocrMethod,
    required this.action,
    this.error,
  });
}

class CapsuleIssue {
  final String orderId;
  final String capsuleType;
  final String severity; // 'error' | 'warning'
  final List<String> issues;

  const CapsuleIssue({
    required this.orderId,
    required this.capsuleType,
    required this.severity,
    required this.issues,
  });
}

class ReconnectSummary {
  final int totalDrivePdfs;
  final int alreadyLinkedCount;
  final int orphanedCount;
  final int migratedToInvoicesCount;
  final int consolidatedTruckCount;
  final int discardedDuplicatesCount;
  final List<ReconnectItemResult> results;
  final List<MigratedInvoiceResult> migratedResults;
  final List<ConsolidatedTruckResult> consolidatedResults;
  final List<PriceCheckItemResult> priceCheckResults;
  final List<CapsuleIssue> capsuleIssues;

  const ReconnectSummary({
    required this.totalDrivePdfs,
    required this.alreadyLinkedCount,
    required this.orphanedCount,
    this.migratedToInvoicesCount = 0,
    this.consolidatedTruckCount = 0,
    this.discardedDuplicatesCount = 0,
    required this.results,
    this.migratedResults = const [],
    this.consolidatedResults = const [],
    this.priceCheckResults = const [],
    this.capsuleIssues = const [],
  });

  int get reconnectedCount => results
      .where((r) =>
          r.action == ReconnectAction.reconnectedToExisting ||
          r.action == ReconnectAction.createdNewEntry)
      .length;

  int get failedCount =>
      results.where((r) => r.action == ReconnectAction.failed).length;

  int get priceMismatchCount => priceCheckResults
      .where((p) => p.ocrAmount > 0 && p.ocrAmount != p.recordedAmount)
      .length;

  int get priceUpdatedCount => priceCheckResults
      .where((p) =>
          p.action == PriceCheckAction.updatedToOcr ||
          p.action == PriceCheckAction.updatedToManual)
      .length;
}

enum RelinkAction {
  updatedImageUrl,
  dryRunWouldUpdate,
  failed,
}

class RelinkItemResult {
  final String orderId;
  final RelinkAction action;
  final String? imageUrl;
  final String? error;

  const RelinkItemResult({
    required this.orderId,
    required this.action,
    this.imageUrl,
    this.error,
  });
}

class RelinkExistingOrdersSummary {
  final int scannedOrdersCount;
  final List<RelinkItemResult> results;

  const RelinkExistingOrdersSummary({
    required this.scannedOrdersCount,
    required this.results,
  });

  int get updatedCount =>
      results.where((r) => r.action == RelinkAction.updatedImageUrl).length;

  int get failedCount =>
      results.where((r) => r.action == RelinkAction.failed).length;
}

/// Drive / Firestore / PDF 操作を抽象化するゲートウェイ（テスト容易性のため）
abstract class DrivePdfReconnectGateway {
  Future<List<DrivePdfFile>> listPdfFiles({String? folderId});
  Future<List<DrivePdfFile>> listImageFiles({String? folderId});
  Future<Map<String, List<String>>> fetchRentacarReservationDictionary();
  Future<String> ensurePublicWebViewLink(String fileId);
  Future<File> downloadPdf({required String fileId, required File destination});
  Future<List<Map<String, dynamic>>> listAllDocuments(String collectionId);
  Future<InvoiceCapsule> extractInvoiceCapsule(File pdfFile);
  Future<MechanicalOcrResult> extractInvoiceMechanical(File pdfFile);
  Future<ShiftCapsule?> retrieveShift(DateTime date);
  Future<InvoiceCapsule> processToJpgWithWatermark(
      File pdfFile, ShiftCapsule shift, InvoiceCapsule invoice);
  Future<String> uploadImage({required String name, required File file});
  Future<void> saveDocument({
    required String collectionId,
    required String docId,
    required Map<String, dynamic> data,
    List<String> fieldsToDelete = const [],
  });
  Future<void> deleteDocument({
    required String collectionId,
    required String docId,
  });
  Future<void> trashDriveFile(String fileId);
}

class DefaultDrivePdfReconnectGateway implements DrivePdfReconnectGateway {
  final GDriveService _drive;
  final FirestoreService _firestore;
  final PdfService _pdf;
  final SpreadSheetService? _spreadsheet;
  final GmailService? _gmail;

  DefaultDrivePdfReconnectGateway(
    this._drive,
    this._firestore,
    this._pdf, {
    SpreadSheetService? spreadsheet,
    GmailService? gmail,
  })  : _spreadsheet = spreadsheet,
        _gmail = gmail;

  @override
  Future<List<DrivePdfFile>> listPdfFiles({String? folderId}) =>
      _drive.listPdfFiles(folderId: folderId);

  @override
  Future<List<DrivePdfFile>> listImageFiles({String? folderId}) =>
      _drive.listImageFiles(folderId: folderId);

  @override
  Future<Map<String, List<String>>> fetchRentacarReservationDictionary() async {
    if (_gmail == null) return const {};
    final messages = await _gmail!.fetchMessageList(
      'subject:("【ニッポンレンタカー】ご予約")',
    );
    if (messages.isEmpty) return const {};

    final bodies = <String>[];
    for (final meta in messages) {
      final msgId = meta.id;
      if (msgId == null || msgId.isEmpty) continue;
      final detail = await _gmail!.getMessageDetails(msgId);
      final body = _gmail!.getPlainTextBody(detail);
      if (body != null && body.trim().isNotEmpty) {
        bodies.add(body);
      }
    }
    return DrivePdfReconnectWorkflow.parseRentacarEmailDictionary(bodies);
  }

  @override
  Future<String> ensurePublicWebViewLink(String fileId) =>
      _drive.ensurePublicWebViewLink(fileId);

  @override
  Future<File> downloadPdf({
    required String fileId,
    required File destination,
  }) =>
      _drive.downloadFile(fileId: fileId, destination: destination);

  @override
  Future<List<Map<String, dynamic>>> listAllDocuments(String collectionId) =>
      _firestore.listAllDocuments(collectionId: collectionId);

  @override
  Future<InvoiceCapsule> extractInvoiceCapsule(File pdfFile) =>
      _pdf.ExtractInvoiceCapsule(pdfFile);

  @override
  Future<MechanicalOcrResult> extractInvoiceMechanical(File pdfFile) =>
      _pdf.extractInvoiceMechanical(pdfFile);

  @override
  Future<ShiftCapsule?> retrieveShift(DateTime date) async {
    if (_spreadsheet == null) return null;
    return _spreadsheet!.retriveTruckData(date);
  }

  @override
  Future<InvoiceCapsule> processToJpgWithWatermark(
    File pdfFile,
    ShiftCapsule shift,
    InvoiceCapsule invoice,
  ) =>
      _pdf.processToJpgWithWatermark(pdfFile, shift, invoice);

  @override
  Future<String> uploadImage({required String name, required File file}) =>
      _drive.uploadFile(name: name, file: file);

  @override
  Future<void> saveDocument({
    required String collectionId,
    required String docId,
    required Map<String, dynamic> data,
    List<String> fieldsToDelete = const [],
  }) =>
      _firestore.saveDocument(
        collectionId: collectionId,
        docId: docId,
        data: data,
        fieldsToDelete: fieldsToDelete,
      );

  @override
  Future<void> deleteDocument({
    required String collectionId,
    required String docId,
  }) =>
      _firestore.deleteDocument(
        collectionId: collectionId,
        docId: docId,
      );

  @override
  Future<void> trashDriveFile(String fileId) => _drive.trashFile(fileId);
}

class DrivePdfReconnectWorkflow {
  static const List<String> _legacyEmbeddedReceiptFields = [
    'pdfUrl',
    'imageUrl',
    'receiptUrl',
    'receiptDate',
    'receiptAmount',
    'receiptIssuer',
    'receiptImageBase64',
  ];

  final DrivePdfReconnectGateway _gateway;
  final Uuid _uuid;

  DrivePdfReconnectWorkflow(
    GDriveService drive,
    FirestoreService firestore,
    PdfService pdf, {
    SpreadSheetService? spreadsheet,
    GmailService? gmail,
    Uuid? uuid,
  })  : _gateway = DefaultDrivePdfReconnectGateway(
          drive,
          firestore,
          pdf,
          spreadsheet: spreadsheet,
          gmail: gmail,
        ),
        _uuid = uuid ?? const Uuid();

  DrivePdfReconnectWorkflow.withGateway(
    this._gateway, {
    Uuid? uuid,
  }) : _uuid = uuid ?? const Uuid();

  /// コンソール上で PDF 機械 OCR 価格と記録価格の不一致を確認し、対応方針を尋ねる
  static Future<PriceMismatchResolution> promptPriceMismatchInConsole(
    PriceMismatchContext context,
  ) {
    return promptPriceMismatchWithIo(
      context,
      readLine: stdin.readLineSync,
      writeLine: stdout.writeln,
      writePrompt: stdout.write,
    );
  }

  /// I/O 注入可能な価格不一致プロンプト（テスト容易性のため）
  static Future<PriceMismatchResolution> promptPriceMismatchWithIo(
    PriceMismatchContext context, {
    required String? Function() readLine,
    required void Function(String) writeLine,
    void Function(String)? writePrompt,
  }) async {
    final writeInline = writePrompt ?? writeLine;
    writeLine('');
    writeLine('============================================================');
    writeLine('【価格不一致検出】PDF 機械 OCR との差異が見つかりました');
    writeLine('  Invoice ID   : ${context.invoiceId} (${context.collectionId})');
    if (context.objectName.isNotEmpty) {
      writeLine('  件名         : ${context.objectName}');
    }
    if (context.date.isNotEmpty) {
      writeLine('  日付         : ${context.date}');
    }
    writeLine('  PDF ファイル : ${context.pdfName}');
    if (context.pdfUrl.isNotEmpty) {
      writeLine('  PDF URL      : ${context.pdfUrl}');
    }
    writeLine(
      '  現在の記録値 : ¥${context.recordedAmount}'
      '${context.recordedPriceRaw.isNotEmpty && context.recordedPriceRaw != context.recordedAmount.toString() ? ' (raw: ${context.recordedPriceRaw})' : ''}',
    );
    writeLine(
      '  機械OCR抽出値: ¥${context.ocrAmount} (方式: ${context.ocrMethod})',
    );
    if (context.matchedAmountLines.isNotEmpty) {
      writeLine('  OCR該当行    :');
      for (final line in context.matchedAmountLines) {
        writeLine('    - $line');
      }
    }
    writeLine('------------------------------------------------------------');
    writeLine('どうしますか？');
    writeLine('  [1] 機械OCRの価格 (¥${context.ocrAmount}) で上書き更新する');
    writeLine('  [2] 現在の記録価格 (¥${context.recordedAmount}) を維持する');
    writeLine('  [3] 手動で正しい金額を入力する');
    writeLine('  [4] スキップ（後で確認・Enterのみでもスキップ）');
    writeLine('  [a] 以降すべて機械OCRの価格を採用する');
    writeLine('  [k] 以降すべて現在の記録価格を維持する');

    while (true) {
      writeInline('選択 [1/2/3/4/a/k]: ');
      final raw = readLine();
      if (raw == null) {
        return const PriceMismatchResolution(PriceMismatchDecision.skip);
      }
      final input = raw.trim().toLowerCase();
      switch (input) {
        case '1':
          return const PriceMismatchResolution(PriceMismatchDecision.useOcr);
        case '2':
          return const PriceMismatchResolution(
              PriceMismatchDecision.keepExisting);
        case 'a':
          return const PriceMismatchResolution(
              PriceMismatchDecision.useOcrForAll);
        case 'k':
          return const PriceMismatchResolution(
              PriceMismatchDecision.keepExistingForAll);
        case '':
        case '4':
          return const PriceMismatchResolution(PriceMismatchDecision.skip);
        case '3':
          while (true) {
            writeInline('正しい金額（円・数字のみ / 空欄でキャンセル）: ');
            final amountRaw = readLine();
            if (amountRaw == null || amountRaw.trim().isEmpty) {
              break;
            }
            final parsed =
                int.tryParse(amountRaw.replaceAll(RegExp(r'[^0-9]'), ''));
            if (parsed != null && parsed > 0) {
              return PriceMismatchResolution(
                PriceMismatchDecision.manual,
                manualAmount: parsed,
              );
            }
            writeLine('正の整数を入力してください。');
          }
          break;
        default:
          writeLine('無効な選択です。1, 2, 3, 4, a, k のいずれかを入力してください。');
      }
    }
  }

  /// Google Drive 内の PDF を検出して `invoices` コレクションへ再接続・移行し、価格を機械 OCR 検証する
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
    print('Drive PDF reconnect workflow started (dryRun: $dryRun).');

    final resolvedCollectionId = collectionId ??
        await _readAssetOrDefault('FIRESTORE_COLLECTION', 'orders');
    final resolvedInvoicesCollectionId = invoicesCollectionId ??
        await _readAssetOrDefault('FIRESTORE_INVOICES_COLLECTION', 'invoices');
    final resolvedBaseUrl =
        baseUrl ?? await _readAssetOrDefault('BASE_URL', '');
    final resolvedTmpDir = tmpDirPath ??
        await _readAssetOrDefault('TMP_DIR', Directory.systemTemp.path);

    final tmpDir =
        Directory(path.join(resolvedTmpDir, 'drive_reconnect_${_uuid.v4()}'));
    if (!await tmpDir.exists()) {
      await tmpDir.create(recursive: true);
    }

    try {
      // 1. Google Drive 内の PDF・画像一覧を取得
      final drivePdfs = await _gateway.listPdfFiles(folderId: folderId);
      final driveImages = await _gateway.listImageFiles(folderId: folderId);
      print(
        'Found ${drivePdfs.length} PDF(s) and ${driveImages.length} image(s) in Google Drive.',
      );

      // 2. Firebase 内の全対象コレクションを走査し、既に参照されている Drive ファイル ID を収集
      final collectionsToScan = <String>{
        resolvedCollectionId,
        resolvedInvoicesCollectionId,
        'payment/matched/records',
        'payment/unmatched/records',
        ...?extraCollectionsToScan,
      }.where((c) => c.trim().isNotEmpty).toList();

      final ordersDocs = <Map<String, dynamic>>[];
      final invoicesDocs = <Map<String, dynamic>>[];
      final referencedDriveIds = <String>{};

      for (final col in collectionsToScan) {
        try {
          final docs = await _gateway.listAllDocuments(col);
          if (col == resolvedCollectionId) {
            ordersDocs.addAll(docs);
          }
          if (col == resolvedInvoicesCollectionId) {
            invoicesDocs.addAll(docs);
          }
          for (final doc in docs) {
            referencedDriveIds.addAll(extractDriveFileIdsFromValue(doc));
          }
        } catch (e) {
          print('Skipping collection "$col" during scan: $e');
        }
      }

      // 2.5 orders 内に残っている領収書・請求書（capsuleType=invoice や埋め込み領収書フィールド）を invoices コレクションへ移行
      final migratedResults = await _migrateOrdersReceiptsToInvoices(
        ordersDocs: ordersDocs,
        invoicesDocs: invoicesDocs,
        drivePdfs: drivePdfs,
        ordersCollectionId: resolvedCollectionId,
        invoicesCollectionId: resolvedInvoicesCollectionId,
        baseUrl: resolvedBaseUrl,
        dryRun: dryRun,
      );
      final migratedToInvoicesCount = migratedResults.length;

      // 2.6 同一日時・同一内容の重複 PDF / 画像は最新のものだけ残し他を破棄
      final results = <ReconnectItemResult>[];
      final pdfDedup = await _deduplicateDriveFiles(
        files: drivePdfs,
        ordersDocs: ordersDocs,
        invoicesDocs: invoicesDocs,
        referencedDriveIds: referencedDriveIds,
        ordersCollectionId: resolvedCollectionId,
        invoicesCollectionId: resolvedInvoicesCollectionId,
        urlField: 'pdfUrl',
        dryRun: dryRun,
      );
      final activeDrivePdfs = pdfDedup.kept;
      for (final dup in pdfDedup.discarded) {
        results.add(
          ReconnectItemResult(
            pdfFile: dup,
            action: dryRun
                ? ReconnectAction.dryRunWouldDiscardDuplicate
                : ReconnectAction.discardedDuplicate,
          ),
        );
      }

      final imageDedup = await _deduplicateDriveFiles(
        files: driveImages,
        ordersDocs: ordersDocs,
        invoicesDocs: invoicesDocs,
        referencedDriveIds: referencedDriveIds,
        ordersCollectionId: resolvedCollectionId,
        invoicesCollectionId: resolvedInvoicesCollectionId,
        urlField: 'imageUrl',
        dryRun: dryRun,
      );
      final activeDriveImages = imageDedup.kept;

      // 3. Firebase に対応エントリがない孤立 PDF を抽出
      final orphanedPdfs = activeDrivePdfs
          .where((pdf) => !referencedDriveIds.contains(pdf.id))
          .toList();

      final alreadyLinkedCount = activeDrivePdfs.length - orphanedPdfs.length;
      print(
        'Drive PDFs: total=${drivePdfs.length}, active=${activeDrivePdfs.length}, linked=$alreadyLinkedCount, orphaned=${orphanedPdfs.length}, discardedDuplicates=${pdfDedup.discarded.length}, migratedToInvoices=$migratedToInvoicesCount',
      );

      // 3.5 孤立 PDF がある場合は Gmail からニッポンレンタカー予約開始日 -> 予約番号辞書を一括構築
      Map<String, List<String>> rentacarReservationsByDate = const {};
      if (orphanedPdfs.isNotEmpty) {
        try {
          rentacarReservationsByDate =
              await _gateway.fetchRentacarReservationDictionary();
          final totalEntries = rentacarReservationsByDate.values
              .fold<int>(0, (sum, list) => sum + list.length);
          print(
            'Loaded Rent-A-Car reservation dictionary from Gmail: ${rentacarReservationsByDate.length} date(s), $totalEntries reservation(s).',
          );
        } catch (e) {
          print(
            'Rent-A-Car Gmail reservation dictionary unavailable, continuing without it: $e',
          );
        }
      }

      // 4. 孤立 PDF ごとに解析して invoices コレクションへ再接続
      final downloadedPdfsByFileId = <String, File>{};
      for (final pdfFileMeta in orphanedPdfs) {
        final result = await _reconnectSinglePdf(
          pdfFileMeta: pdfFileMeta,
          driveImages: activeDriveImages,
          ordersDocs: ordersDocs,
          invoicesDocs: invoicesDocs,
          rentacarReservationsByDate: rentacarReservationsByDate,
          ordersCollectionId: resolvedCollectionId,
          invoicesCollectionId: resolvedInvoicesCollectionId,
          baseUrl: resolvedBaseUrl,
          tmpDir: tmpDir,
          downloadedPdfsByFileId: downloadedPdfsByFileId,
          dryRun: dryRun,
          generateWatermarkImage: generateWatermarkImage,
          markAsLineSent: markAsLineSent,
        );
        results.add(result);
      }

      // 4.5 すべての PDF 付き invoice の価格を機械的 OCR で再検証し、差異があれば確認する
      final priceCheckResults = verifyPdfPrices
          ? await _verifyInvoicePdfPrices(
              invoicesDocs: invoicesDocs,
              ordersDocs: ordersDocs,
              drivePdfs: activeDrivePdfs,
              ordersCollectionId: resolvedCollectionId,
              invoicesCollectionId: resolvedInvoicesCollectionId,
              tmpDir: tmpDir,
              downloadedPdfsByFileId: downloadedPdfsByFileId,
              dryRun: dryRun,
              onPriceMismatch: onPriceMismatch,
            )
          : const <PriceCheckItemResult>[];

      // 5. 全 OrderCapsule / Invoice の整合性・構造チェック
      final capsuleIssues = validateOrderCapsules(
        ordersDocs,
        invoicesDocs: invoicesDocs,
      );
      if (capsuleIssues.isNotEmpty) {
        print('Capsule integrity check found ${capsuleIssues.length} issue(s).');
      }

      final summary = ReconnectSummary(
        totalDrivePdfs: drivePdfs.length,
        alreadyLinkedCount: alreadyLinkedCount,
        orphanedCount: orphanedPdfs.length,
        migratedToInvoicesCount: migratedToInvoicesCount,
        discardedDuplicatesCount: pdfDedup.discarded.length,
        results: results,
        migratedResults: migratedResults,
        priceCheckResults: priceCheckResults,
        capsuleIssues: capsuleIssues,
      );

      print(
        'Drive PDF reconnect workflow finished: reconnected=${summary.reconnectedCount}, migrated=$migratedToInvoicesCount, priceMismatches=${summary.priceMismatchCount}, priceUpdated=${summary.priceUpdatedCount}, failed=${summary.failedCount}.',
      );
      return summary;
    } catch (e, stackTrace) {
      print('Critical error in DrivePdfReconnectWorkflow: $e');
      print(stackTrace);
      await GASNotifyService.notifyErrorToGas(
        'Critical error in DrivePdfReconnectWorkflow: $e',
      );
      rethrow;
    } finally {
      if (await tmpDir.exists()) {
        await tmpDir.delete(recursive: true);
      }
    }
  }

  /// PDF 価格の機械 OCR 検証のみを単独実行するフロー
  Future<List<PriceCheckItemResult>> runVerifyPdfPricesFlow({
    String? folderId,
    String? collectionId,
    String? invoicesCollectionId,
    String? tmpDirPath,
    bool dryRun = false,
    PriceMismatchResolver? onPriceMismatch,
  }) async {
    print('Drive PDF mechanical price verification started (dryRun: $dryRun).');

    final resolvedCollectionId = collectionId ??
        await _readAssetOrDefault('FIRESTORE_COLLECTION', 'orders');
    final resolvedInvoicesCollectionId = invoicesCollectionId ??
        await _readAssetOrDefault('FIRESTORE_INVOICES_COLLECTION', 'invoices');
    final resolvedTmpDir = tmpDirPath ??
        await _readAssetOrDefault('TMP_DIR', Directory.systemTemp.path);

    final tmpDir =
        Directory(path.join(resolvedTmpDir, 'drive_price_check_${_uuid.v4()}'));
    if (!await tmpDir.exists()) {
      await tmpDir.create(recursive: true);
    }

    try {
      final drivePdfs = await _gateway.listPdfFiles(folderId: folderId);
      final ordersDocs = await _gateway.listAllDocuments(resolvedCollectionId);
      final invoicesDocs =
          await _gateway.listAllDocuments(resolvedInvoicesCollectionId);

      return await _verifyInvoicePdfPrices(
        invoicesDocs: invoicesDocs,
        ordersDocs: ordersDocs,
        drivePdfs: drivePdfs,
        ordersCollectionId: resolvedCollectionId,
        invoicesCollectionId: resolvedInvoicesCollectionId,
        tmpDir: tmpDir,
        downloadedPdfsByFileId: {},
        dryRun: dryRun,
        onPriceMismatch: onPriceMismatch,
      );
    } finally {
      if (await tmpDir.exists()) {
        await tmpDir.delete(recursive: true);
      }
    }
  }

  /// 既存の請求書・注文に対して、対応する JPG (`Invoice_yyyy/mm/dd.jpg`) などを再紐付けする独立フロー
  Future<RelinkExistingOrdersSummary> runRelinkExistingOrdersFlow({
    String? folderId,
    String? collectionId,
    String? invoicesCollectionId,
    bool dryRun = false,
  }) async {
    print('Drive existing-orders relink flow started (dryRun: $dryRun).');

    final resolvedCollectionId = collectionId ??
        await _readAssetOrDefault('FIRESTORE_COLLECTION', 'orders');
    final resolvedInvoicesCollectionId = invoicesCollectionId ??
        await _readAssetOrDefault('FIRESTORE_INVOICES_COLLECTION', 'invoices');

    try {
      final drivePdfs = await _gateway.listPdfFiles(folderId: folderId);
      final driveImages = await _gateway.listImageFiles(folderId: folderId);

      final invoicesDocs = await _gateway.listAllDocuments(resolvedInvoicesCollectionId);
      final ordersDocs = await _gateway.listAllDocuments(resolvedCollectionId);

      final docsWithCollection = <({String col, Map<String, dynamic> doc})>[
        for (final doc in invoicesDocs)
          (col: resolvedInvoicesCollectionId, doc: doc),
        for (final doc in ordersDocs) (col: resolvedCollectionId, doc: doc),
      ];

      final pdfById = {for (final pdf in drivePdfs) pdf.id: pdf};
      final results = <RelinkItemResult>[];

      for (final entry in docsWithCollection) {
        final doc = entry.doc;
        final targetCollection = entry.col;
        final existingImageUrl = doc['imageUrl']?.toString().trim() ?? '';
        if (existingImageUrl.isNotEmpty) continue;

        final pdfUrl = doc['pdfUrl']?.toString().trim() ?? '';
        final pdfId = extractDriveFileId(pdfUrl);
        if (pdfId == null) continue;

        final pdfFile = pdfById[pdfId];
        if (pdfFile == null) continue;

        final matchingImage = findMatchingDriveImage(
          pdfFile: pdfFile,
          driveImages: driveImages,
        );
        if (matchingImage == null) continue;

        final docId = doc['id']?.toString().trim() ?? '';
        if (docId.isEmpty) continue;

        if (dryRun) {
          print(
            '[DRY RUN] Would relink image ${matchingImage.name} (${matchingImage.id}) -> $targetCollection/$docId',
          );
          results.add(
            RelinkItemResult(
              orderId: docId,
              action: RelinkAction.dryRunWouldUpdate,
              imageUrl: matchingImage.webViewLink,
            ),
          );
          continue;
        }

        try {
          final imageUrl =
              await _gateway.ensurePublicWebViewLink(matchingImage.id);
          await _gateway.saveDocument(
            collectionId: targetCollection,
            docId: docId,
            data: {
              'imageUrl': imageUrl,
              'lastUpdated': DateTime.now().toUtc().toIso8601String(),
            },
          );
          doc['imageUrl'] = imageUrl;
          print(
            'Relinked matching image ${matchingImage.name} (${matchingImage.id}) -> $targetCollection/$docId',
          );
          results.add(
            RelinkItemResult(
              orderId: docId,
              action: RelinkAction.updatedImageUrl,
              imageUrl: imageUrl,
            ),
          );
        } catch (e) {
          print('Failed to relink imageUrl for $targetCollection/$docId: $e');
          results.add(
            RelinkItemResult(
              orderId: docId,
              action: RelinkAction.failed,
              error: e.toString(),
            ),
          );
        }
      }

      final summary = RelinkExistingOrdersSummary(
        scannedOrdersCount: docsWithCollection.length,
        results: results,
      );
      print(
        'Drive existing-orders relink flow finished: updated=${summary.updatedCount}, failed=${summary.failedCount}.',
      );
      return summary;
    } catch (e, stackTrace) {
      print('Critical error in runRelinkExistingOrdersFlow: $e');
      print(stackTrace);
      await GASNotifyService.notifyErrorToGas(
        'Critical error in runRelinkExistingOrdersFlow: $e',
      );
      rethrow;
    }
  }

  Future<ReconnectItemResult> _reconnectSinglePdf({
    required DrivePdfFile pdfFileMeta,
    required List<DrivePdfFile> driveImages,
    required List<Map<String, dynamic>> ordersDocs,
    required List<Map<String, dynamic>> invoicesDocs,
    required Map<String, List<String>> rentacarReservationsByDate,
    required String ordersCollectionId,
    required String invoicesCollectionId,
    required String baseUrl,
    required Directory tmpDir,
    required Map<String, File> downloadedPdfsByFileId,
    required bool dryRun,
    required bool generateWatermarkImage,
    required bool markAsLineSent,
  }) async {
    try {
      final localPdf = File(path.join(tmpDir.path, '${pdfFileMeta.id}.pdf'));
      await _gateway.downloadPdf(
        fileId: pdfFileMeta.id,
        destination: localPdf,
      );
      downloadedPdfsByFileId[pdfFileMeta.id] = localPdf;

      InvoiceCapsule invoice;
      try {
        invoice = await _gateway.extractInvoiceCapsule(localPdf);
      } catch (e) {
        print(
            'PDF text extraction failed for ${pdfFileMeta.name}, using metadata fallback: $e');
        invoice = InvoiceCapsule();
      }

      final fileNameDate = inferDateFromPdfFileName(pdfFileMeta.name);
      if (invoice.invoiceDate.trim().isEmpty) {
        invoice.invoiceDate = inferDateFromPdfMeta(pdfFileMeta);
      }
      if (invoice.relatedOrderId.trim().isEmpty) {
        final knownOrderIds = <String>[
          ...ordersDocs
              .map((doc) => doc['id']?.toString().trim() ?? '')
              .where((id) => id.isNotEmpty),
          ...invoicesDocs
              .map((doc) => doc['id']?.toString().trim() ?? '')
              .where((id) => id.isNotEmpty),
        ];
        invoice.relatedOrderId = inferReservationNumberFromPdfMeta(
          pdfFileMeta,
          knownOrderIds: knownOrderIds,
        );
      }
      if (invoice.relatedOrderId.trim().isEmpty) {
        final lookupDate = invoice.invoiceDate.trim().isNotEmpty
            ? invoice.invoiceDate
            : fileNameDate;
        if (lookupDate.isNotEmpty) {
          invoice.relatedOrderId = resolveReservationIdFromDictionary(
            date: lookupDate,
            reservationsByDate: rentacarReservationsByDate,
            ordersDocs: ordersDocs,
          );
        }
        if (invoice.relatedOrderId.trim().isEmpty &&
            fileNameDate.isNotEmpty &&
            fileNameDate != invoice.invoiceDate.trim()) {
          invoice.relatedOrderId = resolveReservationIdFromDictionary(
            date: fileNameDate,
            reservationsByDate: rentacarReservationsByDate,
            ordersDocs: ordersDocs,
          );
        }
      }

      final pdfUrl = dryRun
          ? pdfFileMeta.webViewLink
          : await _gateway.ensurePublicWebViewLink(pdfFileMeta.id);

      final matchingImage = findMatchingDriveImage(
        pdfFile: pdfFileMeta,
        driveImages: driveImages,
      );
      final matchedImageUrl = matchingImage == null
          ? null
          : (dryRun
              ? matchingImage.webViewLink
              : await _gateway.ensurePublicWebViewLink(matchingImage.id));

      // 1. まず invoices コレクション内の未紐付け請求書から接続先を探す
      final matchedInvoiceDoc = findMatchingOrderWithoutPdf(
        ordersDocs: invoicesDocs,
        invoice: invoice,
        reservationNumber: invoice.relatedOrderId,
        matchingImageId: matchingImage?.id,
        fileNameDate: fileNameDate,
      );

      if (matchedInvoiceDoc != null) {
        final invoiceId = matchedInvoiceDoc['id']?.toString() ?? '';
        if (invoiceId.isEmpty) {
          throw StateError('Matched invoice document has empty id.');
        }

        if (dryRun) {
          print(
              '[DRY RUN] Would reconnect PDF ${pdfFileMeta.name} (${pdfFileMeta.id}) -> existing invoice $invoiceId');
          matchedInvoiceDoc['pdfUrl'] = pdfUrl;
          return ReconnectItemResult(
            pdfFile: pdfFileMeta,
            action: ReconnectAction.dryRunMatchedExisting,
            orderId: invoiceId,
            pdfUrl: pdfUrl,
            imageUrl: matchedImageUrl,
            invoiceDate: invoice.invoiceDate,
            reservationNumber: invoice.relatedOrderId,
            totalAmount: invoice.totalAmount,
          );
        }

        final shift = await _resolveShiftForDate(invoice.invoiceDate);
        final existingImageUrl =
            matchedInvoiceDoc['imageUrl']?.toString().trim() ?? '';
        final imageUrl = await _resolveOrGenerateImageUrl(
          localPdf: localPdf,
          pdfFileMeta: pdfFileMeta,
          shift: shift,
          invoice: invoice,
          matchedImageUrl: matchedImageUrl ??
              (existingImageUrl.isNotEmpty ? existingImageUrl : null),
          generateWatermarkImage: generateWatermarkImage,
        );

        final normalizedDoc = Map<String, dynamic>.from(matchedInvoiceDoc);
        if (normalizedDoc['lastUpdated'] is DateTime) {
          normalizedDoc['lastUpdated'] =
              (normalizedDoc['lastUpdated'] as DateTime).toIso8601String();
        }
        final order = OrderCapsule.fromJson(normalizedDoc);
        final prevObjectName = order.objectName;
        final prevReserver = order.reserver;
        final prevPrice = order.price;
        final prevDate = order.date;
        final prevState = order.state;
        final prevIsLineSent = order.isLineSent;
        final prevParentId = order.parentOrderId;

        order.AggregatedData(
          shift: shift,
          invoice: invoice,
          status: prevState == State.paid ? State.paid : State.unpaid,
        );
        order.capsuleType = 'invoice';
        order.isLineSent = markAsLineSent ? true : prevIsLineSent;
        if (shift.id == '404') {
          if (prevObjectName.trim().isNotEmpty &&
              prevObjectName != '対応した行事がわかりません') {
            order.objectName = prevObjectName;
          }
          if (prevReserver.trim().isNotEmpty &&
              prevReserver != '予約者が不明です') {
            order.reserver = prevReserver;
          }
        }
        if (invoice.totalAmount <= 0 &&
            prevPrice.trim().isNotEmpty &&
            prevPrice != '不明') {
          order.price = prevPrice;
        }
        if (invoice.invoiceDate.trim().isEmpty && prevDate.trim().isNotEmpty) {
          order.date = prevDate;
        }
        if (order.url.trim().isEmpty && baseUrl.isNotEmpty) {
          order.url = '$baseUrl/order/$invoiceId';
        }

        var parentTruckId = prevParentId.trim();
        if (parentTruckId.isEmpty) {
          parentTruckId = _findParentTruckOrderId(
                ordersDocs: ordersDocs,
                reservationNumber: invoice.relatedOrderId,
                date: invoice.invoiceDate,
                fileNameDate: fileNameDate,
              ) ??
              '';
        }
        order.parentOrderId = parentTruckId;

        final isRentacar = _isRentacarCandidate(
          doc: matchedInvoiceDoc,
          pdfFileMeta: pdfFileMeta,
          invoice: invoice,
          parentTruckId: parentTruckId,
        );
        final category = (matchedInvoiceDoc['invoiceCategory']
                    ?.toString()
                    .trim()
                    .isNotEmpty ==
                true)
            ? matchedInvoiceDoc['invoiceCategory'].toString().trim()
            : (isRentacar ? 'rentacar' : 'related');

        final resolvedTotal = invoice.totalAmount > 0
            ? invoice.totalAmount
            : (_parsePositiveInt(order.price) ?? 0);
        final nowIso = DateTime.now().toUtc().toIso8601String();
        final updateData = <String, dynamic>{
          ...order.toJson(),
          'capsuleType': 'invoice',
          'invoiceCategory': category,
          'parentOrderId': parentTruckId,
          'relatedOrderId': parentTruckId,
          if (invoice.relatedOrderId.trim().isNotEmpty)
            'reservationNumber': invoice.relatedOrderId.trim(),
          if (invoice.myCompany.trim().isNotEmpty)
            'myCompany': invoice.myCompany.trim(),
          if (invoice.clientName.trim().isNotEmpty)
            'clientName': invoice.clientName.trim(),
          if (invoice.invoiceNumber.trim().isNotEmpty)
            'invoiceNumber': invoice.invoiceNumber.trim(),
          if (invoice.invoiceDate.trim().isNotEmpty)
            'invoiceDate': invoice.invoiceDate.trim(),
          if (resolvedTotal > 0) 'totalAmount': resolvedTotal,
          'pdfUrl': pdfUrl,
          'state': order.state.name,
          'lastUpdated': nowIso,
          if (imageUrl != null && imageUrl.isNotEmpty) 'imageUrl': imageUrl,
        };

        await _gateway.saveDocument(
          collectionId: invoicesCollectionId,
          docId: invoiceId,
          data: updateData,
        );
        matchedInvoiceDoc.addAll(updateData);

        if (parentTruckId.isNotEmpty) {
          await _linkInvoiceToParentTruck(
            ordersDocs: ordersDocs,
            ordersCollectionId: ordersCollectionId,
            parentTruckId: parentTruckId,
            invoiceId: invoiceId,
            isRentacar: category == 'rentacar',
            nowIso: nowIso,
          );
        }

        print(
            'Reconnected PDF ${pdfFileMeta.name} (${pdfFileMeta.id}) -> existing invoice $invoiceId');
        return ReconnectItemResult(
          pdfFile: pdfFileMeta,
          action: ReconnectAction.reconnectedToExisting,
          orderId: invoiceId,
          pdfUrl: pdfUrl,
          imageUrl: imageUrl,
          invoiceDate: invoice.invoiceDate,
          reservationNumber: invoice.relatedOrderId,
          totalAmount: invoice.totalAmount,
        );
      }

      // 2. invoices に一致がなければ親トラックを orders から特定し、新規 invoice を invoices コレクションに作成する
      final parentTruckId = _findParentTruckOrderId(
        ordersDocs: ordersDocs,
        reservationNumber: invoice.relatedOrderId,
        date: invoice.invoiceDate,
        fileNameDate: fileNameDate,
      );
      final parentTruckDoc = parentTruckId == null
          ? null
          : ordersDocs
              .where((d) => d['id']?.toString().trim() == parentTruckId)
              .firstOrNull;

      final newInvoiceId = _uuid.v4();
      if (dryRun) {
        print(
            '[DRY RUN] Would create new invoice $newInvoiceId in $invoicesCollectionId for PDF ${pdfFileMeta.name} (${pdfFileMeta.id})'
            '${parentTruckId != null ? ' linked to truck $parentTruckId' : ''}');
        return ReconnectItemResult(
          pdfFile: pdfFileMeta,
          action: ReconnectAction.dryRunWouldCreateNew,
          orderId: newInvoiceId,
          pdfUrl: pdfUrl,
          imageUrl: matchedImageUrl,
          invoiceDate: invoice.invoiceDate,
          reservationNumber: invoice.relatedOrderId,
          totalAmount: invoice.totalAmount,
        );
      }

      final shift = await _resolveShiftForDate(invoice.invoiceDate);

      final imageUrl = await _resolveOrGenerateImageUrl(
        localPdf: localPdf,
        pdfFileMeta: pdfFileMeta,
        shift: shift,
        invoice: invoice,
        matchedImageUrl: matchedImageUrl,
        generateWatermarkImage: generateWatermarkImage,
      );

      final order = OrderCapsule(
        id: newInvoiceId,
        capsuleType: 'invoice',
        isLineSent: markAsLineSent,
        parentOrderId: parentTruckId ?? '',
      );
      order.AggregatedData(
        shift: shift,
        invoice: invoice,
        status: State.unpaid,
      );
      // AggregatedData が isLineSent=false にリセットするため再設定
      order.isLineSent = markAsLineSent;
      order.capsuleType = 'invoice';
      order.parentOrderId = parentTruckId ?? '';
      if (baseUrl.isNotEmpty) {
        order.url = '$baseUrl/order/$newInvoiceId';
      }

      if ((order.objectName.trim().isEmpty ||
              order.objectName == '対応した行事がわかりません') &&
          parentTruckDoc != null) {
        final parentObj = parentTruckDoc['objectName']?.toString().trim() ?? '';
        if (parentObj.isNotEmpty && parentObj != '対応した行事がわかりません') {
          order.objectName = parentObj;
        }
      }
      if ((order.reserver.trim().isEmpty || order.reserver == '予約者が不明です') &&
          parentTruckDoc != null) {
        final parentReserver =
            parentTruckDoc['reserver']?.toString().trim() ?? '';
        if (parentReserver.isNotEmpty && parentReserver != '予約者が不明です') {
          order.reserver = parentReserver;
        }
      }
      if (order.objectName.trim().isEmpty ||
          order.objectName == '対応した行事がわかりません') {
        order.objectName = invoice.clientName.isNotEmpty
            ? '${invoice.clientName} 請求書'
            : (pdfFileMeta.name.isNotEmpty ? pdfFileMeta.name : '請求書');
      }

      final isRentacar = _isRentacarCandidate(
        pdfFileMeta: pdfFileMeta,
        invoice: invoice,
        parentTruckId: parentTruckId ?? '',
      );
      final category = isRentacar ? 'rentacar' : 'related';
      final nowIso = DateTime.now().toUtc().toIso8601String();
      final reservationNumber = invoice.relatedOrderId.trim().isNotEmpty
          ? invoice.relatedOrderId.trim()
          : (parentTruckId ?? '');

      final saveData = <String, dynamic>{
        ...order.toJson(),
        'capsuleType': 'invoice',
        'invoiceCategory': category,
        'parentOrderId': parentTruckId ?? '',
        'relatedOrderId': parentTruckId ?? '',
        if (reservationNumber.isNotEmpty)
          'reservationNumber': reservationNumber,
        'clientName': invoice.clientName,
        'myCompany': invoice.myCompany.isNotEmpty
            ? invoice.myCompany
            : (isRentacar ? 'ニッポンレンタカー' : ''),
        'invoiceDate': invoice.invoiceDate,
        'totalAmount': invoice.totalAmount,
        'invoiceNumber': invoice.invoiceNumber,
        'lastUpdated': nowIso,
        'createdAt':
            (pdfFileMeta.createdTime ?? DateTime.now()).toUtc().toIso8601String(),
        'pdfUrl': pdfUrl,
        'state': State.unpaid.name,
        if (imageUrl != null && imageUrl.isNotEmpty) 'imageUrl': imageUrl,
        'reconnectedFromDrive': true,
      };

      await _gateway.saveDocument(
        collectionId: invoicesCollectionId,
        docId: newInvoiceId,
        data: saveData,
      );
      invoicesDocs.add(saveData);

      if (parentTruckId != null && parentTruckId.isNotEmpty) {
        await _linkInvoiceToParentTruck(
          ordersDocs: ordersDocs,
          ordersCollectionId: ordersCollectionId,
          parentTruckId: parentTruckId,
          invoiceId: newInvoiceId,
          isRentacar: category == 'rentacar',
          nowIso: nowIso,
        );
      }

      print(
          'Created new invoice $newInvoiceId in $invoicesCollectionId and connected PDF ${pdfFileMeta.name} (${pdfFileMeta.id})');
      return ReconnectItemResult(
        pdfFile: pdfFileMeta,
        action: ReconnectAction.createdNewEntry,
        orderId: newInvoiceId,
        pdfUrl: pdfUrl,
        imageUrl: imageUrl,
        invoiceDate: invoice.invoiceDate,
        reservationNumber: invoice.relatedOrderId,
        totalAmount: invoice.totalAmount,
      );
    } catch (e, stackTrace) {
      print(
          'Failed to reconnect PDF ${pdfFileMeta.name} (${pdfFileMeta.id}): $e');
      print(stackTrace);
      return ReconnectItemResult(
        pdfFile: pdfFileMeta,
        action: ReconnectAction.failed,
        error: e.toString(),
      );
    }
  }

  Future<void> _linkInvoiceToParentTruck({
    required List<Map<String, dynamic>> ordersDocs,
    required String ordersCollectionId,
    required String parentTruckId,
    required String invoiceId,
    required bool isRentacar,
    required String nowIso,
  }) async {
    final parentDoc = ordersDocs
        .where((d) => d['id']?.toString().trim() == parentTruckId)
        .firstOrNull;
    if (parentDoc == null) return;

    final existingRelated = (parentDoc['relatedInvoiceIds'] as List<dynamic>?)
            ?.map((e) => e.toString().trim())
            .where((e) => e.isNotEmpty)
            .toList() ??
        <String>[];
    final needsAdd = !existingRelated.contains(invoiceId);
    final currentRentacarId =
        parentDoc['rentacarInvoiceId']?.toString().trim() ?? '';
    final needsRentacarSet =
        isRentacar && currentRentacarId != invoiceId;

    if (!needsAdd && !needsRentacarSet) return;

    if (needsAdd) {
      existingRelated.add(invoiceId);
    }
    final update = <String, dynamic>{
      'relatedInvoiceIds': existingRelated,
      if (isRentacar) 'rentacarInvoiceId': invoiceId,
      'lastUpdated': nowIso,
    };
    await _gateway.saveDocument(
      collectionId: ordersCollectionId,
      docId: parentTruckId,
      data: update,
    );
    parentDoc.addAll(update);
  }

  Future<String?> _resolveOrGenerateImageUrl({
    required File localPdf,
    required DrivePdfFile pdfFileMeta,
    required ShiftCapsule shift,
    required InvoiceCapsule invoice,
    required String? matchedImageUrl,
    required bool generateWatermarkImage,
  }) async {
    if (matchedImageUrl != null && matchedImageUrl.isNotEmpty) {
      invoice.invoiceImgPath = matchedImageUrl;
      return matchedImageUrl;
    }
    if (!generateWatermarkImage) {
      return null;
    }

    try {
      final processedInvoice = await _gateway.processToJpgWithWatermark(
        localPdf,
        shift,
        invoice,
      );
      if (processedInvoice.invoiceImgPath.isNotEmpty) {
        final jpgFile = File(processedInvoice.invoiceImgPath);
        if (await jpgFile.exists()) {
          final imgDate = (shift.id != '404' && shift.date.trim().isNotEmpty)
              ? shift.date.trim()
              : (invoice.invoiceDate.isNotEmpty
                  ? invoice.invoiceDate
                  : pdfFileMeta.id);
          final imgName = 'Invoice_$imgDate.jpg';
          final uploadedUrl =
              await _gateway.uploadImage(name: imgName, file: jpgFile);
          invoice.invoiceImgPath = uploadedUrl;
          return uploadedUrl;
        }
      }
    } catch (e) {
      print('Watermark/image generation skipped for ${pdfFileMeta.name}: $e');
    }
    return null;
  }

  Future<ShiftCapsule> _resolveShiftForDate(String invoiceDate) async {
    if (invoiceDate.trim().isNotEmpty) {
      final parsed = DateTime.tryParse(invoiceDate.trim());
      if (parsed != null) {
        try {
          final sameDay = await _gateway.retrieveShift(parsed);
          if (sameDay != null) return sameDay;
          final prevDay = await _gateway.retrieveShift(
            parsed.subtract(const Duration(days: 1)),
          );
          if (prevDay != null) return prevDay;
        } catch (e) {
          print('Shift lookup failed for $invoiceDate: $e');
        }
      }
    }

    return ShiftCapsule(
      client: '',
      date:
          invoiceDate.isNotEmpty ? invoiceDate : DateTime.now().toIso8601String(),
      eventName: '対応した行事がわかりません',
      assignment: '担当ドライバーが不明です',
      reserver: '予約者が不明です',
      id: '404',
    );
  }

  static String? _findParentTruckOrderId({
    required List<Map<String, dynamic>> ordersDocs,
    required String reservationNumber,
    required String date,
    String fileNameDate = '',
  }) {
    final targetReservation = reservationNumber.trim();
    if (targetReservation.isNotEmpty) {
      for (final doc in ordersDocs) {
        final type = doc['capsuleType']?.toString().trim() ?? 'truck';
        if (type == 'invoice') continue;
        final id = doc['id']?.toString().trim() ?? '';
        final docReservation =
            doc['reservationNumber']?.toString().trim() ?? '';
        if (id == targetReservation || docReservation == targetReservation) {
          return id.isNotEmpty ? id : null;
        }
      }
    }
    final byInvoiceDate = _findSingleTruckOrderIdForDate(
      ordersDocs: ordersDocs,
      date: date,
    );
    if (byInvoiceDate != null) return byInvoiceDate;

    if (fileNameDate.trim().isNotEmpty &&
        normalizeDateString(fileNameDate) != normalizeDateString(date)) {
      return _findSingleTruckOrderIdForDate(
        ordersDocs: ordersDocs,
        date: fileNameDate,
      );
    }
    return null;
  }

  static String? _findSingleTruckOrderIdForDate({
    required List<Map<String, dynamic>> ordersDocs,
    required String date,
  }) {
    final target = normalizeDateString(date);
    if (target.isEmpty) return null;
    final matches = ordersDocs.where((doc) {
      final type = doc['capsuleType']?.toString().trim() ?? 'truck';
      if (type == 'invoice') return false;
      final docDate = normalizeDateString(doc['date']?.toString() ?? '');
      final docReturnDate =
          normalizeDateString(doc['returnDate']?.toString() ?? '');
      final docDepartureDate =
          normalizeDateString(doc['departureDate']?.toString() ?? '');
      return docDate == target ||
          docReturnDate == target ||
          docDepartureDate == target;
    }).toList();

    if (matches.length == 1) {
      final id = matches.first['id']?.toString().trim() ?? '';
      return id.isNotEmpty ? id : null;
    }
    return null;
  }

  /// 任意の Firestore ドキュメント（入れ子の Map/List を含む）から Google Drive ファイル ID を抽出する
  static Set<String> extractDriveFileIdsFromValue(dynamic value) {
    final ids = <String>{};
    if (value == null) return ids;

    if (value is String) {
      final extracted = extractDriveFileId(value);
      if (extracted != null) {
        ids.add(extracted);
      }
      return ids;
    }

    if (value is List) {
      for (final item in value) {
        ids.addAll(extractDriveFileIdsFromValue(item));
      }
      return ids;
    }

    if (value is Map) {
      for (final entry in value.entries) {
        final key = entry.key.toString();
        final v = entry.value;
        if ((key == 'driveFileId' || key == 'fileId') && v is String) {
          final trimmed = v.trim();
          if (trimmed.isNotEmpty) ids.add(trimmed);
        }
        ids.addAll(extractDriveFileIdsFromValue(v));
      }
    }
    return ids;
  }

  /// Google Drive URL またはドキュメントリンクからファイル ID を抽出する
  static String? extractDriveFileId(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;

    // 例: https://drive.google.com/file/d/<FILE_ID>/view?usp=drivesdk
    final filePathMatch = RegExp(
      r'(?:drive|docs)\.google\.com\/(?:file|document|spreadsheets|presentation)\/d\/([a-zA-Z0-9_-]+)',
    ).firstMatch(trimmed);
    if (filePathMatch != null) {
      return filePathMatch.group(1);
    }

    // 例: https://drive.google.com/open?id=<FILE_ID> / uc?id=<FILE_ID>
    final queryIdMatch = RegExp(
      r'drive\.google\.com\/[^\s]*[?&]id=([a-zA-Z0-9_-]+)',
    ).firstMatch(trimmed);
    if (queryIdMatch != null) {
      return queryIdMatch.group(1);
    }

    return null;
  }

  /// 文字列（例: `2026/10/3 20:00`, `2026-10-03`）から `yyyy-MM-dd` を抽出・正規化する
  static String normalizeDateString(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    final match = RegExp(r'(\d{4})[-_年/.](\d{1,2})[-_月/.](\d{1,2})')
        .firstMatch(trimmed);
    if (match != null) {
      final y = int.parse(match.group(1)!);
      final m = int.parse(match.group(2)!);
      final d = int.parse(match.group(3)!);
      if (m >= 1 && m <= 12 && d >= 1 && d <= 31) {
        return DateFormat('yyyy-MM-dd').format(DateTime(y, m, d));
      }
    }
    return '';
  }

  /// ファイル名のみから `yyyy-MM-dd` を抽出する
  static String inferDateFromPdfFileName(String fileName) =>
      normalizeDateString(fileName);

  /// ファイル名や作成日時から yyyy-MM-dd を推定する
  static String inferDateFromPdfMeta(DrivePdfFile pdf) {
    final fromName = inferDateFromPdfFileName(pdf.name);
    if (fromName.isNotEmpty) {
      return fromName;
    }

    final fallbackDt = pdf.createdTime ?? pdf.modifiedTime;
    if (fallbackDt != null) {
      return DateFormat('yyyy-MM-dd').format(fallbackDt.toLocal());
    }
    return '';
  }

  /// Drive ファイル名（`Invoice_2025/12/6.pdf` のように `/` を含む場合あり）から拡張子のみを除去する
  static String stripExtension(String fileName) {
    return fileName.trim().replaceFirst(RegExp(r'\.[^./\\]+$'), '');
  }

  /// `Invoice_2025/12/6` と `Invoice_2025-12-06` 等を同一視するための正規化ベース名
  static String normalizeInvoiceBaseName(String fileName) {
    final stripped = stripExtension(fileName).toLowerCase();
    return stripped.replaceAllMapped(
      RegExp(r'(\d{4})[-_年/.](\d{1,2})[-_月/.](\d{1,2})'),
      (m) {
        final y = m.group(1)!;
        final mo = m.group(2)!.padLeft(2, '0');
        final d = m.group(3)!.padLeft(2, '0');
        return '$y-$mo-$d';
      },
    );
  }

  /// `Invoice_yyyy/mm/dd.pdf` に対応する `Invoice_yyyy/mm/dd.jpg` を Google Drive 画像一覧から探す
  static DrivePdfFile? findMatchingDriveImage({
    required DrivePdfFile pdfFile,
    required List<DrivePdfFile> driveImages,
  }) {
    if (driveImages.isEmpty) return null;
    final pdfBase = stripExtension(pdfFile.name).toLowerCase();
    final pdfNorm = normalizeInvoiceBaseName(pdfFile.name);
    if (pdfBase.isEmpty) return null;

    int scoreImage(DrivePdfFile img) {
      final sameParent = pdfFile.parents.isNotEmpty &&
          img.parents.any((p) => pdfFile.parents.contains(p));
      return sameParent ? 10 : 0;
    }

    final exactMatches = driveImages
        .where((img) => stripExtension(img.name).toLowerCase() == pdfBase)
        .toList();
    if (exactMatches.isNotEmpty) {
      exactMatches.sort((a, b) => scoreImage(b).compareTo(scoreImage(a)));
      return exactMatches.first;
    }

    final normalizedMatches = driveImages
        .where((img) => normalizeInvoiceBaseName(img.name) == pdfNorm)
        .toList();
    if (normalizedMatches.isNotEmpty) {
      normalizedMatches.sort((a, b) => scoreImage(b).compareTo(scoreImage(a)));
      return normalizedMatches.first;
    }

    return null;
  }

  /// ファイル名や既知の注文 ID から予約番号を推定する
  static String inferReservationNumberFromPdfMeta(
    DrivePdfFile pdf, {
    Iterable<String> knownOrderIds = const [],
  }) {
    final explicitMatch = RegExp(
      r'(?:予約番号|予約No\.?|予約ナンバー)\s*[:：_\-]?\s*([A-Za-z0-9\-]+)',
    ).firstMatch(pdf.name);
    if (explicitMatch != null) {
      return explicitMatch.group(1)!.trim();
    }

    final baseName = stripExtension(pdf.name).trim();
    for (final rawId in knownOrderIds) {
      final id = rawId.trim();
      if (id.isEmpty) continue;
      if (baseName == id) {
        return id;
      }
      // 日付や短い数字との誤一致を避けるため、5文字以上でトークン境界一致する場合のみ採用
      if (id.length >= 5 && !RegExp(r'^\d{4}$').hasMatch(id)) {
        final tokenPattern = RegExp(
          '(?:^|[^A-Za-z0-9])${RegExp.escape(id)}(?:[^A-Za-z0-9]|\$)',
        );
        if (tokenPattern.hasMatch(baseName)) {
          return id;
        }
      }
    }
    return '';
  }

  static bool _matchesReservationNumber(
    Map<String, dynamic> doc,
    String reservationNumber,
  ) {
    final target = reservationNumber.trim();
    if (target.isEmpty) return false;
    final id = doc['id']?.toString().trim() ?? '';
    final parentOrderId = doc['parentOrderId']?.toString().trim() ?? '';
    final relatedOrderId = doc['relatedOrderId']?.toString().trim() ?? '';
    final docReservation = doc['reservationNumber']?.toString().trim() ?? '';
    return id == target ||
        parentOrderId == target ||
        relatedOrderId == target ||
        docReservation == target;
  }

  /// pdfUrl が未設定の既存ドキュメントから最も適切な接続先を探す
  static Map<String, dynamic>? findMatchingOrderWithoutPdf({
    required List<Map<String, dynamic>> ordersDocs,
    required InvoiceCapsule invoice,
    String? reservationNumber,
    String? matchingImageId,
    String? fileNameDate,
  }) {
    final targetReservation =
        (reservationNumber ?? invoice.relatedOrderId).trim();
    final amountStr =
        invoice.totalAmount > 0 ? invoice.totalAmount.toString() : '';

    // -1. 対応する JPG (Invoice_yyyy/mm/dd.jpg) が既に imageUrl として紐付いている注文を最優先で探索
    final targetImageId = matchingImageId?.trim() ?? '';
    if (targetImageId.isNotEmpty) {
      for (final doc in ordersDocs) {
        final existingPdfUrl = doc['pdfUrl']?.toString().trim() ?? '';
        if (existingPdfUrl.isNotEmpty) continue;
        final existingImageId =
            extractDriveFileId(doc['imageUrl']?.toString() ?? '');
        if (existingImageId == targetImageId) {
          return doc;
        }
      }
    }

    // 0. 予約番号が一致する未紐付けドキュメントを最優先で探索（日付不一致・未設定でも対応）
    if (targetReservation.isNotEmpty) {
      final reservationCandidates = ordersDocs.where((doc) {
        final existingPdfUrl = doc['pdfUrl']?.toString().trim() ?? '';
        return existingPdfUrl.isEmpty &&
            _matchesReservationNumber(doc, targetReservation);
      }).toList();

      if (reservationCandidates.isNotEmpty) {
        if (amountStr.isNotEmpty) {
          for (final doc in reservationCandidates) {
            final type = doc['capsuleType']?.toString() ?? '';
            final price = doc['price']?.toString().trim() ?? '';
            if (type == 'invoice' && price == amountStr) {
              return doc;
            }
          }
          for (final doc in reservationCandidates) {
            final price = doc['price']?.toString().trim() ?? '';
            if (price == amountStr) {
              return doc;
            }
          }
        }

        final invoiceReservationCandidates = reservationCandidates
            .where((doc) => (doc['capsuleType']?.toString() ?? '') == 'invoice')
            .toList();
        if (invoiceReservationCandidates.length == 1) {
          return invoiceReservationCandidates.first;
        }
        if (reservationCandidates.length == 1) {
          return reservationCandidates.first;
        }
      }
    }

    final targetDate = normalizeDateString(invoice.invoiceDate);
    final effectiveFileNameDate = normalizeDateString(fileNameDate ?? '');
    if (targetDate.isEmpty && effectiveFileNameDate.isEmpty) return null;

    final candidates = ordersDocs.where((doc) {
      final existingPdfUrl = doc['pdfUrl']?.toString().trim() ?? '';
      if (existingPdfUrl.isNotEmpty) return false;
      final docDate = normalizeDateString(doc['date']?.toString() ?? '');
      final docReturnDate =
          normalizeDateString(doc['returnDate']?.toString() ?? '');
      final matchesTargetDate = targetDate.isNotEmpty &&
          (docDate == targetDate || docReturnDate == targetDate);
      final matchesFileNameDate = effectiveFileNameDate.isNotEmpty &&
          (docReturnDate == effectiveFileNameDate ||
              docDate == effectiveFileNameDate);
      return matchesTargetDate || matchesFileNameDate;
    }).toList();

    if (candidates.isEmpty) return null;

    // 1. invoice タイプかつ金額一致
    if (amountStr.isNotEmpty) {
      for (final doc in candidates) {
        final type = doc['capsuleType']?.toString() ?? '';
        final price = doc['price']?.toString().trim() ?? '';
        if (type == 'invoice' && price == amountStr) {
          return doc;
        }
      }
      // 2. タイプ問わず金額一致
      for (final doc in candidates) {
        final price = doc['price']?.toString().trim() ?? '';
        if (price == amountStr) {
          return doc;
        }
      }
    }

    // 3. ファイル名の yyyy/mm/dd と returnDate が一致する未紐付け注文が1件だけある場合
    if (effectiveFileNameDate.isNotEmpty) {
      final returnDateMatches = candidates.where((doc) {
        final docReturnDate =
            normalizeDateString(doc['returnDate']?.toString() ?? '');
        return docReturnDate == effectiveFileNameDate;
      }).toList();
      if (returnDateMatches.length == 1) {
        return returnDateMatches.first;
      }
    }

    // 4. 金額未設定の invoice タイプが1件だけある場合
    final invoiceCandidates = candidates
        .where((doc) => (doc['capsuleType']?.toString() ?? '') == 'invoice')
        .toList();
    if (invoiceCandidates.length == 1) {
      return invoiceCandidates.first;
    }

    // 5. 未紐付けの truck 注文が1件だけある場合
    final truckCandidates = candidates
        .where((doc) =>
            (doc['capsuleType']?.toString().trim() ?? 'truck') != 'invoice')
        .toList();
    if (truckCandidates.length == 1) {
      return truckCandidates.first;
    }

    return null;
  }

  static int? _parsePositiveInt(dynamic raw) {
    if (raw == null) return null;
    if (raw is int) return raw > 0 ? raw : null;
    if (raw is num) {
      final v = raw.toInt();
      return v > 0 ? v : null;
    }
    final cleaned = raw.toString().replaceAll(RegExp(r'[^0-9]'), '');
    if (cleaned.isEmpty) return null;
    final parsed = int.tryParse(cleaned);
    return (parsed != null && parsed > 0) ? parsed : null;
  }

  static bool _hasLegacyEmbeddedReceipt(Map<String, dynamic> truckDoc) {
    for (final key in _legacyEmbeddedReceiptFields) {
      final val = truckDoc[key];
      if (val == null) continue;
      if (val is num && val > 0) return true;
      if (val.toString().trim().isNotEmpty) return true;
    }
    return false;
  }

  static bool _isRentacarInvoiceDoc(
    Map<String, dynamic> doc,
    Map<String, DrivePdfFile> pdfById,
  ) {
    final cat = doc['invoiceCategory']?.toString().trim() ?? '';
    if (cat == 'rentacar') return true;
    if (cat == 'related') return false;
    if (doc['reconnectedFromDrive'] == true) return true;

    final text = [
      doc['myCompany']?.toString() ?? '',
      doc['receiptIssuer']?.toString() ?? '',
      doc['clientName']?.toString() ?? '',
      doc['objectName']?.toString() ?? '',
    ].join(' ');
    if (text.contains('ニッポンレンタカー') || text.contains('レンタカー')) {
      return true;
    }

    final pdfId = extractDriveFileId(doc['pdfUrl']?.toString() ?? '');
    if (pdfId != null) {
      final pdfMeta = pdfById[pdfId];
      if (pdfMeta != null &&
          (pdfMeta.name.toLowerCase().startsWith('invoice_') ||
              pdfMeta.name.contains('ニッポンレンタカー'))) {
        return true;
      }
    }
    return false;
  }

  static bool _isRentacarCandidate({
    Map<String, dynamic>? doc,
    required DrivePdfFile pdfFileMeta,
    required InvoiceCapsule invoice,
    required String parentTruckId,
  }) {
    if (doc != null) {
      final cat = doc['invoiceCategory']?.toString().trim() ?? '';
      if (cat == 'rentacar') return true;
      if (cat == 'related') return false;
    }
    final text = [
      invoice.myCompany,
      invoice.clientName,
      pdfFileMeta.name,
      doc?['myCompany']?.toString() ?? '',
      doc?['objectName']?.toString() ?? '',
    ].join(' ');
    if (text.contains('ニッポンレンタカー') ||
        text.contains('レンタカー') ||
        pdfFileMeta.name.toLowerCase().startsWith('invoice_')) {
      return true;
    }
    if (parentTruckId.isNotEmpty && invoice.relatedOrderId.trim().isNotEmpty) {
      return true;
    }
    return false;
  }

  /// orders 内に存在する capsuleType=invoice や埋め込み領収書フィールドをすべて invoices コレクションへ移行する
  Future<List<MigratedInvoiceResult>> _migrateOrdersReceiptsToInvoices({
    required List<Map<String, dynamic>> ordersDocs,
    required List<Map<String, dynamic>> invoicesDocs,
    required List<DrivePdfFile> drivePdfs,
    required String ordersCollectionId,
    required String invoicesCollectionId,
    required String baseUrl,
    required bool dryRun,
  }) async {
    final pdfById = {for (final pdf in drivePdfs) pdf.id: pdf};
    final orderDocById = {
      for (final doc in ordersDocs)
        if ((doc['id']?.toString().trim() ?? '').isNotEmpty)
          doc['id'].toString().trim(): doc,
    };
    final invoiceDocById = {
      for (final doc in invoicesDocs)
        if ((doc['id']?.toString().trim() ?? '').isNotEmpty)
          doc['id'].toString().trim(): doc,
    };

    final migratedResults = <MigratedInvoiceResult>[];
    final migratedOrderIdsToRemove = <String>{};
    final nowIso = DateTime.now().toUtc().toIso8601String();

    // Case A: orders に置かれている capsuleType=invoice を invoices コレクションへ移動
    for (final doc in List<Map<String, dynamic>>.from(ordersDocs)) {
      final docId = doc['id']?.toString().trim() ?? '';
      if (docId.isEmpty) continue;
      final type = doc['capsuleType']?.toString().trim() ?? 'truck';
      if (type != 'invoice') continue;

      final isRentacar = _isRentacarInvoiceDoc(doc, pdfById);
      final category = isRentacar ? 'rentacar' : 'related';
      final parentId = (doc['parentOrderId']?.toString().trim() ?? '').isNotEmpty
          ? doc['parentOrderId'].toString().trim()
          : (doc['relatedOrderId']?.toString().trim() ?? '');

      final pdfUrl = doc['pdfUrl']?.toString().trim() ?? '';
      final imageUrl = (doc['imageUrl']?.toString().trim() ?? '').isNotEmpty
          ? doc['imageUrl'].toString().trim()
          : (doc['receiptUrl']?.toString().trim() ?? '');
      final price = doc['price']?.toString().trim() ?? '';

      final migratedData = <String, dynamic>{
        ...doc,
        'id': docId,
        'capsuleType': 'invoice',
        'invoiceCategory': category,
        'parentOrderId': parentId,
        'relatedOrderId': parentId,
        'lastUpdated': nowIso,
        'migratedFromOrders': true,
      };
      if (migratedData['lastUpdated'] is DateTime) {
        migratedData['lastUpdated'] =
            (migratedData['lastUpdated'] as DateTime).toIso8601String();
      }
      if ((migratedData['url']?.toString().trim() ?? '').isEmpty &&
          baseUrl.isNotEmpty) {
        migratedData['url'] = '$baseUrl/order/$docId';
      }

      if (dryRun) {
        print(
            '[DRY RUN] Would move invoice $docId from $ordersCollectionId -> $invoicesCollectionId (category=$category)');
      } else {
        await _gateway.saveDocument(
          collectionId: invoicesCollectionId,
          docId: docId,
          data: migratedData,
        );
        await _gateway.deleteDocument(
          collectionId: ordersCollectionId,
          docId: docId,
        );
        final existingInv = invoiceDocById[docId];
        if (existingInv != null) {
          existingInv.addAll(migratedData);
        } else {
          invoicesDocs.add(migratedData);
          invoiceDocById[docId] = migratedData;
        }
        if (parentId.isNotEmpty && orderDocById.containsKey(parentId)) {
          await _linkInvoiceToParentTruck(
            ordersDocs: ordersDocs,
            ordersCollectionId: ordersCollectionId,
            parentTruckId: parentId,
            invoiceId: docId,
            isRentacar: isRentacar,
            nowIso: nowIso,
          );
        }
        migratedOrderIdsToRemove.add(docId);
        print(
            'Moved invoice $docId from $ordersCollectionId -> $invoicesCollectionId (category=$category)');
      }

      migratedResults.add(
        MigratedInvoiceResult(
          invoiceId: docId,
          sourceOrderId: docId,
          action: MigrationAction.movedInvoiceFromOrders,
          dryRun: dryRun,
          invoiceCategory: category,
          pdfUrl: pdfUrl.isNotEmpty ? pdfUrl : null,
          imageUrl: imageUrl.isNotEmpty ? imageUrl : null,
          price: price.isNotEmpty ? price : null,
        ),
      );
    }

    if (!dryRun && migratedOrderIdsToRemove.isNotEmpty) {
      ordersDocs.removeWhere(
        (d) => migratedOrderIdsToRemove.contains(d['id']?.toString().trim()),
      );
    }

    // Case B: truck 予約 (capsuleType != 'invoice') に埋め込まれている領収書・PDF フィールドを invoices へ抽出
    for (final truckDoc in List<Map<String, dynamic>>.from(ordersDocs)) {
      final truckId = truckDoc['id']?.toString().trim() ?? '';
      if (truckId.isEmpty) continue;
      final type = truckDoc['capsuleType']?.toString().trim() ?? 'truck';
      if (type == 'invoice') continue;
      if (!_hasLegacyEmbeddedReceipt(truckDoc)) continue;

      final embeddedPdfUrl = truckDoc['pdfUrl']?.toString().trim() ?? '';
      final embeddedImageUrl =
          (truckDoc['imageUrl']?.toString().trim() ?? '').isNotEmpty
              ? truckDoc['imageUrl'].toString().trim()
              : (truckDoc['receiptUrl']?.toString().trim() ?? '');
      final embeddedReceiptUrl =
          truckDoc['receiptUrl']?.toString().trim() ?? '';
      final embeddedReceiptDate =
          truckDoc['receiptDate']?.toString().trim() ?? '';
      final embeddedReceiptIssuer =
          truckDoc['receiptIssuer']?.toString().trim() ?? '';
      final embeddedReceiptBase64 =
          truckDoc['receiptImageBase64']?.toString().trim() ?? '';

      final embeddedDriveIds = <String>{
        ...extractDriveFileIdsFromValue(embeddedPdfUrl),
        ...extractDriveFileIdsFromValue(embeddedImageUrl),
        ...extractDriveFileIdsFromValue(embeddedReceiptUrl),
      };

      final resolvedAmount = _parsePositiveInt(truckDoc['receiptAmount']) ??
          _parsePositiveInt(truckDoc['totalAmount']) ??
          _parsePositiveInt(truckDoc['price']) ??
          0;
      final resolvedDate = embeddedReceiptDate.isNotEmpty
          ? embeddedReceiptDate
          : (truckDoc['date']?.toString().trim() ?? '');
      final resolvedCompany = embeddedReceiptIssuer.isNotEmpty
          ? embeddedReceiptIssuer
          : 'ニッポンレンタカー';
      final truckState = truckDoc['state']?.toString().trim() ?? '';
      final invoiceState = truckState == State.paid.name
          ? State.paid.name
          : State.unpaid.name;
      final invoicePercentage = invoiceState == State.paid.name ? '100%' : '75%';

      // 既に invoices に同じ Drive ID または同一親トラックの rentacar invoice があるか探す
      Map<String, dynamic>? existingTargetInv;
      for (final inv in invoicesDocs) {
        final invDriveIds = extractDriveFileIdsFromValue({
          'pdfUrl': inv['pdfUrl'],
          'imageUrl': inv['imageUrl'],
          'receiptUrl': inv['receiptUrl'],
        });
        if (embeddedDriveIds.isNotEmpty &&
            invDriveIds.any(embeddedDriveIds.contains)) {
          existingTargetInv = inv;
          break;
        }
        final invParent = inv['parentOrderId']?.toString().trim() ?? '';
        if (invParent == truckId && _isRentacarInvoiceDoc(inv, pdfById)) {
          existingTargetInv = inv;
          break;
        }
      }

      if (existingTargetInv != null) {
        final targetInvId = existingTargetInv['id']?.toString().trim() ?? '';
        if (targetInvId.isEmpty) continue;

        final existingInvPrice =
            _parsePositiveInt(existingTargetInv['totalAmount']) ??
                _parsePositiveInt(existingTargetInv['price']) ??
                0;
        final mergedInvData = <String, dynamic>{
          'invoiceCategory': 'rentacar',
          'parentOrderId': truckId,
          'relatedOrderId': truckId,
          'reservationNumber': truckId,
          if (embeddedPdfUrl.isNotEmpty &&
              (existingTargetInv['pdfUrl']?.toString().trim() ?? '').isEmpty)
            'pdfUrl': embeddedPdfUrl,
          if (embeddedImageUrl.isNotEmpty &&
              (existingTargetInv['imageUrl']?.toString().trim() ?? '').isEmpty)
            'imageUrl': embeddedImageUrl,
          if (embeddedReceiptUrl.isNotEmpty &&
              (existingTargetInv['receiptUrl']?.toString().trim() ?? '')
                  .isEmpty)
            'receiptUrl': embeddedReceiptUrl,
          if (embeddedReceiptDate.isNotEmpty &&
              (existingTargetInv['receiptDate']?.toString().trim() ?? '')
                  .isEmpty)
            'receiptDate': embeddedReceiptDate,
          if (embeddedReceiptIssuer.isNotEmpty &&
              (existingTargetInv['receiptIssuer']?.toString().trim() ?? '')
                  .isEmpty)
            'receiptIssuer': embeddedReceiptIssuer,
          if (embeddedReceiptBase64.isNotEmpty &&
              (existingTargetInv['receiptImageBase64']?.toString().trim() ?? '')
                  .isEmpty)
            'receiptImageBase64': embeddedReceiptBase64,
          if (resolvedAmount > 0 && existingInvPrice <= 0) ...{
            'price': resolvedAmount.toString(),
            'totalAmount': resolvedAmount,
          },
          if (invoiceState == State.paid.name &&
              (existingTargetInv['state']?.toString().trim() ?? '') !=
                  State.paid.name) ...{
            'state': State.paid.name,
            'percentage': '100%',
            if (resolvedAmount > 0) 'receiptAmount': resolvedAmount,
          },
          'lastUpdated': nowIso,
        };

        final existingRelated =
            (truckDoc['relatedInvoiceIds'] as List<dynamic>?)
                    ?.map((e) => e.toString().trim())
                    .where((e) => e.isNotEmpty)
                    .toList() ??
                <String>[];
        if (!existingRelated.contains(targetInvId)) {
          existingRelated.add(targetInvId);
        }

        if (dryRun) {
          print(
              '[DRY RUN] Would merge embedded receipt from truck $truckId into invoice $targetInvId and clean truck receipt fields');
        } else {
          await _gateway.saveDocument(
            collectionId: invoicesCollectionId,
            docId: targetInvId,
            data: mergedInvData,
          );
          existingTargetInv.addAll(mergedInvData);

          final truckCleanData = <String, dynamic>{
            'relatedInvoiceIds': existingRelated,
            'rentacarInvoiceId': targetInvId,
            'lastUpdated': nowIso,
          };
          await _gateway.saveDocument(
            collectionId: ordersCollectionId,
            docId: truckId,
            data: truckCleanData,
            fieldsToDelete: _legacyEmbeddedReceiptFields,
          );
          for (final f in _legacyEmbeddedReceiptFields) {
            truckDoc.remove(f);
          }
          truckDoc.addAll(truckCleanData);
          print(
              'Merged embedded receipt from truck $truckId into invoice $targetInvId and cleaned truck fields');
        }

        migratedResults.add(
          MigratedInvoiceResult(
            invoiceId: targetInvId,
            sourceOrderId: truckId,
            action: MigrationAction.mergedTruckReceiptIntoExistingInvoice,
            dryRun: dryRun,
            invoiceCategory: 'rentacar',
            pdfUrl: embeddedPdfUrl.isNotEmpty ? embeddedPdfUrl : null,
            imageUrl: embeddedImageUrl.isNotEmpty ? embeddedImageUrl : null,
            price: resolvedAmount > 0 ? resolvedAmount.toString() : null,
          ),
        );
      } else {
        final newInvoiceId = _uuid.v4();
        final truckObjName = truckDoc['objectName']?.toString().trim() ?? '';
        final invObjName =
            truckObjName.isNotEmpty ? truckObjName : '$resolvedCompany 領収書';
        final newInvoiceData = <String, dynamic>{
          'id': newInvoiceId,
          'capsuleType': 'invoice',
          'invoiceCategory': 'rentacar',
          'parentOrderId': truckId,
          'relatedOrderId': truckId,
          'reservationNumber': truckId,
          'state': invoiceState,
          'percentage': invoicePercentage,
          'date': resolvedDate,
          'invoiceDate': resolvedDate,
          'price': resolvedAmount > 0 ? resolvedAmount.toString() : '不明',
          'totalAmount': resolvedAmount,
          'objectName': invObjName,
          'reserver': truckDoc['reserver']?.toString().trim() ?? '',
          'myCompany': resolvedCompany,
          'BGColor': truckDoc['BGColor']?.toString() ?? '',
          'url': baseUrl.isNotEmpty ? '$baseUrl/order/$newInvoiceId' : '',
          'isLineSent': true,
          'relatedInvoiceIds': <String>[],
          if (embeddedPdfUrl.isNotEmpty) 'pdfUrl': embeddedPdfUrl,
          if (embeddedImageUrl.isNotEmpty) 'imageUrl': embeddedImageUrl,
          if (embeddedReceiptUrl.isNotEmpty) 'receiptUrl': embeddedReceiptUrl,
          if (embeddedReceiptDate.isNotEmpty)
            'receiptDate': embeddedReceiptDate,
          if (resolvedAmount > 0 && invoiceState == State.paid.name)
            'receiptAmount': resolvedAmount,
          if (embeddedReceiptIssuer.isNotEmpty)
            'receiptIssuer': embeddedReceiptIssuer,
          if (embeddedReceiptBase64.isNotEmpty)
            'receiptImageBase64': embeddedReceiptBase64,
          'migratedFromOrderId': truckId,
          'createdAt':
              truckDoc['createdAt']?.toString() ?? nowIso,
          'lastUpdated': nowIso,
        };

        final existingRelated =
            (truckDoc['relatedInvoiceIds'] as List<dynamic>?)
                    ?.map((e) => e.toString().trim())
                    .where((e) => e.isNotEmpty)
                    .toList() ??
                <String>[];
        if (!existingRelated.contains(newInvoiceId)) {
          existingRelated.add(newInvoiceId);
        }

        if (dryRun) {
          print(
              '[DRY RUN] Would extract embedded receipt from truck $truckId -> new invoice $newInvoiceId in $invoicesCollectionId');
        } else {
          await _gateway.saveDocument(
            collectionId: invoicesCollectionId,
            docId: newInvoiceId,
            data: newInvoiceData,
          );
          invoicesDocs.add(newInvoiceData);
          invoiceDocById[newInvoiceId] = newInvoiceData;

          final truckCleanData = <String, dynamic>{
            'relatedInvoiceIds': existingRelated,
            'rentacarInvoiceId': newInvoiceId,
            'lastUpdated': nowIso,
          };
          await _gateway.saveDocument(
            collectionId: ordersCollectionId,
            docId: truckId,
            data: truckCleanData,
            fieldsToDelete: _legacyEmbeddedReceiptFields,
          );
          for (final f in _legacyEmbeddedReceiptFields) {
            truckDoc.remove(f);
          }
          truckDoc.addAll(truckCleanData);
          print(
              'Extracted embedded receipt from truck $truckId -> new invoice $newInvoiceId in $invoicesCollectionId');
        }

        migratedResults.add(
          MigratedInvoiceResult(
            invoiceId: newInvoiceId,
            sourceOrderId: truckId,
            action: MigrationAction.extractedTruckReceiptToInvoices,
            dryRun: dryRun,
            invoiceCategory: 'rentacar',
            pdfUrl: embeddedPdfUrl.isNotEmpty ? embeddedPdfUrl : null,
            imageUrl: embeddedImageUrl.isNotEmpty ? embeddedImageUrl : null,
            price: resolvedAmount > 0 ? resolvedAmount.toString() : null,
          ),
        );
      }
    }

    return migratedResults;
  }

  /// invoices 内の PDF がある全ドキュメントに対して機械的 OCR で価格を再検証し、差異があれば確認する
  Future<List<PriceCheckItemResult>> _verifyInvoicePdfPrices({
    required List<Map<String, dynamic>> invoicesDocs,
    required List<Map<String, dynamic>> ordersDocs,
    required List<DrivePdfFile> drivePdfs,
    required String ordersCollectionId,
    required String invoicesCollectionId,
    required Directory tmpDir,
    required Map<String, File> downloadedPdfsByFileId,
    required bool dryRun,
    PriceMismatchResolver? onPriceMismatch,
  }) async {
    final pdfById = {for (final pdf in drivePdfs) pdf.id: pdf};
    final targets = <({String collectionId, Map<String, dynamic> doc})>[
      for (final doc in invoicesDocs)
        (collectionId: invoicesCollectionId, doc: doc),
    ];

    // dryRun 時に未移行のまま残っている orders 上の pdfUrl もチェック対象に含める
    if (dryRun) {
      final seenDriveIds = <String>{
        for (final doc in invoicesDocs)
          ...extractDriveFileIdsFromValue(doc['pdfUrl']?.toString() ?? ''),
      };
      for (final doc in ordersDocs) {
        final pdfId = extractDriveFileId(doc['pdfUrl']?.toString() ?? '');
        if (pdfId != null && !seenDriveIds.contains(pdfId)) {
          targets.add((collectionId: ordersCollectionId, doc: doc));
        }
      }
    }

    final results = <PriceCheckItemResult>[];
    PriceMismatchDecision? stickyDecision;

    for (final target in targets) {
      final doc = target.doc;
      final targetCollection = target.collectionId;
      final invoiceId = doc['id']?.toString().trim() ?? '';
      if (invoiceId.isEmpty) continue;

      final pdfUrl = doc['pdfUrl']?.toString().trim() ?? '';
      final pdfId = extractDriveFileId(pdfUrl);
      if (pdfId == null) continue;

      final pdfMeta = pdfById[pdfId];
      final pdfName = pdfMeta?.name ?? '$pdfId.pdf';
      final recordedPriceRaw = doc['price']?.toString().trim() ?? '';
      final recordedAmount = _parsePositiveInt(doc['totalAmount']) ??
          _parsePositiveInt(recordedPriceRaw) ??
          _parsePositiveInt(doc['receiptAmount']) ??
          0;

      try {
        File? localPdf = downloadedPdfsByFileId[pdfId];
        if (localPdf == null || !await localPdf.exists()) {
          localPdf = File(path.join(tmpDir.path, 'verify_$pdfId.pdf'));
          await _gateway.downloadPdf(fileId: pdfId, destination: localPdf);
          downloadedPdfsByFileId[pdfId] = localPdf;
        }

        final ocrResult = await _gateway.extractInvoiceMechanical(localPdf);
        final ocrAmount = ocrResult.totalAmount;

        if (ocrAmount <= 0) {
          results.add(
            PriceCheckItemResult(
              invoiceId: invoiceId,
              pdfFileId: pdfId,
              pdfName: pdfName,
              pdfUrl: pdfUrl,
              recordedAmount: recordedAmount,
              ocrAmount: 0,
              ocrMethod: ocrResult.method,
              action: PriceCheckAction.ocrUnavailable,
            ),
          );
          continue;
        }

        if (ocrAmount == recordedAmount) {
          results.add(
            PriceCheckItemResult(
              invoiceId: invoiceId,
              pdfFileId: pdfId,
              pdfName: pdfName,
              pdfUrl: pdfUrl,
              recordedAmount: recordedAmount,
              ocrAmount: ocrAmount,
              appliedAmount: recordedAmount,
              ocrMethod: ocrResult.method,
              action: PriceCheckAction.matched,
            ),
          );
          continue;
        }

        // 差異あり
        PriceMismatchResolution resolution;
        if (stickyDecision == PriceMismatchDecision.useOcrForAll) {
          resolution =
              const PriceMismatchResolution(PriceMismatchDecision.useOcr);
        } else if (stickyDecision == PriceMismatchDecision.keepExistingForAll) {
          resolution =
              const PriceMismatchResolution(PriceMismatchDecision.keepExisting);
        } else if (onPriceMismatch != null) {
          resolution = await onPriceMismatch(
            PriceMismatchContext(
              invoiceId: invoiceId,
              collectionId: targetCollection,
              objectName: doc['objectName']?.toString().trim() ?? '',
              date: doc['date']?.toString().trim() ?? '',
              pdfName: pdfName,
              pdfUrl: pdfUrl,
              recordedAmount: recordedAmount,
              recordedPriceRaw: recordedPriceRaw,
              ocrAmount: ocrAmount,
              ocrMethod: ocrResult.method,
              matchedAmountLines: ocrResult.matchedAmountLines,
            ),
          );
        } else {
          results.add(
            PriceCheckItemResult(
              invoiceId: invoiceId,
              pdfFileId: pdfId,
              pdfName: pdfName,
              pdfUrl: pdfUrl,
              recordedAmount: recordedAmount,
              ocrAmount: ocrAmount,
              ocrMethod: ocrResult.method,
              action: PriceCheckAction.mismatchUnresolved,
            ),
          );
          continue;
        }

        var effectiveDecision = resolution.decision;
        if (effectiveDecision == PriceMismatchDecision.useOcrForAll) {
          stickyDecision = PriceMismatchDecision.useOcrForAll;
          effectiveDecision = PriceMismatchDecision.useOcr;
        } else if (effectiveDecision ==
            PriceMismatchDecision.keepExistingForAll) {
          stickyDecision = PriceMismatchDecision.keepExistingForAll;
          effectiveDecision = PriceMismatchDecision.keepExisting;
        }

        int? newAmount;
        bool isManualUpdate = false;
        if (effectiveDecision == PriceMismatchDecision.useOcr) {
          newAmount = ocrAmount;
        } else if (effectiveDecision == PriceMismatchDecision.manual) {
          final manual = resolution.manualAmount;
          if (manual != null && manual > 0) {
            newAmount = manual;
            isManualUpdate = true;
          }
        }

        if (newAmount != null) {
          if (dryRun) {
            print(
                '[DRY RUN] Would update price for $targetCollection/$invoiceId: ¥$recordedAmount -> ¥$newAmount');
            results.add(
              PriceCheckItemResult(
                invoiceId: invoiceId,
                pdfFileId: pdfId,
                pdfName: pdfName,
                pdfUrl: pdfUrl,
                recordedAmount: recordedAmount,
                ocrAmount: ocrAmount,
                appliedAmount: newAmount,
                ocrMethod: ocrResult.method,
                action: isManualUpdate
                    ? PriceCheckAction.dryRunWouldUpdateToManual
                    : PriceCheckAction.dryRunWouldUpdateToOcr,
              ),
            );
          } else {
            final nowIso = DateTime.now().toUtc().toIso8601String();
            final updateData = <String, dynamic>{
              'price': newAmount.toString(),
              'totalAmount': newAmount,
              if (doc.containsKey('receiptAmount') ||
                  doc['state']?.toString() == State.paid.name)
                'receiptAmount': newAmount,
              'lastUpdated': nowIso,
            };
            await _gateway.saveDocument(
              collectionId: targetCollection,
              docId: invoiceId,
              data: updateData,
            );
            doc.addAll(updateData);
            print(
                'Updated price for $targetCollection/$invoiceId: ¥$recordedAmount -> ¥$newAmount');
            results.add(
              PriceCheckItemResult(
                invoiceId: invoiceId,
                pdfFileId: pdfId,
                pdfName: pdfName,
                pdfUrl: pdfUrl,
                recordedAmount: recordedAmount,
                ocrAmount: ocrAmount,
                appliedAmount: newAmount,
                ocrMethod: ocrResult.method,
                action: isManualUpdate
                    ? PriceCheckAction.updatedToManual
                    : PriceCheckAction.updatedToOcr,
              ),
            );
          }
        } else if (effectiveDecision == PriceMismatchDecision.keepExisting) {
          results.add(
            PriceCheckItemResult(
              invoiceId: invoiceId,
              pdfFileId: pdfId,
              pdfName: pdfName,
              pdfUrl: pdfUrl,
              recordedAmount: recordedAmount,
              ocrAmount: ocrAmount,
              appliedAmount: recordedAmount,
              ocrMethod: ocrResult.method,
              action: PriceCheckAction.keptExisting,
            ),
          );
        } else {
          results.add(
            PriceCheckItemResult(
              invoiceId: invoiceId,
              pdfFileId: pdfId,
              pdfName: pdfName,
              pdfUrl: pdfUrl,
              recordedAmount: recordedAmount,
              ocrAmount: ocrAmount,
              ocrMethod: ocrResult.method,
              action: PriceCheckAction.skipped,
            ),
          );
        }
      } catch (e) {
        print('Price check failed for $targetCollection/$invoiceId ($pdfName): $e');
        results.add(
          PriceCheckItemResult(
            invoiceId: invoiceId,
            pdfFileId: pdfId,
            pdfName: pdfName,
            pdfUrl: pdfUrl,
            recordedAmount: recordedAmount,
            ocrAmount: 0,
            ocrMethod: 'none',
            action: PriceCheckAction.failed,
            error: e.toString(),
          ),
        );
      }
    }

    return results;
  }

  /// 全 OrderCapsule (orders) および Invoice (invoices) の構造・整合性をチェックし、異常があるものを返す
  static List<CapsuleIssue> validateOrderCapsules(
    List<Map<String, dynamic>> ordersDocs, {
    List<Map<String, dynamic>> invoicesDocs = const [],
  }) {
    final truckIds = ordersDocs
        .map((d) => d['id']?.toString().trim() ?? '')
        .where((id) => id.isNotEmpty)
        .toSet();
    final invoiceIds = invoicesDocs
        .map((d) => d['id']?.toString().trim() ?? '')
        .where((id) => id.isNotEmpty)
        .toSet();
    final allKnownIds = <String>{...truckIds, ...invoiceIds};
    final validStates = State.values.map((s) => s.name).toSet();
    final issues = <CapsuleIssue>[];

    void checkDoc(Map<String, dynamic> doc, {required bool isFromInvoicesCollection}) {
      final id = doc['id']?.toString().trim() ?? '';
      final type = doc['capsuleType']?.toString().trim() ?? 'truck';
      final state = doc['state']?.toString().trim() ?? '';
      final date = doc['date']?.toString().trim() ?? '';
      final price = doc['price']?.toString().trim() ?? '';
      final objectName = doc['objectName']?.toString().trim() ?? '';
      final parentOrderId = doc['parentOrderId']?.toString().trim() ?? '';
      final relatedIds = (doc['relatedInvoiceIds'] as List<dynamic>?)
              ?.map((e) => e.toString().trim())
              .where((e) => e.isNotEmpty)
              .toList() ??
          const <String>[];

      final docErrors = <String>[];
      final docWarnings = <String>[];

      if (id.isEmpty) {
        docErrors.add('id が空です');
      }
      if (type != 'truck' && type != 'invoice') {
        docErrors.add('capsuleType が不正です ($type)');
      }
      if (!isFromInvoicesCollection && type == 'invoice') {
        docWarnings.add('orders に capsuleType=invoice が残っています（invoices へ移行推奨）');
      }
      if (!isFromInvoicesCollection && _hasLegacyEmbeddedReceipt(doc)) {
        docWarnings.add('orders のトラック予約に領収書/PDFフィールドが埋め込まれています');
      }
      if (isFromInvoicesCollection && type != 'invoice') {
        docErrors.add('invoices コレクション内ですが capsuleType が invoice ではありません ($type)');
      }

      if (state.isEmpty || !validStates.contains(state)) {
        docErrors.add('state が不正です ($state)');
      } else if (state == State.unknown.name) {
        docWarnings.add('state が unknown です');
      }

      try {
        final normalizedDoc = Map<String, dynamic>.from(doc);
        if (normalizedDoc['lastUpdated'] is DateTime) {
          normalizedDoc['lastUpdated'] =
              (normalizedDoc['lastUpdated'] as DateTime).toIso8601String();
        }
        OrderCapsule.fromJson(normalizedDoc);
      } catch (e) {
        docErrors.add('OrderCapsule.fromJson 失敗: $e');
      }

      if (date.isEmpty || normalizeDateString(date).isEmpty) {
        docWarnings.add('date が空または不正形式です ($date)');
      }
      if (objectName.isEmpty || objectName == '対応した行事がわかりません') {
        docWarnings.add('objectName が未設定または不明です');
      }
      if ((state == State.unpaid.name || state == State.paid.name) &&
          (price.isEmpty || price == '不明' || price == '0') &&
          type == 'invoice') {
        docWarnings.add('state=$state ですが price が未設定です ($price)');
      }
      if (type == 'invoice') {
        if (parentOrderId.isEmpty) {
          docWarnings.add('invoice カプセルですが parentOrderId が未設定です');
        } else if (!truckIds.contains(parentOrderId)) {
          docErrors.add('parentOrderId ($parentOrderId) が orders に存在しません');
        }
      } else {
        for (final relId in relatedIds) {
          if (!allKnownIds.contains(relId)) {
            docWarnings.add('relatedInvoiceIds 内の $relId が invoices/orders に存在しません');
          }
        }
      }

      if (docErrors.isNotEmpty || docWarnings.isNotEmpty) {
        issues.add(
          CapsuleIssue(
            orderId: id.isNotEmpty ? id : '(no-id)',
            capsuleType: type,
            severity: docErrors.isNotEmpty ? 'error' : 'warning',
            issues: [...docErrors, ...docWarnings],
          ),
        );
      }
    }

    for (final doc in ordersDocs) {
      checkDoc(doc, isFromInvoicesCollection: false);
    }
    for (final doc in invoicesDocs) {
      checkDoc(doc, isFromInvoicesCollection: true);
    }

    return issues;
  }

  /// 同一日時・同一内容の重複ファイルをグループ化し、直近の1件のみ残して古いものを破棄する
  Future<({List<DrivePdfFile> kept, List<DrivePdfFile> discarded})>
      _deduplicateDriveFiles({
    required List<DrivePdfFile> files,
    required List<Map<String, dynamic>> ordersDocs,
    required List<Map<String, dynamic>> invoicesDocs,
    required Set<String> referencedDriveIds,
    required String ordersCollectionId,
    required String invoicesCollectionId,
    required String urlField,
    required bool dryRun,
  }) async {
    final groups = <String, List<DrivePdfFile>>{};
    final ungrouped = <DrivePdfFile>[];

    for (final file in files) {
      final normName = normalizeInvoiceBaseName(file.name);
      final hasDateInName = RegExp(r'\d{4}-\d{2}-\d{2}').hasMatch(normName);
      final md5 = file.md5Checksum?.trim() ?? '';
      final size = file.size;

      String? key;
      if (md5.isNotEmpty && hasDateInName) {
        key = 'md5:$md5|name:$normName';
      } else if (size != null && size > 0 && hasDateInName) {
        key = 'size:$size|name:$normName';
      } else if (md5.isNotEmpty) {
        key = 'md5:$md5|exact:${file.name.trim().toLowerCase()}';
      } else if (hasDateInName && normName.startsWith('invoice_')) {
        key = 'invoice:$normName';
      }

      if (key == null) {
        ungrouped.add(file);
      } else {
        groups.putIfAbsent(key, () => <DrivePdfFile>[]).add(file);
      }
    }

    final kept = <DrivePdfFile>[...ungrouped];
    final discarded = <DrivePdfFile>[];

    for (final group in groups.values) {
      if (group.length <= 1) {
        kept.addAll(group);
        continue;
      }

      group.sort((a, b) {
        final aTime = a.modifiedTime ??
            a.createdTime ??
            DateTime.fromMillisecondsSinceEpoch(0);
        final bTime = b.modifiedTime ??
            b.createdTime ??
            DateTime.fromMillisecondsSinceEpoch(0);
        return bTime.compareTo(aTime);
      });

      final newest = group.first;
      kept.add(newest);

      for (final older in group.skip(1)) {
        discarded.add(older);
        if (dryRun) {
          print(
            '[DRY RUN] Would discard older duplicate ${older.name} (${older.id}), keeping newest ${newest.id}',
          );
          continue;
        }

        try {
          // 古い重複ファイルが Firestore で参照されていた場合は最新ファイルへ張り替える
          final referencingTargets =
              <({String col, Map<String, dynamic> doc})>[
            for (final doc in invoicesDocs)
              if (extractDriveFileId(doc[urlField]?.toString() ?? '') == older.id)
                (col: invoicesCollectionId, doc: doc),
            for (final doc in ordersDocs)
              if (extractDriveFileId(doc[urlField]?.toString() ?? '') == older.id)
                (col: ordersCollectionId, doc: doc),
          ];

          if (referencingTargets.isNotEmpty) {
            final newestUrl = await _gateway.ensurePublicWebViewLink(newest.id);
            for (final ref in referencingTargets) {
              final doc = ref.doc;
              final docId = doc['id']?.toString().trim() ?? '';
              if (docId.isEmpty) continue;
              await _gateway.saveDocument(
                collectionId: ref.col,
                docId: docId,
                data: {
                  urlField: newestUrl,
                  'lastUpdated': DateTime.now().toUtc().toIso8601String(),
                },
              );
              doc[urlField] = newestUrl;
            }
            referencedDriveIds.add(newest.id);
          }

          await _gateway.trashDriveFile(older.id);
          referencedDriveIds.remove(older.id);
          print(
            'Discarded older duplicate ${older.name} (${older.id}), kept newest ${newest.id}',
          );
        } catch (e) {
          print('Failed to discard duplicate ${older.name} (${older.id}): $e');
        }
      }
    }

    return (kept: kept, discarded: discarded);
  }

  /// Gmail のニッポンレンタカー予約メール本文一覧から「予約開始日 / 返却日 (yyyy-MM-dd) -> 予約番号リスト」の辞書を一括生成する
  static Map<String, List<String>> parseRentacarEmailDictionary(
    Iterable<String> emailBodies,
  ) {
    final dictionary = <String, List<String>>{};
    final reservationPattern = RegExp(r'予約番号\s*[:：]\s*([A-Za-z0-9\-_]+)');
    final departureDatePattern = RegExp(
      r'出発日時\s*[:：]\s*(\d{4}[年/\-.]\d{1,2}[月/\-.]\d{1,2})',
    );
    final returnDatePattern = RegExp(
      r'返却日時\s*[:：]\s*(\d{4}[年/\-.]\d{1,2}[月/\-.]\d{1,2})',
    );

    void addEntry(String normalizedDate, String reservationId) {
      if (normalizedDate.isEmpty) return;
      final list = dictionary.putIfAbsent(normalizedDate, () => <String>[]);
      if (!list.contains(reservationId)) {
        list.add(reservationId);
      }
    }

    for (final rawBody in emailBodies) {
      final body = rawBody.replaceAll('\r\n', '\n');
      final resMatch = reservationPattern.firstMatch(body);
      if (resMatch == null) continue;

      final reservationId = resMatch.group(1)!.trim();
      if (reservationId.isEmpty || reservationId == '不明') continue;

      final depMatch = departureDatePattern.firstMatch(body);
      if (depMatch != null) {
        addEntry(normalizeDateString(depMatch.group(1)!), reservationId);
      }

      final retMatch = returnDatePattern.firstMatch(body);
      if (retMatch != null) {
        addEntry(normalizeDateString(retMatch.group(1)!), reservationId);
      }
    }

    return dictionary;
  }

  /// 辞書から日付に対応する予約番号（ID）を解決する
  static String resolveReservationIdFromDictionary({
    required String date,
    required Map<String, List<String>> reservationsByDate,
    required List<Map<String, dynamic>> ordersDocs,
  }) {
    final candidates = reservationsByDate[date.trim()] ?? const <String>[];
    if (candidates.isEmpty) return '';
    if (candidates.length == 1) return candidates.first;

    final unlinkedMatches = candidates.where((id) {
      return ordersDocs.any((doc) {
        final existingPdfUrl = doc['pdfUrl']?.toString().trim() ?? '';
        final existingRentacarId =
            doc['rentacarInvoiceId']?.toString().trim() ?? '';
        return existingPdfUrl.isEmpty &&
            existingRentacarId.isEmpty &&
            _matchesReservationNumber(doc, id);
      });
    }).toList();

    if (unlinkedMatches.length == 1) {
      return unlinkedMatches.first;
    }
    return '';
  }

  static String _escapeHtml(String input) {
    return input
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;')
        .replaceAll('"', '&quot;')
        .replaceAll("'", '&#39;');
  }

  /// 孤立 PDF 再接続結果の HTML レポートを生成する
  static String buildReconnectHtmlReport(
    ReconnectSummary summary, {
    bool dryRun = false,
  }) {
    final matchedExistingCount = summary.results
        .where((r) =>
            r.action == ReconnectAction.reconnectedToExisting ||
            r.action == ReconnectAction.dryRunMatchedExisting)
        .length;
    final newEntryCount = summary.results
        .where((r) =>
            r.action == ReconnectAction.createdNewEntry ||
            r.action == ReconnectAction.dryRunWouldCreateNew)
        .length;

    final rows = summary.results.map((item) {
      final badgeClass = switch (item.action) {
        ReconnectAction.reconnectedToExisting ||
        ReconnectAction.dryRunMatchedExisting =>
          'badge-match',
        ReconnectAction.createdNewEntry ||
        ReconnectAction.dryRunWouldCreateNew =>
          'badge-new',
        ReconnectAction.discardedDuplicate ||
        ReconnectAction.dryRunWouldDiscardDuplicate =>
          'badge-dry',
        ReconnectAction.failed => 'badge-fail',
      };
      final pdfLink = item.pdfUrl != null && item.pdfUrl!.isNotEmpty
          ? '<a href="${_escapeHtml(item.pdfUrl!)}" target="_blank" rel="noopener">${_escapeHtml(item.pdfFile.name)}</a>'
          : _escapeHtml(item.pdfFile.name);
      final imgLink = item.imageUrl != null && item.imageUrl!.isNotEmpty
          ? '<a href="${_escapeHtml(item.imageUrl!)}" target="_blank" rel="noopener">JPG</a>'
          : '-';
      final amountText =
          (item.totalAmount ?? 0) > 0 ? '¥${item.totalAmount}' : '-';

      return '''
      <tr>
        <td><span class="badge $badgeClass">${_escapeHtml(item.action.name)}</span></td>
        <td>$pdfLink<div class="sub">${_escapeHtml(item.pdfFile.id)}</div></td>
        <td>${_escapeHtml(item.orderId ?? '-')}</td>
        <td>${_escapeHtml((item.reservationNumber ?? '').isNotEmpty ? item.reservationNumber! : '-')}</td>
        <td>${_escapeHtml((item.invoiceDate ?? '').isNotEmpty ? item.invoiceDate! : '-')}</td>
        <td>$amountText</td>
        <td>$imgLink</td>
        <td class="err">${_escapeHtml(item.error ?? '')}</td>
      </tr>''';
    }).join('\n');

    final modeBadge = dryRun
        ? '<span class="badge badge-dry">DRY RUN</span>'
        : '<span class="badge badge-match">LIVE</span>';

    return '''<!DOCTYPE html>
<html lang="ja">
<head>
  <meta charset="UTF-8">
  <meta name="viewport" content="width=device-width, initial-scale=1.0">
  <title>Drive PDF Reconnect Report</title>
  <style>
    body { font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif; margin: 24px; background: #f8fafc; color: #0f172a; }
    h1 { font-size: 20px; margin: 0 0 16px; display: flex; align-items: center; gap: 10px; }
    .cards { display: grid; grid-template-columns: repeat(auto-fit, minmax(150px, 1fr)); gap: 12px; margin-bottom: 20px; }
    .card { background: #fff; border: 1px solid #e2e8f0; border-radius: 8px; padding: 12px 14px; }
    .card .label { font-size: 12px; color: #64748b; }
    .card .value { font-size: 22px; font-weight: 700; margin-top: 4px; }
    table { width: 100%; border-collapse: collapse; background: #fff; border: 1px solid #e2e8f0; border-radius: 8px; overflow: hidden; font-size: 13px; }
    th, td { padding: 10px 12px; border-bottom: 1px solid #e2e8f0; text-align: left; vertical-align: top; }
    th { background: #f1f5f9; font-weight: 600; color: #334155; }
    .sub { font-size: 11px; color: #64748b; word-break: break-all; }
    .badge { display: inline-block; padding: 2px 8px; border-radius: 999px; font-size: 11px; font-weight: 600; }
    .badge-match { background: #dcfce7; color: #166534; }
    .badge-new { background: #dbeafe; color: #1e40af; }
    .badge-fail { background: #fee2e2; color: #991b1b; }
    .badge-dry { background: #fef3c7; color: #92400e; }
    .err { color: #b91c1c; max-width: 260px; word-break: break-word; }
    a { color: #2563eb; text-decoration: none; }
    a:hover { text-decoration: underline; }
  </style>
</head>
<body>
  <h1>Drive PDF Reconnect Report $modeBadge</h1>
  <div class="cards">
    <div class="card"><div class="label">Total Drive PDFs</div><div class="value">${summary.totalDrivePdfs}</div></div>
    <div class="card"><div class="label">Already Linked</div><div class="value">${summary.alreadyLinkedCount}</div></div>
    <div class="card"><div class="label">Orphaned</div><div class="value">${summary.orphanedCount}</div></div>
    <div class="card"><div class="label">Matched Existing</div><div class="value">$matchedExistingCount</div></div>
    <div class="card"><div class="label">New Entry</div><div class="value">$newEntryCount</div></div>
    <div class="card"><div class="label">Migrated to Invoices</div><div class="value">${summary.migratedToInvoicesCount}</div></div>
    <div class="card"><div class="label">Price Mismatches</div><div class="value">${summary.priceMismatchCount}</div></div>
    <div class="card"><div class="label">Price Updated</div><div class="value">${summary.priceUpdatedCount}</div></div>
    <div class="card"><div class="label">Discarded Duplicates</div><div class="value">${summary.discardedDuplicatesCount}</div></div>
    <div class="card"><div class="label">Capsule Issues</div><div class="value">${summary.capsuleIssues.length}</div></div>
    <div class="card"><div class="label">Failed</div><div class="value">${summary.failedCount}</div></div>
  </div>
  <table>
    <thead>
      <tr>
        <th>Action</th>
        <th>PDF</th>
        <th>Invoice ID</th>
        <th>Reservation No.</th>
        <th>Invoice Date</th>
        <th>Amount</th>
        <th>Image</th>
        <th>Error</th>
      </tr>
    </thead>
    <tbody>
      ${rows.isEmpty ? '<tr><td colspan="8">No orphaned PDFs detected.</td></tr>' : rows}
    </tbody>
  </table>

  <h2 style="font-size:17px;margin:28px 0 12px;">Migrated Receipts to invoices (${summary.migratedResults.length})</h2>
  <table>
    <thead>
      <tr>
        <th>Action</th>
        <th>Invoice ID (invoices)</th>
        <th>Source Order ID (orders)</th>
        <th>Category</th>
        <th>Price</th>
        <th>PDF / Image</th>
      </tr>
    </thead>
    <tbody>
      ${summary.migratedResults.isEmpty ? '<tr><td colspan="6">No legacy orders receipts needed migration.</td></tr>' : summary.migratedResults.map((m) {
        final links = [
          if (m.pdfUrl != null) '<a href="${_escapeHtml(m.pdfUrl!)}" target="_blank" rel="noopener">PDF</a>',
          if (m.imageUrl != null) '<a href="${_escapeHtml(m.imageUrl!)}" target="_blank" rel="noopener">JPG</a>',
        ].join(' / ');
        return '''
      <tr>
        <td><span class="badge ${m.dryRun ? 'badge-dry' : 'badge-match'}">${_escapeHtml(m.action.name)}</span></td>
        <td>${_escapeHtml(m.invoiceId)}</td>
        <td>${_escapeHtml(m.sourceOrderId ?? '-')}</td>
        <td>${_escapeHtml(m.invoiceCategory)}</td>
        <td>${_escapeHtml(m.price ?? '-')}</td>
        <td>${links.isEmpty ? '-' : links}</td>
      </tr>''';
      }).join('\n')}
    </tbody>
  </table>

  <h2 style="font-size:17px;margin:28px 0 12px;">PDF Mechanical OCR Price Verification (${summary.priceCheckResults.length})</h2>
  <table>
    <thead>
      <tr>
        <th>Action</th>
        <th>Invoice ID</th>
        <th>PDF</th>
        <th>Recorded</th>
        <th>Mechanical OCR</th>
        <th>Applied</th>
        <th>Method</th>
        <th>Error</th>
      </tr>
    </thead>
    <tbody>
      ${summary.priceCheckResults.isEmpty ? '<tr><td colspan="8">No PDF price checks performed.</td></tr>' : summary.priceCheckResults.map((p) {
        final badge = switch (p.action) {
          PriceCheckAction.matched ||
          PriceCheckAction.updatedToOcr ||
          PriceCheckAction.updatedToManual ||
          PriceCheckAction.keptExisting =>
            'badge-match',
          PriceCheckAction.dryRunWouldUpdateToOcr ||
          PriceCheckAction.dryRunWouldUpdateToManual ||
          PriceCheckAction.skipped ||
          PriceCheckAction.ocrUnavailable =>
            'badge-dry',
          PriceCheckAction.mismatchUnresolved ||
          PriceCheckAction.failed =>
            'badge-fail',
        };
        final pdfLabel = p.pdfUrl != null && p.pdfUrl!.isNotEmpty
            ? '<a href="${_escapeHtml(p.pdfUrl!)}" target="_blank" rel="noopener">${_escapeHtml(p.pdfName)}</a>'
            : _escapeHtml(p.pdfName);
        return '''
      <tr>
        <td><span class="badge $badge">${_escapeHtml(p.action.name)}</span></td>
        <td>${_escapeHtml(p.invoiceId)}</td>
        <td>$pdfLabel</td>
        <td>¥${p.recordedAmount}</td>
        <td>${p.ocrAmount > 0 ? '¥${p.ocrAmount}' : '-'}</td>
        <td>${p.appliedAmount != null ? '¥${p.appliedAmount}' : '-'}</td>
        <td>${_escapeHtml(p.ocrMethod)}</td>
        <td class="err">${_escapeHtml(p.error ?? '')}</td>
      </tr>''';
      }).join('\n')}
    </tbody>
  </table>

  <h2 style="font-size:17px;margin:28px 0 12px;">Capsule Integrity Check (${summary.capsuleIssues.length})</h2>
  <table>
    <thead>
      <tr>
        <th>Severity</th>
        <th>Order ID</th>
        <th>Type</th>
        <th>Issues</th>
      </tr>
    </thead>
    <tbody>
      ${summary.capsuleIssues.isEmpty ? '<tr><td colspan="4">All capsules look valid.</td></tr>' : summary.capsuleIssues.map((issue) {
        final badge = issue.severity == 'error' ? 'badge-fail' : 'badge-dry';
        final listHtml = issue.issues.map((m) => '<div>• ${_escapeHtml(m)}</div>').join('');
        return '''
      <tr>
        <td><span class="badge $badge">${_escapeHtml(issue.severity.toUpperCase())}</span></td>
        <td>${_escapeHtml(issue.orderId)}</td>
        <td>${_escapeHtml(issue.capsuleType)}</td>
        <td>$listHtml</td>
      </tr>''';
      }).join('\n')}
    </tbody>
  </table>
</body>
</html>''';
  }

  /// 既存注文の再紐付け結果の HTML レポートを生成する
  static String buildRelinkHtmlReport(
    RelinkExistingOrdersSummary summary, {
    bool dryRun = false,
  }) {
    final rows = summary.results.map((item) {
      final badgeClass = switch (item.action) {
        RelinkAction.updatedImageUrl ||
        RelinkAction.dryRunWouldUpdate =>
          'badge-match',
        RelinkAction.failed => 'badge-fail',
      };
      final imgLink = item.imageUrl != null && item.imageUrl!.isNotEmpty
          ? '<a href="${_escapeHtml(item.imageUrl!)}" target="_blank" rel="noopener">${_escapeHtml(item.imageUrl!)}</a>'
          : '-';
      return '''
      <tr>
        <td><span class="badge $badgeClass">${_escapeHtml(item.action.name)}</span></td>
        <td>${_escapeHtml(item.orderId)}</td>
        <td>$imgLink</td>
        <td class="err">${_escapeHtml(item.error ?? '')}</td>
      </tr>''';
    }).join('\n');

    final modeBadge = dryRun
        ? '<span class="badge badge-dry">DRY RUN</span>'
        : '<span class="badge badge-match">LIVE</span>';

    return '''<!DOCTYPE html>
<html lang="ja">
<head>
  <meta charset="UTF-8">
  <meta name="viewport" content="width=device-width, initial-scale=1.0">
  <title>Drive Existing Orders Relink Report</title>
  <style>
    body { font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif; margin: 24px; background: #f8fafc; color: #0f172a; }
    h1 { font-size: 20px; margin: 0 0 16px; display: flex; align-items: center; gap: 10px; }
    .cards { display: grid; grid-template-columns: repeat(auto-fit, minmax(150px, 1fr)); gap: 12px; margin-bottom: 20px; }
    .card { background: #fff; border: 1px solid #e2e8f0; border-radius: 8px; padding: 12px 14px; }
    .card .label { font-size: 12px; color: #64748b; }
    .card .value { font-size: 22px; font-weight: 700; margin-top: 4px; }
    table { width: 100%; border-collapse: collapse; background: #fff; border: 1px solid #e2e8f0; border-radius: 8px; overflow: hidden; font-size: 13px; }
    th, td { padding: 10px 12px; border-bottom: 1px solid #e2e8f0; text-align: left; vertical-align: top; }
    th { background: #f1f5f9; font-weight: 600; color: #334155; }
    .badge { display: inline-block; padding: 2px 8px; border-radius: 999px; font-size: 11px; font-weight: 600; }
    .badge-match { background: #dcfce7; color: #166534; }
    .badge-fail { background: #fee2e2; color: #991b1b; }
    .badge-dry { background: #fef3c7; color: #92400e; }
    .err { color: #b91c1c; }
    a { color: #2563eb; text-decoration: none; word-break: break-all; }
    a:hover { text-decoration: underline; }
  </style>
</head>
<body>
  <h1>Drive Existing Orders Relink Report $modeBadge</h1>
  <div class="cards">
    <div class="card"><div class="label">Scanned Orders</div><div class="value">${summary.scannedOrdersCount}</div></div>
    <div class="card"><div class="label">Updated / Matched</div><div class="value">${summary.results.where((r) => r.action != RelinkAction.failed).length}</div></div>
    <div class="card"><div class="label">Failed</div><div class="value">${summary.failedCount}</div></div>
  </div>
  <table>
    <thead>
      <tr>
        <th>Action</th>
        <th>Order ID</th>
        <th>Image URL</th>
        <th>Error</th>
      </tr>
    </thead>
    <tbody>
      ${rows.isEmpty ? '<tr><td colspan="4">No orders needed image relinking.</td></tr>' : rows}
    </tbody>
  </table>
</body>
</html>''';
  }

  Future<String> _readAssetOrDefault(String key, String fallback) async {
    try {
      return await AssetLoader.readAsset(key);
    } catch (_) {
      return fallback;
    }
  }
}
