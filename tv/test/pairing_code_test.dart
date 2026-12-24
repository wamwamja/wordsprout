import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:wordsprout_tv/src/core/pairing_code.dart';
import 'package:wordsprout_tv/src/core/time.dart';

void main() {
  test('pairing code is six digits, allows leading zeros and formats in pairs', () {
    final challenge = PairingChallenge.generate(
      nowMs: 1000,
      random: Random(42),
      pairingId: 'pair-1',
    );
    expect(RegExp(r'^\d{6}$').hasMatch(challenge.code), isTrue);
    expect(challenge.formattedCode, hasLength(7));
    expect(challenge.secondsRemaining(1000), 120);
    expect(formatPairingCode('042913'), '042 913');
  });

  test('wrong code increments attempts and locks after five tries', () {
    final challenge = PairingChallenge.generate(
      nowMs: 0,
      random: Random(7),
      pairingId: 'pair-2',
    );
    for (var i = 0; i < 4; i++) {
      final result = challenge.check(
        suppliedPairingId: 'pair-2',
        suppliedCode: '9999999',
        nowMs: 10,
      );
      expect(result.status, PairCheckStatus.badCode);
    }
    final locked = challenge.check(
      suppliedPairingId: 'pair-2',
      suppliedCode: '9999999',
      nowMs: 10,
    );
    expect(locked.status, PairCheckStatus.tooManyAttempts);
    expect(challenge.isLocked, isTrue);
  });

  test('correct code only works for the matching pairing id before expiry', () {
    final challenge = PairingChallenge.generate(
      nowMs: 1000,
      random: Random(3),
      pairingId: 'pair-3',
    );
    expect(
      challenge
          .check(
            suppliedPairingId: 'other',
            suppliedCode: challenge.code,
            nowMs: 2000,
          )
          .status,
      PairCheckStatus.notPairing,
    );
    expect(
      challenge
          .check(
            suppliedPairingId: 'pair-3',
            suppliedCode: challenge.code,
            nowMs: challenge.expiresAtMs,
          )
          .status,
      PairCheckStatus.expired,
    );
    expect(
      challenge
          .check(
            suppliedPairingId: 'pair-3',
            suppliedCode: challenge.code,
            nowMs: 2000,
          )
          .status,
      PairCheckStatus.ok,
    );
  });
}
