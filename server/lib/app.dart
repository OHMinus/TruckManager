import 'package:googleapis/firestore/v1.dart';
import 'package:shared/capsules.dart';
import 'package:truck_manager/services/pdf_service.dart';
import 'package:truck_manager/services/firestore_service.dart';
import 'package:truck_manager/services/color.dart';
import 'package:truck_manager/services/line.dart';
import 'package:truck_manager/services/notify.dart';
import 'package:truck_manager/services/asset_loader.dart';
import 'package:truck_manager/services/gdrive_service.dart';
import 'package:truck_manager/services/mail.dart';
import 'package:truck_manager/services/spread_sheet.dart';
import 'package:truck_manager/truck_manager.dart';
import 'package:truck_manager/rentacar_workflow.dart';
import 'package:truck_manager/payment_sync_workflow.dart';
import 'package:truck_manager/drive_pdf_reconnect_workflow.dart';

class App {
  final AppService _appService;
  final RentACarWorkflow _rentACarWorkflow;
  final PaymentSyncWorkflow _paymentSyncWorkflow;
  final DrivePdfReconnectWorkflow _drivePdfReconnectWorkflow;
  final FirestoreService _firestore;
  final LineNotifyService _line;

  App(
    this._appService,
    this._rentACarWorkflow,
    this._paymentSyncWorkflow,
    this._drivePdfReconnectWorkflow,
    this._firestore,
    this._line,
  );

  static Future<App> create() async {
    // 各サービスを非同期で初期化
    String collection = await AssetLoader.readAsset('FIRESTORE_DB_NAME');
    final pdf = await PdfService.create();
    final drive = await GDriveService.create();
    final firestore = await FirestoreService.create(collection);
    final line = await LineNotifyService.create();
    final gmail = GmailServiceImpl();
    final spreadsheet = await SpreadSheetService.create();
    await gmail.initialize();

    // AppServiceにすべてのサービスを渡して初期化
    final appService =
        AppService(pdf, drive, firestore, gmail, spreadsheet);

    final rentACarWorkflow =
        RentACarWorkflow(gmail, firestore, spreadsheet);
    final paymentSyncWorkflow =
        PaymentSyncWorkflow(gmail, firestore, line: line);
    final drivePdfReconnectWorkflow = DrivePdfReconnectWorkflow(
      drive,
      firestore,
      pdf,
      spreadsheet: spreadsheet,
      gmail: gmail,
    );

    return App(
      appService,
      rentACarWorkflow,
      paymentSyncWorkflow,
      drivePdfReconnectWorkflow,
      firestore,
      line,
    );
  }

  // AppServiceのメソッドを呼び出す
  Future<void> runInvoiceSyncWorkflow() => _appService.runInvoiceSyncWorkflow();
  Future<void> runRentACarWorkflow() => _rentACarWorkflow.run();
  Future<void> runPaymentSyncWorkflow({String? mailQuery}) =>
      _paymentSyncWorkflow.run(mailQuery: mailQuery);
  Future<String> _readAssetOrDefault(String key, String fallback) async {
    try {
      return await AssetLoader.readAsset(key);
    } catch (_) {
      return fallback;
    }
  }

  Future<ReconnectSummary> runDrivePdfReconnectWorkflow({
    String? folderId,
    String? invoicesCollectionId,
    bool dryRun = false,
    bool generateWatermarkImage = true,
    bool markAsLineSent = true,
    bool verifyPdfPrices = true,
  }) =>
      _drivePdfReconnectWorkflow.run(
        folderId: folderId,
        invoicesCollectionId: invoicesCollectionId,
        dryRun: dryRun,
        generateWatermarkImage: generateWatermarkImage,
        markAsLineSent: markAsLineSent,
        verifyPdfPrices: verifyPdfPrices,
      );

  Future<RelinkExistingOrdersSummary> runDriveRelinkExistingOrdersFlow({
    String? folderId,
    String? invoicesCollectionId,
    bool dryRun = false,
  }) =>
      _drivePdfReconnectWorkflow.runRelinkExistingOrdersFlow(
        folderId: folderId,
        invoicesCollectionId: invoicesCollectionId,
        dryRun: dryRun,
      );

