import 'package:flutter/material.dart';
import '../services/history_service.dart';
import '../models/piece_color.dart';
import '../models/rank.dart';

class ReviewScreen extends StatefulWidget {
  const ReviewScreen({super.key});

  @override
  State<ReviewScreen> createState() => _ReviewScreenState();
}

class _ReviewScreenState extends State<ReviewScreen> {
  final HistoryService _historyService = HistoryService.instance;
  List<Map<String, dynamic>> _records = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _loadRecords();
  }

  Future<void> _loadRecords() async {
    setState(() => _loading = true);
    final records = await _historyService.getAllRecords();
    if (!mounted) return;
    setState(() {
      _records = records;
      _loading = false;
    });
  }

  Future<void> _clearAll() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('确认清空'),
        content: const Text('确定要清空所有复盘记录吗？此操作不可撤销。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: const Text('清空'),
          ),
        ],
      ),
    );

    if (confirm == true) {
      await _historyService.clearAll();
      await _loadRecords();
    }
  }

  Color _colorFromName(String name) {
    switch (name) {
      case 'red': return Colors.red;
      case 'blue': return Colors.blue;
      case 'green': return Colors.green;
      case 'yellow': return Colors.amber;
      case 'black': return Colors.grey.shade800;
      case 'white': return Colors.grey;
      default: return Colors.orange;
    }
  }

  /// 将存储的颜色枚举名转为可读标签（如 'red' → '红色'）
  String _colorLabel(String name) {
    try {
      return PieceColor.values.firstWhere((c) => c.name == name).label;
    } catch (_) {
      return name; // 未知时返回原始值供调试
    }
  }

  /// 将军衔枚举名转为可读标签（如 'regimentCommander' → '团长'）
  String _rankLabel(String name) {
    try {
      return Rank.values.firstWhere((r) => r.name == name).label;
    } catch (_) {
      return name; // 未知时返回原始值供调试
    }
  }

  String _formatTimestamp(String iso) {
    try {
      final dt = DateTime.parse(iso);
      return '${dt.month}/${dt.day} ${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
    } catch (_) {
      return iso;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('复盘记录'),
        actions: [
          if (_records.isNotEmpty)
            IconButton(
              onPressed: _clearAll,
              icon: const Icon(Icons.delete_sweep),
              tooltip: '清空记录',
            ),
        ],
      ),
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }

    if (_records.isEmpty) {
      return const Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.history, size: 64, color: Colors.grey),
            SizedBox(height: 16),
            Text('暂无记录', style: TextStyle(fontSize: 20, color: Colors.grey)),
            SizedBox(height: 8),
            Text('开始游戏后，叫杀记录将显示在这里', style: TextStyle(fontSize: 14, color: Colors.grey)),
          ],
        ),
      );
    }

    // 添加编号
    return ListView.builder(
      padding: const EdgeInsets.all(12),
      itemCount: _records.length,
      itemBuilder: (context, index) {
        final record = _records[index];
        final timestamp = record['timestamp'] as String;
        final aColorName = record['attacker_color'] as String;
        final aRankName = record['attacker_rank'] as String;
        final dColorName = record['defender_color'] as String;
        final dRankName = record['defender_rank'] as String;
        final aColor = _colorFromName(aColorName);
        final dColor = _colorFromName(dColorName);
        // 阵营色来自文字色时（color_source='text'），补"字"标记，
        // 与第二行播报文本保持同一口径（2026-09-26 用户反馈）。
        final colorSource = record['color_source'] as String? ?? 'bg';
        final marker = colorSource == 'text' ? '字' : '';
        final aLabel = '${_colorLabel(aColorName)}$marker${_rankLabel(aRankName)}';
        final dLabel = '${_colorLabel(dColorName)}$marker${_rankLabel(dRankName)}';
        final announcement = record['announcement'] as String;
        final isFlag = record['is_flag_captured'] == 1;

        return Card(
          margin: const EdgeInsets.only(bottom: 8),
          elevation: 2,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // 编号 + 时间
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(
                        color: Colors.amber.shade200,
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        '#${index + 1}',
                        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(_formatTimestamp(timestamp), style: const TextStyle(fontSize: 12, color: Colors.grey)),
                  ],
                ),
                const SizedBox(height: 8),
                // 战斗结果
                Row(
                  children: [
                    Text(aLabel, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: aColor)),
                    const Padding(padding: EdgeInsets.symmetric(horizontal: 6), child: Text('vs', style: TextStyle(color: Colors.grey))),
                    Text(dLabel, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: dColor)),
                  ],
                ),
                const SizedBox(height: 4),
                Text(announcement, style: TextStyle(fontSize: 15, color: isFlag ? Colors.red : Colors.black87)),
              ],
            ),
          ),
        );
      },
    );
  }
}
