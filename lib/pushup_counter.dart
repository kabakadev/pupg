// lib/pushup_counter.dart
// STUB FILE: Updated to match the exact API expected by camera_view.dart

enum FormQuality {
  good,
  lowConfidence,
  hipsSagging,
  hipsPiked,
  unknown,
}

enum RepState {
  up,
  down,
  mid,
}

class PoseFrameResult {
  final FormQuality form;
  final RepState state;
  final double? elbowAngle;
  final double? bodyAngle;
  final int totalReps;

  PoseFrameResult({
    required this.form,
    required this.state,
    this.elbowAngle,
    this.bodyAngle,
    this.totalReps = 0,
  });
}

class PushUpCounter {
  int _reps = 0;

  int get totalReps => _reps;

  void reset() {
    _reps = 0;
  }

  // Stub method to match what camera_view.dart expects to call
  PoseFrameResult processPose(dynamic pose) {
    // Return a dummy result for now so the app compiles and runs
    return PoseFrameResult(
      form: FormQuality.good,
      state: RepState.up,
      elbowAngle: 150.0,
      bodyAngle: 175.0,
      totalReps: _reps,
    );
  }
}