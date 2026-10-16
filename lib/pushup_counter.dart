// pushup_counter.dart
//
// Core rep-counting logic for PUPG. This is intentionally decoupled from
// the camera/UI layer: it takes a Pose (from google_mlkit_pose_detection)
// and returns rep events + form feedback. Gemini's camera scaffolding
// should call PushUpCounter.processPose() on every Nth frame and read
// the result — it should NOT reimplement any of the angle/state logic
// below. If you need to change thresholds, change them here, not in
// the camera layer.

import 'dart:math';
import 'package:google_mlkit_pose_detection/google_mlkit_pose_detection.dart';

// v2: Fixes false-positive reps flagged in review — single-frame threshold
// crossing, blind two-arm averaging, degenerate geometry defaulting to a
// "fully extended" angle, and no reset after tracking loss. See comments
// below for what changed and why.

enum RepState {
  armingUp, // waiting for a confirmed starting "up" position before counting begins
  up,
  down,
}

enum FormQuality {
  good,
  hipsSagging, // hips dropping below the shoulder-ankle line ("banana back")
  hipsPiking, // hips raised too high (cheating the range of motion)
  lowConfidence, // landmarks not confidently detected — don't count this frame
}

class PoseFrameResult {
  final RepState state;
  final int totalReps;
  final bool repJustCompleted;
  final FormQuality form;
  final double? elbowAngle; // for debugging/calibration overlay

  PoseFrameResult({
    required this.state,
    required this.totalReps,
    required this.repJustCompleted,
    required this.form,
    this.elbowAngle,
  });
}

class PushUpCounter {
  // --- Tuned thresholds. Calibrate these using Qwen's debug harness on
  // real target devices (Tecno/Infinix) before trusting defaults. ---

  /// Elbow angle (degrees) above which we consider the user "up" (arms extended).
  static const double upThresholdDegrees = 155.0;

  /// Elbow angle (degrees) below which we consider the user "down" (chest low).
  static const double downThresholdDegrees = 95.0;

  /// Minimum landmark confidence (likelihood) to trust a joint's position.
  static const double minLandmarkConfidence = 0.5;

  /// Shoulder-hip-ankle angle must stay above this to count as "straight body".
  /// Below this = hips sagging or piking (bad form / possible cheating).
  static const double minBodyLineAngleDegrees = 150.0;

  // --- New: temporal smoothing / anti-false-positive settings ---

  /// Consecutive processed frames required past a threshold before we
  /// actually commit to a state transition. At ~6fps processed (every 5th
  /// camera frame), 3 frames is roughly half a second — long enough to
  /// reject a single bad pose-estimation jump, short enough not to miss
  /// fast reps.
  static const int requiredConsecutiveFrames = 3;

  /// If we go this many consecutive frames without a usable angle
  /// (occlusion, person left frame, tracking lost), reset to armingUp
  /// rather than trusting whatever state we were last confidently in.
  static const int trackingLossResetThreshold = 8;

  /// If both arms are confidently detected but disagree by more than this,
  /// trust the higher-confidence arm alone instead of averaging — a large
  /// disagreement usually means one side is being misread (common in
  /// side-on push-up camera angles).
  static const double armDisagreementThresholdDegrees = 25.0;

  RepState _state = RepState.armingUp;
  int _totalReps = 0;

  int _consecutiveDownFrames = 0;
  int _consecutiveUpFrames = 0;
  int _consecutiveLostFrames = 0;

  int get totalReps => _totalReps;
  RepState get currentState => _state;

