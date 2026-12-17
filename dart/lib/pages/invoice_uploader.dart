import 'dart:convert';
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
import '../utils/billing_utils.dart';

class InvoiceUploaderPage extends StatefulWidget {
  final String? initialOrderId;
  final String? editOrderId;
  final String? initialDate;
  final String? initialStateName;
  final String? initialCategory;

  /// 請求書・領収書アップロード画面を生成する。
  ///
  /// - [key]: ウィジェットキー。
  /// - [initialOrderId]: 初期選択する連携先トラック予約 ID。
  /// - [editOrderId]: 編集対象の既存請求書・領収書オーダー ID。
  /// - [initialDate]: 請求日の初期値文字列。
  /// - [initialStateName]: ステータスの初期値名。
  /// - [initialCategory]: 請求・領収書区分の初期値（`'rentacar'` または `'related'`）。
  const InvoiceUploaderPage({
    super.key,
    this.initialOrderId,
    this.editOrderId,
    this.initialDate,
    this.initialStateName,
    this.initialCategory,
  });

  /// このウィジェットの状態オブジェクトを生成する。
  ///
  /// 戻り値: [_InvoiceUploaderPageState] のインスタンス。
  @override
  State<InvoiceUploaderPage> createState() => _InvoiceUploaderPageState();
}

class _InvoiceUploaderPageState extends State<InvoiceUploaderPage> {
  final _formKey = GlobalKey<FormState>();
  final ImagePicker _picker = ImagePicker();
  final AiService _aiService = AiService();
  final FirestoreService _firestoreService = FirestoreService();
  final WatermarkService _watermarkService = WatermarkService();
  final GDriveService _gdriveService = GDriveService();

  final TextEditingController _dateController = TextEditingController();
  final TextEditingController _amountController = TextEditingController();
  final TextEditingController _companyController = TextEditingController();
  final TextEditingController _objectNameController = TextEditingController();
  final TextEditingController _invoiceNumberController =
      TextEditingController();
  final TextEditingController _clientNameController = TextEditingController();
  final TextEditingController _reserverController = TextEditingController();

  XFile? _selectedImage;
  Uint8List? _imageBytes;
  bool _isExtracting = false;
  bool _isSaving = false;
  bool _isLoadingOrders = true;
  bool _showAllTruckOrders = false;
  bool _showLowAmountWarning = false;

  model.State _selectedState = model.State.unpaid;
  String _invoiceCategory = 'related';
  String? _editingOrderId;
  String _previousParentOrderId = '';
  String? _existingImageBase64;
  String? _existingImageUrl;
  String _existingInvoiceImgPath = '';
  List<OrderRecord> _allTruckOrders = [];
  List<TruckOrderCandidate> _candidates = [];
  String? _selectedTruckOrderId;

  /// 初期パラメータをフォームへ反映し、トラック予約一覧の読み込みを開始する。
  @override
  void initState() {
    super.initState();
    final parsedInitial =
        FirestoreService.parseFlexibleDate(widget.initialDate);
    _dateController.text = parsedInitial != null
        ? DateFormat('yyyy-MM-dd').format(parsedInitial)
        : DateFormat('yyyy-MM-dd').format(DateTime.now());
    _dateController.addListener(_recalculateCandidates);
    final requestedState = _parseState(widget.initialStateName);
    if (requestedState != null) {
      _selectedState = requestedState;
    }
    if (widget.initialCategory?.trim().toLowerCase() == 'rentacar') {
      _invoiceCategory = 'rentacar';
    }
    _editingOrderId = widget.editOrderId?.trim().isNotEmpty == true
        ? widget.editOrderId!.trim()
        : null;
    _selectedTruckOrderId = widget.initialOrderId;
    _loadTruckOrders();
  }

