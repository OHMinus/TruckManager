import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:dart/pages/usage_history_splitter_page.dart';
import 'package:dart/services/ai_service.dart';
import 'package:dart/services/firestore_service.dart';
import 'package:dart/services/watermark_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared/capsules.dart' as model;

/// テスト用の単色・帯付きサンプル PNG 画像バイト列を生成する。
///
/// - [width]: 生成する画像の幅（ピクセル）。
/// - [height]: 生成する画像の高さ（ピクセル）。
/// 戻り値: PNG 形式でエンコードされた画像バイト列。
Future<Uint8List> _createSamplePng(int width, int height) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(
    recorder,
    Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
  );
  canvas.drawRect(
    Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    Paint()..color = const Color(0xFFFFFFFF),
  );
  canvas.drawRect(
    Rect.fromLTWH(0, height * 0.55, width.toDouble(), height * 0.2),
    Paint()..color = const Color(0xFFEA580C),
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return byteData!.buffer.asUint8List();
}

/// PNG 画像バイト列をデコードして画像サイズを取得する。
///
/// - [bytes]: デコード対象の PNG 画像バイト列。
/// 戻り値: デコードされた画像の幅・高さを表す [Size]。
Future<Size> _decodePngSize(Uint8List bytes) async {
  final codec = await ui.instantiateImageCodec(bytes);
  final frame = await codec.getNextFrame();
  final size = Size(frame.image.width.toDouble(), frame.image.height.toDouble());
  frame.image.dispose();
  codec.dispose();
  return size;
}

/// テスト用のサンプル注文レコード一覧を返す。
///
/// 戻り値: トラック注文 1 件を含む [OrderRecord] のリスト。
List<OrderRecord> _sampleOrders() {
  return [
    OrderRecord(
      id: 'truck-1',
      capsule: model.OrderCapsule(
        id: 'truck-1',
        objectName: '東京現場 機材運搬',
        date: '2026-12-05',
        price: '45000',
        state: model.State.paid,
        capsuleType: 'truck',
      ),
      raw: const {
        'id': 'truck-1',
        'objectName': '東京現場 機材運搬',
        'date': '2026-12-05',
        'price': '45000',
        'state': 'paid',
        'capsuleType': 'truck',
      },
    ),
  ];
}