  /// Call this with every pose frame you decide to process (after your own
  /// frame-throttling — e.g. every 4th/5th camera frame). Returns null only
  /// if given a pose with essentially no usable landmarks at all.
  PoseFrameResult? processPose(Pose pose) {
    final elbowAngle = _bestElbowAngle(pose);

    if (elbowAngle == null) {
      _consecutiveLostFrames++;
      _consecutiveDownFrames = 0;
      _consecutiveUpFrames = 0;

      // Tracking lost for too long — don't trust a stale "down" state to
      // resolve into a free rep once the person reappears extended.
      if (_consecutiveLostFrames >= trackingLossResetThreshold &&
          _state != RepState.armingUp) {
        _state = RepState.armingUp;
      }

      return PoseFrameResult(
        state: _state,
        totalReps: _totalReps,
        repJustCompleted: false,
        form: FormQuality.lowConfidence,
        elbowAngle: null,
      );
    }

    _consecutiveLostFrames = 0;
    final form = _evaluateForm(pose);
    bool repJustCompleted = false;

    // Track consecutive frames on each side of the hysteresis band. A
    // single-frame spike (e.g. 120° -> 90° -> 160° in three noisy frames)
    // no longer transitions anything — it has to hold for
    // requiredConsecutiveFrames before we commit.
    if (elbowAngle < downThresholdDegrees) {
      _consecutiveDownFrames++;
      _consecutiveUpFrames = 0;
    } else if (elbowAngle > upThresholdDegrees) {
      _consecutiveUpFrames++;
      _consecutiveDownFrames = 0;
    } else {
      // In the hysteresis band (neither clearly up nor down) — don't reset
      // streaks to zero here, but don't grow them either. This lets a
      // brief pass through the middle (which happens on every real rep)
      // not restart the count.
    }

    switch (_state) {
      case RepState.armingUp:
        // Require a confirmed extended-arm hold before we start counting
        // at all, so the user can't begin mid-rep and get a free count.
        if (_consecutiveUpFrames >= requiredConsecutiveFrames) {
          _state = RepState.up;
        }
        break;

      case RepState.up:
        if (_consecutiveDownFrames >= requiredConsecutiveFrames) {
          _state = RepState.down;
        }
        break;

      case RepState.down:
        if (_consecutiveUpFrames >= requiredConsecutiveFrames) {
          _state = RepState.up;
          _totalReps += 1;
          repJustCompleted = true;
        }
        break;
    }

    return PoseFrameResult(
      state: _state,
      totalReps: _totalReps,
      repJustCompleted: repJustCompleted,
      form: form,
      elbowAngle: elbowAngle,
    );
  }

  void reset() {
    _state = RepState.armingUp;
    _totalReps = 0;
    _consecutiveDownFrames = 0;
    _consecutiveUpFrames = 0;
    _consecutiveLostFrames = 0;
  }

  // --- Internal helpers ---

  /// Computes elbow angle using the more reliable arm rather than blindly
  /// averaging both. If both are confident but disagree substantially,
  /// that disagreement itself is a signal one side is being misread (e.g.
  /// occluded in a side-on push-up), so we trust the higher-confidence
  /// side alone instead of letting a bad angle pull a good average across
  /// a threshold.
  double? _bestElbowAngle(Pose pose) {
    final left = _elbowAngleForSide(pose, isLeft: true);
    final right = _elbowAngleForSide(pose, isLeft: false);

    if (left != null && right != null) {
      if ((left.angle - right.angle).abs() > armDisagreementThresholdDegrees) {
        return left.confidence >= right.confidence ? left.angle : right.angle;
      }
      // Close agreement — average is safe and reduces per-frame noise.
      return (left.angle + right.angle) / 2;
    }
    return (left ?? right)?.angle;
  }

  _AngleReading? _elbowAngleForSide(Pose pose, {required bool isLeft}) {
    final shoulder = pose.landmarks[
        isLeft ? PoseLandmarkType.leftShoulder : PoseLandmarkType.rightShoulder];
    final elbow = pose.landmarks[
        isLeft ? PoseLandmarkType.leftElbow : PoseLandmarkType.rightElbow];
    final wrist = pose.landmarks[
        isLeft ? PoseLandmarkType.leftWrist : PoseLandmarkType.rightWrist];

    if (shoulder == null || elbow == null || wrist == null) return null;
    if (shoulder.likelihood < minLandmarkConfidence ||
        elbow.likelihood < minLandmarkConfidence ||
        wrist.likelihood < minLandmarkConfidence) {
      return null;
    }

    final angle = _angleBetweenPoints(_p(shoulder), _p(elbow), _p(wrist));
    if (angle == null) return null;

    final confidence = (shoulder.likelihood + elbow.likelihood + wrist.likelihood) / 3;
    return _AngleReading(angle, confidence);
  }

