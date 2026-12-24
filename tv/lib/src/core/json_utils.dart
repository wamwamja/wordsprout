/// 轻量 JSON 读取工具。错误信息面向开发者，UI 层会统一转换成中文提示。
Map<String, dynamic> requireJsonObject(Object? value, String field) {
  if (value is Map<String, dynamic>) return value;
  if (value is Map) return value.cast<String, dynamic>();
  throw FormatException('字段 $field 不是 JSON 对象');
}

Map<String, dynamic>? optionalJsonObject(Object? value, String field) {
  if (value == null) return null;
  return requireJsonObject(value, field);
}

String requireString(Map<String, dynamic> json, String field) {
  final value = json[field];
  if (value is String && value.isNotEmpty) return value;
  throw FormatException('字段 $field 缺失或为空');
}

String? optionalString(Map<String, dynamic> json, String field) {
  final value = json[field];
  if (value == null) return null;
  if (value is String) return value;
  throw FormatException('字段 $field 不是字符串');
}

int requireInt(Map<String, dynamic> json, String field) {
  final value = json[field];
  if (value is int) return value;
  if (value is num) return value.toInt();
  throw FormatException('字段 $field 不是整数');
}

int? optionalInt(Map<String, dynamic> json, String field) {
  final value = json[field];
  if (value == null) return null;
  if (value is int) return value;
  if (value is num) return value.toInt();
  throw FormatException('字段 $field 不是整数');
}

bool? optionalBool(Map<String, dynamic> json, String field) {
  final value = json[field];
  if (value == null) return null;
  if (value is bool) return value;
  throw FormatException('字段 $field 不是布尔值');
}

List<dynamic> requireList(Map<String, dynamic> json, String field) {
  final value = json[field];
  if (value is List) return value;
  throw FormatException('字段 $field 不是数组');
}

List<dynamic>? optionalList(Map<String, dynamic> json, String field) {
  final value = json[field];
  if (value == null) return null;
  if (value is List) return value;
  throw FormatException('字段 $field 不是数组');
}
