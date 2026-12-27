package flutter.legado.bingxl.cn

import android.Manifest
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.pdf.PdfRenderer
import android.os.Build
import android.os.ParcelFileDescriptor
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.net.InetSocketAddress
import java.net.Proxy
import java.net.ProxySelector
import java.net.URI
import java.util.concurrent.Executors

/// Flutter 宿主。内核是纯 Dart，这里只放「内核做不了」的平台能力：
/// PDF 逐页渲染走 Android 自带的 PdfRenderer（与原版 Kotlin PdfFile 一致），
/// 不引入 Pdfium/PDFView 之类第三方依赖，离线也没有网络请求。
class MainActivity : FlutterActivity() {
  companion object {
    private const val CHANNEL = "flutter.legado/pdf"
    private const val PROXY_CHANNEL = "flutter.legado/proxy"
    private const val TTS_SERVICE_CHANNEL = "flutter.legado/tts_service"
    private const val TTS_EVENTS_CHANNEL = "flutter.legado/tts_service_events"
    private const val DOWNLOAD_NOTIFICATION_CHANNEL = "flutter.legado/download_notification"
    private const val DOWNLOAD_EVENTS_CHANNEL = "flutter.legado/download_events"
    private const val NOTIFICATION_PERMISSION_REQUEST = 2001
  }

  /// 渲染在单线程上串行：PdfRenderer 不是线程安全的，
  /// 而且 MethodChannel 回调默认在主线程，直接渲染会掉帧。
  private val executor = Executors.newSingleThreadExecutor { runnable ->
    Thread(runnable, "legado-pdf-render").apply { isDaemon = true }
  }

  /// 按路径缓存打开中的文档。切章/来回翻页不必反复 open，
  /// 关闭阅读页时再统一释放（见 close / onDestroy）。
  private val holders = mutableMapOf<String, RendererHolder>()

  private class RendererHolder(
    val fd: ParcelFileDescriptor,
    val renderer: PdfRenderer,
  )

  override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
    super.configureFlutterEngine(flutterEngine)
    configureTtsServiceChannel(flutterEngine)
    configureProxyChannel(flutterEngine)
    configureDownloadNotificationChannel(flutterEngine)
    MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
      .setMethodCallHandler { call, result ->
        when (call.method) {
          "pageCount" -> executor.execute {
            try {
              result.success(open(call.path()).renderer.pageCount)
            } catch (e: Exception) {
              result.error("PDF_ERROR", e.message, null)
            }
          }

          "renderPage" -> executor.execute {
            try {
              val holder = open(call.path())
              val renderer = holder.renderer
              val pageIndex = call.argument<Int>("page") ?: 0
              if (pageIndex < 0 || pageIndex >= renderer.pageCount) {
                result.error("PAGE_OUT_OF_RANGE", "页码越界: $pageIndex", null)
                return@execute
              }
              val width = (call.argument<Int>("width") ?: 1080).coerceIn(1, 2560)
              val page = renderer.openPage(pageIndex)
              try {
                val scale = width.toFloat() / page.width.toFloat()
                val height = (page.height * scale).toInt().coerceIn(1, 4096)
                val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
                bitmap.eraseColor(Color.WHITE)
                page.render(bitmap, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                val bytes = ByteArrayOutputStream()
                bitmap.compress(Bitmap.CompressFormat.PNG, 90, bytes)
                bitmap.recycle()
                result.success(bytes.toByteArray())
              } finally {
                page.close()
              }
            } catch (e: Exception) {
              result.error("PDF_ERROR", e.message, null)
            }
          }

          "close" -> executor.execute {
            close(call.path())
            result.success(null)
          }

          else -> result.notImplemented()
        }
      }
  }

  private fun MethodCall.path(): String =
    argument<String>("path")?.takeIf { it.isNotEmpty() }
      ?: throw IllegalArgumentException("缺少 PDF 文件路径")

