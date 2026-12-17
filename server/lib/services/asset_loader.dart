import 'dart:io';
import 'package:dotenv/dotenv.dart' as dotenv;

class AssetLoader {
  /// テスト時に環境変数・.env の代わりに参照されるオーバーライド値
  static Map<String, String>? testOverrides;

  /// テスト時に isDebug() の戻り値を固定するためのオーバーライド
  static bool? testDebugOverride;

  /// テスト環境またはデバッグ環境で実行されているかを判定する。
  ///
  /// [testDebugOverride] が設定されている場合はその値を優先し、
  /// それ以外は環境変数 `IS_TEST_ENVIRONMENT` または `.env` ファイルの存在で判定する。
  /// 戻り値: デバッグ・テスト環境であれば `true`、本番環境であれば `false`。
  static Future<bool> isDebug() async {
    if (testDebugOverride != null) {
      return testDebugOverride!;
    }
    final envJudge = Platform.environment.containsKey('IS_TEST_ENVIRONMENT');
    final fileJudge = await File('.env').exists();
    return envJudge || fileJudge;
  }

  /// 指定されたパスまたは環境変数キーから設定値を文字列として読み込む。
  ///
  /// [keyOrPath] が `.` または `/` で始まる場合はファイルとして読み込み、
  /// それ以外の場合は [testOverrides] または `.env` / 環境変数から取得する。
  /// - [keyOrPath]: 読み込むファイルパスまたは環境変数キー名。
  /// 戻り値: 読み込んだファイル内容または環境変数の値。
  /// 例外: ファイルが存在しない場合、または該当の環境変数が見つからない・空の場合に [Exception] をスローする。
  static Future<String> readAsset(String keyOrPath) async {
    if (keyOrPath.startsWith('.') || keyOrPath.startsWith('/')) {
      final file = File(keyOrPath);
      if (!await file.exists()) {
        throw Exception('File not found: $keyOrPath');
      }
      return await file.readAsString();
    } else {
      final overrides = testOverrides;
      if (overrides != null) {
        final value = overrides[keyOrPath];
        if (value == null || value.isEmpty) {
          throw Exception('Environment variable NOT FOUND: $keyOrPath');
        }
        return value;
      }
      final List<String> envfiles = [];
      if (await File('.env').exists()) {
        envfiles.add('.env');
      }
      for (var element in envfiles) {
        dotenv.load(element);
      }
      final value = dotenv.env[keyOrPath];
      if (value == null || value.isEmpty) {
        throw Exception('Environment variable NOT FOUND: $keyOrPath');
      }
      return value;
    }
  }
}
