package com.taildesk.mobile

import android.app.Activity
import android.content.Context
import android.os.Build
import android.os.Bundle
import android.view.View
import android.view.WindowInsets
import android.view.WindowManager
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.widget.Button
import android.widget.EditText
import android.widget.TextView
import android.widget.Toast
import java.util.Locale

/**
 * 唯一的畫面：輸入主機網址和 token → 連線 → 遠端畫面、文字輸入、中斷。
 * 用系統內建的 View，沒有用 Compose 或 androidx。這個檔案沒有編譯過，也沒有在裝置上跑過。
 *
 * 連線的流程和重連都在 [SessionController] 裡；這裡只把它回報的狀態換成畫面上的字。
 * token 只留在輸入框裡，不寫到磁碟，App 被系統收掉之後要重新輸入。
 */
class MainActivity : Activity() {
    private lateinit var connectPanel: View
    private lateinit var sessionPanel: View
    private lateinit var hostInput: EditText
    private lateinit var tokenInput: EditText
    private lateinit var connectMessage: TextView
    private lateinit var sessionStatus: TextView
    private lateinit var sessionView: RemoteSessionView
    private lateinit var sasButton: View
    private lateinit var textRow: View
    private lateinit var textInput: EditText

    private var controller: SessionController? = null

    /** 「主機版本沒有核對過」一次連線只提醒一次 */
    private var warnedHostVersion = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContentView(R.layout.activity_main)

        connectPanel = findViewById(R.id.connect_panel)
        sessionPanel = findViewById(R.id.session_panel)
        hostInput = findViewById(R.id.host_input)
        tokenInput = findViewById(R.id.token_input)
        connectMessage = findViewById(R.id.connect_message)
        sessionStatus = findViewById(R.id.session_status)
        sessionView = findViewById(R.id.session_view)
        sasButton = findViewById(R.id.sas_button)
        textRow = findViewById(R.id.text_row)
        textInput = findViewById(R.id.text_input)

        applyInsetsAsPadding(findViewById(R.id.root))

        findViewById<Button>(R.id.connect_button).setOnClickListener { connect() }
        tokenInput.setOnEditorActionListener { _, actionId, _ ->
            if (actionId == EditorInfo.IME_ACTION_GO) {
                connect()
                true
            } else {
                false
            }
        }

