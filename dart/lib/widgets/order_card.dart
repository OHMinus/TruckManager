import 'package:flutter/material.dart';
import 'package:shared/capsules.dart' as model;

import '../services/firestore_service.dart';
import '../utils/billing_utils.dart';

class OrderCard extends StatelessWidget {
  final OrderRecord record;
  final String? resolvedEventName;
  final VoidCallback? onTap;
  final bool showDate;
  final int? overrideAmount;

  /// 注文・請求書レコードをカード形式で表示する [OrderCard] ウィジェットを生成する。
  ///
  /// - [key]: ウィジェットツリー内で識別するためのキー。
  /// - [record]: 表示対象の [OrderRecord]。
  /// - [resolvedEventName]: タイトルとして優先表示する解決済みイベント名。
  /// - [onTap]: カードタップ時に実行されるコールバック。
  /// - [showDate]: カード内に基準日付を表示するかどうか（既定値は `true`）。
  /// - [overrideAmount]: レコードの金額の代わりに表示する上書き金額（円）。
  const OrderCard({
    super.key,
    required this.record,
    this.resolvedEventName,
    this.onTap,
    this.showDate = true,
    this.overrideAmount,
  });

  /// レコード種別と支払状態に応じた表示用種別ラベルを返す。
  ///
  /// - [record]: ラベルを判定する対象の [OrderRecord]。
  ///
  /// 戻り値: `'トラック予約'`、`'レンタカー領収書'` などの種別ラベル文字列。
  String _typeLabel(OrderRecord record) {
    final capsule = record.capsule;
    if (capsule.isInvoice) {
      if (isRentacarInvoice(record)) {
        return capsule.state == model.State.paid
            ? 'レンタカー領収書'
            : 'レンタカー請求書';
      }
      return capsule.state == model.State.paid ? '領収書' : '請求書';
    }
    return 'トラック予約';
  }

  /// カード内に補足情報として表示するサブメタ情報（会社名・車種・予約者）を抽出する。
  ///
  /// 戻り値: 最初に見つかった非空のメタ情報文字列。該当がない場合は `null`。
  String? _secondaryMeta() {
    final raw = record.raw;
    final capsule = record.capsule;
    final candidates = [
      raw['myCompany']?.toString().trim() ?? '',
      raw['carType']?.toString().trim() ?? '',
      capsule.reserver.trim(),
    ];
    for (final c in candidates) {
      if (c.isNotEmpty) return c;
    }
    return null;
  }

  /// 注文・請求書カード UI を構築する。
  ///
  /// - [context]: ウィジェットのビルドコンテキスト。
  ///
  /// 戻り値: タップ可能な [Card] ウィジェット。
  @override
  Widget build(BuildContext context) {
    final capsule = record.capsule;
    final sColor = stateColor(capsule.state);
    final amount = overrideAmount ?? extractOrderAmount(record);
    final effectiveDate = extractEffectiveDate(record);
    final title = (resolvedEventName != null && resolvedEventName!.trim().isNotEmpty)
        ? resolvedEventName!.trim()
        : (capsule.objectName.trim().isNotEmpty
            ? capsule.objectName.trim()
            : kUnknownEventName);
    final secondaryMeta = _secondaryMeta();

    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      elevation: 0,
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: Color(0xFFE2E8F0)),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: sColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(
                  capsule.isInvoice
                      ? Icons.receipt_long_rounded
                      : Icons.local_shipping_rounded,
                  color: sColor,
                  size: 20,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFF0F172A),
                        height: 1.25,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        _MiniPill(
                          label: stateLabel(capsule.state),
                          textColor: sColor,
                          backgroundColor: sColor.withValues(alpha: 0.12),
                          borderColor: sColor.withValues(alpha: 0.3),
                        ),
                        _MiniPill(
                          label: _typeLabel(record),
                          textColor: capsule.isInvoice
                              ? const Color(0xFF0F766E)
                              : const Color(0xFF334155),
                          backgroundColor: capsule.isInvoice
                              ? const Color(0xFFCCFBF1)
                              : const Color(0xFFF1F5F9),
                        ),
                        if (showDate && effectiveDate != null)
                          _IconMetaText(
                            icon: Icons.calendar_today_rounded,
                            text: formatDateSlash(effectiveDate),
                          )
                        else if (showDate && capsule.date.trim().isNotEmpty)
                          _IconMetaText(
                            icon: Icons.calendar_today_rounded,
                            text: capsule.date.trim(),
                          ),
                        if (secondaryMeta != null)
                          _IconMetaText(
                            icon: capsule.isInvoice
                                ? Icons.business_rounded
                                : Icons.directions_car_filled_rounded,
                            text: secondaryMeta,
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    amount > 0 ? formatYen(amount) : '金額未設定',
                    style: TextStyle(
                      fontSize: amount > 0 ? 15 : 12,
                      fontWeight: amount > 0 ? FontWeight.w800 : FontWeight.w500,
                      color: amount > 0
                          ? (capsule.state == model.State.unpaid
                              ? const Color(0xFFDC2626)
                              : const Color(0xFF0F172A))
                          : const Color(0xFF64748B),
                    ),
                  ),
                  const SizedBox(height: 4),
                  const Icon(
                    Icons.chevron_right_rounded,
                    size: 18,
                    color: Color(0xFF94A3B8),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MiniPill extends StatelessWidget {
  final String label;
  final Color textColor;
  final Color backgroundColor;
  final Color? borderColor;

  /// 小さなバッジ（ピル）表示用の [_MiniPill] ウィジェットを生成する。
  ///
  /// - [label]: バッジ内に表示するテキスト。
  /// - [textColor]: テキストの色。
  /// - [backgroundColor]: バッジの背景色。
  /// - [borderColor]: 任意の枠線色。
  const _MiniPill({
    required this.label,
    required this.textColor,
    required this.backgroundColor,
    this.borderColor,
  });

  /// ピル型バッジの UI を構築する。
  ///
  /// - [context]: ウィジェットのビルドコンテキスト。
  ///
  /// 戻り値: 装飾された [Container] ウィジェット。
  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: backgroundColor,
        borderRadius: BorderRadius.circular(6),
        border: borderColor != null ? Border.all(color: borderColor!) : null,
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          color: textColor,
        ),
      ),
    );
  }
}

class _IconMetaText extends StatelessWidget {
  final IconData icon;
  final String text;

  /// アイコンと短いメタテキストを横並びで表示する [_IconMetaText] ウィジェットを生成する。
  ///
  /// - [icon]: 先頭に表示するアイコンデータ。
  /// - [text]: アイコンの隣に表示するテキスト。
  const _IconMetaText({
    required this.icon,
    required this.text,
  });

  /// アイコン付きメタ情報行の UI を構築する。
  ///
  /// - [context]: ウィジェットのビルドコンテキスト。
  ///
  /// 戻り値: アイコンと省略表示対応テキストを含む [Row] ウィジェット。
  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 12, color: const Color(0xFF64748B)),
        const SizedBox(width: 3),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 140),
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 11.5,
              color: Color(0xFF475569),
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
      ],
    );
  }
}
