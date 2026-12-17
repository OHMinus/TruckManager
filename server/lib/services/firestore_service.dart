import 'package:googleapis/firestore/v1.dart';
import 'package:googleapis_auth/auth_io.dart';
import 'package:truck_manager/services/asset_loader.dart';
import 'dart:convert';

class FirestoreService {
  final  _api;
  final String _project;
  final String _collection;

  /// [FirestoreService] インスタンスを生成する。
  ///
  /// - [_api]: 認証済みの Firestore API クライアント。
  /// - [_project]: Google Cloud プロジェクト ID。
  /// - [_collection]: 使用する Firestore データベース名。
  FirestoreService(this._api, this._project, this._collection);

  /// サービスアカウント認証情報を読み込み、[FirestoreService] を非同期生成する。
  ///
  /// デバッグ環境ではローカルの認証情報ファイル、本番環境では環境変数 `GOOGLE_SERVICE_CRED` を使用する。
  /// - [collection]: 接続先の Firestore データベース名。
  /// 戻り値: 初期化済みの [FirestoreService] インスタンス。
  static Future<FirestoreService> create(String collection) async {
    String credentialsJson;
    if (await AssetLoader.isDebug()) {
      credentialsJson =
          await AssetLoader.readAsset('./test/test_env/cnfg/g_cred.json');
    } else {
      credentialsJson = await AssetLoader.readAsset('GOOGLE_SERVICE_CRED');
    }
    final credentials =
        ServiceAccountCredentials.fromJson(jsonDecode(credentialsJson));
    final client = await clientViaServiceAccount(
        credentials, [FirestoreApi.datastoreScope]);
    final project =
        (jsonDecode(credentialsJson) as Map<String, dynamic>)['project_id'];
    return FirestoreService(FirestoreApi(client), project, collection);
  }

/// 指定されたコレクション・ドキュメント ID に対してデータを保存し、更新履歴サブコレクションへ記録する。
///
/// 既存ドキュメントが存在する場合は部分更新（`patch`）を行い、存在しない場合（404）は新規作成する。
/// - [collectionId]: 保存先のコレクションパス（サブコレクションパス可）。
/// - [docId]: ドキュメント ID（`/` は `-` に置換される）。
/// - [data]: 保存するフィールドのマップ。
/// - [fieldsToDelete]: ドキュメントから明示的に削除するフィールド名のリスト。
/// 例外: 404 以外の Firestore API エラーが発生した場合に再スローする。
Future<void> saveDocument({
    required String collectionId,
    required String docId,
    required Map<String, dynamic> data,
    List<String> fieldsToDelete = const [],
  }) async {
    final rootParent = 'projects/$_project/databases/$_collection/documents';
    final normalizedCollection = collectionId.replaceAll(RegExp(r'^/+|/+$'), '');
    final segments = normalizedCollection.split('/');
    final leafCollectionId = segments.last;
    final parentPath = segments.length > 1
        ? '$rootParent/${segments.sublist(0, segments.length - 1).join('/')}'
        : rootParent;

    final safeDocId = docId.replaceAll('/', '-');
    final documentPath = '$normalizedCollection/$safeDocId';

    final deleteSet = fieldsToDelete
        .map((f) => f.trim())
        .where((f) => f.isNotEmpty)
        .toSet();
    final filteredData = Map<String, dynamic>.from(data)
      ..removeWhere((key, _) => deleteSet.contains(key));

    final document = _createDocumentFromMap(filteredData);
    final updateMaskFields = <String>{
      ...?document.fields?.keys,
      ...deleteSet,
    }.toList();

    // 1. メインドキュメントの保存（Try-Catchで更新と新規作成を分岐）
    try {
      // まずは更新 (patch) を試みる
      await _api.projects.databases.documents.patch(
        document,
        '$rootParent/$documentPath',
        updateMask_fieldPaths: updateMaskFields,
      );
    } catch (e) {
      // 404エラー（見つからない）の場合は新規作成 (createDocument) を実行する
      if (e.toString().contains('404')) {
        await _api.projects.databases.documents.createDocument(
          document,
          parentPath,
          leafCollectionId,
          documentId: safeDocId, // 新規作成時はここでIDを指定
        );
      } else {
        // 404以外の予期せぬエラーはそのまま上に投げる
        rethrow;
      }
    }

    // 2. 更新履歴の作成
    final historyData = Map<String, dynamic>.from(filteredData)
      ..remove('invoiceImageBase64')
      ..remove('receiptImageBase64');
    historyData['updatedAt'] = DateTime.now().toUtc().toIso8601String();
    if (deleteSet.isNotEmpty) {
      historyData['deletedFields'] = deleteSet.toList();
    }
    final historyDocument = _createDocumentFromMap(historyData);

    final historyParentPath = '$rootParent/$normalizedCollection/$safeDocId';

    await _api.projects.databases.documents.createDocument(
      historyDocument,
      historyParentPath,
      await AssetLoader.readAsset('FIRESTORE_SUB_COLLECTION_NAME'),
    );
  }

