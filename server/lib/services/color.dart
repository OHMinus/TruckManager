import 'dart:math';
import 'package:truck_manager/services/asset_loader.dart';
import 'package:truck_manager/services/firestore_service.dart';
import 'package:shared/capsules.dart';
import 'package:truck_manager/services/user.dart';

class HSL {
  int H = 0;
  double S = 0.0;
  double L = 0.0;

  /// 指定された色相・彩度・明度から [HSL] インスタンスを生成する。
  ///
  /// - [H]: 色相（0〜359 度）。
  /// - [S]: 彩度（0.0〜100.0）。
  /// - [L]: 明度（0.0〜100.0、または 0.0〜1.0 の正規化値）。
  HSL(this.H, this.S, this.L);

  /// RGB の各成分値（0〜255）から [HSL] へ変換して返す。
  ///
  /// - [r]: 赤成分（0〜255）。
  /// - [g]: 緑成分（0〜255）。
  /// - [b]: 青成分（0〜255）。
  /// 戻り値: 変換された [HSL] インスタンス。
  static HSL FromRGB(int r, int g, int b) {
    final rf = r.clamp(0, 255) / 255.0;
    final gf = g.clamp(0, 255) / 255.0;
    final bf = b.clamp(0, 255) / 255.0;
    final cMax = max(rf, max(gf, bf));
    final cMin = min(rf, min(gf, bf));
    final delta = cMax - cMin;

    double h = 0.0;
    if (delta != 0) {
      if (cMax == rf) {
        h = 60.0 * (((gf - bf) / delta) % 6);
      } else if (cMax == gf) {
        h = 60.0 * (((bf - rf) / delta) + 2);
      } else {
        h = 60.0 * (((rf - gf) / delta) + 4);
      }
    }

    final hInt = ((h.round() % 360) + 360) % 360;
    final l = (cMax + cMin) / 2.0;
    final s = delta == 0 ? 0.0 : delta / (1.0 - (2.0 * l - 1.0).abs());

    return HSL(
      hInt,
      (s * 100.0).clamp(0.0, 100.0),
      (l * 100.0).clamp(0.0, 100.0),
    );
  }

  /// 6 桁の 16 進 RGB カラー文字列（`#` あり・なし両対応）から [HSL] を生成する。
  ///
  /// 不正な形式の場合は既定色 `#333333` として扱う。
  /// - [rgb]: 16 進カラーコード文字列。
  /// 戻り値: 変換された [HSL] インスタンス。
  static HSL FromRGBSt(String rgb) {
    final cleaned = rgb.trim().replaceFirst('#', '');
    if (!RegExp(r'^[0-9a-fA-F]{6}$').hasMatch(cleaned)) {
      return FromRGB(0x33, 0x33, 0x33);
    }
    final r = int.parse(cleaned.substring(0, 2), radix: 16);
    final g = int.parse(cleaned.substring(2, 4), radix: 16);
    final b = int.parse(cleaned.substring(4, 6), radix: 16);
    return FromRGB(r, g, b);
  }

  /// 現在の HSL 値を RGB のタプル `(r, g, b)`（各 0〜255）へ変換して返す。
  ///
  /// 戻り値: `(r, g, b)` の 3 要素タプル。
  (int, int, int) ToRGB() {
    final h = ((H % 360) + 360) % 360;
    final sNorm = (S / 100.0).clamp(0.0, 1.0);
    final lNorm = (L >= 0.0 && L <= 1.0 ? L : L / 100.0).clamp(0.0, 1.0);

    final c = (1.0 - (2.0 * lNorm - 1.0).abs()) * sNorm;
    final x = c * (1.0 - (((h / 60.0) % 2) - 1.0).abs());
    final m = lNorm - c / 2.0;

    double r1 = 0;
    double g1 = 0;
    double b1 = 0;
    if (h < 60) {
      r1 = c;
      g1 = x;
    } else if (h < 120) {
      r1 = x;
      g1 = c;
    } else if (h < 180) {
      g1 = c;
      b1 = x;
    } else if (h < 240) {
      g1 = x;
      b1 = c;
    } else if (h < 300) {
      r1 = x;
      b1 = c;
    } else {
      r1 = c;
      b1 = x;
    }

    final r = ((r1 + m) * 255.0).round().clamp(0, 255);
    final g = ((g1 + m) * 255.0).round().clamp(0, 255);
    final b = ((b1 + m) * 255.0).round().clamp(0, 255);
    return (r, g, b);
  }

  /// 現在の HSL 値を大文字 6 桁の 16 進 RGB カラー文字列（`#` なし）へ変換して返す。
  ///
  /// 戻り値: `RRGGBB` 形式の大文字 16 進文字列。
  String ToRGBSt() {
    final tuple = ToRGB();
    final r = tuple.$1.clamp(0, 255).toRadixString(16).padLeft(2, '0');
    final g = tuple.$2.clamp(0, 255).toRadixString(16).padLeft(2, '0');
    final b = tuple.$3.clamp(0, 255).toRadixString(16).padLeft(2, '0');
    return "$r$g$b".toUpperCase();
  }
}

