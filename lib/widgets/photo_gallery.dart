import 'dart:io';
import 'package:flutter/material.dart';
import '../models/debug_overlay.dart';
import '../services/camera_service.dart';
import '../services/detection_controller.dart';

/// 照片画廊工具：调试照片、拍摄记录、战争历史照片的弹窗显示。
///
/// 所有方法均为纯静态，不依赖 HomeScreen 状态。
class PhotoGallery {
  PhotoGallery._();

  /// 显示调试照片（9宫格形式，每张可点击放大）
  static Future<void> showDebugPhotos(
    BuildContext context,
    List<String> debugPhotos,
    List<DebugOverlay> debugOverlays,
    CameraService camera,
  ) async {
    if (debugPhotos.isEmpty) return;

    try { await camera.turnOff(); } catch (_) {}

    final labelMap = {for (final o in debugOverlays) o.path: o.label};

    await showDialog(
      context: context,
      barrierDismissible: true,
      builder: (ctx) => AlertDialog(
        title: const Text('调试：实际拍摄照片\n(点击查看大图)'),
        content: SizedBox(
          width: double.maxFinite,
          child: GridView.builder(
            shrinkWrap: true,
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 3,
              crossAxisSpacing: 4,
              mainAxisSpacing: 4,
            ),
            itemCount: debugPhotos.length,
            itemBuilder: (context, index) {
              final path = debugPhotos[index];
              final isDebug = path.endsWith('.png');
              final label = labelMap[path];
              return GestureDetector(
                onTap: () {
                  showDialog(
                    context: context,
                    builder: (ctx2) => Dialog(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Image.file(File(path), fit: BoxFit.contain),
                          if (label != null)
                            Padding(
                              padding: const EdgeInsets.only(top: 4),
                              child: Text(label,
                                style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold)),
                            ),
                          Text(isDebug ? '调试图 (点击关闭)' : '第${index + 1}张 (点击关闭)',
                            style: const TextStyle(fontSize: 14)),
                          TextButton(
                            onPressed: () => Navigator.pop(ctx2),
                            child: const Text('关闭'),
                          ),
                        ],
                      ),
                    ),
                  );
                },
                child: Column(
                  children: [
                    Expanded(
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          ClipRRect(
                            borderRadius: BorderRadius.circular(8),
                            child: Container(
                              decoration: isDebug
                                  ? BoxDecoration(
                                      border: Border.all(color: Colors.greenAccent, width: 3),
                                      borderRadius: BorderRadius.circular(8),
                                    )
                                  : null,
                              child: Image.file(
                                File(path),
                                fit: BoxFit.cover,
                                errorBuilder: (_, __, ___) => const Center(
                                  child: Icon(Icons.broken_image, color: Colors.grey),
                                ),
                              ),
                            ),
                          ),
                          if (isDebug)
                            Positioned(
                              top: 4, left: 4,
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                                decoration: BoxDecoration(
                                  color: Colors.greenAccent.withValues(alpha: 0.85),
                                  borderRadius: BorderRadius.circular(4),
                                ),
                                child: Text(
                                  label ?? '调试',
                                  style: const TextStyle(
                                    color: Colors.black, fontSize: 10, fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    Text(
                      isDebug ? (label ?? '调试图') : '原图',
                      style: TextStyle(
                        fontSize: 12,
                        color: isDebug ? Colors.green : Colors.amber,
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  /// 获取照片标签（带 OCR 识别标记）
  static String getPhotoLabel(int index,
      {required bool hasReference, required bool hasDetection}) {
    int i = index;
    if (hasReference) {
      if (i == 0) return '📷 样板（净空）';
      i--;
    }
    if (hasDetection) {
      if (i == 0) return '🔍 检测帧';
      i--;
    }
    if (i >= 0 && i < 3) {
      return '📸 OCR照片${i + 1}';
    }
    return '照片${index + 1}';
  }

  /// 获取照片的注释信息
  static String getPhotoAnnotation(int index,
      {required bool hasReference, required bool hasDetection,
       double? lastDarkPixelRatio}) {
    int i = index;
    if (hasReference) {
      if (i == 0) return '净空样板';
      i--;
    }
    if (hasDetection) {
      if (i == 0) {
        if (lastDarkPixelRatio != null) {
          return '变化率 ${(lastDarkPixelRatio * 100).toStringAsFixed(0)}%';
        }
        return '检测帧';
      }
      i--;
    }
    return '';
  }

  /// 显示所有调试照片（参考帧 + 检测帧 + OCR照片）
  static Future<void> showAllDebugPhotos(
    BuildContext context,
    DetectionController controller,
    List<String> debugPhotos,
    ValueNotifier<int> pageNotifier,
  ) async {
    pageNotifier.value = 0;
    final allPhotos = <String>[];
    if (controller.referenceFramePath != null) {
      allPhotos.add(controller.referenceFramePath!);
    }
    if (controller.lastDetectionFrame != null) {
      allPhotos.add(controller.lastDetectionFrame!);
    }
    allPhotos.addAll(debugPhotos);

    if (allPhotos.isEmpty) {
      await showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('相册'),
          content: const Text('暂无照片'),
          actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('关闭'))],
        ),
      );
      return;
    }

    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('🖼 拍摄记录 (${controller.detectionTiming ?? "--"})'),
        content: SizedBox(
          width: double.maxFinite,
          height: MediaQuery.of(context).size.height * 0.65,
          child: GridView.builder(
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 2,
              crossAxisSpacing: 6,
              mainAxisSpacing: 6,
              childAspectRatio: 0.8,
            ),
            itemCount: allPhotos.length,
            itemBuilder: (BuildContext context, int index) {
              final hasRef = controller.referenceFramePath != null;
              final hasDet = controller.lastDetectionFrame != null;
              final label = getPhotoLabel(index, hasReference: hasRef, hasDetection: hasDet);
              final annotation = getPhotoAnnotation(index,
                  hasReference: hasRef, hasDetection: hasDet,
                  lastDarkPixelRatio: controller.lastDarkPixelRatio);
              return GestureDetector(
                onTap: () => showPhotoSwipeGallery(
                    context, allPhotos, index, controller, pageNotifier),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: Image.file(
                        File(allPhotos[index]),
                        fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) => Container(
                          color: Colors.grey[200],
                          child: const Center(child: Icon(Icons.broken_image)),
                        ),
                      ),
                    ),
                    Positioned(
                      left: 0, right: 0, bottom: 0,
                      child: Container(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.bottomCenter,
                            end: Alignment.topCenter,
                            colors: [Colors.black.withValues(alpha: 0.7), Colors.transparent],
                          ),
                          borderRadius: const BorderRadius.only(
                            bottomLeft: Radius.circular(8),
                            bottomRight: Radius.circular(8),
                          ),
                        ),
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(label,
                              style: const TextStyle(color: Colors.white, fontSize: 12,
                                  fontWeight: FontWeight.bold)),
                            if (annotation.isNotEmpty)
                              Text(annotation,
                                style: const TextStyle(color: Colors.yellow, fontSize: 11)),
                          ],
                        ),
                      ),
                    ),
                    Positioned(
                      top: 4, right: 4,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.5),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          '${index + 1}',
                          style: const TextStyle(color: Colors.white, fontSize: 11),
                        ),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  /// 显示本次战争所有拍摄的照片
  static Future<void> showWarPhotos(
    BuildContext context,
    List<String> allDebugPhotos,
    DetectionController controller,
    ValueNotifier<int> pageNotifier,
  ) async {
    if (allDebugPhotos.isEmpty) {
      await showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('战争照片'),
          content: const Text('暂无照片'),
          actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('关闭'))],
        ),
      );
      return;
    }

    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('战争历史照片 (共${allDebugPhotos.length}张)'),
        content: SizedBox(
          width: double.maxFinite,
          height: MediaQuery.of(context).size.height * 0.65,
          child: GridView.builder(
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 3,
              crossAxisSpacing: 4,
              mainAxisSpacing: 4,
            ),
            itemCount: allDebugPhotos.length,
            itemBuilder: (context, index) {
              return GestureDetector(
                onTap: () => showPhotoSwipeGallery(
                    context, allDebugPhotos, index, controller, pageNotifier),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(6),
                      child: Image.file(
                        File(allDebugPhotos[index]),
                        fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) => Container(
                          color: Colors.grey[200],
                          child: const Center(child: Icon(Icons.broken_image)),
                        ),
                      ),
                    ),
                    Positioned(
                      right: 4, bottom: 4,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.6),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          '${index + 1}',
                          style: const TextStyle(color: Colors.white, fontSize: 11),
                        ),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  /// 左右滑动查看照片大图（PageView）
  static void showPhotoSwipeGallery(
    BuildContext context,
    List<String> allPhotos,
    int initialIndex,
    DetectionController controller,
    ValueNotifier<int> pageNotifier,
  ) {
    if (allPhotos.isEmpty) return;

    final safeIndex = initialIndex.clamp(0, allPhotos.length - 1);
    final hasRef = controller.referenceFramePath != null;
    final hasDet = controller.lastDetectionFrame != null;

    pageNotifier.value = safeIndex;

    showDialog(
      context: context,
      builder: (ctx2) => Dialog(
        insetPadding: const EdgeInsets.all(8),
        child: SizedBox(
          width: double.infinity,
          height: MediaQuery.of(context).size.height * 0.85,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                child: Row(
                  children: [
                    Expanded(
                      child: ValueListenableBuilder<int>(
                        valueListenable: pageNotifier,
                        builder: (_, page, __) {
                          final safePage = page.clamp(0, allPhotos.length - 1);
                          final label = safePage >= 0 && safePage < allPhotos.length
                              ? getPhotoLabel(safePage, hasReference: hasRef, hasDetection: hasDet)
                              : '';
                          final annotation = safePage >= 0 && safePage < allPhotos.length
                              ? getPhotoAnnotation(safePage,
                                  hasReference: hasRef, hasDetection: hasDet,
                                  lastDarkPixelRatio: controller.lastDarkPixelRatio)
                              : '';
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(label,
                                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
                              if (annotation.isNotEmpty)
                                Text(annotation,
                                  style: const TextStyle(color: Colors.grey, fontSize: 13)),
                            ],
                          );
                        },
                      ),
                    ),
                    Text('${safeIndex + 1} / ${allPhotos.length}',
                      style: const TextStyle(color: Colors.grey)),
                    const SizedBox(width: 8),
                    IconButton(
                      icon: const Icon(Icons.close),
                      onPressed: () {
                        pageNotifier.value = 0;
                        Navigator.pop(ctx2);
                      },
                    ),
                  ],
                ),
              ),
              Expanded(
                child: PageView.builder(
                  controller: PageController(initialPage: safeIndex),
                  onPageChanged: (p) => pageNotifier.value = p,
                  itemCount: allPhotos.length,
                  itemBuilder: (_, i) {
                    final photoPath = i < allPhotos.length ? allPhotos[i] : null;
                    if (photoPath == null) return const SizedBox.shrink();
                    return InteractiveViewer(
                      minScale: 1.0,
                      maxScale: 4.0,
                      child: Center(
                        child: Image.file(
                          File(photoPath),
                          fit: BoxFit.contain,
                          errorBuilder: (_, __, ___) => const Center(
                            child: Icon(Icons.broken_image, size: 64, color: Colors.grey),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
