// Flutter 原生入口，桥接时迹时钟、公共媒体导出和缓存分享，并复用内置证书。
package ax.puzzled.torrid

import android.content.ClipData
import android.content.Intent
import android.os.SystemClock
import android.provider.Settings
import android.webkit.MimeTypeMap
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.cert.CertificateFactory
import java.util.UUID
import javax.net.ssl.HttpsURLConnection
import javax.net.ssl.HostnameVerifier

class MainActivity : FlutterActivity() {
    // 设备键不随云备份迁移，与 BOOT_COUNT 一起标识本机开机周期。
    private val traceDeviceKey by lazy {
        val file = File(noBackupFilesDir, "trace-clock-id")
        file.takeIf { it.isFile }?.readText()
            ?: UUID.randomUUID().toString().also { file.writeText(it) }
    }

    companion object {
        private val platformHostnameVerifier = HttpsURLConnection.getDefaultHostnameVerifier()
    }

    // 时钟、媒体导出与分享各用独立通道。
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // 单调时钟用于计算时长，开机标识和墙钟用于识别重启与时间跳变。
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "torrid/trace_clock")
            .setMethodCallHandler { call, result ->
                if (call.method == "read") {
                    val boot = Settings.Global.getInt(contentResolver, Settings.Global.BOOT_COUNT, -1)
                    val bootKey = if (boot < 0) null else runCatching { "$traceDeviceKey:$boot" }.getOrNull()
                    result.success(mapOf(
                        "bootKey" to bootKey,
                        "elapsedMs" to SystemClock.elapsedRealtime(),
                        "wallMs" to System.currentTimeMillis(),
                    ))
                } else {
                    result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "torrid/public_media")
            .setMethodCallHandler { call, result ->
                if (call.method == "saveFile") {
                    PublicMediaStore.save(applicationContext, call, result)
                } else {
                    result.notImplemented()
                }
            }
        // 只分享规范路径位于 media_share 内的非空文件，经 FileProvider 临时授权读取。
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "torrid/media_share")
            .setMethodCallHandler { call, result ->
                if (call.method != "shareFile" && call.method != "shareFiles") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                try {
                    val entries = if (call.method == "shareFile") {
                        listOf(mapOf("path" to call.argument<String>("path"), "mimeType" to call.argument<String>("mimeType")))
                    } else {
                        requireNotNull(call.argument<List<Map<String, String?>>>("files"))
                    }
                    require(entries.isNotEmpty())
                    val root = File(cacheDir, "media_share").canonicalFile
                    val files = entries.map { entry ->
                        val file = File(requireNotNull(entry["path"])).canonicalFile
                        require(file.isFile && file.length() > 0 && file.path.startsWith(root.path + File.separator))
                        file
                    }
                    val uris = ArrayList(files.map { FileProvider.getUriForFile(this, "$packageName.media_share", it) })
                    val types = entries.mapIndexed { index, entry ->
                        entry["mimeType"]?.takeIf { it.isNotBlank() }
                            ?: MimeTypeMap.getSingleton().getMimeTypeFromExtension(files[index].extension.lowercase())
                            ?: "application/octet-stream"
                    }.toSet()
                    val families = types.map { it.substringBefore('/') }.toSet()
                    val mime = if (types.size == 1) types.first()
                        else if (families.size == 1) "${families.first()}/*" else "*/*"
                    val intent = Intent(if (uris.size == 1) Intent.ACTION_SEND else Intent.ACTION_SEND_MULTIPLE).apply {
                        type = mime
                        if (uris.size == 1) putExtra(Intent.EXTRA_STREAM, uris.first())
                        else putParcelableArrayListExtra(Intent.EXTRA_STREAM, uris)
                        // ClipData 让系统选择器与接收方获得每个 URI 的读取权限。
                        clipData = ClipData.newUri(contentResolver, files.first().name, uris.first()).also { clip ->
                            uris.drop(1).forEach { clip.addItem(ClipData.Item(it)) }
                        }
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    }
                    startActivity(Intent.createChooser(intent, "分享"))
                    result.success(null)
                } catch (error: Exception) {
                    result.error("share_failed", error.localizedMessage, null)
                }
            }
    }

    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        // 与 Dart 共用 R.raw.server。主机名校验失败时，仅接受 DER 完全匹配的对端证书。
        val trustedCertificate = resources.openRawResource(R.raw.server).use {
            CertificateFactory.getInstance("X.509").generateCertificate(it).encoded
        }
        HttpsURLConnection.setDefaultHostnameVerifier(
            HostnameVerifier { host, session ->
                platformHostnameVerifier.verify(host, session) || runCatching {
                    session.peerCertificates.first().encoded.contentEquals(trustedCertificate)
                }.getOrDefault(false)
            }
        )
        super.onCreate(savedInstanceState)
    }
}