        findViewById<Button>(R.id.disconnect_button).setOnClickListener {
            endSession(getString(R.string.status_disconnected))
        }
        findViewById<Button>(R.id.keyboard_button).setOnClickListener { toggleTextRow() }
        sasButton.setOnClickListener { reportIfNotSent(controller?.sendSas()) }
        findViewById<Button>(R.id.send_button).setOnClickListener { sendTypedText() }
        findViewById<Button>(R.id.enter_button).setOnClickListener { reportIfNotSent(controller?.tapKey("Enter")) }
        findViewById<Button>(R.id.backspace_button).setOnClickListener {
            reportIfNotSent(controller?.tapKey("Backspace"))
        }
        textInput.setOnEditorActionListener { _, actionId, _ ->
            if (actionId == EditorInfo.IME_ACTION_SEND) {
                sendTypedText()
                true
            } else {
                false
            }
        }
    }

    override fun onStart() {
        super.onStart()
        // 回到前景：要一張關鍵幀，畫面才不用等到主機下一次自己送
        controller?.onForeground()
    }

    override fun onDestroy() {
        controller?.stop()
        controller = null
        super.onDestroy()
    }

    /**
     * targetSdk 35 之後視窗一律畫到系統列底下，這裡把狀態列、導覽列、瀏海和螢幕鍵盤佔掉的地方
     * 當成 padding 留出來，螢幕鍵盤出現時文字輸入列才不會被蓋住。
     */
    private fun applyInsetsAsPadding(root: View) {
        root.setOnApplyWindowInsetsListener { view, insets ->
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                val bars = insets.getInsets(
                    WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout() or WindowInsets.Type.ime()
                )
                view.setPadding(bars.left, bars.top, bars.right, bars.bottom)
            } else {
                @Suppress("DEPRECATION")
                view.setPadding(
                    insets.systemWindowInsetLeft,
                    insets.systemWindowInsetTop,
                    insets.systemWindowInsetRight,
                    insets.systemWindowInsetBottom
                )
            }
            insets
        }
    }

    private fun connect() {
        if (controller != null) return
        val endpoint = when (val parsed = HostEndpoint.parse(hostInput.text.toString())) {
            is HostEndpoint.Parsed.Ok -> parsed.endpoint
            is HostEndpoint.Parsed.Rejected -> {
                connectMessage.text = getString(
                    when (parsed.problem) {
                        HostEndpoint.Problem.EMPTY -> R.string.problem_empty
                        HostEndpoint.Problem.MALFORMED -> R.string.problem_malformed
                        HostEndpoint.Problem.UNSUPPORTED_SCHEME -> R.string.problem_scheme
                        HostEndpoint.Problem.CLEARTEXT_NOT_PRIVATE_IPV4 -> R.string.problem_cleartext
                    }
                )
                return
            }
        }

        hideKeyboard(hostInput)
        connectMessage.text = ""
        warnedHostVersion = false
        sasButton.visibility = View.GONE
        textRow.visibility = View.GONE
        textInput.setText("")
        sessionStatus.text = getString(R.string.status_connecting)
        connectPanel.visibility = View.GONE
        sessionPanel.visibility = View.VISIBLE
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)

        val created = SessionController(
            this,
            sessionView,
            endpoint,
            tokenInput.text.toString(),
            object : SessionController.Callbacks {
                override fun onStatus(status: SessionLogic.Status) = showStatus(status)
                override fun onNotice(notice: SessionLogic.Notice) = showNotice(notice)
                override fun onHostInfo(platform: String, hostVersion: String) = showHostInfo(platform, hostVersion)
            }
        )
        controller = created
        created.start()
    }

    /** 停掉目前的連線，回到連線畫面，並在那裡顯示 message */
    private fun endSession(message: String) {
        controller?.stop()
        controller = null
        hideKeyboard(textInput)
        window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        sessionPanel.visibility = View.GONE
        connectPanel.visibility = View.VISIBLE
        connectMessage.text = message
    }

    private fun showStatus(status: SessionLogic.Status) {
        when (status) {
            SessionLogic.Status.Connecting -> sessionStatus.text = getString(R.string.status_connecting)
            SessionLogic.Status.Connected -> sessionStatus.text = getString(R.string.status_connected)
            SessionLogic.Status.Unstable -> sessionStatus.text = getString(R.string.status_unstable)
            is SessionLogic.Status.Reconnecting -> sessionStatus.text = getString(
                R.string.status_reconnecting,
                String.format(Locale.ROOT, "%.1f", status.delayMs / 1000.0),
                status.attempt
            )
            is SessionLogic.Status.Ended -> {
                endSession(describe(status.reason))
                if (status.reason == SessionLogic.EndReason.NeedToken) tokenInput.requestFocus()
            }
        }
    }

    private fun describe(reason: SessionLogic.EndReason): String = when (reason) {
        SessionLogic.EndReason.NeedToken -> getString(R.string.end_need_token)
        is SessionLogic.EndReason.HostRefused ->
            if (reason.status == 429) {
                getString(R.string.end_too_many_attempts)
            } else {
                getString(R.string.end_host_refused, reason.status)
            }
        SessionLogic.EndReason.Unreachable -> getString(R.string.end_unreachable)
        SessionLogic.EndReason.BadResponse -> getString(R.string.end_bad_response)
        SessionLogic.EndReason.HostNotReady -> getString(R.string.end_host_not_ready)
        SessionLogic.EndReason.NoDisplay -> getString(R.string.end_no_display)
        SessionLogic.EndReason.NoLocalAddress -> getString(R.string.end_no_local_address)
        is SessionLogic.EndReason.StartFailed -> getString(R.string.end_start_failed, reason.code)
        is SessionLogic.EndReason.DecoderFailed -> getString(R.string.end_decoder_failed, reason.message)
        is SessionLogic.EndReason.EngineFailed -> getString(R.string.end_engine_failed, reason.message)
        SessionLogic.EndReason.GaveUpReconnecting -> getString(R.string.end_gave_up)
        SessionLogic.EndReason.ClosedUnexpectedly -> getString(R.string.end_closed)
        is SessionLogic.EndReason.Unexpected -> getString(R.string.end_unexpected, reason.what)
    }

    private fun showNotice(notice: SessionLogic.Notice) {
        val text = when (notice) {
            is SessionLogic.Notice.TextNotTyped -> getString(R.string.notice_text_not_typed, notice.count)
            SessionLogic.Notice.FallingBackToH264 -> getString(R.string.notice_fallback_h264)
            SessionLogic.Notice.SasFailed -> getString(R.string.notice_sas_failed)
        }
        Toast.makeText(this, text, Toast.LENGTH_LONG).show()
    }

    private fun showHostInfo(platform: String, hostVersion: String) {
        // Ctrl+Alt+Del 只有 Windows 主機會處理
        sasButton.visibility = if (platform.equals("windows", ignoreCase = true)) View.VISIBLE else View.GONE
        if (!warnedHostVersion && !SessionLogic.isVerifiedHostVersion(hostVersion)) {
            warnedHostVersion = true
            Toast.makeText(this, getString(R.string.notice_unverified_host, hostVersion), Toast.LENGTH_LONG).show()
        }
    }

    private fun toggleTextRow() {
        if (textRow.visibility == View.VISIBLE) {
            hideKeyboard(textInput)
            textRow.visibility = View.GONE
        } else {
            textRow.visibility = View.VISIBLE
            textInput.requestFocus()
            val imm = getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager
            imm.showSoftInput(textInput, InputMethodManager.SHOW_IMPLICIT)
        }
    }

    /** 把輸入框裡已經確定的文字送到主機。送出去了才清空，沒送成就留著 */
    private fun sendTypedText() {
        val text = textInput.text.toString()
        if (text.isEmpty()) return
        if (controller?.sendText(text) == true) {
            textInput.setText("")
        } else {
            reportIfNotSent(false)
        }
    }

    private fun reportIfNotSent(sent: Boolean?) {
        if (sent != true) {
            Toast.makeText(this, getString(R.string.notice_not_sent), Toast.LENGTH_SHORT).show()
        }
    }

    private fun hideKeyboard(view: View) {
        val imm = getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager
        imm.hideSoftInputFromWindow(view.windowToken, 0)
    }
}
