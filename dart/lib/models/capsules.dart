import 'package:intl/intl.dart';
import 'package:json_annotation/json_annotation.dart';

part 'capsules.g.dart';

enum State { unknown, reserved, outset, unpaid, paid }

const StateJp = {
  State.unknown: "不正な状態",
  State.reserved: "予約済み",
  State.outset: "出発済み",
  State.unpaid: "未払い",
  State.paid: "支払済み",
};

@JsonSerializable()
class OrderCapsule {
  State state;
  String percentage;
  String date;
  String price;
  String objectName;
  DateTime? lastUpdated;
  String url;
  String reserver;
  String BGColor;
  final String id;
  bool isLineSent;
  String parentOrderId;
  List<String> relatedInvoiceIds;
  String capsuleType;

  /// [OrderCapsule] インスタンスを生成する。
  ///
  /// - [state]: 注文の現在ステータス。
  /// - [percentage]: 進捗率を表す文字列。
  /// - [date]: 予約日または請求日。
  /// - [price]: 金額文字列。
  /// - [objectName]: 案件名・イベント名。
  /// - [lastUpdated]: 最終更新日時。
  /// - [BGColor]: 表示用の背景色コード。
  /// - [url]: 関連ファイルやページの URL。
  /// - [id]: レコードの一意識別子。
  /// - [reserver]: 予約担当者名または ID。
  /// - [isLineSent]: LINE 通知送信済みフラグ。
  /// - [parentOrderId]: 紐づく親トラック予約の ID。
  /// - [relatedInvoiceIds]: 関連する請求書レコードの ID 一覧。
  /// - [capsuleType]: カプセル種別（`'truck'` または `'invoice'`）。
  OrderCapsule(
      {this.state = State.unknown,
      this.percentage = '',
      this.date = '',
      this.price = '',
      this.objectName = '',
      this.lastUpdated,
      this.BGColor = "",
      this.url = '',
      this.id = '',
      this.reserver = '',
      this.isLineSent = false,
      this.parentOrderId = '',
      List<String>? relatedInvoiceIds,
      this.capsuleType = 'truck'})
      : relatedInvoiceIds = List<String>.from(relatedInvoiceIds ?? const []);

  /// このカプセルが請求書・領収書データかどうかを返す。
  bool get isInvoice => capsuleType == 'invoice';

  /// このカプセルがトラック予約データかどうかを返す。
  bool get isTruckReservation => !isInvoice;

  /// この [OrderCapsule] を JSON マップ形式へ変換する。
  ///
  /// 戻り値: フィールド名と値を含む `Map<String, dynamic>`。
  Map<String, dynamic> toJson() {
    return {
      'state': state,
      'percentage': percentage,
      'date': date,
      'price': price,
      'objectName': objectName,
      'lastUpdated': lastUpdated,
      'url': url,
      'BGColor': BGColor,
      'id': id,
      'reserver': reserver,
      'isLineSent': isLineSent,
      'parentOrderId': parentOrderId,
      'relatedInvoiceIds': relatedInvoiceIds,
      'capsuleType': capsuleType,
    };
  }

  /// JSON マップから [OrderCapsule] インスタンスを復元する。
  ///
  /// - [json]: デシリアライズ対象の JSON マップ。
  ///
  /// 戻り値: 生成された [OrderCapsule] インスタンス。
  factory OrderCapsule.fromJson(Map<String, dynamic> json) =>
      _$OrderCapsuleFromJson(json);

  // =================================================================
  // ▼ 明示的なキャスト（ShiftCapsule と InvoiceCapsule から生成） ▼
  // =================================================================
  /// シフト情報と請求書情報からこの注文カプセルのフィールドを集約・更新する。
  ///
  /// - [shift]: 案件名および予約者の取得元となる [ShiftCapsule]。
  /// - [invoice]: 請求日および合計金額の取得元となる [InvoiceCapsule]。
  /// - [status]: 設定する注文ステータス。
  void AggregatedData({
    required ShiftCapsule shift,
    required InvoiceCapsule invoice,
    required State status, // 例: 'unpaid'
  }) {
    state = status;
    percentage = "${status.index * 25}%";
    date = invoice.invoiceDate;
    price = invoice.totalAmount.toString();
    objectName = shift.eventName;
    lastUpdated = DateTime.now();
    reserver = shift.reserver;
    isLineSent = false;
  }
}

@JsonSerializable()
class InvoiceCapsule {
  String clientName;
  String myCompany;
  String invoiceDate;
  int totalAmount;
  String invoiceNumber;
  String invoiceImgPath;
  String relatedOrderId;

  /// [InvoiceCapsule] インスタンスを生成する。
  ///
  /// - [clientName]: 請求先クライアント名。
  /// - [myCompany]: 発行元会社名または店舗名。
  /// - [invoiceDate]: 請求日（`YYYY-MM-DD` 形式）。
  /// - [totalAmount]: 税込合計金額。
  /// - [invoiceNumber]: 請求書番号。
  /// - [invoiceImgPath]: 請求書画像の保存パスまたは URL。
  /// - [relatedOrderId]: 関連する予約・契約 ID。
  InvoiceCapsule({
    this.clientName = '',
    this.myCompany = '',
    this.invoiceDate = '',
    this.totalAmount = 0,
    this.invoiceNumber = '',
    this.invoiceImgPath = '',
    this.relatedOrderId = '',
  });

