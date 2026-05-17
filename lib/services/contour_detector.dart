import 'dart:io';
import 'dart:ui';
import 'package:flutter/foundation.dart';

/// 参数扫描配置
class ScanParams {
  /// 行/列差异比例阈值 (默认0.35)
  final double rowDiffRatioThreshold;
  /// 差异格子数最小值 (默认25)
  final int diffThreshold;
  /// 区域面积最小值 (默认1300)
  final int areaThreshold;
  /// 覆盖行/列比例最小值 (默认0.30)
  final double coverageThreshold;
  /// hasTwoSimilarRegions判断的区域最小面积 (默认15000)
  final int regionMinArea;
  /// 最小区域过滤 (默认3000)
  final int minRegionFilter;

  const ScanParams({
    this.rowDiffRatioThreshold = 0.30,
    this.diffThreshold = 18,  // 降低到18更容易检测到
    this.areaThreshold = 1300,
    this.coverageThreshold = 0.25,
    this.regionMinArea = 15000,
    this.minRegionFilter = 3000,
  });

  /// 生成测试参数网格
  static List<ScanParams> generateGrid() {
    final List<ScanParams> params = [];
    // 测试不同组合
    for (final diff in [15, 18, 20, 22, 25]) {
      for (final area in [1000, 1300, 1600, 2000]) {
        for (final coverage in [0.25, 0.30, 0.35]) {
          for (final ratio in [0.30, 0.35, 0.40]) {
            params.add(ScanParams(
              diffThreshold: diff,
              areaThreshold: area,
              coverageThreshold: coverage,
              rowDiffRatioThreshold: ratio,
            ));
          }
        }
      }
    }
    return params;
  }

  String toDebugString() =>
    'diff=$diffThreshold, area=$areaThreshold, coverage=$coverageThreshold, ratio=$rowDiffRatioThreshold';
}

/// 单个暗区域
class DarkRegion {
  final int x, y, width, height;
  final int area;
  
  DarkRegion({
    required this.x,
    required this.y,
    required this.width,
    required this.height,
    required this.area,
  });
}

/// 轮廓检测结果
class ContourDetection {
  final double darkPixelRatio; // 暗像素占比
  final double baselineDarkRatio; // 基准暗像素占比
  final DateTime timestamp;
  final double changeAmount; // 变化量（不再使用，改用轮廓检测）
  final int regionCount; // 检测到的暗区域数量
  final List<DarkRegion> regions; // 暗区域列表
  final int rectangleCount; // 检测到的矩形数量

  ContourDetection({
    required this.darkPixelRatio,
    required this.baselineDarkRatio,
    required this.timestamp,
    required this.changeAmount,
    this.regionCount = 0,
    this.regions = const [],
    this.rectangleCount = 0,
  });

  /// 是否检测到两个大小相近的暗区域（棋子）
  /// 条件：找到至少2个暗区域，面积比例 < 3倍
  bool get hasTwoSimilarRegions {
    if (regions.length < 2) return false;
    
    final r1 = regions[0];
    final r2 = regions[1];
    
    // 面积比例 < 2.5倍（更严格）
    final areaRatio = r1.area > r2.area ? r1.area / r2.area : r2.area / r1.area;
    if (areaRatio > 2.5) return false;
    
    // 每个区域面积不能太小（提高到15000，减少误报）
    if (r1.area < 15000 || r2.area < 15000) return false;
    
    return true;
  }
}

/// 轮廓检测器 - 基于图像亮度变化检测棋子
/// 原理：棋子放在镜头上时，画面亮度发生变化
class ContourDetector {
  double? _baselineDarkRatio;
  int? _frameCount; // 跳过前几帧，等待相机稳定
  
  /// 当前使用的扫描参数（用于参数扫描）
  ScanParams _params = const ScanParams();
  
  /// 设置扫描参数
  void setParams(ScanParams params) {
    _params = params;
    debugPrint('ContourDetector: params set to ${params.toDebugString()}');
  }
  
  /// 重置为默认参数
  void resetParams() {
    _params = const ScanParams();
    debugPrint('ContourDetector: params reset to default');
  }
  
  /// 获取当前参数
  ScanParams get currentParams => _params;
  
