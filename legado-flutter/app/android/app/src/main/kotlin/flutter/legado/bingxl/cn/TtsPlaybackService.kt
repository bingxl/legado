package flutter.legado.bingxl.cn

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import androidx.core.app.NotificationCompat
import io.flutter.plugin.common.EventChannel

/// 朗读前台服务。
///
/// 系统 TTS 的音频不跟随 Activity 生命周期：切到别的 App / 锁屏后，若没有
/// 前台服务，进程很快被降级、Dart isolate 停摆，当前句子直接断掉。原版 Kotlin
/// 就是靠 `TTSReadAloudService` + 通知栏解决；这里只做保活和通知栏控制，
/// 真正的文本队列仍在 Dart 的 TtsPlayer 里（通过 EventChannel 接收按钮事件）。
class TtsPlaybackService : Service() {
  companion object {
    const val ACTION_START = "flutter.legado.tts.START"
    const val ACTION_UPDATE = "flutter.legado.tts.UPDATE"
    const val ACTION_PAUSE = "flutter.legado.tts.PAUSE"
    const val ACTION_RESUME = "flutter.legado.tts.RESUME"
    const val ACTION_PREV = "flutter.legado.tts.PREV"
    const val ACTION_NEXT = "flutter.legado.tts.NEXT"
    const val ACTION_STOP = "flutter.legado.tts.STOP"

    const val EXTRA_TITLE = "title"
    const val EXTRA_TEXT = "text"
    const val EXTRA_PLAYING = "playing"

    private const val CHANNEL_ID = "legado_read_aloud"
    private const val NOTIFICATION_ID = 20261128

    /// EventChannel 的 sink 由 MainActivity 注册。@Volatile 因为它可能被
    /// 不同线程上的通知栏点击回调读到。
    @Volatile
    private var eventSink: EventChannel.EventSink? = null

    @JvmStatic
    fun setEventSink(sink: EventChannel.EventSink?) {
      eventSink = sink
    }

    private fun emit(action: String) {
      eventSink?.success(action)
    }
  }

  private var title = "朗读"
  private var text = ""
  private var playing = true
  private var started = false

  private val wakeLock by lazy {
    val manager = getSystemService(PowerManager::class.java)
    manager.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "legado:TtsPlayback")
  }

  override fun onCreate() {
    super.onCreate()
    createChannel()
    if (!wakeLock.isHeld) wakeLock.acquire()
  }

  override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
    when (intent?.action) {
      ACTION_START -> {
        title = intent.getStringExtra(EXTRA_TITLE)?.takeIf { it.isNotBlank() } ?: "朗读"
        text = intent.getStringExtra(EXTRA_TEXT).orEmpty()
        playing = intent.getBooleanExtra(EXTRA_PLAYING, true)
        startForeground(NOTIFICATION_ID, buildNotification())
        started = true
      }

      ACTION_UPDATE -> {
        title = intent.getStringExtra(EXTRA_TITLE)?.takeIf { it.isNotBlank() } ?: "朗读"
        text = intent.getStringExtra(EXTRA_TEXT).orEmpty()
        playing = intent.getBooleanExtra(EXTRA_PLAYING, true)
        if (!started) {
          startForeground(NOTIFICATION_ID, buildNotification())
          started = true
        } else {
          notificationManager().notify(NOTIFICATION_ID, buildNotification())
        }
      }

      ACTION_PAUSE -> emit("pause")
      ACTION_RESUME -> emit("resume")
      ACTION_PREV -> emit("prev")
      ACTION_NEXT -> emit("next")
      ACTION_STOP -> {
        emit("stop")
        stopForeground(Service.STOP_FOREGROUND_REMOVE)
        started = false
        stopSelf()
      }

      else -> {
        // 系统重建的 null intent 不该留下一个没有通知的幽灵服务。
        if (intent == null) stopSelf()
      }
    }
    // 不需要系统自动重启：会话状态在 Dart 侧，服务被杀后重启也接不上队列。
    return START_NOT_STICKY
  }

  override fun onBind(intent: Intent?): IBinder? = null

  override fun onDestroy() {
    if (wakeLock.isHeld) wakeLock.release()
    super.onDestroy()
  }

  private fun createChannel() {
    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
    val channel = NotificationChannel(
      CHANNEL_ID,
      "朗读",
      NotificationManager.IMPORTANCE_LOW,
    ).apply {
      description = "后台朗读控制"
      enableVibration(false)
      setSound(null, null)
    }
    notificationManager().createNotificationChannel(channel)
  }

  private fun notificationManager(): NotificationManager =
    getSystemService(NotificationManager::class.java)

  private fun actionPendingIntent(action: String, requestCode: Int): PendingIntent {
    val intent = Intent(this, TtsPlaybackService::class.java).setAction(action)
    return PendingIntent.getService(
      this,
      requestCode,
      intent,
      PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
    )
  }

  private fun buildNotification(): Notification {
    val openApp = Intent(this, MainActivity::class.java).apply {
      flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
    }
    val contentIntent = PendingIntent.getActivity(
      this,
      0,
      openApp,
      PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
    )

    val builder = NotificationCompat.Builder(this, CHANNEL_ID)
      .setSmallIcon(R.mipmap.ic_launcher)
      .setContentTitle(title)
      .setContentText(text.ifBlank { if (playing) "正在朗读" else "朗读已暂停" })
      .setContentIntent(contentIntent)
      .setOngoing(true)
      .setOnlyAlertOnce(true)
      .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
      .setCategory(NotificationCompat.CATEGORY_TRANSPORT)
      .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
      // 通知栏操作发给 service 本身，再由 EventChannel 回到 Dart 播放器。
      .addAction(
        if (playing) android.R.drawable.ic_media_pause else android.R.drawable.ic_media_play,
        if (playing) "暂停" else "继续",
        actionPendingIntent(if (playing) ACTION_PAUSE else ACTION_RESUME, 1),
      )
      .addAction(
        android.R.drawable.ic_media_previous,
        "上一句",
        actionPendingIntent(ACTION_PREV, 2),
      )
      .addAction(
        android.R.drawable.ic_media_next,
        "下一句",
        actionPendingIntent(ACTION_NEXT, 3),
      )
      .addAction(
        android.R.drawable.ic_menu_close_clear_cancel,
        "停止",
        actionPendingIntent(ACTION_STOP, 4),
      )
    return builder.build()
  }
}
