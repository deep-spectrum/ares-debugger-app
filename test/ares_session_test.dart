import 'package:flutter_test/flutter_test.dart';
import 'package:ares_debugger/ble/ares_session.dart';

void main() {
  final t0 = DateTime(2026, 11, 12, 12, 0, 0);
  DateTime at(int s) => t0.add(Duration(seconds: s));

  test('starts idle and inactive', () {
    final s = AresSession();
    expect(s.phase, AresSessionPhase.idle);
    expect(s.active, isFalse);
    expect(s.expectedStart, isNull);
  });

  test('request → live → ended', () {
    final s = AresSession()..request(5, t0);
    expect(s.phase, AresSessionPhase.requested);
    expect(s.active, isTrue);
    expect(s.expectedStart, at(5));

    s.markLive(at(5));
    expect(s.phase, AresSessionPhase.live);
    expect(s.active, isTrue);
    expect(s.liveAt, at(5));
    // The request that led here is kept for the timeline.
    expect(s.requestedAt, t0);

    s.markEnded(at(65), reason: 'duration elapsed');
    expect(s.phase, AresSessionPhase.ended);
    expect(s.active, isFalse);
    expect(s.endedAt, at(65));
    expect(s.endReason, 'duration elapsed');
  });

  test('a second request while one is active is refused', () {
    final s = AresSession()..request(5, t0);
    expect(() => s.request(5, at(1)), throwsStateError);
    s.markLive(at(5));
    expect(() => s.request(5, at(6)), throwsStateError);
    // The original session is untouched.
    expect(s.requestedAt, t0);
  });

  test('a new request after the session ended starts fresh', () {
    final s = AresSession()
      ..request(5, t0)
      ..markLive(at(5))
      ..markEnded(at(65));
    s.request(10, at(100));
    expect(s.phase, AresSessionPhase.requested);
    expect(s.requestedAt, at(100));
    expect(s.liveAt, isNull);
    expect(s.endedAt, isNull);
  });

  test('the device can report live without this app requesting it', () {
    final s = AresSession()..markLive(t0);
    expect(s.phase, AresSessionPhase.live);
    expect(s.requestedAt, isNull);
  });

  test('live after an ended session drops the old history', () {
    final s = AresSession()
      ..request(5, t0)
      ..markLive(at(5))
      ..markEnded(at(65), reason: 'done');
    s.markLive(at(200));
    expect(s.phase, AresSessionPhase.live);
    expect(s.requestedAt, isNull);
    expect(s.endedAt, isNull);
    expect(s.endReason, isNull);
  });

  test('ended can arrive straight from requested (e.g. start rejected)', () {
    final s = AresSession()
      ..request(5, t0)
      ..markEnded(at(1), reason: 'rejected');
    expect(s.phase, AresSessionPhase.ended);
    expect(s.liveAt, isNull);
  });

  test('reset clears everything locally', () {
    final s = AresSession()
      ..request(5, t0)
      ..reset();
    expect(s.phase, AresSessionPhase.idle);
    expect(s.requestedAt, isNull);
    expect(s.active, isFalse);
    s.request(5, at(10)); // allowed again
    expect(s.phase, AresSessionPhase.requested);
  });
}
