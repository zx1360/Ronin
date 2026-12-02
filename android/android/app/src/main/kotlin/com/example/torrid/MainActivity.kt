package ax.puzzled.torrid

// Flutter 主 Activity：配置原生 HTTPS 自签证书信任（供 ExoPlayer 等组件复用 res/raw/server.crt），
// 并桥接时迹单调时钟（torrid/trace_clock）、公共媒体导出（torrid/public_media）与缓存分享（torrid/media_share）。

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
    // 存于 noBackupFilesDir 避免随系统云备份迁移到其他设备；结合 BOOT_COUNT 形成本机单次开机标识。
    private val traceDeviceKey by lazy {
        val file = File(noBackupFilesDir, "trace-clock-id")
        file.takeIf { it.isFile }?.readText()
            ?: UUID.randomUUID().toString().also { file.writeText(it) }
    }

    companion object {
        private val platformHostnameVerifier = HttpsURLConnection.getDefaultHostnameVerifier()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // 时迹单调时钟锚点：同时返回 bootKey（设备键:BOOT_COUNT）、开机单调毫秒与墙钟毫秒，
        // 供 Dart 侧识别设备重启或系统时间跳变，决定计时恢复策略。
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
        // 系统分享桥接：仅放行 cacheDir/media_share 规范路径内的非空普通文件，通过 FileProvider 临时授权读取。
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
                        // 同步写入 ClipData 以便系统分享面板与第三方接收方正确继承 FLAG_GRANT_READ_URI_PERMISSION。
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
        // 与 Dart 侧 CertTrust 共用内置 R.raw.server 证书：系统主机名校验不通过时（如局域网 IP 访问），
        // 仅在服务端对端证书 DER 字节与内置证书完全一致时放行，避免全局禁用证书校验。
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