class ColorService {
  final FirestoreService _firestoreService;

  /// [ColorService] インスタンスを生成する。
  ///
  /// - [_firestoreService]: ユーザー情報の取得に使用する [FirestoreService]。
  ColorService(this._firestoreService);

  /// アセット設定から Firestore データベース名を読み込み、[ColorService] を非同期生成する。
  ///
  /// 戻り値: 初期化済みの [ColorService] インスタンス。
  static Future<ColorService> Create() async {
    final collectionId = await AssetLoader.readAsset("FIRESTORE_DB_NAME");
    final firestore = await FirestoreService.create(collectionId);
    return ColorService(firestore);
  }

  /// 文字列が有効な 6 桁の 16 進カラーコード（先頭 `#` 許容）かを判定する。
  ///
  /// - [value]: 検証対象のカラーコード文字列。
  /// 戻り値: 有効な 6 桁 HEX であれば `true`、それ以外は `false`。
  static bool isValidHexColor(String? value) {
    final cleaned = (value ?? '').trim().replaceFirst('#', '').trim();
    return RegExp(r'^[0-9a-fA-F]{6}$').hasMatch(cleaned);
  }

  /// カラーコード文字列を先頭 `#` なしの大文字 6 桁 HEX 形式に正規化する。
  ///
  /// - [value]: 正規化対象のカラーコード文字列。
  /// 戻り値: 正規化された 6 桁大文字 HEX 文字列。不正な形式の場合は `null`。
  static String? normalizeHex6(String? value) {
    final cleaned = (value ?? '').trim().replaceFirst('#', '').trim();
    if (RegExp(r'^[0-9a-fA-F]{6}$').hasMatch(cleaned)) {
      return cleaned.toUpperCase();
    }
    return null;
  }

  /// メールアドレスに対応するユーザー設定のカラーコード文字列を取得する。
  ///
  /// - [mail]: 検索対象のユーザーメールアドレス。
  /// 戻り値: ユーザーのカラーコード文字列。
  Future<String> GetColorSt(String? mail) async {
    final userService = UserService(_firestoreService);
    final user = await userService.GetUser(mail);
    return user.color;
  }

  /// メールアドレスに対応するユーザー設定の色を [HSL] 形式で取得する。
  ///
  /// - [mail]: 検索対象のユーザーメールアドレス。
  /// 戻り値: ユーザーカラーを表す [HSL] インスタンス。
  Future<HSL> GetColor(String? mail) async {
    final colorSt = await GetColorSt(mail);
    return HSL.FromRGBSt(colorSt);
  }

  /// [OrderCapsule] 用の有効な 6 桁 HEX 背景色（`BGColor`）を優先順位に従って解決する。
  ///
  /// 解決順序:
  /// 1. [order.BGColor] が既に有効な 6 桁 HEX であればそのまま返す
  /// 2. [email] からユーザー色を検索
  /// 3. [order.reserver]（または [parentReserver]）からユーザー色を検索
  /// 4. [parentBGColor] が有効ならその色相をベースに使用
  /// 5. `user/default` の色（未設定なら `333333`）を使用
  /// ベース色決定後、[order.getIdealLightness] で明度を調整する。
  /// - [order]: 背景色を解決する対象の注文カプセル。
  /// - [email]: 送信元・担当者のメールアドレス（任意）。
  /// - [parentBGColor]: 親注文の背景色（任意）。
  /// - [parentReserver]: 親注文の予約者名（任意）。
  /// 戻り値: 解決された大文字 6 桁 HEX カラーコード文字列。
  Future<String> resolveOrderBGColor(
    OrderCapsule order, {
    String? email,
    String? parentBGColor,
    String? parentReserver,
  }) async {
    final existing = normalizeHex6(order.BGColor);
    if (existing != null) {
      return existing;
    }

    final userService = UserService(_firestoreService);
    String? baseColor;

    final byEmail = await userService.findUserByEmail(email);
    if (byEmail != null && isValidHexColor(byEmail.color)) {
      baseColor = byEmail.color;
    }

    if (baseColor == null) {
      final byReserver = await userService.findUserByName(order.reserver);
      if (byReserver != null && isValidHexColor(byReserver.color)) {
        baseColor = byReserver.color;
      }
    }

    if (baseColor == null &&
        parentReserver != null &&
        parentReserver.trim().isNotEmpty &&
        parentReserver.trim() != order.reserver.trim()) {
      final byParentReserver = await userService.findUserByName(parentReserver);
      if (byParentReserver != null && isValidHexColor(byParentReserver.color)) {
        baseColor = byParentReserver.color;
      }
    }

    if (baseColor == null && isValidHexColor(parentBGColor)) {
      baseColor = parentBGColor;
    }

    if (baseColor == null) {
      final defaultUser = await userService.getDefaultUser();
      baseColor = defaultUser.color;
    }

    final hsl = HSL.FromRGBSt(baseColor);
    final idealL = order.getIdealLightness();
    if (idealL > 0) {
      hsl.L = idealL;
    }
    return hsl.ToRGBSt();
  }
}
