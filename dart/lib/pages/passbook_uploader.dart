import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:shared/capsules.dart' as model;

import '../services/ai_service.dart';
import '../services/firestore_service.dart';
import '../services/gdrive_service.dart';

class _PassbookRowItem {
  PassbookEntry entry;
  List<Map<String, dynamic>> dbDuplicates;
  bool hasInImageDuplicate;
  bool skipAsDuplicate;
  List<String> selectedOrderIds;
  String matchReason;
  bool isManualLink;

  /// 通帳明細 1 行分の表示・照合状態オブジェクトを生成する。
  ///
  /// - [entry]: 読み取りまたは手動入力された通帳明細データ。
  /// - [selectedOrderIds]: 初期選択する連携先オーダー ID の一覧。
  _PassbookRowItem({
    required this.entry,
    List<String>? selectedOrderIds,
  }) : dbDuplicates = const [], hasInImageDuplicate = false, skipAsDuplicate = false, matchReason = '', isManualLink = false, selectedOrderIds = List<String>.from(selectedOrderIds ?? const []);

  /// 既存 DB または同一画像内に重複候補が存在するかどうかを返す。
  bool get hasAnyDuplicate => dbDuplicates.isNotEmpty || hasInImageDuplicate;
}

class PassbookUploaderPage extends StatefulWidget {
  /// 通帳データ読み取り・照合画面を生成する。
  ///
  /// - [key]: ウィジェットキー。
  const PassbookUploaderPage({super.key});

  /// このウィジェットの状態オブジェクトを生成する。
  ///
  /// 戻り値: [_PassbookUploaderPageState] のインスタンス。
  @override
  State<PassbookUploaderPage> createState() => _PassbookUploaderPageState();
}

class _PassbookUploaderPageState extends State<PassbookUploaderPage> {
  final ImagePicker _picker = ImagePicker();
  final AiService _aiService = AiService();
  final FirestoreService _firestoreService = FirestoreService();
  final GDriveService _gdriveService = GDriveService();
  final NumberFormat _yenFormat = NumberFormat('#,###');

  XFile? _selectedImage;
  Uint8List? _imageBytes;
  bool _isAnalyzing = false;
  bool _isSaving = false;
  bool _uploadImageToDrive = true;

  List<OrderRecord> _allOrders = [];
  Map<String, List<Map<String, dynamic>>> _existingPaymentKeys = {};
  List<_PassbookRowItem> _rows = [];

  /// 画面初期化時に照合用の注文一覧と既存入金キーを読み込む。
  @override
  void initState() {
    super.initState();
    _loadReferenceData();
  }

  /// 照合対象の全注文データおよび既存の入金記録キーを Firestore から並列取得する。
  Future<void> _loadReferenceData() async {
    final results = await Future.wait([
      _firestoreService.getAllOrdersForMatching(),
      _firestoreService.getExistingPaymentRecordsByKey(),
    ]);
    if (!mounted) return;
    setState(() {
      _allOrders = results[0] as List<OrderRecord>;
      _existingPaymentKeys =
          results[1] as Map<String, List<Map<String, dynamic>>>;
    });
    _refreshDuplicateFlags();
  }

