import 'package:googleapis/firestore/v1.dart';
import 'package:shared/capsules.dart';
import 'package:truck_manager/services/pdf_service.dart';
import 'package:truck_manager/services/firestore_service.dart';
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
    String _collection = await AssetLoader.readAsset('FIRESTORE_DB_NAME');
    final pdf = await PdfService.create();
    final drive = await GDriveService.create();
    final firestore = await FirestoreService.create(_collection);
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
  Future<ReconnectSummary> runDrivePdfReconnectWorkflow({
    String? folderId,
    bool dryRun = false,
    bool generateWatermarkImage = true,
    bool markAsLineSent = true,
  }) =>
      _drivePdfReconnectWorkflow.run(
        folderId: folderId,
        dryRun: dryRun,
        generateWatermarkImage: generateWatermarkImage,
        markAsLineSent: markAsLineSent,
      );

  Future<RelinkExistingOrdersSummary> runDriveRelinkExistingOrdersFlow({
    String? folderId,
    bool dryRun = false,
  }) =>
      _drivePdfReconnectWorkflow.runRelinkExistingOrdersFlow(
        folderId: folderId,
        dryRun: dryRun,
      );

  /// Firestore 上の未送信（isLineSent == false）の OrderCapsule をまとめて LINE 送信する
  Future<void> sendUnsentOrders() async {
    try {
      final collectionId = await AssetLoader.readAsset('FIRESTORE_COLLECTION');
      final filter = Filter(
        fieldFilter: FieldFilter(
          field: FieldReference(fieldPath: 'isLineSent'),
          op: 'EQUAL',
          value: Value(booleanValue: false),
        ),
      );

      final docs = await _firestore.queryDocuments(
        collectionId: collectionId,
        filter: filter,
      );

      if (docs.isEmpty) {
        print('No unsent orders found for LINE notification.');
        return;
      }

      final unsentOrders = docs
          .map((doc) => OrderCapsule.fromJson(doc))
          .where((order) => !order.isLineSent)
          .toList();
      final sentOrders = await _line.SendUnsentOrders(unsentOrders);

      for (final sentOrder in sentOrders) {
        if (sentOrder.id.isNotEmpty) {
          await _firestore.saveDocument(
            collectionId: collectionId,
            docId: sentOrder.id,
            data: {'isLineSent': true},
          );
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
