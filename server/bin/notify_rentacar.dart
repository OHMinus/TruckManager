import 'package:truck_manager/services/mail.dart';
import 'package:truck_manager/rentacar_workflow.dart';
import 'package:truck_manager/services/firestore_service.dart';
import 'package:truck_manager/services/asset_loader.dart';
import 'package:truck_manager/services/spread_sheet.dart';

/// レンタカー予約通知ワークフローを実行する CLI エントリーポイント。
///
/// Gmail・Firestore・Google スプレッドシートの各サービスを初期化し、
/// [RentACarWorkflow.run] を呼び出して通知処理を実行する。
Future<void> main() async {
  print('Starting Rent-a-car notification endpoint...');
  try {
    final gmailService = GmailServiceImpl();
    await gmailService.initialize();
    String collection = await AssetLoader.readAsset('FIRESTORE_DB_NAME');
    final firestoreService = await FirestoreService.create(collection);
    final spreadsheet = await SpreadSheetService.create();

    final workflow = RentACarWorkflow(gmailService, firestoreService, spreadsheet);
    await workflow.run();
    print('Rent-a-car notification endpoint finished successfully.');
  } catch (e, stackTrace) {
    print('Critical error in Rent-a-car notification endpoint: $e');
    print(stackTrace);
  }
}