  /// 抽出結果が無効（合計金額が 10,000 円未満）かどうかを判定する。
  ///
  /// 戻り値: 無効とみなす場合は `true`、それ以外は `false`。
  bool get isExtractionInvalid => totalAmount < 10000;

  /// PDF から抽出したテキストを正規表現で解析し [InvoiceCapsule] を生成する。
  ///
  /// - [text]: PDF から抽出された生テキスト。
  ///
  /// 戻り値: クライアント名・合計金額・日付・請求書番号を抽出した [InvoiceCapsule]。
  factory InvoiceCapsule.fromPdfText(String text) {
    final lines = text.split('\n');
    final capsule = InvoiceCapsule();

    // 正規表現のパターン
    final amountPattern = RegExp(r'お支払い総合計.*((?:[0-9]{1,3},)*[0-9]{1,3})\s*円');
    final datePattern =
        RegExp(r'(\d{4})[年|\/|\.](\d{1,2})[月|\/|\.](\d{1,2})日?');
    final invoiceNumPattern = RegExp(r'No\.\s*([A-Z0-9\-]+)');

    for (var i = 0; i < lines.length; i++) {
      final line = lines[i].trim();
      if (line.contains('請求書')) {
        // 「御中」が含まれる行をクライアント名として扱う
        if (i > 0 && lines[i - 1].contains('御中')) {
          capsule.clientName = lines[i - 1].replaceAll('御中', '').trim();
        }
      }

      // 金額の抽出
      final amountMatch = amountPattern.firstMatch(line);
      if (amountMatch != null) {
        final amountStr = amountMatch.group(0)!.replaceAll(',', '');
        final priceRegExp = RegExp(r'[0-9][\s\,0-9]*');
        final priceMatch = priceRegExp.firstMatch(amountStr);

        if (priceMatch != null) {
          print(priceMatch.group(0)!);
          final amount =
              int.tryParse((priceMatch.group(0)!).replaceAll(",", ""));
          if (amount != null && amount > capsule.totalAmount) {
            capsule.totalAmount = amount;
          }
        }
      }

      // 日付の抽出
      final dateMatch = datePattern.firstMatch(line);
      if (dateMatch != null) {
        final year = int.parse(dateMatch.group(1)!);
        final month = int.parse(dateMatch.group(2)!);
        final day = int.parse(dateMatch.group(3)!);
        capsule.invoiceDate =
            DateFormat('yyyy-MM-dd').format(DateTime(year, month, day));
      }

      // 請求書番号の抽出
      final invoiceNumMatch = invoiceNumPattern.firstMatch(line);
      if (invoiceNumMatch != null) {
        capsule.invoiceNumber = invoiceNumMatch.group(1)!;
      }
    }

    return capsule;
  }

  /// JSON マップから [InvoiceCapsule] インスタンスを復元する。
  ///
  /// - [json]: デシリアライズ対象の JSON マップ。
  ///
  /// 戻り値: 生成された [InvoiceCapsule] インスタンス。
  factory InvoiceCapsule.fromJson(Map<String, dynamic> json) =>
      _$InvoiceCapsuleFromJson(json);

  /// この [InvoiceCapsule] を JSON マップ形式へ変換する。
  ///
  /// 戻り値: フィールド名と値を含む `Map<String, dynamic>`。
  Map<String, dynamic> toJson() => _$InvoiceCapsuleToJson(this);
}

@JsonSerializable()
class ShiftCapsule {
  String client;
  String date;
  String eventName;
  String assignment;
  String reserver;
  String id;

  /// [ShiftCapsule] インスタンスを生成する。
  ///
  /// - [client]: クライアントのリレーション ID。
  /// - [date]: シフトの開始日文字列。
  /// - [eventName]: 案件名。
  /// - [assignment]: 割り当て種別名。
  /// - [reserver]: 確保担当者のユーザー ID。
  /// - [id]: Notion ページなどのレコード ID。
  ShiftCapsule({
    this.client = '',
    this.date = '',
    this.eventName = '',
    this.assignment = '',
    this.reserver = '',
    this.id = '',
  });

  /// Notion API 形式の JSON マップから [ShiftCapsule] を生成する。
  ///
  /// - [json]: `properties` と `id` を含む Notion ページの JSON マップ。
  ///
  /// 戻り値: パースされた [ShiftCapsule] インスタンス。
  factory ShiftCapsule.fromJson(Map<String, dynamic> json) {
    final properties = json['properties'] as Map<String, dynamic>;
    final clientRelation = properties['Client']?['relation'] as List<dynamic>?;
    final eventNameTitle = properties['案件名']?['title'] as List<dynamic>?;
    final dateData = properties['Date']?['date'] as Map<String, dynamic>?;
    final assignmentSelect =
        properties['Assignment']?['select'] as Map<String, dynamic>?;
    final reserverPeople = properties['確保']?['people'] as List<dynamic>?;

    return ShiftCapsule(
      client:
          clientRelation?.isNotEmpty == true ? clientRelation![0]['id'] : '',
      eventName: eventNameTitle?.isNotEmpty == true
          ? eventNameTitle![0]['plain_text']
          : '',
      date: dateData?['start'] ?? '',
      assignment: assignmentSelect?['name'] ?? '',
      reserver:
          reserverPeople?.isNotEmpty == true ? reserverPeople![0]['id'] : '',
      id: json['id'],
    );
  }
}
