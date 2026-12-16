import 'package:googleapis/firestore/v1.dart';
import 'package:googleapis_auth/auth_io.dart';
import 'package:truck_manager/services/asset_loader.dart';
import 'dart:convert';

class FirestoreService {
  final  _api;
  final String _project;
  final String _collection;

  FirestoreService(this._api, this._project, this._collection);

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

  /// 任意のフィルタを受け取ってクエリを実行する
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

  /// 指定されたコレクション内の全ドキュメントを取得する（ページネーション対応）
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

  /// 指定されたドキュメントを削除する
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
