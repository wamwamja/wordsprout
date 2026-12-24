/// 可注入的毫秒时钟；协议中的时间一律是 UTC 毫秒。
typedef NowMs = int Function();

int systemNowMs() => DateTime.now().toUtc().millisecondsSinceEpoch;

/// 把协议里的 6 位码排成电视上易读的 `042 913`。
String formatPairingCode(String code) {
  if (code.length != 6) return code;
  return '${code.substring(0, 3)} ${code.substring(3)}';
}
