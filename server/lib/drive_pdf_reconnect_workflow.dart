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
  skippedNonInvoice,
  skippedDuplicateSlip,
  dryRunMatchedExisting,
  dryRunWouldCreateNew,
  dryRunWouldDiscardDuplicate,
  failed,
}

class PdfRentalMetadata {
  final String departureDate;
  final String departureTime;
  final String returnDate;
  final String planToReturnDate;
  final String slipNo;
  final String carClassRaw;
  final String carModelRaw;
  final String classCode;

  /// レンタカー領収書 PDF のメタデータを生成する。
  ///
  /// - [departureDate]: 出発日文字列。
  /// - [departureTime]: 出発時刻文字列。
  /// - [returnDate]: 帰着日文字列。
  /// - [planToReturnDate]: 帰着予定日文字列。
  /// - [slipNo]: 伝票番号（Slip No.）。
  /// - [carClassRaw]: 車両クラスの生文字列。
  /// - [carModelRaw]: 車種の生文字列。
  /// - [classCode]: 車両クラスコード。
  const PdfRentalMetadata({
    this.departureDate = '',
    this.departureTime = '',
    this.returnDate = '',
    this.planToReturnDate = '',
    this.slipNo = '',
    this.carClassRaw = '',
    this.carModelRaw = '',
    this.classCode = '',
  });

  /// 表示用の車種文字列を返す。
  ///
  /// 戻り値: [carClassRaw] が空でなければそれを、空であれば [carModelRaw] のトリム済み文字列。
  String get displayCarType {
    final cls = carClassRaw.trim();
    if (cls.isNotEmpty) return cls;
    return carModelRaw.trim();
  }
}

class VehicleRelinkResult {
  final String invoiceId;
  final String prevParentOrderId;
  final String newParentOrderId;
  final String pdfCarType;
  final String truckCarType;
  final String departureDate;
  final String slipNo;
  final bool dryRun;

  /// 車両タイプに基づく再紐付け結果を生成する。
  ///
  /// - [invoiceId]: 対象の請求書ドキュメント ID。
  /// - [prevParentOrderId]: 再紐付け前の親注文 ID。
  /// - [newParentOrderId]: 再紐付け後の親注文 ID。
  /// - [pdfCarType]: PDF から抽出した車種情報。
  /// - [truckCarType]: トラック予約側の車種情報。
  /// - [departureDate]: 出発日文字列。
  /// - [slipNo]: 伝票番号（Slip No.）。
  /// - [dryRun]: ドライラン実行かどうか。
  const VehicleRelinkResult({
    required this.invoiceId,
    required this.prevParentOrderId,
    required this.newParentOrderId,
    required this.pdfCarType,
    required this.truckCarType,
    required this.departureDate,
    required this.slipNo,
    required this.dryRun,
  });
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

  /// 単一 PDF の再接続処理結果を生成する。
  ///
  /// - [pdfFile]: 対象の Google Drive PDF ファイル情報。
  /// - [action]: 実行された再接続アクション種別。
  /// - [orderId]: 紐付け先の注文または請求書ドキュメント ID。
  /// - [pdfUrl]: 公開設定後の PDF URL。
  /// - [imageUrl]: 紐付けまたは生成された画像 URL。
  /// - [invoiceDate]: 抽出された請求日文字列。
  /// - [reservationNumber]: 抽出または推測された予約番号。
  /// - [totalAmount]: 抽出された合計金額。
  /// - [error]: 失敗時のエラーメッセージ。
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

  /// `orders` から `invoices` への移行結果を生成する。
  ///
  /// - [invoiceId]: 移行先の請求書ドキュメント ID。
  /// - [sourceOrderId]: 移行元の注文ドキュメント ID。
  /// - [action]: 実行された移行アクション種別。
  /// - [dryRun]: ドライラン実行かどうか。
  /// - [invoiceCategory]: 請求書カテゴリ（`rentacar` / `related` など）。
  /// - [pdfUrl]: 移行された PDF URL。
  /// - [imageUrl]: 移行された画像 URL。
  /// - [price]: 移行された金額文字列。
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

  /// トラック注文統合処理の結果を生成する。
  ///
  /// - [childOrderId]: 統合元の注文ドキュメント ID。
  /// - [parentTruckOrderId]: 統合先の親トラック注文 ID。
  /// - [dryRun]: ドライラン実行かどうか。
  /// - [pdfUrl]: 統合された PDF URL。
  /// - [imageUrl]: 統合された画像 URL。
  /// - [price]: 統合された金額文字列。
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

  /// 価格不一致に対する解決方針を生成する。
  ///
  /// - [decision]: 選択された対応方針。
  /// - [manualAmount]: [PriceMismatchDecision.manual] 選択時の手動入力金額。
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

  /// 価格不一致確認プロンプトに渡すコンテキスト情報を生成する。
  ///
  /// - [invoiceId]: 対象の請求書ドキュメント ID。
  /// - [collectionId]: 対象コレクション ID。
  /// - [objectName]: 対象ドキュメントの件名。
  /// - [date]: 対象ドキュメントの日付文字列。
  /// - [pdfName]: 対象 PDF ファイル名。
  /// - [pdfUrl]: 対象 PDF の URL。
  /// - [recordedAmount]: Firestore 上の記録金額。
  /// - [recordedPriceRaw]: Firestore 上の金額生文字列。
  /// - [ocrAmount]: 機械 OCR で抽出された金額。
  /// - [ocrMethod]: 機械 OCR の抽出方式名。
  /// - [matchedAmountLines]: 金額抽出に一致した OCR テキスト行一覧。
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

  /// 単一請求書の PDF 価格検証結果を生成する。
  ///
  /// - [invoiceId]: 検証対象の請求書ドキュメント ID。
  /// - [pdfFileId]: 対象 PDF の Google Drive ファイル ID。
  /// - [pdfName]: 対象 PDF のファイル名。
  /// - [pdfUrl]: 対象 PDF の URL。
  /// - [recordedAmount]: Firestore 上の記録金額。
  /// - [ocrAmount]: 機械 OCR で抽出された金額。
  /// - [appliedAmount]: 更新後に適用された金額。
  /// - [ocrMethod]: 機械 OCR の抽出方式名。
  /// - [action]: 検証結果のアクション種別。
  /// - [error]: 失敗時のエラーメッセージ。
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

  /// カプセル整合性検証で検出された問題情報を生成する。
  ///
  /// - [orderId]: 対象の注文または請求書 ID。
  /// - [capsuleType]: 対象のカプセル種別。
  /// - [severity]: 深刻度（`'error'` または `'warning'`）。
  /// - [issues]: 検出された問題メッセージの一覧。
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
  final List<VehicleRelinkResult> vehicleRelinkResults;
  final List<CapsuleIssue> capsuleIssues;

  /// Google Drive PDF 再接続ワークフロー全体の集計サマリーを生成する。
  ///
  /// - [totalDrivePdfs]: Google Drive 内の総 PDF 数。
  /// - [alreadyLinkedCount]: 既に Firestore から参照済みの PDF 数。
  /// - [orphanedCount]: 未紐付けの孤立 PDF 数。
  /// - [migratedToInvoicesCount]: `orders` から `invoices` へ移行した件数。
  /// - [consolidatedTruckCount]: トラック注文へ統合した件数。
  /// - [discardedDuplicatesCount]: 重複として破棄した PDF 数。
  /// - [results]: 各 PDF の再接続結果一覧。
  /// - [migratedResults]: 請求書移行処理の結果一覧。
  /// - [consolidatedResults]: トラック注文統合の結果一覧。
  /// - [priceCheckResults]: PDF 価格検証の結果一覧。
  /// - [vehicleRelinkResults]: 車種ベースの再紐付け結果一覧。
  /// - [capsuleIssues]: カプセル整合性チェックで検出された問題一覧。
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
    this.vehicleRelinkResults = const [],
    this.capsuleIssues = const [],
  });

  /// 既存ドキュメントへの再接続または新規作成に成功した件数を返す。
  ///
  /// 戻り値: 再接続または新規作成された PDF 件数。
  int get reconnectedCount => results
      .where((r) =>
          r.action == ReconnectAction.reconnectedToExisting ||
          r.action == ReconnectAction.createdNewEntry)
      .length;

  /// 再接続処理に失敗した件数を返す。
  ///
  /// 戻り値: [ReconnectAction.failed] となった PDF 件数。
  int get failedCount =>
      results.where((r) => r.action == ReconnectAction.failed).length;

  /// 機械 OCR 金額と記録金額に差異があった件数を返す。
  ///
  /// 戻り値: OCR 金額が正かつ記録金額と異なる検証結果の件数。
  int get priceMismatchCount => priceCheckResults
      .where((p) => p.ocrAmount > 0 && p.ocrAmount != p.recordedAmount)
      .length;

  /// 価格検証により金額を更新した件数を返す。
  ///
  /// 戻り値: OCR 値または手動値で更新された件数。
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

  /// 既存注文への画像再紐付け結果を生成する。
  ///
  /// - [orderId]: 対象の注文または請求書ドキュメント ID。
  /// - [action]: 実行された再紐付けアクション種別。
  /// - [imageUrl]: 再紐付けされた画像 URL。
  /// - [error]: 失敗時のエラーメッセージ。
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

  /// 既存注文の画像再紐付けフロー全体のサマリーを生成する。
  ///
  /// - [scannedOrdersCount]: 走査したドキュメントの総数。
  /// - [results]: 各ドキュメントの再紐付け結果一覧。
  const RelinkExistingOrdersSummary({
    required this.scannedOrdersCount,
    required this.results,
  });

  /// 画像 URL の更新に成功した件数を返す。
  ///
  /// 戻り値: [RelinkAction.updatedImageUrl] となった件数。
  int get updatedCount =>
      results.where((r) => r.action == RelinkAction.updatedImageUrl).length;

  /// 画像 URL の更新に失敗した件数を返す。
  ///
  /// 戻り値: [RelinkAction.failed] となった件数。
  int get failedCount =>
      results.where((r) => r.action == RelinkAction.failed).length;
}

/// Drive / Firestore / PDF 操作を抽象化するゲートウェイ（テスト容易性のため）
abstract class DrivePdfReconnectGateway {
  /// Google Drive 内の PDF ファイル一覧を取得する。
  ///
  /// - [folderId]: 検索対象フォルダ ID（省略時はデフォルトフォルダ）。
  /// 戻り値: 検出された [DrivePdfFile] の一覧。
  Future<List<DrivePdfFile>> listPdfFiles({String? folderId});

  /// Google Drive 内の画像ファイル一覧を取得する。
  ///
  /// - [folderId]: 検索対象フォルダ ID（省略時はデフォルトフォルダ）。
  /// 戻り値: 検出された画像 [DrivePdfFile] の一覧。
  Future<List<DrivePdfFile>> listImageFiles({String? folderId});

  /// Gmail からニッポンレンタカーの予約開始日別・予約番号辞書を取得する。
  ///
  /// 戻り値: 正規化済み日付文字列をキー、予約番号リストを値とするマップ。
  Future<Map<String, List<String>>> fetchRentacarReservationDictionary();

  /// 指定した Google Drive ファイルを公開設定し、閲覧用 URL を返す。
  ///
  /// - [fileId]: 対象の Google Drive ファイル ID。
  /// 戻り値: 公開設定済みの `webViewLink` 文字列。
  Future<String> ensurePublicWebViewLink(String fileId);

  /// Google Drive から PDF ファイルをローカルへダウンロードする。
  ///
  /// - [fileId]: ダウンロード対象のファイル ID。
  /// - [destination]: 保存先のローカル [File]。
  /// 戻り値: ダウンロード完了後の [File]。
  Future<File> downloadPdf({required String fileId, required File destination});

  /// 指定した Firestore コレクションの全ドキュメントを取得する。
  ///
  /// - [collectionId]: 取得対象のコレクションパス。
  /// 戻り値: ドキュメントのマップ表現一覧。
  Future<List<Map<String, dynamic>>> listAllDocuments(String collectionId);

  /// PDF ファイルから請求書情報を抽出し [InvoiceCapsule] を生成する。
  ///
  /// - [pdfFile]: 解析対象のローカル PDF ファイル。
  /// 戻り値: 抽出された [InvoiceCapsule]。
  Future<InvoiceCapsule> extractInvoiceCapsule(File pdfFile);

  /// PDF ファイルに対して機械的テキスト抽出および OCR による請求書解析を行う。
  ///
  /// - [pdfFile]: 解析対象のローカル PDF ファイル。
  /// - [enableTesseractFallback]: テキスト層が空の場合に Tesseract OCR へフォールバックするか。
  /// 戻り値: 機械 OCR 解析結果の [MechanicalOcrResult]。
  Future<MechanicalOcrResult> extractInvoiceMechanical(
    File pdfFile, {
    bool enableTesseractFallback = true,
  });

  /// 指定日付のシフト情報をスプレッドシートから取得する。
  ///
  /// - [date]: 取得対象の日付。
  /// 戻り値: 該当日の [ShiftCapsule]。取得できない場合は `null`。
  Future<ShiftCapsule?> retrieveShift(DateTime date);

  /// PDF を透かし付き JPG 画像へ変換し、請求書カプセルへ反映する。
  ///
  /// - [pdfFile]: 変換元のローカル PDF ファイル。
  /// - [shift]: 透かし生成に使用するシフト情報。
  /// - [invoice]: 処理対象の請求書カプセル。
  /// 戻り値: 画像情報が反映された [InvoiceCapsule]。
  Future<InvoiceCapsule> processToJpgWithWatermark(
      File pdfFile, ShiftCapsule shift, InvoiceCapsule invoice);

  /// 画像ファイルを Google Drive にアップロードし公開 URL を返す。
  ///
  /// - [name]: アップロード時のファイル名。
  /// - [file]: アップロードするローカル画像ファイル。
  /// 戻り値: アップロード後の閲覧用 URL。
  Future<String> uploadImage({required String name, required File file});

  /// Firestore ドキュメントを保存または更新する。
  ///
  /// - [collectionId]: 保存先のコレクションパス。
  /// - [docId]: 保存先のドキュメント ID。
  /// - [data]: 保存するフィールドデータ。
  /// - [fieldsToDelete]: 同時に削除するフィールド名の一覧。
  Future<void> saveDocument({
    required String collectionId,
    required String docId,
    required Map<String, dynamic> data,
    List<String> fieldsToDelete = const [],
  });

