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
  /// - [percentage]: 進捗率の文字列表現。
  /// - [date]: 対象日付の文字列。
  /// - [price]: 金額の文字列表現。
  /// - [objectName]: 案件名または請求対象名。
  /// - [lastUpdated]: 最終更新日時。
  /// - [BGColor]: カード背景色の 16 進カラーコード。
  /// - [url]: 関連ファイルやページの URL。
  /// - [id]: ドキュメント識別子。
  /// - [reserver]: 予約者・登録者名。
  /// - [isLineSent]: LINE 通知送信済みかどうか。
  /// - [parentOrderId]: 親となる注文 ID。
  /// - [relatedInvoiceIds]: 関連する請求書 ID の一覧。
  /// - [capsuleType]: カプセル種別（`'truck'` または `'invoice'`）。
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

  /// このカプセルが請求書（`'invoice'`）種別であるかを返す。
  bool get isInvoice => capsuleType == 'invoice';

  /// このカプセルがトラック予約種別であるかを返す。
  bool get isTruckReservation => !isInvoice;

  /// インスタンスの各フィールドを JSON 用のマップに変換して返す。
  ///
  /// 戻り値: フィールド名と値のマッピング。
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

  /// 現在の [state] に応じた理想的な背景色の明度（HSL の L 値）を計算する。
  ///
  /// 戻り値: [State.unknown] の場合は `0`、それ以外は `1 - state.index * 0.2`。
  double getIdealLightness(){
    double result = 0;
    if (this.state != State.unknown) {
      result = 1 - (this.state.index * 0.2);
    }
    return result;
  }

  /// 現在の [state] に対応する進捗率（0〜100 の整数値）を返す。
  ///
  /// 戻り値: [State.unknown] の場合は `0`、それ以外はステータスに応じたパーセンテージ。
  int getPercentageValue(){
    int result = 0;
    if (this.state != State.unknown) {
      result = (this.state.index / (State.values.length - 1) * 100).toInt();
    }
    return result;
  }

  /// JSON マップから [OrderCapsule] インスタンスを生成する。
  ///
  /// - [json]: デシリアライズ対象の JSON マップ。
  /// 戻り値: 生成された [OrderCapsule] インスタンス。
  factory OrderCapsule.fromJson(Map<String, dynamic> json) =>
      _$OrderCapsuleFromJson(json);

  // =================================================================
  // ▼ 明示的なキャスト（ShiftCapsule と InvoiceCapsule から生成） ▼
  // =================================================================
  /// シフト情報と請求書情報、およびステータスを集約して自身のフィールドへ反映する。
  ///
  /// - [shift]: 反映元のシフト情報。
  /// - [invoice]: 反映元の請求書情報。
  /// - [status]: 設定する注文ステータス。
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

  /// [InvoiceCapsule] インスタンスを生成する。
  ///
  /// - [clientName]: 請求先クライアント名。
  /// - [myCompany]: 発行元会社名。
  /// - [invoiceDate]: 請求日または利用日（`YYYY-MM-DD` 等）。
  /// - [totalAmount]: 合計金額（円）。
  /// - [invoiceNumber]: 請求書番号。
  /// - [invoiceImgPath]: 請求書画像または PDF のパス・URL。
  /// - [relatedOrderId]: 関連する予約・注文 ID。
  InvoiceCapsule({
    this.clientName = '',
    this.myCompany = '',
    this.invoiceDate = '',
    this.totalAmount = 0,
    this.invoiceNumber = '',
    this.invoiceImgPath = '',
    this.relatedOrderId = '',
  });

  /// 抽出結果が無効（合計金額が 10,000 円未満）かどうかを判定して返す。
  bool get isExtractionInvalid => totalAmount < 10000;

  /// 文字列内の全角数字・全角記号を半角 ASCII 表現へ変換する。
  ///
  /// カタカナの長音記号（`ー`）は語形破壊を防ぐため変換せず維持する。
  /// - [input]: 変換元の文字列。
  /// 戻り値: 正規化後の文字列。
  static String _toAsciiDigitsAndSymbols(String input) {
    final buffer = StringBuffer();
    for (final rune in input.runes) {
      if (rune >= 0xFF10 && rune <= 0xFF19) {
        // ０-９ -> 0-9
        buffer.writeCharCode(rune - 0xFF10 + 0x30);
      } else if (rune == 0xFF0C) {
        // ， -> ,
        buffer.write(',');
      } else if (rune == 0xFFE5) {
        // ￥ -> ¥
        buffer.write('¥');
      } else if (rune == 0xFF05) {
        // ％ -> %
        buffer.write('%');
      } else if (rune == 0xFF0F) {
        // ／ -> /
        buffer.write('/');
      } else if (rune == 0xFF0D || rune == 0x2212 || rune == 0x30FC) {
        // －, − -> - (keep ー? wait: don't convert ー as it breaks katakana like レンタカー!)
        if (rune == 0x30FC) {
          buffer.writeCharCode(rune);
        } else {
          buffer.write('-');
        }
      } else if (rune == 0xFF0E) {
        // ． -> .
        buffer.write('.');
      } else {
        buffer.writeCharCode(rune);
      }
    }
    return buffer.toString();
  }

  /// 西暦または和暦の日付文字列から `YYYY-MM-DD` 形式の日付を抽出・正規化する。
  ///
  /// - [text]: 日付を含む解析対象テキスト。
  /// 戻り値: 正規化された `YYYY-MM-DD` 文字列。妥当な日付が見つからない場合は空文字列。
  static String normalizePdfDate(String text) {
    final normalized = _toAsciiDigitsAndSymbols(text);

    String? formatValid(int year, int month, int day) {
      if (year < 2000 || year > 2100 || month < 1 || month > 12 || day < 1 || day > 31) {
        return null;
      }
      final dt = DateTime(year, month, day);
      if (dt.year != year || dt.month != month || dt.day != day) {
        return null;
      }
      return DateFormat('yyyy-MM-dd').format(dt);
    }

    final westernMatch = RegExp(
      r'(\d{4})\s*[年/\-\.]\s*(\d{1,2})\s*[月/\-\.]\s*(\d{1,2})\s*日?',
    ).firstMatch(normalized);
    if (westernMatch != null) {
      final y = int.tryParse(westernMatch.group(1)!);
      final m = int.tryParse(westernMatch.group(2)!);
      final d = int.tryParse(westernMatch.group(3)!);
      if (y != null && m != null && d != null) {
        final formatted = formatValid(y, m, d);
        if (formatted != null) return formatted;
      }
    }

    final warekiMatch = RegExp(
      r'(令和|平成|昭和|R|H)\s*(元|\d{1,2})\s*[年/\-\.]\s*(\d{1,2})\s*[月/\-\.]\s*(\d{1,2})\s*日?',
    ).firstMatch(normalized);
    if (warekiMatch != null) {
      final era = warekiMatch.group(1)!;
      final eraYearStr = warekiMatch.group(2)!;
      final eraYear = eraYearStr == '元' ? 1 : int.tryParse(eraYearStr);
      final m = int.tryParse(warekiMatch.group(3)!);
      final d = int.tryParse(warekiMatch.group(4)!);
      if (eraYear != null && m != null && d != null) {
        final baseYear = switch (era) {
          '令和' || 'R' => 2018,
          '平成' || 'H' => 1988,
          '昭和' => 1925,
          _ => 0,
        };
        if (baseYear > 0) {
          final formatted = formatValid(baseYear + eraYear, m, d);
          if (formatted != null) return formatted;
        }
      }
    }

    return '';
  }

  /// PDF テキストの行（および直前の非空行）に含まれるラベルから日付の優先度を算出する。
  ///
  /// - [line]: 評価対象の行テキスト。
  /// - [prevLine]: 直前の非空行テキスト（任意）。
  /// 戻り値: 優先度スコア（0〜3。数値が大きいほど優先度が高い）。
  static int _datePriorityForLine(String line, {String? prevLine}) {
    const highLabels = ['発行日', '領収日', '請求日', '利用日', 'ご利用日', '精算日'];
    const midLabels = ['出発日', '出発日時', '貸渡日', '返却日', '返却日時', 'ご利用期間'];
    const lowLabels = ['支払期限', 'お支払期限', '振込期限', '有効期限', '印刷日'];

    bool hasAny(String s, List<String> labels) => labels.any(s.contains);

    if (hasAny(line, lowLabels)) return 0;
    if (hasAny(line, highLabels)) return 3;
    if (hasAny(line, midLabels)) return 2;

    if (prevLine != null && prevLine.isNotEmpty) {
      if (hasAny(prevLine, lowLabels)) return 0;
      if (hasAny(prevLine, highLabels)) return 3;
      if (hasAny(prevLine, midLabels)) return 2;
    }

    return 1;
  }

  /// 文字列から通貨金額（円表記・`¥` 表記、および任意でカンマ区切り数値）を抽出する。
  ///
  /// - [raw]: 抽出元のテキスト。
  /// - [allowBareCommaNumber]: 通貨記号なしのカンマ区切り数値行を候補に含めるかどうか。
  /// 戻り値: 抽出された正の整数金額（上限 1 億円）のリスト。
  static List<int> _extractCurrencyAmounts(
    String raw, {
    bool allowBareCommaNumber = false,
  }) {
    final normalized = _toAsciiDigitsAndSymbols(raw);
    final amounts = <int>[];

    void addCandidate(String? digitsRaw) {
      if (digitsRaw == null) return;
      final cleaned = digitsRaw.replaceAll(RegExp(r'[,\s]'), '');
      if (cleaned.isEmpty) return;
      final val = int.tryParse(cleaned);
      if (val != null && val > 0 && val <= 100000000) {
        amounts.add(val);
      }
    }

    for (final m in RegExp(r'[¥\\]\s*([0-9][0-9,\s]*[0-9]|[0-9])')
        .allMatches(normalized)) {
      addCandidate(m.group(1));
    }

    for (final m in RegExp(r'([0-9][0-9,\s]*[0-9]|[0-9])\s*円')
        .allMatches(normalized)) {
      addCandidate(m.group(1));
    }

    if (amounts.isEmpty && allowBareCommaNumber) {
      final bareMatch = RegExp(r'^\s*([0-9]{1,3}(?:\s*,\s*[0-9]{3})+)\s*$')
          .firstMatch(normalized);
      if (bareMatch != null) {
        addCandidate(bareMatch.group(1));
      }
    }

    return amounts;
  }

  /// 行に含まれる合計系ラベルの種類から金額抽出の優先度を判定する。
  ///
  /// - [line]: 判定対象の行テキスト。
  /// 戻り値: 優先度スコア（`3`: 総合計・請求金額系、`2`: 合計系、`0`: 対象外または除外語句を含む）。
  static int _amountLabelPriority(String line) {
    const excludedTerms = [
      '小計',
      '税抜',
      '対象',
      '消費税',
      '税合計',
      'ポイント',
      '値引',
      '割引',
      'お預',
      'お釣',
    ];
    const priority3Labels = [
      'お支払い総合計',
      'お支払総合計',
      'お支払い合計',
      'お支払合計',
      'お支払い金額',
      'お支払金額',
      'ご精算金額',
      '精算金額',
      'ご請求金額',
      '御請求金額',
      '請求金額',
      '領収金額',
      '総合計',
      'お買上合計',
    ];
    const priority2Labels = [
      '合計金額',
      '税込合計',
      'ご利用金額',
      '利用金額',
      '合計',
    ];

    if (priority3Labels.any(line.contains)) {
      return 3;
    }
    if (excludedTerms.any(line.contains)) {
      return 0;
    }
    if (priority2Labels.any(line.contains)) {
      return 2;
    }
    return 0;
  }

  /// PDF から抽出したプレーンテキストを解析し、[InvoiceCapsule] を生成する。
  ///
  /// 顧客名・合計金額・請求日・請求書番号・予約番号・発行元会社名を
  /// 優先度付きルールと正規表現で抽出する。
  /// - [text]: PDF から抽出した全文テキスト。
  /// 戻り値: 抽出結果を格納した [InvoiceCapsule] インスタンス。
  factory InvoiceCapsule.fromPdfText(String text) {
    final lines = text.split('\n');
    final capsule = InvoiceCapsule();

    final invoiceNumPattern = RegExp(r'No\.\s*([A-Z0-9\-]+)');
    final reservationSameLinePattern = RegExp(
      r'(?:予約番号|予約No\.?|予約ナンバー|契約番号|貸渡番号|受付番号)\s*[:：]?\s*([A-Za-z0-9][A-Za-z0-9\-_]{3,})',
    );
    final reservationLabelOnlyPattern = RegExp(
      r'(?:予約番号|予約No\.?|予約ナンバー|契約番号|貸渡番号|受付番号)\s*[:：]?$',
    );
    final reservationValueOnlyPattern = RegExp(r'^([A-Za-z0-9][A-Za-z0-9\-_]{3,})$');

    var bestDatePriority = -1;
    var bestAmountPriority = -1;

    for (var i = 0; i < lines.length; i++) {
      final line = lines[i].trim();
      final prevNonEmptyLine = () {
        for (var k = i - 1; k >= 0; k--) {
          final prev = lines[k].trim();
          if (prev.isNotEmpty) return prev;
        }
        return '';
      }();

      if (line.contains('請求書')) {
        // 「御中」が含まれる行をクライアント名として扱う
        if (i > 0 && lines[i - 1].contains('御中')) {
          capsule.clientName = lines[i - 1].replaceAll('御中', '').trim();
        }
      }

      // 金額の抽出
      final labelPriority = _amountLabelPriority(line);
      if (labelPriority > 0) {
        final sameLineAmounts = _extractCurrencyAmounts(line);
        int? candidateAmount;
        if (sameLineAmounts.isNotEmpty) {
          sameLineAmounts.sort();
          candidateAmount = sameLineAmounts.last;
        } else {
          var scannedNonEmpty = 0;
          for (var j = i + 1; j < lines.length && scannedNonEmpty < 3; j++) {
            final nextLine = lines[j].trim();
            if (nextLine.isEmpty) continue;
            scannedNonEmpty++;

            // 別の合計/小計ラベルに到達したら打ち切る
            if (_amountLabelPriority(nextLine) > 0 ||
                nextLine.contains('小計') ||
                nextLine.contains('消費税')) {
              break;
            }

            final nextAmounts = _extractCurrencyAmounts(
              nextLine,
              allowBareCommaNumber: true,
            );
            if (nextAmounts.isNotEmpty) {
              nextAmounts.sort();
              candidateAmount = nextAmounts.last;
              break;
            }
          }
        }

        if (candidateAmount != null &&
            (labelPriority > bestAmountPriority ||
                (labelPriority == bestAmountPriority &&
                    candidateAmount > capsule.totalAmount))) {
          bestAmountPriority = labelPriority;
          capsule.totalAmount = candidateAmount;
        }
      }

      // 日付の抽出（優先度ベースで上書きを制御）
      final parsedDate = normalizePdfDate(line);
      if (parsedDate.isNotEmpty) {
        final datePriority = _datePriorityForLine(
          line,
          prevLine: prevNonEmptyLine,
        );
        if (datePriority > bestDatePriority) {
          bestDatePriority = datePriority;
          capsule.invoiceDate = parsedDate;
        }
      }

      // 請求書番号の抽出
      if (capsule.invoiceNumber.isEmpty) {
        final invoiceNumMatch = invoiceNumPattern.firstMatch(line);
        if (invoiceNumMatch != null) {
          capsule.invoiceNumber = invoiceNumMatch.group(1)!;
        }
      }

      // 予約番号の抽出
      if (capsule.relatedOrderId.isEmpty) {
        final reservationMatch = reservationSameLinePattern.firstMatch(line);
        if (reservationMatch != null) {
          capsule.relatedOrderId = reservationMatch.group(1)!.trim();
        } else if (reservationLabelOnlyPattern.hasMatch(line)) {
          for (var j = i + 1; j < lines.length; j++) {
            final nextLine = lines[j].trim();
            if (nextLine.isEmpty) continue;
            final valMatch = reservationValueOnlyPattern.firstMatch(nextLine);
            if (valMatch != null) {
              capsule.relatedOrderId = valMatch.group(1)!.trim();
            }
            break;
          }
        }
      }
    }

    if (capsule.myCompany.isEmpty && text.contains('ニッポンレンタカー')) {
      capsule.myCompany = 'ニッポンレンタカー';
    }

    return capsule;
  }

  /// JSON マップから [InvoiceCapsule] インスタンスを生成する。
  ///
  /// - [json]: デシリアライズ対象の JSON マップ。
  /// 戻り値: 生成された [InvoiceCapsule] インスタンス。
  factory InvoiceCapsule.fromJson(Map<String, dynamic> json) =>
      _$InvoiceCapsuleFromJson(json);

  /// インスタンスを JSON マップに変換して返す。
  ///
  /// 戻り値: シリアライズされた JSON マップ。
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
  /// - [client]: クライアント識別子。
  /// - [date]: 予定日時の文字列。
  /// - [eventName]: 案件名。
  /// - [assignment]: 割り当て種別。
  /// - [reserver]: 確保担当者識別子。
  /// - [id]: Notion ページ等の識別子。
  ShiftCapsule({
    this.client = '',
    this.date = '',
    this.eventName = '',
    this.assignment = '',
    this.reserver = '',
    this.id = '',
  });

  /// Notion API 形式の JSON マップから [ShiftCapsule] インスタンスを生成する。
  ///
  /// - [json]: `properties` と `id` を含む JSON マップ。
  /// 戻り値: 生成された [ShiftCapsule] インスタンス。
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

  /// [UserCapsule] インスタンスを生成する。
  ///
  /// - [address]: ユーザーのメールアドレス。
  /// - [color]: ユーザー固有のカラーコード。
  /// - [name]: ユーザー名。
  UserCapsule({
    this.address = '',
    this.color = '',
    this.name = '',
  });
}