  /// `invoices` コレクション内のドキュメント一覧を取得してマップのリストとして返す。
  ///
  /// 戻り値: 各請求書ドキュメントを変換したマップのリスト。
  Future<List<Map<String, dynamic>>> getAllInvoices() async {
    final parent = 'projects/$_project/databases/$_collection/documents';
    final response =
        await _api.projects.databases.documents.list(parent, 'invoices');

    final List<Map<String, dynamic>> invoices = [];
    if (response.documents != null) {
      for (var doc in response.documents!) {
        invoices.add(_convertDocumentToMap(doc));
      }
    }
    return invoices;
  }

  /// Dart のマップデータを Firestore REST API 用の [Document] オブジェクトへ変換する。
  ///
  /// `String`・`int`・`bool` およびそれらの `List` 型に対応する。
  /// - [data]: 変換元のフィールドマップ。
  /// 戻り値: 変換後の [Document] インスタンス。
  Document _createDocumentFromMap(Map<String, dynamic> data) {
    final fields = <String, Value>{};
    for (var key in data.keys) {
      if (data[key] is String) {
        fields[key] = Value(stringValue: data[key]);
      } else if (data[key] is int) {
        fields[key] = Value(integerValue: data[key].toString());
      } else if (data[key] is bool) {
        fields[key] = Value(booleanValue: data[key]);
      } else if (data[key] is List) {
        final values = <Value>[];
        for (final item in (data[key] as List)) {
          if (item is String) {
            values.add(Value(stringValue: item));
          } else if (item is int) {
            values.add(Value(integerValue: item.toString()));
          } else if (item is bool) {
            values.add(Value(booleanValue: item));
          }
        }
        fields[key] = Value(arrayValue: ArrayValue(values: values));
      } // 他のデータ型も必要に応じて追加
    }
    return Document(fields: fields);
  }

  /// Firestore の [Document] オブジェクトを Dart の `Map<String, dynamic>` へ変換する。
  ///
  /// - [document]: 変換元の Firestore ドキュメント。
  /// 戻り値: フィールド名と Dart 値のマッピング。
  Map<String, dynamic> _convertDocumentToMap(Document document) {
    final map = <String, dynamic>{};
    if (document.fields != null) {
      for (var key in document.fields!.keys) {
        final value = document.fields![key];
        if (value!.stringValue != null) {
          map[key] = value.stringValue!;
        } else if (value.integerValue != null) {
          map[key] = int.tryParse(value.integerValue!) ?? 0;
        } else if (value.booleanValue != null) {
          map[key] = value.booleanValue!;
        } else if (value.arrayValue != null) {
          final list = <dynamic>[];
          for (final item in value.arrayValue!.values ?? const <Value>[]) {
            if (item.stringValue != null) {
              list.add(item.stringValue!);
            } else if (item.integerValue != null) {
              list.add(int.tryParse(item.integerValue!) ?? 0);
            } else if (item.booleanValue != null) {
              list.add(item.booleanValue!);
            }
          }
          map[key] = list;
        } // 他のデータ型も必要に応じて追加
      }
    }
    return map;
  }

