import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';
import '../models/battle_result.dart';
import '../utils/constants.dart';

/// Service for storing and retrieving battle records (复盘功能).
class HistoryService {
  HistoryService._();
  static final HistoryService _instance = HistoryService._();
  static HistoryService get instance => _instance;

  Database? _database;

  Future<Database> get database async {
    if (_database != null) return _database!;
    _database = await _initDatabase();
    return _database!;
  }

  Future<Database> _initDatabase() async {
    final dir = await getApplicationDocumentsDirectory();
    final path = '${dir.path}/${AppConstants.dbName}';

    return openDatabase(
      path,
      version: AppConstants.dbVersion,
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE battle_history (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            timestamp TEXT NOT NULL,
            attacker_char TEXT NOT NULL,
            attacker_rank TEXT NOT NULL,
            attacker_color TEXT NOT NULL,
            defender_char TEXT NOT NULL,
            defender_rank TEXT NOT NULL,
            defender_color TEXT NOT NULL,
            winner_color TEXT,
            is_tie INTEGER NOT NULL DEFAULT 0,
            is_flag_captured INTEGER NOT NULL DEFAULT 0,
            announcement TEXT NOT NULL,
            color_source TEXT
          )
        ''');
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        // v2：新增 color_source 列（'bg'=底色区分 / 'text'=文字色区分），
        // 供复盘界面第一行还原"X字Y"口径，与播报文本对应。
        if (oldVersion < 2) {
          await db.execute(
              'ALTER TABLE battle_history ADD COLUMN color_source TEXT');
        }
      },
    );
  }

  /// Add a battle record to history.
  /// [announcementOverride] 若提供，覆盖 result.announcement 用于记录
  /// （保证复盘记录与实际播报文本一致，如"白色字体炸弹"）。
  /// [colorSource] 阵营色来源：'bg'=底色区分 / 'text'=文字色区分，
  /// 供复盘界面第一行还原"X字Y"口径。
  Future<int?> addRecord(BattleResult result,
      {String? announcementOverride, String? colorSource}) async {
    try {
      final db = await database;
      final ann = announcementOverride ?? result.announcement;
      return await db.insert('battle_history', {
        'timestamp': DateTime.now().toIso8601String(),
        'attacker_char': result.attacker.chineseChar,
        'attacker_rank': result.attacker.rank.name,
        'attacker_color': result.attacker.color.name,
        'defender_char': result.defender.chineseChar,
        'defender_rank': result.defender.rank.name,
        'defender_color': result.defender.color.name,
        'winner_color': result.winner?.color.name,
        'is_tie': result.isTie ? 1 : 0,
        'is_flag_captured': result.isFlagCaptured ? 1 : 0,
        'announcement': ann,
        'color_source': colorSource,
      });
    } catch (e) {
      debugPrint('HistoryService.addRecord error: $e');
      return null;
    }
  }

  /// Get all battle records, newest first.
  Future<List<Map<String, dynamic>>> getAllRecords() async {
    try {
      final db = await database;
      return await db.query(
        'battle_history',
        orderBy: 'id ASC',
      );
    } catch (e) {
      debugPrint('HistoryService.getAllRecords error: $e');
      return [];
    }
  }

  /// Delete a single record by ID.
  Future<void> deleteRecord(int id) async {
    try {
      final db = await database;
      await db.delete('battle_history', where: 'id = ?', whereArgs: [id]);
    } catch (e) {
      debugPrint('HistoryService.deleteRecord error: $e');
    }
  }

  /// Clear all records.
  Future<void> clearAll() async {
    try {
      final db = await database;
      await db.delete('battle_history');
    } catch (e) {
      debugPrint('HistoryService.clearAll error: $e');
    }
  }
}
