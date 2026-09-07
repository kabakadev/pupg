import 'dart:io';
import 'dart:typed_data';
import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_mlkit_commons/google_mlkit_commons.dart';
import 'package:google_mlkit_pose_detection/google_mlkit_pose_detection.dart';
import 'package:pupg/pushup_counter.dart';
import 'pose_painter.dart';

// Orientation compensation map for Android
const Map<DeviceOrientation, int> _orientations = {
  DeviceOrientation.portraitUp: 0,
  DeviceOrientation.landscapeLeft: 90,
  DeviceOrientation.portraitDown: 180,
  DeviceOrientation.landscapeRight: 270,
};

class CameraView extends StatefulWidget {
  const CameraView({super.key});

  @override
  State<CameraView> createState() => _CameraViewState();
}

class _CameraViewState extends State<CameraView> {
  CameraController? _controller;
  List<CameraDescription> _cameras = [];
  int _cameraIndex = 0;

  final PoseDetector _poseDetector = PoseDetector(options: PoseDetectorOptions());
  final PushUpCounter _counter = PushUpCounter();
  
  bool _isProcessing = false;
  int _frameThrottler = 0;

  // State variables for UI
  Pose? _currentPose;
  PoseFrameResult? _latestResult;

  @override
  void initState() {
    super.initState();
    _initCameras();
  }

  Future<void> _initCameras() async {
    _cameras = await availableCameras();
    // Default to front camera if available
    _cameraIndex = _cameras.indexWhere((c) => c.lensDirection == CameraLensDirection.front);
    if (_cameraIndex == -1 && _cameras.isNotEmpty) _cameraIndex = 0;
    
    _startCamera();
  }

  Future<void> _startCamera() async {
    if (_cameras.isEmpty) return;

    final camera = _cameras[_cameraIndex];
    _controller = CameraController(
      camera,
      ResolutionPreset.medium,
      enableAudio: false,
      // Revert to yuv420 to guarantee 3 planes, then convert manually to NV21
      // to bypass Xiaomi/vendor-specific NV21 quirks.
      imageFormatGroup: Platform.isAndroid ? ImageFormatGroup.yuv420 : ImageFormatGroup.bgra8888,
    );

    await _controller!.initialize();
    if (!mounted) return;

    _controller!.startImageStream(_processCameraImage);
    setState(() {});
  }

  void _toggleCamera() async {
    if (_cameras.length < 2) return;
    await _controller?.stopImageStream();
    await _controller?.dispose();
    _cameraIndex = (_cameraIndex + 1) % _cameras.length;
    _startCamera();
  }

  Future<void> _processCameraImage(CameraImage image) async {
    // Debug line to confirm plane count and format
    debugPrint('planes: ${image.planes.length}, format group raw: ${image.format.raw}');

    _frameThrottler++;
    // Throttling: Only process 1 out of every 5 frames (~6 fps processing)
    if (_frameThrottler % 5 != 0) return;
    if (_isProcessing) return;
    _isProcessing = true;

    final inputImage = _inputImageFromCameraImage(image);
    if (inputImage == null) {
      _isProcessing = false;
      return;
    }

    try {
      final poses = await _poseDetector.processImage(inputImage);
      
      // VISIBILITY CHECK: Tells us if frames are reaching ML Kit or silently dropping
      debugPrint('Frame processed. Poses found: ${poses.length}');
      
      // Guard against empty pose list (no person detected)
      if (poses.isNotEmpty) {
        final pose = poses.first; // We only care about one person
        final result = _counter.processPose(pose);
        
        if (mounted) {
          setState(() {
            _currentPose = pose;
            if (result != null) _latestResult = result;
          });
        }
      }
    } catch (e) {
      debugPrint('Error processing pose: $e');
    } finally {
      _isProcessing = false;
    }
  }

  // --- MANUAL YUV420 TO NV21 CONVERSION ---
  // Bypasses vendor-specific quirks (e.g., Xiaomi) by building the NV21 buffer ourselves.
  Uint8List _yuv420ToNv21(CameraImage image) {
    final int width = image.width;
    final int height = image.height;

    final Plane yPlane = image.planes[0];
    final Plane uPlane = image.planes[1];
    final Plane vPlane = image.planes[2];

    final int ySize = width * height;
    final Uint8List nv21 = Uint8List(ySize + (width * height ~/ 2));

    // Copy Y plane row by row — bytesPerRow can be larger than width due to padding
    int offset = 0;
    for (int row = 0; row < height; row++) {
      final int rowStart = row * yPlane.bytesPerRow;
      nv21.setRange(offset, offset + width, yPlane.bytes, rowStart);
      offset += width;
    }

    // Interleave V and U into NV21's VU order for each 2x2 chroma block.
    final int uPixelStride = uPlane.bytesPerPixel ?? 1;
    final int vPixelStride = vPlane.bytesPerPixel ?? 1;

    int uvIndex = ySize;
    for (int row = 0; row < height ~/ 2; row++) {
      final int uRowStart = row * uPlane.bytesPerRow;
      final int vRowStart = row * vPlane.bytesPerRow;
      for (int col = 0; col < width ~/ 2; col++) {
        final int uIndex = uRowStart + col * uPixelStride;
        final int vIndex = vRowStart + col * vPixelStride;
        nv21[uvIndex++] = vPlane.bytes[vIndex]; // V first
        nv21[uvIndex++] = uPlane.bytes[uIndex]; // then U
      }
    }

    return nv21;
  }

