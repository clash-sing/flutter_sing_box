package com.clashsing.flutter_sing_box.cs

import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread
import kotlin.test.Test
import kotlin.test.assertFalse
import kotlin.test.assertTrue

/** 检查进程只在空闲够久以后退出，退出和新的检查不会同时发生。 */
internal class IdleExitTest {
    private val exited = CountDownLatch(1)
    private val idleExit = IdleExit(300) { exited.countDown() }

    private fun exitedWithin(millis: Long) = exited.await(millis, TimeUnit.MILLISECONDS)

    @Test
    fun idleLongEnough_exits() {
        idleExit.busy()
        idleExit.idle()
        assertFalse(exitedWithin(100))
        assertTrue(exitedWithin(5000))
    }

    @Test
    fun busy_neverExits() {
        idleExit.idle()
        idleExit.busy()
        assertFalse(exitedWithin(900))
    }

    @Test
    fun idleAgain_countsFromTheStart() {
        val slow = IdleExit(1000) { exited.countDown() }
        slow.idle()
        Thread.sleep(600)
        slow.busy()
        slow.idle()
        assertFalse(exitedWithin(700))
        assertTrue(exitedWithin(5000))
    }

    @Test
    fun newCheckDuringExit_isNotAccepted() {
        val exiting = CountDownLatch(1)
        val processGone = CountDownLatch(1)
        val accepted = CountDownLatch(1)
        val leaving = IdleExit(1) { exiting.countDown(); processGone.await() }
        leaving.idle()
        assertTrue(exiting.await(5, TimeUnit.SECONDS))
        thread(isDaemon = true) { leaving.busy(); accepted.countDown() }
        assertFalse(accepted.await(300, TimeUnit.MILLISECONDS))
        processGone.countDown()
    }
}