  /// Firestore ドキュメントを削除する。
  ///
  /// - [collectionId]: 削除対象のコレクションパス。
  /// - [docId]: 削除対象のドキュメント ID。
  Future<void> deleteDocument({
    required String collectionId,
    required String docId,
  });

  /// 指定した Google Drive ファイルをゴミ箱へ移動する。
  ///
  /// - [fileId]: ゴミ箱へ移動するファイル ID。
  Future<void> trashDriveFile(String fileId);
}

class DefaultDrivePdfReconnectGateway implements DrivePdfReconnectGateway {
  final GDriveService _drive;
  final FirestoreService _firestore;
  final PdfService _pdf;
  final SpreadSheetService? _spreadsheet;
  final GmailService? _gmail;

  /// 各サービスを受け取り [DefaultDrivePdfReconnectGateway] を生成する。
  ///
  /// - [_drive]: Google Drive 操作サービス。
  /// - [_firestore]: Firestore 操作サービス。
  /// - [_pdf]: PDF 解析・変換サービス。
  /// - [spreadsheet]: シフト取得用のスプレッドシートサービス（任意）。
  /// - [gmail]: レンタカー予約メール検索用の Gmail サービス（任意）。
  DefaultDrivePdfReconnectGateway(
    this._drive,
    this._firestore,
    this._pdf, {
    SpreadSheetService? spreadsheet,
    GmailService? gmail,
  })  : _spreadsheet = spreadsheet,
        _gmail = gmail;

  /// Google Drive 内の PDF ファイル一覧を取得する。
  ///
  /// - [folderId]: 検索対象フォルダ ID（省略時はデフォルトフォルダ）。
  /// 戻り値: 検出された [DrivePdfFile] の一覧。
  @override
  Future<List<DrivePdfFile>> listPdfFiles({String? folderId}) =>
      _drive.listPdfFiles(folderId: folderId);

  /// Google Drive 内の画像ファイル一覧を取得する。
  ///
  /// - [folderId]: 検索対象フォルダ ID（省略時はデフォルトフォルダ）。
  /// 戻り値: 検出された画像 [DrivePdfFile] の一覧。
  @override
  Future<List<DrivePdfFile>> listImageFiles({String? folderId}) =>
      _drive.listImageFiles(folderId: folderId);

  /// Gmail からニッポンレンタカー予約メールを取得し、日付別の予約番号辞書を構築する。
  ///
  /// 戻り値: 正規化済み日付文字列をキー、予約番号リストを値とするマップ。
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

  /// 指定した Google Drive ファイルを公開設定し、閲覧用 URL を返す。
  ///
  /// - [fileId]: 対象の Google Drive ファイル ID。
  /// 戻り値: 公開設定済みの `webViewLink` 文字列。
  @override
  Future<String> ensurePublicWebViewLink(String fileId) =>
      _drive.ensurePublicWebViewLink(fileId);

  /// Google Drive から PDF ファイルをローカルへダウンロードする。
  ///
  /// - [fileId]: ダウンロード対象のファイル ID。
  /// - [destination]: 保存先のローカル [File]。
  /// 戻り値: ダウンロード完了後の [File]。
  @override
  Future<File> downloadPdf({
    required String fileId,
    required File destination,
  }) =>
      _drive.downloadFile(fileId: fileId, destination: destination);

  /// 指定した Firestore コレクションの全ドキュメントを取得する。
  ///
  /// - [collectionId]: 取得対象のコレクションパス。
  /// 戻り値: ドキュメントのマップ表現一覧。
  @override
  Future<List<Map<String, dynamic>>> listAllDocuments(String collectionId) =>
      _firestore.listAllDocuments(collectionId: collectionId);

  /// PDF ファイルから請求書情報を抽出し [InvoiceCapsule] を生成する。
  ///
  /// - [pdfFile]: 解析対象のローカル PDF ファイル。
  /// 戻り値: 抽出された [InvoiceCapsule]。
  @override
  Future<InvoiceCapsule> extractInvoiceCapsule(File pdfFile) =>
      _pdf.ExtractInvoiceCapsule(pdfFile);

  /// PDF ファイルに対して機械的テキスト抽出および OCR 解析を実行する。
  ///
  /// - [pdfFile]: 解析対象のローカル PDF ファイル。
  /// - [enableTesseractFallback]: テキスト層が空の場合に Tesseract OCR へフォールバックするか。
  /// 戻り値: 機械 OCR 解析結果の [MechanicalOcrResult]。
  @override
  Future<MechanicalOcrResult> extractInvoiceMechanical(
    File pdfFile, {
    bool enableTesseractFallback = true,
  }) =>
      _pdf.extractInvoiceMechanical(
        pdfFile,
        enableTesseractFallback: enableTesseractFallback,
      );

  /// 指定日付のシフト情報をスプレッドシートから取得する。
  ///
  /// - [date]: 取得対象の日付。
  /// 戻り値: 該当日の [ShiftCapsule]。スプレッドシート未設定時は `null`。
  @override
  Future<ShiftCapsule?> retrieveShift(DateTime date) async {
    if (_spreadsheet == null) return null;
    return _spreadsheet!.retriveTruckData(date);
  }

  /// PDF を透かし付き JPG 画像へ変換し、請求書カプセルへ反映する。
  ///
  /// - [pdfFile]: 変換元のローカル PDF ファイル。
  /// - [shift]: 透かし生成に使用するシフト情報。
  /// - [invoice]: 処理対象の請求書カプセル。
  /// 戻り値: 画像情報が反映された [InvoiceCapsule]。
  @override
  Future<InvoiceCapsule> processToJpgWithWatermark(
    File pdfFile,
    ShiftCapsule shift,
    InvoiceCapsule invoice,
  ) =>
      _pdf.processToJpgWithWatermark(pdfFile, shift, invoice);

  /// 画像ファイルを Google Drive にアップロードし公開 URL を返す。
  ///
  /// - [name]: アップロード時のファイル名。
  /// - [file]: アップロードするローカル画像ファイル。
  /// 戻り値: アップロード後の閲覧用 URL。
  @override
  Future<String> uploadImage({required String name, required File file}) =>
      _drive.uploadFile(name: name, file: file);

  /// Firestore ドキュメントを保存または更新する。
  ///
  /// - [collectionId]: 保存先のコレクションパス。
  /// - [docId]: 保存先のドキュメント ID。
  /// - [data]: 保存するフィールドデータ。
  /// - [fieldsToDelete]: 同時に削除するフィールド名の一覧。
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

  /// Firestore ドキュメントを削除する。
  ///
  /// - [collectionId]: 削除対象のコレクションパス。
  /// - [docId]: 削除対象のドキュメント ID。
  @override
  Future<void> deleteDocument({
    required String collectionId,
    required String docId,
  }) =>
      _firestore.deleteDocument(
        collectionId: collectionId,
        docId: docId,
      );

  /// 指定した Google Drive ファイルをゴミ箱へ移動する。
  ///
  /// - [fileId]: ゴミ箱へ移動するファイル ID。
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

  /// 標準サービス群を用いて [DrivePdfReconnectWorkflow] を生成する。
  ///
  /// - [drive]: Google Drive 操作サービス。
  /// - [firestore]: Firestore 操作サービス。
  /// - [pdf]: PDF 解析・変換サービス。
  /// - [spreadsheet]: シフト取得用のスプレッドシートサービス（任意）。
  /// - [gmail]: レンタカー予約メール検索用の Gmail サービス（任意）。
  /// - [uuid]: UUID 生成器（省略時はデフォルトの `Uuid` を使用）。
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

  /// 任意のゲートウェイ実装を注入して [DrivePdfReconnectWorkflow] を生成する。
  ///
  /// - [_gateway]: テスト用またはカスタムの [DrivePdfReconnectGateway]。
  /// - [uuid]: UUID 生成器（省略時はデフォルトの `Uuid` を使用）。
  DrivePdfReconnectWorkflow.withGateway(
    this._gateway, {
    Uuid? uuid,
  }) : _uuid = uuid ?? const Uuid();

  /// コンソール上で PDF 機械 OCR 価格と記録価格の不一致を確認し、対応方針を尋ねる。
  ///
  /// - [context]: 価格不一致の詳細情報を含むコンテキスト。
  /// 戻り値: ユーザーが選択した [PriceMismatchResolution]。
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

  /// I/O 注入可能な価格不一致プロンプトを表示し、対応方針を取得する（テスト容易性のため）。
  ///
  /// - [context]: 価格不一致の詳細情報を含むコンテキスト。
  /// - [readLine]: 1 行入力を読み込むコールバック。
  /// - [writeLine]: 改行付きで出力するコールバック。
  /// - [writePrompt]: 改行なしでプロンプトを出力するコールバック（省略時は [writeLine] を使用）。
  /// 戻り値: 選択された [PriceMismatchResolution]。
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