  /// ステータス名文字列に対応する [model.State] を返す。
  ///
  /// - [name]: パース対象のステータス名。
  /// 戻り値: 一致する [model.State]。該当しない場合や空の場合は `null`。
  model.State? _parseState(String? name) {
    if (name == null || name.isEmpty) return null;
    for (final s in model.State.values) {
      if (s.name == name) return s;
    }
    return null;
  }

  /// 各種テキストコントローラとリスナーを破棄する。
  @override
  void dispose() {
    _dateController.removeListener(_recalculateCandidates);
    _dateController.dispose();
    _amountController.dispose();
    _companyController.dispose();
    _objectNameController.dispose();
    _invoiceNumberController.dispose();
    _clientNameController.dispose();
    _reserverController.dispose();
    super.dispose();
  }

  /// トラック予約一覧および編集対象の既存レコードを Firestore から読み込む。
  Future<void> _loadTruckOrders() async {
    setState(() => _isLoadingOrders = true);
    final orders = await _firestoreService.getTruckOrders();
    if (!mounted) return;
    setState(() {
      _allTruckOrders = orders;
      _isLoadingOrders = false;
    });
    if (_editingOrderId != null) {
      final record =
          await _firestoreService.getOrderRecordById(_editingOrderId!);
      if (record != null && mounted) {
        _applyExistingRecord(
          record,
          overrideState: _parseState(widget.initialStateName),
        );
      }
    }
    _recalculateCandidates();
  }

  /// 既存の請求書・領収書レコードの内容を各フォーム項目と状態へ反映する。
  ///
  /// - [record]: 反映元の既存オーダーレコード。
  /// - [overrideState]: 初期パラメータ等で上書き指定されたステータス。
  void _applyExistingRecord(
    OrderRecord record, {
    model.State? overrideState,
  }) {
    final c = record.capsule;
    final raw = record.raw;
    final receiptDate = raw['receiptDate']?.toString().trim() ?? '';
    final invoiceDate = raw['invoiceDate']?.toString().trim() ?? '';
    final effectiveDate = receiptDate.isNotEmpty
        ? receiptDate
        : (invoiceDate.isNotEmpty ? invoiceDate : c.date);
    final issuer = (raw['receiptIssuer']?.toString().trim() ?? '').isNotEmpty
        ? raw['receiptIssuer'].toString().trim()
        : (raw['myCompany']?.toString().trim() ?? '');
    final rawAmount =
        raw['receiptAmount'] ?? raw['totalAmount'] ?? c.price;
    final parsedAmount = int.tryParse(
      rawAmount.toString().replaceAll(RegExp(r'[^0-9]'), ''),
    );
    final parentId = c.parentOrderId.isNotEmpty
        ? c.parentOrderId
        : (raw['relatedOrderId']?.toString().trim() ?? '');

    setState(() {
      if (effectiveDate.isNotEmpty) {
        _dateController.text = effectiveDate;
      }
      if (parsedAmount != null && parsedAmount > 0) {
        _amountController.text = parsedAmount.toString();
      }
      _companyController.text = issuer;
      _objectNameController.text = c.objectName;
      _invoiceNumberController.text = raw['invoiceNumber']?.toString() ?? '';
      _clientNameController.text = raw['clientName']?.toString() ?? '';
      _reserverController.text = c.reserver;
      _selectedState = overrideState ??
          (c.state == model.State.unknown ? model.State.unpaid : c.state);
      _invoiceCategory = isRentacarInvoice(record) ? 'rentacar' : 'related';
      _previousParentOrderId = parentId;
      if (_selectedTruckOrderId == null || _selectedTruckOrderId!.isEmpty) {
        _selectedTruckOrderId = parentId.isNotEmpty ? parentId : null;
      }
      final base64Str = (raw['receiptImageBase64']?.toString().trim() ?? '').isNotEmpty
          ? raw['receiptImageBase64'].toString().trim()
          : (raw['invoiceImageBase64']?.toString().trim() ?? '');
      _existingImageBase64 = base64Str.isNotEmpty ? base64Str : null;
      final urlStr = (raw['receiptUrl']?.toString().trim() ?? '').isNotEmpty
          ? raw['receiptUrl'].toString().trim()
          : (raw['imageUrl']?.toString().trim() ?? '');
      _existingImageUrl = urlStr.isNotEmpty ? urlStr : null;
      _existingInvoiceImgPath = raw['invoiceImgPath']?.toString().trim() ?? '';
    });
  }

