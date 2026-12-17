import 'dart:io';

class RetriveService {
  /// 指定された URL からファイルを HTTP GET でダウンロードし、ローカルパスへ保存する。
  ///
  /// - [url]: ダウンロード元の URL。
  /// - [savePath]: 保存先のローカルファイルパス。
  /// 例外: HTTP ステータスコードが 200 以外の場合、または通信・ファイル書き込みエラー発生時に例外をスローする。
  static Future<void> downloadFile(String url, String savePath) async {
    final client = HttpClient();
    try {
      final request = await client.getUrl(Uri.parse(url));

      final response = await request.close();

      if (response.statusCode == HttpStatus.ok) {
        final file = File(savePath);
        await response.pipe(file.openWrite());
        print('complete download: $savePath');
      } else {
        throw Exception('faital error in dowloading.. ${response.statusCode}');
      }
    } catch (e) {
      rethrow;
    } finally {
      client.close();
    }
  }
}
