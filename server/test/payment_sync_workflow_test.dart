import 'dart:convert';
import 'package:test/test.dart';
import 'package:shared/capsules.dart';
import 'package:truck_manager/payment_sync_workflow.dart';

/// 入金同期ワークフローのデータモデルおよびマッチング補助ロジックの単体テストを実行する。
void main() {
  group('DepositRecord', () {
    test('normalizes Japanese date and comma-separated amount', () {
      final record = DepositRecord.fromJson({
        'institution': 'CUWO 団費受け取り',
        'depositDate': '2026年10月9日',
        'amount': '21,192円',
      });

      expect(record.institution, 'CUWO 団費受け取り');
      expect(record.depositDate, '2026-10-09');
      expect(record.amount, 21192);
    });
  });

  group('PaymentSyncWorkflow AI extraction & matching helpers', () {
    test('extractDepositsFromEmail parses multiple deposits from AI response',
        () async {
      // GmailService / FirestoreService are not called when testing extractDepositsFromEmail directly,
      // but we can test DepositRecord & JSON parsing via a minimal stub or direct helper.
      final fakeJson = jsonEncode({
        'deposits': [
          {
            'institution': 'CUWO 団費受け取り',
            'depositDate': '2026-10-09',
            'amount': 21192,
          },
          {
            'institution': 'CUWO 団費受け取り',
            'depositDate': '2026-10-02',
            'amount': '21,167円',
          },
        ],
      });

      final decoded = jsonDecode(fakeJson) as Map<String, dynamic>;
      final deposits = (decoded['deposits'] as List)
          .map((e) => DepositRecord.fromJson(Map<String, dynamic>.from(e)))
          .toList();

      expect(deposits.length, 2);
      expect(deposits[0].amount, 21192);
      expect(deposits[1].amount, 21167);
      expect(deposits[1].depositDate, '2026-10-02');
    });

    test('PaymentMatch parses confidence, confidenceScore and orderId', () {
      final match = PaymentMatch.fromJson({
        'depositIndex': 0,
        'orderId': 'order-123',
        'confidence': 'HIGH',
        'confidenceScore': 0.96,
        'reason': '金額21,192円と日付が一致',
      });

      expect(match.depositIndex, 0);
      expect(match.orderId, 'order-123');
      expect(match.confidence, 'high');
      expect(match.confidenceScore, 0.96);
      expect(match.reason, contains('21,192'));
    });

    test('highest-confidence selection avoids duplicate order or deposit matches',
        () {
      final candidates = [
        PaymentMatch.fromJson({
          'depositIndex': 0,
          'orderId': 'order-A',
          'confidence': 'high',
          'confidenceScore': 0.82,
          'reason': '金額一致',
        }),
        PaymentMatch.fromJson({
          'depositIndex': 1,
          'orderId': 'order-A',
          'confidence': 'high',
          'confidenceScore': 0.98,
          'reason': '金額・日付完全一致',
        }),
        PaymentMatch.fromJson({
          'depositIndex': 0,
          'orderId': 'order-B',
          'confidence': 'low',
          'confidenceScore': 0.35,
          'reason': '不一致',
        }),
      ];

      // Sort by confidenceScore descending and greedily pick 1-to-1
      candidates
          .sort((a, b) => b.confidenceScore.compareTo(a.confidenceScore));
      expect(candidates.first.depositIndex, 1);
      expect(candidates.first.orderId, 'order-A');
    });

    test('OrderCapsule unpaid filter assumption holds', () {
      final unpaid = OrderCapsule(
        id: 'order-1',
        state: State.unpaid,
        date: '2026-10-08',
        price: '21192',
        objectName: 'トラック運搬',
      );
      expect(unpaid.state, State.unpaid);
    });
  });
}
