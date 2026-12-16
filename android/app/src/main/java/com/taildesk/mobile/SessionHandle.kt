package com.taildesk.mobile

import java.util.concurrent.CountDownLatch
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.locks.ReentrantReadWriteLock

/**
 * 包住一個原生 handle，保證三件事：
 * - 原生的 destroy 只會被呼叫一次；
 * - destroy 不會和同一個 handle 的其他呼叫同時進行（讀寫鎖：一般呼叫拿讀鎖，destroy 拿寫鎖）；
 * - destroy 開始之後，任何執行緒再用這個 handle 都變成空動作。
 *
 * [destroy] 會等原生的 IO 執行緒結束，所以不能在主執行緒上呼叫，
 * 也不能在 [NativeBridge.Listener] 的回呼裡或 [use] 的區塊裡呼叫（會自己卡住自己）。
 * Listener 的回呼也不能呼叫 [use]：destroy 正在等 IO 執行緒時，IO 執行緒不能反過來等這個物件。
 *
 * 沒有 `android.*` 的匯入；[destroyNative] 可以換掉，方便在桌面的 JVM 上測試。
 */
class SessionHandle(
    private val raw: Long,
    private val destroyNative: (Long) -> Unit = { NativeBridge.destroySession(it) }
) {
    private val lock = ReentrantReadWriteLock()
    private val closing = AtomicBoolean(false)
    private val destroyed = CountDownLatch(1)

    val isClosed: Boolean
        get() = closing.get()

    /**
     * handle 還能用就執行 [block] 並回傳結果；已經（或正在）destroy 就回 null，不執行。
     *
     * @param wait 已經開始 destroy 時要不要等它做完再回來。
     *   一般呼叫傳 false，直接略過；Surface 要消失時傳 true，
     *   這樣回來的時候解碼器一定已經不再用那個 Surface。
     */
    fun <T> use(wait: Boolean = false, block: (Long) -> T): T? {
        val read = lock.readLock()
        // tryLock 只有在寫鎖被別的執行緒拿著（也就是 destroy 進行中）時才會失敗
        if (!closing.get() && read.tryLock()) {
            try {
                if (!closing.get()) return block(raw)
            } finally {
                read.unlock()
            }
        }
        if (wait) {
            try {
                destroyed.await()
            } catch (e: InterruptedException) {
                Thread.currentThread().interrupt()
            }
        }
        return null
    }

    /** 關閉並釋放。可以重複呼叫，只有第一次會做事 */
    fun destroy() {
        if (!closing.compareAndSet(false, true)) return
        val write = lock.writeLock()
        // 等正在進行的呼叫做完；closing 已經設了，不會再有新的呼叫進來
        write.lock()
        try {
            destroyNative(raw)
        } finally {
            write.unlock()
            destroyed.countDown()
        }
    }
}
