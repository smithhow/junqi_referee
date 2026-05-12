/// 应用常量
class AppConstants {
  AppConstants._();

  static const String appName = '军棋裁判';

  // 语音相关
  static const double ttsSpeed = 1.0;
  static const double ttsVolume = 1.0;

  // 欢迎/告别语
  static const String welcomeSpeech = '欢迎使用军棋裁判';
  static const String welcomeDisplay = '欢迎使用军棋裁判\n将手机倒扣在桌面即可开始';
  static const String goodbyeSpeech = '感谢使用军棋裁判，再见！';
  static const String goodbyeDisplay = '感谢使用，再见！';

  // 操作提示
  static const String promptReady = '等待叫杀中…';
  static const String promptCapturing = '正在拍照…';
  static const String promptProcessing = '正在识别…';

  // 数据库
  static const String dbName = 'junqi_history.db';
  static const int dbVersion = 1;
}
