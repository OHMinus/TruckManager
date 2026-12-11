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

class TruckOrderFormPage extends StatefulWidget {
  final String? initialOrderId;
  final String? initialDate;
  final String? initialObjectName;
  final String? initialStateName;

  const TruckOrderFormPage({
    super.key,
    this.initialOrderId,
    this.initialDate,
    this.initialObjectName,
    this.initialStateName,
  });

  @override
  State<TruckOrderFormPage> createState() => _TruckOrderFormPageState();
}

class _TruckOrderFormPageState extends State<TruckOrderFormPage> {
  static const int _maxInlineImageBytes = 350 * 1024;
  static const List<String> _presetCarTypes = [
    'アルミトラック 標準',
    'アルミトラック ロング',
    '2t アルミトラック 標準',
    '2t アルミトラック ロング',
    '平トラック',
    'バン',
  ];

  final _formKey = GlobalKey<FormState>();
  final ImagePicker _picker = ImagePicker();
  final AiService _aiService = AiService();
  final FirestoreService _firestoreService = FirestoreService();
  final WatermarkService _watermarkService = WatermarkService();
  final GDriveService _gdriveService = GDriveService();

  final TextEditingController _objectNameController = TextEditingController();
  final TextEditingController _dateController = TextEditingController();
  final TextEditingController _priceController = TextEditingController();
  final TextEditingController _reserverController = TextEditingController();
  final TextEditingController _carTypeController = TextEditingController();
  final TextEditingController _pickupLocationController =
      TextEditingController();
  final TextEditingController _departureDateController =
      TextEditingController();
  final TextEditingController _returnDateController = TextEditingController();
  final TextEditingController _receiptDateController = TextEditingController();
  final TextEditingController _receiptIssuerController =
      TextEditingController();

  model.State _selectedState = model.State.reserved;
  String? _editingOrderId;
  String? _existingRentacarInvoiceId;
  String? _existingImageBase64;
  String? _existingImageUrl;
  List<OrderRecord> _existingTruckOrders = [];
  bool _isLoadingExisting = false;

  XFile? _selectedImage;
  Uint8List? _imageBytes;
  bool _isExtracting = false;
  bool _isSaving = false;

  @override
  void initState() {
    super.initState();
    final parsedInitial =
        FirestoreService.parseFlexibleDate(widget.initialDate);
    final defaultDateStr = parsedInitial != null
        ? DateFormat('yyyy-MM-dd').format(parsedInitial)
        : DateFormat('yyyy-MM-dd').format(DateTime.now());

    _dateController.text = defaultDateStr;
    _receiptDateController.text = defaultDateStr;

    if (widget.initialObjectName != null &&
        widget.initialObjectName!.trim().isNotEmpty) {
      _objectNameController.text = widget.initialObjectName!.trim();
    }

    final requestedState = _parseState(widget.initialStateName);
    if (requestedState != null) {
      _selectedState = requestedState;
    }

    _editingOrderId = widget.initialOrderId?.trim().isNotEmpty == true
        ? widget.initialOrderId!.trim()
        : null;

    _loadInitialData();
  }

  model.State? _parseState(String? name) {
    if (name == null || name.isEmpty) return null;
    for (final s in model.State.values) {
      if (s.name == name) return s;
    }
    return null;
  }

  @override
  void dispose() {
    _objectNameController.dispose();
    _dateController.dispose();
    _priceController.dispose();
    _reserverController.dispose();
    _carTypeController.dispose();
    _pickupLocationController.dispose();
    _departureDateController.dispose();
    _returnDateController.dispose();
    _receiptDateController.dispose();
    _receiptIssuerController.dispose();
    super.dispose();
  }

  Future<void> _loadInitialData() async {
    setState(() => _isLoadingExisting = true);
    final orders = await _firestoreService.getTruckOrders();
    if (!mounted) return;

    setState(() {
      _existingTruckOrders = orders;
      _isLoadingExisting = false;
    });

    if (_editingOrderId != null) {
      final matched =
          orders.where((o) => o.id == _editingOrderId).toList();
      if (matched.isNotEmpty) {
        _applyOrderRecord(
          matched.first,
          overrideState: _parseState(widget.initialStateName),
        );
      } else {
        final record =
            await _firestoreService.getOrderRecordById(_editingOrderId!);
        if (record != null && mounted) {
          _applyOrderRecord(
            record,
            overrideState: _parseState(widget.initialStateName),
          );
        }
      }
    }
  }

