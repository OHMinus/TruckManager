import 'dart:async';
import 'dart:io';
import 'package:truck_manager/services/color.dart';
import 'package:truck_manager/services/line.dart';
import 'package:uuid/uuid.dart';
import 'package:path/path.dart' as path;
import 'package:truck_manager/services/asset_loader.dart';
import 'package:truck_manager/services/pdf_service.dart';
import 'package:truck_manager/services/firestore_service.dart';
import 'package:truck_manager/services/notify.dart';
import 'package:shared/capsules.dart';
import 'package:truck_manager/services/gdrive_service.dart';
import 'package:truck_manager/services/mail.dart';
import 'package:truck_manager/services/spread_sheet.dart';
import 'package:googleapis/firestore/v1.dart';

class AppService {
  final PdfService _pdf;
  final GDriveService _drive;
  final FirestoreService _firestore;
  final GmailService _gmail;
  final SpreadSheetService _spreadsheet;

  /// [AppService] インスタンスを生成する。
  ///
  /// - [_pdf]: PDF からの請求書抽出・透かし画像生成を行うサービス。
  /// - [_drive]: Google Drive へのファイルアップロードを行うサービス。
  /// - [_firestore]: Firestore への読み書きを行うサービス。
  /// - [_gmail]: Gmail メールおよび添付ファイルの取得・既読化を行うサービス。
  /// - [_spreadsheet]: スプレッドシートからシフト情報を取得するサービス。
  AppService(this._pdf, this._drive, this._firestore, this._gmail,
      this._spreadsheet);

  /// 指定キーのアセット値を読み込み、読み込み失敗時はフォールバック値を返す。
  ///
  /// - [key]: 読み込むアセットまたは環境変数のキー名。
  /// - [fallback]: 取得に失敗した場合に返す既定値。
  /// 戻り値: 取得した文字列、または失敗時の [fallback]。
  Future<String> _readAssetOrDefault(String key, String fallback) async {
    try {
      return await AssetLoader.readAsset(key);
    } catch (_) {
      return fallback;
    }
  }

