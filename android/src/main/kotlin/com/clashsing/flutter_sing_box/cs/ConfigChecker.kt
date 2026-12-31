package com.clashsing.flutter_sing_box.cs

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.os.IBinder
import android.os.ParcelFileDescriptor
import com.clashsing.flutter_sing_box.aidl.IConfigCheckService
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import java.io.IOException

/** 请 [ConfigCheckService] 检查配置，把结果写成 Dart 那边认的样子。 */
internal class ConfigChecker(
    private val context: Context,
    private val openPipe: (ByteArray) -> ParcelFileDescriptor = ::pipeOf,
) {
    /** 在 [timeoutMillis] 内一定返回，返回后不再占用检查进程。 */
    suspend fun check(config: ByteArray, timeoutMillis: Long): Map<String, String?> {
        val deadline = System.nanoTime() + timeoutMillis * 1_000_000
        val left = { (deadline - System.nanoTime()) / 1_000_000 }
        // 正好赶上检查进程空闲退出时，系统要过一段时间才重新启动它；断开再连，会马上启动新的进程。
        // 只重连一次，第二次一直等到时限：进程启动得慢时，反复重连会一直连不上
        return checkOnce(config, minOf(timeoutMillis, RECONNECT_MILLIS), left)
            ?: (if (left() > 0) checkOnce(config, left(), left) else null)
            ?: incomplete("timeout")
    }

    /** 过了 [connectMillis] 还没连上时返回 null，这时还没有交出配置，可以再来一次。 */
    private suspend fun checkOnce(
        config: ByteArray,
        connectMillis: Long,
        left: () -> Long,
    ): Map<String, String?>? {
        val connected = CompletableDeferred<IBinder?>()
        val reply = CompletableDeferred<Map<String, String?>>()
        val connection = object : ServiceConnection {
            override fun onServiceConnected(name: ComponentName?, service: IBinder) {
                connected.complete(service)
            }

            override fun onServiceDisconnected(name: ComponentName?) = died()

            override fun onBindingDied(name: ComponentName?) = died()

            private fun died() {
                reply.complete(incomplete("process died"))
                connected.complete(null)
            }
        }
        try {
            val intent = Intent(context, ConfigCheckService::class.java)
            if (!context.bindService(intent, connection, Context.BIND_AUTO_CREATE)) {
                return incomplete("cannot bind")
            }
            withTimeoutOrNull(connectMillis) { connected.join() } ?: return null
            connected.await()?.let { service ->
                // 要等到检查做完才返回，时限到了也停不下来，所以不在这里等它
                io.launch { reply.complete(ask(service, config, left())) }
            }
            return withTimeoutOrNull(left()) { reply.await() } ?: incomplete("timeout")
        } catch (e: SecurityException) {
            return incomplete("cannot bind")
        } finally {
            // 绑定没有成功也要解绑；从来没有登记过时会抛异常
            runCatching { context.unbindService(connection) }
        }
    }

    private fun ask(binder: IBinder, config: ByteArray, timeoutMillis: Long): Map<String, String?> =
        try {
            val error = openPipe(config).use {
                IConfigCheckService.Stub.asInterface(binder).check(it, timeoutMillis)
            }
            if (error == null) mapOf("result" to "passed")
            else mapOf("result" to "refused", "message" to error)
        } catch (e: Exception) {
            incomplete(e.javaClass.simpleName)
        }

    private fun incomplete(reason: String) = mapOf("result" to "incomplete", "message" to reason)

    private companion object {
        /** 检查进程没在运行时，平时几百毫秒就能连上。 */
        const val RECONNECT_MILLIS = 1000L

        val io = CoroutineScope(SupervisorJob() + Dispatchers.IO)

        /** 配置可以有几 MB，超过一次跨进程调用能带的大小，所以用管道传。 */
        fun pipeOf(bytes: ByteArray): ParcelFileDescriptor {
            val (readEnd, writeEnd) = ParcelFileDescriptor.createPipe()
            io.launch {
                try {
                    ParcelFileDescriptor.AutoCloseOutputStream(writeEnd).use { it.write(bytes) }
                } catch (e: IOException) {
                    // 检查进程没读完就退出了，结果由 ask 给出
                }
            }
            return readEnd
        }
    }
}