  /// 从图像文件检测棋子
  /// 原理：检测画面中的矩形区域（棋子轮廓）
  Future<ContourDetection?> detectFromPath(String imagePath) async {
    try {
      final file = File(imagePath);
      if (!await file.exists()) {
        debugPrint('ContourDetector: file not exists: $imagePath');
        return null;
      }

      final bytes = await file.readAsBytes();
      final codec = await instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      final image = frame.image;

      final byteData = await image.toByteData(format: ImageByteFormat.rawRgba);
      if (byteData == null) {
        debugPrint('ContourDetector: byteData is null');
        return null;
      }

      final buffer = byteData.buffer.asUint8List();
      final width = image.width;
      final height = image.height;

      debugPrint('ContourDetector: image size ${width}x$height, processing...');

      // 计算暗像素占比（备用）
      final darkRatio = _calculateDarkPixelRatio(buffer, width, height);

      // 跳过前3帧，等待相机稳定
      _frameCount = (_frameCount ?? 0) + 1;
      if (_frameCount! <= 3) {
        return ContourDetection(
          darkPixelRatio: darkRatio,
          baselineDarkRatio: darkRatio,
          timestamp: DateTime.now(),
          changeAmount: 0,
          regionCount: 0,
          regions: [],
          rectangleCount: 0,
        );
      }

      // 检测矩形区域（棋子轮廓）
      final rectRegions = _detectRectangularRegions(buffer, width, height);
      debugPrint('ContourDetector: found ${rectRegions.length} rectangular regions');

      // 过滤太小的区域（面积至少3000像素，降低要求）
      final filteredRegions = rectRegions.where((r) => r.area > 3000).toList();
      filteredRegions.sort((a, b) => b.area.compareTo(a.area));
      
      // 不再判断矩形，只要区域够大就行
      final rectangleCount = filteredRegions.length; // 简化：所有区域都算矩形
      
      debugPrint('ContourDetector: filtered ${filteredRegions.length} regions');

      return ContourDetection(
        darkPixelRatio: darkRatio,
        baselineDarkRatio: darkRatio,
        timestamp: DateTime.now(),
        changeAmount: 0, // 不再使用
        regionCount: filteredRegions.length,
        regions: filteredRegions,
        rectangleCount: rectangleCount,
      );
    } catch (e, st) {
      debugPrint('ContourDetector detectFromPath error: $e\n$st');
      return null;
    }
  }

