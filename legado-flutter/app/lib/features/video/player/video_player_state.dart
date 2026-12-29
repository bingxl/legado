/// 播放页可单测的状态机辅助：历史落库节流与下一集解析。
library;

/// 进度落库节流：距上次落库达到 [intervalMs] 才写，暂停/结束/退出另行强制写。
class VideoProgressThrottle {
  VideoProgressThrottle({this.intervalMs = 5000});

  final int intervalMs;
  int _lastSavedMs = 0;

  bool shouldSave(int nowMs) {
    if (_lastSavedMs == 0 || nowMs - _lastSavedMs >= intervalMs) {
      _lastSavedMs = nowMs;
      return true;
    }
    return false;
  }

  void markSaved(int nowMs) => _lastSavedMs = nowMs;

  void reset() => _lastSavedMs = 0;
}

/// 按选集列表顺序取下一集（不假设 `index + 1`）。
///
/// 找不到当前集或当前集已是最后一集时返回 null，避免越界播放错误选集。
String? nextEpisodeId(List<Map<String, dynamic>> episodes, String currentEpId) {
  var found = false;
  for (final ep in episodes) {
    final id = '${ep['epId'] ?? ''}';
    if (id.isEmpty) continue;
    if (id == currentEpId) {
      found = true;
      continue;
    }
    if (found) return id;
  }
  return null;
}