  void _applyOrderRecord(OrderRecord record, {model.State? overrideState}) {
    final c = record.capsule;
    final raw = record.raw;
    setState(() {
      _editingOrderId = record.id;
      _existingRentacarInvoiceId =
          raw['rentacarInvoiceId']?.toString().trim().isNotEmpty == true
              ? raw['rentacarInvoiceId'].toString().trim()
              : null;
      _existingImageBase64 = null;
      _existingImageUrl = null;
      _objectNameController.text = c.objectName;
      if (c.date.isNotEmpty) _dateController.text = c.date;
      _priceController.text = (c.price == '不明') ? '' : c.price;
      _reserverController.text = c.reserver;
      _carTypeController.text = raw['carType']?.toString() ?? '';
      _pickupLocationController.text =
          raw['pickupLocation']?.toString() ?? '';
      _departureDateController.text =
          raw['departureDate']?.toString() ?? '';
      _returnDateController.text = raw['returnDate']?.toString() ?? '';

      final receiptDate = raw['receiptDate']?.toString() ?? '';
      if (receiptDate.isNotEmpty) {
        _receiptDateController.text = receiptDate;
      } else if (c.date.isNotEmpty) {
        _receiptDateController.text = c.date;
      }
      _receiptIssuerController.text =
          raw['receiptIssuer']?.toString() ?? '';

      final rawAmount = raw['receiptAmount'];
      if (rawAmount != null && _priceController.text.isEmpty) {
        _priceController.text = rawAmount.toString();
      }

      final legacyBase64 =
          (raw['receiptImageBase64']?.toString().trim() ?? '').isNotEmpty
              ? raw['receiptImageBase64'].toString().trim()
              : (raw['invoiceImageBase64']?.toString().trim() ?? '');
      if (legacyBase64.isNotEmpty) {
        _existingImageBase64 = legacyBase64;
      }
      final legacyUrl =
          (raw['receiptUrl']?.toString().trim() ?? '').isNotEmpty
              ? raw['receiptUrl'].toString().trim()
              : (raw['imageUrl']?.toString().trim() ?? '');
      if (legacyUrl.isNotEmpty) {
        _existingImageUrl = legacyUrl;
      }

      _selectedState = overrideState ??
          (c.state == model.State.unknown ? model.State.reserved : c.state);
    });

    _loadLinkedRentacarInvoice(record, overrideState: overrideState);
  }

  Future<void> _loadLinkedRentacarInvoice(
    OrderRecord record, {
    model.State? overrideState,
  }) async {
    try {
      final linked = await _firestoreService.getRelatedInvoicesForOrder(
        record.id,
        record.capsule.relatedInvoiceIds,
      );
      if (!mounted || _editingOrderId != record.id) return;

      final breakdown = calculateTruckCostBreakdown(record, linked);
      if (breakdown.rentacarInvoices.isEmpty) return;

      final rentacar = breakdown.rentacarInvoices.first;
      final invRaw = rentacar.raw;
      final invAmount = extractOrderAmount(rentacar);
      final invDate = (invRaw['receiptDate']?.toString().trim() ?? '').isNotEmpty
          ? invRaw['receiptDate'].toString().trim()
          : ((invRaw['invoiceDate']?.toString().trim() ?? '').isNotEmpty
              ? invRaw['invoiceDate'].toString().trim()
              : rentacar.capsule.date);
      final invIssuer =
          (invRaw['receiptIssuer']?.toString().trim() ?? '').isNotEmpty
              ? invRaw['receiptIssuer'].toString().trim()
              : (invRaw['myCompany']?.toString().trim() ?? '');
      final invBase64 =
          (invRaw['receiptImageBase64']?.toString().trim() ?? '').isNotEmpty
              ? invRaw['receiptImageBase64'].toString().trim()
              : (invRaw['invoiceImageBase64']?.toString().trim() ?? '');
      final invUrl = (invRaw['receiptUrl']?.toString().trim() ?? '').isNotEmpty
          ? invRaw['receiptUrl'].toString().trim()
          : (invRaw['imageUrl']?.toString().trim() ?? '');

      setState(() {
        _existingRentacarInvoiceId = rentacar.id;
        if (invAmount > 0) {
          _priceController.text = invAmount.toString();
        }
        if (invDate.isNotEmpty) {
          _receiptDateController.text = invDate;
        }
        if (invIssuer.isNotEmpty) {
          _receiptIssuerController.text = invIssuer;
        }
        if (invBase64.isNotEmpty) {
          _existingImageBase64 = invBase64;
        }
        if (invUrl.isNotEmpty) {
          _existingImageUrl = invUrl;
        }
        if (overrideState == null &&
            rentacar.capsule.state.index > _selectedState.index) {
          _selectedState = rentacar.capsule.state;
        }
      });
    } catch (e) {
      debugPrint('Failed to load linked rentacar invoice: $e');
    }
  }

