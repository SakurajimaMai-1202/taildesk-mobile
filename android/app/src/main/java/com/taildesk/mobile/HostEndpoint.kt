package com.taildesk.mobile

import java.net.URI
import java.net.URISyntaxException

/**
 * 使用者輸入的主機網址，檢查過之後才會變成這個型別。[SessionController] 只收這個型別，
 * 所以沒檢查過的網址不會被拿去連線。沒有 `android.*` 的匯入。
 *
 * 規則（規格第 4 節）：
 * - `https://…` 是 Tailscale Serve 模式，靠 tailnet 身分認證，不用 token。
 * - `http://…` 是 Direct 模式，token 和 Cookie 都是明文傳。這裡只接受主機部分是
 *   私有網段或 Tailscale 網段的 IPv4 位址（10/8、172.16/12、192.168/16、100.64/10），
 *   主機名稱和其他位址一律拒絕。Android 的網路安全設定沒辦法依網段開放明文 HTTP，
 *   所以範圍是在這裡收窄的（見 `res/xml/network_security_config.xml`）。
 *
 * @property url 補上協定之後的網址，大小寫照使用者輸入（網址裡的 token 分大小寫）
 * @property host 小寫的主機部分
 */
class HostEndpoint private constructor(
    val url: String,
    val host: String,
    val isDirectMode: Boolean
) {
    enum class Problem {
        EMPTY,
        MALFORMED,
        UNSUPPORTED_SCHEME,

        /** `http://` 後面不是私有網段或 Tailscale 網段的 IPv4 位址 */
        CLEARTEXT_NOT_PRIVATE_IPV4
    }

    sealed class Parsed {
        data class Ok(val endpoint: HostEndpoint) : Parsed()
        data class Rejected(val problem: Problem) : Parsed()
    }

    companion object {
        /**
         * 沒寫協定時：開頭是 IPv4 位址就當成 `http://`（Direct 模式），其他當成 `https://`（Serve 模式）。
         */
        fun parse(input: String): Parsed {
            val text = input.trim()
            if (text.isEmpty()) return Parsed.Rejected(Problem.EMPTY)

            val withScheme = if (text.contains("://")) {
                text
            } else {
                val hostPart = text.substringBefore('/').substringBefore('?').substringBefore(':')
                if (ipv4Octets(hostPart) != null) "http://$text" else "https://$text"
            }

            val uri = try {
                URI(withScheme)
            } catch (e: URISyntaxException) {
                return Parsed.Rejected(Problem.MALFORMED)
            }
            val scheme = uri.scheme?.lowercase() ?: return Parsed.Rejected(Problem.MALFORMED)
            val host = uri.host?.lowercase() ?: return Parsed.Rejected(Problem.MALFORMED)
            // 網址裡夾帶帳號密碼的寫法不支援
            if (host.isEmpty() || uri.rawUserInfo != null) return Parsed.Rejected(Problem.MALFORMED)
            if (uri.port == 0 || uri.port > 65535) return Parsed.Rejected(Problem.MALFORMED)

            return when (scheme) {
                "https" -> Parsed.Ok(HostEndpoint(withScheme, host, isDirectMode = false))
                "http" ->
                    if (isPrivateIpv4(host)) {
                        Parsed.Ok(HostEndpoint(withScheme, host, isDirectMode = true))
                    } else {
                        Parsed.Rejected(Problem.CLEARTEXT_NOT_PRIVATE_IPV4)
                    }
                else -> Parsed.Rejected(Problem.UNSUPPORTED_SCHEME)
            }
        }

        /** 10.0.0.0/8、172.16.0.0/12、192.168.0.0/16 或 100.64.0.0/10 的 IPv4 位址（只看字面，不查 DNS） */
        fun isPrivateIpv4(host: String): Boolean {
            val o = ipv4Octets(host) ?: return false
            return o[0] == 10 ||
                (o[0] == 172 && o[1] in 16..31) ||
                (o[0] == 192 && o[1] == 168) ||
                isTailscaleRange(o)
        }

        /** 100.64.0.0/10（Tailscale 用的網段）的 IPv4 位址 */
        fun isTailscaleIpv4(host: String): Boolean {
            val o = ipv4Octets(host) ?: return false
            return isTailscaleRange(o)
        }

        private fun isTailscaleRange(o: IntArray): Boolean = o[0] == 100 && o[1] in 64..127

        /** 四段十進位、每段 0 到 255 才算；不接受 0x、八進位或省略的寫法 */
        private fun ipv4Octets(text: String): IntArray? {
            val parts = text.split('.')
            if (parts.size != 4) return null
            val out = IntArray(4)
            for ((i, part) in parts.withIndex()) {
                if (part.isEmpty() || part.length > 3 || !part.all { it in '0'..'9' }) return null
                if (part.length > 1 && part[0] == '0') return null
                val value = part.toInt()
                if (value > 255) return null
                out[i] = value
            }
            return out
        }
    }
}
