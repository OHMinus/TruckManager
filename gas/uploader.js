/**
 * HTTP POST リクエストで送信された Base64 エンコード済みファイルを Google Drive に保存し、
 * リンク共有を有効化したうえで公開 URL を JSON 形式で返す GAS Web アプリのエントリーポイント。
 *
 * @param {GoogleAppsScript.Events.DoPost} e POST リクエストイベントオブジェクト（`postData.contents` に `dataBase64`・`mimeType`・`fileName`・`folderId` を含む JSON を格納）。
 * @returns {GoogleAppsScript.Content.TextOutput} 成功時は `{ url }`、エラー時は `{ error }` を含む JSON レスポンス。
 */
function doPost(e) {
  try {
    const data = JSON.parse(e.postData.contents);
    const bytes = Utilities.base64Decode(data.dataBase64);
    const blob = Utilities.newBlob(
      bytes,
      data.mimeType || 'image/png',
      data.fileName || 'invoice.png'
    );

    const folder = data.folderId
      ? DriveApp.getFolderById(data.folderId)
      : DriveApp.getRootFolder();
    const file = folder.createFile(blob);
    file.setSharing(DriveApp.Access.ANYONE_WITH_LINK, DriveApp.Permission.VIEW);

    return ContentService
      .createTextOutput(JSON.stringify({ url: file.getUrl() }))
      .setMimeType(ContentService.MimeType.JSON);
  } catch (err) {
    return ContentService
      .createTextOutput(JSON.stringify({ error: String(err) }))
      .setMimeType(ContentService.MimeType.JSON);
  }
}