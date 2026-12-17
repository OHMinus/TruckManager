import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:shared/capsules.dart' as model;

import '../services/ai_service.dart';
import '../services/firestore_service.dart';
import '../services/gdrive_service.dart';
import '../services/watermark_service.dart';

class _SourceScreenshot {
  final String name;
  final Uint8List bytes;
  final XFile? xFile;
  bool analyzed = false;

  /// スクリーンショット元データを作成する。
  ///
  /// - [name]: ファイル名。
  /// - [bytes]: 画像のバイナリデータ。
  /// - [xFile]: ピッカーから取得した元ファイル情報（任意）。
  _SourceScreenshot({
    required this.name,
    required this.bytes,
    this.xFile,
  });
}

class _SplitReceiptItem {
  String date;
  int amount;
  String company;
  String objectName;
  String memo;
  String reserver;
  model.State state;
  String? linkedTruckOrderId;
  int? sourceImageIndex;
  NormalizedCropRect? cropRect;
  bool useCroppedImage;
  Uint8List? croppedPreviewBytes;
  bool selected = true;
  List<OrderRecord> dbDuplicates = const [];
  bool hasInBatchDuplicate = false;

  /// 分割された1件分の領収書データを作成する。
  ///
  /// - [date]: 取引日（YYYY-MM-DD 形式など）。
  /// - [amount]: 金額（円）。
  /// - [company]: 発行会社または店舗名。
  /// - [objectName]: 件名または内容。
  /// - [memo]: メモや内訳。
  /// - [reserver]: 担当者名。
  /// - [state]: 支払いステータス（デフォルトは支払済み）。
  /// - [linkedTruckOrderId]: 連携先のトラック予約 ID（任意）。
  /// - [sourceImageIndex]: 元となるスクリーンショットのインデックス（任意）。
  /// - [cropRect]: 正規化済みの切り抜き範囲（任意）。
  /// - [useCroppedImage]: 切り抜き画像を使用するかどうか（未指定時は [cropRect] の有無で決定）。
  /// - [croppedPreviewBytes]: 切り抜きプレビュー画像のバイナリデータ（任意）。
  _SplitReceiptItem({
    required this.date,
    required this.amount,
    this.company = '',
    this.objectName = '',
    this.memo = '',
    this.reserver = '',
    this.state = model.State.paid,
    this.linkedTruckOrderId,
    this.sourceImageIndex,
    this.cropRect,
    bool? useCroppedImage,
    this.croppedPreviewBytes,
  }) : useCroppedImage = useCroppedImage ?? (cropRect != null);

  /// 切り抜きが有効な場合に、Flutter の [Rect] 形式へ変換した正規化切り抜き範囲を返す。
  ///
  /// 戻り値: 有効な切り抜き範囲の [Rect]。無効または未設定の場合は `null`。
  Rect? get activeFlutterCropRect {
    if (!useCroppedImage || cropRect == null) return null;
    return Rect.fromLTRB(
      cropRect!.left,
      cropRect!.top,
      cropRect!.right,
      cropRect!.bottom,
    );
  }
}

class _SavedReceiptSummary {
  final String id;
  final String date;
  final int amount;
  final String objectName;
  final bool uploadedToDrive;
  final String? driveWarning;

  /// 保存完了した領収書のサマリー情報を作成する。
  ///
  /// - [id]: 保存された注文ドキュメントの ID。
  /// - [date]: 登録された日付文字列。
  /// - [amount]: 登録された金額（円）。
  /// - [objectName]: 登録された件名。
  /// - [uploadedToDrive]: Google Drive へのアップロードに成功したかどうか。
  /// - [driveWarning]: Google Drive 保存失敗時の警告メッセージ（任意）。
  const _SavedReceiptSummary({
    required this.id,
    required this.date,
    required this.amount,
    required this.objectName,
    required this.uploadedToDrive,
    this.driveWarning,
  });
}

class UsageHistorySplitterPage extends StatefulWidget {
  final String? initialOrderId;
  final String? initialDate;
  final Future<List<OrderRecord>> Function()? loadOrdersOverride;
  final List<UsageHistoryEntry>? initialEntriesForTest;

  /// 利用履歴から領収書を分割登録するページを生成する。
  ///
  /// - [key]: ウィジェットの識別キー。
  /// - [initialOrderId]: 初期連携先として指定するトラック予約 ID（任意）。
  /// - [initialDate]: 日付の既定値や年補完に用いる基準日文字列（任意）。
  /// - [loadOrdersOverride]: テスト等で注文読み込み処理を差し替えるコールバック（任意）。
  /// - [initialEntriesForTest]: テスト用に初期表示する利用履歴エントリ一覧（任意）。
  const UsageHistorySplitterPage({
    super.key,
    this.initialOrderId,
    this.initialDate,
    this.loadOrdersOverride,
    this.initialEntriesForTest,
  });

  /// このウィジェットの状態を生成する。
  ///
  /// 戻り値: [_UsageHistorySplitterPageState] のインスタンス。
  @override
  State<UsageHistorySplitterPage> createState() =>
      _UsageHistorySplitterPageState();
}

class _UsageHistorySplitterPageState extends State<UsageHistorySplitterPage> {
  final ImagePicker _picker = ImagePicker();
  final AiService _aiService = AiService();
  final WatermarkService _watermarkService = WatermarkService();
  final GDriveService _gdriveService = GDriveService();
  final NumberFormat _yenFormat = NumberFormat('#,###');
  final TextEditingController _commonReserverController =
      TextEditingController();

  FirestoreService? _firestoreServiceInstance;
  /// 遅延初期化された [FirestoreService] インスタンスを取得する。
  ///
  /// 戻り値: [FirestoreService] のインスタンス。
  FirestoreService get _firestoreService =>
      _firestoreServiceInstance ??= FirestoreService();

  final List<_SourceScreenshot> _screenshots = [];
  final List<_SplitReceiptItem> _items = [];

  List<OrderRecord> _allTruckOrders = [];
  Map<String, List<OrderRecord>> _existingInvoiceByKey = {};

  bool _isLoadingOrders = true;
  bool _isAnalyzing = false;
  bool _isSaving = false;
  int _savingCurrent = 0;
  int _savingTotal = 0;

  bool _addReceiptFooter = true;
  bool _uploadToDrive = true;

  /// テスト用初期エントリの展開と参照用注文データの読み込みを開始する。
  @override
  void initState() {
    super.initState();
    if (widget.initialEntriesForTest != null &&
        widget.initialEntriesForTest!.isNotEmpty) {
      for (final entry in widget.initialEntriesForTest!) {
        _items.add(
          _SplitReceiptItem(
            date: entry.date,
            amount: entry.amount,
            company: entry.company,
            objectName: entry.objectName,
            memo: entry.memo,
            cropRect: entry.cropRect,
            linkedTruckOrderId: _trimmedInitialOrderId,
          ),
        );
      }
    }
    _loadReferenceData();
  }

  /// 共通担当者入力コントローラーを破棄してリソースを解放する。
  @override
  void dispose() {
    _commonReserverController.dispose();
    super.dispose();
  }

  /// 前後の空白を除去した初期連携先の注文 ID を返す。
  ///
  /// 戻り値: 空でない注文 ID。未指定または空白のみの場合は `null`。
  String? get _trimmedInitialOrderId {
    final trimmed = widget.initialOrderId?.trim() ?? '';
    return trimmed.isNotEmpty ? trimmed : null;
  }

