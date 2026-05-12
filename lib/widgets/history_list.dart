import 'package:flutter/material.dart';

/// List of historical battle records.
class HistoryList extends StatelessWidget {
  final List<Map<String, dynamic>> records;
  final void Function(int id)? onDelete;

  const HistoryList({
    super.key,
    required this.records,
    this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    return ListView.builder(
      padding: const EdgeInsets.all(12),
      itemCount: records.length,
      itemBuilder: (context, index) {
        final record = records[index];
        return _buildRecordCard(context, record);
      },
    );
  }

  Widget _buildRecordCard(BuildContext context, Map<String, dynamic> record) {
    final id = record['id'] as int;
    final timestamp = record['timestamp'] as String;
    final aColor = record['attacker_color'] as String;
    final aRank = record['attacker_rank'] as String;
    final dColor = record['defender_color'] as String;
    final dRank = record['defender_rank'] as String;
    final announcement = record['announcement'] as String;
    final isFlag = record['is_flag_captured'] == 1;

    // Format timestamp
    final dateStr = _formatTimestamp(timestamp);

    // Color for left strip
    final aColorVal = _colorFromName(aColor);
    final dColorVal = _colorFromName(dColor);

    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onLongPress: onDelete != null
            ? () => _confirmDelete(context, id)
            : null,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              // Color indicators
              Container(
                width: 6,
                height: 60,
                decoration: BoxDecoration(
                  color: aColorVal,
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
              const SizedBox(width: 4),
              Container(
                width: 6,
                height: 60,
                decoration: BoxDecoration(
                  color: dColorVal,
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
              const SizedBox(width: 12),
              // Content
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(
                          '$aColor$aRank',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                            color: aColorVal,
                          ),
                        ),
                        const Padding(
                          padding: EdgeInsets.symmetric(horizontal: 6),
                          child: Text('vs', style: TextStyle(color: Colors.grey)),
                        ),
                        Text(
                          '$dColor$dRank',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                            color: dColorVal,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      announcement,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: isFlag ? FontWeight.bold : FontWeight.normal,
                        color: isFlag ? Colors.red : Colors.black87,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      dateStr,
                      style: const TextStyle(
                        fontSize: 12,
                        color: Colors.grey,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _confirmDelete(BuildContext context, int id) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除记录'),
        content: const Text('确定要删除这条记录吗？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () {
              Navigator.pop(ctx);
              onDelete?.call(id);
            },
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: const Text('删除'),
          ),
        ],
      ),
    );
  }

  String _formatTimestamp(String iso) {
    try {
      final dt = DateTime.parse(iso);
      return '${dt.month}/${dt.day} ${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
    } catch (_) {
      return iso;
    }
  }

  Color _colorFromName(String name) {
    switch (name) {
      case 'red':
        return Colors.red;
      case 'blue':
        return Colors.blue;
      case 'green':
        return Colors.green;
      case 'yellow':
        return Colors.amber;
      case 'black':
        return Colors.grey.shade800;
      case 'white':
        return Colors.grey;
      default:
        return Colors.orange;
    }
  }
}
