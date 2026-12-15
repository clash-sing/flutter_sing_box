// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'clash_dns.dart';

// **************************************************************************
// JsonSerializableGenerator
// **************************************************************************

ClashDns _$ClashDnsFromJson(Map<String, dynamic> json) => ClashDns(
  nameserverPolicy: ClashDns._policyFromJson(
    json['nameserver-policy'] as Map<String, dynamic>?,
  ),
);

Map<String, dynamic> _$ClashDnsToJson(ClashDns instance) => <String, dynamic>{
  'nameserver-policy': ?instance.nameserverPolicy,
};