/// 利用履歴分割登録機能（座標パース・JSON抽出・画像切り抜き・画面表示）のテストを実行する。
void main() {
  group('NormalizedCropRect.fromBox2d', () {
    test('parses 0..1000 integer coordinates with vertical padding and full-width snap', () {
      final rect = NormalizedCropRect.fromBox2d([600, 20, 800, 980]);
      expect(rect, isNotNull);
      expect(rect!.left, 0.0);
      expect(rect.right, 1.0);
      expect(rect.top, closeTo(0.594, 0.001));
      expect(rect.bottom, closeTo(0.806, 0.001));
    });

    test('parses 0..1 float coordinates and clamps padding safely', () {
      final rect = NormalizedCropRect.fromBox2d([0.0, 0.15, 0.30, 0.85]);
      expect(rect, isNotNull);
      expect(rect!.top, 0.0);
      expect(rect.bottom, closeTo(0.306, 0.001));
      expect(rect.left, closeTo(0.15, 0.001));
      expect(rect.right, closeTo(0.85, 0.001));
    });

    test('returns null for degenerate or malformed boxes', () {
      expect(NormalizedCropRect.fromBox2d(null), isNull);
      expect(NormalizedCropRect.fromBox2d([100, 100, 200]), isNull);
      expect(NormalizedCropRect.fromBox2d([500, 100, 505, 900]), isNull);
      expect(NormalizedCropRect.fromBox2d([100, 500, 400, 510]), isNull);
    });
  });

  group('UsageHistoryExtractionResult.fromJson', () {
    test('parses ENEOS usage history entries with year-less dates and filters 0-amount items', () {
      final json = {
        'contextYear': 2026,
        'contextMonth': 12,
        'serviceName': 'ENEOS',
        'entries': [
          {
            'date': '12月05日 (土)',
            'amount': '663円',
            'company': '',
            'category': '給油',
            'detail': '軽油 / 4.39L',
            'memo': '5円/Lアプリ限定クーポン',
            'box_2d': [595, 0, 805, 1000],
          },
          {
            'date': '2026/12/05',
            'amount': 714,
            'company': 'ENEOS',
            'category': '給油',
            'detail': '軽油 / 4.73L',
            'memo': '5円/Lアプリ限定クーポン',
            'box_2d': [805, 0, 995, 1000],
          },
          {
            'date': '12月05日',
            'amount': 0,
            'company': 'ENEOS',
          },
        ],
      };

      final result = UsageHistoryExtractionResult.fromJson(json);
      expect(result.contextYear, 2026);
      expect(result.contextMonth, 12);
      expect(result.serviceName, 'ENEOS');
      expect(result.entries, hasLength(2));

      final first = result.entries[0];
      expect(first.date, '2026-12-05');
      expect(first.amount, 663);
      expect(first.company, 'ENEOS');
      expect(first.objectName, 'ENEOS 給油（軽油 / 4.39L）');
      expect(first.memo, '5円/Lアプリ限定クーポン');
      expect(first.cropRect, isNotNull);

      final second = result.entries[1];
      expect(second.date, '2026-12-05');
      expect(second.amount, 714);
      expect(second.objectName, 'ENEOS 給油（軽油 / 4.73L）');
    });
  });

  group('WatermarkService cropImage & buildReceiptImage', () {
    testWidgets('crops a row region and appends receipt footer below the cropped image',
        (tester) async {
      late Uint8List croppedBytes;
      late Uint8List receiptBytes;

      await tester.runAsync(() async {
        final service = WatermarkService();
        final samplePng = await _createSamplePng(400, 800);

        croppedBytes = await service.cropImage(
          imageBytes: samplePng,
          normalizedRect: const Rect.fromLTRB(0.0, 0.55, 1.0, 0.75),
        );
        final croppedSize = await _decodePngSize(croppedBytes);
        expect(croppedSize.width, 400);
        expect(croppedSize.height, 160);

        receiptBytes = await service.buildReceiptImage(
          imageBytes: samplePng,
          normalizedCropRect: const Rect.fromLTRB(0.0, 0.55, 1.0, 0.75),
          lines: const [
            '種別: 領収書',
            '日付: 2026-12-05  金額: ¥663',
            '発行: ENEOS',
          ],
        );
        final receiptSize = await _decodePngSize(receiptBytes);
        expect(receiptSize.width, 400);
        expect(receiptSize.height, greaterThan(croppedSize.height));
      });
    });
  });

  group('UsageHistorySplitterPage widget tests', () {
    testWidgets('renders empty state cleanly on mobile (375x667)',
        (tester) async {
      tester.view.physicalSize = const Size(375, 667);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          home: UsageHistorySplitterPage(
            initialDate: '2026-12-05',
            loadOrdersOverride: () async => _sampleOrders(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('利用履歴から領収書を分割登録'), findsOneWidget);
      expect(find.text('ギャラリーから選択（複数可）'), findsOneWidget);
      expect(find.text('手動で1件追加'), findsOneWidget);
    });

    testWidgets('renders populated split ENEOS entries cleanly on mobile (375x667)',
        (tester) async {
      tester.view.physicalSize = const Size(375, 667);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final entries = [
        const UsageHistoryEntry(
          date: '2026-12-05',
          amount: 663,
          company: 'ENEOS',
          category: '給油',
          detail: '軽油 / 4.39L',
          memo: '5円/Lアプリ限定クーポン',
          objectName: 'ENEOS 給油（軽油 / 4.39L）',
        ),
        const UsageHistoryEntry(
          date: '2026-12-05',
          amount: 714,
          company: 'ENEOS',
          category: '給油',
          detail: '軽油 / 4.73L',
          memo: '5円/Lアプリ限定クーポン',
          objectName: 'ENEOS 給油（軽油 / 4.73L）',
        ),
      ];

      await tester.pumpWidget(
        MaterialApp(
          home: UsageHistorySplitterPage(
            initialDate: '2026-12-05',
            loadOrdersOverride: () async => _sampleOrders(),
            initialEntriesForTest: entries,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('¥663'), findsOneWidget);
      expect(find.text('¥714'), findsOneWidget);
      expect(find.text('ENEOS 給油（軽油 / 4.39L）'), findsOneWidget);
      expect(find.text('ENEOS 給油（軽油 / 4.73L）'), findsOneWidget);
      expect(find.text('選択合計: ¥1,377'), findsOneWidget);
      expect(find.text('選択中: 2 / 2 件'), findsOneWidget);
    });

    testWidgets('renders populated split entries cleanly on desktop (1280x800)',
        (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final entries = [
        const UsageHistoryEntry(
          date: '2026-12-05',
          amount: 663,
          company: 'ENEOS',
          objectName: 'ENEOS 給油（軽油 / 4.39L）',
        ),
      ];

      await tester.pumpWidget(
        MaterialApp(
          home: UsageHistorySplitterPage(
            loadOrdersOverride: () async => _sampleOrders(),
            initialEntriesForTest: entries,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('¥663'), findsOneWidget);
      expect(find.text('選択合計: ¥663'), findsOneWidget);
    });
  });
}
