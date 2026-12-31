package com.clashsing.flutter_sing_box.cs

import android.content.Context
import android.content.ServiceConnection
import android.os.DeadObjectException
import android.os.IBinder
import android.os.ParcelFileDescriptor
import com.clashsing.flutter_sing_box.aidl.IConfigCheckService
import kotlinx.coroutines.runBlocking
import org.mockito.ArgumentMatchers.any
import org.mockito.ArgumentMatchers.anyInt
import org.mockito.ArgumentMatchers.anyLong
import org.mockito.Mockito
import org.mockito.Mockito.times
import java.util.concurrent.CountDownLatch
import kotlin.concurrent.thread
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals

/** 检查进程的各种结局都只得到一个结果，而且最后都解绑。 */
internal class ConfigCheckerTest {
    private val service = Mockito.mock(IConfigCheckService::class.java)
    private val binder = Mockito.mock(IBinder::class.java).also {
        Mockito.`when`(it.queryLocalInterface(Mockito.anyString())).thenReturn(service)
    }
    private val context = Mockito.mock(Context::class.java)
    private val release = CountDownLatch(1)
    private val checker = ConfigChecker(context) { Mockito.mock(ParcelFileDescriptor::class.java) }

    @AfterTest
    fun tearDown() = release.countDown()

    private fun onBind(bound: Boolean = true, connect: (ServiceConnection) -> Unit) {
        Mockito.`when`(context.bindService(any(), any<ServiceConnection>(), anyInt())).thenAnswer {
            val connection = it.getArgument<ServiceConnection>(1)
            thread { connect(connection) }
            bound
        }
    }

    private fun check(timeoutMillis: Long = 5000, binds: Int = 1): Map<String, String?> {
        val result = runBlocking { checker.check(ByteArray(3), timeoutMillis) }
        Mockito.verify(context, times(binds)).bindService(any(), any<ServiceConnection>(), anyInt())
        Mockito.verify(context, times(binds)).unbindService(any())
        return result
    }

    @Test
    fun accepted_isPassed() {
        onBind { it.onServiceConnected(null, binder) }
        assertEquals("passed", check()["result"])
    }

    @Test
    fun kernelError_isRefused() {
        Mockito.`when`(service.check(any(), anyLong())).thenReturn("initialize outbound[1]: x")
        onBind { it.onServiceConnected(null, binder) }
        assertEquals(mapOf("result" to "refused", "message" to "initialize outbound[1]: x"), check())
    }

    @Test
    fun processDies_isIncomplete() {
        Mockito.`when`(service.check(any(), anyLong())).thenThrow(DeadObjectException())
        onBind { it.onServiceConnected(null, binder); it.onServiceDisconnected(null) }
        assertEquals("incomplete", check()["result"])
    }

    @Test
    fun processDiesBeforeConnecting_isIncomplete() {
        onBind { it.onBindingDied(null) }
        assertEquals("incomplete", check()["result"])
    }

    @Test
    fun cannotBind_isIncomplete() {
        onBind(bound = false) {}
        assertEquals("incomplete", check()["result"])
    }

    @Test
    fun bindThrows_isIncomplete() {
        Mockito.`when`(context.bindService(any(), any<ServiceConnection>(), anyInt()))
            .thenThrow(SecurityException())
        assertEquals("incomplete", check()["result"])
    }

    @Test
    fun neverConnects_timesOut() {
        onBind {}
        assertEquals(mapOf("result" to "incomplete", "message" to "timeout"), check(100))
    }

    @Test
    fun processExitsBeforeConnecting_bindsAgain() {
        var binds = 0
        onBind { if (++binds == 2) it.onServiceConnected(null, binder) }
        assertEquals("passed", check(binds = 2)["result"])
    }

    @Test
    fun slowProcessStart_waitsUntilTheTimeLimit() {
        var binds = 0
        onBind { if (++binds == 2) { Thread.sleep(2000); it.onServiceConnected(null, binder) } }
        assertEquals("passed", check(binds = 2)["result"])
    }

    @Test
    fun firstConnectionComesLate_isAskedOnlyOnce() {
        val late = Mockito.mock(IBinder::class.java)
        var binds = 0
        onBind {
            if (++binds == 1) {
                Thread.sleep(1200)
                it.onServiceConnected(null, late)
                it.onServiceDisconnected(null)
            } else {
                Thread.sleep(600)
                it.onServiceConnected(null, binder)
            }
        }
        assertEquals("passed", check(binds = 2)["result"])
        Mockito.verifyNoInteractions(late)
        Mockito.verify(service).check(any(), anyLong())
    }

    @Test
    fun neverConnectsAgain_timesOut() {
        onBind {}
        assertEquals(mapOf("result" to "incomplete", "message" to "timeout"), check(1500, binds = 2))
    }

    @Test
    fun slowReply_isNotAskedAgain() {
        Mockito.`when`(service.check(any(), anyLong())).thenAnswer { Thread.sleep(1500); null }
        onBind { it.onServiceConnected(null, binder) }
        assertEquals("passed", check()["result"])
    }

    @Test
    fun neverReplies_timesOut() {
        Mockito.`when`(service.check(any(), anyLong())).thenAnswer { release.await(); null }
        onBind { it.onServiceConnected(null, binder) }
        assertEquals(mapOf("result" to "incomplete", "message" to "timeout"), check(100))
    }

    @Test
    fun serviceGetsTheTimeLeft() {
        var left = 0L
        Mockito.`when`(service.check(any(), anyLong())).thenAnswer { left = it.getArgument(1); null }
        onBind { Thread.sleep(200); it.onServiceConnected(null, binder) }
        check(5000)
        assert(left in 1..4800) { "left=$left" }
    }
}
