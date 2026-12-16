package com.taildesk.mobile

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import kotlin.concurrent.thread

/**
 * [SessionHandle] 的 JVM 單元測試。destroy 用測試自己給的函式代替，不呼叫 NativeBridge。
 */
class SessionHandleTest {
    private val waitSeconds = 10L

    @Test
    fun usePassesTheRawHandleAndReturnsTheBlockValue() {
        val handle = SessionHandle(42L) { }
        assertEquals(43L, handle.use { it + 1 })
        assertFalse(handle.isClosed)
    }

    @Test
    fun destroyCallsNativeExactlyOnce() {
        val destroyedWith = mutableListOf<Long>()
        val handle = SessionHandle(7L) { destroyedWith += it }
        handle.destroy()
        handle.destroy()
        assertEquals(listOf(7L), destroyedWith)
        assertTrue(handle.isClosed)
    }

    @Test
    fun destroyFromManyThreadsCallsNativeExactlyOnce() {
        val calls = AtomicInteger()
        val handle = SessionHandle(7L) { calls.incrementAndGet() }
        val go = CountDownLatch(1)
        val threads = List(8) {
            thread {
                go.await()
                handle.destroy()
            }
        }
        go.countDown()
        threads.forEach { it.join(TimeUnit.SECONDS.toMillis(waitSeconds)) }
        assertEquals(1, calls.get())
    }

    @Test
    fun useAfterDestroyDoesNotRunTheBlock() {
        val handle = SessionHandle(7L) { }
        handle.destroy()
        var ran = false
        assertNull(handle.use { ran = true })
        assertNull(handle.use(wait = true) { ran = true })
        assertFalse(ran)
    }

    @Test
    fun destroyWaitsForACallThatIsStillRunning() {
        val nativeDestroyed = AtomicBoolean(false)
        val handle = SessionHandle(7L) { nativeDestroyed.set(true) }
        val inside = CountDownLatch(1)
        val release = CountDownLatch(1)
        val sawDestroyedInsideCall = AtomicBoolean(false)

        val user = thread {
            handle.use {
                inside.countDown()
                release.await()
                sawDestroyedInsideCall.set(nativeDestroyed.get())
            }
        }
        assertTrue(inside.await(waitSeconds, TimeUnit.SECONDS))

        val destroyer = thread { handle.destroy() }
        // destroy 要等上面那個呼叫結束，所以這段時間 native 還沒被 destroy
        destroyer.join(200)
        assertTrue(destroyer.isAlive)
        assertFalse(nativeDestroyed.get())

        release.countDown()
        user.join(TimeUnit.SECONDS.toMillis(waitSeconds))
        destroyer.join(TimeUnit.SECONDS.toMillis(waitSeconds))
        assertFalse(destroyer.isAlive)
        assertTrue(nativeDestroyed.get())
        assertFalse(sawDestroyedInsideCall.get())
    }

    @Test
    fun useDuringDestroyReturnsAtOnceWithoutRunning() {
        val inDestroy = CountDownLatch(1)
        val finishDestroy = CountDownLatch(1)
        val handle = SessionHandle(7L) {
            inDestroy.countDown()
            finishDestroy.await()
        }
        val destroyer = thread { handle.destroy() }
        assertTrue(inDestroy.await(waitSeconds, TimeUnit.SECONDS))

        var ran = false
        assertNull(handle.use { ran = true })
        assertFalse(ran)
        assertTrue(handle.isClosed)

        finishDestroy.countDown()
        destroyer.join(TimeUnit.SECONDS.toMillis(waitSeconds))
        assertFalse(destroyer.isAlive)
    }

    @Test
    fun waitingUseReturnsOnlyAfterDestroyFinished() {
        val inDestroy = CountDownLatch(1)
        val finishDestroy = CountDownLatch(1)
        val destroyFinished = AtomicBoolean(false)
        val handle = SessionHandle(7L) {
            inDestroy.countDown()
            finishDestroy.await()
            destroyFinished.set(true)
        }
        val destroyer = thread { handle.destroy() }
        assertTrue(inDestroy.await(waitSeconds, TimeUnit.SECONDS))

        val ran = AtomicBoolean(false)
        val finishedWhenWaiterReturned = AtomicBoolean(false)
        val waiter = thread {
            handle.use(wait = true) { ran.set(true) }
            finishedWhenWaiterReturned.set(destroyFinished.get())
        }
        waiter.join(200)
        assertTrue("destroy 還沒做完，等待的呼叫不該回來", waiter.isAlive)

        finishDestroy.countDown()
        waiter.join(TimeUnit.SECONDS.toMillis(waitSeconds))
        destroyer.join(TimeUnit.SECONDS.toMillis(waitSeconds))
        assertFalse(waiter.isAlive)
        assertFalse(ran.get())
        assertTrue(finishedWhenWaiterReturned.get())
    }

    @Test
    fun noCallEverRunsAfterNativeDestroyStarted() {
        repeat(50) {
            val nativeDestroyed = AtomicBoolean(false)
            val violations = AtomicInteger()
            val handle = SessionHandle(7L) { nativeDestroyed.set(true) }
            val go = CountDownLatch(1)
            val users = List(4) {
                thread {
                    go.await()
                    repeat(2_000) {
                        handle.use {
                            if (nativeDestroyed.get()) violations.incrementAndGet()
                        }
                    }
                }
            }
            val destroyer = thread {
                go.await()
                Thread.sleep(1)
                handle.destroy()
            }
            go.countDown()
            users.forEach { it.join(TimeUnit.SECONDS.toMillis(waitSeconds)) }
            destroyer.join(TimeUnit.SECONDS.toMillis(waitSeconds))
            assertEquals(0, violations.get())
            assertTrue(nativeDestroyed.get())
        }
    }
}
