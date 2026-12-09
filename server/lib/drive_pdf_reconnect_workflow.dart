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
  final int consolidatedTruckCount;
  final int discardedDuplicatesCount;
  final List<ReconnectItemResult> results;
  final List<ConsolidatedTruckResult> consolidatedResults;
  final List<CapsuleIssue> capsuleIssues;

  const ReconnectSummary({
    required this.totalDrivePdfs,
    required this.alreadyLinkedCount,
    required this.orphanedCount,
    this.consolidatedTruckCount = 0,
    this.discardedDuplicatesCount = 0,
    required this.results,
    this.consolidatedResults = const [],
    this.capsuleIssues = const [],
  });

  int get reconnectedCount => results
      .where((r) =>
          r.action == ReconnectAction.reconnectedToExisting ||
          r.action == ReconnectAction.createdNewEntry)
      .length;

  int get failedCount =>
      results.where((r) => r.action == ReconnectAction.failed).length;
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
  Future<ShiftCapsule?> retrieveShift(DateTime date);
  Future<InvoiceCapsule> processToJpgWithWatermark(
      File pdfFile, ShiftCapsule shift, InvoiceCapsule invoice);
  Future<String> uploadImage({required String name, required File file});
  Future<void> saveDocument({
    required String collectionId,
    required String docId,
    required Map<String, dynamic> data,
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
  }) =>
      _firestore.saveDocument(
        collectionId: collectionId,
        docId: docId,
        data: data,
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

  /// Google Drive 内の PDF のうち、Firebase 内のどのエントリからも参照されていないものを検出し再接続する
  Future<ReconnectSummary> run({
    String? folderId,
    String? collectionId,
    List<String>? extraCollectionsToScan,
    String? baseUrl,
    String? tmpDirPath,
    bool dryRun = false,
    bool generateWatermarkImage = true,
    bool markAsLineSent = true,
  }) async {
    print('Drive PDF reconnect workflow started (dryRun: $dryRun).');

    final resolvedCollectionId = collectionId ??
        await _readAssetOrDefault('FIRESTORE_COLLECTION', 'orders');
    final resolvedBaseUrl =
        baseUrl ?? await _readAssetOrDefault('BASE_URL', '');
    final resolvedTmpDir =
        tmpDirPath ?? await _readAssetOrDefault('TMP_DIR', Directory.systemTemp.path);

    final tmpDir = Directory(path.join(resolvedTmpDir, 'drive_reconnect_${_uuid.v4()}'));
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
        'invoices',
        'payment/matched/records',
        'payment/unmatched/records',
        ...?extraCollectionsToScan,
      }.where((c) => c.trim().isNotEmpty).toList();

      final ordersDocs = <Map<String, dynamic>>[];
      final referencedDriveIds = <String>{};

      for (final col in collectionsToScan) {
        try {
          final docs = await _gateway.listAllDocuments(col);
          if (col == resolvedCollectionId) {
            ordersDocs.addAll(docs);
          }
          for (final doc in docs) {
            referencedDriveIds.addAll(extractDriveFileIdsFromValue(doc));
          }
        } catch (e) {
          print('Skipping collection "$col" during scan: $e');
        }
      }

      // 2.5 ニッポンレンタカーの領収書が truck 注文の子 (capsuleType=invoice, parentOrderId) として作成されている場合は親 truck へ統合
      final consolidatedResults = await _consolidateLinkedRentacarInvoices(
        ordersDocs: ordersDocs,
        drivePdfs: drivePdfs,
        collectionId: resolvedCollectionId,
        dryRun: dryRun,
      );
      final consolidatedTruckCount = consolidatedResults.length;

      // 2.6 同一日時・同一内容の重複 PDF / 画像は最新のものだけ残し他を破棄
      final results = <ReconnectItemResult>[];
      final pdfDedup = await _deduplicateDriveFiles(
        files: drivePdfs,
        ordersDocs: ordersDocs,
        referencedDriveIds: referencedDriveIds,
        collectionId: resolvedCollectionId,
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
        referencedDriveIds: referencedDriveIds,
        collectionId: resolvedCollectionId,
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
        'Drive PDFs: total=${drivePdfs.length}, active=${activeDrivePdfs.length}, linked=$alreadyLinkedCount, orphaned=${orphanedPdfs.length}, discardedDuplicates=${pdfDedup.discarded.length}, consolidatedTruck=$consolidatedTruckCount',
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

      // 4. 孤立 PDF ごとに解析して Firebase へ再接続
      for (final pdfFileMeta in orphanedPdfs) {
        final result = await _reconnectSinglePdf(
          pdfFileMeta: pdfFileMeta,
          driveImages: activeDriveImages,
          ordersDocs: ordersDocs,
          rentacarReservationsByDate: rentacarReservationsByDate,
          collectionId: resolvedCollectionId,
          baseUrl: resolvedBaseUrl,
          tmpDir: tmpDir,
          dryRun: dryRun,
          generateWatermarkImage: generateWatermarkImage,
          markAsLineSent: markAsLineSent,
        );
        results.add(result);
      }

      // 5. 全 OrderCapsule の整合性・構造チェック
      final capsuleIssues = validateOrderCapsules(ordersDocs);
      if (capsuleIssues.isNotEmpty) {
        print('Capsule integrity check found ${capsuleIssues.length} issue(s).');
      }

      final summary = ReconnectSummary(
        totalDrivePdfs: drivePdfs.length,
        alreadyLinkedCount: alreadyLinkedCount,
        orphanedCount: orphanedPdfs.length,
        consolidatedTruckCount: consolidatedTruckCount,
        discardedDuplicatesCount: pdfDedup.discarded.length,
        results: results,
        consolidatedResults: consolidatedResults,
        capsuleIssues: capsuleIssues,
      );

      print(
        'Drive PDF reconnect workflow finished: reconnected=${summary.reconnectedCount}, failed=${summary.failedCount}.',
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

  /// 既存の注文に対して、対応する JPG (`Invoice_yyyy/mm/dd.jpg`) などを再紐付けする独立フロー
  Future<RelinkExistingOrdersSummary> runRelinkExistingOrdersFlow({
    String? folderId,
    String? collectionId,
    bool dryRun = false,
  }) async {
    print('Drive existing-orders relink flow started (dryRun: $dryRun).');

    final resolvedCollectionId = collectionId ??
        await _readAssetOrDefault('FIRESTORE_COLLECTION', 'orders');

    try {
      final drivePdfs = await _gateway.listPdfFiles(folderId: folderId);
      final driveImages = await _gateway.listImageFiles(folderId: folderId);
      final ordersDocs = await _gateway.listAllDocuments(resolvedCollectionId);

      final pdfById = {for (final pdf in drivePdfs) pdf.id: pdf};
      final results = <RelinkItemResult>[];

      for (final doc in ordersDocs) {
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
            '[DRY RUN] Would relink image ${matchingImage.name} (${matchingImage.id}) -> order $docId',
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
            collectionId: resolvedCollectionId,
            docId: docId,
            data: {
              'imageUrl': imageUrl,
              'lastUpdated': DateTime.now().toUtc().toIso8601String(),
            },
          );
          doc['imageUrl'] = imageUrl;
          print(
            'Relinked matching image ${matchingImage.name} (${matchingImage.id}) -> order $docId',
          );
          results.add(
            RelinkItemResult(
              orderId: docId,
              action: RelinkAction.updatedImageUrl,
              imageUrl: imageUrl,
            ),
          );
        } catch (e) {
          print('Failed to relink imageUrl for order $docId: $e');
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
        scannedOrdersCount: ordersDocs.length,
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
    required Map<String, List<String>> rentacarReservationsByDate,
    required String collectionId,
    required String baseUrl,
    required Directory tmpDir,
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

      InvoiceCapsule invoice;
      try {
        invoice = await _gateway.extractInvoiceCapsule(localPdf);
      } catch (e) {
        print('PDF text extraction failed for ${pdfFileMeta.name}, using metadata fallback: $e');
        invoice = InvoiceCapsule();
      }

      final fileNameDate = inferDateFromPdfFileName(pdfFileMeta.name);
      if (invoice.invoiceDate.trim().isEmpty) {
        invoice.invoiceDate = inferDateFromPdfMeta(pdfFileMeta);
      }
      if (invoice.relatedOrderId.trim().isEmpty) {
        final knownOrderIds = ordersDocs
            .map((doc) => doc['id']?.toString().trim() ?? '')
            .where((id) => id.isNotEmpty);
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

      final matchedDoc = findMatchingOrderWithoutPdf(
        ordersDocs: ordersDocs,
        invoice: invoice,
        reservationNumber: invoice.relatedOrderId,
        matchingImageId: matchingImage?.id,
        fileNameDate: fileNameDate,
      );

      if (matchedDoc != null) {
        final orderId = matchedDoc['id']?.toString() ?? '';
        if (orderId.isEmpty) {
          throw StateError('Matched order document has empty id.');
        }

        if (dryRun) {
          print('[DRY RUN] Would reconnect PDF ${pdfFileMeta.name} (${pdfFileMeta.id}) -> existing order $orderId');
          // dry-run でも同一実行内で同じ注文へ二重マッチしないようローカルキャッシュのみ更新
          matchedDoc['pdfUrl'] = pdfUrl;
          return ReconnectItemResult(
            pdfFile: pdfFileMeta,
            action: ReconnectAction.dryRunMatchedExisting,
            orderId: orderId,
            pdfUrl: pdfUrl,
            imageUrl: matchedImageUrl,
            invoiceDate: invoice.invoiceDate,
            reservationNumber: invoice.relatedOrderId,
            totalAmount: invoice.totalAmount,
          );
        }

        final shift = await _resolveShiftForDate(invoice.invoiceDate);
        final existingImageUrl = matchedDoc['imageUrl']?.toString().trim() ?? '';
        final imageUrl = await _resolveOrGenerateImageUrl(
          localPdf: localPdf,
          pdfFileMeta: pdfFileMeta,
          shift: shift,
          invoice: invoice,
          matchedImageUrl: matchedImageUrl ??
              (existingImageUrl.isNotEmpty ? existingImageUrl : null),
          generateWatermarkImage: generateWatermarkImage,
        );

        final normalizedDoc = Map<String, dynamic>.from(matchedDoc);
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

        order.AggregatedData(
          shift: shift,
          invoice: invoice,
          status: prevState == State.paid ? State.paid : State.unpaid,
        );
        // LINE 再通知を抑止（markAsLineSent=true の場合は送信済み扱いを維持）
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
          order.url = '$baseUrl/order/$orderId';
        }
        if (order.isInvoice && order.parentOrderId.trim().isEmpty) {
          final parentTruckId = _findParentTruckOrderId(
            ordersDocs: ordersDocs,
            reservationNumber: invoice.relatedOrderId,
            date: invoice.invoiceDate,
          );
          if (parentTruckId != null && parentTruckId != orderId) {
            order.parentOrderId = parentTruckId;
          }
        }

        final updateData = <String, dynamic>{
          ...order.toJson(),
          'pdfUrl': pdfUrl,
          'state': order.state.name,
          'lastUpdated': DateTime.now().toUtc().toIso8601String(),
          if (imageUrl != null && imageUrl.isNotEmpty) 'imageUrl': imageUrl,
        };

        await _gateway.saveDocument(
          collectionId: collectionId,
          docId: orderId,
          data: updateData,
        );

        // 同一実行内で二重マッチしないようローカルキャッシュも更新
        matchedDoc.addAll(updateData);

        print('Reconnected PDF ${pdfFileMeta.name} (${pdfFileMeta.id}) -> existing order $orderId');
        return ReconnectItemResult(
          pdfFile: pdfFileMeta,
          action: ReconnectAction.reconnectedToExisting,
          orderId: orderId,
          pdfUrl: pdfUrl,
          imageUrl: imageUrl,
          invoiceDate: invoice.invoiceDate,
          reservationNumber: invoice.relatedOrderId,
          totalAmount: invoice.totalAmount,
        );
      }

      // 既存の未紐付けエントリが見つからない場合は新規 OrderCapsule を作成
      final newOrderId = _uuid.v4();
      if (dryRun) {
        print('[DRY RUN] Would create new order $newOrderId for PDF ${pdfFileMeta.name} (${pdfFileMeta.id})');
        return ReconnectItemResult(
          pdfFile: pdfFileMeta,
          action: ReconnectAction.dryRunWouldCreateNew,
          orderId: newOrderId,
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
        id: newOrderId,
        capsuleType: 'invoice',
        isLineSent: markAsLineSent,
      );
      order.AggregatedData(
        shift: shift,
        invoice: invoice,
        status: State.unpaid,
      );
      // AggregatedData が isLineSent=false にリセットするため再設定
      order.isLineSent = markAsLineSent;
      order.capsuleType = 'invoice';
      if (baseUrl.isNotEmpty) {
        order.url = '$baseUrl/order/$newOrderId';
      }
      if (order.objectName.trim().isEmpty || order.objectName == '対応した行事がわかりません') {
        order.objectName = invoice.clientName.isNotEmpty
            ? '${invoice.clientName} 請求書'
            : (pdfFileMeta.name.isNotEmpty ? pdfFileMeta.name : '請求書');
      }

      // 予約番号が一致する truck 予約、または同日の truck 予約が1件だけ存在する場合は親予約として自動紐付け
      final parentTruckId = _findParentTruckOrderId(
        ordersDocs: ordersDocs,
        reservationNumber: invoice.relatedOrderId,
        date: invoice.invoiceDate,
      );
      if (parentTruckId != null) {
        order.parentOrderId = parentTruckId;
      }

      final saveData = <String, dynamic>{
        ...order.toJson(),
        'lastUpdated': DateTime.now().toUtc().toIso8601String(),
        'createdAt': (pdfFileMeta.createdTime ?? DateTime.now()).toUtc().toIso8601String(),
        'pdfUrl': pdfUrl,
        'state': State.unpaid.name,
        if (imageUrl != null && imageUrl.isNotEmpty) 'imageUrl': imageUrl,
        'reconnectedFromDrive': true,
      };

      await _gateway.saveDocument(
        collectionId: collectionId,
        docId: newOrderId,
        data: saveData,
      );

      ordersDocs.add(saveData);

      print('Created new order $newOrderId and connected PDF ${pdfFileMeta.name} (${pdfFileMeta.id})');
      return ReconnectItemResult(
        pdfFile: pdfFileMeta,
        action: ReconnectAction.createdNewEntry,
        orderId: newOrderId,
        pdfUrl: pdfUrl,
        imageUrl: imageUrl,
        invoiceDate: invoice.invoiceDate,
        reservationNumber: invoice.relatedOrderId,
        totalAmount: invoice.totalAmount,
      );
    } catch (e, stackTrace) {
      print('Failed to reconnect PDF ${pdfFileMeta.name} (${pdfFileMeta.id}): $e');
      print(stackTrace);
      return ReconnectItemResult(
        pdfFile: pdfFileMeta,
        action: ReconnectAction.failed,
        error: e.toString(),
      );
    }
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
      date: invoiceDate.isNotEmpty ? invoiceDate : DateTime.now().toIso8601String(),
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
    return _findSingleTruckOrderIdForDate(
      ordersDocs: ordersDocs,
      date: date,
    );
  }

  static String? _findSingleTruckOrderIdForDate({
    required List<Map<String, dynamic>> ordersDocs,
    required String date,
  }) {
    if (date.trim().isEmpty) return null;
    final matches = ordersDocs.where((doc) {
      final docDate = doc['date']?.toString().trim() ?? '';
      final type = doc['capsuleType']?.toString().trim() ?? 'truck';
      return docDate == date.trim() && type != 'invoice';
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

  /// pdfUrl が未設定の既存 Order ドキュメントから最も適切な接続先を探す
  static Map<String, dynamic>? findMatchingOrderWithoutPdf({
    required List<Map<String, dynamic>> ordersDocs,
    required InvoiceCapsule invoice,
    String? reservationNumber,
    String? matchingImageId,
    String? fileNameDate,
  }) {
    final targetReservation =
        (reservationNumber ?? invoice.relatedOrderId).trim();
    final amountStr = invoice.totalAmount > 0 ? invoice.totalAmount.toString() : '';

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

    // 5. 未紐付けの truck 注文が1件だけある場合（truck 領収書は truck カプセルを直接更新する）
    final truckCandidates = candidates
        .where((doc) => (doc['capsuleType']?.toString().trim() ?? 'truck') != 'invoice')
        .toList();
    if (truckCandidates.length == 1) {
      return truckCandidates.first;
    }

    return null;
  }

  /// ニッポンレンタカーの領収書が truck 注文の子エントリ（capsuleType=invoice, parentOrderId）として
  /// 作られていた場合、親 truck カプセルへ統合して重複した子エントリを削除する
  Future<List<ConsolidatedTruckResult>> _consolidateLinkedRentacarInvoices({
    required List<Map<String, dynamic>> ordersDocs,
    required List<DrivePdfFile> drivePdfs,
    required String collectionId,
    required bool dryRun,
  }) async {
    final pdfById = {for (final pdf in drivePdfs) pdf.id: pdf};
    final docById = {
      for (final doc in ordersDocs)
        if ((doc['id']?.toString().trim() ?? '').isNotEmpty)
          doc['id'].toString().trim(): doc,
    };

    final childIdsToRemove = <String>{};
    final consolidatedResults = <ConsolidatedTruckResult>[];

    for (final child in List<Map<String, dynamic>>.from(ordersDocs)) {
      final childId = child['id']?.toString().trim() ?? '';
      if (childId.isEmpty) continue;
      if ((child['capsuleType']?.toString().trim() ?? '') != 'invoice') continue;

      final parentId = child['parentOrderId']?.toString().trim() ?? '';
      if (parentId.isEmpty || parentId == childId) continue;

      final parent = docById[parentId];
      if (parent == null) continue;
      if ((parent['capsuleType']?.toString().trim() ?? 'truck') == 'invoice') {
        continue;
      }

      if (!_isRentacarInvoiceChild(child, parent, pdfById)) {
        continue;
      }

      final childPdfUrl = child['pdfUrl']?.toString().trim() ?? '';
      final childImageUrl = child['imageUrl']?.toString().trim() ?? '';
      final childPrice = child['price']?.toString().trim() ?? '';
      final childDate = child['date']?.toString().trim() ?? '';
      final childState = child['state']?.toString().trim() ?? '';
      final parentState = parent['state']?.toString().trim() ?? '';

      final existingRelated = (parent['relatedInvoiceIds'] as List<dynamic>?)
              ?.map((e) => e.toString())
              .where((id) => id != childId)
              .toList() ??
          <String>[];

      final mergedData = <String, dynamic>{
        'relatedInvoiceIds': existingRelated,
        'lastUpdated': DateTime.now().toUtc().toIso8601String(),
        if (childPdfUrl.isNotEmpty &&
            (parent['pdfUrl']?.toString().trim() ?? '').isEmpty)
          'pdfUrl': childPdfUrl,
        if (childImageUrl.isNotEmpty &&
            (parent['imageUrl']?.toString().trim() ?? '').isEmpty)
          'imageUrl': childImageUrl,
        if (childPrice.isNotEmpty &&
            childPrice != '不明' &&
            childPrice != '0' &&
            ((parent['price']?.toString().trim() ?? '').isEmpty ||
                parent['price']?.toString().trim() == '不明' ||
                parent['price']?.toString().trim() == '0'))
          'price': childPrice,
        if (childDate.isNotEmpty &&
            (parent['date']?.toString().trim() ?? '').isEmpty)
          'date': childDate,
      };

      if (parentState != State.paid.name &&
          (childState == State.paid.name || childState == State.unpaid.name)) {
        mergedData['state'] = childState;
        mergedData['percentage'] =
            childState == State.paid.name ? '100%' : '75%';
      }

      if (dryRun) {
        print(
          '[DRY RUN] Would consolidate Rent-A-Car invoice $childId into truck order $parentId and delete child $childId',
        );
      } else {
        await _gateway.saveDocument(
          collectionId: collectionId,
          docId: parentId,
          data: mergedData,
        );
        await _gateway.deleteDocument(
          collectionId: collectionId,
          docId: childId,
        );
        parent.addAll(mergedData);
        print(
          'Consolidated Rent-A-Car invoice $childId into truck order $parentId and deleted child $childId',
        );
      }

      childIdsToRemove.add(childId);
      consolidatedResults.add(
        ConsolidatedTruckResult(
          childOrderId: childId,
          parentTruckOrderId: parentId,
          dryRun: dryRun,
          pdfUrl: childPdfUrl.isNotEmpty ? childPdfUrl : null,
          imageUrl: childImageUrl.isNotEmpty ? childImageUrl : null,
          price: childPrice.isNotEmpty ? childPrice : null,
        ),
      );
    }

    if (!dryRun && childIdsToRemove.isNotEmpty) {
      ordersDocs.removeWhere(
        (doc) => childIdsToRemove.contains(doc['id']?.toString().trim()),
      );
    }

    return consolidatedResults;
  }

  /// 全 OrderCapsule の構造・整合性をチェックし、異常があるものを返す
  static List<CapsuleIssue> validateOrderCapsules(
    List<Map<String, dynamic>> ordersDocs,
  ) {
    final allIds = ordersDocs
        .map((d) => d['id']?.toString().trim() ?? '')
        .where((id) => id.isNotEmpty)
        .toSet();
    final validStates = State.values.map((s) => s.name).toSet();
    final issues = <CapsuleIssue>[];

    for (final doc in ordersDocs) {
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
          (price.isEmpty || price == '不明' || price == '0')) {
        docWarnings.add('state=$state ですが price が未設定です ($price)');
      }
      if (type == 'invoice') {
        if (parentOrderId.isEmpty) {
          docWarnings.add('invoice カプセルですが parentOrderId が未設定です');
        } else if (!allIds.contains(parentOrderId)) {
          docErrors.add('parentOrderId ($parentOrderId) が orders に存在しません');
        }
      } else {
        for (final relId in relatedIds) {
          if (!allIds.contains(relId)) {
            docWarnings.add('relatedInvoiceIds 内の $relId が orders に存在しません');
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

    return issues;
  }

  static bool _isRentacarInvoiceChild(
    Map<String, dynamic> child,
    Map<String, dynamic> parent,
    Map<String, DrivePdfFile> pdfById,
  ) {
    if (child['reconnectedFromDrive'] == true) return true;

    final childText = [
      child['myCompany']?.toString() ?? '',
      child['clientName']?.toString() ?? '',
      child['objectName']?.toString() ?? '',
    ].join(' ');
    if (childText.contains('ニッポンレンタカー') ||
        childText.contains('レンタカー')) {
      return true;
    }

    final pdfId = extractDriveFileId(child['pdfUrl']?.toString() ?? '');
    if (pdfId != null) {
      final pdfMeta = pdfById[pdfId];
      if (pdfMeta != null &&
          (pdfMeta.name.toLowerCase().startsWith('invoice_') ||
              pdfMeta.name.contains('ニッポンレンタカー'))) {
        return true;
      }
    }

    final hasRentacarFields =
        (parent['departureDate']?.toString().trim() ?? '').isNotEmpty ||
            (parent['pickupLocation']?.toString().trim() ?? '').isNotEmpty ||
            (parent['carType']?.toString().trim() ?? '').isNotEmpty;
    if (hasRentacarFields && pdfId != null) {
      return true;
    }

    return false;
  }

  /// 同一日時・同一内容の重複ファイルをグループ化し、直近の1件のみ残して古いものを破棄する
  Future<({List<DrivePdfFile> kept, List<DrivePdfFile> discarded})>
      _deduplicateDriveFiles({
    required List<DrivePdfFile> files,
    required List<Map<String, dynamic>> ordersDocs,
    required Set<String> referencedDriveIds,
    required String collectionId,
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
          final referencingOrders = ordersDocs.where((doc) {
            final currentId = extractDriveFileId(doc[urlField]?.toString() ?? '');
            return currentId == older.id;
          }).toList();

          if (referencingOrders.isNotEmpty) {
            final newestUrl = await _gateway.ensurePublicWebViewLink(newest.id);
            for (final doc in referencingOrders) {
              final docId = doc['id']?.toString().trim() ?? '';
              if (docId.isEmpty) continue;
              await _gateway.saveDocument(
                collectionId: collectionId,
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
    final reservationPattern =
        RegExp(r'予約番号\s*[:：]\s*([A-Za-z0-9\-_]+)');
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
        return existingPdfUrl.isEmpty && _matchesReservationNumber(doc, id);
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
      final amountText = (item.totalAmount ?? 0) > 0 ? '¥${item.totalAmount}' : '-';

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
    <div class="card"><div class="label">Consolidated Truck</div><div class="value">${summary.consolidatedTruckCount}</div></div>
    <div class="card"><div class="label">Discarded Duplicates</div><div class="value">${summary.discardedDuplicatesCount}</div></div>
    <div class="card"><div class="label">Capsule Issues</div><div class="value">${summary.capsuleIssues.length}</div></div>
    <div class="card"><div class="label">Failed</div><div class="value">${summary.failedCount}</div></div>
  </div>
  <table>
    <thead>
      <tr>
        <th>Action</th>
        <th>PDF</th>
        <th>Order ID</th>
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

  <h2 style="font-size:17px;margin:28px 0 12px;">Consolidated Rent-A-Car Invoices (${summary.consolidatedResults.length})</h2>
  <table>
    <thead>
      <tr>
        <th>Status</th>
        <th>Child Invoice ID (Deleted)</th>
        <th>Parent Truck ID (Updated)</th>
        <th>Price</th>
        <th>PDF / Image</th>
      </tr>
    </thead>
    <tbody>
      ${summary.consolidatedResults.isEmpty ? '<tr><td colspan="5">No child Rent-A-Car invoices needed consolidation.</td></tr>' : summary.consolidatedResults.map((c) {
        final links = [
          if (c.pdfUrl != null) '<a href="${_escapeHtml(c.pdfUrl!)}" target="_blank" rel="noopener">PDF</a>',
          if (c.imageUrl != null) '<a href="${_escapeHtml(c.imageUrl!)}" target="_blank" rel="noopener">JPG</a>',
        ].join(' / ');
        return '''
      <tr>
        <td><span class="badge ${c.dryRun ? 'badge-dry' : 'badge-match'}">${c.dryRun ? 'DRY RUN' : 'CONSOLIDATED'}</span></td>
        <td>${_escapeHtml(c.childOrderId)}</td>
        <td>${_escapeHtml(c.parentTruckOrderId)}</td>
        <td>${_escapeHtml(c.price ?? '-')}</td>
        <td>${links.isEmpty ? '-' : links}</td>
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
