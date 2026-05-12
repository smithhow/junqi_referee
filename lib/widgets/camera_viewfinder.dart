import 'package:camera/camera.dart';
import 'package:flutter/material.dart';

/// Simple camera preview widget that fills the available space.
class CameraViewfinder extends StatelessWidget {
  final CameraController controller;

  const CameraViewfinder({super.key, required this.controller});

  @override
  Widget build(BuildContext context) {
    if (!controller.value.isInitialized) {
      return const Center(child: Text('摄像头初始化中…'));
    }

    return ClipRect(
      child: SizedBox(
        width: MediaQuery.of(context).size.width,
        height: MediaQuery.of(context).size.height,
        child: FittedBox(
          fit: BoxFit.cover,
          child: SizedBox(
            width: controller.value.previewSize?.width ?? 640,
            height: controller.value.previewSize?.height ?? 480,
            child: CameraPreview(controller),
          ),
        ),
      ),
    );
  }
}
