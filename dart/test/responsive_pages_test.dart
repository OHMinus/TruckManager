import 'dart:async';

import 'package:dart/pages/calendar_page.dart';
import 'package:dart/pages/event_billing_page.dart';
import 'package:dart/services/firestore_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared/capsules.dart' as model;

/// レスポンシブ表示テスト用の [OrderRecord] を生成する。
///
/// - [id]: ドキュメントID。
/// - [objectName]: 行事名・案件名。
/// - [date]: 対象日付文字列。
/// - [price]: 金額文字列。
/// - [state]: 注文ステータス。
/// - [capsuleType]: カプセル種別（`'truck'` または `'invoice'`）。
/// 戻り値: 指定された情報を持つテスト用 [OrderRecord]。
OrderRecord _sampleRecord({
  required String id,
  required String objectName,
  required String date,
  required String price,
  required model.State state,
  String capsuleType = 'truck',
}) {
  final capsule = model.OrderCapsule(
    id: id,
    objectName: objectName,
    date: date,
    price: price,
    state: state,
    capsuleType: capsuleType,
  );
  return OrderRecord(
    id: id,
    capsule: capsule,
    raw: {
      'id': id,
      'objectName': objectName,
      'date': date,
      'price': price,
      'state': state.name,
      'capsuleType': capsuleType,
      if (capsuleType == 'invoice') 'totalAmount': int.tryParse(price) ?? 0,
    },
  );
}

/// 基準日時をもとにテスト用の注文レコード一覧を構築する。
///
/// - [now]: 当日および先月の日付算出に用いる基準日時。
/// 戻り値: テスト用 [OrderRecord] のリスト。
List<OrderRecord> _buildTestOrders(DateTime now) {
  String fmt(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  final today = DateTime(now.year, now.month, now.day);
  final lastMonth = DateTime(now.year, now.month - 1, 15);

  return [
    _sampleRecord(
      id: 'ord-1',
      objectName: '東京アリーナ公演（とても長いイベント名の表示確認テスト）',
      date: fmt(today),
      price: '45000',
      state: model.State.unpaid,
      capsuleType: 'truck',
    ),
    _sampleRecord(
      id: 'ord-2',
      objectName: '東京アリーナ公演（とても長いイベント名の表示確認テスト）',
      date: fmt(today),
      price: '15000',
      state: model.State.paid,
      capsuleType: 'invoice',
    ),
    _sampleRecord(
      id: 'ord-3',
      objectName: '大阪ホール搬入',
      date: fmt(lastMonth),
      price: '80000',
      state: model.State.paid,
      capsuleType: 'truck',
    ),
  ];
}

/// テスト対象ウィジェットをテスト用 [GoRouter] 付き [MaterialApp] でラップする。
///
/// - [home]: ルートパス `'/'` に表示するウィジェット。
/// 戻り値: ルーティング設定済みの [MaterialApp] ウィジェット。
Widget _wrapWithRouter(Widget home) {
  final router = GoRouter(
    routes: [
      GoRoute(
        path: '/',
        builder: (_, __) => home,
      ),
      GoRoute(
        path: '/event-billing',
        builder: (_, state) => EventBillingPage(
          initialStartDate: state.uri.queryParameters['start'],
          initialEndDate: state.uri.queryParameters['end'],
          ordersStream: Stream.value(_buildTestOrders(DateTime.now())),
        ),
      ),
      GoRoute(
        path: '/order/:id',
        builder: (_, state) => Scaffold(
          body: Text('Order ${state.pathParameters['id']}'),
        ),
      ),
      GoRoute(
        path: '/payment-history',
        builder: (_, __) => const Scaffold(body: Text('Payment History')),
      ),
      GoRoute(
        path: '/passbook-upload',
        builder: (_, __) => const Scaffold(body: Text('Passbook')),
      ),
      GoRoute(
        path: '/truck-new',
        builder: (_, __) => const Scaffold(body: Text('Truck New')),
      ),
      GoRoute(
        path: '/upload',
        builder: (_, __) => const Scaffold(body: Text('Upload')),
      ),
      GoRoute(
        path: '/usage-history-upload',
        builder: (_, __) => const Scaffold(body: Text('Usage History Upload')),
      ),
    ],
  );
  return MaterialApp.router(routerConfig: router);
}

/// カレンダー画面およびイベント別請求画面のレスポンシブウィジェットテストを実行する。
void main() {
  testWidgets('CalendarPage renders cleanly on mobile (375x667) without overflow',
      (tester) async {
    tester.view.physicalSize = const Size(375, 667);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final orders = _buildTestOrders(DateTime.now());
    await tester.pumpWidget(
      _wrapWithRouter(
        CalendarPage(
          ordersStream: Stream.value(orders),
          unmatchedCountStream: Stream.value(2),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('TruckManager'), findsOneWidget);
    expect(find.text('¥45,000'), findsWidgets);
    expect(find.text('¥60,000'), findsOneWidget);

    // Switch view mode to 未払い
    await tester.tap(find.text('未払い (1)'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.textContaining('東京アリーナ公演'), findsWidgets);

    // Open mobile FAB action sheet
    await tester.tap(find.byType(FloatingActionButton));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('請求書・領収書アップロード'), findsOneWidget);
    expect(find.text('利用履歴から領収書を分割登録'), findsOneWidget);
    expect(find.text('トラック領収書・更新'), findsOneWidget);
  });

  testWidgets('CalendarPage renders cleanly on desktop (1280x800) without overflow',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final orders = _buildTestOrders(DateTime.now());
    await tester.pumpWidget(
      _wrapWithRouter(
        CalendarPage(
          ordersStream: Stream.value(orders),
          unmatchedCountStream: Stream.value(1),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('イベント別・期間別'), findsOneWidget);
    expect(find.byType(FloatingActionButton), findsNothing);
  });

  testWidgets('EventBillingPage filters by period and Event Name on mobile',
      (tester) async {
    tester.view.physicalSize = const Size(375, 667);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final orders = _buildTestOrders(DateTime.now());
    await tester.pumpWidget(
      _wrapWithRouter(
        EventBillingPage(
          ordersStream: Stream.value(orders),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    // Default preset is 今月 -> 45,000 + 15,000 = 60,000
    expect(find.text('¥60,000'), findsWidgets);

    // Switch to 全期間 -> 60,000 + 80,000 = 140,000
    await tester.tap(find.text('全期間'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('¥140,000'), findsOneWidget);

    // Filter by Event Name
    await tester.enterText(find.byType(TextField), '大阪');
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('¥80,000'), findsWidgets);
  });

  testWidgets('EventBillingPage renders cleanly on desktop (1280x800)',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final orders = _buildTestOrders(DateTime.now());
    await tester.pumpWidget(
      _wrapWithRouter(
        EventBillingPage(
          initialPreset: 'allTime',
          ordersStream: Stream.value(orders),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('¥140,000'), findsOneWidget);
    expect(find.text('大阪ホール搬入'), findsWidgets);
  });
}
