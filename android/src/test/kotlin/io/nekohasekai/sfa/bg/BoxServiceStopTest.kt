package io.nekohasekai.sfa.bg

import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.ParcelFileDescriptor
import androidx.arch.core.executor.ArchTaskExecutor
import androidx.arch.core.executor.TaskExecutor
import androidx.core.content.ContextCompat
import androidx.lifecycle.LiveData
import com.clashsing.flutter_sing_box.cs.PluginManager
import com.clashsing.flutter_sing_box.utils.ProfileManager
import com.tencent.mmkv.MMKV
import io.nekohasekai.libbox.CommandServer
import io.nekohasekai.libbox.PlatformInterface
import io.nekohasekai.sfa.aidl.IServiceCallback
import io.nekohasekai.sfa.constant.Action
import io.nekohasekai.sfa.constant.Status
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.MainCoroutineDispatcher
import kotlinx.coroutines.Runnable
import org.mockito.ArgumentMatchers.any
import org.mockito.ArgumentMatchers.anyInt
import org.mockito.Mockito
import java.io.File
import kotlin.coroutines.CoroutineContext
import kotlin.test.AfterTest
import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

/** 停止服务：连着时，和连接还没有完成时（例如内核一直在等规则集下载）。 */
internal class BoxServiceStopTest {

    private val service = Mockito.mock(Service::class.java)
    private val statuses = mutableListOf<Status>()
    private var receiver: BroadcastReceiver? = null
    private var startRequests = 0
    private var onReadConfig: () -> Unit = {}
    private lateinit var box: BoxService

    @BeforeTest
    fun setUp() {
        ArchTaskExecutor.getInstance().setDelegate(object : TaskExecutor() {
            override fun executeOnDiskIO(runnable: java.lang.Runnable) = runnable.run()
            override fun postToMainThread(runnable: java.lang.Runnable) = runnable.run()
            override fun isMainThread() = true
        })
        CommandServer.reset()
    }

    @AfterTest
    fun tearDown() = ArchTaskExecutor.getInstance().setDelegate(null)

    @Test
    fun nobodyCancels_startsAndStopsInTheUsualOrder() = run {
        start()
        assertEquals(listOf(Status.Stopped, Status.Starting, Status.Started), statuses)
        assertEquals(listOf("启动内核"), CommandServer.calls)

        box.onRevoke()
        assertEquals(listOf("启动内核", "关闭内核", "关闭服务端"), CommandServer.calls, "连着时停止，内核只关一次")
        assertEquals(listOf(Status.Stopping, Status.Stopped), statuses.drop(3))
        Mockito.verify(service).stopSelf()
    }

    @Test
    fun cancelWhileKernelIsStarting_stopsTheService() = run {
        CommandServer.onStart = { box.onRevoke() }

        start()

        assertStoppedWithoutConnecting()
        assertTrue("关闭内核" in CommandServer.calls)
        Mockito.verify(ConnectionLostNotice).onStopped()
    }

    @Test
    fun cancelBeforeKernelStarts_neverStartsIt() = run {
        onReadConfig = { box.onRevoke() }

        start()

        assertStoppedWithoutConnecting()
        assertFalse("启动内核" in CommandServer.calls)
    }

    // 内核刚开始启动的一小段时间里叫不停：要再叫一次，不能一直等它自己启动完
    @Test
    fun cancelMissedByTheKernel_isAskedAgain() = run {
        CommandServer.onStart = {
            box.onRevoke()
            val giveUp = System.currentTimeMillis() + 5000
            while (CommandServer.calls.count { it == "关闭内核" } < 2 && System.currentTimeMillis() < giveUp) Thread.sleep(10)
            assertTrue(System.currentTimeMillis() < giveUp, "只叫停了一次")
        }

        start()

        assertStoppedWithoutConnecting()
    }

    @Test
    fun tunnelOpenedAtTheLastMoment_isClosed() = run {
        val tunnel = Mockito.mock(ParcelFileDescriptor::class.java)
        CommandServer.onStart = {
            box.onRevoke()
            box.fileDescriptor = tunnel
        }

        start()

        assertStoppedWithoutConnecting()
        Mockito.verify(tunnel).close()
    }

    @Test
    fun cancelRightBeforeConnected_neverReportsConnected() = run {
        CommandServer.onNeedWifiState = { box.onRevoke() }

        start()

        assertStoppedWithoutConnecting()
    }

    // 取消以后内核才报错：不是连接失败
    @Test
    fun kernelFailsAfterCancel_isNotAFailure() = run { binder ->
        CommandServer.onStart = {
            box.onRevoke()
            error("closed")
        }

        start()

        assertStoppedWithoutConnecting()
        Mockito.verify(binder(), Mockito.never()).broadcast(any() ?: {})
    }

    // 命令服务没有起来，又正好在这时取消
    @Test
    fun commandServerFailsAfterCancel_stillStops() = run {
        CommandServer.onServerStart = {
            box.onRevoke()
            error("bind failed")
        }

        start()

        assertEquals(listOf(Status.Stopped, Status.Starting, Status.Stopping, Status.Stopped), statuses)
        Mockito.verify(service).stopSelf()
    }

