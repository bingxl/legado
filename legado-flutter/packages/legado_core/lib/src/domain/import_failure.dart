/// 导入失败的一条记录（书源 / 视频源共用）。
///
/// [name] 是源名；解析阶段就拿不到源名时（整份 JSON 坏掉、数组项不是对象），
/// 多文件导入会用**来源文件名**兜底，这样 UI 能直接说清是哪个文件出的错。
class ImportFailure {
  const ImportFailure({this.name = '', this.url = '', required this.reason});

  final String name;
  final String url;
  final String reason;

  Map<String, Object?> toJson() => {
        'name': name,
        'url': url,
        'reason': reason,
      };

  @override
  String toString() => 'ImportFailure($name / $url: $reason)';
}
