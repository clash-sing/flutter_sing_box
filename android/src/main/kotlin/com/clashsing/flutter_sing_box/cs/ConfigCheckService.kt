package com.clashsing.flutter_sing_box.cs

import android.app.Service
import android.content.Intent
import android.os.IBinder
import android.os.ParcelFileDescriptor
import com.clashsing.flutter_sing_box.aidl.IConfigCheckService
import io.nekohasekai.libbox.Libbox
import java.io.IOException
import java.util.Timer
import kotlin.concurrent.schedule

/**
 * 在单独的 `:check` 进程里用内核检查一份配置，不启动代理。
 *
 * 配置来自订阅，内核遇到它崩溃或卡住时，只影响这个进程，App 和正在用的 VPN 都不受影响。
 * 没有检查要做时进程自己退出，把内存还给系统。
 */
class ConfigCheckService : Service() {
    override fun onCreate() = idleExit.busy()

    // 每次检查都单独绑定，全部解绑以后才走到这里
    override fun onDestroy() = idleExit.idle()

    override fun onBind(intent: Intent?): IBinder = object : IConfigCheckService.Stub() {
        override fun check(config: ParcelFileDescriptor, timeoutMillis: Long): String? {
            // 内核的检查没有时限，也停不下来：到时限时整个进程退出。这里没有要收尾的状态
            val watchdog = Timer(true)
            watchdog.schedule(timeoutMillis.coerceAtLeast(0)) { Runtime.getRuntime().halt(0) }
            try {
                val text = try {
                    ParcelFileDescriptor.AutoCloseInputStream(config).use { it.readBytes() }.decodeToString()
                } catch (e: IOException) {
                    // 跨进程只能传少数几种异常，其余的会让进程崩溃
                    throw IllegalStateException(e.javaClass.simpleName)
                }
                return try {
                    Libbox.checkConfig(text)
                    null
                } catch (e: Exception) {
                    e.message.orEmpty().take(MAX_ERROR_LENGTH)
                }
            } finally {
                watchdog.cancel()
            }
        }
    }

    private companion object {
        /** 只要开头的出错位置：后面可能是整个文件的内容。 */
        const val MAX_ERROR_LENGTH = 200

        /**
         * 更新全部订阅时，两次检查之间通常不到 5 秒，进程不用反复启动；较新的系统大约在 10 秒后冻结
         * 用不到的进程，计时会停住，要在那之前退出。
         */
        const val IDLE_MILLIS = 5000L

        /** 整个进程共用一个：每次检查都可能是新的服务实例。 */
        val idleExit = IdleExit(IDLE_MILLIS) { Runtime.getRuntime().halt(0) }
    }
}
