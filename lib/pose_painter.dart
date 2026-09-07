import 'package:flutter/material.dart';
import 'package:google_mlkit_pose_detection/google_mlkit_pose_detection.dart';

class PosePainter extends CustomPainter {
  final Pose pose;
  final Size imageSize;
  final bool isFrontCamera;

  PosePainter(this.pose, this.imageSize, this.isFrontCamera);

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4.0
      ..color = Colors.greenAccent;

    final dotPaint = Paint()
      ..style = PaintingStyle.fill
      ..color = Colors.white;

    // Helper to translate ML Kit image coordinates to Flutter screen coordinates
    Offset translateX(double x, double y) {
      double scaleX = size.width / imageSize.height; // Note: Image dimensions are flipped in portrait
      double scaleY = size.height / imageSize.width;
      
      double scaledX = x * scaleX;
      double scaledY = y * scaleY;

      // If front camera, mirror the X axis
      if (isFrontCamera) {
        scaledX = size.width - scaledX;
      }
      return Offset(scaledX, scaledY);
    }

    // Draw joints
    for (final landmark in pose.landmarks.values) {
      if (landmark.likelihood > 0.5) {
        canvas.drawCircle(translateX(landmark.x, landmark.y), 5, dotPaint);
      }
    }

    // Helper to draw lines between joints
    void drawLine(PoseLandmarkType type1, PoseLandmarkType type2) {
      final landmark1 = pose.landmarks[type1];
      final landmark2 = pose.landmarks[type2];
      if (landmark1 != null && landmark2 != null && 
          landmark1.likelihood > 0.5 && landmark2.likelihood > 0.5) {
        canvas.drawLine(
          translateX(landmark1.x, landmark1.y),
          translateX(landmark2.x, landmark2.y),
          paint,
        );
      }
    }

    // Draw the core push-up skeleton (Arms, Torso, Legs)
    drawLine(PoseLandmarkType.leftShoulder, PoseLandmarkType.rightShoulder);
    drawLine(PoseLandmarkType.leftShoulder, PoseLandmarkType.leftElbow);
    drawLine(PoseLandmarkType.leftElbow, PoseLandmarkType.leftWrist);
    drawLine(PoseLandmarkType.rightShoulder, PoseLandmarkType.rightElbow);
    drawLine(PoseLandmarkType.rightElbow, PoseLandmarkType.rightWrist);
    
    drawLine(PoseLandmarkType.leftShoulder, PoseLandmarkType.leftHip);
    drawLine(PoseLandmarkType.rightShoulder, PoseLandmarkType.rightHip);
    drawLine(PoseLandmarkType.leftHip, PoseLandmarkType.rightHip);
    
    drawLine(PoseLandmarkType.leftHip, PoseLandmarkType.leftAnkle);
    drawLine(PoseLandmarkType.rightHip, PoseLandmarkType.rightAnkle);
  }

  @override
  bool shouldRepaint(covariant PosePainter oldDelegate) {
    return oldDelegate.pose != pose;
  }
}