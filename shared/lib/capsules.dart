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

  OrderCapsule(
      {this.state = State.unknown,
      this.percentage = '',
      this.date = '',
      this.price = '',
      this.objectName = '',
      this.lastUpdated = null,
      this.BGColor = "",
      this.url = '',
      this.id = '',
      this.reserver = '',
      this.isLineSent = false,
      this.parentOrderId = '',
      List<String>? relatedInvoiceIds,
      this.capsuleType = 'truck'})
      : relatedInvoiceIds = List<String>.from(relatedInvoiceIds ?? const []);

  bool get isInvoice => capsuleType == 'invoice';
  bool get isTruckReservation => !isInvoice;

  Map<String, dynamic> toJson() {
    return {
      'state': state,
      'percentage': percentage,
      'date': date,
      'price': price,
      'objectName': objectName,
      'lastUpdated': lastUpdated,
      'url': url,
      'id': id,
      'reserver': reserver,
      'isLineSent': isLineSent,
      'parentOrderId': parentOrderId,
      'relatedInvoiceIds': relatedInvoiceIds,
      'capsuleType': capsuleType,
    };
  }

  double getIdealLightness(){
    double result = 0;
    if (this.state != State.unknown) {
      result = 1 - (this.state.index * 0.2);
    }
    return result;
  }

  int getPercentageValue(){
    int result = 0;
    if (this.state != State.unknown) {
      result = (this.state.index / (State.values.length - 1) * 100).toInt();
    }
    return result;
  }

  // json deserializer
  factory OrderCapsule.fromJson(Map<String, dynamic> json) =>
      _$OrderCapsuleFromJson(json);

  // =================================================================
  // ▼ 明示的なキャスト（ShiftCapsule と InvoiceCapsule から生成） ▼
  // =================================================================
  void AggregatedData({
    required ShiftCapsule shift,
    required InvoiceCapsule invoice,
    required State status, // 例: 'unpaid'
  }) {
    this.state = status;
    this.percentage = "${status.index * 25}%";
    this.date = invoice.invoiceDate;
    this.price = invoice.totalAmount.toString();
    this.objectName = shift.eventName;
    this.lastUpdated = DateTime.now();
    this.reserver = shift.reserver;
    this.isLineSent = false;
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

  InvoiceCapsule({
    this.clientName = '',
    this.myCompany = '',
    this.invoiceDate = '',
    this.totalAmount = 0,
    this.invoiceNumber = '',
    this.invoiceImgPath = '',
    this.relatedOrderId = '',
  });

  /// 抽出結果が無効（例：金額が0）かどうかを判定する
  bool get isExtractionInvalid => totalAmount < 10000;

  factory InvoiceCapsule.fromPdfText(String text) {
    final lines = text.split('\n');
    final capsule = InvoiceCapsule();

    // 正規表現のパターン
    final amountPattern = RegExp(r'お支払い総合計.*((?:[0-9]{1,3},)*[0-9]{1,3})\s*円');
    final datePattern =
        RegExp(r'(\d{4})[年|\/|\.](\d{1,2})[月|\/|\.](\d{1,2})日?');
    final invoiceNumPattern = RegExp(r'No\.\s*([A-Z0-9\-]+)');
    final reservationNumPattern = RegExp(
      r'(?:予約番号|予約No\.?|予約ナンバー)\s*[:：]?\s*([A-Za-z0-9\-_]+)',
    );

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

      // 予約番号の抽出
      if (capsule.relatedOrderId.isEmpty) {
        final reservationMatch = reservationNumPattern.firstMatch(line);
        if (reservationMatch != null) {
          capsule.relatedOrderId = reservationMatch.group(1)!.trim();
        }
      }
    }

    return capsule;
  }

  factory InvoiceCapsule.fromJson(Map<String, dynamic> json) =>
      _$InvoiceCapsuleFromJson(json);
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

  ShiftCapsule({
    this.client = '',
    this.date = '',
    this.eventName = '',
    this.assignment = '',
    this.reserver = '',
    this.id = '',
  });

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


@JsonSerializable()
class UserCapsule {
  String address;
  String color;
  String name;

  UserCapsule({
    this.address = '',
    this.color = '',
    this.name = '',
  });
}