  /// Firestore 上の未送信（isLineSent == false）の OrderCapsule をまとめて LINE 送信する
  Future<void> sendUnsentOrders() async {
    try {
      final ordersCollectionId =
          await AssetLoader.readAsset('FIRESTORE_COLLECTION');
      final invoicesCollectionId = await _readAssetOrDefault(
          'FIRESTORE_INVOICES_COLLECTION', 'invoices');
      final filter = Filter(
        fieldFilter: FieldFilter(
          field: FieldReference(fieldPath: 'isLineSent'),
          op: 'EQUAL',
          value: Value(booleanValue: false),
        ),
      );

      final collectionByOrderId = <String, String>{};
      final combinedById = <String, OrderCapsule>{};

      for (final col in <String>{ordersCollectionId, invoicesCollectionId}) {
        try {
          final docs = await _firestore.queryDocuments(
            collectionId: col,
            filter: filter,
          );
          for (final doc in docs) {
            final order = OrderCapsule.fromJson(doc);
            if (order.id.isEmpty || order.isLineSent) continue;
            combinedById[order.id] = order;
            collectionByOrderId[order.id] = col;
          }
        } catch (e) {
          print('Error querying unsent orders from "$col": $e');
        }
      }

      final unsentOrders = combinedById.values.toList();
      if (unsentOrders.isEmpty) {
        print('No unsent orders found for LINE notification.');
        return;
      }

      // BGColor・URL が未設定・不正なカプセル（例: Web から登録した領収書や登録者不明のインボイス等）を補完する
      final baseUrl = await _readAssetOrDefault('BASE_URL', '');
      final colorService = ColorService(_firestore);
      final backfilledBgColors = <String, String>{};
      final backfilledUrls = <String, String>{};
      final parentDocCache = <String, Map<String, dynamic>?>{};

      for (final order in unsentOrders) {
        if (!LineNotifyService.isValidFlexUri(order.url) &&
            order.id.trim().isNotEmpty) {
          final resolvedUrl = LineNotifyService.resolveOrderUrl(
            currentUrl: order.url,
            baseUrl: baseUrl,
            orderId: order.id,
          );
          if (LineNotifyService.isValidFlexUri(resolvedUrl)) {
            order.url = resolvedUrl;
            backfilledUrls[order.id] = resolvedUrl;
          }
        }

        if (ColorService.isValidHexColor(order.BGColor)) {
          continue;
        }
        String? parentBGColor;
        String? parentReserver;
        final parentId = order.parentOrderId.trim();
        if (parentId.isNotEmpty) {
          final parentInMemory = combinedById[parentId];
          if (parentInMemory != null) {
            parentBGColor = parentInMemory.BGColor;
            parentReserver = parentInMemory.reserver;
          } else {
            if (!parentDocCache.containsKey(parentId)) {
              try {
                parentDocCache[parentId] = await _firestore.getDocument(
                  collectionId: ordersCollectionId,
                  docId: parentId,
                );
              } catch (_) {
                parentDocCache[parentId] = null;
              }
            }
            final parentDoc = parentDocCache[parentId];
            parentBGColor = parentDoc?['BGColor']?.toString();
            parentReserver = parentDoc?['reserver']?.toString();
          }
        }

        order.BGColor = await colorService.resolveOrderBGColor(
          order,
          parentBGColor: parentBGColor,
          parentReserver: parentReserver,
        );
        backfilledBgColors[order.id] = order.BGColor;
      }

      final sentOrders = await _line.SendUnsentOrders(unsentOrders);

      if (await AssetLoader.isDebug()) {
        print('Sent orders: ${sentOrders.map((o) => o.id).toList()}');
      }else {
      
        for (final sentOrder in sentOrders) {
          if (sentOrder.id.isNotEmpty) {
            final targetCol =
                collectionByOrderId[sentOrder.id] ?? ordersCollectionId;
            await _firestore.saveDocument(
              collectionId: targetCol,
              docId: sentOrder.id,
              data: {
                'isLineSent': true,
                if (backfilledBgColors.containsKey(sentOrder.id))
                  'BGColor': backfilledBgColors[sentOrder.id],
                if (backfilledUrls.containsKey(sentOrder.id))
                  'url': backfilledUrls[sentOrder.id],
              },
            );
          }
        }
      }
    } catch (e, stackTrace) {
      print('Error in sendUnsentOrders: $e');
      print(stackTrace);
      await GASNotifyService.notifyErrorToGas('Error in sendUnsentOrders: $e');
    }
  }
}

Future<void> main() async {
  final app = await App.create();
  await app.runInvoiceSyncWorkflow();
  await app.runRentACarWorkflow();
  await app.runPaymentSyncWorkflow();
  await app.sendUnsentOrders();
}
