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

  /// [App] インスタンスを生成する。
  ///
  /// - [_appService]: 請求書同期ワークフローを実行するサービス。
  /// - [_rentACarWorkflow]: レンタカー予約同期ワークフロー。
  /// - [_paymentSyncWorkflow]: 入金照合ワークフロー。
  /// - [_drivePdfReconnectWorkflow]: Google Drive 上の PDF 再接続・再リンクワークフロー。
  /// - [_firestore]: Firestore へのアクセスを提供するサービス。
  /// - [_line]: LINE 通知送信を行うサービス。
  App(
    this._appService,
    this._rentACarWorkflow,
    this._paymentSyncWorkflow,
    this._drivePdfReconnectWorkflow,
    this._firestore,
    this._line,
  );

  /// 各サービスおよびワークフローを非同期で初期化し、[App] インスタンスを生成する。
  ///
  /// 戻り値: 初期化済みの [App] インスタンス。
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

  /// 請求書メールの取得・PDF 解析・Firestore 登録を行う請求書同期ワークフローを実行する。
  Future<void> runInvoiceSyncWorkflow() => _appService.runInvoiceSyncWorkflow();

  /// ニッポンレンタカーの予約メールを解析して Firestore とスプレッドシートへ反映するワークフローを実行する。
  Future<void> runRentACarWorkflow() => _rentACarWorkflow.run();

  /// 入金お知らせメールと未払い注文を照合し、支払済み状態を更新するワークフローを実行する。
  ///
  /// - [mailQuery]: 検索対象の Gmail クエリ。未指定時はワークフロー既定のクエリを使用する。
  Future<void> runPaymentSyncWorkflow({String? mailQuery}) =>
      _paymentSyncWorkflow.run(mailQuery: mailQuery);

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

  /// Google Drive 上の PDF ファイルを再解析し、Firestore の請求書・注文データへ再接続するワークフローを実行する。
  ///
  /// - [folderId]: 走査対象とする Google Drive フォルダ ID。未指定時は設定値を使用する。
  /// - [invoicesCollectionId]: 請求書を保存する Firestore コレクション ID。未指定時は設定値を使用する。
  /// - [dryRun]: `true` の場合は書き込みを行わず検証のみを実行する。
  /// - [generateWatermarkImage]: 透かし入り画像を生成してアップロードするかどうか。
  /// - [markAsLineSent]: 登録済みデータに LINE 送信済みフラグを付与するかどうか。
  /// - [verifyPdfPrices]: PDF から抽出した金額の整合性検証を行うかどうか。
  /// 戻り値: 再接続処理の結果サマリー（[ReconnectSummary]）。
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

  /// 既存の注文データと Google Drive 上の PDF 請求書を再リンクするフローを実行する。
  ///
  /// - [folderId]: 走査対象とする Google Drive フォルダ ID。未指定時は設定値を使用する。
  /// - [invoicesCollectionId]: 請求書コレクションの ID。未指定時は設定値を使用する。
  /// - [dryRun]: `true` の場合は Firestore への更新を行わず検証のみを実行する。
  /// 戻り値: 再リンク処理の結果サマリー（[RelinkExistingOrdersSummary]）。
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

  /// Firestore 上の未送信（`isLineSent == false`）の [OrderCapsule] をまとめて LINE 送信する。
  ///
  /// 注文コレクションおよび請求書コレクションから未送信レコードを取得し、
  /// URL や背景色（`BGColor`）が未設定または不正な場合は補完したうえで通知する。
  /// デバッグモード以外では送信成功したレコードに `isLineSent: true` および補完値を書き戻す。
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

/// サーバーバッチ処理のエントリーポイント。
///
/// [App] を初期化したのち、請求書同期・レンタカー予約同期・入金同期・未送信 LINE 通知の各ワークフローを順に実行する。
Future<void> main() async {
  final app = await App.create();
  await app.runInvoiceSyncWorkflow();
  await app.runRentACarWorkflow();
  await app.runPaymentSyncWorkflow();
  await app.sendUnsentOrders();
}