  /// 朗读前台服务：保活 + 通知栏控制。
  ///
  /// Dart 侧只发 start/update/stop；通知栏上的暂停/上下句/停止通过 EventChannel
  /// 回传，避免让 service 直接持有 Flutter engine（engine 会随 Activity 重建）。
  private fun configureTtsServiceChannel(flutterEngine: FlutterEngine) {
    val messenger = flutterEngine.dartExecutor.binaryMessenger
    EventChannel(messenger, TTS_EVENTS_CHANNEL).setStreamHandler(
      object : EventChannel.StreamHandler {
        override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
          TtsPlaybackService.setEventSink(events)
        }

        override fun onCancel(arguments: Any?) {
          TtsPlaybackService.setEventSink(null)
        }
      },
    )
    MethodChannel(messenger, TTS_SERVICE_CHANNEL).setMethodCallHandler { call, result ->
      when (call.method) {
        "start", "update" -> {
          requestNotificationPermissionIfNeeded()
          val action = if (call.method == "start") {
            TtsPlaybackService.ACTION_START
          } else {
            TtsPlaybackService.ACTION_UPDATE
          }
          val intent = Intent(this, TtsPlaybackService::class.java).apply {
            this.action = action
            putExtra(TtsPlaybackService.EXTRA_TITLE, call.argument<String>("title"))
            putExtra(TtsPlaybackService.EXTRA_TEXT, call.argument<String>("text"))
            putExtra(
              TtsPlaybackService.EXTRA_PLAYING,
              call.argument<Boolean>("playing") ?: true,
            )
          }
          try {
            startForegroundService(intent)
            result.success(null)
          } catch (e: Exception) {
            result.error("TTS_SERVICE", e.message, null)
          }
        }

        "stop" -> {
          stopService(Intent(this, TtsPlaybackService::class.java))
          result.success(null)
        }

        else -> result.notImplemented()
      }
    }
  }

  /// 系统代理：Android 把代理配置放在 ConnectivityManager 里（Wi-Fi 设置），
  /// 进程只能通过 `ProxySelector.getDefault()` 读到，Dart 侧够不到。
  ///
  /// 只回报 HTTP 代理：内核的 `findProxy` 走 HTTP CONNECT，SOCKS 用不上，
  /// 报一个 SOCKS 地址会让所有请求以看不出原因的方式失败，不如当作没配代理。
  private fun configureProxyChannel(flutterEngine: FlutterEngine) {
    MethodChannel(flutterEngine.dartExecutor.binaryMessenger, PROXY_CHANNEL)
      .setMethodCallHandler { call, result ->
        when (call.method) {
          "systemProxy" -> {
            try {
              result.success(readSystemProxy())
            } catch (e: Exception) {
              result.error("PROXY_ERROR", e.message, null)
            }
          }

          else -> result.notImplemented()
        }
      }
  }

  /// 下载进度通知：Dart 只在「有下载」时每秒推一次快照，这里只负责画。
  /// 取消按钮走广播回 Dart，再由内核 `Cache.CancelAll` 真正停队列。
  private fun configureDownloadNotificationChannel(flutterEngine: FlutterEngine) {
    val messenger = flutterEngine.dartExecutor.binaryMessenger
    EventChannel(messenger, DOWNLOAD_EVENTS_CHANNEL).setStreamHandler(
      object : EventChannel.StreamHandler {
        override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
          DownloadNotification.setEventSink(events)
        }

        override fun onCancel(arguments: Any?) {
          DownloadNotification.setEventSink(null)
        }
      },
    )
    MethodChannel(messenger, DOWNLOAD_NOTIFICATION_CHANNEL).setMethodCallHandler { call, result ->
      when (call.method) {
        "update" -> {
          requestNotificationPermissionIfNeeded()
          DownloadNotification.show(
            this,
            call.argument<String>("title")?.takeIf { it.isNotBlank() } ?: "离线缓存",
            call.argument<String>("text").orEmpty(),
            call.argument<Int>("progress") ?: 0,
            call.argument<Int>("max") ?: 0,
          )
          result.success(null)
        }

        "hide" -> {
          DownloadNotification.hide(this)
          result.success(null)
        }

        else -> result.notImplemented()
      }
    }
  }

  private val downloadCancelReceiver = object : BroadcastReceiver() {
    override fun onReceive(context: Context?, intent: Intent?) {
      if (intent?.action == DownloadNotification.ACTION_CANCEL) {
        DownloadNotification.emit("cancel")
      }
    }
  }

  override fun onCreate(savedInstanceState: android.os.Bundle?) {
    super.onCreate(savedInstanceState)
    // 导出属性显式声明为「仅本应用」：取消广播是我们自己的 PendingIntent 发的。
    ContextCompat.registerReceiver(
      this,
      downloadCancelReceiver,
      IntentFilter(DownloadNotification.ACTION_CANCEL),
      ContextCompat.RECEIVER_NOT_EXPORTED,
    )
  }

  private fun readSystemProxy(): String? {
    val selector = ProxySelector.getDefault() ?: return null
    // 探针地址只用来问「当前网络走不走代理」，不会真的发起连接。
    val info = selector.select(URI("https://example.com")).firstOrNull() ?: return null
    if (info == Proxy.NO_PROXY || info.type() == Proxy.Type.SOCKS) return null
    // `Proxy.address()` 的静态类型是 SocketAddress，只有 InetSocketAddress 才有 host/port。
    val address = info.address() as? InetSocketAddress ?: return null
    val host = address.hostString ?: return null
    val port = address.port
    if (port <= 0) return null
    // IPv6 必须带方括号，否则下游按「最后一个冒号」切端口会把地址切断。
    return if (host.contains(':')) "[$host]:$port" else "$host:$port"
  }

  private fun requestNotificationPermissionIfNeeded() {
    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
    if (checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) ==
      PackageManager.PERMISSION_GRANTED
    ) {
      return
    }
    requestPermissions(
      arrayOf(Manifest.permission.POST_NOTIFICATIONS),
      NOTIFICATION_PERMISSION_REQUEST,
    )
  }

  @Synchronized
  private fun open(path: String): RendererHolder {
    holders[path]?.let { return it }
    val file = File(path)
    if (!file.exists()) throw IllegalArgumentException("PDF 文件不存在: $path")
    val fd = ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
    val renderer = try {
      PdfRenderer(fd)
    } catch (e: Exception) {
      fd.close()
      throw e
    }
    val holder = RendererHolder(fd, renderer)
    holders[path] = holder
    return holder
  }

  @Synchronized
  private fun close(path: String) {
    holders.remove(path)?.let { holder ->
      try {
        holder.renderer.close()
      } catch (_: Exception) {
      }
      try {
        holder.fd.close()
      } catch (_: Exception) {
      }
    }
  }

  override fun onDestroy() {
    super.onDestroy()
    try {
      unregisterReceiver(downloadCancelReceiver)
    } catch (_: IllegalArgumentException) {
      // 没注册成功（例如进程重建时 onCreate 抛过）就不该再抛一次。
    }
    executor.shutdownNow()
    holders.keys.toList().forEach { close(it) }
  }
}
