import 'dart:math';
import 'package:truck_manager/services/asset_loader.dart';
import 'package:truck_manager/services/firestore_service.dart';
import 'package:shared/capsules.dart';
import 'package:truck_manager/services/user.dart';

class HSL {
  int H = 0;
  double S = 0.0;
  double L = 0.0;

  HSL(this.H, this.S, this.L);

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

  ColorService(this._firestoreService);

  static Future<ColorService> Create() async {
    final collectionId = await AssetLoader.readAsset("FIRESTORE_DB_NAME");
    final firestore = await FirestoreService.create(collectionId);
    return ColorService(firestore);
  }

  Future<String> GetColorSt(String? mail) async {
    UserService userService = await UserService.Create();
    UserCapsule user = await userService.GetUser(mail);
    return user.color;
  }

  Future<HSL> GetColor(String? mail) async {
    final colorSt = await GetColorSt(mail);
    return HSL.FromRGBSt(colorSt);
  }
}
