package flutter.legado.bingxl.cn

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import androidx.core.app.NotificationCompat
import io.flutter.plugin.common.EventChannel

/// 下载进度的通知栏展示（形态对齐原版 `CacheBookService` 的通知）。
///
/// 刻意**不做前台服务**：下载正文只发生在阅读页/缓存页打开期间，此时 App 本来
/// 就是前台；普通通知足够表达进度，也不会因为前台服务类型（dataSync）多要一条
/// 权限、并在 Android 14 上被后台启动限制卡住。代价是切到后台后系统可能放慢
/// 下载 —— 原版靠前台服务保活，这里不承诺这一点。
///
/// 与朗读服务的差异：朗读必须活过 Activity（音频不能断），下载只是辅助提示。
object DownloadNotification {
  const val ACTION_CANCEL = "flutter.legado.download.CANCEL"

  private const val CHANNEL_ID = "legado_download"
  private const val NOTIFICATION_ID = 20261213

  /// EventChannel 的 sink 由 MainActivity 注册；通知栏「取消」通过它回到 Dart，
  /// 再由 Dart 调内核 `Cache.CancelAll`（内核才是下载队列的唯一真值）。
  @Volatile
  private var eventSink: EventChannel.EventSink? = null

  @JvmStatic
  fun setEventSink(sink: EventChannel.EventSink?) {
    eventSink = sink
  }

  @JvmStatic
  fun emit(action: String) {
    eventSink?.success(action)
  }

  /// 更新（或首次弹出）通知。[max] <= 0 时进度条为不定态。
  fun show(context: Context, title: String, text: String, progress: Int, max: Int) {
    val manager = context.getSystemService(NotificationManager::class.java)
    createChannel(manager)
    manager.notify(NOTIFICATION_ID, build(context, title, text, progress, max))
  }

  fun hide(context: Context) {
    context.getSystemService(NotificationManager::class.java).cancel(NOTIFICATION_ID)
  }

  private fun createChannel(manager: NotificationManager) {
    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
    val channel = NotificationChannel(
      CHANNEL_ID,
      "下载",
      // LOW：不出声、不弹横幅，只在通知栏安静地显示进度。
      NotificationManager.IMPORTANCE_LOW,
    ).apply {
      description = "正文/离线缓存的下载进度"
      enableVibration(false)
      setSound(null, null)
    }
    manager.createNotificationChannel(channel)
  }

  private fun build(
    context: Context,
    title: String,
    text: String,
    progress: Int,
    max: Int,
  ): Notification {
    val openApp = Intent(context, MainActivity::class.java).apply {
      flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
    }
    val contentIntent = PendingIntent.getActivity(
      context,
      0,
      openApp,
      PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
    )
    // 取消走广播：Activity 可能已经不可见，不该为了取消再把它拉起来。
    val cancelIntent = Intent(ACTION_CANCEL).setPackage(context.packageName)
    val cancelPending = PendingIntent.getBroadcast(
      context,
      1,
      cancelIntent,
      PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
    )

    val builder = NotificationCompat.Builder(context, CHANNEL_ID)
      .setSmallIcon(R.mipmap.ic_launcher)
      .setContentTitle(title)
      .setContentText(text)
      .setContentIntent(contentIntent)
      .setOngoing(true)
      .setOnlyAlertOnce(true)
      .setSilent(true)
      .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
      .setCategory(NotificationCompat.CATEGORY_PROGRESS)
      .addAction(
        android.R.drawable.ic_menu_close_clear_cancel,
        "取消",
        cancelPending,
      )
    if (max > 0) {
      builder.setProgress(max, progress.coerceIn(0, max), false)
    } else {
      builder.setProgress(0, 0, true)
    }
    return builder.build()
  }
}
