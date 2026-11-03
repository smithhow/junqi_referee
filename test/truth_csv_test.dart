import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/models/piece_color.dart';
import 'package:junqi_referee/models/rank.dart';

/// 校验已提交的真值表本体：
/// D:\junqi_referee\junqi_refereeimages\real_20261102\truth.csv
/// 该目录本身被 gitignore，但 truth.csv 是 force-add 的，缺失必须 FAIL 而非跳过。
void main() {
  test('truth.csv：表头/行数/文件存在/枚举合法', () async {
    const dirPath = r'D:\junqi_referee\junqi_refereeimages\real_20261102';
    final csv = File('$dirPath${Platform.pathSeparator}truth.csv');
    expect(csv.existsSync(), isTrue, reason: '真值表缺失：${csv.path}');

    var content = await csv.readAsString();
    if (content.startsWith('\uFEFF')) content = content.substring(1);
    final lines = content.replaceAll('\r\n', '\n').split('\n');
    if (lines.isNotEmpty && lines.last.isEmpty) lines.removeLast();

    // 表头 + 18 条数据。
    expect(lines.length, 19, reason: '应为表头 + 18 行真值');
    expect(lines.first, 'file,rankA,bgA,textA,rankB,bgB,textB');

    final rankNames = Rank.values.map((r) => r.name).toSet();
    final colorNames = PieceColor.values.map((c) => c.name).toSet();
    final rows = lines.sublist(1);
    expect(rows.length, 18, reason: '数据行必须恰好 18 条');

    for (final row in rows) {
      final parts = row.split(',');
      expect(parts.length, 7, reason: '列数错误：$row');
      final file = parts[0];
      // 每行引用的照片必须真实存在。
      expect(File('$dirPath${Platform.pathSeparator}$file').existsSync(), isTrue,
          reason: '真值引用的图片不存在：$file');
      // 列顺序：file,rankA,bgA,textA,rankB,bgB,textB。
      // 军衔名必须是 Rank 枚举的合法 name。
      expect(rankNames.contains(parts[1]), isTrue,
          reason: '非法 rankA：${parts[1]} ($file)');
      expect(rankNames.contains(parts[4]), isTrue,
          reason: '非法 rankB：${parts[4]} ($file)');
      // 底色/字色名必须是 PieceColor 枚举的合法 name。
      expect(colorNames.contains(parts[2]), isTrue,
          reason: '非法 bgA：${parts[2]} ($file)');
      expect(colorNames.contains(parts[3]), isTrue,
          reason: '非法 textA：${parts[3]} ($file)');
      expect(colorNames.contains(parts[5]), isTrue,
          reason: '非法 bgB：${parts[5]} ($file)');
      expect(colorNames.contains(parts[6]), isTrue,
          reason: '非法 textB：${parts[6]} ($file)');
    }
  });
}
