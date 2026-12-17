import 'package:dart/services/firestore_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared/capsules.dart' as model;

/// テスト用の [OrderRecord] インスタンスを生成する。
///
/// - [id]: ドキュメントID。
/// - [date]: 対象日時文字列。
/// - [objectName]: 行事名・案件名。
/// - [price]: 金額文字列。
/// - [reserver]: 予約者名。
/// - [capsuleType]: カプセル種別（`'truck'` または `'invoice'`）。
/// - [state]: 注文ステータス。
/// - [extraRaw]: 生データマップに追加する任意フィールド。
/// 戻り値: 指定されたフィールドを持つテスト用 [OrderRecord]。
OrderRecord _makeOrderRecord({
  required String id,
  String date = '2026-12-10',
  String objectName = '年末イベント',
  String price = '32000',
  String reserver = '山田太郎',
  String capsuleType = 'truck',
  model.State state = model.State.unpaid,
  Map<String, dynamic> extraRaw = const {},
}) {
  final capsule = model.OrderCapsule(
    id: id,
    date: date,
    objectName: objectName,
    price: price,
    reserver: reserver,
    capsuleType: capsuleType,
    state: state,
  );
  return OrderRecord(
    id: id,
    capsule: capsule,
    raw: {
      'id': id,
      'date': date,
      'objectName': objectName,
      'price': price,
      'reserver': reserver,
      'capsuleType': capsuleType,
      'state': state.name,
      ...extraRaw,
    },
  );
}

