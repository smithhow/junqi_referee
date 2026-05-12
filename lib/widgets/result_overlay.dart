import 'package:flutter/material.dart';
import '../models/battle_result.dart';

/// Animated overlay showing the battle result.
class ResultOverlay extends StatefulWidget {
  final BattleResult result;
  final VoidCallback onContinue;
  final VoidCallback? onEndGame;

  const ResultOverlay({
    super.key,
    required this.result,
    required this.onContinue,
    this.onEndGame,
  });

  @override
  State<ResultOverlay> createState() => _ResultOverlayState();
}

class _ResultOverlayState extends State<ResultOverlay>
    with SingleTickerProviderStateMixin {
  late AnimationController _animController;
  late Animation<double> _scaleAnim;
  late Animation<double> _fadeAnim;

  @override
  void initState() {
    super.initState();
    _animController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 500),
    );
    _scaleAnim = CurvedAnimation(
      parent: _animController,
      curve: Curves.elasticOut,
    );
    _fadeAnim = Tween<double>(begin: 0, end: 1).animate(
      CurvedAnimation(parent: _animController, curve: Curves.easeIn),
    );
    _animController.forward();
  }

  @override
  void dispose() {
    _animController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final result = widget.result;
    final winner = result.winner;
    final isTie = result.isTie;
    final isFlag = result.isFlagCaptured;

    // Determine colors
    Color winnerColor;
    Color bgColor;
    String resultText;

    if (isFlag) {
      winnerColor = _getPieceColor(winner?.color.label ?? '');
      bgColor = winnerColor.withValues(alpha: 0.85);
      resultText = '${winner?.color.label ?? ''}方全军覆没！';
    } else if (isTie) {
      winnerColor = Colors.orange;
      bgColor = winnerColor.withValues(alpha: 0.85);
      resultText = '同归于尽！';
    } else if (winner != null) {
      winnerColor = _getPieceColor(winner.color.label);
      bgColor = winnerColor.withValues(alpha: 0.85);
      resultText = '${winner.color.label}胜！';
    } else {
      winnerColor = Colors.grey;
      bgColor = Colors.black54;
      resultText = '裁决失败';
    }

    return Container(
      color: Colors.black54,
      child: Center(
        child: FadeTransition(
          opacity: _fadeAnim,
          child: ScaleTransition(
            scale: _scaleAnim,
            child: Container(
              margin: const EdgeInsets.symmetric(horizontal: 24),
              padding: const EdgeInsets.all(32),
              decoration: BoxDecoration(
                color: bgColor,
                borderRadius: BorderRadius.circular(24),
                boxShadow: [
                  BoxShadow(
                    color: winnerColor.withValues(alpha: 0.5),
                    blurRadius: 20,
                    spreadRadius: 2,
                  ),
                ],
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Attacker vs Defender display
                  Text(
                    '${result.attacker.color.label}${result.attacker.rank.label}',
                    style: const TextStyle(
                      fontSize: 28,
                      fontWeight: FontWeight.bold,
                      color: Colors.white,
                    ),
                  ),
                  const Text(
                    '  VS  ',
                    style: TextStyle(
                      fontSize: 22,
                      color: Colors.white60,
                      fontWeight: FontWeight.w300,
                    ),
                  ),
                  Text(
                    '${result.defender.color.label}${result.defender.rank.label}',
                    style: const TextStyle(
                      fontSize: 28,
                      fontWeight: FontWeight.bold,
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(height: 24),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 24,
                      vertical: 12,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.2),
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Text(
                      resultText,
                      style: TextStyle(
                        fontSize: isFlag ? 26 : 32,
                        fontWeight: FontWeight.bold,
                        color: isFlag ? Colors.yellow.shade300 : Colors.white,
                      ),
                    ),
                  ),
                  const SizedBox(height: 32),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      // 继续按钮
                      SizedBox(
                        width: 140,
                        height: 48,
                        child: ElevatedButton(
                          onPressed: widget.onContinue,
                          style: ElevatedButton.styleFrom(
                            backgroundColor: Colors.white,
                            foregroundColor: Colors.black87,
                            textStyle: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
                          ),
                          child: const Text('继续'),
                        ),
                      ),
                      const SizedBox(width: 16),
                      // 比赛结束按钮
                      SizedBox(
                        width: 140,
                        height: 48,
                        child: ElevatedButton(
                          onPressed: widget.onEndGame,
                          style: ElevatedButton.styleFrom(
                            backgroundColor: Colors.red.shade400,
                            foregroundColor: Colors.white,
                            textStyle: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
                          ),
                          child: const Text('结束'),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Color _getPieceColor(String label) {
    switch (label) {
      case '红色':
        return Colors.red;
      case '蓝色':
        return Colors.blue;
      case '绿色':
        return Colors.green;
      case '黄色':
        return Colors.amber;
      case '黑色':
        return Colors.grey.shade800;
      case '白色':
        return Colors.grey.shade400;
      default:
        return Colors.orange;
    }
  }
}
