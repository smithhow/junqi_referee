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
            announcement TEXT NOT NULL
          )
        ''');
      },
    );
  }

  /// Add a battle record to history.
  Future<int?> addRecord(BattleResult result) async {
    try {
      final db = await database;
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
        'announcement': result.announcement,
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
