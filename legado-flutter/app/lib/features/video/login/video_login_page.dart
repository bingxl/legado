import 'package:flutter/material.dart';

import '../../source/source_login_driver.dart';
import '../../source/source_login_page.dart';

/// 视频源登录页（薄壳）。
///
/// 登录交互已与书源统一到公共 [SourceLoginPage]；这里只负责把视频源地址
/// 包装成 [VideoSourceLoginDriver]（走 `SourceAdmin.Login*` 统一登录端口），
/// 保留既有构造签名供视频源管理页调用。
class VideoLoginPage extends StatelessWidget {
  const VideoLoginPage({
    super.key,
    required this.sourceUrl,
    this.sourceName = '',
    this.manual = false,
  });

  final String sourceUrl;
  final String sourceName;
  final bool manual;

  @override
  Widget build(BuildContext context) {
    return SourceLoginPage.withDriver(
      driver: VideoSourceLoginDriver(sourceUrl),
      manual: manual,
      fallbackName: sourceName,
    );
  }
}