  /// Checks whether the body is in a straight plank line (shoulder-hip-ankle)
  /// to catch hip-sagging or hip-piking, which are both form issues and
  /// common ways to "cheat" a rep count without doing a real push-up.
  ///
  /// NOTE (intentional, not a bug): this labels form quality but does not
  /// block rep counting. Gating counting on "good" form risks false
  /// *rejections* of real reps, since hips naturally dip slightly at the
  /// bottom of a legitimate push-up — and a rejected real rep is worse for
  /// user trust than an occasional bad-form rep counting. Revisit this
  /// once beta testing gives us real distributions of form-quality during
  /// genuine reps vs. cheated ones.
  FormQuality _evaluateForm(Pose pose) {
    final bodyAngle = _bodyLineAngle(pose, isLeft: true) ??
        _bodyLineAngle(pose, isLeft: false);

    if (bodyAngle == null) return FormQuality.lowConfidence;

    if (bodyAngle < minBodyLineAngleDegrees) {
      // Determine sag vs pike by comparing hip height to the
      // shoulder-ankle midline — left as a refinement once you're
      // calibrating on real devices; defaulting to "sagging" since
      // it's the far more common failure mode.
      return FormQuality.hipsSagging;
    }

    return FormQuality.good;
  }

  double? _bodyLineAngle(Pose pose, {required bool isLeft}) {
    final shoulder = pose.landmarks[
        isLeft ? PoseLandmarkType.leftShoulder : PoseLandmarkType.rightShoulder];
    final hip =
        pose.landmarks[isLeft ? PoseLandmarkType.leftHip : PoseLandmarkType.rightHip];
    final ankle = pose.landmarks[
        isLeft ? PoseLandmarkType.leftAnkle : PoseLandmarkType.rightAnkle];

    if (shoulder == null || hip == null || ankle == null) return null;
    if (shoulder.likelihood < minLandmarkConfidence ||
        hip.likelihood < minLandmarkConfidence ||
        ankle.likelihood < minLandmarkConfidence) {
      return null;
    }

    return _angleBetweenPoints(_p(shoulder), _p(hip), _p(ankle)) ?? 180.0;
  }

  Point<double> _p(PoseLandmark l) => Point(l.x, l.y);

  /// Returns the angle (in degrees) at point [b], formed by rays b->a and
  /// b->c. Returns null for degenerate (zero-length) geometry rather than
  /// defaulting to 180° — a fake "fully extended" reading was previously
  /// able to falsely complete a rep.
  double? _angleBetweenPoints(Point<double> a, Point<double> b, Point<double> c) {
    final abX = a.x - b.x;
    final abY = a.y - b.y;
    final cbX = c.x - b.x;
    final cbY = c.y - b.y;

    final dot = (abX * cbX) + (abY * cbY);
    final magAB = sqrt(abX * abX + abY * abY);
    final magCB = sqrt(cbX * cbX + cbY * cbY);

    if (magAB == 0 || magCB == 0) return null;

    final cosAngle = (dot / (magAB * magCB)).clamp(-1.0, 1.0);
    return acos(cosAngle) * (180 / pi);
  }
}

/// Pairs an angle reading with the average landmark confidence it was
/// computed from, so callers can pick the more trustworthy side instead
/// of blindly averaging left and right.
class _AngleReading {
  final double angle;
  final double confidence;
  const _AngleReading(this.angle, this.confidence);
}