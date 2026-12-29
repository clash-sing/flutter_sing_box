package com.clashsing.flutter_sing_box.cs

import java.util.Timer
import java.util.TimerTask
import kotlin.concurrent.schedule

/** 空闲满 [idleMillis] 时调用 [exit]，中途又忙起来就重新计时。 */
internal class IdleExit(private val idleMillis: Long, private val exit: () -> Unit) {
    private val timer = Timer(true)
    private var pending: TimerTask? = null

    /** 开始忙。正在退出时不会返回：调用方不会以为自己还能用这个进程。 */
    @Synchronized
    fun busy() {
        pending?.cancel()
        pending = null
    }

    /** 开始空闲。 */
    @Synchronized
    fun idle() {
        busy()
        pending = timer.schedule(idleMillis) { exitIfStillIdle(this) }
    }

    /** 拿着锁退出，这样退出和 [busy] 不会同时发生。 */
    @Synchronized
    private fun exitIfStillIdle(task: TimerTask) {
        if (pending === task) exit()
    }
}