  /// 指定されたコレクションとドキュメント ID に対応する単一ドキュメントを取得する。
  ///
  /// - [collectionId]: 取得対象のコレクション名。
  /// - [docId]: 取得対象のドキュメント ID（`/` は `-` に置換される）。
  /// 戻り値: 取得したドキュメントのマップ。存在しない場合やエラー時は `null`。
  Future<Map<String, dynamic>?> getDocument({
    required String collectionId,
    required String docId,
  }) async {
    final name =
        'projects/$_project/databases/$_collection/documents/$collectionId/${docId.replaceAll('/', '-')}';

    try {
      final document = await _api.projects.databases.documents.get(name);
      return _convertDocumentToMap(document);
    } catch (e) {
      // ドキュメントが見つからない等のエラーハンドリング
      print('Error getting document: $e');
      return null;
    }
  }

  /// 任意の Firestore フィルタ条件を指定して構造化クエリを実行する。
  ///
  /// - [collectionId]: クエリ対象のコレクション名。
  /// - [filter]: `where` 句に適用する [Filter] 条件。
  /// - [limit]: 取得件数の上限（任意）。
  /// 戻り値: 条件に一致したドキュメントのマップリスト。エラー時は空リストまたは途中までの結果。
  Future<List<Map<String, dynamic>>> queryDocuments({
    required String collectionId,
    required Filter filter,
    int? limit,
  }) async {
    final parent = 'projects/$_project/databases/$_collection/documents';

    final query = RunQueryRequest(
      structuredQuery: StructuredQuery(
        from: [CollectionSelector(collectionId: collectionId)],
        where: filter,
        limit: limit,
      ),
    );

    final List<Map<String, dynamic>> results = [];
    try {
      // 引用元：https://pub.dev/documentation/googleapis/latest/firestore/v1/ProjectsDatabasesDocumentsResource/runQuery.html (公式)
      final List<RunQueryResponseElement> response =
          await _api.projects.databases.documents.runQuery(query, parent);

      for (var element in response) {
        if (element.document != null) {
          results.add(_convertDocumentToMap(element.document!));
        }
      }
    } catch (e) {
      print('Query execution error: $e');
    }
    return results;
  }

  /// 指定されたコレクション内の全ドキュメントをページネーションを用いて取得する。
  ///
  /// ドキュメントに `id` フィールドが欠落している場合はドキュメントパス末尾の ID を補完する。
  /// - [collectionId]: 取得対象のコレクションパス。
  /// - [pageSize]: 1 回の API 呼び出しで取得する最大件数（既定値 `200`）。
  /// 戻り値: コレクション内の全ドキュメントを変換したマップのリスト。
  Future<List<Map<String, dynamic>>> listAllDocuments({
    required String collectionId,
    int pageSize = 200,
  }) async {
    final rootParent = 'projects/$_project/databases/$_collection/documents';
    final normalizedCollection = collectionId.replaceAll(RegExp(r'^/+|/+$'), '');
    if (normalizedCollection.isEmpty) return [];

    final segments = normalizedCollection.split('/');
    final leafCollectionId = segments.last;
    final parentPath = segments.length > 1
        ? '$rootParent/${segments.sublist(0, segments.length - 1).join('/')}'
        : rootParent;

    final results = <Map<String, dynamic>>[];
    String? pageToken;

    do {
      final response = await _api.projects.databases.documents.list(
        parentPath,
        leafCollectionId,
        pageSize: pageSize,
        pageToken: pageToken,
      );

      for (final doc in response.documents ?? const <Document>[]) {
        final map = _convertDocumentToMap(doc);
        if ((map['id'] == null || map['id'].toString().isEmpty) &&
            doc.name != null &&
            doc.name!.isNotEmpty) {
          map['id'] = doc.name!.split('/').last;
        }
        results.add(map);
      }

      pageToken = response.nextPageToken;
    } while (pageToken != null && pageToken.isNotEmpty);

    return results;
  }

  /// 指定されたコレクションとドキュメント ID に対応するドキュメントを削除する。
  ///
  /// - [collectionId]: 削除対象のコレクションパス。
  /// - [docId]: 削除対象のドキュメント ID（`/` は `-` に置換される）。
  Future<void> deleteDocument({
    required String collectionId,
    required String docId,
  }) async {
    final rootParent = 'projects/$_project/databases/$_collection/documents';
    final normalizedCollection = collectionId.replaceAll(RegExp(r'^/+|/+$'), '');
    final safeDocId = docId.replaceAll('/', '-');
    await _api.projects.databases.documents.delete(
      '$rootParent/$normalizedCollection/$safeDocId',
    );
  }
}
