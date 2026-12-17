import 'package:http/http.dart' as http;
import 'package:truck_manager/services/asset_loader.dart';

class GASNotifyService {
  /// エラーメッセージを標準出力へログ出力し、GAS の Webhook URL へ GET リクエストで通知する。
  ///
  /// - [message]: 通知するエラーメッセージ本文。
  static Future<void> notifyErrorToGas(String message) async {
    print(message);
    try {
      // GASのデプロイURL (GETパラメータとしてメッセージを送信)
      final url = Uri.parse(await AssetLoader.readAsset("GAS_WEB_HOOK"))
          .replace(queryParameters: {'message': message});

      await http.get(url);
    } catch (e) {
      if (await AssetLoader.isDebug() == false) {
        print("GASへの通知自体に失敗しました: $e");
      }
    }
  }
}
