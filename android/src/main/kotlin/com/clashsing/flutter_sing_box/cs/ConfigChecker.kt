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
        val reply = CompletableDeferred<Map<String, String?>>()
        val connection = object : ServiceConnection {
            override fun onServiceConnected(name: ComponentName?, service: IBinder) {
                // 要等到检查做完才返回，不能占着主线程
                io.launch {
                    reply.complete(ask(service, config, (deadline - System.nanoTime()) / 1_000_000))
                }
            }

            override fun onServiceDisconnected(name: ComponentName?) {
                reply.complete(incomplete("process died"))
            }

            override fun onBindingDied(name: ComponentName?) {
                reply.complete(incomplete("process died"))
            }
        }
        try {
            val intent = Intent(context, ConfigCheckService::class.java)
            if (!context.bindService(intent, connection, Context.BIND_AUTO_CREATE)) {
                return incomplete("cannot bind")
            }
            return withTimeoutOrNull(timeoutMillis) { reply.await() } ?: incomplete("timeout")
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