  void _switchToNewMode() {
    setState(() {
      _editingOrderId = null;
      _existingRentacarInvoiceId = null;
      _existingImageBase64 = null;
      _existingImageUrl = null;
      _objectNameController.clear();
      _priceController.clear();
      _reserverController.clear();
      _carTypeController.clear();
      _pickupLocationController.clear();
      _departureDateController.clear();
      _returnDateController.clear();
      _receiptIssuerController.clear();
      _selectedState = _parseState(widget.initialStateName) ??
          model.State.reserved;
    });
  }

  Future<void> _pickDate(TextEditingController controller) async {
    final initial =
        FirestoreService.parseFlexibleDate(controller.text) ?? DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(2020),
      lastDate: DateTime(2035),
    );
    if (picked != null) {
      controller.text = DateFormat('yyyy-MM-dd').format(picked);
    }
  }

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

  void _clearImage() {
    setState(() {
      _selectedImage = null;
      _imageBytes = null;
    });
  }

  Future<void> _extractWithAi() async {
    if (_selectedImage == null) return;

    setState(() => _isExtracting = true);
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
        _receiptDateController.text = extracted.invoiceDate;
        if (_editingOrderId == null) {
          _dateController.text = extracted.invoiceDate;
        }
      }
      if (extracted.totalAmount > 0) {
        _priceController.text = extracted.totalAmount.toString();
      }
      if (extracted.myCompany.isNotEmpty) {
        _receiptIssuerController.text = extracted.myCompany;
        if (_objectNameController.text.trim().isEmpty) {
          _objectNameController.text = '${extracted.myCompany} トラック利用';
        }
      }
    });

    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('AI で画像から情報を読み取りました。内容を確認してください。'),
        backgroundColor: Colors.green,
      ),
    );
  }

  Future<void> _save() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;

    setState(() => _isSaving = true);

    try {
      final dateStr = _dateController.text.trim();
      final objectName = _objectNameController.text.trim();
      final priceRaw = _priceController.text.trim();
      final parsedAmount = int.tryParse(
        priceRaw.replaceAll(RegExp(r'[^0-9]'), ''),
      );
      final reserver = _reserverController.text.trim();
      final issuer = _receiptIssuerController.text.trim();
      final receiptDate = _receiptDateController.text.trim();

      String? imageBase64;
      String? driveUrl;
      String? driveWarning;
      bool imageSkippedForSize = false;

      if (_imageBytes != null) {
        final isPaid = _selectedState == model.State.paid;
        final kindLabel = isPaid ? 'トラック領収書' : 'トラック請求書';
        final amountLabel = parsedAmount != null
            ? '¥${NumberFormat('#,###').format(parsedAmount)}'
            : (priceRaw.isNotEmpty ? priceRaw : '-');

        final watermarkLines = <String>[
          '種別: $kindLabel',
          '案件: $objectName',
          if (issuer.isNotEmpty) '発行: $issuer',
          '日付: ${isPaid && receiptDate.isNotEmpty ? receiptDate : dateStr}  金額: $amountLabel',
          if (reserver.isNotEmpty) '担当: $reserver',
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
            '${prefix}_${dateStr}_${safeName.isNotEmpty ? safeName : 'truck'}.png';

        driveUrl = await _gdriveService.uploadImage(
          fileName: uploadName,
          bytes: processedBytes,
          mimeType: 'image/png',
        );
        if (driveUrl == null) {
          driveWarning = _gdriveService.lastError ?? 'Google Drive への保存に失敗しました';
        }

        if (processedBytes.lengthInBytes <= _maxInlineImageBytes) {
          imageBase64 = base64Encode(processedBytes);
        } else {
          imageSkippedForSize = true;
        }
      }

      final isPaid = _selectedState == model.State.paid;
      final effectiveDriveUrl = driveUrl ?? _existingImageUrl;
      final effectiveBase64 = imageBase64 ?? _existingImageBase64;
      final savedId = await _firestoreService.upsertTruckOrder(
        existingOrderId: _editingOrderId,
        existingRentacarInvoiceId: _existingRentacarInvoiceId,
        objectName: objectName,
        date: dateStr,
        state: _selectedState,
        price: priceRaw,
        reserver: reserver,
        carType: _carTypeController.text,
        pickupLocation: _pickupLocationController.text,
        departureDate: _departureDateController.text,
        returnDate: _returnDateController.text,
        receiptDate: isPaid ? receiptDate : '',
        receiptAmount: isPaid ? parsedAmount : null,
        receiptIssuer: issuer,
        receiptUrl: isPaid ? effectiveDriveUrl : null,
        receiptImageBase64: effectiveBase64,
        imageUrl: !isPaid ? effectiveDriveUrl : null,
      );

      if (!mounted) return;
      setState(() => _isSaving = false);

      final String msg;
      if (driveUrl != null) {
        msg = 'ウォーターマーク付き画像を Google Drive と Firestore に保存しました。';
      } else if (driveWarning != null) {
        msg = 'トラック予約を保存しました（Google Drive 保存失敗: $driveWarning）';
      } else if (imageSkippedForSize) {
        msg = 'トラック予約を保存しました（画像サイズが大きいためインライン画像は省略されました）';
      } else {
        msg = _editingOrderId != null
            ? 'トラック予約を更新しました。'
            : 'トラック予約を追加しました。';
      }

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(msg),
          backgroundColor:
              driveWarning != null ? Colors.orange.shade800 : Colors.green,
        ),
      );

      if (Navigator.of(context).canPop()) {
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

  Future<void> _deleteCurrentOrder() async {
    final targetId = _editingOrderId;
    if (targetId == null) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('トラック予約を削除'),
        content: Text(
          '「${_objectNameController.text.isNotEmpty ? _objectNameController.text : targetId}」を削除しますか？\nこの操作は取り消せません。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('キャンセル'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('削除する'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    setState(() => _isSaving = true);
    try {
      final matched =
          _existingTruckOrders.where((o) => o.id == targetId).toList();
      final relatedIds = matched.isNotEmpty
          ? matched.first.capsule.relatedInvoiceIds
          : const <String>[];

      await _firestoreService.deleteOrderCapsule(
        targetId,
        isInvoice: false,
        relatedInvoiceIds: relatedIds,
      );
      if (!mounted) return;
      setState(() => _isSaving = false);

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('トラック予約を削除しました。'),
          backgroundColor: Colors.green,
        ),
      );
      if (Navigator.of(context).canPop()) {
        Navigator.of(context).pop('');
      } else {
        context.go('/');
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _isSaving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('削除に失敗しました: $e'),
          backgroundColor: Colors.red,
        ),
      );
    }
  }

  double _stateProgress(model.State s) {
    switch (s) {
      case model.State.unknown:
        return 0.0;
      case model.State.reserved:
        return 0.25;
      case model.State.outset:
        return 0.50;
      case model.State.unpaid:
        return 0.75;
      case model.State.paid:
        return 1.0;
    }
  }

  @override
  Widget build(BuildContext context) {
    final busy = _isExtracting || _isSaving;
    final showRentalExpanded = _selectedState == model.State.reserved ||
        _selectedState == model.State.outset;
    final showPaymentSection = _selectedState == model.State.unpaid ||
        _selectedState == model.State.paid;

    return Scaffold(
      backgroundColor: Colors.grey[100],
      appBar: AppBar(
        title: Text(
          _editingOrderId != null ? 'トラック予約・領収書を更新' : 'トラック予約・領収書を登録',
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
              _buildTargetSelectorCard(busy),
              const SizedBox(height: 16),
              _buildStateSelectorCard(busy),
              const SizedBox(height: 16),
              _buildBasicInfoCard(busy),
              const SizedBox(height: 16),
              if (showPaymentSection) ...[
                _buildPaymentAndReceiptCard(busy),
                const SizedBox(height: 16),
              ],
              _buildRentalDetailsCard(busy, initiallyExpanded: showRentalExpanded),
              const SizedBox(height: 24),
              ElevatedButton.icon(
                onPressed: busy ? null : _save,
                icon: _isSaving
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(Icons.save),
                label: Text(
                  _isSaving
                      ? '保存中...'
                      : (_editingOrderId != null
                          ? 'この内容でトラック予約を更新'
                          : '新しいトラック予約として保存'),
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
              if (_editingOrderId != null) ...[
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: busy ? null : _deleteCurrentOrder,
                  icon: const Icon(Icons.delete_outline, color: Colors.red),
                  label: const Text(
                    'このトラック予約を削除する',
                    style: TextStyle(color: Colors.red),
                  ),
                  style: OutlinedButton.styleFrom(
                    side: const BorderSide(color: Colors.red),
                    padding: const EdgeInsets.symmetric(vertical: 14),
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
    );
  }

  Widget _buildTargetSelectorCard(bool busy) {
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
                    '対象トラック予約',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                  ),
                ),
                if (_isLoadingExisting)
                  const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                else if (_editingOrderId != null)
                  TextButton(
                    onPressed: busy ? null : _switchToNewMode,
                    child: const Text('新規作成に切替'),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            DropdownButtonFormField<String?>(
              initialValue: _existingTruckOrders.any((o) => o.id == _editingOrderId)
                  ? _editingOrderId
                  : null,
              isExpanded: true,
              decoration: const InputDecoration(
                border: OutlineInputBorder(),
                labelText: '新規作成 または 既存予約を選択して更新',
              ),
              items: [
                const DropdownMenuItem<String?>(
                  value: null,
                  child: Text('＋ 新しいトラック予約を手動作成'),
                ),
                ..._existingTruckOrders.map((rec) {
                  final title = rec.capsule.objectName.isNotEmpty
                      ? rec.capsule.objectName
                      : rec.id;
                  final stateLabel =
                      model.StateJp[rec.capsule.state] ?? rec.capsule.state.name;
                  return DropdownMenuItem<String?>(
                    value: rec.id,
                    child: Text(
                      '${rec.capsule.date} | $title ($stateLabel)',
                      overflow: TextOverflow.ellipsis,
                    ),
                  );
                }),
              ],
              onChanged: busy
                  ? null
                  : (selectedId) {
                      if (selectedId == null) {
                        _switchToNewMode();
                      } else {
                        final rec = _existingTruckOrders
                            .where((o) => o.id == selectedId)
                            .toList();
                        if (rec.isNotEmpty) {
                          _applyOrderRecord(rec.first);
                        }
                      }
                    },
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildStateSelectorCard(bool busy) {
    final selectableStates = model.State.values
        .where((s) => s != model.State.unknown)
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
                    '現在のステータス',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                  ),
                ),
                Text(
                  model.StateJp[_selectedState] ?? _selectedState.name,
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: LinearProgressIndicator(
                value: _stateProgress(_selectedState),
                minHeight: 8,
                backgroundColor: Colors.grey[300],
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: selectableStates.map((s) {
                final selected = _selectedState == s;
                return ChoiceChip(
                  label: Text(model.StateJp[s] ?? s.name),
                  selected: selected,
                  onSelected: busy
                      ? null
                      : (_) => setState(() => _selectedState = s),
                );
              }).toList(),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBasicInfoCard(bool busy) {
    return Card(
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              '基本情報',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _objectNameController,
              enabled: !busy,
              decoration: const InputDecoration(
                labelText: '行事名 / 案件名 *',
                hintText: '例: 〇〇イベント 機材運搬',
                border: OutlineInputBorder(),
              ),
              validator: (value) {
                if (value == null || value.trim().isEmpty) {
                  return '行事名 / 案件名を入力してください';
                }
                return null;
              },
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextFormField(
                    controller: _dateController,
                    enabled: !busy,
                    decoration: InputDecoration(
                      labelText: '利用日 (YYYY-MM-DD) *',
                      border: const OutlineInputBorder(),
                      suffixIcon: IconButton(
                        icon: const Icon(Icons.calendar_today),
                        onPressed:
                            busy ? null : () => _pickDate(_dateController),
                      ),
                    ),
                    validator: (value) {
                      if (value == null || value.trim().isEmpty) {
                        return '利用日を入力してください';
                      }
                      if (FirestoreService.parseFlexibleDate(value) == null) {
                        return 'YYYY-MM-DD 形式で入力してください';
                      }
                      return null;
                    },
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextFormField(
                    controller: _reserverController,
                    enabled: !busy,
                    decoration: const InputDecoration(
                      labelText: '予約者 / 担当者',
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
              ],
            ),
            if (_selectedState == model.State.reserved ||
                _selectedState == model.State.outset) ...[
              const SizedBox(height: 12),
              TextFormField(
                controller: _priceController,
                enabled: !busy,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: '予定金額（任意）',
                  prefixText: '¥ ',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildPaymentAndReceiptCard(bool busy) {
    final isPaid = _selectedState == model.State.paid;

    return Card(
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              isPaid ? '領収書・支払い完了情報' : '支払い・請求情報',
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 6),
            Text(
              isPaid
                  ? '領収書の画像をアップロードすると、AI読み取り・ウォーターマーク描画・Google Drive 保存まで一括で行えます。'
                  : '確定した支払い金額や請求書の画像を登録できます。',
              style: TextStyle(color: Colors.grey[700], fontSize: 13),
            ),
            const SizedBox(height: 12),
            if (_imageBytes != null) ...[
              ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: Container(
                  color: Colors.grey[200],
                  constraints: const BoxConstraints(maxHeight: 240),
                  child: Image.memory(_imageBytes!, fit: BoxFit.contain),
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
            ] else if (_existingImageBase64 != null) ...[
              ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: Container(
                  color: Colors.grey[200],
                  constraints: const BoxConstraints(maxHeight: 200),
                  child: Image.memory(
                    base64Decode(_existingImageBase64!),
                    fit: BoxFit.contain,
                  ),
                ),
              ),
              const SizedBox(height: 6),
              Text(
                '登録済みの領収書画像（新しい画像を選択すると差し替わります）',
                style: TextStyle(color: Colors.grey[700], fontSize: 12),
              ),
              const SizedBox(height: 8),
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
                    onPressed: busy ? null : _extractWithAi,
                    icon: _isExtracting
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.auto_awesome),
                    label: Text(_isExtracting ? 'AI 読み取り中...' : 'AI で読み取る'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.teal,
                      foregroundColor: Colors.white,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _priceController,
              enabled: !busy,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(
                labelText: isPaid ? '支払金額（円）' : '請求 / 支払い予定金額（円）',
                prefixText: '¥ ',
                border: const OutlineInputBorder(),
              ),
            ),
            if (isPaid) ...[
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: TextFormField(
                      controller: _receiptDateController,
                      enabled: !busy,
                      decoration: InputDecoration(
                        labelText: '領収日 (YYYY-MM-DD)',
                        border: const OutlineInputBorder(),
                        suffixIcon: IconButton(
                          icon: const Icon(Icons.calendar_today),
                          onPressed: busy
                              ? null
                              : () => _pickDate(_receiptDateController),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextFormField(
                      controller: _receiptIssuerController,
                      enabled: !busy,
                      decoration: const InputDecoration(
                        labelText: '発行元 / 店舗名',
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildRentalDetailsCard(
    bool busy, {
    required bool initiallyExpanded,
  }) {
    return Card(
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: ExpansionTile(
        key: ValueKey('rental_details_$initiallyExpanded'),
        initiallyExpanded: initiallyExpanded,
        title: const Text(
          '車両・レンタル詳細（任意）',
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
        ),
        childrenPadding:
            const EdgeInsets.symmetric(horizontal: 16.0, vertical: 8.0),
        children: [
          TextFormField(
            controller: _carTypeController,
            enabled: !busy,
            decoration: const InputDecoration(
              labelText: '車種（例: アルミトラック / 平トラック / 2t）',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: Wrap(
              spacing: 8,
              runSpacing: 4,
              children: _presetCarTypes
                  .map(
                    (preset) => ActionChip(
                      label: Text(preset),
                      onPressed: busy
                          ? null
                          : () => _carTypeController.text = preset,
                    ),
                  )
                  .toList(),
            ),
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _pickupLocationController,
            enabled: !busy,
            decoration: const InputDecoration(
              labelText: '出発店舗（任意）',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: TextFormField(
                  controller: _departureDateController,
                  enabled: !busy,
                  decoration: const InputDecoration(
                    labelText: '出発日時（任意）',
                    hintText: 'YYYY-MM-DD',
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: TextFormField(
                  controller: _returnDateController,
                  enabled: !busy,
                  decoration: const InputDecoration(
                    labelText: '返却日時（任意）',
                    hintText: 'YYYY-MM-DD',
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
        ],
      ),
    );
  }
}
