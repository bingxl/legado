/// 路由常量。只保留已接线的页面（见 `main.dart` 的 `LegadoApp.routes`）。
///
/// **冻结文件**：任何 feature 都不要修改本文件的常量名；
/// 新增页面时同步在 `main.dart` 接线，避免向用户暴露施工中页面。
class RouteNames {
  RouteNames._();

  // 主框架（BottomNavigationView 四个 tab）
  static const shelf = '/';
  static const explore = '/explore';
  static const rss = '/rss';
  static const me = '/me';

  // 书籍
  static const shelfManage = '/shelf/manage';
  static const bookDetail = '/book';
  static const reader = '/read';
  static const search = '/search';
  static const exploreDetail = '/explore/detail';

  // 书源与规则
  static const sourceList = '/source';
  static const sourceEdit = '/source/edit';
  static const sourceDebug = '/source/debug';
  static const sourceLogin = '/source/login';

  // RSS
  static const rssSourceEdit = '/rss/source/edit';
  static const rssRead = '/rss/read';
  static const rssFavorite = '/rss/favorite';

  // 我的 / 设置 / 工具
  static const settings = '/settings';
  static const readerSettings = '/settings/reader';
  static const themeSettings = '/settings/theme';
  static const webdav = '/settings/webdav';
  static const cache = '/tools/cache';
  static const bookmark = '/tools/bookmark';
  static const readRecord = '/tools/record';

  // 视频源（入口不新增底部一级 Tab）
  static const videoExplore = '/video/explore';
  static const videoSearch = '/video/search';
  static const videoDetail = '/video/detail';
  static const videoPlayer = '/video/player';
  static const videoHistory = '/video/history';
  static const videoSourceList = '/video/source';
}

/// 已接线路由的标题清单（用于调试与诊断）。
const Map<String, String> routeTitles = {
  RouteNames.shelf: '书架',
  RouteNames.explore: '发现',
  RouteNames.rss: '订阅',
  RouteNames.me: '我的',
  RouteNames.bookDetail: '书籍详情',
  RouteNames.reader: '阅读',
  RouteNames.search: '搜索',
  RouteNames.exploreDetail: '发现分类',
  RouteNames.sourceList: '书源管理',
  RouteNames.sourceEdit: '编辑书源',
  RouteNames.sourceDebug: '书源调试',
  RouteNames.sourceLogin: '书源登录',
  RouteNames.rssSourceEdit: '编辑订阅源',
  RouteNames.rssRead: '文章正文',
  RouteNames.rssFavorite: '订阅收藏',
  RouteNames.settings: '设置',
  RouteNames.readerSettings: '阅读设置',
  RouteNames.themeSettings: '主题',
  RouteNames.webdav: 'WebDAV 备份',
  RouteNames.cache: '缓存管理',
  RouteNames.bookmark: '书签',
  RouteNames.readRecord: '阅读记录',
  RouteNames.videoExplore: '视频发现',
  RouteNames.videoSearch: '视频搜索',
  RouteNames.videoDetail: '视频详情',
  RouteNames.videoPlayer: '视频播放',
  RouteNames.videoHistory: '观看历史',
  RouteNames.videoSourceList: '视频源管理',
};