  /// 入力中の請求日をもとに連携候補となるトラック予約を再計算する。
  void _recalculateCandidates() {
    final parsedDate = FirestoreService.parseFlexibleDate(_dateController.text);
    if (parsedDate == null) {
      setState(() => _candidates = []);
      return;
    }
    final candidates =
        _firestoreService.findCandidateTruckOrders(parsedDate, _allTruckOrders);
    setState(() {
      _candidates = candidates;
    });
  }

  /// 指定された取得元から請求書・領収書の画像を選択し、バイト列を読み込む。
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

  /// 選択中の画像とプレビュー用バイト列をクリアする。
  void _clearImage() {
    setState(() {
      _selectedImage = null;
      _imageBytes = null;
    });
  }

  /// 選択中の画像から AI で請求書情報を抽出し、フォーム項目と連携候補を更新する。
  Future<void> _extractWithAi() async {
    if (_selectedImage == null) return;

    setState(() {
      _isExtracting = true;
      _showLowAmountWarning = false;
    });

    final extracted = await _aiService.extractInvoiceData(_selectedImage!);
    if (!mounted) return;

    setState(() => _isExtracting = false);

    if (extracted == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            _aiService.lastError ?? 'AI での読み取りに失敗しました。手動で入力してください。',
          ),
          backgroundColor: Colors.orange.shade800,
        ),
      );
      return;
    }

    setState(() {
      if (extracted.invoiceDate.isNotEmpty) {
        _dateController.text = extracted.invoiceDate;
      }
      if (extracted.totalAmount > 0) {
        _amountController.text = extracted.totalAmount.toString();
      }
      if (extracted.myCompany.isNotEmpty) {
        _companyController.text = extracted.myCompany;
        if (extracted.myCompany.contains('ニッポンレンタカー') ||
            extracted.myCompany.contains('レンタカー')) {
          _invoiceCategory = 'rentacar';
        }
        if (_objectNameController.text.trim().isEmpty) {
          _objectNameController.text = '${extracted.myCompany} 請求書';
        }
      }
      if (extracted.invoiceNumber.isNotEmpty) {
        _invoiceNumberController.text = extracted.invoiceNumber;
      }
      if (extracted.clientName.isNotEmpty) {
        _clientNameController.text = extracted.clientName;
      }
      _showLowAmountWarning = extracted.isExtractionInvalid;
    });

    _recalculateCandidates();

    // 未選択かつ ±3 日以内の有力候補があれば自動選択する
    if ((_selectedTruckOrderId == null || _selectedTruckOrderId!.isEmpty) &&
        _candidates.isNotEmpty &&
        _candidates.first.dayDiff <= 3) {
      setState(() {
        _selectedTruckOrderId = _candidates.first.record.id;
      });
    }

    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('AI で請求書情報を読み取りました。内容と連携先を確認してください。'),
        backgroundColor: Colors.green,
      ),
    );
  }

  /// 日付ピッカーを表示し、選択された請求日をフォームに設定する。
  Future<void> _selectDate() async {
    final initial = FirestoreService.parseFlexibleDate(_dateController.text) ??
        DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(2020),
      lastDate: DateTime(2035),
    );
    if (picked != null) {
      _dateController.text = DateFormat('yyyy-MM-dd').format(picked);
    }
  }

  /// 入力内容を検証し、ウォーターマーク付き画像のアップロードと Firestore への保存・連携を行う。
  Future<void> _saveInvoice() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;

    setState(() => _isSaving = true);

    try {
      final dateStr = _dateController.text.trim();
      final amount = int.tryParse(
            _amountController.text.replaceAll(RegExp(r'[^0-9]'), ''),
          ) ??
          0;
      final company = _companyController.text.trim();
      final parentId = (_selectedTruckOrderId ?? '').trim();

      String linkedName = '';
      if (parentId.isNotEmpty) {
        final matched =
            _allTruckOrders.where((o) => o.id == parentId).toList();
        linkedName = matched.isNotEmpty ? matched.first.capsule.objectName : '';
      }

      final isPaid = _selectedState == model.State.paid;
      final kindLabel = isPaid ? '領収書' : '請求書';

      String objectName = _objectNameController.text.trim();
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

      if (_imageBytes != null) {
        final reserver = _reserverController.text.trim();
        final watermarkLines = <String>[
          '種別: $kindLabel',
          '案件: $objectName',
          if (company.isNotEmpty) '発行: $company',
          '日付: $dateStr  金額: ¥${NumberFormat('#,###').format(amount)}',
          if (reserver.isNotEmpty) '担当: $reserver',
          if (linkedName.isNotEmpty) '連携予約: $linkedName',
        ];

        Uint8List processedBytes = _imageBytes!;
        try {
          processedBytes = await _watermarkService.addWatermark(
            imageBytes: _imageBytes!,
            lines: watermarkLines,
          );
        } catch (e) {
          debugPrint('Watermark failed, using original image: $e');
        }

        final safeName = objectName
            .replaceAll(RegExp(r'[\\/:*?"<>|\s]+'), '_')
            .replaceAll(RegExp(r'^_+|_+$'), '');
        final prefix = isPaid ? 'Receipt' : 'Invoice';
        final uploadName =
            '${prefix}_${dateStr}_${safeName.isNotEmpty ? safeName : 'upload'}.png';

        driveUrl = await _gdriveService.uploadImage(
          fileName: uploadName,
          bytes: processedBytes,
          mimeType: 'image/png',
        );
        if (driveUrl == null) {
          driveWarning = _gdriveService.lastError ?? 'Google Drive への保存に失敗しました';
        }
      }

      final effectiveDriveUrl = driveUrl ?? _existingImageUrl;

      final invoice = model.InvoiceCapsule(
        clientName: _clientNameController.text.trim(),
        myCompany: company,
        invoiceDate: dateStr,
        totalAmount: amount,
        invoiceNumber: _invoiceNumberController.text.trim(),
        invoiceImgPath:
            driveUrl ?? (_selectedImage?.name ?? _existingInvoiceImgPath),
        relatedOrderId: parentId,
      );

      final order = model.OrderCapsule(
        state: _selectedState,
        percentage: '${(_selectedState.index / (model.State.values.length - 1) * 100).toInt()}%',
        date: dateStr,
        price: amount.toString(),
        objectName: objectName,
        lastUpdated: DateTime.now(),
        reserver: _reserverController.text.trim(),
        parentOrderId: parentId,
        capsuleType: 'invoice',
      );

      final savedId = await _firestoreService.saveInvoiceAndLinkToOrder(
        existingOrderId: _editingOrderId,
        invoice: invoice,
        order: order,
        parentOrderId: parentId,
        previousParentOrderId: _previousParentOrderId,
        imageUrl: effectiveDriveUrl,
        invoiceCategory: _invoiceCategory,
      );

      if (!mounted) return;
      setState(() => _isSaving = false);

      final String statusMsg;
      if (driveUrl != null) {
        statusMsg = 'ウォーターマーク付き画像を Google Drive に保存しました。';
      } else if (driveWarning != null) {
        statusMsg = 'Firestore に保存しました（Google Drive 保存失敗: $driveWarning）';
      } else {
        statusMsg = _editingOrderId != null
            ? '$kindLabelカプセルを更新しました。'
            : '$kindLabelカプセルを保存しました。';
      }

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(statusMsg),
          backgroundColor: driveWarning != null ? Colors.orange.shade800 : Colors.green,
        ),
      );

      if ((widget.initialOrderId != null || _editingOrderId != null) &&
          Navigator.of(context).canPop()) {
        Navigator.of(context).pop(savedId);
      } else {
        context.pushReplacement('/order/$savedId');
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _isSaving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('保存に失敗しました: $e'),
          backgroundColor: Colors.red,
        ),
      );
    }
  }

  /// 金額文字列を日本円のカンマ区切り表記へ整形する。
  ///
  /// - [rawPrice]: 整形対象の金額文字列。
  /// 戻り値: `¥1,000` 形式の文字列。数値に変換できない場合は元の文字列または `'-'`。
  String _formatYen(String rawPrice) {
    final cleaned = rawPrice.replaceAll(RegExp(r'[^0-9\-]'), '');
    final numVal = int.tryParse(cleaned);
    if (numVal != null) {
      return '¥${NumberFormat('#,###').format(numVal)}';
    }
    return rawPrice.isNotEmpty ? rawPrice : '-';
  }

  /// 請求書・領収書アップロード画面のウィジェットツリーを構築する。
  ///
  /// - [context]: ビルドコンテキスト。
  /// 戻り値: 画面全体を表す [Widget]。
  @override
  Widget build(BuildContext context) {
    final busy = _isExtracting || _isSaving;

    return Scaffold(
      backgroundColor: Colors.grey[100],
      appBar: AppBar(
        title: Text(
          _editingOrderId != null ? '領収書・請求書を編集' : '領収書・請求書アップロード',
          style: const TextStyle(fontWeight: FontWeight.bold),
        ),
        backgroundColor: Theme.of(context).colorScheme.inversePrimary,
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16.0),
        child: Form(
          key: _formKey,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_editingOrderId == null) ...[
                Card(
                  elevation: 0,
                  color: Colors.orange.shade50,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                    side: BorderSide(color: Colors.orange.shade200),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(12.0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Icon(
                              Icons.content_cut_rounded,
                              color: Colors.orange.shade800,
                              size: 20,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                '給油などの利用履歴に複数件が写っていますか？',
                                style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 13.5,
                                  color: Colors.orange.shade900,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(
                          '1枚の利用履歴スクショから個別の領収書に自動分割して登録できます。',
                          style: TextStyle(
                            fontSize: 12.5,
                            color: Colors.grey[800],
                          ),
                        ),
                        const SizedBox(height: 8),
                        Align(
                          alignment: Alignment.centerRight,
                          child: OutlinedButton.icon(
                            onPressed: busy
                                ? null
                                : () {
                                    final params = <String, String>{};
                                    final oid =
                                        (_selectedTruckOrderId ?? '').trim();
                                    if (oid.isNotEmpty) {
                                      params['orderId'] = oid;
                                    }
                                    final d = _dateController.text.trim();
                                    if (d.isNotEmpty) {
                                      params['date'] = d;
                                    }
                                    final uri = Uri(
                                      path: '/usage-history-upload',
                                      queryParameters:
                                          params.isEmpty ? null : params,
                                    );
                                    context.pushReplacement(uri.toString());
                                  },
                            icon: const Icon(Icons.content_cut_rounded, size: 17),
                            label: const Text('利用履歴を分割して領収書登録'),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 12),
              ],
              _buildImageSection(busy),
              const SizedBox(height: 16),
              _buildFormSection(busy),
              const SizedBox(height: 16),
              _buildTruckLinkSection(busy),
              const SizedBox(height: 24),
              ElevatedButton.icon(
                onPressed: busy ? null : _saveInvoice,
                icon: _isSaving
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(Icons.cloud_upload),
                label: Text(
                  _isSaving
                      ? '保存・連携中...'
                      : (_editingOrderId != null
                          ? '領収書・請求書を更新する'
                          : '領収書・請求書Capsuleを保存・連携する'),
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Theme.of(context).colorScheme.primary,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              ),
              const SizedBox(height: 32),
            ],
          ),
        ),
      ),
    );
  }

  /// 画像選択・プレビュー・AI 読み取り操作のセクションを構築する。
  ///
  /// - [busy]: AI 抽出または保存処理の実行中かどうか。
  /// 戻り値: 画像選択カードの [Widget]。
  Widget _buildImageSection(bool busy) {
    return Card(
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              '1. スクリーンショット・写真を選択',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 12),
            if (_imageBytes != null) ...[
              ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: Container(
                  color: Colors.grey[200],
                  constraints: const BoxConstraints(maxHeight: 280),
                  child: Image.memory(
                    _imageBytes!,
                    fit: BoxFit.contain,
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '${_selectedImage?.name ?? '画像'} (${(_imageBytes!.lengthInBytes / 1024).toStringAsFixed(1)} KB)',
                      style: TextStyle(color: Colors.grey[700], fontSize: 12),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  TextButton.icon(
                    onPressed: busy ? null : _clearImage,
                    icon: const Icon(Icons.close, size: 18),
                    label: const Text('クリア'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
            ] else if (_existingImageBase64 != null) ...[
              ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: Container(
                  color: Colors.grey[200],
                  constraints: const BoxConstraints(maxHeight: 240),
                  child: Image.memory(
                    base64Decode(_existingImageBase64!),
                    fit: BoxFit.contain,
                  ),
                ),
              ),
              const SizedBox(height: 6),
              Text(
                '登録済みの画像（新しい画像を選択すると差し替わります）',
                style: TextStyle(color: Colors.grey[700], fontSize: 12),
              ),
              const SizedBox(height: 8),
            ] else
              Container(
                height: 140,
                decoration: BoxDecoration(
                  color: Colors.grey[100],
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.grey.shade300),
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(Icons.receipt_long, size: 48, color: Colors.grey[500]),
                    const SizedBox(height: 8),
                    Text(
                      '請求書や領収書の画像を選択してください',
                      style: TextStyle(color: Colors.grey[600]),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 12,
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
              ],
            ),
            if (_selectedImage != null) ...[
              const SizedBox(height: 12),
              ElevatedButton.icon(
                onPressed: busy ? null : _extractWithAi,
                icon: _isExtracting
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(Icons.auto_awesome),
                label: Text(_isExtracting ? 'AI で読み取り中...' : 'AI で請求書を読み取る'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.teal,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
              ),
            ],
            if (_showLowAmountWarning) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Colors.amber.shade50,
                  border: Border.all(color: Colors.amber.shade400),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  children: [
                    Icon(Icons.info_outline, color: Colors.amber.shade900),
                    const SizedBox(width: 8),
                    const Expanded(
                      child: Text(
                        '金額が1万円未満です。少額レシートの場合はそのまま保存できます。誤認識があれば修正してください。',
                        style: TextStyle(fontSize: 13),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// 請求書データの確認・編集フォームセクションを構築する。
  ///
  /// - [busy]: AI 抽出または保存処理の実行中かどうか。
  /// 戻り値: フォーム入力カードの [Widget]。
  Widget _buildFormSection(bool busy) {
    return Card(
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              '2. 請求書データの確認・編集',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _dateController,
              enabled: !busy,
              decoration: InputDecoration(
                labelText: '請求日 (YYYY-MM-DD)',
                border: const OutlineInputBorder(),
                suffixIcon: IconButton(
                  icon: const Icon(Icons.calendar_today),
                  onPressed: busy ? null : _selectDate,
                ),
              ),
              validator: (value) {
                if (value == null || value.trim().isEmpty) {
                  return '請求日を入力してください';
                }
                if (FirestoreService.parseFlexibleDate(value) == null) {
                  return 'YYYY-MM-DD 形式で入力してください';
                }
                return null;
              },
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _amountController,
              enabled: !busy,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: '合計金額（円）',
                prefixText: '¥ ',
                border: OutlineInputBorder(),
              ),
              validator: (value) {
                if (value == null || value.trim().isEmpty) {
                  return '金額を入力してください';
                }
                final parsed = int.tryParse(
                  value.replaceAll(RegExp(r'[^0-9]'), ''),
                );
                if (parsed == null) {
                  return '有効な数値を入力してください';
                }
                return null;
              },
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _companyController,
              enabled: !busy,
              decoration: const InputDecoration(
                labelText: '発行会社 / 店舗名',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _objectNameController,
              enabled: !busy,
              decoration: const InputDecoration(
                labelText: '件名 / 内容（未入力時は自動補完）',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextFormField(
                    controller: _invoiceNumberController,
                    enabled: !busy,
                    decoration: const InputDecoration(
                      labelText: '請求書番号（任意）',
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextFormField(
                    controller: _clientNameController,
                    enabled: !busy,
                    decoration: const InputDecoration(
                      labelText: '宛先（任意）',
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextFormField(
                    controller: _reserverController,
                    enabled: !busy,
                    decoration: const InputDecoration(
                      labelText: '担当者（任意）',
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: DropdownButtonFormField<model.State>(
                    initialValue: _selectedState,
                    decoration: const InputDecoration(
                      labelText: 'ステータス',
                      border: OutlineInputBorder(),
                    ),
                    items: model.State.values
                        .where((s) => s != model.State.unknown)
                        .map(
                          (s) => DropdownMenuItem<model.State>(
                            value: s,
                            child: Text(model.StateJp[s] ?? s.name),
                          ),
                        )
                        .toList(),
                    onChanged: busy
                        ? null
                        : (val) {
                            if (val != null) {
                              setState(() => _selectedState = val);
                            }
                          },
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            const Text(
              '請求・領収書の区分',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                ChoiceChip(
                  label: const Text('関連費用・その他（燃料・高速等）'),
                  selected: _invoiceCategory == 'related',
                  onSelected: busy
                      ? null
                      : (_) => setState(() => _invoiceCategory = 'related'),
                ),
                ChoiceChip(
                  label: const Text('レンタカー本体'),
                  selected: _invoiceCategory == 'rentacar',
                  onSelected: busy
                      ? null
                      : (_) => setState(() => _invoiceCategory = 'rentacar'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// 関連するトラック予約を選択して連携するセクションを構築する。
  ///
  /// - [busy]: AI 抽出または保存処理の実行中かどうか。
  /// 戻り値: トラック予約連携カードの [Widget]。
  Widget _buildTruckLinkSection(bool busy) {
    final candidateIds = _candidates.map((c) => c.record.id).toSet();
    final otherOrders = _allTruckOrders
        .where((o) => !candidateIds.contains(o.id))
        .toList();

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
                    '3. 関連するトラック予約と連携',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                  ),
                ),
                if (_isLoadingOrders)
                  const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                else
                  TextButton.icon(
                    onPressed: busy
                        ? null
                        : () async {
                            final dateParam = Uri.encodeComponent(
                                _dateController.text.trim());
                            final newId = await context
                                .push<String>('/truck-new?date=$dateParam');
                            if (newId != null &&
                                newId.isNotEmpty &&
                                mounted) {
                              await _loadTruckOrders();
                              if (!mounted) return;
                              setState(() {
                                _selectedTruckOrderId = newId;
                              });
                            }
                          },
                    icon: const Icon(Icons.add_circle_outline, size: 18),
                    label: const Text('予約を手動追加'),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              '請求日（${_dateController.text}）から±7日以内のトラック予約を優先表示しています。',
              style: TextStyle(color: Colors.grey[700], fontSize: 13),
            ),
            const SizedBox(height: 12),
            RadioListTile<String?>(
              value: null,
              groupValue: _selectedTruckOrderId,
              onChanged: busy
                  ? null
                  : (val) => setState(() => _selectedTruckOrderId = null),
              title: const Text('連携しない（単独で保存）'),
              contentPadding: EdgeInsets.zero,
              dense: true,
            ),
            if (_candidates.isEmpty && !_isLoadingOrders)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8.0),
                child: Text(
                  '日時に近いトラック予約の候補が見つかりませんでした。',
                  style: TextStyle(color: Colors.grey[600]),
                ),
              ),
            ..._candidates.map((candidate) {
              final record = candidate.record;
              final badgeLabel = candidate.isWithinRentalPeriod
                  ? '利用期間内'
                  : (candidate.dayDiff == 0 ? '日付一致' : '${candidate.dayDiff}日差');
              final badgeColor = candidate.dayDiff == 0
                  ? Colors.green.shade100
                  : Colors.blue.shade50;
              final badgeTextColor = candidate.dayDiff == 0
                  ? Colors.green.shade900
                  : Colors.blue.shade900;

              return _buildTruckOptionTile(
                record: record,
                busy: busy,
                badgeLabel: badgeLabel,
                badgeColor: badgeColor,
                badgeTextColor: badgeTextColor,
              );
            }),
            if (otherOrders.isNotEmpty) ...[
              TextButton.icon(
                onPressed: () => setState(
                  () => _showAllTruckOrders = !_showAllTruckOrders,
                ),
                icon: Icon(
                  _showAllTruckOrders
                      ? Icons.keyboard_arrow_up
                      : Icons.keyboard_arrow_down,
                ),
                label: Text(
                  _showAllTruckOrders
                      ? 'その他のトラック予約を閉じる'
                      : 'すべてのトラック予約から選ぶ（他 ${otherOrders.length} 件）',
                ),
              ),
              if (_showAllTruckOrders)
                ...otherOrders.map(
                  (record) => _buildTruckOptionTile(
                    record: record,
                    busy: busy,
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }

  /// 連携候補となるトラック予約の選択肢タイルを構築する。
  ///
  /// - [record]: 表示対象のトラック予約レコード。
  /// - [busy]: AI 抽出または保存処理の実行中かどうか。
  /// - [badgeLabel]: 日付差や利用期間内を示すバッジ文言。
  /// - [badgeColor]: バッジの背景色。
  /// - [badgeTextColor]: バッジの文字色。
  /// 戻り値: ラジオボタン付き選択肢タイルの [Widget]。
  Widget _buildTruckOptionTile({
    required OrderRecord record,
    required bool busy,
    String? badgeLabel,
    Color? badgeColor,
    Color? badgeTextColor,
  }) {
    final carType = record.raw['carType']?.toString() ?? '';
    final titleText = record.capsule.objectName.isNotEmpty
        ? record.capsule.objectName
        : '予約 ${record.id}';

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: _selectedTruckOrderId == record.id
              ? Theme.of(context).colorScheme.primary
              : Colors.grey.shade300,
          width: _selectedTruckOrderId == record.id ? 2 : 1,
        ),
        color: _selectedTruckOrderId == record.id
            ? Theme.of(context).colorScheme.primary.withValues(alpha: 0.05)
            : Colors.white,
      ),
      child: RadioListTile<String?>(
        value: record.id,
        groupValue: _selectedTruckOrderId,
        onChanged: busy
            ? null
            : (val) => setState(() => _selectedTruckOrderId = val),
        title: Row(
          children: [
            Expanded(
              child: Text(
                titleText,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
            if (badgeLabel != null)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: badgeColor,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  badgeLabel,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                    color: badgeTextColor,
                  ),
                ),
              ),
          ],
        ),
        subtitle: Text(
          '日付: ${record.capsule.date.isNotEmpty ? record.capsule.date : "-"}'
          '${carType.isNotEmpty ? " | 車種: $carType" : ""}'
          ' | 支払い金額: ${_formatYen(record.capsule.price)}',
          style: const TextStyle(fontSize: 12),
        ),
      ),
    );
  }
}