    // App 靠「read config at」认出是配置读不到，写出原因
    @Test
    fun configMissingOrEmpty_saysSo() {
        for (content in listOf(null, "")) {
            statuses.clear()
            var reason: String? = null
            run(content) { binder ->
                box.onBind()
                Mockito.doAnswer { call ->
                    @Suppress("UNCHECKED_CAST")
                    val send = call.arguments[0] as (IServiceCallback) -> Unit
                    val callback = Mockito.mock(IServiceCallback::class.java)
                    Mockito.doAnswer { reason = it.arguments[1] as String? }.`when`(callback).onServiceAlert(anyInt(), any())
                    send(callback)
                }.`when`(binder()).broadcast(any() ?: {})

                start()
            }
            assertEquals(Status.Stopped, statuses.last(), "配置：$content")
            assertTrue(reason.orEmpty().startsWith("read config at "), "配置：$content，原因：$reason")
        }
    }

    @Test
    fun restartWhileStarting_startsAgain() = run {
        CommandServer.onStart = {
            CommandServer.onStart = {}
            val restart = Mockito.mock(Intent::class.java)
            Mockito.`when`(restart.action).thenReturn(Action.SERVICE_RESTART)
            receiver!!.onReceive(service, restart)
        }

        start()

        assertFalse(Status.Started in statuses, "被换掉的那一次报了已连接：$statuses")
        assertEquals(Status.Stopped, statuses.last())
        assertEquals(1, startRequests)
        assertEquals("关闭服务端", CommandServer.calls.last(), "旧的没有收完就开始下一次")
        Mockito.verify(ConnectionLostNotice, Mockito.never()).onStopped()
    }

    private fun assertStoppedWithoutConnecting() {
        assertEquals(listOf(Status.Stopped, Status.Starting, Status.Stopping, Status.Stopped), statuses)
        assertEquals("关闭服务端", CommandServer.calls.last())
        assertEquals(0, startRequests)
        Mockito.verify(service).stopSelf()
    }

    /** 协程都在当前线程上直接执行：Mockito 的静态替身只在当前线程有效。 */
    private object Direct : MainCoroutineDispatcher() {
        override val immediate get() = this

        /** 不为 null 时先记下，不执行。 */
        var held: MutableList<Runnable>? = null

        override fun dispatch(context: CoroutineContext, block: Runnable) {
            held?.add(block) ?: block.run()
        }
    }

    /** 启动在 [BoxService.onStartCommand] 返回以后才执行，和真的线程池一样。 */
    private fun start() {
        val held = mutableListOf<Runnable>()
        Direct.held = held
        box.onStartCommand()
        Direct.held = null
        held.forEach { it.run() }
    }

    /** [content] 为 null 时没有配置文件。 */
    private fun run(content: String? = "{}", block: (binder: () -> ServiceBinder) -> Unit) {
        val config = File.createTempFile("using_config", ".json").apply { deleteOnExit() }
        if (content == null) config.delete() else config.writeText(content)
        val dispatchers = Mockito.withSettings().defaultAnswer { Direct }
        Mockito.mockStatic(Dispatchers::class.java, dispatchers).use {
            Mockito.mockStatic(MMKV::class.java) { StoredLabels.mmkv }.use {
                Mockito.mockStatic(ContextCompat::class.java) { call ->
                    when (call.method.name) {
                        "registerReceiver" -> receiver = call.arguments[1] as BroadcastReceiver
                        "startForegroundService" -> startRequests++
                    }
                    null
                }.use {
                    Mockito.mockConstruction(IntentFilter::class.java).use {
                        Mockito.mockConstruction(Intent::class.java).use {
                            withSingletons(config, block)
                        }
                    }
                }
            }
        }
    }

    private fun withSingletons(config: File, block: (() -> ServiceBinder) -> Unit) {
        Mockito.mockSingleton(PluginManager).use {
            Mockito.`when`(PluginManager.appContext).thenReturn(Mockito.mock(Context::class.java))
            Mockito.mockSingleton(ProfileManager).use {
                Mockito.`when`(ProfileManager.getUsingConfig()).thenAnswer { onReadConfig(); config }
                Mockito.`when`(ProfileManager.getSelectedProfileName()).thenReturn("示例订阅")
                Mockito.mockSingleton(DefaultNetworkMonitor).use {
                    Mockito.mockSingleton(ConnectionLostNotice).use {
                        Mockito.mockConstruction(ServiceNotification::class.java).use {
                            Mockito.mockConstruction(ServiceBinder::class.java) { _, context ->
                                @Suppress("UNCHECKED_CAST")
                                (context.arguments()[0] as LiveData<Status>).observeForever { statuses += it }
                            }.use { binders ->
                                box = BoxService(service, Mockito.mock(PlatformInterface::class.java))
                                block { binders.constructed().single() }
                            }
                        }
                    }
                }
            }
        }
    }
}