  /// 指定された取得元から通帳画像を選択し、バイト列を読み込む。
  ///
  /// - [source]: 画像の取得元（ギャラリーまたはカメラ）。
  Future<void> _pickImage(ImageSource source) async {
    try {
      final XFile? image = await _picker.pickImage(
        source: source,
        maxWidth: 1600,
        imageQuality: 85,
      );
      if (image == null) return;

      final bytes = await image.readAsBytes();
      if (!mounted) return;
      setState(() {
        _selectedImage = image;
        _imageBytes = bytes;
      });
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('画像の選択に失敗しました: $e')),
      );
    }
  }

  /// 選択中の通帳画像を AI で解析し、重複判定と自動照合を実行する。
  Future<void> _analyzePassbook() async {
    if (_selectedImage == null) return;

    setState(() => _isAnalyzing = true);

    try {
      // 最新の注文・重複データを再取得
      await _loadReferenceData();

      final entries =
          await _aiService.extractPassbookEntries(_selectedImage!);
      if (!mounted) return;

      if (entries == null) {
        setState(() => _isAnalyzing = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              _aiService.lastError ?? '通帳の読み取りに失敗しました。手動で明細を追加できます。',
            ),
            backgroundColor: Colors.orange.shade800,
          ),
        );
        return;
      }

      final newRows = entries.map((e) => _PassbookRowItem(entry: e)).toList();
      _rows = newRows;
      _refreshDuplicateFlags(autoSetSkipOnDbDuplicate: true);

      // 重複スキップ対象外かつ入金明細に対して AI で 1対1 自動照合
      await _runAutoMatch();

      if (!mounted) return;
      setState(() => _isAnalyzing = false);

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('${_rows.length}件の通帳明細を読み取りました。重複と連携先を確認してください。'),
          backgroundColor: Colors.green,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _isAnalyzing = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('解析エラー: $e'),
          backgroundColor: Colors.red,
        ),
      );
    }
  }

  /// 各明細行について既存 DB および画像内での重複フラグを再評価する。
  ///
  /// - [autoSetSkipOnDbDuplicate]: `true` の場合、DB 重複がある行を自動的にスキップ対象にする。
  void _refreshDuplicateFlags({bool autoSetSkipOnDbDuplicate = false}) {
    final Map<String, int> inImageCounts = {};
    for (final row in _rows) {
      final key = '${row.entry.date}_${row.entry.amount}';
      inImageCounts[key] = (inImageCounts[key] ?? 0) + 1;
    }

    setState(() {
      for (final row in _rows) {
        final key = '${row.entry.date}_${row.entry.amount}';
        final dbDup = _existingPaymentKeys[key] ?? const [];
        final inImgDup = (inImageCounts[key] ?? 0) > 1;
        row.dbDuplicates = dbDup;
        row.hasInImageDuplicate = inImgDup;
        if (autoSetSkipOnDbDuplicate && dbDup.isNotEmpty) {
          row.skipAsDuplicate = true;
        }
      }
    });
  }

  /// 未払いの注文一覧と通帳明細を AI で 1 対 1 に自動照合し、高信頼の候補を割り当てる。
  Future<void> _runAutoMatch() async {
    final unpaidOrders = _allOrders
        .where((o) => o.capsule.state == model.State.unpaid)
        .toList();
    if (unpaidOrders.isEmpty || _rows.isEmpty) return;

    final ordersJson = unpaidOrders
        .map((o) => {
              'id': o.id,
              'date': o.capsule.date,
              'price': o.capsule.price,
              'objectName': o.capsule.objectName,
              'reserver': o.capsule.reserver,
              'capsuleType': o.capsule.capsuleType,
            })
        .toList();

    final suggestions = await _aiService.matchPassbookEntriesToOrders(
      entries: _rows.map((r) => r.entry).toList(),
      ordersJson: ordersJson,
    );

    if (!mounted) return;

    final validOrderIds = unpaidOrders.map((o) => o.id).toSet();
    final sorted = suggestions
        .where((s) =>
            s.entryIndex >= 0 &&
            s.entryIndex < _rows.length &&
            validOrderIds.contains(s.orderId) &&
            (s.confidence == 'high' || s.confidenceScore >= 0.7))
        .toList()
      ..sort((a, b) => b.confidenceScore.compareTo(a.confidenceScore));

    // キャッシュから絞った候補 ID のみリアルタイム読み取りして最新状態を確認
    final candidateIds = sorted.map((s) => s.orderId).toSet();
    final realtimeMap = <String, OrderRecord>{};
    if (candidateIds.isNotEmpty) {
      final latestRecords =
          await _firestoreService.refreshOrdersByIds(candidateIds);
      if (!mounted) return;
      for (final rec in latestRecords) {
        realtimeMap[rec.id] = rec;
      }
      if (realtimeMap.isNotEmpty) {
        _allOrders = _allOrders
            .map((o) => realtimeMap[o.id] ?? o)
            .toList();
      }
    }

    final usedEntries = <int>{};
    final usedOrders = <String>{};

    // 手動で既に選択済みの注文は優先保護
    for (var i = 0; i < _rows.length; i++) {
      final row = _rows[i];
      if (row.isManualLink && row.selectedOrderIds.isNotEmpty) {
        usedEntries.add(i);
        usedOrders.addAll(row.selectedOrderIds);
      }
    }

    setState(() {
      for (final s in sorted) {
        final row = _rows[s.entryIndex];
        if (row.skipAsDuplicate) continue;
        if (usedEntries.contains(s.entryIndex) ||
            usedOrders.contains(s.orderId)) {
          continue;
        }
        final latest = realtimeMap[s.orderId];
        if (latest != null && latest.capsule.state != model.State.unpaid) {
          continue;
        }
        // AI 自動照合は 1対1 のみ
        row.selectedOrderIds = [s.orderId];
        row.matchReason = s.reason;
        row.isManualLink = false;
        usedEntries.add(s.entryIndex);
        usedOrders.add(s.orderId);
      }
    });
  }

  /// 指定行の連携先オーダーを手動で選択するダイアログを表示し、結果を反映する。
  ///
  /// - [rowIndex]: 対象の明細行インデックス。
  Future<void> _selectOrderManually(int rowIndex) async {
    final row = _rows[rowIndex];

    final chosen = await showDialog<List<String>>(
      context: context,
      builder: (dialogContext) {
        final tempSelected = Set<String>.from(row.selectedOrderIds);
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return AlertDialog(
              title: const Text('支払先を選択（手動時は複数可）'),
              content: SizedBox(
                width: double.maxFinite,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '通帳明細: ${row.entry.date} / ¥${_yenFormat.format(row.entry.amount)} (${row.entry.description})',
                        style: const TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 13,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          Text(
                            '選択中: ${tempSelected.length}件',
                            style: TextStyle(
                              fontSize: 12,
                              color: Colors.teal.shade800,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const Spacer(),
                          TextButton(
                            onPressed: () =>
                                setDialogState(() => tempSelected.clear()),
                            child: const Text('すべて解除（未照合）'),
                          ),
                        ],
                      ),
                      const Divider(),
                      ..._allOrders.map((rec) {
                        final assignedIndex = _rows.indexWhere((r) =>
                            r != row &&
                            !r.skipAsDuplicate &&
                            r.selectedOrderIds.contains(rec.id));
                        final isTakenElsewhere = assignedIndex >= 0;
                        final title = rec.capsule.objectName.isNotEmpty
                            ? rec.capsule.objectName
                            : rec.id;
                        final stateLabel =
                            model.StateJp[rec.capsule.state] ??
                                rec.capsule.state.name;
                        final typeLabel =
                            rec.capsule.isInvoice ? '請求書' : 'トラック';

                        return CheckboxListTile(
                          value: tempSelected.contains(rec.id),
                          onChanged: (checked) {
                            setDialogState(() {
                              if (checked == true) {
                                tempSelected.add(rec.id);
                              } else {
                                tempSelected.remove(rec.id);
                              }
                            });
                          },
                          title: Text(
                            '[$typeLabel] $title${isTakenElsewhere ? " (他の行に割当中)" : ""}',
                            style: TextStyle(
                              fontWeight: rec.capsule.state == model.State.unpaid
                                  ? FontWeight.bold
                                  : FontWeight.normal,
                            ),
                          ),
                          subtitle: Text(
                            '日付: ${rec.capsule.date} | 金額: ${rec.capsule.price} | $stateLabel',
                          ),
                          controlAffinity: ListTileControlAffinity.leading,
                          dense: true,
                        );
                      }),
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  child: const Text('キャンセル'),
                ),
                ElevatedButton(
                  onPressed: () =>
                      Navigator.of(dialogContext).pop(tempSelected.toList()),
                  child: const Text('決定'),
                ),
              ],
            );
          },
        );
      },
    );

    if (chosen == null) return;

    setState(() {
      if (chosen.isEmpty) {
        row.selectedOrderIds = [];
        row.matchReason = '';
        row.isManualLink = true;
      } else {
        // 他の行に割り当てられていた場合は重複を防ぐため解除
        for (var i = 0; i < _rows.length; i++) {
          if (i != rowIndex) {
            _rows[i].selectedOrderIds.removeWhere((id) => chosen.contains(id));
            if (_rows[i].selectedOrderIds.isEmpty) {
              _rows[i].matchReason = '';
              _rows[i].isManualLink = false;
            }
          }
        }
        row.selectedOrderIds = chosen;
        row.matchReason = chosen.length > 1
            ? '手動で複数連携 (${chosen.length}件)'
            : '手動で連携';
        row.isManualLink = true;
        row.skipAsDuplicate = false;
      }
    });
  }

  /// 通帳明細の新規追加または既存行の編集ダイアログを表示し、リストへ反映する。
  ///
  /// - [editIndex]: 編集対象の行インデックス。新規追加時は `null`。
  Future<void> _editOrAddEntry({int? editIndex}) async {
    final existing = editIndex != null ? _rows[editIndex].entry : null;
    final dateCtrl = TextEditingController(
      text: existing?.date ?? DateFormat('yyyy-MM-dd').format(DateTime.now()),
    );
    final amountCtrl = TextEditingController(
      text: existing != null ? existing.amount.toString() : '',
    );
    final descCtrl = TextEditingController(
      text: existing?.description ?? '',
    );
    String type = existing?.type ?? 'deposit';

    final saved = await showDialog<PassbookEntry>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text(editIndex != null ? '通帳明細を編集' : '通帳明細を手動追加'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButtonFormField<String>(
                  initialValue: type,
                  decoration: const InputDecoration(
                    labelText: '種別',
                    border: OutlineInputBorder(),
                  ),
                  items: const [
                    DropdownMenuItem(value: 'deposit', child: Text('入金')),
                    DropdownMenuItem(value: 'withdrawal', child: Text('出金')),
                  ],
                  onChanged: (val) {
                    if (val != null) setDialogState(() => type = val);
                  },
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: dateCtrl,
                  decoration: const InputDecoration(
                    labelText: '日付 (YYYY-MM-DD)',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: amountCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: '金額（円）',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: descCtrl,
                  decoration: const InputDecoration(
                    labelText: '摘要 / 振込人',
                    border: OutlineInputBorder(),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('キャンセル'),
            ),
            ElevatedButton(
              onPressed: () {
                final parsedAmt = int.tryParse(
                      amountCtrl.text.replaceAll(RegExp(r'[^0-9]'), ''),
                    ) ??
                    0;
                if (parsedAmt <= 0) return;
                Navigator.of(dialogContext).pop(
                  PassbookEntry(
                    date: dateCtrl.text.trim(),
                    amount: parsedAmt,
                    type: type,
                    description: descCtrl.text.trim(),
                  ),
                );
              },
              child: const Text('反映'),
            ),
          ],
        ),
      ),
    );

    dateCtrl.dispose();
    amountCtrl.dispose();
    descCtrl.dispose();

    if (saved == null) return;

    setState(() {
      if (editIndex != null) {
        _rows[editIndex].entry = saved;
      } else {
        _rows.add(_PassbookRowItem(entry: saved));
      }
    });
    _refreshDuplicateFlags();
  }

  /// 確認済みの全明細を Firestore へ一括反映し、必要に応じて通帳画像を Google Drive へ保存する。
  Future<void> _commitAll() async {
    if (_rows.isEmpty) return;

    setState(() => _isSaving = true);

    int matchedCount = 0;
    int unmatchedCount = 0;
    int skippedCount = 0;
    String? passbookDriveUrl;

    try {
      if (_uploadImageToDrive && _imageBytes != null) {
        final dateTag = DateFormat('yyyy-MM-dd').format(DateTime.now());
        passbookDriveUrl = await _gdriveService.uploadImage(
          fileName: 'Passbook_${dateTag}_${DateTime.now().millisecondsSinceEpoch}.png',
          bytes: _imageBytes!,
          mimeType: 'image/png',
        );
      }

      // 選択された関連付け候補 ID のみリアルタイム読み取りで最新化する
      final selectedIds = _rows
          .where((r) => !r.skipAsDuplicate)
          .expand((r) => r.selectedOrderIds)
          .toSet();
      final latestSelectedMap = <String, OrderRecord>{};
      if (selectedIds.isNotEmpty) {
        final latestRecords =
            await _firestoreService.refreshOrdersByIds(selectedIds);
        for (final rec in latestRecords) {
          latestSelectedMap[rec.id] = rec;
        }
      }

      final allOrdersById = {for (final o in _allOrders) o.id: o};

      for (final row in _rows) {
        if (row.skipAsDuplicate) {
          skippedCount++;
          continue;
        }

        final targetOrderIds = row.selectedOrderIds;
        if (targetOrderIds.isNotEmpty) {
          final orderMatches = targetOrderIds
              .map((id) => latestSelectedMap[id] ?? allOrdersById[id])
              .whereType<OrderRecord>()
              .toList();
          if (orderMatches.isNotEmpty) {
            for (final order in orderMatches) {
              await _firestoreService.savePassbookMatch(
                order: order,
                depositDate: row.entry.date,
                amount: row.entry.amount,
                description: row.entry.description,
                reason: row.matchReason.isNotEmpty
                    ? row.matchReason
                    : (row.isManualLink ? '手動で連携' : 'AI により自動照合'),
                isManual: row.isManualLink,
                passbookImageUrl: passbookDriveUrl,
              );
              matchedCount++;
            }
            continue;
          }
        }

        await _firestoreService.savePassbookUnmatched(
          depositDate: row.entry.date,
          amount: row.entry.amount,
          description: row.entry.description,
          type: row.entry.type,
          reason: row.hasAnyDuplicate
              ? '重複候補（別取引として登録）・対応する注文未選択'
              : '対応する注文が未選択のため未対応として保存',
          passbookImageUrl: passbookDriveUrl,
        );
        unmatchedCount++;
      }

      await _loadReferenceData();

      if (!mounted) return;
      setState(() {
        _isSaving = false;
        _rows = [];
        _selectedImage = null;
        _imageBytes = null;
      });

      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('通帳データの処理が完了しました'),
          content: Text(
            '・1対1で入金確定 (payment/matched): $matchedCount 件\n'
            '・未対応として記録 (payment/unmatched): $unmatchedCount 件\n'
            '・重複のためスキップ: $skippedCount 件'
            '${passbookDriveUrl != null ? "\n\n通帳画像も Google Drive に保存しました。" : ""}',
          ),
          actions: [
            ElevatedButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('OK'),
            ),
          ],
        ),
      );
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

  /// 通帳データ読み取り・照合画面のウィジェットツリーを構築する。
  ///
  /// - [context]: ビルドコンテキスト。
  /// 戻り値: 画面全体を表す [Widget]。
  @override
  Widget build(BuildContext context) {
    final busy = _isAnalyzing || _isSaving;

    return Scaffold(
      backgroundColor: Colors.grey[100],
      appBar: AppBar(
        title: const Text(
          '通帳データ読み取り・照合',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        backgroundColor: Theme.of(context).colorScheme.inversePrimary,
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildImageCard(busy),
            const SizedBox(height: 16),
            _buildEntriesSection(busy),
            if (_rows.isNotEmpty) ...[
              const SizedBox(height: 16),
              CheckboxListTile(
                value: _uploadImageToDrive,
                onChanged: busy
                    ? null
                    : (val) => setState(() => _uploadImageToDrive = val ?? true),
                title: const Text('通帳の撮影画像も Google Drive に保存する'),
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
              ),
              const SizedBox(height: 8),
              ElevatedButton.icon(
                onPressed: busy ? null : _commitAll,
                icon: _isSaving
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(Icons.check_circle_outline),
                label: Text(
                  _isSaving ? 'Firestore へ反映中...' : '確認した内容で確定・反映する',
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.teal,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 16),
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
    );
  }

  /// 通帳画像の選択・プレビュー・AI 解析ボタンを含むカードを構築する。
  ///
  /// - [busy]: 解析または保存処理の実行中かどうか。
  /// 戻り値: 画像選択カードの [Widget]。
  Widget _buildImageCard(bool busy) {
    return Card(
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              '1. 通帳の写真・スクリーンショットを選択',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 12),
            if (_imageBytes != null) ...[
              ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: Container(
                  color: Colors.grey[200],
                  constraints: const BoxConstraints(maxHeight: 260),
                  child: Image.memory(_imageBytes!, fit: BoxFit.contain),
                ),
              ),
              const SizedBox(height: 10),
            ],
            Wrap(
              spacing: 10,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed:
                      busy ? null : () => _pickImage(ImageSource.gallery),
                  icon: const Icon(Icons.photo_library),
                  label: const Text('ギャラリーから選択'),
                ),
                OutlinedButton.icon(
                  onPressed: busy ? null : () => _pickImage(ImageSource.camera),
                  icon: const Icon(Icons.camera_alt),
                  label: const Text('カメラで撮影'),
                ),
                if (_selectedImage != null)
                  ElevatedButton.icon(
                    onPressed: busy ? null : _analyzePassbook,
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
                    label: Text(_isAnalyzing ? 'AI で解析中...' : 'AI で通帳を読み取る'),
                    style: ElevatedButton.styleFrom(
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

  /// 読み取った通帳明細の一覧および手動追加ボタンを含むセクションを構築する。
  ///
  /// - [busy]: 解析または保存処理の実行中かどうか。
  /// 戻り値: 明細一覧カードの [Widget]。
  Widget _buildEntriesSection(bool busy) {
    return Card(
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Expanded(
                  child: Text(
                    '2. 読み取り明細・重複判断・1対1連携',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                  ),
                ),
                TextButton.icon(
                  onPressed: busy ? null : () => _editOrAddEntry(),
                  icon: const Icon(Icons.add, size: 18),
                  label: const Text('手動追加'),
                ),
              ],
            ),
            const Divider(),
            if (_rows.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12.0),
                child: Text(
                  '通帳画像を読み取るか、「手動追加」から明細を追加してください。',
                  style: TextStyle(color: Colors.grey[600]),
                ),
              )
            else
              ...List.generate(_rows.length, (index) {
                return _buildRowCard(index, busy);
              }),
          ],
        ),
      ),
    );
  }

  /// 通帳明細 1 行分の詳細・重複判断・連携先選択カードを構築する。
  ///
  /// - [index]: 表示対象の明細行インデックス。
  /// - [busy]: 解析または保存処理の実行中かどうか。
  /// 戻り値: 明細行カードの [Widget]。
  Widget _buildRowCard(int index, bool busy) {
    final row = _rows[index];
    final linkedRecords = _allOrders
        .where((o) => row.selectedOrderIds.contains(o.id))
        .toList();
    final hasLinked = linkedRecords.isNotEmpty;

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: row.skipAsDuplicate
              ? Colors.grey.shade400
              : (row.hasAnyDuplicate
                  ? Colors.orange.shade400
                  : (hasLinked
                      ? Colors.teal.shade400
                      : Colors.grey.shade300)),
          width: row.hasAnyDuplicate || hasLinked ? 1.5 : 1,
        ),
        color: row.skipAsDuplicate ? Colors.grey.shade100 : Colors.white,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Chip(
                label: Text(
                  row.entry.type == 'withdrawal' ? '出金' : '入金',
                  style: const TextStyle(fontSize: 11),
                ),
                backgroundColor: row.entry.type == 'withdrawal'
                    ? Colors.red.shade50
                    : Colors.green.shade50,
                visualDensity: VisualDensity.compact,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '${row.entry.date}   ¥${_yenFormat.format(row.entry.amount)}',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    decoration: row.skipAsDuplicate
                        ? TextDecoration.lineThrough
                        : null,
                  ),
                ),
              ),
              IconButton(
                onPressed: busy ? null : () => _editOrAddEntry(editIndex: index),
                icon: const Icon(Icons.edit, size: 18),
                tooltip: '明細を編集',
              ),
              IconButton(
                onPressed: busy
                    ? null
                    : () {
                        setState(() => _rows.removeAt(index));
                        _refreshDuplicateFlags();
                      },
                icon: const Icon(Icons.delete_outline, size: 18, color: Colors.red),
                tooltip: '行を削除',
              ),
            ],
          ),
          if (row.entry.description.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(
                '摘要: ${row.entry.description}',
                style: TextStyle(color: Colors.grey[800]),
              ),
            ),

          // 重複がある場合の判断UI
          if (row.hasAnyDuplicate) ...[
            Container(
              padding: const EdgeInsets.all(10),
              margin: const EdgeInsets.symmetric(vertical: 6),
              decoration: BoxDecoration(
                color: Colors.orange.shade50,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: Colors.orange.shade300),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.warning_amber_rounded,
                          size: 18, color: Colors.orange.shade900),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          row.dbDuplicates.isNotEmpty
                              ? '重複候補あり（既存DBに同日・同額の記録が ${row.dbDuplicates.length} 件あります）'
                              : '画像内重複あり（同じ通帳画像に同日・同額の行が複数あります）',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: Colors.orange.shade900,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (row.dbDuplicates.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        '既存: ${row.dbDuplicates.map((d) => "${d['source']} (${d['institution']})").join(", ")}',
                        style: const TextStyle(fontSize: 11),
                      ),
                    ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    children: [
                      ChoiceChip(
                        label: const Text('重複のためスキップ'),
                        selected: row.skipAsDuplicate,
                        onSelected: busy
                            ? null
                            : (_) => setState(() {
                                  row.skipAsDuplicate = true;
                                  row.selectedOrderIds = [];
                                }),
                      ),
                      ChoiceChip(
                        label: const Text('別取引として処理する'),
                        selected: !row.skipAsDuplicate,
                        onSelected: busy
                            ? null
                            : (_) =>
                                setState(() => row.skipAsDuplicate = false),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],

          // 連携UI（スキップしない場合：AIは1対1、手動は複数可）
          if (!row.skipAsDuplicate) ...[
            const Divider(),
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        hasLinked
                            ? '連携先 (${linkedRecords.length}件): ${linkedRecords.map((r) => r.capsule.objectName.isNotEmpty ? r.capsule.objectName : r.id).join(" / ")}'
                            : '連携先: 未照合（payment/unmatched に保存）',
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          color: hasLinked
                              ? Colors.teal.shade800
                              : Colors.grey[700],
                        ),
                      ),
                      if (hasLinked && row.matchReason.isNotEmpty)
                        Text(
                          row.matchReason,
                          style: const TextStyle(fontSize: 12),
                        ),
                    ],
                  ),
                ),
                OutlinedButton.icon(
                  onPressed: busy ? null : () => _selectOrderManually(index),
                  icon: const Icon(Icons.link, size: 16),
                  label: Text(hasLinked ? '連携を変更' : '手動で連携'),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
