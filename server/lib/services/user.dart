import 'package:truck_manager/services/asset_loader.dart';
import 'package:truck_manager/services/firestore_service.dart';
import 'package:googleapis/firestore/v1.dart';
import 'package:truck_manager/services/notify.dart';
import 'package:shared/capsules.dart';

class UserService {
  final FirestoreService _firestoreService;

  /// [UserService] インスタンスを生成する。
  ///
  /// - [_firestoreService]: `user` コレクションの参照に使用する [FirestoreService]。
  UserService(this._firestoreService);

  /// アセット設定から Firestore データベース名を読み込み、[UserService] を非同期生成する。
  ///
  /// 戻り値: 初期化済みの [UserService] インスタンス。
  static Future<UserService> Create() async {
    final collectionId = await AssetLoader.readAsset("FIRESTORE_DB_NAME");
    final firestore = await FirestoreService.create(collectionId);
    return UserService(firestore);
  }

  static const String defaultColorHex = "333333";

  /// Firestore の `user` ドキュメントマップから [UserCapsule] を生成する。
  ///
  /// 色が未設定の場合は [defaultColorHex] を補完する。
  /// - [doc]: Firestore ドキュメントのフィールドマップ。
  /// - [fallbackMail]: `address` が欠落している場合に使用するフォールバックメールアドレス。
  /// 戻り値: 生成された [UserCapsule] インスタンス。
  UserCapsule _capsuleFromDoc(Map<String, dynamic> doc, {String fallbackMail = ""}) {
    final address = (doc['address']?.toString() ?? fallbackMail).trim();
    final name = (doc['name']?.toString() ?? '').trim();
    final color = (doc['color']?.toString() ?? '').trim();
    return UserCapsule(
      address: address,
      color: color.isNotEmpty ? color : defaultColorHex,
      name: name,
    );
  }

  /// メールアドレスに一致するユーザーを Firestore の `user` コレクションから検索する。
  ///
  /// - [mail]: 検索対象のメールアドレス。
  /// 戻り値: 一致した [UserCapsule]。未指定・該当なし・エラー時は `null`。
  Future<UserCapsule?> findUserByEmail(String? mail) async {
    final trimmed = (mail ?? '').trim();
    if (trimmed.isEmpty) {
      return null;
    }
    final filter = Filter(
      fieldFilter: FieldFilter(
        field: FieldReference(fieldPath: 'address'),
        op: 'EQUAL',
        value: Value(stringValue: trimmed),
      ),
    );
    try {
      final docs = await _firestoreService.queryDocuments(
          collectionId: "user", filter: filter);
      if (docs.isNotEmpty) {
        return _capsuleFromDoc(docs.first, fallbackMail: trimmed);
      }
    } catch (e, stackTrace) {
      GASNotifyService.notifyErrorToGas("faital error : $e \n $stackTrace");
    }
    return null;
  }

  /// ユーザー名に一致するユーザーを Firestore の `user` コレクションから検索する。
  ///
  /// 空文字または `'予約者が不明です'` の場合は検索せず `null` を返す。
  /// - [name]: 検索対象のユーザー名。
  /// 戻り値: 一致した [UserCapsule]。該当なし・エラー時は `null`。
  Future<UserCapsule?> findUserByName(String? name) async {
    final trimmed = (name ?? '').trim();
    if (trimmed.isEmpty || trimmed == '予約者が不明です') {
      return null;
    }
    final filter = Filter(
      fieldFilter: FieldFilter(
        field: FieldReference(fieldPath: 'name'),
        op: 'EQUAL',
        value: Value(stringValue: trimmed),
      ),
    );
    try {
      final docs = await _firestoreService.queryDocuments(
          collectionId: "user", filter: filter);
      if (docs.isNotEmpty) {
        return _capsuleFromDoc(docs.first);
      }
    } catch (e, stackTrace) {
      GASNotifyService.notifyErrorToGas("faital error : $e \n $stackTrace");
    }
    return null;
  }

  /// Firestore の `user/default` ドキュメントから既定ユーザー設定を取得する。
  ///
  /// ドキュメントが存在しない場合や取得エラー時は [defaultColorHex] を持つフォールバックの [UserCapsule] を返す。
  /// - [address]: 返却する [UserCapsule] に設定するメールアドレス（任意）。
  /// 戻り値: 既定ユーザーを表す [UserCapsule]。
  Future<UserCapsule> getDefaultUser({String address = ""}) async {
    try {
      final defaultDoc = await _firestoreService.getDocument(
        collectionId: "user",
        docId: "default",
      );
      if (defaultDoc != null) {
        final color = (defaultDoc['color']?.toString() ?? '').trim();
        return UserCapsule(
          address: address,
          color: color.isNotEmpty ? color : defaultColorHex,
          name: (defaultDoc['name']?.toString() ?? '').trim().isNotEmpty
              ? defaultDoc['name'].toString().trim()
              : "default",
        );
      }
    } catch (e, stackTrace) {
      GASNotifyService.notifyErrorToGas("faital error : $e \n $stackTrace");
    }
    return UserCapsule(
      address: address,
      color: defaultColorHex,
      name: "",
    );
  }

  /// メールアドレスに対応するユーザー情報を取得し、見つからない場合は既定ユーザーを返す。
  ///
  /// - [mail]: 検索対象のメールアドレス。
  /// 戻り値: 解決された [UserCapsule]。
  Future<UserCapsule> GetUser(String? mail) async {
    final trimmed = (mail ?? '').trim();
    if (trimmed.isEmpty) {
      return UserCapsule(
        address: "",
        color: defaultColorHex,
        name: "",
      );
    }
    final matched = await findUserByEmail(trimmed);
    if (matched != null) {
      return matched;
    }
    return getDefaultUser(address: trimmed);
  }

}
