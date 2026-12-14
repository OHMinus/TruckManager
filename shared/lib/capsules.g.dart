// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'capsules.dart';

// **************************************************************************
// JsonSerializableGenerator
// **************************************************************************

OrderCapsule _$OrderCapsuleFromJson(Map<String, dynamic> json) => OrderCapsule(
      state:
          $enumDecodeNullable(_$StateEnumMap, json['state']) ?? State.unknown,
      percentage: json['percentage'] as String? ?? '',
      date: json['date'] as String? ?? '',
      price: json['price'] as String? ?? '',
      objectName: json['objectName'] as String? ?? '',
      lastUpdated: json['lastUpdated'] == null
          ? null
          : DateTime.parse(json['lastUpdated'] as String),
      BGColor: json['BGColor'] as String? ?? "",
      url: json['url'] as String? ?? '',
      id: json['id'] as String? ?? '',
      reserver: json['reserver'] as String? ?? '',
      isLineSent: json['isLineSent'] as bool? ?? false,
      parentOrderId: json['parentOrderId'] as String? ?? '',
      relatedInvoiceIds: (json['relatedInvoiceIds'] as List<dynamic>?)
          ?.map((e) => e.toString())
          .toList(),
      capsuleType: json['capsuleType'] as String? ?? 'truck',
    );

Map<String, dynamic> _$OrderCapsuleToJson(OrderCapsule instance) =>
    <String, dynamic>{
      'state': _$StateEnumMap[instance.state]!,
      'percentage': instance.percentage,
      'date': instance.date,
      'price': instance.price,
      'objectName': instance.objectName,
      'lastUpdated': instance.lastUpdated?.toIso8601String(),
      'url': instance.url,
      'reserver': instance.reserver,
      'BGColor': instance.BGColor,
      'id': instance.id,
      'isLineSent': instance.isLineSent,
      'parentOrderId': instance.parentOrderId,
      'relatedInvoiceIds': instance.relatedInvoiceIds,
      'capsuleType': instance.capsuleType,
    };

const _$StateEnumMap = {
  State.unknown: 'unknown',
  State.reserved: 'reserved',
  State.outset: 'outset',
  State.unpaid: 'unpaid',
  State.paid: 'paid',
};

InvoiceCapsule _$InvoiceCapsuleFromJson(Map<String, dynamic> json) =>
    InvoiceCapsule(
      clientName: json['clientName'] as String? ?? '',
      myCompany: json['myCompany'] as String? ?? '',
      invoiceDate: json['invoiceDate'] as String? ?? '',
      totalAmount: (json['totalAmount'] as num?)?.toInt() ?? 0,
      invoiceNumber: json['invoiceNumber'] as String? ?? '',
      invoiceImgPath: json['invoiceImgPath'] as String? ?? '',
      relatedOrderId: json['relatedOrderId'] as String? ?? '',
    );

Map<String, dynamic> _$InvoiceCapsuleToJson(InvoiceCapsule instance) =>
    <String, dynamic>{
      'clientName': instance.clientName,
      'myCompany': instance.myCompany,
      'invoiceDate': instance.invoiceDate,
      'totalAmount': instance.totalAmount,
      'invoiceNumber': instance.invoiceNumber,
      'invoiceImgPath': instance.invoiceImgPath,
      'relatedOrderId': instance.relatedOrderId,
    };

ShiftCapsule _$ShiftCapsuleFromJson(Map<String, dynamic> json) => ShiftCapsule(
      client: json['client'] as String? ?? '',
      date: json['date'] as String? ?? '',
      eventName: json['eventName'] as String? ?? '',
      assignment: json['assignment'] as String? ?? '',
      reserver: json['reserver'] as String? ?? '',
      id: json['id'] as String? ?? '',
    );

Map<String, dynamic> _$ShiftCapsuleToJson(ShiftCapsule instance) =>
    <String, dynamic>{
      'client': instance.client,
      'date': instance.date,
      'eventName': instance.eventName,
      'assignment': instance.assignment,
      'reserver': instance.reserver,
      'id': instance.id,
    };

UserCapsule _$UserCapsuleFromJson(Map<String, dynamic> json) => UserCapsule(
      address: json['address'] as String? ?? '',
      color: json['color'] as String? ?? '',
      name: json['name'] as String? ?? '',
    );

Map<String, dynamic> _$UserCapsuleToJson(UserCapsule instance) =>
    <String, dynamic>{
      'address': instance.address,
      'color': instance.color,
      'name': instance.name,
    };
