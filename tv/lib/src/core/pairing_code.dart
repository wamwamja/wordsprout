import 'dart:math';

import 'time.dart';
import 'uuid.dart';

/// 一次配对挑战的校验结果。
enum PairCheckStatus {
  ok,
  badCode,
  expired,
  tooManyAttempts,
  notPairing,
}

class PairCheck {
  const PairCheck(this.status);

  final PairCheckStatus status;

  bool get ok => status == PairCheckStatus.ok;
}

/// TV 端一次性配对码状态机。纯 Dart，可单测。
///
/// 规则来自 docs/sync-protocol.md：
/// - 6 位数字，允许前导零；
/// - 120 秒后过期；
/// - 连续输错 5 次立即失效，需要重新生成。
class PairingChallenge {
  PairingChallenge({
    required this.pairingId,
    required this.code,
    required this.expiresAtMs,
  });

  factory PairingChallenge.generate({
    required int nowMs,
    Random? random,
    String? pairingId,
    Duration ttl = const Duration(seconds: 120),
  }) {
    final rnd = random ?? Random.secure();
    final digits = List<int>.generate(6, (_) => rnd.nextInt(10));
    return PairingChallenge(
      pairingId: pairingId ?? Uuid7.generate(random: rnd),
      code: digits.join(),
      expiresAtMs: nowMs + ttl.inMilliseconds,
    );
  }

  final String pairingId;
  final String code;
  final int expiresAtMs;

  int failedAttempts = 0;
  bool invalidated = false;

  bool isExpiredAt(int nowMs) => nowMs >= expiresAtMs;

  bool get isLocked => invalidated || failedAttempts >= 5;

  int secondsRemaining(int nowMs) {
    final remaining = expiresAtMs - nowMs;
    if (remaining <= 0) return 0;
    return (remaining / 1000).ceil();
  }

  /// 校验桌面发来的 `pairing_id` 和 6 位码，并推进失败计数。
  ///
  /// 注意：`pairing_id` 未知时不会泄露码是否正确。
  PairCheck check({
    required String? suppliedPairingId,
    required String? suppliedCode,
    required int nowMs,
  }) {
    if (suppliedPairingId == null || suppliedPairingId != pairingId) {
      return const PairCheck(PairCheckStatus.notPairing);
    }
    if (isLocked) {
      return const PairCheck(PairCheckStatus.tooManyAttempts);
    }
    if (isExpiredAt(nowMs)) {
      return const PairCheck(PairCheckStatus.expired);
    }
    if (suppliedCode == null || suppliedCode != code) {
      failedAttempts += 1;
      if (failedAttempts >= 5) {
        invalidated = true;
        return const PairCheck(PairCheckStatus.tooManyAttempts);
      }
      return const PairCheck(PairCheckStatus.badCode);
    }
    return const PairCheck(PairCheckStatus.ok);
  }

  String get formattedCode => formatPairingCode(code);
}