  /// 既定の日付文字列（YYYY-MM-DD 形式）を返す。
  ///
  /// 戻り値: [widget.initialDate] を解釈できた場合はその日付、できない場合は本日日付の文字列。
  String _defaultDateStr() {
    final parsed = FirestoreService.parseFlexibleDate(widget.initialDate);
    return parsed != null
        ? DateFormat('yyyy-MM-dd').format(parsed)
        : DateFormat('yyyy-MM-dd').format(DateTime.now());
  }

  /// 連携候補のトラック予約一覧と重複判定用の既存請求書インデックスを読み込む。
  Future<void> _loadReferenceData() async {
    setState(() => _isLoadingOrders = true);
    try {
      final allOrders = widget.loadOrdersOverride != null
          ? await widget.loadOrdersOverride!()
          : await _firestoreService.getAllOrdersForMatching();
      if (!mounted) return;

      final trucks =
          allOrders.where((o) => o.capsule.isTruckReservation).toList();
      trucks.sort((a, b) {
        final da = FirestoreService.parseFlexibleDate(a.capsule.date);
        final db = FirestoreService.parseFlexibleDate(b.capsule.date);
        if (da == null && db == null) return 0;
        if (da == null) return 1;
        if (db == null) return -1;
        return db.compareTo(da);
      });

      final invoices = allOrders.where((o) => o.capsule.isInvoice);
      final byKey = <String, List<OrderRecord>>{};
      for (final inv in invoices) {
        final dateStr = _extractInvoiceDateKey(inv);
        final amount = _extractInvoiceAmount(inv);
        if (dateStr.isNotEmpty && amount > 0) {
          byKey.putIfAbsent('${dateStr}_$amount', () => []).add(inv);
        }
      }

      setState(() {
        _allTruckOrders = trucks;
        _existingInvoiceByKey = byKey;
        _isLoadingOrders = false;
      });
      _refreshDuplicateFlags();
      _autoLinkUnlinkedItems();
    } catch (e) {
      debugPrint('Failed to load orders for usage history splitter: $e');
      if (!mounted) return;
      setState(() => _isLoadingOrders = false);
    }
  }

  /// 既存の請求書レコードから重複判定用の日付キー（YYYY-MM-DD 形式）を抽出する。
  ///
  /// - [record]: 日付を抽出する注文レコード。
  ///
  /// 戻り値: 正規化された日付文字列。解釈できない場合は空文字。
  String _extractInvoiceDateKey(OrderRecord record) {
    final candidates = [
      record.raw['receiptDate']?.toString(),
      record.raw['invoiceDate']?.toString(),
      record.capsule.date,
    ];
    for (final c in candidates) {
      final parsed = FirestoreService.parseFlexibleDate(c);
      if (parsed != null) {
        return DateFormat('yyyy-MM-dd').format(parsed);
      }
    }
    return '';
  }

  /// 既存の請求書レコードから重複判定用の金額を抽出する。
  ///
  /// - [record]: 金額を抽出する注文レコード。
  ///
  /// 戻り値: 抽出された正の金額（円）。取得できない場合は `0`。
  int _extractInvoiceAmount(OrderRecord record) {
    final candidates = [
      record.raw['receiptAmount'],
      record.raw['totalAmount'],
      record.capsule.price,
    ];
    for (final raw in candidates) {
      if (raw == null) continue;
      if (raw is num && raw.toInt() > 0) return raw.toInt();
      final cleaned = raw.toString().replaceAll(RegExp(r'[^0-9]'), '');
      final parsed = int.tryParse(cleaned);
      if (parsed != null && parsed > 0) return parsed;
    }
    return 0;
  }

  /// 未連携の各領収書アイテムに対し、日付から推測されるトラック予約 ID を自動で紐づける。
  void _autoLinkUnlinkedItems() {
    if (_allTruckOrders.isEmpty || _items.isEmpty) return;
    bool changed = false;
    for (final item in _items) {
      if (item.linkedTruckOrderId != null &&
          item.linkedTruckOrderId!.isNotEmpty) {
        continue;
      }
      final suggested = _suggestTruckOrderId(item.date);
      if (suggested != null) {
        item.linkedTruckOrderId = suggested;
        changed = true;
      }
    }
    if (changed && mounted) {
      setState(() {});
    }
  }

  /// 指定された日付文字列に基づき、最も適切な連携先トラック予約 ID を推測する。
  ///
  /// - [dateStr]: 領収書の日付文字列。
  ///
  /// 戻り値: 推測されたトラック予約 ID。該当する候補がない場合は `null`。
  String? _suggestTruckOrderId(String dateStr) {
    if (_trimmedInitialOrderId != null) {
      return _trimmedInitialOrderId;
    }
    final parsed = FirestoreService.parseFlexibleDate(dateStr);
    if (parsed == null || _allTruckOrders.isEmpty) return null;
    final candidates = FirestoreService.rankCandidateTruckOrders(
      parsed,
      _allTruckOrders,
    );
    if (candidates.isNotEmpty && candidates.first.dayDiff <= 3) {
      return candidates.first.record.id;
    }
    return null;
  }

  /// 全領収書アイテムの DB 重複およびバッチ内重複フラグを再計算する。
  ///
  /// - [autoUncheckDbDuplicates]: `true` の場合、DB 重複候補が見つかったアイテムの選択状態を自動で解除する。
  void _refreshDuplicateFlags({bool autoUncheckDbDuplicates = false}) {
    final inBatchCounts = <String, int>{};
    for (final item in _items) {
      final key = _itemDuplicateKey(item.date, item.amount);
      if (key.isNotEmpty) {
        inBatchCounts[key] = (inBatchCounts[key] ?? 0) + 1;
      }
    }

    setState(() {
      for (final item in _items) {
        final key = _itemDuplicateKey(item.date, item.amount);
        final dbDup = key.isNotEmpty
            ? (_existingInvoiceByKey[key] ?? const <OrderRecord>[])
            : const <OrderRecord>[];
        final inBatchDup = key.isNotEmpty && (inBatchCounts[key] ?? 0) > 1;
        item.dbDuplicates = dbDup;
        item.hasInBatchDuplicate = inBatchDup;
        if (autoUncheckDbDuplicates && dbDup.isNotEmpty) {
          item.selected = false;
        }
      }
    });
  }

  /// 日付文字列と金額から重複判定用の複合キーを生成する。
  ///
  /// - [dateStr]: 日付文字列。
  /// - [amount]: 金額（円）。
  ///
  /// 戻り値: `YYYY-MM-DD_金額` 形式のキー。日付が不正または金額が 0 以下の場合は空文字。
  String _itemDuplicateKey(String dateStr, int amount) {
    final parsed = FirestoreService.parseFlexibleDate(dateStr);
    if (parsed == null || amount <= 0) return '';
    return '${DateFormat('yyyy-MM-dd').format(parsed)}_$amount';
  }

