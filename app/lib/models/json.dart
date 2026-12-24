import 'dart:convert';

Map<String, dynamic> asMap(dynamic value) {
  if (value is Map<String, dynamic>) {
    return value;
  }
  if (value is Map) {
    return value.map((key, item) => MapEntry(key.toString(), item));
  }
  throw const FormatException('expected a JSON object');
}

Map<String, dynamic>? asMapOrNull(dynamic value) {
  if (value == null) {
    return null;
  }
  return asMap(value);
}

List<dynamic> asList(dynamic value) {
  if (value is List) {
    return value;
  }
  return const [];
}

String asString(dynamic value, [String fallback = '']) {
  return value is String ? value : fallback;
}

String? asStringOrNull(dynamic value) {
  return value is String && value.isNotEmpty ? value : null;
}

int asInt(dynamic value, [int fallback = 0]) {
  return value is int ? value : (value is num ? value.toInt() : fallback);
}

int? asIntOrNull(dynamic value) {
  return value is int ? value : (value is num ? value.toInt() : null);
}

double asDouble(dynamic value, [double fallback = 0]) {
  return value is num ? value.toDouble() : fallback;
}

bool asBool(dynamic value, [bool fallback = false]) {
  return value is bool ? value : fallback;
}

String prettyJson(dynamic value) =>
    const JsonEncoder.withIndent('  ').convert(value);