  /// 未読の請求書メールを取得し、PDF 解析・透かし画像生成・Google Drive アップロード・Firestore 保存を行うワークフローを実行する。
  ///
  /// Gmail の `is:unread label:truck-invoice` に一致するメールから PDF 添付ファイルを抽出し、
  /// 親トラック予約およびスプレッドシートのシフト情報と紐づけて `invoices` コレクションへ保存する。
  /// デバッグモード以外では処理成功後にメールを既読化し、一時ディレクトリをクリーンアップする。
  Future<void> runInvoiceSyncWorkflow() async {
    print('Invoice processing workflow started.');
    final baseUrl = await AssetLoader.readAsset("BASE_URL");
    try {
      final tmpDir = await AssetLoader.readAsset('TMP_DIR');
      final tmp = Directory(tmpDir);
      if (!(await tmp.exists())) {
        await tmp.create();
      }

      final ordersCollectionId =
          await AssetLoader.readAsset("FIRESTORE_COLLECTION");
      final invoicesCollectionId = await _readAssetOrDefault(
          "FIRESTORE_INVOICES_COLLECTION", "invoices");

      //メールの検索
      final target = await AssetLoader.readAsset("TARGET");
      final messages =
          await _gmail.fetchMessageList('is:unread label:truck-invoice ');
      if (messages.isEmpty) {
        print('No new invoice emails to process.');
        return;
      }

      //メール毎に対処
      print('Found ${messages.length} new invoice emails.');
      final orders = <OrderCapsule>[];
      for (final messageMeta in messages) {
        final message = await _gmail.getMessageDetails(messageMeta.id!);
        final payload = message.payload;
        if (payload == null || payload.parts == null) continue;

        for (final part in payload.parts!) {
          if (part.filename != null &&
              part.filename!.toLowerCase().endsWith('.pdf')) {
            print(
                'Found PDF attachment: ${part.filename} in email ${message.id}');
            final attachmentId = part.body!.attachmentId;
            if (attachmentId == null) continue;

            var uuid = Uuid();
            final pdfFile = File(path.join(tmpDir, "${uuid.v4()}.pdf"));

            try {
              // 添付ファイルを取得して保存
              final attachment =
                  await _gmail.fetchAttachment(message.id!, attachmentId);
              await pdfFile.writeAsBytes(attachment);
              print('Attachment saved to ${pdfFile.path}');

              InvoiceCapsule invoice =
                  await _pdf.ExtractInvoiceCapsule(pdfFile);

              Map<String, dynamic>? parentTruckDoc;
              try {
                List<Map<String, dynamic>> candidateTruckDocs = [];
                if (invoice.relatedOrderId.isNotEmpty) {
                  print("予約番号 ${invoice.relatedOrderId} に対応するトラック予約を取得中...");
                  final idFilter = Filter(
                    fieldFilter: FieldFilter(
                      field: FieldReference(fieldPath: 'id'),
                      op: 'EQUAL',
                      value: Value(stringValue: invoice.relatedOrderId),
                    ),
                  );
                  final docs = await _firestore.queryDocuments(
                    collectionId: ordersCollectionId,
                    filter: idFilter,
                  );
                  candidateTruckDocs = docs
                      .where((d) =>
                          (d['capsuleType']?.toString().trim() ?? 'truck') !=
                          'invoice')
                      .toList();
                }

                if (candidateTruckDocs.isEmpty &&
                    invoice.invoiceDate.isNotEmpty) {
                  print("${invoice.invoiceDate}に対応するトラック予約を取得中...");
                  final filter = Filter(
                    fieldFilter: FieldFilter(
                      field: FieldReference(fieldPath: 'date'),
                      op: 'EQUAL',
                      value: Value(stringValue: invoice.invoiceDate),
                    ),
                  );
                  final docs = await _firestore.queryDocuments(
                    collectionId: ordersCollectionId,
                    filter: filter,
                  );
                  candidateTruckDocs = docs
                      .where((d) =>
                          (d['capsuleType']?.toString().trim() ?? 'truck') !=
                          'invoice')
                      .toList();
                }

                if (candidateTruckDocs.length == 1) {
                  parentTruckDoc = candidateTruckDocs.first;
                  print(
                      "親トラック予約が見つかりました: ${parentTruckDoc['id']}");
                } else if (candidateTruckDocs.length > 1) {
                  // 複数候補がある場合は最初のトラック予約を暫定候補とし、シフト確認後に絞れる場合は上書き
                  parentTruckDoc = candidateTruckDocs.first;
                }
              } catch (e, stackTrace) {
                GASNotifyService.notifyErrorToGas(
                    "faital error in retriving order: $e \n $stackTrace");
              }

              ShiftCapsule shift;
              try {
                print("${invoice.invoiceDate}に対応するシフトを取得中...");
                final parsedDate = DateTime.tryParse(invoice.invoiceDate);
                ShiftCapsule? shiftNullable;
                if (parsedDate == null) {
                  GASNotifyService.notifyErrorToGas("""
                      Non Faital Error From SpreadSheetService via App Service: 
                      日付が不正または空のためシフトを取得できませんでした。
                      日付: ${invoice.invoiceDate}
                      """
                      .trim());
                } else {
                  shiftNullable =
                      await _spreadsheet.retriveTruckData(parsedDate);
                  if (shiftNullable == null) {
                    print("シフトを取得できませんでした。一日前で検索します。");
                    final prevDate =
                        parsedDate.subtract(const Duration(days: 1));
                    shiftNullable =
                        await _spreadsheet.retriveTruckData(prevDate);
                    if (shiftNullable == null) {
                      GASNotifyService.notifyErrorToGas("""
                        Non Faital Error From SpreadSheetService via App Service: 
                        対応するシフトが得られませんでした。
                        日付: ${invoice.invoiceDate}
                        やったこと : 発行日当日及び前日のシフト確認
                        打開策 :
                        """
                          .trim());
                    }
                  }
                }
                shift = shiftNullable ??
                    ShiftCapsule(
                      client: '',
                      date: DateTime.now().toIso8601String(),
                      eventName: '対応した行事がわかりません',
                      assignment: '担当ドライバーが不明です',
                      reserver: '予約者が不明です',
                      id: '404',
                    );
              } catch (e, t) {
                GASNotifyService.notifyErrorToGas("faital error : $e \n $t");
                shift = ShiftCapsule(
                  client: '',
                  date: DateTime.now().toIso8601String(),
                  eventName: '対応した行事がわかりません',
                  assignment: '担当ドライバーが不明です',
                  reserver: '予約者が不明です',
                  id: '404',
                );
              }

              final parentTruckId =
                  parentTruckDoc?['id']?.toString().trim() ?? '';

              // invoices コレクション内の既存レンタカー領収書を検索（再処理時の重複防止）
              Map<String, dynamic>? existingInvoiceDoc;
              try {
                if (parentTruckId.isNotEmpty) {
                  final parentFilter = Filter(
                    fieldFilter: FieldFilter(
                      field: FieldReference(fieldPath: 'parentOrderId'),
                      op: 'EQUAL',
                      value: Value(stringValue: parentTruckId),
                    ),
                  );
                  final existingInvoices = await _firestore.queryDocuments(
                    collectionId: invoicesCollectionId,
                    filter: parentFilter,
                  );
                  for (final inv in existingInvoices) {
                    final cat = inv['invoiceCategory']?.toString().trim() ?? '';
                    final company = inv['myCompany']?.toString() ?? '';
                    if (cat == 'rentacar' ||
                        company.contains('ニッポンレンタカー') ||
                        company.contains('レンタカー')) {
                      existingInvoiceDoc = inv;
                      break;
                    }
                  }
                }
                if (existingInvoiceDoc == null &&
                    invoice.invoiceNumber.trim().isNotEmpty) {
                  final numFilter = Filter(
                    fieldFilter: FieldFilter(
                      field: FieldReference(fieldPath: 'invoiceNumber'),
                      op: 'EQUAL',
                      value: Value(stringValue: invoice.invoiceNumber.trim()),
                    ),
                  );
                  final byNum = await _firestore.queryDocuments(
                    collectionId: invoicesCollectionId,
                    filter: numFilter,
                  );
                  if (byNum.isNotEmpty) {
                    existingInvoiceDoc = byNum.first;
                  }
                }
              } catch (e) {
                print('Warning: failed to check existing invoice in $invoicesCollectionId: $e');
              }

              invoice =
                  await _pdf.processToJpgWithWatermark(pdfFile, shift, invoice);

              print("出来上がったファイルをGoogle Drive に上げていきます");

              final pdfUrl = await _drive.uploadFile(
                  name: "Invoice_${shift.date}.pdf", file: pdfFile);

              final imgUrl = await _drive.uploadFile(
                  name: "Invoice_${shift.date}.jpg",
                  file: File(invoice.invoiceImgPath));

              invoice.invoiceImgPath = imgUrl;

              final isExistingInvoice = existingInvoiceDoc != null;
              final invoiceId = isExistingInvoice
                  ? (existingInvoiceDoc['id']?.toString().trim().isNotEmpty == true
                      ? existingInvoiceDoc['id'].toString().trim()
                      : uuid.v4())
                  : uuid.v4();
              final existingInvoiceOrder = isExistingInvoice
                  ? OrderCapsule.fromJson(existingInvoiceDoc)
                  : null;
              final targetState = existingInvoiceOrder?.state == State.paid
                  ? State.paid
                  : State.unpaid;

              final invoiceOrder = OrderCapsule(
                id: invoiceId,
                capsuleType: 'invoice',
                parentOrderId: parentTruckId,
              );
              invoiceOrder.AggregatedData(
                shift: shift,
                invoice: invoice,
                status: targetState,
              );
              invoiceOrder.capsuleType = 'invoice';
              invoiceOrder.parentOrderId = parentTruckId;

              if (shift.id == '404' && parentTruckDoc != null) {
                final parentObj =
                    parentTruckDoc['objectName']?.toString().trim() ?? '';
                final parentReserver =
                    parentTruckDoc['reserver']?.toString().trim() ?? '';
                if (parentObj.isNotEmpty &&
                    parentObj != '対応した行事がわかりません') {
                  invoiceOrder.objectName = parentObj;
                }
                if (parentReserver.isNotEmpty &&
                    parentReserver != '予約者が不明です') {
                  invoiceOrder.reserver = parentReserver;
                }
              }

              invoiceOrder.url = LineNotifyService.resolveOrderUrl(
                baseUrl: baseUrl,
                orderId: invoiceOrder.id,
              );

              final colService = ColorService(_firestore);
              String? eMail = await _gmail.GetOriginalSender(message.id!);
              if (eMail != null) {
                eMail = eMail.split(" ")[0];
              }
              invoiceOrder.BGColor = await colService.resolveOrderBGColor(
                invoiceOrder,
                email: eMail,
                parentBGColor: parentTruckDoc?['BGColor']?.toString(),
                parentReserver: parentTruckDoc?['reserver']?.toString(),
              );

              final nowIso = DateTime.now().toUtc().toIso8601String();
              final resolvedCompany = invoice.myCompany.trim().isNotEmpty
                  ? invoice.myCompany.trim()
                  : 'ニッポンレンタカー';
              final reservationNumber = invoice.relatedOrderId.trim().isNotEmpty
                  ? invoice.relatedOrderId.trim()
                  : parentTruckId;

              await _firestore.saveDocument(
                collectionId: invoicesCollectionId,
                docId: invoiceOrder.id,
                data: {
                  ...invoiceOrder.toJson(),
                  'capsuleType': 'invoice',
                  'invoiceCategory': 'rentacar',
                  'parentOrderId': parentTruckId,
                  'relatedOrderId': parentTruckId,
                  if (reservationNumber.isNotEmpty)
                    'reservationNumber': reservationNumber,
                  'clientName': invoice.clientName,
                  'myCompany': resolvedCompany,
                  'invoiceDate': invoice.invoiceDate,
                  'totalAmount': invoice.totalAmount,
                  'invoiceNumber': invoice.invoiceNumber,
                  'invoiceImgPath': imgUrl,
                  'imageUrl': imgUrl,
                  'pdfUrl': pdfUrl,
                  'lastUpdated': nowIso,
                  if (!isExistingInvoice) 'createdAt': nowIso,
                  'state': invoiceOrder.state.name,
                },
              );

              if (parentTruckId.isNotEmpty) {
                final existingRelated =
                    (parentTruckDoc?['relatedInvoiceIds'] as List<dynamic>?)
                            ?.map((e) => e.toString().trim())
                            .where((e) => e.isNotEmpty)
                            .toList() ??
                        <String>[];
                if (!existingRelated.contains(invoiceOrder.id)) {
                  existingRelated.add(invoiceOrder.id);
                }
                await _firestore.saveDocument(
                  collectionId: ordersCollectionId,
                  docId: parentTruckId,
                  data: {
                    'relatedInvoiceIds': existingRelated,
                    'rentacarInvoiceId': invoiceOrder.id,
                    'lastUpdated': nowIso,
                  },
                );
              }

              // 処理が成功したらメールを既読にする
              if (!(await AssetLoader.isDebug())) {
                await _gmail.markAsRead(message.id!);
                print('Marked email ${message.id} as read.');
              }

              orders.add(invoiceOrder);
            } catch (e, stackTrace) {
              print('Error processing attachment for email ${message.id}: $e');
              print(stackTrace);
              await GASNotifyService.notifyErrorToGas(
                  'Failed to process invoice from email ${message.id}: $e');
            }
          }
        }
      }
      if (await tmp.exists()) {
        await tmp.delete(recursive: true);
        print('Cleaned up temporary directory: ${tmp.path}');
      }
    } catch (e, stackTrace) {
      print('An error occurred during the invoice sync workflow: $e');
      print(stackTrace);
      await GASNotifyService.notifyErrorToGas(
          'Critical error in invoice sync workflow: $e');
    }
  }
}