  /// ギャラリーから利用履歴のスクリーンショット画像を複数選択して追加する。
  Future<void> _pickMultiImages() async {
    try {
      final picked = await _picker.pickMultiImage(
        maxWidth: 1600,
        imageQuality: 85,
      );
      if (picked.isEmpty) return;

      final added = <_SourceScreenshot>[];
      for (final file in picked) {
        final bytes = await file.readAsBytes();
        added.add(
          _SourceScreenshot(
            name: file.name,
            bytes: bytes,
            xFile: file,
          ),
        );
      }
      if (!mounted) return;
      setState(() {
        _screenshots.addAll(added);
      });
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('画像の選択に失敗しました: $e')),
      );
    }
  }

  /// カメラで画像を撮影し、スクリーンショット一覧に追加する。
  Future<void> _pickCameraImage() async {
    try {
      final XFile? image = await _picker.pickImage(
        source: ImageSource.camera,
        maxWidth: 1600,
        imageQuality: 85,
      );
      if (image == null) return;

      final bytes = await image.readAsBytes();
      if (!mounted) return;
      setState(() {
        _screenshots.add(
          _SourceScreenshot(
            name: image.name,
            bytes: bytes,
            xFile: image,
          ),
        );
      });
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('カメラ撮影に失敗しました: $e')),
      );
    }
  }

  /// 指定されたインデックスのスクリーンショットを削除し、各アイテムの画像参照インデックスを補正する。
  ///
  /// - [index]: 削除するスクリーンショットのインデックス。
  void _removeScreenshot(int index) {
    if (index < 0 || index >= _screenshots.length) return;
    setState(() {
      _screenshots.removeAt(index);
      for (final item in _items) {
        if (item.sourceImageIndex == null) continue;
        if (item.sourceImageIndex == index) {
          item.sourceImageIndex = null;
          item.croppedPreviewBytes = null;
          item.useCroppedImage = false;
        } else if (item.sourceImageIndex! > index) {
          item.sourceImageIndex = item.sourceImageIndex! - 1;
        }
      }
    });
  }

  /// 選択されたスクリーンショットを AI で解析し、個別の領収書アイテムに分割・追加する。
  Future<void> _analyzeScreenshots() async {
    if (_screenshots.isEmpty) return;

    setState(() => _isAnalyzing = true);
    try {
      final hasUnanalyzed = _screenshots.any((s) => !s.analyzed);
      final targetIndices = <int>[
        for (var i = 0; i < _screenshots.length; i++)
          if (!hasUnanalyzed || !_screenshots[i].analyzed) i,
      ];

      final fallbackYear =
          FirestoreService.parseFlexibleDate(widget.initialDate)?.year ??
              DateTime.now().year;

      int totalExtracted = 0;
      String? lastError;

      for (final imgIndex in targetIndices) {
        final src = _screenshots[imgIndex];
        if (src.xFile == null) continue;

        final result = await _aiService.extractUsageHistoryEntries(
          src.xFile!,
          fallbackYear: fallbackYear,
        );
        if (!mounted) return;

        if (result == null) {
          lastError = _aiService.lastError;
          continue;
        }

        src.analyzed = true;

        for (final entry in result.entries) {
          Uint8List? previewBytes;
          if (entry.cropRect != null) {
            try {
              previewBytes = await _watermarkService.cropImage(
                imageBytes: src.bytes,
                normalizedRect: Rect.fromLTRB(
                  entry.cropRect!.left,
                  entry.cropRect!.top,
                  entry.cropRect!.right,
                  entry.cropRect!.bottom,
                ),
                maxWidth: 720,
              );
            } catch (e) {
              debugPrint('Preview crop failed: $e');
            }
          }

          final effectiveDate =
              entry.date.isNotEmpty ? entry.date : _defaultDateStr();
          final suggestedTruckId = _suggestTruckOrderId(effectiveDate);

          _items.add(
            _SplitReceiptItem(
              date: effectiveDate,
              amount: entry.amount,
              company: entry.company,
              objectName: entry.objectName,
              memo: entry.memo,
              state: model.State.paid,
              linkedTruckOrderId: suggestedTruckId,
              sourceImageIndex: imgIndex,
              cropRect: entry.cropRect,
              useCroppedImage: entry.cropRect != null,
              croppedPreviewBytes: previewBytes,
            ),
          );
          totalExtracted++;
        }
      }

      if (!mounted) return;
      _refreshDuplicateFlags(autoUncheckDbDuplicates: true);
      setState(() => _isAnalyzing = false);

      if (totalExtracted == 0) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              lastError ?? '利用履歴の明細が見つかりませんでした。手動追加から登録できます。',
            ),
            backgroundColor: Colors.orange.shade800,
          ),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '$totalExtracted件の利用履歴を個別の領収書に分割しました。切り抜き範囲と連携先を確認してください。',
            ),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _isAnalyzing = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('解析中にエラーが発生しました: $e'),
          backgroundColor: Colors.red,
        ),
      );
    }
  }

  /// 指定された領収書アイテムの現在の切り抜き範囲に基づき、プレビュー画像を再生成する。
  ///
  /// - [item]: プレビュー画像を再生成する領収書アイテム。
  Future<void> _regenerateCropPreview(_SplitReceiptItem item) async {
    final idx = item.sourceImageIndex;
    if (idx == null || idx < 0 || idx >= _screenshots.length) {
      setState(() => item.croppedPreviewBytes = null);
      return;
    }
    final crop = item.activeFlutterCropRect;
    if (crop == null) {
      setState(() => item.croppedPreviewBytes = null);
      return;
    }
    try {
      final bytes = await _watermarkService.cropImage(
        imageBytes: _screenshots[idx].bytes,
        normalizedRect: crop,
        maxWidth: 720,
      );
      if (!mounted) return;
      setState(() => item.croppedPreviewBytes = bytes);
    } catch (e) {
      debugPrint('Failed to regenerate crop preview: $e');
    }
  }

  /// 指定された領収書アイテムの切り抜き範囲をスライダーで調整するダイアログを表示する。
  ///
  /// - [itemIndex]: 調整対象となる領収書アイテムのインデックス。
  Future<void> _showCropAdjustDialog(int itemIndex) async {
    final item = _items[itemIndex];
    final srcIdx = item.sourceImageIndex;
    if (srcIdx == null || srcIdx < 0 || srcIdx >= _screenshots.length) return;
    final srcBytes = _screenshots[srcIdx].bytes;

    final initial = item.cropRect ??
        const NormalizedCropRect(top: 0.0, left: 0.0, bottom: 1.0, right: 1.0);

    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (dialogContext) {
        double top = initial.top;
        double bottom = initial.bottom;
        double left = initial.left;
        double right = initial.right;

        return StatefulBuilder(
          builder: (context, setDialogState) {
            return AlertDialog(
              title: const Text('領収書の切り抜き範囲を調整'),
              content: SizedBox(
                width: 420,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Text(
                        'スライダーで1件分の領収書が収まる範囲を調整してください。',
                        style: TextStyle(fontSize: 12, color: Colors.black54),
                      ),
                      const SizedBox(height: 10),
                      Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxHeight: 320),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(10),
                            child: Stack(
                              fit: StackFit.passthrough,
                              children: [
                                Image.memory(
                                  srcBytes,
                                  fit: BoxFit.contain,
                                ),
                                Positioned.fill(
                                  child: CustomPaint(
                                    painter: _CropOverlayPainter(
                                      top: top,
                                      left: left,
                                      bottom: bottom,
                                      right: right,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        '上下の範囲: ${(top * 100).round()}% 〜 ${(bottom * 100).round()}%',
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      RangeSlider(
                        values: RangeValues(top, bottom),
                        min: 0.0,
                        max: 1.0,
                        onChanged: (values) {
                          if (values.end - values.start < 0.04) return;
                          setDialogState(() {
                            top = values.start;
                            bottom = values.end;
                          });
                        },
                      ),
                      Text(
                        '左右の範囲: ${(left * 100).round()}% 〜 ${(right * 100).round()}%',
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      RangeSlider(
                        values: RangeValues(left, right),
                        min: 0.0,
                        max: 1.0,
                        onChanged: (values) {
                          if (values.end - values.start < 0.10) return;
                          setDialogState(() {
                            left = values.start;
                            right = values.end;
                          });
                        },
                      ),
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop({
                    'useFull': true,
                  }),
                  child: const Text('画像全体を使う'),
                ),
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  child: const Text('キャンセル'),
                ),
                FilledButton(
                  onPressed: () => Navigator.of(dialogContext).pop({
                    'useFull': false,
                    'rect': NormalizedCropRect(
                      top: top,
                      left: left,
                      bottom: bottom,
                      right: right,
                    ),
                  }),
                  child: const Text('切り抜きを適用'),
                ),
              ],
            );
          },
        );
      },
    );

    if (result == null || !mounted) return;

    final bool useFull = result['useFull'] == true;
    setState(() {
      if (useFull) {
        item.useCroppedImage = false;
        item.croppedPreviewBytes = null;
      } else {
        item.cropRect = result['rect'] as NormalizedCropRect;
        item.useCroppedImage = true;
      }
    });
    if (!useFull) {
      await _regenerateCropPreview(item);
    }
  }

  /// 領収書アイテムを編集または手動で新規追加するダイアログを表示し、結果を反映する。
  ///
  /// - [editIndex]: 編集対象アイテムのインデックス。`null` の場合は新規追加モードで開く。
  Future<void> _editOrAddItem({int? editIndex}) async {
    final existing = editIndex != null ? _items[editIndex] : null;
    final dateCtrl = TextEditingController(
      text: existing?.date ?? _defaultDateStr(),
    );
    final amountCtrl = TextEditingController(
      text: existing != null && existing.amount > 0
          ? existing.amount.toString()
          : '',
    );
    final companyCtrl = TextEditingController(text: existing?.company ?? '');
    final objectNameCtrl =
        TextEditingController(text: existing?.objectName ?? '');
    final memoCtrl = TextEditingController(text: existing?.memo ?? '');
    final reserverCtrl = TextEditingController(text: existing?.reserver ?? '');
    model.State selectedState = existing?.state ?? model.State.paid;
    int? selectedSourceIdx = existing?.sourceImageIndex ??
        (_screenshots.isNotEmpty ? _screenshots.length - 1 : null);
    bool useCropped = existing?.useCroppedImage ?? (existing?.cropRect != null);

    final saved = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return AlertDialog(
              title: Text(editIndex != null ? '領収書データを編集' : '領収書を手動追加'),
              content: SizedBox(
                width: 420,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      TextField(
                        controller: dateCtrl,
                        decoration: InputDecoration(
                          labelText: '日付 (YYYY-MM-DD)',
                          border: const OutlineInputBorder(),
                          suffixIcon: IconButton(
                            icon: const Icon(Icons.calendar_today, size: 18),
                            onPressed: () async {
                              final initDate =
                                  FirestoreService.parseFlexibleDate(
                                          dateCtrl.text) ??
                                      DateTime.now();
                              final picked = await showDatePicker(
                                context: context,
                                initialDate: initDate,
                                firstDate: DateTime(2020),
                                lastDate: DateTime(2035),
                              );
                              if (picked != null) {
                                dateCtrl.text =
                                    DateFormat('yyyy-MM-dd').format(picked);
                              }
                            },
                          ),
                        ),
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: amountCtrl,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(
                          labelText: '金額（円）',
                          prefixText: '¥ ',
                          border: OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: companyCtrl,
                        decoration: const InputDecoration(
                          labelText: '発行会社 / 店舗名（例: ENEOS）',
                          border: OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: objectNameCtrl,
                        decoration: const InputDecoration(
                          labelText: '件名 / 内容（未入力時は自動補完）',
                          border: OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: memoCtrl,
                        decoration: const InputDecoration(
                          labelText: 'メモ / クーポン・内訳（任意）',
                          border: OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: reserverCtrl,
                        decoration: const InputDecoration(
                          labelText: '担当者（空欄時は共通担当者を使用）',
                          border: OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 10),
                      DropdownButtonFormField<model.State>(
                        initialValue: selectedState,
                        decoration: const InputDecoration(
                          labelText: 'ステータス',
                          border: OutlineInputBorder(),
                        ),
                        items: const [
                          DropdownMenuItem(
                            value: model.State.paid,
                            child: Text('支払済み（領収書）'),
                          ),
                          DropdownMenuItem(
                            value: model.State.unpaid,
                            child: Text('未払い（請求書）'),
                          ),
                        ],
                        onChanged: (val) {
                          if (val != null) {
                            setDialogState(() => selectedState = val);
                          }
                        },
                      ),
                      if (_screenshots.isNotEmpty) ...[
                        const SizedBox(height: 10),
                        DropdownButtonFormField<int?>(
                          initialValue: selectedSourceIdx,
                          decoration: const InputDecoration(
                            labelText: '使用するスクリーンショット',
                            border: OutlineInputBorder(),
                          ),
                          items: [
                            const DropdownMenuItem<int?>(
                              value: null,
                              child: Text('画像なし'),
                            ),
                            for (var i = 0; i < _screenshots.length; i++)
                              DropdownMenuItem<int?>(
                                value: i,
                                child: Text(
                                  '画像 ${i + 1}: ${_screenshots[i].name}',
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                          ],
                          onChanged: (val) {
                            setDialogState(() => selectedSourceIdx = val);
                          },
                        ),
                      ],
                      if (existing?.cropRect != null &&
                          selectedSourceIdx != null) ...[
                        const SizedBox(height: 4),
                        CheckboxListTile(
                          value: useCropped,
                          onChanged: (v) =>
                              setDialogState(() => useCropped = v ?? true),
                          title: const Text('切り抜き画像を使う'),
                          contentPadding: EdgeInsets.zero,
                          controlAffinity: ListTileControlAffinity.leading,
                          dense: true,
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  child: const Text('キャンセル'),
                ),
                FilledButton(
                  onPressed: () {
                    final parsedAmt = int.tryParse(
                          amountCtrl.text.replaceAll(RegExp(r'[^0-9]'), ''),
                        ) ??
                        0;
                    if (parsedAmt <= 0) return;
                    final comp = companyCtrl.text.trim();
                    final obj = objectNameCtrl.text.trim();
                    Navigator.of(dialogContext).pop({
                      'date': dateCtrl.text.trim(),
                      'amount': parsedAmt,
                      'company': comp,
                      'objectName': obj.isNotEmpty
                          ? obj
                          : (comp.isNotEmpty ? '$comp 領収書' : '領収書'),
                      'memo': memoCtrl.text.trim(),
                      'reserver': reserverCtrl.text.trim(),
                      'state': selectedState,
                      'sourceImageIndex': selectedSourceIdx,
                      'useCropped': useCropped,
                    });
                  },
                  child: const Text('反映'),
                ),
              ],
            );
          },
        );
      },
    );

    dateCtrl.dispose();
    amountCtrl.dispose();
    companyCtrl.dispose();
    objectNameCtrl.dispose();
    memoCtrl.dispose();
    reserverCtrl.dispose();

    if (saved == null || !mounted) return;

    if (editIndex != null) {
      final item = _items[editIndex];
      final prevSourceIdx = item.sourceImageIndex;
      setState(() {
        item.date = saved['date'] as String;
        item.amount = saved['amount'] as int;
        item.company = saved['company'] as String;
        item.objectName = saved['objectName'] as String;
        item.memo = saved['memo'] as String;
        item.reserver = saved['reserver'] as String;
        item.state = saved['state'] as model.State;
        item.sourceImageIndex = saved['sourceImageIndex'] as int?;
        item.useCroppedImage = saved['useCropped'] as bool;
        if (prevSourceIdx != item.sourceImageIndex) {
          item.croppedPreviewBytes = null;
        }
      });
      if (item.useCroppedImage && item.cropRect != null) {
        await _regenerateCropPreview(item);
      }
    } else {
      final dateStr = saved['date'] as String;
      setState(() {
        _items.add(
          _SplitReceiptItem(
            date: dateStr,
            amount: saved['amount'] as int,
            company: saved['company'] as String,
            objectName: saved['objectName'] as String,
            memo: saved['memo'] as String,
            reserver: saved['reserver'] as String,
            state: saved['state'] as model.State,
            linkedTruckOrderId: _suggestTruckOrderId(dateStr),
            sourceImageIndex: saved['sourceImageIndex'] as int?,
            useCroppedImage: false,
          ),
        );
      });
    }
    _refreshDuplicateFlags();
  }

  /// 連携先のトラック予約をラジオボタンで選択するダイアログを表示する。
  ///
  /// - [title]: ダイアログのタイトル文字列。
  /// - [currentOrderId]: 現在選択されているトラック予約 ID（未連携の場合は `null`）。
  /// - [referenceDateStr]: 候補の絞り込み・順位付けに用いる基準日文字列（任意）。
  ///
  /// 戻り値: 選択されたトラック予約 ID（連携解除時は空文字）。キャンセル時は `null`。
  Future<String?> _pickTruckOrderDialog({
    required String title,
    required String? currentOrderId,
    String? referenceDateStr,
  }) async {
    final parsedDate = FirestoreService.parseFlexibleDate(referenceDateStr);
    final candidates = parsedDate != null
        ? FirestoreService.rankCandidateTruckOrders(parsedDate, _allTruckOrders)
        : <TruckOrderCandidate>[];
    final candidateIds = candidates.map((c) => c.record.id).toSet();
    final remainingOrders =
        _allTruckOrders.where((o) => !candidateIds.contains(o.id)).toList();

    return showDialog<String>(
      context: context,
      builder: (dialogContext) {
        String tempSelected = currentOrderId ?? '';
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return AlertDialog(
              title: Text(title),
              content: SizedBox(
                width: 420,
                child: SingleChildScrollView(
                  child: RadioGroup<String>(
                    groupValue: tempSelected,
                    onChanged: (val) =>
                        setDialogState(() => tempSelected = val ?? ''),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const RadioListTile<String>(
                          value: '',
                          title: Text('連携しない（単独で保存）'),
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                        ),
                        if (candidates.isNotEmpty) ...[
                          const Padding(
                            padding: EdgeInsets.only(top: 8, bottom: 4),
                            child: Text(
                              '日時から推測された候補（±7日以内）',
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 13,
                              ),
                            ),
                          ),
                          ...candidates.map((c) {
                            final rec = c.record;
                            final badge = c.isWithinRentalPeriod
                                ? '利用期間内'
                                : (c.dayDiff == 0 ? '日付一致' : '${c.dayDiff}日差');
                            return RadioListTile<String>(
                              value: rec.id,
                              title: Text(
                                rec.capsule.objectName.isNotEmpty
                                    ? rec.capsule.objectName
                                    : rec.id,
                              ),
                              subtitle: Text('${rec.capsule.date} ($badge)'),
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                            );
                          }),
                        ],
                        if (remainingOrders.isNotEmpty) ...[
                          const Padding(
                            padding: EdgeInsets.only(top: 8, bottom: 4),
                            child: Text(
                              'その他のトラック予約',
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 13,
                              ),
                            ),
                          ),
                          ...remainingOrders.map((rec) {
                            return RadioListTile<String>(
                              value: rec.id,
                              title: Text(
                                rec.capsule.objectName.isNotEmpty
                                    ? rec.capsule.objectName
                                    : rec.id,
                              ),
                              subtitle: Text(rec.capsule.date),
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                            );
                          }),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  child: const Text('キャンセル'),
                ),
                FilledButton(
                  onPressed: () =>
                      Navigator.of(dialogContext).pop(tempSelected),
                  child: const Text('決定'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  /// 指定された領収書アイテムの連携先トラック予約をダイアログから変更する。
  ///
  /// - [index]: 連携先を変更する領収書アイテムのインデックス。
  Future<void> _selectTruckOrderForItem(int index) async {
    final item = _items[index];
    final selected = await _pickTruckOrderDialog(
      title: '連携するトラック予約を選択',
      currentOrderId: item.linkedTruckOrderId,
      referenceDateStr: item.date,
    );
    if (selected == null || !mounted) return;
    setState(() {
      item.linkedTruckOrderId = selected.isNotEmpty ? selected : null;
    });
  }

  /// 選択中の全領収書アイテムに対して、同一のトラック予約を一括で連携設定する。
  Future<void> _bulkLinkTruckOrder() async {
    final selectedItems = _items.where((e) => e.selected).toList();
    if (selectedItems.isEmpty) return;

    final chosen = await _pickTruckOrderDialog(
      title: '選択中の ${selectedItems.length} 件を一括連携',
      currentOrderId: selectedItems.first.linkedTruckOrderId,
      referenceDateStr: selectedItems.first.date,
    );
    if (chosen == null || !mounted) return;
    setState(() {
      for (final item in selectedItems) {
        item.linkedTruckOrderId = chosen.isNotEmpty ? chosen : null;
      }
    });
  }

  /// トラック予約 ID から画面表示用のラベル文字列を解決する。
  ///
  /// - [orderId]: 解決対象のトラック予約 ID。
  ///
  /// 戻り値: 日付と件名を含む表示用ラベル。未連携の場合は未連携メッセージ。
  String _resolveTruckOrderLabel(String? orderId) {
    if (orderId == null || orderId.isEmpty) return '未連携（単独で保存）';
    final matched = _allTruckOrders.where((o) => o.id == orderId).toList();
    if (matched.isEmpty) return '予約ID: $orderId';
    final rec = matched.first;
    final name =
        rec.capsule.objectName.isNotEmpty ? rec.capsule.objectName : rec.id;
    return '${rec.capsule.date} | $name';
  }

  /// 選択された領収書アイテムを検証し、画像加工・Google Drive 保存・Firestore 登録を一括実行する。
  Future<void> _saveAllSelected() async {
    final selectedItems = _items.where((e) => e.selected).toList();
    if (selectedItems.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('保存する領収書を1件以上選択してください。')),
      );
      return;
    }

    for (var i = 0; i < selectedItems.length; i++) {
      final item = selectedItems[i];
      if (FirestoreService.parseFlexibleDate(item.date) == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('${i + 1}件目の日付 (${item.date}) が不正です。YYYY-MM-DD形式で入力してください。'),
            backgroundColor: Colors.orange.shade800,
          ),
        );
        return;
      }
      if (item.amount <= 0) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('${i + 1}件目の金額が0円以下です。編集してください。'),
            backgroundColor: Colors.orange.shade800,
          ),
        );
        return;
      }
    }

    setState(() {
      _isSaving = true;
      _savingCurrent = 0;
      _savingTotal = selectedItems.length;
    });

    final savedSummaries = <_SavedReceiptSummary>[];
    final commonReserver = _commonReserverController.text.trim();

    try {
      for (var i = 0; i < selectedItems.length; i++) {
        if (!mounted) return;
        setState(() => _savingCurrent = i + 1);

        final item = selectedItems[i];
        final parsedDate = FirestoreService.parseFlexibleDate(item.date)!;
        final dateStr = DateFormat('yyyy-MM-dd').format(parsedDate);
        final company = item.company.trim();
        final memo = item.memo.trim();
        final parentId = (item.linkedTruckOrderId ?? '').trim();
        final effectiveReserver =
            item.reserver.trim().isNotEmpty ? item.reserver.trim() : commonReserver;
        final isPaid = item.state == model.State.paid;
        final kindLabel = isPaid ? '領収書' : '請求書';

        String linkedName = '';
        if (parentId.isNotEmpty) {
          final matched =
              _allTruckOrders.where((o) => o.id == parentId).toList();
          linkedName = matched.isNotEmpty ? matched.first.capsule.objectName : '';
        }

        String objectName = item.objectName.trim();
        if (objectName.isEmpty) {
          if (company.isNotEmpty) {
            objectName = '$company $kindLabel';
          } else if (linkedName.isNotEmpty) {
            objectName = '$linkedName 関連$kindLabel';
          } else {
            objectName = '$kindLabel ($dateStr)';
          }
        }

        String? driveUrl;
        String? driveWarning;

        final srcIdx = item.sourceImageIndex;
        final hasSourceImage =
            srcIdx != null && srcIdx >= 0 && srcIdx < _screenshots.length;

        if (hasSourceImage) {
          final src = _screenshots[srcIdx];
          final activeCropRect = item.activeFlutterCropRect;
          final footerLines = <String>[
            '種別: $kindLabel',
            '案件: $objectName',
            if (company.isNotEmpty) '発行: $company',
            '日付: $dateStr  金額: ¥${_yenFormat.format(item.amount)}',
            if (effectiveReserver.isNotEmpty) '担当: $effectiveReserver',
            if (linkedName.isNotEmpty) '連携予約: $linkedName',
            if (memo.isNotEmpty) 'メモ: $memo',
          ];

          Uint8List finalBytes = src.bytes;
          try {
            if (_addReceiptFooter) {
              finalBytes = await _watermarkService.buildReceiptImage(
                imageBytes: src.bytes,
                lines: footerLines,
                normalizedCropRect: activeCropRect,
                maxWidth: 1000,
              );
            } else if (activeCropRect != null) {
              finalBytes = await _watermarkService.cropImage(
                imageBytes: src.bytes,
                normalizedRect: activeCropRect,
                maxWidth: 1000,
              );
            }
          } catch (e) {
            debugPrint('Receipt image processing failed: $e');
          }

          if (_uploadToDrive) {
            final safeName = objectName
                .replaceAll(RegExp(r'[\\/:*?"<>|\s]+'), '_')
                .replaceAll(RegExp(r'^_+|_+$'), '');
            final prefix = isPaid ? 'Receipt' : 'Invoice';
            final uploadName =
                '${prefix}_${dateStr}_${safeName.isNotEmpty ? safeName : 'split'}_${i + 1}.png';

            driveUrl = await _gdriveService.uploadImage(
              fileName: uploadName,
              bytes: finalBytes,
              mimeType: 'image/png',
            );
            if (driveUrl == null) {
              driveWarning =
                  _gdriveService.lastError ?? 'Google Drive への保存に失敗しました';
            }
          }
        }

        final invoice = model.InvoiceCapsule(
          clientName: '',
          myCompany: company,
          invoiceDate: dateStr,
          totalAmount: item.amount,
          invoiceNumber: '',
          invoiceImgPath: driveUrl ??
              (hasSourceImage ? _screenshots[srcIdx].name : ''),
          relatedOrderId: parentId,
        );

        final order = model.OrderCapsule(
          state: item.state,
          percentage:
              '${(item.state.index / (model.State.values.length - 1) * 100).toInt()}%',
          date: dateStr,
          price: item.amount.toString(),
          objectName: objectName,
          lastUpdated: DateTime.now(),
          reserver: effectiveReserver,
          parentOrderId: parentId,
          capsuleType: 'invoice',
        );

        final savedId = await _firestoreService.saveInvoiceAndLinkToOrder(
          invoice: invoice,
          order: order,
          parentOrderId: parentId,
          imageUrl: driveUrl,
          memo: memo,
          invoiceCategory: 'related',
        );

        savedSummaries.add(
          _SavedReceiptSummary(
            id: savedId,
            date: dateStr,
            amount: item.amount,
            objectName: objectName,
            uploadedToDrive: driveUrl != null,
            driveWarning: driveWarning,
          ),
        );
      }

      await _loadReferenceData();
      if (!mounted) return;
      setState(() {
        _isSaving = false;
        _items.removeWhere((item) => item.selected);
      });

      final driveCount =
          savedSummaries.where((s) => s.uploadedToDrive).length;
      final warningCount =
          savedSummaries.where((s) => s.driveWarning != null).length;

      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text('${savedSummaries.length}件の領収書を個別に登録しました'),
          content: SizedBox(
            width: 420,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (_uploadToDrive)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Text(
                        warningCount > 0
                            ? 'Google Drive 保存: $driveCount/${savedSummaries.length}件（一部失敗あり）'
                            : 'すべての領収書画像を Google Drive に保存しました。',
                        style: TextStyle(
                          fontSize: 13,
                          color: warningCount > 0
                              ? Colors.orange.shade900
                              : Colors.teal.shade800,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ...savedSummaries.map(
                    (s) => ListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      leading: const Icon(
                        Icons.receipt_long_rounded,
                        color: Color(0xFF0F766E),
                      ),
                      title: Text(
                        s.objectName,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      subtitle: Text(
                        '${s.date}  |  ¥${_yenFormat.format(s.amount)}',
                      ),
                      trailing: const Icon(Icons.open_in_new, size: 18),
                      onTap: () {
                        Navigator.of(dialogContext).pop();
                        context.push('/order/${s.id}');
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('閉じる'),
            ),
          ],
        ),
      );

      if (_items.isEmpty &&
          _trimmedInitialOrderId != null &&
          mounted &&
          Navigator.of(context).canPop()) {
        Navigator.of(context).pop(savedSummaries.length);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _isSaving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('保存中にエラーが発生しました: $e'),
          backgroundColor: Colors.red,
        ),
      );
    }
  }

  /// 利用履歴分割登録ページの UI を構築する。
  ///
  /// - [context]: ビルドコンテキスト。
  ///
  /// 戻り値: スクリーンショット選択、分割明細一覧、一括保存オプションを含むページウィジェット。
  @override
  Widget build(BuildContext context) {
    final busy = _isAnalyzing || _isSaving;
    final selectedItems = _items.where((e) => e.selected).toList();
    final selectedTotal =
        selectedItems.fold<int>(0, (sum, item) => sum + item.amount);

    return Scaffold(
      backgroundColor: Colors.grey[100],
      appBar: AppBar(
        title: const Text(
          '利用履歴から領収書を分割登録',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        backgroundColor: Theme.of(context).colorScheme.inversePrimary,
      ),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 960),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16.0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildScreenshotSection(busy),
                const SizedBox(height: 16),
                _buildSplitItemsSection(
                  busy,
                  selectedItems.length,
                  selectedTotal,
                ),
                if (_items.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  _buildBatchOptionsCard(busy),
                  const SizedBox(height: 16),
                  FilledButton.icon(
                    onPressed:
                        busy || selectedItems.isEmpty ? null : _saveAllSelected,
                    icon: _isSaving
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.cloud_upload_rounded),
                    label: Text(
                      _isSaving
                          ? '保存中... ($_savingCurrent / $_savingTotal)'
                          : '選択した ${selectedItems.length} 件を個別の領収書として保存（合計 ¥${_yenFormat.format(selectedTotal)}）',
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    style: FilledButton.styleFrom(
                      backgroundColor: const Color(0xFF0F766E),
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(
                        vertical: 16,
                        horizontal: 16,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 32),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// スクリーンショットの選択・プレビュー・AI 解析ボタンを含むカードセクションを構築する。
  ///
  /// - [busy]: 解析または保存処理の実行中かどうか。
  ///
  /// 戻り値: スクリーンショット選択セクションのウィジェット。
  Widget _buildScreenshotSection(bool busy) {
    return Card(
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              '1. 利用履歴のスクリーンショットを選択',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 6),
            Text(
              'ENEOSアプリ等の利用履歴スクリーンショットを1枚または複数枚選択してください。AIが各取引を1件ずつ切り出し、個別の領収書に分割します。',
              style: TextStyle(fontSize: 13, color: Colors.grey[700]),
            ),
            const SizedBox(height: 12),
            if (_screenshots.isNotEmpty) ...[
              SizedBox(
                height: 168,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: _screenshots.length,
                  separatorBuilder: (_, __) => const SizedBox(width: 10),
                  itemBuilder: (context, index) {
                    final src = _screenshots[index];
                    return SizedBox(
                      width: 120,
                      child: Stack(
                        children: [
                          Positioned.fill(
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(12),
                              child: Container(
                                decoration: BoxDecoration(
                                  color: Colors.grey[200],
                                  border: Border.all(
                                    color: src.analyzed
                                        ? Colors.teal
                                        : Colors.grey.shade300,
                                    width: src.analyzed ? 2 : 1,
                                  ),
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                child: Image.memory(
                                  src.bytes,
                                  fit: BoxFit.cover,
                                ),
                              ),
                            ),
                          ),
                          Positioned(
                            top: 4,
                            right: 4,
                            child: InkWell(
                              onTap:
                                  busy ? null : () => _removeScreenshot(index),
                              child: Container(
                                decoration: const BoxDecoration(
                                  color: Colors.black54,
                                  shape: BoxShape.circle,
                                ),
                                padding: const EdgeInsets.all(4),
                                child: const Icon(
                                  Icons.close,
                                  size: 16,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                          ),
                          Positioned(
                            left: 4,
                            right: 4,
                            bottom: 4,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 3,
                              ),
                              decoration: BoxDecoration(
                                color: src.analyzed
                                    ? Colors.teal.withValues(alpha: 0.9)
                                    : Colors.black54,
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                src.analyzed
                                    ? '画像${index + 1}・解析済'
                                    : '画像${index + 1}',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                ),
                                textAlign: TextAlign.center,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(height: 12),
            ] else
              Container(
                height: 128,
                decoration: BoxDecoration(
                  color: Colors.grey[100],
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.grey.shade300),
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      Icons.content_cut_rounded,
                      size: 40,
                      color: Colors.grey[500],
                    ),
                    const SizedBox(height: 8),
                    Text(
                      '利用履歴のスクリーンショットを選択してください',
                      style: TextStyle(color: Colors.grey[600], fontSize: 13),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: busy ? null : _pickMultiImages,
                  icon: const Icon(Icons.photo_library_rounded),
                  label: const Text('ギャラリーから選択（複数可）'),
                ),
                OutlinedButton.icon(
                  onPressed: busy ? null : _pickCameraImage,
                  icon: const Icon(Icons.camera_alt_rounded),
                  label: const Text('カメラで撮影'),
                ),
                if (_screenshots.isNotEmpty)
                  FilledButton.icon(
                    onPressed: busy ? null : _analyzeScreenshots,
                    icon: _isAnalyzing
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.auto_awesome),
                    label: Text(
                      _isAnalyzing ? 'AI で分割・解析中...' : 'AI で利用履歴を分割・読み取る',
                    ),
                    style: FilledButton.styleFrom(
                      backgroundColor: Colors.teal,
                      foregroundColor: Colors.white,
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// 分割された領収書アイテムの一覧と一括操作ボタンを含むカードセクションを構築する。
  ///
  /// - [busy]: 解析または保存処理の実行中かどうか。
  /// - [selectedCount]: 現在選択されている領収書アイテムの件数。
  /// - [selectedTotal]: 現在選択されている領収書アイテムの合計金額（円）。
  ///
  /// 戻り値: 分割明細確認セクションのウィジェット。
  Widget _buildSplitItemsSection(
    bool busy,
    int selectedCount,
    int selectedTotal,
  ) {
    final allSelected =
        _items.isNotEmpty && _items.every((item) => item.selected);

    return Card(
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                const Text(
                  '2. 分割された領収書の確認・調整',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                ),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    if (_items.isNotEmpty) ...[
                      TextButton(
                        onPressed: busy
                            ? null
                            : () {
                                setState(() {
                                  final next = !allSelected;
                                  for (final item in _items) {
                                    item.selected = next;
                                  }
                                });
                              },
                        child: Text(allSelected ? '全解除' : '全選択'),
                      ),
                      TextButton.icon(
                        onPressed: busy || selectedCount == 0
                            ? null
                            : _bulkLinkTruckOrder,
                        icon: const Icon(Icons.link_rounded, size: 17),
                        label: const Text('一括で予約連携'),
                      ),
                    ],
                    TextButton.icon(
                      onPressed: busy ? null : () => _editOrAddItem(),
                      icon: const Icon(Icons.add, size: 18),
                      label: const Text('手動で1件追加'),
                    ),
                  ],
                ),
              ],
            ),
            if (_items.isNotEmpty) ...[
              const SizedBox(height: 6),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: const Color(0xFFF1F5F9),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Wrap(
                  spacing: 12,
                  runSpacing: 4,
                  alignment: WrapAlignment.spaceBetween,
                  children: [
                    Text(
                      '選択中: $selectedCount / ${_items.length} 件',
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 13,
                        color: Color(0xFF0F172A),
                      ),
                    ),
                    Text(
                      '選択合計: ¥${_yenFormat.format(selectedTotal)}',
                      style: const TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 13,
                        color: Color(0xFF0F766E),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            const Divider(height: 20),
            if (_isLoadingOrders && _items.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 16),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_items.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12.0),
                child: Text(
                  'スクリーンショットを選択して「AI で利用履歴を分割・読み取る」を押すと、1件ずつの領収書カードがここに表示されます。',
                  style: TextStyle(color: Colors.grey[600], fontSize: 13),
                ),
              )
            else
              ...List.generate(
                _items.length,
                (index) => _buildSplitItemCard(index, busy),
              ),
          ],
        ),
      ),
    );
  }

  /// 分割された1件分の領収書カードウィジェットを構築する。
  ///
  /// - [index]: 対象となる領収書アイテムのインデックス。
  /// - [busy]: 解析または保存処理の実行中かどうか。
  ///
  /// 戻り値: 選択状態・プレビュー画像・連携先・操作ボタンを備えたカードウィジェット。
  Widget _buildSplitItemCard(int index, bool busy) {
    final item = _items[index];
    final isPaid = item.state == model.State.paid;
    final hasDbDup = item.dbDuplicates.isNotEmpty;
    final hasInBatchDup = item.hasInBatchDuplicate;
    final hasSourceImg = item.sourceImageIndex != null &&
        item.sourceImageIndex! >= 0 &&
        item.sourceImageIndex! < _screenshots.length;
    final previewBytes = item.useCroppedImage && item.croppedPreviewBytes != null
        ? item.croppedPreviewBytes
        : (hasSourceImg ? _screenshots[item.sourceImageIndex!].bytes : null);

    final borderColor = !item.selected
        ? Colors.grey.shade300
        : (hasDbDup || hasInBatchDup
            ? Colors.orange.shade400
            : const Color(0xFF0F766E).withValues(alpha: 0.45));

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: item.selected ? Colors.white : Colors.grey.shade100,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: borderColor,
          width: item.selected ? 1.5 : 1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Checkbox(
                value: item.selected,
                onChanged: busy
                    ? null
                    : (v) => setState(() => item.selected = v ?? true),
                visualDensity: VisualDensity.compact,
              ),
              Expanded(
                child: Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    _StatusBadge(
                      label: isPaid ? '支払済み・領収書' : '未払い・請求書',
                      color: isPaid
                          ? const Color(0xFF059669)
                          : const Color(0xFFDC2626),
                    ),
                    if (hasSourceImg)
                      _StatusBadge(
                        label: item.activeFlutterCropRect != null
                            ? '切り抜き済み'
                            : '画像全体',
                        color: item.activeFlutterCropRect != null
                            ? const Color(0xFF0F766E)
                            : const Color(0xFF64748B),
                      ),
                    if (hasDbDup)
                      const _StatusBadge(
                        label: 'DB登録済みの可能性',
                        color: Color(0xFFD97706),
                      ),
                    if (hasInBatchDup)
                      const _StatusBadge(
                        label: '同一日・同額の重複候補',
                        color: Color(0xFFEA580C),
                      ),
                  ],
                ),
              ),
              Text(
                '¥${_yenFormat.format(item.amount)}',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                  color: item.selected
                      ? const Color(0xFF0F172A)
                      : Colors.grey.shade600,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (previewBytes != null) ...[
            GestureDetector(
              onTap: busy || !hasSourceImg
                  ? null
                  : () => _showCropAdjustDialog(index),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: Container(
                  width: double.infinity,
                  constraints: const BoxConstraints(maxHeight: 150),
                  decoration: BoxDecoration(
                    color: Colors.grey[100],
                    border: Border.all(color: Colors.grey.shade300),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Image.memory(
                    previewBytes,
                    fit: BoxFit.contain,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 8),
          ],
          Text(
            item.objectName.isNotEmpty ? item.objectName : '領収書 #${index + 1}',
            style: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: Color(0xFF0F172A),
            ),
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 12,
            runSpacing: 4,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.calendar_today, size: 14, color: Colors.grey[600]),
                  const SizedBox(width: 4),
                  Text(
                    item.date.isNotEmpty ? item.date : '日付未設定',
                    style: TextStyle(fontSize: 13, color: Colors.grey[800]),
                  ),
                ],
              ),
              if (item.company.isNotEmpty)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.storefront_rounded,
                        size: 14, color: Colors.grey[600]),
                    const SizedBox(width: 4),
                    Text(
                      item.company,
                      style: TextStyle(fontSize: 13, color: Colors.grey[800]),
                    ),
                  ],
                ),
            ],
          ),
          if (item.memo.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              'メモ: ${item.memo}',
              style: TextStyle(fontSize: 12, color: Colors.grey[700]),
            ),
          ],
          const SizedBox(height: 6),
          Row(
            children: [
              Icon(
                Icons.local_shipping_rounded,
                size: 15,
                color: item.linkedTruckOrderId != null
                    ? const Color(0xFF4F46E5)
                    : Colors.grey[500],
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '連携先: ${_resolveTruckOrderLabel(item.linkedTruckOrderId)}',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: item.linkedTruckOrderId != null
                        ? FontWeight.w600
                        : FontWeight.normal,
                    color: item.linkedTruckOrderId != null
                        ? const Color(0xFF3730A3)
                        : Colors.grey[700],
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              OutlinedButton.icon(
                onPressed: busy ? null : () => _editOrAddItem(editIndex: index),
                icon: const Icon(Icons.edit_outlined, size: 16),
                label: const Text('編集'),
                style: OutlinedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
              ),
              if (hasSourceImg)
                OutlinedButton.icon(
                  onPressed: busy ? null : () => _showCropAdjustDialog(index),
                  icon: const Icon(Icons.crop_rounded, size: 16),
                  label: const Text('切り抜き調整'),
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                  ),
                ),
              OutlinedButton.icon(
                onPressed: busy ? null : () => _selectTruckOrderForItem(index),
                icon: const Icon(Icons.link_rounded, size: 16),
                label: const Text('連携先変更'),
                style: OutlinedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
              ),
              TextButton.icon(
                onPressed: busy
                    ? null
                    : () {
                        setState(() => _items.removeAt(index));
                        _refreshDuplicateFlags();
                      },
                icon: const Icon(Icons.delete_outline,
                    size: 16, color: Colors.red),
                label: const Text('削除', style: TextStyle(color: Colors.red)),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// 共通担当者や画像フッター・Google Drive 保存の有無を設定するオプションカードを構築する。
  ///
  /// - [busy]: 解析または保存処理の実行中かどうか。
  ///
  /// 戻り値: 一括保存オプションカードのウィジェット。
  Widget _buildBatchOptionsCard(bool busy) {
    return Card(
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              '3. 一括保存オプション',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _commonReserverController,
              enabled: !busy,
              decoration: const InputDecoration(
                labelText: '共通担当者（各項目で担当者未設定の場合に適用）',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 8),
            CheckboxListTile(
              value: _addReceiptFooter,
              onChanged: busy
                  ? null
                  : (v) => setState(() => _addReceiptFooter = v ?? true),
              title: const Text('各領収書画像の下部に日付・金額などの領収書フッターを付与する'),
              subtitle: const Text(
                '切り抜き画像を隠さず、年を含む領収日・金額・発行元を明記します',
                style: TextStyle(fontSize: 12),
              ),
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
            ),
            CheckboxListTile(
              value: _uploadToDrive,
              onChanged: busy
                  ? null
                  : (v) => setState(() => _uploadToDrive = v ?? true),
              title: const Text('Google Drive にも1件ずつ個別画像を保存する'),
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
            ),
          ],
        ),
      ),
    );
  }
}

class _StatusBadge extends StatelessWidget {
  final String label;
  final Color color;

  /// ステータスバッジウィジェットを生成する。
  ///
  /// - [label]: バッジに表示するラベル文字列。
  /// - [color]: バッジの文字色および枠線・背景の基調色。
  const _StatusBadge({
    required this.label,
    required this.color,
  });

  /// 角丸のステータスバッジ UI を構築する。
  ///
  /// - [context]: ビルドコンテキスト。
  ///
  /// 戻り値: 装飾されたラベルバッジのウィジェット。
  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          color: color,
        ),
      ),
    );
  }
}

class _CropOverlayPainter extends CustomPainter {
  final double top;
  final double left;
  final double bottom;
  final double right;

  /// 切り抜き範囲オーバーレイのペインターを生成する。
  ///
  /// - [top]: 上端の正規化座標（0.0〜1.0）。
  /// - [left]: 左端の正規化座標（0.0〜1.0）。
  /// - [bottom]: 下端の正規化座標（0.0〜1.0）。
  /// - [right]: 右端の正規化座標（0.0〜1.0）。
  const _CropOverlayPainter({
    required this.top,
    required this.left,
    required this.bottom,
    required this.right,
  });

  /// 切り抜き範囲外を半透明マスクで覆い、切り抜き領域の枠線を描画する。
  ///
  /// - [canvas]: 描画対象のキャンバス。
  /// - [size]: 描画領域のサイズ。
  @override
  void paint(Canvas canvas, Size size) {
    final cropRect = Rect.fromLTRB(
      left * size.width,
      top * size.height,
      right * size.width,
      bottom * size.height,
    );

    final shadePaint = Paint()..color = Colors.black.withValues(alpha: 0.55);
    final outerPath = Path()
      ..addRect(Rect.fromLTWH(0, 0, size.width, size.height));
    final innerPath = Path()..addRect(cropRect);
    final maskPath =
        Path.combine(PathOperation.difference, outerPath, innerPath);
    canvas.drawPath(maskPath, shadePaint);

    final borderPaint = Paint()
      ..color = Colors.tealAccent
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.5;
    canvas.drawRect(cropRect, borderPaint);
  }

  /// 切り抜き範囲の座標が変更された場合に再描画が必要であることを判定する。
  ///
  /// - [oldDelegate]: 前回の描画で使用されたペインター。
  ///
  /// 戻り値: いずれかの座標が変化していれば `true`。
  @override
  bool shouldRepaint(covariant _CropOverlayPainter oldDelegate) {
    return oldDelegate.top != top ||
        oldDelegate.left != left ||
        oldDelegate.bottom != bottom ||
        oldDelegate.right != right;
  }
}
