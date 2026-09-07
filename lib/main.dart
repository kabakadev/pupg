import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';
import 'camera_view.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const PUPGApp());
}

class PUPGApp extends StatelessWidget {
  const PUPGApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'PUPG MVP',
      theme: ThemeData.dark(useMaterial3: true).copyWith(
        scaffoldBackgroundColor: Colors.black,
      ),
      home: const PermissionHandlerScreen(),
    );
  }
}

class PermissionHandlerScreen extends StatefulWidget {
  const PermissionHandlerScreen({super.key});

  @override
  State<PermissionHandlerScreen> createState() => _PermissionHandlerScreenState();
}

class _PermissionHandlerScreenState extends State<PermissionHandlerScreen> {
  bool _granted = false;

  @override
  void initState() {
    super.initState();
    _requestPermission();
  }

  Future<void> _requestPermission() async {
    final status = await Permission.camera.request();
    if (status.isGranted) {
      setState(() => _granted = true);
    } else {
      // Handle denied state gracefully
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Camera permission is required to count reps.')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_granted) {
      return Scaffold(
        body: Center(
          child: ElevatedButton(
            onPressed: _requestPermission,
            child: const Text('Grant Camera Permission'),
          ),
        ),
      );
    }
    return const CameraView();
  }
}