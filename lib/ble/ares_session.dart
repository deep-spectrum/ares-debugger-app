/// Where a measurement session stands, as far as the phone knows.
enum AresSessionPhase {
  /// No session requested from this app (or the last one was cleared).
  idle,

  /// Start was written; waiting for the device to signal the session is
  /// live.
  requested,

  /// The device signalled that the session is running.
  live,

  /// The device signalled that the session finished.
  ended,
}

/// Control-plane view of one measurement session.
///
/// Writing Start only *requests* a session. The device is the source of
/// truth for whether it's running, so [markLive] and [markEnded] are driven
/// by its signalling and are accepted from any phase (e.g. a session another
/// client started). The phone's own guard is that it won't request a new
/// session while one is [active].
///
/// The live/ended signalling isn't in the spec sheet yet, so nothing calls
/// [markLive] / [markEnded] until the driver/radio side defines it.
class AresSession {
  AresSessionPhase phase = AresSessionPhase.idle;

  /// When this app wrote Start, and the delay it asked for.
  DateTime? requestedAt;
  int? requestedDelaySeconds;

  DateTime? liveAt;
  DateTime? endedAt;

  /// Why the session ended, if the device said.
  String? endReason;

  /// Requested or live: a new Start would collide with it.
  bool get active =>
      phase == AresSessionPhase.requested || phase == AresSessionPhase.live;

  /// When the device should begin measuring, from the requested delay.
  DateTime? get expectedStart {
    final at = requestedAt;
    final delay = requestedDelaySeconds;
    return at == null || delay == null
        ? null
        : at.add(Duration(seconds: delay));
  }

  /// Records that Start was written with [delaySeconds].
  void request(int delaySeconds, DateTime at) {
    if (active) {
      throw StateError('a session is already ${phase.name}');
    }
    _clear();
    phase = AresSessionPhase.requested;
    requestedAt = at;
    requestedDelaySeconds = delaySeconds;
  }

  /// The device signalled the session is running.
  void markLive(DateTime at) {
    if (phase == AresSessionPhase.ended) {
      // A new session we didn't request; drop the previous one's history.
      _clear();
    }
    phase = AresSessionPhase.live;
    liveAt = at;
    endedAt = null;
    endReason = null;
  }

  /// The device signalled the session finished.
  void markEnded(DateTime at, {String? reason}) {
    phase = AresSessionPhase.ended;
    endedAt = at;
    endReason = reason;
  }

  /// Forgets the session locally. Sends nothing to the device.
  void reset() {
    _clear();
    phase = AresSessionPhase.idle;
  }

  void _clear() {
    requestedAt = null;
    requestedDelaySeconds = null;
    liveAt = null;
    endedAt = null;
    endReason = null;
  }
}
