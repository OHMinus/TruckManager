import 'package:shared/capsules.dart';
import 'package:test/test.dart';
import 'package:truck_manager/services/color.dart';
import 'package:truck_manager/services/line.dart';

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

  group('OrderCapsule.toJson', () {
    test('preserves BGColor', () {
      final order = OrderCapsule(id: 'o1', BGColor: '27ACB2');
      expect(order.toJson()['BGColor'], '27ACB2');
    });
  });
}