/// Firestore 注文マージ・重複候補検出・URL解決ロジックの単体テストを実行する。
void main() {
  group('hasExactSameDateTime & hasExactSameDateTimeRaw', () {
    test('matches identical YYYY-MM-DD dates and equivalent formats', () {
      final a = _makeOrderRecord(id: 'a', date: '2026-12-10');
      final b = _makeOrderRecord(id: 'b', date: '2026-12-10');
      final c = _makeOrderRecord(id: 'c', date: '2026/12/10');
      final d = _makeOrderRecord(id: 'd', date: '2026年12月10日');

      expect(FirestoreService.hasExactSameDateTime(a, b), isTrue);
      expect(FirestoreService.hasExactSameDateTime(a, c), isTrue);
      expect(FirestoreService.hasExactSameDateTime(a, d), isTrue);
      expect(FirestoreService.hasExactSameDateTimeRaw(a.raw, c.raw), isTrue);
    });

    test('rejects different dates', () {
      final a = _makeOrderRecord(id: 'a', date: '2026-12-10');
      final nextDay = _makeOrderRecord(id: 'b', date: '2026-12-11');
      final prevMonth = _makeOrderRecord(id: 'c', date: '2026-11-10');

      expect(FirestoreService.hasExactSameDateTime(a, nextDay), isFalse);
      expect(FirestoreService.hasExactSameDateTime(a, prevMonth), isFalse);
    });

    test('matches identical date and time across formats', () {
      final a = _makeOrderRecord(id: 'a', date: '2026-12-10 09:00');
      final b = _makeOrderRecord(id: 'b', date: '2026/12/10 09:00');
      final c = _makeOrderRecord(id: 'c', date: '2026-12-10T09:00:00');

      expect(FirestoreService.hasExactSameDateTime(a, b), isTrue);
      expect(FirestoreService.hasExactSameDateTime(a, c), isTrue);
    });

    test('rejects same date with different times or date-only vs date-with-time', () {
      final t0900 = _makeOrderRecord(id: 'a', date: '2026-12-10 09:00');
      final t1000 = _makeOrderRecord(id: 'b', date: '2026-12-10 10:00');
      final t090000 = _makeOrderRecord(id: 'c', date: '2026-12-10 09:00:00');
      final t090030 = _makeOrderRecord(id: 'd', date: '2026-12-10 09:00:30');
      final dateOnly = _makeOrderRecord(id: 'e', date: '2026-12-10');

      expect(FirestoreService.hasExactSameDateTime(t0900, t1000), isFalse);
      expect(FirestoreService.hasExactSameDateTime(t090000, t090030), isFalse);
      expect(FirestoreService.hasExactSameDateTime(dateOnly, t0900), isFalse);
    });

    test('handles timezone-aware ISO strings by UTC instant', () {
      final utc = _makeOrderRecord(id: 'a', date: '2026-12-10T09:00:00Z');
      final jstSame =
          _makeOrderRecord(id: 'b', date: '2026-12-10T18:00:00+09:00');
      final jstDiff =
          _makeOrderRecord(id: 'c', date: '2026-12-10T19:00:00+09:00');

      expect(FirestoreService.hasExactSameDateTime(utc, jstSame), isTrue);
      expect(FirestoreService.hasExactSameDateTime(utc, jstDiff), isFalse);
    });

    test('rejects empty or invalid dates', () {
      final valid = _makeOrderRecord(id: 'a', date: '2026-12-10');
      final empty1 = _makeOrderRecord(id: 'b', date: '');
      final empty2 = _makeOrderRecord(id: 'c', date: '');
      final unknown = _makeOrderRecord(id: 'd', date: '不明');
      final invalidCal = _makeOrderRecord(id: 'e', date: '2026-02-30');
      final invalidCal2 = _makeOrderRecord(id: 'f', date: '2026-02-30');

      expect(FirestoreService.hasExactSameDateTime(valid, empty1), isFalse);
      expect(FirestoreService.hasExactSameDateTime(empty1, empty2), isFalse);
      expect(FirestoreService.hasExactSameDateTime(unknown, unknown), isFalse);
      expect(
        FirestoreService.hasExactSameDateTime(invalidCal, invalidCal2),
        isFalse,
      );
    });

    test('validates departureDate and returnDate when present on both entries', () {
      final a = _makeOrderRecord(
        id: 'a',
        date: '2026-12-10',
        extraRaw: {
          'departureDate': '2026/12/10 09:00',
          'returnDate': '2026/12/11 18:00',
        },
      );
      final sameTimes = _makeOrderRecord(
        id: 'b',
        date: '2026-12-10',
        extraRaw: {
          'departureDate': '2026-12-10 09:00',
          'returnDate': '2026-12-11 18:00',
        },
      );
      final diffDep = _makeOrderRecord(
        id: 'c',
        date: '2026-12-10',
        extraRaw: {
          'departureDate': '2026/12/10 10:00',
          'returnDate': '2026/12/11 18:00',
        },
      );
      final diffRet = _makeOrderRecord(
        id: 'd',
        date: '2026-12-10',
        extraRaw: {
          'departureDate': '2026/12/10 09:00',
          'returnDate': '2026/12/11 19:00',
        },
      );
      final manualWithoutDepRet = _makeOrderRecord(
        id: 'e',
        date: '2026-12-10',
      );

      expect(FirestoreService.hasExactSameDateTime(a, sameTimes), isTrue);
      expect(FirestoreService.hasExactSameDateTime(a, diffDep), isFalse);
      expect(FirestoreService.hasExactSameDateTime(a, diffRet), isFalse);
      expect(
        FirestoreService.hasExactSameDateTime(a, manualWithoutDepRet),
        isTrue,
      );
    });
  });

  group('findPotentialDuplicateOrders', () {
    test('excludes entries with different dates even if name and price match', () {
      final current = _makeOrderRecord(
        id: 'cur',
        date: '2026-12-10',
        objectName: '冬公演運搬',
        price: '45000',
        extraRaw: {
          'departureDate': '2026-12-10 09:00',
          'returnDate': '2026-12-12 18:00',
        },
      );
      final oneDayDiff = _makeOrderRecord(
        id: 'diff-1',
        date: '2026-12-11',
        objectName: '冬公演運搬',
        price: '45000',
      );
      final withinPeriodOtherDay = _makeOrderRecord(
        id: 'period',
        date: '2026-12-12',
        objectName: '冬公演運搬',
        price: '45000',
      );
      final sameDateDiffDepTime = _makeOrderRecord(
        id: 'diff-dep',
        date: '2026-12-10',
        objectName: '冬公演運搬',
        price: '45000',
        extraRaw: {
          'departureDate': '2026-12-10 13:00',
          'returnDate': '2026-12-12 18:00',
        },
      );
      final exactSame = _makeOrderRecord(
        id: 'exact',
        date: '2026/12/10',
        objectName: '冬公演運搬',
        price: '45000',
        extraRaw: {
          'departureDate': '2026/12/10 09:00',
          'returnDate': '2026/12/12 18:00',
        },
      );

      final candidates = FirestoreService.findPotentialDuplicateOrders(
        current,
        [oneDayDiff, withinPeriodOtherDay, sameDateDiffDepTime, exactSame],
      );

      expect(candidates.map((c) => c.record.id).toList(), ['exact']);
      expect(candidates.first.matchReasons, contains('日時一致'));
    });

    test('includes same-datetime candidates and ranks higher-similarity first', () {
      final current = _makeOrderRecord(
        id: 'cur',
        date: '2026-12-10',
        objectName: '春フェス運搬',
        price: '32000',
        reserver: '佐藤',
        capsuleType: 'truck',
      );
      final sameDateLowSim = _makeOrderRecord(
        id: 'low',
        date: '2026-12-10',
        objectName: '別案件',
        price: '10000',
        reserver: '鈴木',
        capsuleType: 'invoice',
      );
      final sameDateHighSim = _makeOrderRecord(
        id: 'high',
        date: '2026-12-10',
        objectName: '春フェス運搬',
        price: '32000',
        reserver: '佐藤',
        capsuleType: 'truck',
      );

      final candidates = FirestoreService.findPotentialDuplicateOrders(
        current,
        [sameDateLowSim, sameDateHighSim],
      );

      expect(candidates.map((c) => c.record.id).toList(), ['high', 'low']);
      expect(candidates.first.score, greaterThan(candidates.last.score));
      expect(candidates.first.matchReasons, containsAll(['日時一致', '案件名一致', '金額一致']));
      expect(candidates.last.matchReasons, ['日時一致']);
    });
  });

  group('FirestoreService.resolveOrderUrl', () {
    test('preserves valid existing http/https url', () {
      expect(
        FirestoreService.resolveOrderUrl(
          currentUrl: 'https://example.app/order/abc',
          docId: 'abc',
          baseUrlOverride: 'https://other.app',
        ),
        'https://example.app/order/abc',
      );
    });

    test('builds url from baseUrlOverride and docId when currentUrl is empty', () {
      expect(
        FirestoreService.resolveOrderUrl(
          currentUrl: '',
          docId: 'rcpt-123',
          baseUrlOverride: 'https://cuwo-order-manager.web.app/',
        ),
        'https://cuwo-order-manager.web.app/order/rcpt-123',
      );
    });

    test('returns empty string when docId is empty or baseUrl is invalid', () {
      expect(
        FirestoreService.resolveOrderUrl(
          currentUrl: '',
          docId: '',
          baseUrlOverride: 'https://cuwo-order-manager.web.app',
        ),
        '',
      );
      expect(
        FirestoreService.resolveOrderUrl(
          currentUrl: '',
          docId: 'rcpt-123',
          baseUrlOverride: 'invalid-url',
        ),
        '',
      );
    });
  });
}
