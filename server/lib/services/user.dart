import 'package:truck_manager/services/asset_loader.dart';
import 'package:truck_manager/services/firestore_service.dart';
import 'package:googleapis/firestore/v1.dart';
import 'package:truck_manager/services/notify.dart';
import 'package:shared/capsules.dart';

class UserService {
  final FirestoreService _firestoreService;

  UserService(this._firestoreService);

  static Future<UserService> Create() async {
    final collectionId = await AssetLoader.readAsset("FIRESTORE_DB_NAME");
    final firestore = await FirestoreService.create(collectionId);
    return UserService(firestore);
  }

  static const String defaultColorHex = "333333";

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
