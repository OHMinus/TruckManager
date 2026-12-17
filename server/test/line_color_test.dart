import 'dart:convert';
import 'dart:io';

import 'package:googleapis/firestore/v1.dart';
import 'package:shared/capsules.dart';
import 'package:test/test.dart';
import 'package:truck_manager/services/color.dart';
import 'package:truck_manager/services/firestore_service.dart';
import 'package:truck_manager/services/line.dart';

class _FakeFirestoreService extends FirestoreService {
  final Map<String, Map<String, Map<String, dynamic>>> store;

  /// インメモリのドキュメントマップを指定してフェイク Firestore サービスを初期化する。
  ///
  /// - [store]: コレクションIDをキーとするテスト用ドキュメントストア。
  _FakeFirestoreService(this.store) : super(null, 'test-project', '(default)');

  /// 指定されたコレクションとドキュメントIDに一致するドキュメントを取得する。
  ///
  /// - [collectionId]: コレクションID。
  /// - [docId]: ドキュメントID。
  /// 戻り値: 該当ドキュメントのマップ、存在しない場合は `null`。
  @override
  Future<Map<String, dynamic>?> getDocument({
    required String collectionId,
    required String docId,
  }) async {
    return store[collectionId]?[docId];
  }

  /// 文字列フィールド等値フィルタに一致するドキュメントをインメモリストアから検索する。
  ///
  /// - [collectionId]: 検索対象のコレクションID。
  /// - [filter]: フィールド等値フィルタ。
  /// - [limit]: 取得件数の上限。
  /// 戻り値: 条件に一致したドキュメントのマップリスト。
  @override
  Future<List<Map<String, dynamic>>> queryDocuments({
    required String collectionId,
    required Filter filter,
    int? limit,
  }) async {
    final docs = store[collectionId]?.values ?? const Iterable.empty();
    final fieldPath = filter.fieldFilter?.field?.fieldPath;
    final targetVal = filter.fieldFilter?.value?.stringValue;
    if (fieldPath == null || targetVal == null) return [];
    final matched = docs.where((d) => d[fieldPath]?.toString() == targetVal).toList();
    if (limit != null && matched.length > limit) {
      return matched.sublist(0, limit);
    }
    return matched;
  }
}