  /// Google Drive 内の PDF を検出して `invoices` コレクションへ再接続・移行し、価格を機械 OCR 検証する。
  ///
  /// - [folderId]: 走査対象の Google Drive フォルダ ID。
  /// - [collectionId]: 注文コレクション ID（省略時は環境設定または `'orders'`）。
  /// - [invoicesCollectionId]: 請求書コレクション ID（省略時は環境設定または `'invoices'`）。
  /// - [extraCollectionsToScan]: 参照済みファイル ID 収集のために追加走査するコレクション一覧。
  /// - [baseUrl]: 新規ドキュメントの `url` 生成に使うベース URL。
  /// - [tmpDirPath]: 一時ファイル保存先ディレクトリパス。
  /// - [dryRun]: `true` の場合は外部への書き込みや削除を行わずシミュレーションのみ実行する。
  /// - [generateWatermarkImage]: 対応画像がない場合に透かし入り JPG を生成するか。
  /// - [markAsLineSent]: 再接続した請求書を LINE 送信済みとしてマークするか。
  /// - [verifyPdfPrices]: 再接続後に全 PDF 付き請求書の価格を機械 OCR 検証するか。
  /// - [onPriceMismatch]: 価格不一致時の解決コールバック。
  /// 戻り値: ワークフロー全体の処理結果を集計した [ReconnectSummary]。
  /// 例外: 致命的なエラーが発生した場合に通知後に元の例外を再スローする。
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
      final matchedPaymentDocs = <Map<String, dynamic>>[];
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
          if (col == 'payment/matched/records') {
            matchedPaymentDocs.addAll(docs);
          }
          for (final doc in docs) {
            referencedDriveIds.addAll(extractDriveFileIdsFromValue(doc));
          }
        } catch (e) {
          print('Skipping collection "$col" during scan: $e');
        }
      }

      // 2.5 orders 内に残っている領収書・請求書（capsuleType=invoice や埋め込み領収書フィールド）を invoices コレクションへ移行
      final migrationOutput = await _migrateOrdersReceiptsToInvoices(
        ordersDocs: ordersDocs,
        invoicesDocs: invoicesDocs,
        matchedPaymentDocs: matchedPaymentDocs,
        drivePdfs: drivePdfs,
        ordersCollectionId: resolvedCollectionId,
        invoicesCollectionId: resolvedInvoicesCollectionId,
        baseUrl: resolvedBaseUrl,
        dryRun: dryRun,
      );
      final migratedResults = migrationOutput.results;
      final workingOrdersDocs = migrationOutput.workingOrdersDocs;
      final workingInvoicesDocs = migrationOutput.workingInvoicesDocs;
      final migratedToInvoicesCount = migratedResults.length;

      // 2.6 同一日時・同一内容の重複 PDF / 画像は最新のものだけ残し他を破棄
      final results = <ReconnectItemResult>[];
      final pdfDedup = await _deduplicateDriveFiles(
        files: drivePdfs,
        ordersDocs: workingOrdersDocs,
        invoicesDocs: workingInvoicesDocs,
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
        ordersDocs: workingOrdersDocs,
        invoicesDocs: workingInvoicesDocs,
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
      final pdfMetaCacheByFileId = <String, PdfRentalMetadata>{};
      for (final pdfFileMeta in orphanedPdfs) {
        final result = await _reconnectSinglePdf(
          pdfFileMeta: pdfFileMeta,
          driveImages: activeDriveImages,
          ordersDocs: workingOrdersDocs,
          invoicesDocs: workingInvoicesDocs,
          rentacarReservationsByDate: rentacarReservationsByDate,
          ordersCollectionId: resolvedCollectionId,
          invoicesCollectionId: resolvedInvoicesCollectionId,
          baseUrl: resolvedBaseUrl,
          tmpDir: tmpDir,
          downloadedPdfsByFileId: downloadedPdfsByFileId,
          pdfMetaCacheByFileId: pdfMetaCacheByFileId,
          dryRun: dryRun,
          generateWatermarkImage: generateWatermarkImage,
          markAsLineSent: markAsLineSent,
        );
        results.add(result);
      }

      // 4.2 車の型（carType / クラス・車種）と貸渡期間をもとに rentacar 領収書 ↔ トラック予約を再紐付け・画像補完
      final vehicleRelinkResults = await _relinkRentacarInvoicesByVehicleType(
        ordersDocs: workingOrdersDocs,
        invoicesDocs: workingInvoicesDocs,
        drivePdfs: activeDrivePdfs,
        driveImages: activeDriveImages,
        ordersCollectionId: resolvedCollectionId,
        invoicesCollectionId: resolvedInvoicesCollectionId,
        baseUrl: resolvedBaseUrl,
        tmpDir: tmpDir,
        downloadedPdfsByFileId: downloadedPdfsByFileId,
        pdfMetaCacheByFileId: pdfMetaCacheByFileId,
        dryRun: dryRun,
      );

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
        vehicleRelinkResults: vehicleRelinkResults,
        capsuleIssues: capsuleIssues,
      );

      print(
        'Drive PDF reconnect workflow finished: reconnected=${summary.reconnectedCount}, migrated=$migratedToInvoicesCount, vehicleRelinked=${vehicleRelinkResults.length}, priceMismatches=${summary.priceMismatchCount}, priceUpdated=${summary.priceUpdatedCount}, failed=${summary.failedCount}.',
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

  /// PDF 価格の機械 OCR 検証のみを単独実行する。
  ///
  /// - [folderId]: 走査対象の Google Drive フォルダ ID。
  /// - [collectionId]: 注文コレクション ID（省略時は環境設定または `'orders'`）。
  /// - [invoicesCollectionId]: 請求書コレクション ID（省略時は環境設定または `'invoices'`）。
  /// - [tmpDirPath]: 一時ファイル保存先ディレクトリパス。
  /// - [dryRun]: `true` の場合は Firestore への更新を行わない。
  /// - [onPriceMismatch]: 価格不一致時の解決コールバック。
  /// 戻り値: 各請求書の価格検証結果 [PriceCheckItemResult] の一覧。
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

  /// 既存の請求書・注文に対して、対応する JPG (`Invoice_yyyy/mm/dd.jpg`) などを再紐付けする独立フローを実行する。
  ///
  /// - [folderId]: 走査対象の Google Drive フォルダ ID。
  /// - [collectionId]: 注文コレクション ID（省略時は環境設定または `'orders'`）。
  /// - [invoicesCollectionId]: 請求書コレクション ID（省略時は環境設定または `'invoices'`）。
  /// - [dryRun]: `true` の場合は Firestore への更新を行わずシミュレーションのみ実行する。
  /// 戻り値: 走査件数および各ドキュメントの再紐付け結果を含む [RelinkExistingOrdersSummary]。
  /// 例外: 致命的なエラーが発生した場合に通知後に元の例外を再スローする。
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

  /// 単一の孤立 PDF を解析し、既存請求書への再接続または新規請求書の作成を行う。
  ///
  /// - [pdfFileMeta]: 対象の Google Drive PDF ファイル情報。
  /// - [driveImages]: Google Drive 内のアクティブな画像ファイル一覧。
  /// - [ordersDocs]: メモリ上の注文ドキュメント一覧。
  /// - [invoicesDocs]: メモリ上の請求書ドキュメント一覧。
  /// - [rentacarReservationsByDate]: Gmail から構築した日付別レンタカー予約番号辞書。
  /// - [ordersCollectionId]: 注文コレクション ID。
  /// - [invoicesCollectionId]: 請求書コレクション ID。
  /// - [baseUrl]: 請求書詳細ページのベース URL。
  /// - [tmpDir]: ダウンロード PDF の保存先一時ディレクトリ。
  /// - [downloadedPdfsByFileId]: ダウンロード済みローカル PDF のキャッシュマップ。
  /// - [pdfMetaCacheByFileId]: 抽出済み [PdfRentalMetadata] のキャッシュマップ。
  /// - [dryRun]: `true` の場合は外部への書き込みを行わない。
  /// - [generateWatermarkImage]: 対応画像がない場合に透かし入り画像を生成するか。
  /// - [markAsLineSent]: 再接続した請求書を LINE 送信済みとしてマークするか。
  /// 戻り値: 単一 PDF の再接続結果 [ReconnectItemResult]。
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
    required Map<String, PdfRentalMetadata> pdfMetaCacheByFileId,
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

      final nameLooksInvoice = isLikelyInvoiceOrReceiptPdf(pdfFileMeta.name);
      MechanicalOcrResult? mechanicalCheck;
      try {
        mechanicalCheck = await _gateway.extractInvoiceMechanical(
          localPdf,
          enableTesseractFallback: nameLooksInvoice,
        );
      } catch (_) {}

      if (!isLikelyInvoiceOrReceiptPdf(
        pdfFileMeta.name,
        mechanical: mechanicalCheck,
      )) {
        print(
          'Skipping non-invoice Drive PDF: ${pdfFileMeta.name} (${pdfFileMeta.id})',
        );
        return ReconnectItemResult(
          pdfFile: pdfFileMeta,
          action: ReconnectAction.skippedNonInvoice,
        );
      }

      final pdfMeta = extractPdfRentalMetadata(mechanicalCheck?.rawText ?? '');
      pdfMetaCacheByFileId[pdfFileMeta.id] = pdfMeta;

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

      final matchingImage = findMatchingDriveImage(
        pdfFile: pdfFileMeta,
        driveImages: driveImages,
      );

      Future<String> resolvePdfUrl() => dryRun
          ? Future.value(pdfFileMeta.webViewLink)
          : _gateway.ensurePublicWebViewLink(pdfFileMeta.id);

      Future<String?> resolveMatchedImageUrl() async {
        if (matchingImage == null) return null;
        if (dryRun) return matchingImage.webViewLink;
        return await _gateway.ensurePublicWebViewLink(matchingImage.id);
      }

      // 1. まず invoices コレクション内の未紐付け請求書から接続先を探す
      final matchedInvoiceDoc = findMatchingOrderWithoutPdf(
        ordersDocs: invoicesDocs,
        invoice: invoice,
        reservationNumber: invoice.relatedOrderId,
        matchingImageId: matchingImage?.id,
        fileNameDate: fileNameDate,
      );

      if (matchedInvoiceDoc != null) {
        final pdfUrl = await resolvePdfUrl();
        final matchedImageUrl = await resolveMatchedImageUrl();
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
          if (pdfMeta.displayCarType.isNotEmpty)
            'carType': pdfMeta.displayCarType,
          if (pdfMeta.slipNo.isNotEmpty) 'slipNo': pdfMeta.slipNo,
          if (pdfMeta.departureDate.isNotEmpty)
            'departureDate': pdfMeta.departureDate,
          if (pdfMeta.returnDate.isNotEmpty) 'returnDate': pdfMeta.returnDate,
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

      // 1.5 同一 Slip No. の領収書が既に invoices に紐付いている場合は重複ドキュメントを作らずスキップ
      if (pdfMeta.slipNo.isNotEmpty) {
        final candidateDates = <String>{
          for (final raw in [
            invoice.invoiceDate,
            fileNameDate,
            pdfMeta.departureDate,
            pdfMeta.returnDate,
            pdfMeta.planToReturnDate,
          ])
            if (normalizeDateString(raw).isNotEmpty) normalizeDateString(raw),
        };
        final candidateAmount = invoice.totalAmount > 0
            ? invoice.totalAmount
            : (mechanicalCheck?.totalAmount ?? 0);
        final duplicateOfInvoice = await _findExistingInvoiceBySlipNo(
          slipNo: pdfMeta.slipNo,
          candidateDates: candidateDates,
          candidateAmount: candidateAmount,
          invoicesDocs: invoicesDocs,
          tmpDir: tmpDir,
          downloadedPdfsByFileId: downloadedPdfsByFileId,
          pdfMetaCacheByFileId: pdfMetaCacheByFileId,
        );
        if (duplicateOfInvoice != null) {
          final existingId = duplicateOfInvoice['id']?.toString().trim() ?? '';
          var existingImageUrl =
              duplicateOfInvoice['imageUrl']?.toString().trim() ?? '';
          if (existingImageUrl.isEmpty && matchingImage != null) {
            final attachImgUrl = await resolveMatchedImageUrl();
            if (attachImgUrl != null && attachImgUrl.isNotEmpty) {
              if (dryRun) {
                print(
                    '[DRY RUN] Would attach matching Drive image ${matchingImage.name} (${matchingImage.id}) -> $invoicesCollectionId/$existingId');
              } else {
                await _gateway.saveDocument(
                  collectionId: invoicesCollectionId,
                  docId: existingId,
                  data: {
                    'imageUrl': attachImgUrl,
                    'lastUpdated': DateTime.now().toUtc().toIso8601String(),
                  },
                );
                print(
                    'Attached matching Drive image ${matchingImage.name} (${matchingImage.id}) -> $invoicesCollectionId/$existingId');
              }
              duplicateOfInvoice['imageUrl'] = attachImgUrl;
              existingImageUrl = attachImgUrl;
            }
          }
          print(
              'Skipping duplicate-Slip Drive PDF: ${pdfFileMeta.name} (${pdfFileMeta.id}, slip=${pdfMeta.slipNo}) already linked to invoice $existingId');
          return ReconnectItemResult(
            pdfFile: pdfFileMeta,
            action: ReconnectAction.skippedDuplicateSlip,
            orderId: existingId.isNotEmpty ? existingId : null,
            pdfUrl: pdfFileMeta.webViewLink,
            imageUrl: existingImageUrl.isNotEmpty ? existingImageUrl : null,
            invoiceDate: invoice.invoiceDate,
            reservationNumber:
                duplicateOfInvoice['parentOrderId']?.toString().trim().isNotEmpty ==
                        true
                    ? duplicateOfInvoice['parentOrderId'].toString().trim()
                    : invoice.relatedOrderId,
            totalAmount: invoice.totalAmount,
          );
        }
      }

      final pdfUrl = await resolvePdfUrl();
      final matchedImageUrl = await resolveMatchedImageUrl();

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
      final isRentacar = _isRentacarCandidate(
        pdfFileMeta: pdfFileMeta,
        invoice: invoice,
        parentTruckId: parentTruckId ?? '',
      );
      final category = isRentacar ? 'rentacar' : 'related';

      if (dryRun) {
        print(
            '[DRY RUN] Would create new invoice $newInvoiceId in $invoicesCollectionId for PDF ${pdfFileMeta.name} (${pdfFileMeta.id})'
            '${parentTruckId != null ? ' linked to truck $parentTruckId' : ''}');
        final nowIso = DateTime.now().toUtc().toIso8601String();
        final reservationNumber = invoice.relatedOrderId.trim().isNotEmpty
            ? invoice.relatedOrderId.trim()
            : (parentTruckId ?? '');
        final normalizedBase = baseUrl.endsWith('/')
            ? baseUrl.substring(0, baseUrl.length - 1)
            : baseUrl;
        final simulatedInvoice = <String, dynamic>{
          'id': newInvoiceId,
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
          'date': invoice.invoiceDate.isNotEmpty
              ? invoice.invoiceDate
              : fileNameDate,
          'totalAmount': invoice.totalAmount,
          if (invoice.totalAmount > 0) 'price': invoice.totalAmount.toString(),
          'invoiceNumber': invoice.invoiceNumber,
          'objectName': invoice.clientName.isNotEmpty
              ? '${invoice.clientName} 請求書'
              : (pdfFileMeta.name.isNotEmpty ? pdfFileMeta.name : '請求書'),
          if (pdfMeta.displayCarType.isNotEmpty)
            'carType': pdfMeta.displayCarType,
          if (pdfMeta.slipNo.isNotEmpty) 'slipNo': pdfMeta.slipNo,
          if (pdfMeta.departureDate.isNotEmpty)
            'departureDate': pdfMeta.departureDate,
          if (pdfMeta.returnDate.isNotEmpty) 'returnDate': pdfMeta.returnDate,
          'pdfUrl': pdfUrl,
          if (matchedImageUrl != null && matchedImageUrl.isNotEmpty)
            'imageUrl': matchedImageUrl,
          if (normalizedBase.isNotEmpty)
            'url': '$normalizedBase/order/$newInvoiceId',
          'reconnectedFromDrive': true,
          'lastUpdated': nowIso,
        };
        invoicesDocs.add(simulatedInvoice);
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
        if (pdfMeta.displayCarType.isNotEmpty) 'carType': pdfMeta.displayCarType,
        if (pdfMeta.slipNo.isNotEmpty) 'slipNo': pdfMeta.slipNo,
        if (pdfMeta.departureDate.isNotEmpty)
          'departureDate': pdfMeta.departureDate,
        if (pdfMeta.returnDate.isNotEmpty) 'returnDate': pdfMeta.returnDate,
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

  /// 請求書 ID を親トラック注文の `relatedInvoiceIds` および `rentacarInvoiceId` に紐付ける。
  ///
  /// - [ordersDocs]: メモリ上の注文ドキュメント一覧。
  /// - [ordersCollectionId]: 注文コレクション ID。
  /// - [parentTruckId]: 紐付け先の親トラック注文 ID。
  /// - [invoiceId]: 紐付ける請求書ドキュメント ID。
  /// - [isRentacar]: レンタカー請求書として `rentacarInvoiceId` も更新するか。
  /// - [nowIso]: 更新日時の ISO 8601 文字列。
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

  /// 既存の対応画像 URL を解決し、未存在時は透かし付き JPG を生成・アップロードして URL を返す。
  ///
  /// - [localPdf]: ローカルにダウンロード済みの PDF ファイル。
  /// - [pdfFileMeta]: 対象の Google Drive PDF ファイル情報。
  /// - [shift]: 透かし生成に使用するシフト情報。
  /// - [invoice]: 処理対象の請求書カプセル。
  /// - [matchedImageUrl]: 既に Google Drive 上で見つかっている対応画像 URL。
  /// - [generateWatermarkImage]: 透かし画像生成を有効にするか。
  /// 戻り値: 解決またはアップロードされた画像 URL。生成できなかった場合は `null`。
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

  /// 請求日（当日または前日）に対応するシフト情報を取得し、見つからない場合はフォールバック値を返す。
  ///
  /// - [invoiceDate]: 請求日文字列（ISO 8601 形式など）。
  /// 戻り値: 該当日の [ShiftCapsule]。取得失敗時は `id: '404'` のフォールバック [ShiftCapsule]。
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

  /// 予約番号または日付（請求日・ファイル名日付）から親トラック注文 ID を特定する。
  ///
  /// - [ordersDocs]: 走査対象の注文ドキュメント一覧。
  /// - [reservationNumber]: 抽出または推測された予約番号。
  /// - [date]: 請求書から抽出された日付文字列。
  /// - [fileNameDate]: ファイル名から推測された日付文字列。
  /// 戻り値: 特定できた親トラック注文 ID。特定できない場合は `null`。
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

  /// 指定日付に一致するトラック注文がちょうど 1 件だけ存在する場合にその ID を返す。
  ///
  /// - [ordersDocs]: 走査対象の注文ドキュメント一覧。
  /// - [date]: 照合する日付文字列。
  /// 戻り値: 一意に一致したトラック注文 ID。0 件または複数件の場合は `null`。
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

  /// 任意の Firestore ドキュメント（入れ子の Map/List を含む）から Google Drive ファイル ID を抽出する。
  ///
  /// - [value]: 走査対象の任意の値（`String` / `List` / `Map` など）。
  /// 戻り値: 抽出された Google Drive ファイル ID の集合。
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

  /// Google Drive URL またはドキュメントリンクからファイル ID を抽出する。
  ///
  /// - [raw]: 対象の URL または文字列。
  /// 戻り値: 抽出されたファイル ID。該当パターンがない場合は `null`。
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

  /// 文字列（例: `2026/10/3 20:00`, `2026-10-03`）から `yyyy-MM-dd` を抽出・正規化する。
  ///
  /// - [raw]: 日付を含む生文字列。
  /// 戻り値: `yyyy-MM-dd` 形式に正規化された日付文字列。抽出できない場合は空文字。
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

  /// ファイル名のみから `yyyy-MM-dd` を抽出する。
  ///
  /// - [fileName]: 対象の PDF ファイル名。
  /// 戻り値: 正規化された `yyyy-MM-dd` 文字列。日付が含まれない場合は空文字。
  static String inferDateFromPdfFileName(String fileName) =>
      normalizeDateString(fileName);

  /// ファイル名や作成日時・更新日時から `yyyy-MM-dd` を推定する。
  ///
  /// - [pdf]: 対象の Google Drive PDF ファイル情報。
  /// 戻り値: 推定された `yyyy-MM-dd` 文字列。推定できない場合は空文字。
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

  /// Drive ファイル名（`Invoice_2025/12/6.pdf` のように `/` を含む場合あり）から拡張子のみを除去する。
  ///
  /// - [fileName]: 対象のファイル名。
  /// 戻り値: 拡張子を除去したファイル名文字列。
  static String stripExtension(String fileName) {
    return fileName.trim().replaceFirst(RegExp(r'\.[^./\\]+$'), '');
  }

  /// `Invoice_2025/12/6` と `Invoice_2025-12-06` 等を同一視するための正規化ベース名を返す。
  ///
  /// - [fileName]: 対象のファイル名。
  /// 戻り値: 小文字化および日付表記を `yyyy-MM-dd` に統一したベース名文字列。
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

  /// `Invoice_yyyy/mm/dd.pdf` に対応する `Invoice_yyyy/mm/dd.jpg` を Google Drive 画像一覧から探す。
  ///
  /// - [pdfFile]: 照合元の PDF ファイル情報。
  /// - [driveImages]: 検索対象の Google Drive 画像ファイル一覧。
  /// 戻り値: 最も一致度の高い画像 [DrivePdfFile]。見つからない場合は `null`。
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

  /// ファイル名や既知の注文 ID から予約番号を推定する。
  ///
  /// - [pdf]: 対象の Google Drive PDF ファイル情報。
  /// - [knownOrderIds]: 既存の注文・請求書 ID 一覧。
  /// 戻り値: 推定された予約番号。該当しない場合は空文字。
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

  /// ドキュメントが指定された予約番号と一致するかを判定する。
  ///
  /// - [doc]: 判定対象の Firestore ドキュメント。
  /// - [reservationNumber]: 照合する予約番号。
  /// 戻り値: いずれかの関連 ID フィールドが一致する場合は `true`。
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

  /// `pdfUrl` が未設定の既存ドキュメントから最も適切な接続先を探す。
  ///
  /// - [ordersDocs]: 検索対象のドキュメント一覧。
  /// - [invoice]: 解析済みの請求書カプセル。
  /// - [reservationNumber]: 優先照合する予約番号（省略時は [invoice.relatedOrderId] を使用）。
  /// - [matchingImageId]: 対応する Google Drive 画像のファイル ID。
  /// - [fileNameDate]: ファイル名から推測した日付文字列。
  /// 戻り値: 最適な接続先ドキュメント。見つからない場合は `null`。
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

  /// 任意の値を正の整数としてパースする。
  ///
  /// - [raw]: パース対象の値（`int` / `num` / `String` など）。
  /// 戻り値: 正の整数値。パース不可または 0 以下の場合は `null`。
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

  /// トラック注文ドキュメントに旧形式の埋め込み領収書フィールドが残っているかを判定する。
  ///
  /// - [truckDoc]: 判定対象のトラック注文ドキュメント。
  /// 戻り値: 埋め込み領収書フィールドのいずれかに有効な値がある場合は `true`。
  static bool _hasLegacyEmbeddedReceipt(Map<String, dynamic> truckDoc) {
    for (final key in _legacyEmbeddedReceiptFields) {
      final val = truckDoc[key];
      if (val == null) continue;
      if (val is num && val > 0) return true;
      if (val.toString().trim().isNotEmpty) return true;
    }
    return false;
  }

  /// 請求書ドキュメントがレンタカー関連の請求書・領収書であるかを判定する。
  ///
  /// - [doc]: 判定対象の請求書ドキュメント。
  /// - [pdfById]: Google Drive ファイル ID から [DrivePdfFile] へのマップ。
  /// 戻り値: レンタカー関連と判定される場合は `true`。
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

  /// PDF メタデータや請求書情報からレンタカー請求書候補であるかを判定する。
  ///
  /// - [doc]: 既存の請求書ドキュメント（任意）。
  /// - [pdfFileMeta]: 対象の Google Drive PDF ファイル情報。
  /// - [invoice]: 抽出された請求書カプセル。
  /// - [parentTruckId]: 紐付け先の親トラック注文 ID。
  /// 戻り値: レンタカー請求書候補と判定される場合は `true`。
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

  /// 全角英数字・記号および全角スペースを半角 ASCII 文字へ正規化する。
  ///
  /// - [input]: 正規化対象の文字列。
  /// 戻り値: 半角 ASCII へ正規化された文字列。
  static String _toAsciiNormalized(String input) {
    final buf = StringBuffer();
    for (final rune in input.runes) {
      if (rune >= 0xFF01 && rune <= 0xFF5E) {
        buf.writeCharCode(rune - 0xFEE0);
      } else if (rune == 0x3000) {
        buf.write(' ');
      } else {
        buf.writeCharCode(rune);
      }
    }
    return buf.toString();
  }

  /// PDF テキスト（ニッポンレンタカー PR03 / HP03 / SR03 等）から貸渡日時・返却日時・Slip No・車種情報を抽出する。
  ///
  /// - [rawText]: PDF から抽出された生テキスト。
  /// 戻り値: 抽出結果を格納した [PdfRentalMetadata]。
  static PdfRentalMetadata extractPdfRentalMetadata(String rawText) {
    if (rawText.trim().isEmpty) return const PdfRentalMetadata();
    final normalizedText = rawText.replaceAll('\r\n', '\n');
    final lines = normalizedText.split('\n');

    String slipNo = '';
    final slipPattern = RegExp(
      r'(?:R_NO|Slip\s*No\.?)\s*(?:/\s*Slip\s*No\.?)?\s*[:：]\s*([A-Za-z0-9\-]+)',
      caseSensitive: false,
    );

    String departureDate = '';
    String departureTime = '';
    String returnDate = '';
    String planToReturnDate = '';
    String carModelRaw = '';
    String carClassFromClassType = '';
    String carClassFromReserved = '';

    ({String date, String time}) parseDateTimeFromLine(String line) {
      final ascii = _toAsciiNormalized(line);
      final dtMatch = RegExp(
        r'(\d{4})[/\-.](\d{1,2})[/\-.](\d{1,2})(?:\s+(\d{1,2}:\d{2}))?',
      ).firstMatch(ascii);
      if (dtMatch == null) return (date: '', time: '');
      final y = dtMatch.group(1)!;
      final m = dtMatch.group(2)!.padLeft(2, '0');
      final d = dtMatch.group(3)!.padLeft(2, '0');
      final dateStr = normalizeDateString('$y-$m-$d');
      var timeStr = dtMatch.group(4) ?? '';
      if (timeStr.isNotEmpty) {
        final parts = timeStr.split(':');
        timeStr = '${parts[0].padLeft(2, '0')}:${parts[1]}';
      }
      return (date: dateStr, time: timeStr);
    }

    String cleanSegment(String s) {
      return _toAsciiNormalized(s).replaceAll(RegExp(r'\s+'), ' ').trim();
    }

    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      final asciiLine = _toAsciiNormalized(line);

      if (slipNo.isEmpty) {
        final slipMatch = slipPattern.firstMatch(asciiLine);
        if (slipMatch != null) {
          slipNo = slipMatch.group(1)!.trim().toUpperCase();
        }
      }

      if (departureDate.isEmpty &&
          (asciiLine.contains('出発日') ||
              asciiLine.contains('Pick up date') ||
              asciiLine.contains('出発日時'))) {
        final parsed = parseDateTimeFromLine(asciiLine);
        if (parsed.date.isNotEmpty) {
          departureDate = parsed.date;
          departureTime = parsed.time;
        }
      }

      if (planToReturnDate.isEmpty &&
          (asciiLine.contains('帰着予定') ||
              asciiLine.contains('Plan to return'))) {
        final parsed = parseDateTimeFromLine(asciiLine);
        if (parsed.date.isNotEmpty) {
          planToReturnDate = parsed.date;
        }
      }

      if (returnDate.isEmpty &&
          (asciiLine.contains('帰着日') ||
              asciiLine.contains('Return date') ||
              asciiLine.contains('返却日'))) {
        final parsed = parseDateTimeFromLine(asciiLine);
        if (parsed.date.isNotEmpty) {
          returnDate = parsed.date;
        }
      }

      // 旧フォーマット (SR03): クラス･車種 / Car class model REV (RE ) ｴﾙﾌ
      if (carModelRaw.isEmpty &&
          (asciiLine.contains('クラス･車種') ||
              asciiLine.contains('ｸﾗｽ･車種') ||
              asciiLine.toLowerCase().contains('car class model'))) {
        final m = RegExp(
          r'(?:Car\s*class\s*model|クラス･車種|ｸﾗｽ･車種)\s*(.+)$',
          caseSensitive: false,
        ).firstMatch(asciiLine);
        if (m != null) {
          carModelRaw = cleanSegment(m.group(1)!);
        }
      } else if (carModelRaw.isEmpty &&
          (asciiLine.contains('Car Model') ||
              asciiLine.contains('車種 /') ||
              asciiLine.contains('車種/'))) {
        final m = RegExp(
          r'(?:Car\s*Model|車種)\s*(.+)$',
          caseSensitive: false,
        ).firstMatch(asciiLine);
        if (m != null) {
          final tail = m.group(1)!.split(RegExp(r'\s{4,}'))[0];
          carModelRaw = cleanSegment(tail);
        }
      }

      // PR03 / HP03: 予約ｸﾗｽ･ﾀｲﾌﾟ / Reserved class・type の次行左列
      if (carClassFromReserved.isEmpty &&
          (asciiLine.contains('予約ｸﾗｽ･ﾀｲﾌﾟ') ||
              asciiLine.contains('予約クラス') ||
              asciiLine.contains('Reserved class'))) {
        for (var j = i + 1; j < lines.length && j <= i + 2; j++) {
          final nextRaw = lines[j];
          if (nextRaw.trim().isEmpty) continue;
          final chunks = _toAsciiNormalized(nextRaw)
              .trim()
              .split(RegExp(r'\s{3,}'))
              .map((c) => c.trim())
              .where((c) =>
                  c.isNotEmpty &&
                  !c.startsWith('出発時') &&
                  !c.startsWith('Settlement'))
              .toList();
          if (chunks.isNotEmpty) {
            carClassFromReserved = cleanSegment(chunks.first);
          }
          break;
        }
      }

      // PR03 / HP03: ｸﾗｽ･ﾀｲﾌﾟ / Class･type の次行右列
      if (carClassFromClassType.isEmpty &&
          !asciiLine.contains('予約') &&
          !asciiLine.contains('Reserved') &&
          (asciiLine.contains('ｸﾗｽ･ﾀｲﾌﾟ') ||
              asciiLine.contains('クラスタ') ||
              asciiLine.contains('Class･type'))) {
        for (var j = i + 1; j < lines.length && j <= i + 2; j++) {
          final nextRaw = lines[j];
          if (nextRaw.trim().isEmpty) continue;
          final chunks = _toAsciiNormalized(nextRaw)
              .trim()
              .split(RegExp(r'\s{3,}'))
              .map((c) => c.trim())
              .where((c) =>
                  c.isNotEmpty &&
                  !c.contains('営業所') &&
                  !c.contains('Office'))
              .toList();
          if (chunks.isNotEmpty) {
            carClassFromClassType = cleanSegment(chunks.last);
          }
          break;
        }
      }
    }

    final carClassRaw = carClassFromClassType.isNotEmpty
        ? carClassFromClassType
        : carClassFromReserved;

    String classCode = '';
    for (final candidate in [carClassRaw, carModelRaw]) {
      if (candidate.isEmpty) continue;
      final codeMatch =
          RegExp(r'\(\s*([A-Za-z]{2,3})\s*\)').firstMatch(candidate);
      if (codeMatch != null) {
        classCode = codeMatch.group(1)!.toUpperCase();
        break;
      }
      final leadMatch =
          RegExp(r'^([A-Z]{2,3})\b').firstMatch(candidate.trim().toUpperCase());
      if (leadMatch != null) {
        classCode = leadMatch.group(1)!;
        break;
      }
    }

    return PdfRentalMetadata(
      departureDate: departureDate,
      departureTime: departureTime,
      returnDate: returnDate,
      planToReturnDate: planToReturnDate,
      slipNo: slipNo,
      carClassRaw: carClassRaw,
      carModelRaw: carModelRaw,
      classCode: classCode,
    );
  }

  /// 車種文字列を正規化カテゴリ（`flat_1t` / `alum_2t_long` / `alum_2t` / `van` / `compact_minivan` / `standard`）に変換する。
  ///
  /// - [raw]: 車種またはクラスコードを含む生文字列。
  /// 戻り値: 正規化カテゴリ文字列。判定不能な場合は `null`。
  static String? normalizeCarTypeCanonical(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;

    final ascii = _toAsciiNormalized(trimmed)
        .replaceAll('（', '(')
        .replaceAll('）', ')')
        .replaceAll(RegExp(r'\s+'), '')
        .toLowerCase();

    if (ascii.isEmpty || ascii == '不明' || ascii == 'null') return null;

    // 1. 最優先: アルミトラック（2tロング） vs （2t）/ 平トラック（1t） vs コンパクトミニバン vs バン
    if (ascii.contains('2tロング') || ascii.contains('2tﾛﾝｸﾞ')) {
      return 'alum_2t_long';
    }
    if (ascii.contains('アルミトラック(2t)') ||
        ascii.contains('ｱﾙﾐﾄﾗｯｸ(2t)') ||
        (ascii.contains('アルミ') && ascii.contains('2t'))) {
      return 'alum_2t';
    }
    if (ascii.contains('平トラック') ||
        ascii.contains('1t') ||
        ascii.contains('ﾎﾞﾝｺﾞt') ||
        ascii.contains('ボンゴt')) {
      return 'flat_1t';
    }
    if (ascii.contains('コンパクトミニバン') ||
        ascii.contains('ｺﾝﾊﾟｸﾄﾐﾆﾊﾞﾝ') ||
        ascii.contains('ミニバン') ||
        ascii.contains('ﾐﾆﾊﾞﾝ')) {
      return 'compact_minivan';
    }
    if (ascii.contains('スタンダード') || ascii.contains('ｽﾀﾝﾀﾞｰﾄﾞ')) {
      return 'standard';
    }
    if (ascii.contains('バン') ||
        ascii.contains('ﾊﾞﾝ') ||
        ascii.contains('ﾊｲｴ-ｽ') ||
        ascii.contains('ハイエース')) {
      return 'van';
    }

    // 2. ニッポンレンタカー クラスコードによる判定
    final codeTokens = <String>{
      for (final m in RegExp(r'\(([a-z]{2,3})\)').allMatches(ascii)) m.group(1)!,
      if (RegExp(r'^[a-z]{2,3}$').hasMatch(ascii)) ascii,
      for (final m in RegExp(r'^([a-z]{2,3})\b').allMatches(ascii)) m.group(1)!,
    };
    for (final code in codeTokens) {
      switch (code) {
        case 'tb':
        case 'tbv':
          return 'flat_1t';
        case 'rb':
        case 'rbv':
          return 'alum_2t_long';
        case 're':
        case 'rev':
          return 'alum_2t';
        case 'db':
        case 'dbv':
          return 'van';
        case 'ma':
        case 'wa':
          return 'compact_minivan';
        case 'ss':
        case 'sa':
          return 'standard';
      }
    }

    return null;
  }

  /// [PdfRentalMetadata] のクラス・コード・車種から正規化車種カテゴリを解決する。
  ///
  /// - [meta]: 対象のレンタカー PDF メタデータ。
  /// 戻り値: 正規化カテゴリ文字列。判定不能な場合は `null`。
  static String? resolvePdfCanonicalCarType(PdfRentalMetadata meta) {
    return normalizeCarTypeCanonical(meta.carClassRaw) ??
        normalizeCarTypeCanonical(meta.classCode) ??
        normalizeCarTypeCanonical(meta.carModelRaw);
  }

  /// トラック予約側の車種と PDF メタデータの車種が互換性を持つかを判定する。
  ///
  /// - [truckCarType]: トラック予約ドキュメント上の車種文字列。
  /// - [pdfMeta]: PDF から抽出した [PdfRentalMetadata]。
  /// 戻り値: 車種が一致または互換性があると判定される場合は `true`。
  static bool carTypesCompatible(String truckCarType, PdfRentalMetadata pdfMeta) {
    final truckCanon = normalizeCarTypeCanonical(truckCarType);
    final pdfCanon = resolvePdfCanonicalCarType(pdfMeta);
    if (truckCanon != null && pdfCanon != null) {
      return truckCanon == pdfCanon;
    }
    final cleanTruck = _toAsciiNormalized(truckCarType)
        .replaceAll('(指定なし)', '')
        .replaceAll('(禁煙車)', '')
        .replaceAll(RegExp(r'\s+'), '')
        .toLowerCase();
    final cleanPdf = _toAsciiNormalized(pdfMeta.displayCarType)
        .replaceAll(RegExp(r'\([A-Za-z]{2,3}\)'), '')
        .replaceAll(RegExp(r'\s+'), '')
        .toLowerCase();
    if (cleanTruck.isEmpty || cleanPdf.isEmpty) {
      return true;
    }
    return cleanTruck == cleanPdf ||
        cleanTruck.contains(cleanPdf) ||
        cleanPdf.contains(cleanTruck);
  }

  /// Google Drive の孤立 PDF が請求書・領収書らしいかを判定する（設計図やマニュアルを誤登録しないため）。
  ///
  /// - [fileName]: 対象の PDF ファイル名。
  /// - [mechanical]: 機械 OCR の解析結果（任意）。
  /// 戻り値: 請求書・領収書と判定される場合は `true`。
  static bool isLikelyInvoiceOrReceiptPdf(
    String fileName, {
    MechanicalOcrResult? mechanical,
  }) {
    final lowerName = fileName.trim().toLowerCase();
    const nameKeywords = [
      'invoice',
      'receipt',
      '領収',
      '請求',
      '明細',
      'ニッポンレンタカー',
      'eneos',
      'etc',
      '高速',
      '給油',
    ];
    if (nameKeywords.any(lowerName.contains)) {
      return true;
    }
    if (mechanical != null) {
      if (mechanical.invoice.totalAmount > 0) {
        return true;
      }
      final raw = mechanical.rawText;
      final lowerRaw = raw.toLowerCase();
      const textKeywords = [
        '領収書',
        '請求書',
        'ご利用明細書',
        'ご利用明細',
        'ニッポンレンタカー',
        'お支払い総合計',
        'お支払総合計',
        'お支払い合計',
        'ご請求金額',
        '御請求金額',
        '領収金額',
        '精算額',
        '合計金額',
        '税込金額',
      ];
      if (textKeywords.any(raw.contains) ||
          lowerRaw.contains('rental statement')) {
        return true;
      }
    }
    return false;
  }

  /// ドキュメントマップを浅く複製し、`relatedInvoiceIds` リストも独立コピーする。
  ///
  /// - [src]: 複製元のドキュメントマップ。
  /// 戻り値: 複製されたドキュメントマップ。
  static Map<String, dynamic> _cloneDocMap(Map<String, dynamic> src) {
    final copy = Map<String, dynamic>.from(src);
    if (src['relatedInvoiceIds'] is List) {
      copy['relatedInvoiceIds'] = List<dynamic>.from(src['relatedInvoiceIds']);
    }
    return copy;
  }

  /// `orders` 内に存在する `capsuleType=invoice` や埋め込み領収書フィールドをすべて `invoices` コレクションへ移行する。
  ///
  /// - [ordersDocs]: 走査対象の注文ドキュメント一覧。
  /// - [invoicesDocs]: 既存の請求書ドキュメント一覧。
  /// - [matchedPaymentDocs]: 紐付け先コレクション更新対象の照合済み決済ドキュメント一覧。
  /// - [drivePdfs]: Google Drive 上の PDF ファイル一覧。
  /// - [ordersCollectionId]: 注文コレクション ID。
  /// - [invoicesCollectionId]: 請求書コレクション ID。
  /// - [baseUrl]: 請求書詳細ページのベース URL。
  /// - [dryRun]: `true` の場合は Firestore を変更せずメモリ上のコピーのみでシミュレーションする。
  /// 戻り値: 移行結果リストおよび作業用 `orders` / `invoices` ドキュメント一覧のレコード。
  Future<
      ({
        List<MigratedInvoiceResult> results,
        List<Map<String, dynamic>> workingOrdersDocs,
        List<Map<String, dynamic>> workingInvoicesDocs,
      })> _migrateOrdersReceiptsToInvoices({
    required List<Map<String, dynamic>> ordersDocs,
    required List<Map<String, dynamic>> invoicesDocs,
    List<Map<String, dynamic>> matchedPaymentDocs = const [],
    required List<DrivePdfFile> drivePdfs,
    required String ordersCollectionId,
    required String invoicesCollectionId,
    required String baseUrl,
    required bool dryRun,
  }) async {
    final workingOrdersDocs =
        dryRun ? ordersDocs.map(_cloneDocMap).toList() : ordersDocs;
    final workingInvoicesDocs =
        dryRun ? invoicesDocs.map(_cloneDocMap).toList() : invoicesDocs;

    final pdfById = {for (final pdf in drivePdfs) pdf.id: pdf};
    final orderDocById = {
      for (final doc in workingOrdersDocs)
        if ((doc['id']?.toString().trim() ?? '').isNotEmpty)
          doc['id'].toString().trim(): doc,
    };
    final invoiceDocById = {
      for (final doc in workingInvoicesDocs)
        if ((doc['id']?.toString().trim() ?? '').isNotEmpty)
          doc['id'].toString().trim(): doc,
    };

    // トラック予約からの逆引きマップ（parentOrderId 欠損時の再紐付けに使用）
    final truckIdByRelatedInvoiceId = <String, String>{};
    final truckIdsByDriveId = <String, Set<String>>{};
    final truckIdsByDate = <String, Set<String>>{};
    bool isTruckDoc(Map<String, dynamic> doc) =>
        (doc['capsuleType']?.toString().trim() ?? 'truck') != 'invoice';

    for (final doc in workingOrdersDocs) {
      if (!isTruckDoc(doc)) continue;
      final truckId = doc['id']?.toString().trim() ?? '';
      if (truckId.isEmpty) continue;

      final rentacarInvId = doc['rentacarInvoiceId']?.toString().trim() ?? '';
      if (rentacarInvId.isNotEmpty) {
        truckIdByRelatedInvoiceId[rentacarInvId] = truckId;
      }
      final relList = (doc['relatedInvoiceIds'] as List<dynamic>?) ?? const [];
      for (final item in relList) {
        final invId = item.toString().trim();
        if (invId.isNotEmpty) {
          truckIdByRelatedInvoiceId.putIfAbsent(invId, () => truckId);
        }
      }

      for (final driveId in extractDriveFileIdsFromValue({
        'pdfUrl': doc['pdfUrl'],
        'imageUrl': doc['imageUrl'],
        'receiptUrl': doc['receiptUrl'],
      })) {
        truckIdsByDriveId.putIfAbsent(driveId, () => <String>{}).add(truckId);
      }

      // PDF/領収書がまだ付いていないトラックのみ日付逆引き候補に入れる
      final truckAlreadyHasReceipt = rentacarInvId.isNotEmpty ||
          _hasLegacyEmbeddedReceipt(doc);
      if (!truckAlreadyHasReceipt) {
        for (final dateField in const ['date', 'departureDate', 'returnDate']) {
          final normalized =
              normalizeDateString(doc[dateField]?.toString() ?? '');
          if (normalized.isNotEmpty) {
            truckIdsByDate.putIfAbsent(normalized, () => <String>{}).add(truckId);
          }
        }
      }
    }

    final normalizedBaseUrl = baseUrl.trim().replaceFirst(RegExp(r'/+$'), '');
    final migratedResults = <MigratedInvoiceResult>[];
    final migratedOrderIdsToRemove = <String>{};
    final nowIso = DateTime.now().toUtc().toIso8601String();

    // Case A: orders に置かれている capsuleType=invoice を invoices コレクションへ移動
    for (final doc in List<Map<String, dynamic>>.from(workingOrdersDocs)) {
      final docId = doc['id']?.toString().trim() ?? '';
      if (docId.isEmpty) continue;
      final type = doc['capsuleType']?.toString().trim() ?? 'truck';
      if (type != 'invoice') continue;

      final isRentacar = _isRentacarInvoiceDoc(doc, pdfById);
      final category = isRentacar ? 'rentacar' : 'related';

      String resolveParentId() {
        final explicitParent = doc['parentOrderId']?.toString().trim() ?? '';
        if (explicitParent.isNotEmpty) return explicitParent;
        final related = doc['relatedOrderId']?.toString().trim() ?? '';
        if (related.isNotEmpty) return related;
        final resNo = doc['reservationNumber']?.toString().trim() ?? '';
        if (resNo.isNotEmpty) {
          final target = orderDocById[resNo];
          if (target != null && isTruckDoc(target)) return resNo;
        }
        final reverseMatch = truckIdByRelatedInvoiceId[docId] ?? '';
        if (reverseMatch.isNotEmpty) return reverseMatch;
        if (isRentacar) {
          final invDriveIds = extractDriveFileIdsFromValue({
            'pdfUrl': doc['pdfUrl'],
            'imageUrl': doc['imageUrl'],
            'receiptUrl': doc['receiptUrl'],
          });
          final driveMatchedTrucks = <String>{};
          for (final dId in invDriveIds) {
            driveMatchedTrucks.addAll(truckIdsByDriveId[dId] ?? const {});
          }
          if (driveMatchedTrucks.length == 1) {
            return driveMatchedTrucks.first;
          }
          for (final field in const ['date', 'invoiceDate', 'receiptDate']) {
            final normalized =
                normalizeDateString(doc[field]?.toString() ?? '');
            if (normalized.isEmpty) continue;
            final matched = truckIdsByDate[normalized] ?? const <String>{};
            if (matched.length == 1) {
              return matched.first;
            }
          }
        }
        return '';
      }

      final parentId = resolveParentId();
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
      final currentUrl = migratedData['url']?.toString().trim() ?? '';
      if (normalizedBaseUrl.isNotEmpty &&
          (currentUrl.isEmpty || !currentUrl.endsWith('/order/$docId'))) {
        migratedData['url'] = '$normalizedBaseUrl/order/$docId';
      }

      final matchingPaymentsToRelink = matchedPaymentDocs.where((pm) {
        final pmOrderId = pm['orderId']?.toString().trim() ?? '';
        final pmCol = pm['orderCollection']?.toString().trim() ?? '';
        final pmId = pm['id']?.toString().trim() ?? '';
        return pmOrderId == docId &&
            pmId.isNotEmpty &&
            pmCol != invoicesCollectionId;
      }).toList();

      if (dryRun) {
        print(
            '[DRY RUN] Would move invoice $docId from $ordersCollectionId -> $invoicesCollectionId (category=$category, parent=$parentId)');
        for (final pm in matchingPaymentsToRelink) {
          print(
              '[DRY RUN] Would re-link payment/matched/records/${pm['id']} orderCollection -> $invoicesCollectionId');
        }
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
        for (final pm in matchingPaymentsToRelink) {
          final pmId = pm['id']!.toString().trim();
          await _gateway.saveDocument(
            collectionId: 'payment/matched/records',
            docId: pmId,
            data: {
              'orderCollection': invoicesCollectionId,
              'lastUpdated': nowIso,
            },
          );
          pm['orderCollection'] = invoicesCollectionId;
          pm['lastUpdated'] = nowIso;
        }
        print(
            'Moved invoice $docId from $ordersCollectionId -> $invoicesCollectionId (category=$category, parent=$parentId)');
      }

      final existingInv = invoiceDocById[docId];
      if (existingInv != null) {
        existingInv.addAll(migratedData);
      } else {
        workingInvoicesDocs.add(migratedData);
        invoiceDocById[docId] = migratedData;
      }
      if (parentId.isNotEmpty && orderDocById.containsKey(parentId)) {
        final parentDoc = orderDocById[parentId]!;
        final rel = (parentDoc['relatedInvoiceIds'] as List<dynamic>?)
                ?.map((e) => e.toString().trim())
                .where((e) => e.isNotEmpty)
                .toList() ??
            <String>[];
        if (!rel.contains(docId)) rel.add(docId);
        if (!dryRun) {
          await _linkInvoiceToParentTruck(
            ordersDocs: workingOrdersDocs,
            ordersCollectionId: ordersCollectionId,
            parentTruckId: parentId,
            invoiceId: docId,
            isRentacar: isRentacar,
            nowIso: nowIso,
          );
        } else {
          parentDoc['relatedInvoiceIds'] = rel;
          if (isRentacar) parentDoc['rentacarInvoiceId'] = docId;
        }
      }
      migratedOrderIdsToRemove.add(docId);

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

    if (migratedOrderIdsToRemove.isNotEmpty) {
      workingOrdersDocs.removeWhere(
        (d) => migratedOrderIdsToRemove.contains(d['id']?.toString().trim()),
      );
    }

    // Case B: truck 予約 (capsuleType != 'invoice') に埋め込まれている領収書・PDF フィールドを invoices へ抽出
    for (final truckDoc in List<Map<String, dynamic>>.from(workingOrdersDocs)) {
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
      for (final inv in workingInvoicesDocs) {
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
        final existingUrl = existingTargetInv['url']?.toString().trim() ?? '';
        final mergedInvData = <String, dynamic>{
          'invoiceCategory': 'rentacar',
          'parentOrderId': truckId,
          'relatedOrderId': truckId,
          'reservationNumber': truckId,
          if (normalizedBaseUrl.isNotEmpty &&
              (existingUrl.isEmpty ||
                  !existingUrl.endsWith('/order/$targetInvId')))
            'url': '$normalizedBaseUrl/order/$targetInvId',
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

        final truckCleanData = <String, dynamic>{
          'relatedInvoiceIds': existingRelated,
          'rentacarInvoiceId': targetInvId,
          'lastUpdated': nowIso,
        };
        if (dryRun) {
          print(
              '[DRY RUN] Would merge embedded receipt from truck $truckId into invoice $targetInvId and clean truck receipt fields');
        } else {
          await _gateway.saveDocument(
            collectionId: invoicesCollectionId,
            docId: targetInvId,
            data: mergedInvData,
          );
          await _gateway.saveDocument(
            collectionId: ordersCollectionId,
            docId: truckId,
            data: truckCleanData,
            fieldsToDelete: _legacyEmbeddedReceiptFields,
          );
          print(
              'Merged embedded receipt from truck $truckId into invoice $targetInvId and cleaned truck fields');
        }
        existingTargetInv.addAll(mergedInvData);
        for (final f in _legacyEmbeddedReceiptFields) {
          truckDoc.remove(f);
        }
        truckDoc.addAll(truckCleanData);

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
          'url': normalizedBaseUrl.isNotEmpty
              ? '$normalizedBaseUrl/order/$newInvoiceId'
              : '',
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

        final truckCleanData = <String, dynamic>{
          'relatedInvoiceIds': existingRelated,
          'rentacarInvoiceId': newInvoiceId,
          'lastUpdated': nowIso,
        };
        if (dryRun) {
          print(
              '[DRY RUN] Would extract embedded receipt from truck $truckId -> new invoice $newInvoiceId in $invoicesCollectionId');
        } else {
          await _gateway.saveDocument(
            collectionId: invoicesCollectionId,
            docId: newInvoiceId,
            data: newInvoiceData,
          );
          await _gateway.saveDocument(
            collectionId: ordersCollectionId,
            docId: truckId,
            data: truckCleanData,
            fieldsToDelete: _legacyEmbeddedReceiptFields,
          );
          print(
              'Extracted embedded receipt from truck $truckId -> new invoice $newInvoiceId in $invoicesCollectionId');
        }
        workingInvoicesDocs.add(newInvoiceData);
        invoiceDocById[newInvoiceId] = newInvoiceData;
        for (final f in _legacyEmbeddedReceiptFields) {
          truckDoc.remove(f);
        }
        truckDoc.addAll(truckCleanData);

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

    return (
      results: migratedResults,
      workingOrdersDocs: workingOrdersDocs,
      workingInvoicesDocs: workingInvoicesDocs,
    );
  }

  /// 指定された Slip No. と一致する既存請求書ドキュメントを検索する。
  ///
  /// - [slipNo]: 検索対象の伝票番号（Slip No.）。
  /// - [candidateDates]: 絞り込みに使用する候補日付集合。
  /// - [candidateAmount]: 絞り込みに使用する候補金額。
  /// - [invoicesDocs]: 検索対象の請求書ドキュメント一覧。
  /// - [tmpDir]: PDF ダウンロード用一時ディレクトリ。
  /// - [downloadedPdfsByFileId]: ダウンロード済み PDF ファイルのキャッシュマップ。
  /// - [pdfMetaCacheByFileId]: 抽出済み [PdfRentalMetadata] のキャッシュマップ。
  /// 戻り値: 一致した既存請求書ドキュメント。見つからない場合は `null`。
  Future<Map<String, dynamic>?> _findExistingInvoiceBySlipNo({
    required String slipNo,
    required Set<String> candidateDates,
    required int candidateAmount,
    required List<Map<String, dynamic>> invoicesDocs,
    required Directory tmpDir,
    required Map<String, File> downloadedPdfsByFileId,
    required Map<String, PdfRentalMetadata> pdfMetaCacheByFileId,
  }) async {
    final targetSlip = slipNo.trim().toUpperCase();
    if (targetSlip.isEmpty) return null;

    // Pass 1: 保存済み slipNo フィールドでの直接一致
    for (final doc in invoicesDocs) {
      final docSlip = doc['slipNo']?.toString().trim().toUpperCase() ?? '';
      if (docSlip.isNotEmpty && docSlip == targetSlip) {
        return doc;
      }
    }

    // Pass 2: 日付または金額が一致する既存 invoice の PDF メタ情報をキャッシュ経由で確認
    for (final doc in invoicesDocs) {
      final pdfUrl = doc['pdfUrl']?.toString().trim() ?? '';
      final pdfFileId = extractDriveFileId(pdfUrl);
      if (pdfFileId == null || pdfFileId.isEmpty) continue;

      final docDates = <String>{
        for (final field in const [
          'date',
          'invoiceDate',
          'departureDate',
          'returnDate',
        ])
          if (normalizeDateString(doc[field]?.toString() ?? '').isNotEmpty)
            normalizeDateString(doc[field]?.toString() ?? ''),
      };
      final docAmount = (doc['totalAmount'] is int)
          ? doc['totalAmount'] as int
          : (_parsePositiveInt(doc['price']?.toString() ?? '') ?? 0);

      final dateMatches = candidateDates.isEmpty ||
          docDates.any((d) => candidateDates.contains(d));
      final amountMatches = candidateAmount > 0 && docAmount == candidateAmount;
      if (!dateMatches && !amountMatches) continue;

      var meta = pdfMetaCacheByFileId[pdfFileId];
      if (meta == null) {
        try {
          var localPdf = downloadedPdfsByFileId[pdfFileId];
          if (localPdf == null || !await localPdf.exists()) {
            localPdf = File(path.join(tmpDir.path, '$pdfFileId.pdf'));
            await _gateway.downloadPdf(
              fileId: pdfFileId,
              destination: localPdf,
            );
            downloadedPdfsByFileId[pdfFileId] = localPdf;
          }
          final mechanical = await _gateway.extractInvoiceMechanical(
            localPdf,
            enableTesseractFallback: false,
          );
          meta = extractPdfRentalMetadata(mechanical.rawText);
          pdfMetaCacheByFileId[pdfFileId] = meta;
        } catch (_) {
          continue;
        }
      }
      if (meta.slipNo.trim().toUpperCase() == targetSlip) {
        return doc;
      }
    }
    return null;
  }

  /// PDF の車種（車の型・クラス）・貸渡開始日/返却日・Slip No を用いて `rentacar` 請求書とトラック予約を再紐付けする。
  ///
  /// - [ordersDocs]: メモリ上の注文ドキュメント一覧。
  /// - [invoicesDocs]: メモリ上の請求書ドキュメント一覧。
  /// - [drivePdfs]: Google Drive 上のアクティブな PDF 一覧。
  /// - [driveImages]: Google Drive 上のアクティブな画像一覧。
  /// - [ordersCollectionId]: 注文コレクション ID。
  /// - [invoicesCollectionId]: 請求書コレクション ID。
  /// - [baseUrl]: 請求書詳細ページのベース URL。
  /// - [tmpDir]: PDF ダウンロード用一時ディレクトリ。
  /// - [downloadedPdfsByFileId]: ダウンロード済み PDF ファイルのキャッシュマップ。
  /// - [pdfMetaCacheByFileId]: 抽出済み [PdfRentalMetadata] のキャッシュマップ。
  /// - [dryRun]: `true` の場合は Firestore への更新を行わない。
  /// 戻り値: 再紐付けされた [VehicleRelinkResult] の一覧。
  Future<List<VehicleRelinkResult>> _relinkRentacarInvoicesByVehicleType({
    required List<Map<String, dynamic>> ordersDocs,
    required List<Map<String, dynamic>> invoicesDocs,
    required List<DrivePdfFile> drivePdfs,
    required List<DrivePdfFile> driveImages,
    required String ordersCollectionId,
    required String invoicesCollectionId,
    required String baseUrl,
    required Directory tmpDir,
    required Map<String, File> downloadedPdfsByFileId,
    required Map<String, PdfRentalMetadata> pdfMetaCacheByFileId,
    required bool dryRun,
  }) async {
    final pdfById = {for (final pdf in drivePdfs) pdf.id: pdf};
    final truckById = <String, Map<String, dynamic>>{};
    for (final doc in ordersDocs) {
      final type = doc['capsuleType']?.toString().trim() ?? 'truck';
      if (type == 'invoice') continue;
      final id = doc['id']?.toString().trim() ?? '';
      if (id.isNotEmpty) {
        truckById[id] = doc;
      }
    }

    final normalizedBaseUrl = baseUrl.trim().replaceFirst(RegExp(r'/+$'), '');
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final metaByInvoiceId = <String, PdfRentalMetadata>{};
    final rentacarInvoices = <Map<String, dynamic>>[];

    Future<void> maybeAttachMissingImage(Map<String, dynamic> inv) async {
      final invId = inv['id']?.toString().trim() ?? '';
      if (invId.isEmpty) return;
      final curImageUrl = inv['imageUrl']?.toString().trim() ?? '';
      if (curImageUrl.isNotEmpty || driveImages.isEmpty) return;
      final pdfUrl = inv['pdfUrl']?.toString().trim() ?? '';
      final pdfFileId = extractDriveFileId(pdfUrl);
      if (pdfFileId == null || pdfFileId.isEmpty) return;

      final pdfMeta = pdfById[pdfFileId] ??
          DrivePdfFile(
            id: pdfFileId,
            name: inv['objectName']?.toString().trim() ?? '$invId.pdf',
            webViewLink: pdfUrl,
          );
      final matchingImg = findMatchingDriveImage(
        pdfFile: pdfMeta,
        driveImages: driveImages,
      );
      if (matchingImg == null) return;
      if (dryRun) {
        print(
            '[DRY RUN] Would attach matching Drive image ${matchingImg.name} (${matchingImg.id}) -> $invoicesCollectionId/$invId');
        inv['imageUrl'] = matchingImg.webViewLink;
      } else {
        try {
          final imgLink = await _gateway.ensurePublicWebViewLink(matchingImg.id);
          await _gateway.saveDocument(
            collectionId: invoicesCollectionId,
            docId: invId,
            data: {'imageUrl': imgLink, 'lastUpdated': nowIso},
          );
          inv['imageUrl'] = imgLink;
          print(
              'Attached matching Drive image ${matchingImg.name} (${matchingImg.id}) -> $invoicesCollectionId/$invId');
        } catch (e) {
          print('Failed to attach matching Drive image to $invId: $e');
        }
      }
    }

    // 1. すべての rentacar invoice から PDF 車両メタ情報を抽出し、移行済み分は不足 JPG も補完
    for (final inv in invoicesDocs) {
      final invId = inv['id']?.toString().trim() ?? '';
      if (invId.isEmpty) continue;
      final type = inv['capsuleType']?.toString().trim() ?? '';
      if (type != 'invoice') continue;
      if (!_isRentacarInvoiceDoc(inv, pdfById)) continue;

      rentacarInvoices.add(inv);

      if (inv['migratedFromOrders'] == true) {
        await maybeAttachMissingImage(inv);
      }

      final pdfUrl = inv['pdfUrl']?.toString().trim() ?? '';
      final pdfFileId = extractDriveFileId(pdfUrl);
      if (pdfFileId == null || pdfFileId.isEmpty) {
        metaByInvoiceId[invId] = const PdfRentalMetadata();
        continue;
      }

      try {
        final cachedMeta = pdfMetaCacheByFileId[pdfFileId];
        if (cachedMeta != null) {
          metaByInvoiceId[invId] = cachedMeta;
        } else {
          var localPdf = downloadedPdfsByFileId[pdfFileId];
          if (localPdf == null || !await localPdf.exists()) {
            localPdf = File(path.join(tmpDir.path, '$pdfFileId.pdf'));
            await _gateway.downloadPdf(fileId: pdfFileId, destination: localPdf);
            downloadedPdfsByFileId[pdfFileId] = localPdf;
          }
          final mechanical = await _gateway.extractInvoiceMechanical(
            localPdf,
            enableTesseractFallback: false,
          );
          final parsedMeta = extractPdfRentalMetadata(mechanical.rawText);
          pdfMetaCacheByFileId[pdfFileId] = parsedMeta;
          metaByInvoiceId[invId] = parsedMeta;
        }
      } catch (e) {
        print('PDF rental metadata extraction skipped for $invId ($pdfFileId): $e');
        metaByInvoiceId[invId] = const PdfRentalMetadata();
      }
    }

    if (rentacarInvoices.isEmpty || truckById.isEmpty) {
      return const [];
    }

    String extractTimeMinutesStr(String raw) {
      final m = RegExp(r'(\d{1,2}):(\d{2})').firstMatch(_toAsciiNormalized(raw));
      if (m == null) return '';
      return '${m.group(1)!.padLeft(2, '0')}:${m.group(2)}';
    }

    int? parseTimeMinutes(String hhmm) {
      final m = RegExp(r'^(\d{1,2}):(\d{2})$').firstMatch(hhmm.trim());
      if (m == null) return null;
      return int.parse(m.group(1)!) * 60 + int.parse(m.group(2)!);
    }

    // 複数トラックから重複参照されている invoice ID を検出（古リンク掃除・再評価対象）
    final referencingTrucksByInvoiceId = <String, Set<String>>{};
    for (final entry in truckById.entries) {
      final tId = entry.key;
      final tDoc = entry.value;
      final relIds = (tDoc['relatedInvoiceIds'] as List<dynamic>?)
              ?.map((e) => e.toString().trim())
              .where((e) => e.isNotEmpty) ??
          const <String>[];
      for (final id in relIds) {
        referencingTrucksByInvoiceId
            .putIfAbsent(id, () => <String>{})
            .add(tId);
      }
      final rentId = tDoc['rentacarInvoiceId']?.toString().trim() ?? '';
      if (rentId.isNotEmpty) {
        referencingTrucksByInvoiceId
            .putIfAbsent(rentId, () => <String>{})
            .add(tId);
      }
    }

    // トラックごとの紐付け状況から、複数異なる Slip が競合している親トラックを検出
    final slipKeysByParent = <String, Set<String>>{};
    for (final inv in rentacarInvoices) {
      final invId = inv['id']!.toString().trim();
      final curParent = inv['parentOrderId']?.toString().trim() ?? '';
      if (curParent.isEmpty || !truckById.containsKey(curParent)) continue;
      final meta = metaByInvoiceId[invId] ?? const PdfRentalMetadata();
      final slipKey = meta.slipNo.isNotEmpty ? 'slip:${meta.slipNo}' : 'inv:$invId';
      slipKeysByParent.putIfAbsent(curParent, () => <String>{}).add(slipKey);
    }

    // 2. 再紐付けが必要な invoice と、既に妥当で競合のない固定 invoice を分類
    final occupiedTruckSlip = <String, String>{};
    final toAssign = <Map<String, dynamic>>[];

    for (final inv in rentacarInvoices) {
      final invId = inv['id']!.toString().trim();
      final curParent = inv['parentOrderId']?.toString().trim() ?? '';
      final meta = metaByInvoiceId[invId] ?? const PdfRentalMetadata();

      bool needsRelink = false;
      if (curParent.isEmpty || !truckById.containsKey(curParent)) {
        needsRelink = true;
      } else {
        final truck = truckById[curParent]!;
        final truckCarType = truck['carType']?.toString().trim() ?? '';
        final truckDepDate = normalizeDateString(
          (truck['departureDate']?.toString().trim() ?? '').isNotEmpty
              ? truck['departureDate'].toString()
              : (truck['date']?.toString() ?? ''),
        );
        if ((slipKeysByParent[curParent]?.length ?? 0) > 1) {
          needsRelink = true;
        } else if (meta.displayCarType.isNotEmpty &&
            truckCarType.isNotEmpty &&
            !carTypesCompatible(truckCarType, meta)) {
          needsRelink = true;
        } else if (meta.departureDate.isNotEmpty &&
            truckDepDate.isNotEmpty &&
            meta.departureDate != truckDepDate) {
          needsRelink = true;
        } else if ((referencingTrucksByInvoiceId[invId]?.length ?? 0) > 1) {
          needsRelink = true;
        }
      }

      if (needsRelink) {
        toAssign.add(inv);
      } else {
        final slipKey =
            meta.slipNo.isNotEmpty ? 'slip:${meta.slipNo}' : 'inv:$invId';
        occupiedTruckSlip[curParent] = slipKey;
      }
    }

    final relinkResults = <VehicleRelinkResult>[];

    if (toAssign.isNotEmpty) {

    // 同一 Slip No の重複領収書を同じグループにまとめる
    final groupsByKey = <String, List<Map<String, dynamic>>>{};
    for (final inv in toAssign) {
      final invId = inv['id']!.toString().trim();
      final meta = metaByInvoiceId[invId] ?? const PdfRentalMetadata();
      final groupKey =
          meta.slipNo.isNotEmpty ? 'slip:${meta.slipNo}' : 'inv:$invId';
      groupsByKey.putIfAbsent(groupKey, () => <Map<String, dynamic>>[]).add(inv);
    }

    bool isAluminum2tFamilyFallback(
      String truckCarType,
      PdfRentalMetadata meta,
    ) {
      const aluminum2tFamily = {'alum_2t', 'alum_2t_long'};
      final pdfCanon = resolvePdfCanonicalCarType(meta);
      final truckCanon = normalizeCarTypeCanonical(truckCarType);
      return pdfCanon != null &&
          truckCanon != null &&
          aluminum2tFamily.contains(pdfCanon) &&
          aluminum2tFamily.contains(truckCanon);
    }

    int? scoreCandidate({
      required String groupKey,
      required Map<String, dynamic> inv,
      required PdfRentalMetadata meta,
      required String truckId,
      required Map<String, dynamic> truck,
      bool allowAluminum2tFallback = false,
    }) {
      final occ = occupiedTruckSlip[truckId];
      if (occ != null && occ != groupKey) {
        return null;
      }

      final truckDepDate = normalizeDateString(
        (truck['departureDate']?.toString().trim() ?? '').isNotEmpty
            ? truck['departureDate'].toString()
            : (truck['date']?.toString() ?? ''),
      );
      final truckMainDate = normalizeDateString(truck['date']?.toString() ?? '');
      final truckRetDate =
          normalizeDateString(truck['returnDate']?.toString() ?? '');

      int dateScore = 0;
      if (meta.departureDate.isNotEmpty) {
        final depMatch = truckDepDate == meta.departureDate ||
            truckMainDate == meta.departureDate;
        if (!depMatch) return null;
        final retMatches = truckRetDate.isNotEmpty &&
            (meta.returnDate == truckRetDate ||
                meta.planToReturnDate == truckRetDate);
        dateScore = retMatches ? 3000 : 2000;
      } else {
        final invDate = normalizeDateString(
          (inv['invoiceDate']?.toString().trim() ?? '').isNotEmpty
              ? inv['invoiceDate'].toString()
              : (inv['date']?.toString() ?? ''),
        );
        if (invDate.isEmpty) return null;
        if (invDate != truckDepDate &&
            invDate != truckMainDate &&
            invDate != truckRetDate) {
          return null;
        }
        dateScore = 1000;
      }

      final truckCarType = truck['carType']?.toString().trim() ?? '';
      final strictCompatible = carTypesCompatible(truckCarType, meta);
      if (!strictCompatible &&
          !(allowAluminum2tFallback &&
              isAluminum2tFamilyFallback(truckCarType, meta))) {
        return null;
      }

      final pdfCanon = resolvePdfCanonicalCarType(meta);
      final truckCanon = normalizeCarTypeCanonical(truckCarType);
      final carTypeScore =
          (pdfCanon != null && truckCanon != null && pdfCanon == truckCanon)
              ? 1000
              : 0;

      final occBonus = (occ == groupKey) ? 6000 : 5000;
      int timePenalty = 0;
      final pdfMins = parseTimeMinutes(meta.departureTime);
      final truckMins = parseTimeMinutes(
        extractTimeMinutesStr(truck['departureDate']?.toString() ?? ''),
      );
      if (pdfMins != null && truckMins != null) {
        timePenalty = (pdfMins - truckMins).abs();
      }
      final prevBonus =
          (inv['parentOrderId']?.toString().trim() ?? '') == truckId ? 10 : 0;

      final migratedFrom =
          inv['migratedFromOrderId']?.toString().trim() ?? '';
      int migratedScore = 0;
      if (migratedFrom == truckId) {
        migratedScore = 300;
      } else if (migratedFrom.isNotEmpty && truckById.containsKey(migratedFrom)) {
        migratedScore = -300;
      }

      final invAmount = (inv['totalAmount'] is int)
          ? inv['totalAmount'] as int
          : (_parsePositiveInt(inv['price']?.toString() ?? '') ?? 0);
      final truckPrice = _parsePositiveInt(truck['price']?.toString() ?? '') ?? 0;
      final priceScore = (invAmount > 0 && invAmount == truckPrice) ? 200 : 0;

      return occBonus +
          dateScore +
          carTypeScore +
          migratedScore +
          priceScore +
          prevBonus -
          timePenalty;
    }

    // MRV（制約の強いグループ優先）で 1対1 割り当て（厳密一致 Pass 1 -> 2t系配車グレード変更フォールバック Pass 2）
    final assignedTruckByGroup = <String, String>{};
    final truckIdsSorted = truckById.keys.toList()..sort();

    List<String> assignKeys({
      required List<String> keysToAssign,
      required bool allowAluminum2tFallback,
    }) {
      final remainingKeys = List<String>.from(keysToAssign)..sort();
      final unassignedKeys = <String>[];

      while (remainingKeys.isNotEmpty) {
        String? pickedKey;
        List<({String truckId, int score})> pickedCandidates = const [];
        int pickedBestScore = -999999999;

        for (final key in remainingKeys) {
          final repInv = groupsByKey[key]!.first;
          final repId = repInv['id']!.toString().trim();
          final meta = metaByInvoiceId[repId] ?? const PdfRentalMetadata();

          final candidates = <({String truckId, int score})>[];
          for (final tId in truckIdsSorted) {
            final s = scoreCandidate(
              groupKey: key,
              inv: repInv,
              meta: meta,
              truckId: tId,
              truck: truckById[tId]!,
              allowAluminum2tFallback: allowAluminum2tFallback,
            );
            if (s != null) {
              candidates.add((truckId: tId, score: s));
            }
          }
          candidates.sort((a, b) {
            final cmp = b.score.compareTo(a.score);
            if (cmp != 0) return cmp;
            return a.truckId.compareTo(b.truckId);
          });
          final bestScore =
              candidates.isNotEmpty ? candidates.first.score : -999999999;

          if (pickedKey == null ||
              candidates.length < pickedCandidates.length ||
              (candidates.length == pickedCandidates.length &&
                  bestScore > pickedBestScore)) {
            pickedKey = key;
            pickedCandidates = candidates;
            pickedBestScore = bestScore;
            if (candidates.isEmpty) break;
          }
        }

        if (pickedKey == null) break;
        remainingKeys.remove(pickedKey);
        if (pickedCandidates.isEmpty) {
          unassignedKeys.add(pickedKey);
          continue;
        }

        final chosenTruckId = pickedCandidates.first.truckId;
        assignedTruckByGroup[pickedKey] = chosenTruckId;
        occupiedTruckSlip[chosenTruckId] = pickedKey;
      }

      return unassignedKeys;
    }

    final fallbackKeys = assignKeys(
      keysToAssign: groupsByKey.keys.toList(),
      allowAluminum2tFallback: false,
    );
    if (fallbackKeys.isNotEmpty) {
      assignKeys(
        keysToAssign: fallbackKeys,
        allowAluminum2tFallback: true,
      );
    }

    // 3. 割り当て結果を反映し、旧親トラックのリンク掃除と新親トラックへの紐付けを実施
    for (final entry in assignedTruckByGroup.entries) {
      final newParentId = entry.value;
      final newParentDoc = truckById[newParentId]!;
      final newTruckCarType = newParentDoc['carType']?.toString().trim() ?? '';
      final newTruckObjName =
          newParentDoc['objectName']?.toString().trim() ?? '';

      for (final inv in groupsByKey[entry.key]!) {
        final invId = inv['id']!.toString().trim();
        final oldParentId = inv['parentOrderId']?.toString().trim() ?? '';
        final meta = metaByInvoiceId[invId] ?? const PdfRentalMetadata();
        final resolvedCarType = meta.displayCarType;

        if (oldParentId == newParentId) {
          // 親は変わらなくても車型/Slipメタが未設定なら補完
          final needsMetaEnrich =
              (inv['carType']?.toString().trim() ?? '').isEmpty &&
                  resolvedCarType.isNotEmpty;
          if (needsMetaEnrich && !dryRun) {
            await _gateway.saveDocument(
              collectionId: invoicesCollectionId,
              docId: invId,
              data: {
                'carType': resolvedCarType,
                if (meta.slipNo.isNotEmpty) 'slipNo': meta.slipNo,
                if (meta.departureDate.isNotEmpty)
                  'departureDate': meta.departureDate,
                if (meta.returnDate.isNotEmpty) 'returnDate': meta.returnDate,
                'lastUpdated': nowIso,
              },
            );
          }
          continue;
        }

        // 旧親トラックから invoiceId 参照を外す
        if (oldParentId.isNotEmpty && truckById.containsKey(oldParentId)) {
          final oldParentDoc = truckById[oldParentId]!;
          final oldRel = (oldParentDoc['relatedInvoiceIds'] as List<dynamic>?)
                  ?.map((e) => e.toString().trim())
                  .where((e) => e.isNotEmpty && e != invId)
                  .toList() ??
              <String>[];
          final oldRentacarId =
              oldParentDoc['rentacarInvoiceId']?.toString().trim() ?? '';
          String? replacementRentacarId;
          final fieldsToDelete = <String>[];
          if (oldRentacarId == invId) {
            final remainingForOld = invoicesDocs.where((other) {
              final oId = other['id']?.toString().trim() ?? '';
              return oId != invId &&
                  (other['parentOrderId']?.toString().trim() ?? '') ==
                      oldParentId &&
                  _isRentacarInvoiceDoc(other, pdfById);
            }).toList();
            if (remainingForOld.isNotEmpty) {
              replacementRentacarId = remainingForOld.first['id']?.toString().trim();
            } else {
              fieldsToDelete.add('rentacarInvoiceId');
            }
          }
          if (!dryRun) {
            await _gateway.saveDocument(
              collectionId: ordersCollectionId,
              docId: oldParentId,
              data: {
                'relatedInvoiceIds': oldRel,
                if (replacementRentacarId != null &&
                    replacementRentacarId.isNotEmpty)
                  'rentacarInvoiceId': replacementRentacarId,
                'lastUpdated': nowIso,
              },
              fieldsToDelete: fieldsToDelete,
            );
          }
          oldParentDoc['relatedInvoiceIds'] = oldRel;
          if (fieldsToDelete.contains('rentacarInvoiceId')) {
            oldParentDoc.remove('rentacarInvoiceId');
          } else if (replacementRentacarId != null &&
              replacementRentacarId.isNotEmpty) {
            oldParentDoc['rentacarInvoiceId'] = replacementRentacarId;
          }
        }

        final curObjName = inv['objectName']?.toString().trim() ?? '';
        final isGenericObj = curObjName.isEmpty ||
            curObjName == '対応した行事がわかりません' ||
            curObjName.startsWith('Invoice_') ||
            curObjName.startsWith('ご利用明細書');
        final curUrl = inv['url']?.toString().trim() ?? '';

        final invUpdate = <String, dynamic>{
          'parentOrderId': newParentId,
          'relatedOrderId': newParentId,
          'reservationNumber': newParentId,
          if (resolvedCarType.isNotEmpty) 'carType': resolvedCarType,
          if (meta.slipNo.isNotEmpty) 'slipNo': meta.slipNo,
          if (meta.departureDate.isNotEmpty) 'departureDate': meta.departureDate,
          if (meta.returnDate.isNotEmpty) 'returnDate': meta.returnDate,
          if (isGenericObj &&
              newTruckObjName.isNotEmpty &&
              newTruckObjName != '対応した行事がわかりません')
            'objectName': newTruckObjName,
          if (normalizedBaseUrl.isNotEmpty &&
              (curUrl.isEmpty || !curUrl.endsWith('/order/$invId')))
            'url': '$normalizedBaseUrl/order/$invId',
          'lastUpdated': nowIso,
        };

        if (dryRun) {
          print(
              '[DRY RUN] Would re-link rentacar invoice $invId (${meta.displayCarType}, dep=${meta.departureDate}, slip=${meta.slipNo}) -> truck $newParentId ($newTruckCarType) [prev=$oldParentId]');
        } else {
          await _gateway.saveDocument(
            collectionId: invoicesCollectionId,
            docId: invId,
            data: invUpdate,
          );
          await _linkInvoiceToParentTruck(
            ordersDocs: ordersDocs,
            ordersCollectionId: ordersCollectionId,
            parentTruckId: newParentId,
            invoiceId: invId,
            isRentacar: true,
            nowIso: nowIso,
          );
          print(
              'Re-linked rentacar invoice $invId (${meta.displayCarType}, dep=${meta.departureDate}, slip=${meta.slipNo}) -> truck $newParentId ($newTruckCarType) [prev=$oldParentId]');
        }
        inv.addAll(invUpdate);
        await maybeAttachMissingImage(inv);

        relinkResults.add(
          VehicleRelinkResult(
            invoiceId: invId,
            prevParentOrderId: oldParentId,
            newParentOrderId: newParentId,
            pdfCarType: resolvedCarType,
            truckCarType: newTruckCarType,
            departureDate: meta.departureDate,
            slipNo: meta.slipNo,
            dryRun: dryRun,
          ),
        );
      }
    }
    }

    // 4. 全トラックの relatedInvoiceIds / rentacarInvoiceId と invoices.parentOrderId を横断整合
    final authoritativeParentByInvoiceId = <String, String>{};
    final rentacarInvoiceIds = <String>{};
    for (final inv in invoicesDocs) {
      final invId = inv['id']?.toString().trim() ?? '';
      if (invId.isEmpty) continue;
      if ((inv['capsuleType']?.toString().trim() ?? '') != 'invoice') continue;
      authoritativeParentByInvoiceId[invId] =
          inv['parentOrderId']?.toString().trim() ?? '';
      if (_isRentacarInvoiceDoc(inv, pdfById)) {
        rentacarInvoiceIds.add(invId);
      }
    }

    for (final entry in truckById.entries) {
      final truckId = entry.key;
      final truckDoc = entry.value;
      final curRelIds = (truckDoc['relatedInvoiceIds'] as List<dynamic>?)
              ?.map((e) => e.toString().trim())
              .where((e) => e.isNotEmpty)
              .toList() ??
          const <String>[];
      final curRentacarId =
          truckDoc['rentacarInvoiceId']?.toString().trim() ?? '';

      final desiredRelIds = <String>[];
      for (final id in curRelIds) {
        final authParent = authoritativeParentByInvoiceId[id];
        if (authParent != null && authParent != truckId) continue;
        if (!desiredRelIds.contains(id)) desiredRelIds.add(id);
      }
      for (final invEntry in authoritativeParentByInvoiceId.entries) {
        if (invEntry.value == truckId && !desiredRelIds.contains(invEntry.key)) {
          desiredRelIds.add(invEntry.key);
        }
      }

      final desiredRentacarIds = desiredRelIds
          .where((id) => rentacarInvoiceIds.contains(id))
          .toList();
      final desiredRentacarId = desiredRentacarIds.contains(curRentacarId)
          ? curRentacarId
          : (desiredRentacarIds.isNotEmpty ? desiredRentacarIds.first : '');

      final relChanged = curRelIds.length != desiredRelIds.length ||
          !List.generate(curRelIds.length, (i) => curRelIds[i] == desiredRelIds[i])
              .every((same) => same);
      final rentacarChanged = curRentacarId != desiredRentacarId;

      if (!relChanged && !rentacarChanged) continue;

      final fieldsToDelete = <String>[];
      if (curRentacarId.isNotEmpty && desiredRentacarId.isEmpty) {
        fieldsToDelete.add('rentacarInvoiceId');
      }

      if (dryRun) {
        print(
            '[DRY RUN] Would reconcile truck $truckId references: relatedInvoiceIds=$desiredRelIds'
            '${desiredRentacarId.isNotEmpty ? ', rentacarInvoiceId=$desiredRentacarId' : ' (clear rentacarInvoiceId)'}');
      } else {
        await _gateway.saveDocument(
          collectionId: ordersCollectionId,
          docId: truckId,
          data: {
            'relatedInvoiceIds': desiredRelIds,
            if (desiredRentacarId.isNotEmpty)
              'rentacarInvoiceId': desiredRentacarId,
            'lastUpdated': nowIso,
          },
          fieldsToDelete: fieldsToDelete,
        );
        print(
            'Reconciled truck $truckId references: relatedInvoiceIds=$desiredRelIds'
            '${desiredRentacarId.isNotEmpty ? ', rentacarInvoiceId=$desiredRentacarId' : ' (cleared rentacarInvoiceId)'}');
      }

      truckDoc['relatedInvoiceIds'] = desiredRelIds;
      if (fieldsToDelete.contains('rentacarInvoiceId')) {
        truckDoc.remove('rentacarInvoiceId');
      } else if (desiredRentacarId.isNotEmpty) {
        truckDoc['rentacarInvoiceId'] = desiredRentacarId;
      }
    }

    return relinkResults;
  }

  /// `invoices` 内の PDF がある全ドキュメントに対して機械的 OCR で価格を再検証し、差異があれば確認する。
  ///
  /// - [invoicesDocs]: 検証対象の請求書ドキュメント一覧。
  /// - [ordersDocs]: ドライラン時に未移行 PDF を含めるための注文ドキュメント一覧。
  /// - [drivePdfs]: Google Drive 上のアクティブな PDF 一覧。
  /// - [ordersCollectionId]: 注文コレクション ID。
  /// - [invoicesCollectionId]: 請求書コレクション ID。
  /// - [tmpDir]: PDF ダウンロード用一時ディレクトリ。
  /// - [downloadedPdfsByFileId]: ダウンロード済みローカル PDF のキャッシュマップ。
  /// - [dryRun]: `true` の場合は Firestore への更新を行わない。
  /// - [onPriceMismatch]: 価格不一致時の解決コールバック。
  /// 戻り値: 各請求書の価格検証結果 [PriceCheckItemResult] の一覧。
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

  /// 全 `OrderCapsule` (`orders`) および `Invoice` (`invoices`) の構造・整合性をチェックし、異常があるものを返す。
  ///
  /// - [ordersDocs]: 検証対象の注文ドキュメント一覧。
  /// - [invoicesDocs]: 検証対象の請求書ドキュメント一覧。
  /// 戻り値: 検出された [CapsuleIssue] の一覧。問題がない場合は空リスト。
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
      if (!isFromInvoicesCollection && type != 'invoice' && _hasLegacyEmbeddedReceipt(doc)) {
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

  /// 同一日時・同一内容の重複ファイルをグループ化し、直近の 1 件のみ残して古いものを破棄する。
  ///
  /// - [files]: 重複判定対象の Google Drive ファイル一覧。
  /// - [ordersDocs]: 参照先 URL を最新ファイルへ張り替えるための注文ドキュメント一覧。
  /// - [invoicesDocs]: 参照先 URL を最新ファイルへ張り替えるための請求書ドキュメント一覧。
  /// - [referencedDriveIds]: 参照済み Google Drive ファイル ID の集合（破棄・張り替え時に更新）。
  /// - [ordersCollectionId]: 注文コレクション ID。
  /// - [invoicesCollectionId]: 請求書コレクション ID。
  /// - [urlField]: 張り替え対象の URL フィールド名（`'pdfUrl'` または `'imageUrl'`）。
  /// - [dryRun]: `true` の場合はゴミ箱移動や Firestore 更新を行わない。
  /// 戻り値: 保持したファイル一覧 `kept` と破棄したファイル一覧 `discarded` のレコード。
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

  /// Gmail のニッポンレンタカー予約メール本文一覧から「予約開始日 / 返却日 (`yyyy-MM-dd`) -> 予約番号リスト」の辞書を一括生成する。
  ///
  /// - [emailBodies]: 予約確認メール本文の反復可能オブジェクト。
  /// 戻り値: 正規化済み日付文字列をキー、重複なしの予約番号リストを値とするマップ。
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

  /// 辞書から日付に対応する予約番号（ID）を解決する。
  ///
  /// - [date]: 検索対象の日付文字列（`yyyy-MM-dd` 形式）。
  /// - [reservationsByDate]: 日付別の予約番号辞書。
  /// - [ordersDocs]: 複数候補時の未紐付け絞り込みに使用する注文ドキュメント一覧。
  /// 戻り値: 一意に特定できた予約番号。特定できない場合は空文字。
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

  /// HTML レポート出力用に特殊文字（`&`, `<`, `>`, `"`, `'`）をエスケープする。
  ///
  /// - [input]: エスケープ対象の文字列。
  /// 戻り値: HTML エスケープ済み文字列。
  static String _escapeHtml(String input) {
    return input
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;')
        .replaceAll('"', '&quot;')
        .replaceAll("'", '&#39;');
  }

  /// 孤立 PDF 再接続結果の HTML レポートを生成する。
  ///
  /// - [summary]: ワークフロー実行結果の [ReconnectSummary]。
  /// - [dryRun]: ドライランモードとしてバッジ表示するか。
  /// 戻り値: 生成された HTML ドキュメント文字列。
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
        ReconnectAction.dryRunWouldDiscardDuplicate ||
        ReconnectAction.skippedNonInvoice ||
        ReconnectAction.skippedDuplicateSlip =>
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
    <div class="card"><div class="label">Vehicle Re-linked</div><div class="value">${summary.vehicleRelinkResults.length}</div></div>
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

  <h2 style="font-size:17px;margin:28px 0 12px;">Vehicle-Type &amp; Period Re-linked Rent-A-Car Invoices (${summary.vehicleRelinkResults.length})</h2>
  <table>
    <thead>
      <tr>
        <th>Status</th>
        <th>Invoice ID</th>
        <th>Prev Parent</th>
        <th>New Truck ID</th>
        <th>PDF Car Type</th>
        <th>Truck carType</th>
        <th>Departure</th>
        <th>Slip No.</th>
      </tr>
    </thead>
    <tbody>
      ${summary.vehicleRelinkResults.isEmpty ? '<tr><td colspan="8">No vehicle-type re-linking needed.</td></tr>' : summary.vehicleRelinkResults.map((v) => '''
      <tr>
        <td><span class="badge ${v.dryRun ? 'badge-dry' : 'badge-match'}">${v.dryRun ? 'dryRunWouldRelink' : 'relinked'}</span></td>
        <td>${_escapeHtml(v.invoiceId)}</td>
        <td>${_escapeHtml(v.prevParentOrderId.isNotEmpty ? v.prevParentOrderId : '-')}</td>
        <td>${_escapeHtml(v.newParentOrderId)}</td>
        <td>${_escapeHtml(v.pdfCarType.isNotEmpty ? v.pdfCarType : '-')}</td>
        <td>${_escapeHtml(v.truckCarType.isNotEmpty ? v.truckCarType : '-')}</td>
        <td>${_escapeHtml(v.departureDate.isNotEmpty ? v.departureDate : '-')}</td>
        <td>${_escapeHtml(v.slipNo.isNotEmpty ? v.slipNo : '-')}</td>
      </tr>''').join('\n')}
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

  /// 既存注文の再紐付け結果の HTML レポートを生成する。
  ///
  /// - [summary]: 既存注文再紐付けフローの [RelinkExistingOrdersSummary]。
  /// - [dryRun]: ドライランモードとしてバッジ表示するか。
  /// 戻り値: 生成された HTML ドキュメント文字列。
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

  /// 設定アセットまたは環境変数を読み込み、取得失敗時はフォールバック値を返す。
  ///
  /// - [key]: 読み込むアセットキーまたは環境変数名。
  /// - [fallback]: 読み込み失敗時に返すデフォルト値。
  /// 戻り値: 読み込まれた設定値、または [fallback]。
  Future<String> _readAssetOrDefault(String key, String fallback) async {
    try {
      return await AssetLoader.readAsset(key);
    } catch (_) {
      return fallback;
    }
  }
}