  /// 检测矩形区域（棋子轮廓）
  /// 思路：将图像分成网格，检测暗区域，找出接近正方形的区域
  List<DarkRegion> _detectRectangularRegions(Uint8List buffer, int width, int height) {
    const gridSize = 50; // 每格50像素
    final cols = width ~/ gridSize;
    final rows = height ~/ gridSize;
    
    // 计算每个格子的平均亮度
    final gridBrightness = List.generate(rows, (_) => List.filled(cols, 255));
    
    for (int row = 0; row < rows; row++) {
      for (int col = 0; col < cols; col++) {
        int sum = 0;
        int count = 0;
        
        // 采样计算（每4个像素取1个）
        for (int py = row * gridSize; py < (row + 1) * gridSize && py < height; py += 4) {
          for (int px = col * gridSize; px < (col + 1) * gridSize && px < width; px += 4) {
            final idx = (py * width + px) * 4;
            if (idx + 2 < buffer.length) {
              final r = buffer[idx];
              final g = buffer[idx + 1];
              final b = buffer[idx + 2];
              sum += (r + g + b) ~/ 3;
              count++;
            }
          }
        }
        
        gridBrightness[row][col] = count > 0 ? sum ~/ count : 255;
      }
    }
    
    // 计算全局平均亮度
    int totalBrightness = 0;
    int totalCells = 0;
    for (int row = 0; row < rows; row++) {
      for (int col = 0; col < cols; col++) {
        totalBrightness += gridBrightness[row][col];
        totalCells++;
      }
    }
    final avgBrightness = totalCells > 0 ? totalBrightness ~/ totalCells : 255;
    
    // 阈值：与平均亮度差异超过40%的都算异常区域（可能是棋子）
    final threshold = (avgBrightness * 0.6).toInt();
    final brightThreshold = (avgBrightness * 1.4).toInt();
    debugPrint('ContourDetector: avgBrightness=$avgBrightness, dark<$threshold, bright>$brightThreshold');
    
    // 标记与背景不同的格子（暗的或亮的）
    final isDifferent = List.generate(rows, (row) => 
      List.generate(cols, (col) {
        final b = gridBrightness[row][col];
        return b < threshold || b > brightThreshold; // 棋子可能比背景暗也可能亮
      }));
    
    // 简单的连通区域检测 - 合并相邻差异格子
    // 使用简化的行扫描方法：统计每行、每列的差异格子比例
    final rowDiffRatio = List.generate(rows, (row) {
      int diffCount = 0;
      for (int col = 0; col < cols; col++) {
        if (isDifferent[row][col]) diffCount++;
      }
      return diffCount / cols;
    });
    
    final colDiffRatio = List.generate(cols, (col) {
      int diffCount = 0;
      for (int row = 0; row < rows; row++) {
        if (isDifferent[row][col]) diffCount++;
      }
      return diffCount / rows;
    });
    
    // 找出差异明显的行/列（使用参数）
    final diffRows = <int>[];
    final diffCols = <int>[];
    
    for (int i = 0; i < rows; i++) {
      if (rowDiffRatio[i] > _params.rowDiffRatioThreshold) diffRows.add(i);
    }
    for (int i = 0; i < cols; i++) {
      if (colDiffRatio[i] > _params.rowDiffRatioThreshold) diffCols.add(i);
    }
    
    debugPrint('ContourDetector: diff rows=${diffRows.length}, diff cols=${diffCols.length}');
    
    // 检查差异区域是否分布在画面多个位置（不只是集中在一点）
    // 计算差异行的范围（最大-最小），应该覆盖较大区域
    final rowSpan = diffRows.isNotEmpty ? diffRows.last - diffRows.first : 0;
    final colSpan = diffCols.isNotEmpty ? diffCols.last - diffCols.first : 0;
    final rowCoverage = rowSpan / rows;  // 覆盖行数比例
    final colCoverage = colSpan / cols;  // 覆盖列数比例
    
    debugPrint('ContourDetector: rowSpan=$rowSpan(${(rowCoverage*100).toStringAsFixed(1)}%), colSpan=$colSpan(${(colCoverage*100).toStringAsFixed(1)}%)');
    
    // 差异行/列必须覆盖至少指定比例的画面（使用参数）
    if (rowCoverage < _params.coverageThreshold || colCoverage < _params.coverageThreshold) {
      debugPrint('ContourDetector: coverage too low, skipping');
      return [];
    }
    
    // 使用参数：diff≥N, area≥M（由ScanParams控制）
    if (diffRows.length >= _params.diffThreshold && diffCols.length >= _params.diffThreshold) {
      // 计算差异区域的中心位置
      final avgRow = diffRows.reduce((a, b) => a + b) ~/ diffRows.length;
      final avgCol = diffCols.reduce((a, b) => a + b) ~/ diffCols.length;
      
      debugPrint('ContourDetector: diff=${diffRows.length}/${diffCols.length}, center=($avgRow, $avgCol)');
      
      // 按中心点分割：左上vs右下
      final midRow = rows ~/ 2;
      final midCol = cols ~/ 2;
      
      // 如果中心点偏离中点，说明两个棋子可能不在对称位置
      // 此时尝试另一种分法：按行/列的中位数分割
      final splitRow = diffRows[diffRows.length ~/ 2]; // 行中位数
      final splitCol = diffCols[diffCols.length ~/ 2]; // 列中位数
      
      // 区域1：行小于分割点，列小于分割点
      final r1Rows = diffRows.where((r) => r < splitRow).length;
      final r1Cols = diffCols.where((c) => c < splitCol).length;
      // 区域2：行大于等于分割点，列大于等于分割点
      final r2Rows = diffRows.where((r) => r >= splitRow).length;
      final r2Cols = diffCols.where((c) => c >= splitCol).length;
      
      final area1 = r1Rows * r1Cols * gridSize * gridSize;
      final area2 = r2Rows * r2Cols * gridSize * gridSize;
      
      // 检查是否两个区域都有足够面积（使用参数）
      if (area1 > _params.areaThreshold && area2 > _params.areaThreshold) {
        debugPrint('ContourDetector: split by median, area1=$area1, area2=$area2');
        return [
          DarkRegion(x: 0, y: 0, width: r1Cols * gridSize, height: r1Rows * gridSize, area: area1),
          DarkRegion(x: r1Cols * gridSize, y: r1Rows * gridSize, width: r2Cols * gridSize, height: r2Rows * gridSize, area: area2),
        ];
      }
      
      // 如果上面的方法失败，尝试老方法（按中点）
      final region1Rows = diffRows.where((r) => r < midRow).length;
      final region1Cols = diffCols.where((c) => c < midCol).length;
      final region2Rows = diffRows.where((r) => r >= midRow).length;
      final region2Cols = diffCols.where((c) => c >= midCol).length;
      
      final area1_old = region1Rows * region1Cols * gridSize * gridSize;
      final area2_old = region2Rows * region2Cols * gridSize * gridSize;
      
      if (area1_old > 1300 && area2_old > 1300) {
        debugPrint('ContourDetector: fallback to midpoint, area1=$area1_old, area2=$area2_old');
        return [
          DarkRegion(x: 0, y: 0, width: region1Cols * gridSize, height: region1Rows * gridSize, area: area1_old),
          DarkRegion(x: region1Cols * gridSize, y: region1Rows * gridSize, width: region2Cols * gridSize, height: region2Rows * gridSize, area: area2_old),
        ];
      }
    }
    
    return [];
  }

  /// 计算暗像素占比
  double _calculateDarkPixelRatio(Uint8List buffer, int width, int height) {
    int darkPixels = 0;
    int totalSampled = 0;

    // 采样计算（每16个像素取1个，提高效率）
    for (int i = 0; i < buffer.length; i += 16 * 4) {
      if (i + 3 >= buffer.length) break;
      final r = buffer[i];
      final g = buffer[i + 1];
      final b = buffer[i + 2];
      final brightness = (r + g + b) ~/ 3;
      
      // 暗像素阈值：亮度 < 80
      if (brightness < 80) {
        darkPixels++;
      }
      totalSampled++;
    }

    return totalSampled > 0 ? darkPixels / totalSampled : 0;
  }

  /// 重置基准（识别完成后调用）
  void resetBaseline() {
    _baselineDarkRatio = null;
    _frameCount = null;
  }

  void dispose() {}
}