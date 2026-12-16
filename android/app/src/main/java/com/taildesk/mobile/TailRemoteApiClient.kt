package com.taildesk.mobile

import org.json.JSONObject
import java.net.CookieHandler
import java.net.CookieManager
import java.net.CookiePolicy
import java.net.HttpURLConnection
import java.net.URI
import java.net.URL

/**
 * 主機回了 200 以外的狀態碼。呼叫端看 [status] 決定怎麼辦：401 回到輸入 token，
 * 其他 4xx 不自動重試，5xx 可以退避後再試。訊息裡只有路徑和狀態碼，沒有網址、token 或回應內文。
 */
class HttpStatusException(val path: String, val status: Int) :
    IllegalStateException("$path HTTP $status")

class TailRemoteApiClient(rawUrl: String) {
    val originHeader: String
    val baseUrl: String
    val isTailscaleServe: Boolean
    private val extractedToken: String?
    private val cookieManager = CookieManager(null, CookiePolicy.ACCEPT_ALL)

    init {
        CookieHandler.setDefault(cookieManager)
        val uri = URI(rawUrl.trim())
        val scheme = (uri.scheme ?: "http").lowercase()
        val host = (uri.host ?: throw IllegalArgumentException("Missing host")).lowercase()
        val portPart = if (uri.port != -1) ":${uri.port}" else ""
        originHeader = "$scheme://$host$portPart"
        baseUrl = originHeader
        isTailscaleServe = scheme == "https"
        extractedToken = uri.rawQuery
            ?.split("&")
            ?.firstOrNull { it.startsWith("token=", ignoreCase = true) }
            ?.substringAfter("=")
    }

    data class HostStatus(
        val platform: String,
        val primaryDisplayId: String,
        val supportsHevc: Boolean,
        val hostVersion: String,
        val permissionsReady: Boolean
    )

    private fun openWithOrigin(path: String, method: String): HttpURLConnection {
        val conn = (URL("$baseUrl$path").openConnection() as HttpURLConnection).apply {
            requestMethod = method
            connectTimeout = 5_000
            readTimeout = 5_000
            // 不跟著轉址走：主機的 API 不會轉址，跟著走只會把 Origin 和請求內文送到別的地方
            instanceFollowRedirects = false
            // 關鍵：每個請求皆附帶小寫 Origin，防止 macOS / Windows 回 403
            setRequestProperty("Origin", originHeader)
            if (method == "POST") {
                setRequestProperty("Content-Type", "application/json")
                doOutput = true
            }
        }
        return conn
    }

    fun authenticateIfNeeded(savedToken: String? = extractedToken) {
        if (isTailscaleServe || savedToken.isNullOrBlank()) return
        val conn = openWithOrigin("/api/auth", "POST")
        try {
            val body = JSONObject().put("token", savedToken).toString()
            conn.outputStream.use { it.write(body.toByteArray()) }
            // 成功與否只看 200，不解析內文；Set-Cookie 由 CookieManager 收下，之後的請求會自動帶回去
            val code = conn.responseCode
            if (code != 200) throw HttpStatusException("/api/auth", code)
        } finally {
            conn.disconnect()
        }
    }

    fun fetchStatus(): HostStatus {
        val conn = openWithOrigin("/api/status", "GET")
        val json = try {
            val code = conn.responseCode
            if (code != 200) throw HttpStatusException("/api/status", code)
            JSONObject(conn.inputStream.bufferedReader().use { it.readText() })
        } finally {
            conn.disconnect()
        }

        val displays = json.optJSONArray("displays")
        var displayId = ""
        if (displays != null && displays.length() > 0) {
            displayId = displays.getJSONObject(0).getString("id")
            for (i in 0 until displays.length()) {
                val d = displays.getJSONObject(i)
                if (d.optBoolean("primary", false)) {
                    displayId = d.getString("id")
                    break
                }
            }
        }
        val codecs = json.optJSONArray("codecs")
        var hevc = false
        if (codecs != null) {
            for (i in 0 until codecs.length()) {
                if (codecs.getString(i).equals("H265", true)) hevc = true
            }
        }
        val rec = json.optBoolean("screenRecording", true)
        val acc = json.optBoolean("accessibility", true)
        val ver = json.optJSONObject("update")?.optString("current") ?: ""
        return HostStatus(
            platform = json.optString("platform", "unknown"),
            primaryDisplayId = displayId,
            supportsHevc = hevc,
            hostVersion = ver,
            permissionsReady = rec && acc
        )
    }

    fun sendOffer(
        sdp: String,
        displayId: String,
        fps: Int,
        hevcLevel: Int,
        maxW: Int,
        maxH: Int,
        dataSaver: Boolean
    ): Pair<String, String> {
        val payload = JSONObject().apply {
            put("sdp", sdp)
            put("displayID", displayId)
            put("fps", if (dataSaver) 30 else fps)
            put("audio", false)
            put("showCursor", false)
            put("maxBitrateMbps", if (dataSaver) 3 else 25)
            put("maxWidth", (maxW / 2) * 2)
            put("maxHeight", (maxH / 2) * 2)
            if (hevcLevel > 0) {
                put("preferredCodec", "H265")
                put("hevcLevel", hevcLevel)
            } else {
                put("codec", "H264")
            }
        }
        val conn = openWithOrigin("/api/offer", "POST")
        val ans = try {
            conn.outputStream.use { it.write(payload.toString().toByteArray()) }
            val code = conn.responseCode
            if (code != 200) throw HttpStatusException("/api/offer", code)
            JSONObject(conn.inputStream.bufferedReader().use { it.readText() })
        } finally {
            conn.disconnect()
        }
        return ans.getString("sessionID") to ans.getString("sdp")
    }

    fun deleteSessionBestEffort(sessionId: String) {
        runCatching {
            val conn = openWithOrigin("/api/sessions/$sessionId", "DELETE")
            try {
                conn.responseCode
            } finally {
                conn.disconnect()
            }
        }
    }
}
