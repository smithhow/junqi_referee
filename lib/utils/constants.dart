/// 应用常量
class AppConstants {
  AppConstants._();

  static const String appName = '军棋裁判';

  /// 构建标识：在主界面顶部常驻显示，让"手机里装的是哪一版"**一眼可见**。
  ///
  /// 为什么需要：2026-10-04 那天 adb 连接反复中断（掉了 5 次），导致
  /// "手机上装的是不是最新构建"无法确认，只能靠 APK 的 MD5 间接推断。
  /// 既然连接这么不可靠，版本确认就不能依赖 adb。
  ///
  /// 改动算法后**必须**手动更新这里的字符串，否则标识就失效了。
  static const String buildTag = '2026-10-04a·ARG日志';

  // 语音相关
  static const double ttsSpeed = 1.0;
  static const double ttsVolume = 1.0;

  // 欢迎/告别语
  static const String welcomeSpeech = '报告，陆战棋裁判就位，让我见证你们的韬略、胆魄和战争吧；一各位要遵守陆战棋的规则，不能耍赖，不准偷看；二点击"战争开始"后请倒扣手机；三叫杀时，请将两个子面朝下移到镜头上方8-10cm处，注意让两颗棋子的长边相贴，等待裁决。';
  static const String welcomeDisplay = '使用说明：\n'
      '1. 遵守陆战棋规则，不能耍赖，不准偷看\n'
      '2. 点击"战争开始"后，请倒扣手机于桌面\n'
      '3. 叫杀时，将两子面朝下，置于镜头上方约8-10cm处\n'
      '4. 请让两颗棋子【长边相贴】（左右并排），识别更准确\n'
      '5. 等待语音播报裁决结果';
  static const String ttsFlipPhone = '现在请倒扣手机';
  static const String ttsCharge = '可以开始冲锋陷阵了';
  static const String ttsDetectionDone = '检测成功';
  static const String goodbyeSpeech = '感谢使用军棋裁判，再见！';
  static const String goodbyeDisplay = '感谢使用，再见！';

  // 操作提示
  static const String promptReady = '等待叫杀中…';
  static const String promptCapturing = '正在拍照…';
  static const String promptProcessing = '正在识别…';

  // 数据库
  static const String dbName = 'junqi_history.db';
  static const int dbVersion = 2;
}
