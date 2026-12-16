package com.taildesk.mobile

import android.util.Log

/**
 * 除錯記錄。平常不輸出；`adb shell setprop log.tag.TailDesk DEBUG` 之後才寫進 logcat。
 * 只記座標、次數和狀態，不記打的字、主機位址和權杖。
 */
object DebugLog {
    const val TAG = "TailDesk"

    val enabled: Boolean
        get() = Log.isLoggable(TAG, Log.DEBUG)

    inline fun d(message: () -> String) {
        if (enabled) Log.d(TAG, message())
    }
}