/// LINE 通知の正規化・バブル生成および色解決ロジックの単体テストを実行する。
void main() {
  group('LineNotifyService.normalizeBackgroundColor', () {
    test('returns fallback for empty, whitespace, or invalid hex values', () {
      expect(LineNotifyService.normalizeBackgroundColor(''), '#27ACB2');
      expect(LineNotifyService.normalizeBackgroundColor('   '), '#27ACB2');
      expect(LineNotifyService.normalizeBackgroundColor(null), '#27ACB2');
      expect(LineNotifyService.normalizeBackgroundColor('# '), '#27ACB2');
      expect(LineNotifyService.normalizeBackgroundColor('##27ACB2'), '#27ACB2');
      expect(LineNotifyService.normalizeBackgroundColor('ZZZZZZ'), '#27ACB2');
      expect(LineNotifyService.normalizeBackgroundColor('12345'), '#27ACB2');
    });

    test('normalizes valid 6-digit and 8-digit hex colors with or without #', () {
      expect(LineNotifyService.normalizeBackgroundColor('27acb2'), '#27ACB2');
      expect(LineNotifyService.normalizeBackgroundColor('#27acb2'), '#27ACB2');
      expect(LineNotifyService.normalizeBackgroundColor(' 9fd8e36e '), '#9FD8E36E');
    });
  });

  group('LineNotifyService.normalizePercentage', () {
    test('returns fallback for empty or invalid percentage values', () {
      expect(LineNotifyService.normalizePercentage('', fallback: '75%'), '75%');
      expect(LineNotifyService.normalizePercentage(' ', fallback: '50%'), '50%');
      expect(LineNotifyService.normalizePercentage('120%', fallback: '75%'), '75%');
      expect(LineNotifyService.normalizePercentage('abc', fallback: '0%'), '0%');
    });

    test('accepts valid 0%-100% values', () {
      expect(LineNotifyService.normalizePercentage('0%'), '0%');
      expect(LineNotifyService.normalizePercentage(' 75% '), '75%');
      expect(LineNotifyService.normalizePercentage('100%'), '100%');
    });
  });

  group('LineNotifyService.isValidFlexUri', () {
    test('validates http/https URLs only', () {
      expect(LineNotifyService.isValidFlexUri('https://example.com/order/1'), isTrue);
      expect(LineNotifyService.isValidFlexUri('http://example.com'), isTrue);
      expect(LineNotifyService.isValidFlexUri(''), isFalse);
      expect(LineNotifyService.isValidFlexUri('   '), isFalse);
      expect(LineNotifyService.isValidFlexUri('/order/1'), isFalse);
      expect(LineNotifyService.isValidFlexUri('javascript:alert(1)'), isFalse);
    });
  });

  group('LineNotifyService.resolveOrderUrl', () {
    test('normalizes base URL by removing trailing slashes', () {
      expect(
        LineNotifyService.normalizeBaseUrl('https://example.app///'),
        'https://example.app',
      );
      expect(LineNotifyService.normalizeBaseUrl('not-a-url'), '');
      expect(LineNotifyService.normalizeBaseUrl(''), '');
    });

    test('preserves valid existing url', () {
      expect(
        LineNotifyService.resolveOrderUrl(
          currentUrl: 'https://custom.app/order/abc',
          baseUrl: 'https://example.app',
          orderId: 'abc',
        ),
        'https://custom.app/order/abc',
      );
    });

    test('builds url from baseUrl and orderId when currentUrl is empty or invalid', () {
      expect(
        LineNotifyService.resolveOrderUrl(
          currentUrl: '',
          baseUrl: 'https://example.app/',
          orderId: 'receipt-123',
        ),
        'https://example.app/order/receipt-123',
      );
      expect(
        LineNotifyService.resolveOrderUrl(
          currentUrl: '/order/receipt-123',
          baseUrl: 'https://example.app',
          orderId: 'receipt-123',
        ),
        'https://example.app/order/receipt-123',
      );
    });

    test('returns empty string when neither currentUrl nor baseUrl/orderId is usable', () {
      expect(
        LineNotifyService.resolveOrderUrl(
          currentUrl: '',
          baseUrl: '',
          orderId: 'receipt-123',
        ),
        '',
      );
      expect(
        LineNotifyService.resolveOrderUrl(
          currentUrl: '',
          baseUrl: 'https://example.app',
          orderId: '',
        ),
        '',
      );
    });
  });

  group('LineNotifyService.buildOrderBubble', () {
    late String bubbleBaseStr;

    setUpAll(() async {
      final templateStr = await File('assets/template.json').readAsString();
      final fullTemplate = jsonDecode(templateStr) as Map<String, dynamic>;
      bubbleBaseStr = jsonEncode(fullTemplate['contents'][0]);
    });

    test('issues uri button for receipt invoice when url is empty but baseUrl is provided', () {
      final receipt = OrderCapsule(
        id: 'rcpt-001',
        capsuleType: 'invoice',
        state: State.paid,
        percentage: '100%',
        date: '2026-12-17',
        price: '12000',
        objectName: 'ENEOS 領収書',
        reserver: '田中',
        BGColor: '27ACB2',
        url: '',
      );

      final bubble = LineNotifyService.buildOrderBubble(
        receipt,
        bubbleBaseStr,
        baseUrl: 'https://cuwo-order-manager.web.app/',
      );

      final bodyContents = bubble['body']['contents'] as List<dynamic>;
      final buttons = bodyContents.where((e) => e['type'] == 'button').toList();
      expect(buttons, hasLength(1));
      expect(
        buttons.first['action']['uri'],
        'https://cuwo-order-manager.web.app/order/rcpt-001',
      );
      expect(bubble['header']['backgroundColor'], '#27ACB2');
    });

    test('removes button and separator when both url and baseUrl are missing', () {
      final receipt = OrderCapsule(
        id: 'rcpt-002',
        capsuleType: 'invoice',
        state: State.paid,
        date: '2026-12-17',
        price: '5000',
        objectName: '領収書',
        url: '',
      );

      final bubble = LineNotifyService.buildOrderBubble(
        receipt,
        bubbleBaseStr,
        baseUrl: '',
      );

      final bodyContents = bubble['body']['contents'] as List<dynamic>;
      expect(bodyContents.any((e) => e['type'] == 'button'), isFalse);
      expect(bodyContents.any((e) => e['type'] == 'separator'), isFalse);
    });
  });

  group('HSL', () {
    test('always generates valid 6-char hex RGB strings with getIdealLightness', () {
      final hexPattern = RegExp(r'^[0-9A-F]{6}$');
      for (final input in ['27ACB2', '#FF5500', '333333', '000000', 'FFFFFF', '']) {
        for (final state in State.values) {
          final order = OrderCapsule(state: state);
          final hsl = HSL.FromRGBSt(input);
          hsl.L = order.getIdealLightness();
          final rgb = hsl.ToRGBSt();
          expect(hexPattern.hasMatch(rgb), isTrue,
              reason: 'input=$input state=$state produced $rgb');
        }
      }
    });
  });

  group('ColorService.resolveOrderBGColor', () {
    final hexPattern = RegExp(r'^[0-9A-F]{6}$');

    test('preserves already valid BGColor', () async {
      final fs = _FakeFirestoreService({});
      final service = ColorService(fs);
      final order = OrderCapsule(
        id: 'inv1',
        capsuleType: 'invoice',
        state: State.unpaid,
        BGColor: '#27acb2',
      );
      expect(await service.resolveOrderBGColor(order), '27ACB2');
    });

    test('resolves color from reserver name when email is missing', () async {
      final fs = _FakeFirestoreService({
        'user': {
          'u1': {'name': '田中', 'address': 'tanaka@example.com', 'color': 'FF0000'},
          'default': {'name': 'default', 'color': '00FF00'},
        },
      });
      final service = ColorService(fs);
      final order = OrderCapsule(
        id: 'inv2',
        capsuleType: 'invoice',
        state: State.unpaid,
        reserver: '田中',
        BGColor: '',
      );
      final resolved = await service.resolveOrderBGColor(order);
      expect(hexPattern.hasMatch(resolved), isTrue);

      final expectedHsl = HSL.FromRGBSt('FF0000');
      expectedHsl.L = order.getIdealLightness();
      expect(resolved, expectedHsl.ToRGBSt());
    });

    test('falls back to parentBGColor when no user matches', () async {
      final fs = _FakeFirestoreService({
        'user': {
          'default': {'name': 'default', 'color': '00FF00'},
        },
      });
      final service = ColorService(fs);
      final order = OrderCapsule(
        id: 'inv3',
        capsuleType: 'invoice',
        state: State.unpaid,
        reserver: '',
        BGColor: '',
      );
      final resolved = await service.resolveOrderBGColor(
        order,
        parentBGColor: '0000FF',
      );
      final expectedHsl = HSL.FromRGBSt('0000FF');
      expectedHsl.L = order.getIdealLightness();
      expect(resolved, expectedHsl.ToRGBSt());
    });

    test('falls back to user/default when invoice has no registrant or parent', () async {
      final fs = _FakeFirestoreService({
        'user': {
          'default': {'name': 'default', 'color': '27ACB2'},
        },
      });
      final service = ColorService(fs);
      final order = OrderCapsule(
        id: 'inv4',
        capsuleType: 'invoice',
        state: State.unpaid,
        reserver: '',
        BGColor: '',
      );
      final resolved = await service.resolveOrderBGColor(order);
      final expectedHsl = HSL.FromRGBSt('27ACB2');
      expectedHsl.L = order.getIdealLightness();
      expect(resolved, expectedHsl.ToRGBSt());
    });

    test('returns valid fallback even when user collection is completely empty', () async {
      final fs = _FakeFirestoreService({});
      final service = ColorService(fs);
      final order = OrderCapsule(
        id: 'inv5',
        capsuleType: 'invoice',
        state: State.unknown,
        reserver: '',
        BGColor: '',
      );
      final resolved = await service.resolveOrderBGColor(order);
      expect(hexPattern.hasMatch(resolved), isTrue);
    });
  });

  group('OrderCapsule.toJson', () {
    test('preserves BGColor', () {
      final order = OrderCapsule(id: 'o1', BGColor: '27ACB2');
      expect(order.toJson()['BGColor'], '27ACB2');
    });
  });
}