  InputImage? _inputImageFromCameraImage(CameraImage image) {
    final camera = _cameras[_cameraIndex];
    final sensorOrientation = camera.sensorOrientation;
    InputImageRotation? rotation;

    if (Platform.isIOS) {
      rotation = InputImageRotationValue.fromRawValue(sensorOrientation);
    } else if (Platform.isAndroid) {
      var rotationCompensation = _orientations[_controller!.value.deviceOrientation];
      if (rotationCompensation == null) return null;

      if (camera.lensDirection == CameraLensDirection.front) {
        rotationCompensation = (sensorOrientation + rotationCompensation) % 360;
      } else {
        rotationCompensation = (sensorOrientation - rotationCompensation + 360) % 360;
      }
      rotation = InputImageRotationValue.fromRawValue(rotationCompensation);
    }
    
    if (rotation == null) return null;

    if (Platform.isAndroid) {
      // Manually convert YUV420 to NV21 to bypass vendor-specific quirks
      final nv21Bytes = _yuv420ToNv21(image);
      return InputImage.fromBytes(
        bytes: nv21Bytes,
        metadata: InputImageMetadata(
          size: Size(image.width.toDouble(), image.height.toDouble()),
          rotation: rotation,
          format: InputImageFormat.nv21,
          bytesPerRow: image.width, // our hand-built NV21 buffer has no row padding
        ),
      );
    } else {
      final plane = image.planes.first;
      return InputImage.fromBytes(
        bytes: plane.bytes,
        metadata: InputImageMetadata(
          size: Size(image.width.toDouble(), image.height.toDouble()),
          rotation: rotation,
          format: InputImageFormat.bgra8888,
          bytesPerRow: plane.bytesPerRow,
        ),
      );
    }
  }
  // ----------------------------------------

  @override
  void dispose() {
    _controller?.stopImageStream();
    _controller?.dispose();
    _poseDetector.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_controller == null || !_controller!.value.isInitialized) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    return Scaffold(
      body: Stack(
        fit: StackFit.expand,
        children: [
          // 1. Camera Preview
          CameraPreview(_controller!),
          
          // 2. Skeleton Overlay (Scaled to match the camera preview)
          if (_currentPose != null)
            CustomPaint(
              painter: PosePainter(
                _currentPose!,
                _controller!.value.previewSize!,
                _cameras[_cameraIndex].lensDirection == CameraLensDirection.front,
              ),
            ),

          // 3. UI Layer (Form Warning Banner)
          if (_latestResult != null && _latestResult!.form != FormQuality.good && _latestResult!.form != FormQuality.lowConfidence)
            Positioned(
              top: 60,
              left: 20,
              right: 20,
              child: Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.redAccent.withOpacity(0.9),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  _latestResult!.form == FormQuality.hipsSagging 
                      ? 'WARNING: Hips Sagging! Keep your core tight.' 
                      : 'WARNING: Hips Piking! Lower your back.',
                  style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
                  textAlign: TextAlign.center,
                ),
              ),
            ),

          // 4. Rep Counter & State UI
          Positioned(
            bottom: 40,
            left: 20,
            right: 20,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                // Rep Count
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('REPS', style: TextStyle(color: Colors.white70, fontSize: 16)),
                    Text(
                      '${_latestResult?.totalReps ?? 0}',
                      style: const TextStyle(color: Colors.white, fontSize: 64, fontWeight: FontWeight.bold, height: 1.0),
                    ),
                    Text(
                      'State: ${_latestResult?.state.name.toUpperCase() ?? 'UP'}',
                      style: TextStyle(
                        color: _latestResult?.state.name == 'down' ? Colors.greenAccent : Colors.orangeAccent, 
                        fontSize: 18, 
                        fontWeight: FontWeight.bold
                      ),
                    )
                  ],
                ),
                // Camera Toggle
                FloatingActionButton(
                  backgroundColor: Colors.white24,
                  onPressed: _toggleCamera,
                  child: const Icon(Icons.flip_camera_ios, color: Colors.white),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}