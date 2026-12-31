package io.nekohasekai.sfa.bg

import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.PowerManager
import android.os.SystemClock
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.lifecycle.MutableLiveData
import com.clashsing.flutter_sing_box.R
import com.clashsing.flutter_sing_box.cs.NodeSwitcher
import com.clashsing.flutter_sing_box.cs.PluginManager
import com.clashsing.flutter_sing_box.cs.models.ClientGroup
import com.clashsing.flutter_sing_box.cs.models.NotificationLabels
import com.clashsing.flutter_sing_box.utils.SettingsManager
import com.tencent.mmkv.MMKV
import io.nekohasekai.sfa.constant.Status
import io.nekohasekai.sfa.utils.CommandClient
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.MainCoroutineDispatcher
import kotlinx.coroutines.Runnable
import kotlinx.coroutines.runBlocking
import org.mockito.ArgumentMatchers.any
import org.mockito.ArgumentMatchers.anyBoolean
import org.mockito.ArgumentMatchers.anyInt
import org.mockito.ArgumentMatchers.anyMap
import org.mockito.Mockito
import java.util.Collections
import kotlin.concurrent.thread
import kotlin.coroutines.CoroutineContext
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull

/** 断开以后，内核的回调不能把前台通知又发出来；节点名写在标题上。 */
internal class ServiceNotificationTest {

    /** 通知栏上依次发生的事。 */
    private val events = Collections.synchronizedList(mutableListOf<String>())
    private val service = Mockito.mock(Service::class.java)
    private val builder = Mockito.mock(NotificationCompat.Builder::class.java, Mockito.RETURNS_SELF)
    private val notification = notification()

    @AfterTest
    fun tearDown() {
        Mockito.reset(PluginManager.notification)
        setAppContext(null)
    }

    @Test
    fun close_whileCallbackIsPublishing_removesNotificationLast() {
        var closer: Thread? = null
        withClock({
            // 回调已经过了检查、还没发布时断开。close 不等回调就会在这里执行完；会等的话，
            // 到时间后回调先发布
            if (closer == null) closer = thread { notification.close() }.also { it.join(1_000) }
        }) {
            notification.updateGroups(mutableListOf())
        }
        closer!!.join()

        assertEquals(listOf("发布", "去掉"), events, "断开以后前台通知又出现")
    }

    @Test
    fun close_again_onlyUnregistersOnce_andCallbacksStaySilent() {
        notification.close()
        notification.close()
        withClock({}) { notification.updateGroups(mutableListOf()) }

        Mockito.verify(service, Mockito.times(1)).unregisterReceiver(notification)
        assertEquals(listOf("去掉", "去掉"), events)
    }

    // 各家系统不保证显示副标题，节点名不能只写在那里
    @Test
    fun updateGroups_afterSwitch_putsNodeInTitle_andProfileInSubText() {
        withClock({}) { notification.updateGroups(mutableListOf()) }

        Mockito.verify(builder).setContentTitle("node-b")
        Mockito.verify(builder).setSubText("example")
    }

    // 断开后服务可能不销毁，再连别的订阅时用的还是这个对象
    @Test
    fun close_forgetsNodeAndPendingSwitch() {
        val switcher = switcherOnNodeA()
        switcher.request()

        notification.close()

        assertNull(switcher.current, "断开以后还留着上一份订阅的节点")
        assertNull(switcher.updateGroup(group("node-b")), "断开以后还留着没换完的请求")
    }

    // 断开的同时回调可能已经在执行，不能把上一份订阅的分组写回来
    @Test
    fun updateGroups_afterClose_doesNotReachSwitcher() {
        val switcher = switcherOnNodeA()
        notification.close()
        withClock({}) { notification.updateGroups(mutableListOf()) }

        assertFalse(switcher.canChoose, "断开以后又收下了分组")
    }

    // 亮屏后还是同一份订阅，标题要接着写这个节点
    @Test
    fun screenOff_keepsCurrentNode() {
        val switcher = switcherOnNodeA()
        val intent = Mockito.mock(Intent::class.java)
        Mockito.`when`(intent.action).thenReturn(Intent.ACTION_SCREEN_OFF)

        notification.onReceive(service, intent)

        assertEquals("node-a", switcher.current, "关屏清掉了当前节点")
    }

    // 默认出站是直连或单个节点的订阅没有默认组，也要能打开 App 选节点
    @Test
    fun withoutDefaultGroup_offersChoose_onceGroupsArrive_butNotInDirectMode() {
        val switcher = NodeSwitcher { emptyList() }
        notification.set("switcher", switcher)

        assertEquals(listOf("Stop"), buttons(), "分组还没到")

        switcher.updateGroup(null)
        assertEquals(listOf("Stop", "Choose"), buttons(), "没有默认组时少了「选节点」")
        Mockito.verify(builder).setContentTitle("example")
        Mockito.verify(builder).setSubText(null)

        switcher.updateMode("Direct")
        assertEquals(listOf("Stop"), buttons(), "直连不经过节点")
        Mockito.verify(builder).setContentTitle("Direct, no proxy")
        Mockito.verify(builder).setSubText("example")
    }

    // 界面不在时，连接中要停下来只能靠它
    @Test
    fun whileStarting_offersStop() {
        assertEquals(listOf("Stop"), buttons { notification.show("example", R.string.status_starting) }, "连接中")
        assertEquals(listOf("Stop"), buttons { notification.show("example", R.string.status_started) }, "连上以后")
    }

    // 分组比模式先到或后到，标题都要写直连
    @Test
    fun directMode_isInTitle_evenBeforeGroupsArrive() {
        val switcher = NodeSwitcher { emptyList() }
        notification.set("switcher", switcher)
        buttons()
        Mockito.verify(builder).setContentTitle("example")

        switcher.updateMode("Direct")
        buttons()
        Mockito.verify(builder).setContentTitle("Direct, no proxy")

        switcher.updateMode("Rule")
        buttons()
        Mockito.verify(builder).setContentTitle("example")
    }

    // 流量回调的参数是 libbox 的类，这里用不了，只测写出来的那一行
    @Test
    fun trafficLine_putsArrowBeforeItsNumber() {
        assertEquals("↑ 50 kB/s   ↓ 39 kB/s", ServiceNotification.trafficLine("50 kB", "39 kB"))
    }

    // 内核的报错原文带分组名和节点名，系统日志里不能有
    @Test
    fun switchFailure_logsNoGroupOrNodeName() {
        val logged = mutableListOf<Any?>()
        Mockito.mockStatic(Log::class.java) { call ->
            logged.addAll(call.arguments)
            0
        }.use {
            ServiceNotification.logSwitchFailure(IllegalStateException("outbound not found in selector: proxy/node-b"))
        }

        assertEquals(listOf<Any?>("ServiceNotification", "换节点失败：IllegalStateException"), logged)
    }

    // 后台更新订阅会重启服务，那时屏幕可能关着，也收不到新的关屏广播：不能一直每秒刷新通知
    @Test
    fun connect_waitsForScreenOn_andForPermission() {
        assertEquals(0, connects(interactive = false, permitted = true), "屏幕关着")
        assertEquals(0, connects(interactive = true, permitted = false), "没有通知权限")
        assertEquals(1, connects(interactive = true, permitted = true))
    }

    // 刚切到 Started 又马上断开时，start() 切回主线程已经不是 Started：不能补注册广播或连接内核
    @Test
    fun start_afterStopped_neitherRegistersNorConnects() {
        val client = Mockito.mock(CommandClient::class.java)
        notification.set("commandClient", client)
        notification.set("status", MutableLiveData(Status.Stopping))
        notification.set("receiverRegistered", false)
        val direct = object : MainCoroutineDispatcher() {
            override val immediate get() = this
            override fun dispatch(context: CoroutineContext, block: Runnable) = block.run()
        }
        val power = Mockito.mock(PowerManager::class.java)
        Mockito.`when`(power.isInteractive).thenReturn(true)
        Mockito.mockStatic(Dispatchers::class.java, Mockito.withSettings().defaultAnswer { direct }).use {
            Mockito.mockStatic(MMKV::class.java) { StoredLabels.mmkv }.use {
                Mockito.mockSingleton(SettingsManager).use {
                    Mockito.`when`(SettingsManager.dynamicNotification).thenReturn(true)
                    Mockito.mockSingleton(PluginManager).use {
                        Mockito.`when`(PluginManager.powerManager).thenReturn(power)
                        Mockito.mockSingleton(ServiceNotification.Companion).use {
                            Mockito.`when`(ServiceNotification.checkPermission()).thenReturn(true)
                            Mockito.mockConstruction(IntentFilter::class.java).use {
                                runBlocking { notification.start() }
                            }
                        }
                    }
                }
            }
        }

        Mockito.verify(service, Mockito.never()).registerReceiver(any(), any())
        assertEquals(0, Mockito.mockingDetails(client).invocations.count { it.method.name == "connect" })
    }

    // close() 去掉广播监听以后，还在途的 start() 或亮屏广播不能再连内核
    @Test
    fun connect_afterClose_doesNotConnect() {
        notification.close()

        assertEquals(0, connects(interactive = true, permitted = true))
    }

    /** 执行一次 connect，返回网速那条连接连了几次。 */
    private fun connects(interactive: Boolean, permitted: Boolean): Int {
        val client = Mockito.mock(CommandClient::class.java)
        notification.set("commandClient", client)
        val power = Mockito.mock(PowerManager::class.java)
        Mockito.`when`(power.isInteractive).thenReturn(interactive)
        Mockito.mockStatic(MMKV::class.java) { StoredLabels.mmkv }.use {
            Mockito.mockSingleton(PluginManager).use {
                Mockito.`when`(PluginManager.powerManager).thenReturn(power)
                Mockito.mockSingleton(ServiceNotification.Companion).use {
                    Mockito.`when`(ServiceNotification.checkPermission()).thenReturn(permitted)
                    ServiceNotification::class.java.getDeclaredMethod("connect")
                        .apply { isAccessible = true }.invoke(notification)
                }
            }
        }
        return Mockito.mockingDetails(client).invocations.count { it.method.name == "connect" }
    }

    /** 重写一次按钮，返回写上去的文字。只替换这条路径用到的 Android 和 MMKV 方法。 */
    private fun buttons(
        update: () -> Unit = {
            ServiceNotification::class.java.getDeclaredMethod("syncActions")
                .apply { isAccessible = true }.invoke(notification)
        },
    ): List<Any?> {
        val pending = Mockito.mock(PendingIntent::class.java)
        val returnsSelf = Mockito.withSettings().defaultAnswer(Mockito.RETURNS_SELF)
        Mockito.clearInvocations(builder)
        Mockito.mockStatic(MMKV::class.java) { StoredLabels.mmkv }.use {
            Mockito.mockStatic(PendingIntent::class.java) { pending }.use {
                Mockito.mockConstruction(Intent::class.java, returnsSelf).use {
                    Mockito.mockSingleton(PluginManager).use { update() }
                }
            }
        }
        val calls = Mockito.mockingDetails(builder).invocations.toList()
        return calls.drop(calls.indexOfLast { it.method.name == "clearActions" } + 1)
            .filter { it.method.name == "addAction" }.map { it.arguments[1] }
    }

    private fun switcherOnNodeA() = NodeSwitcher { emptyList() }.also {
        it.updateGroup(group("node-a"))
        notification.set("switcher", it)
        assertEquals("node-a", it.current)
    }

    private fun group(selected: String) = ClientGroup(
        tag = "proxy",
        type = "selector",
        selectable = true,
        selected = selected,
        isExpand = false,
        items = listOf("node-a", "node-b").map { ClientGroup.GroupItem(it, "vmess", 0, 0) },
    )

    private fun withClock(onRead: () -> Unit, block: () -> Unit) {
        Mockito.mockStatic(SystemClock::class.java).use { clock ->
            clock.`when`<Long> { SystemClock.elapsedRealtime() }.thenAnswer {
                onRead()
                0L
            }
            block()
        }
    }

    // BroadcastReceiver 的构造方法在 JVM 单元测试里不可用，所以不走构造方法，直接写入字段。
    // 流量回调的参数是 libbox 的类，加载它要原生库，这里只能用分组回调
    private fun notification(): ServiceNotification {
        setAppContext(mockContext())
        val manager = PluginManager.notification
        Mockito.doAnswer { events += "发布" }.`when`(manager).notify(anyInt(), any())
        Mockito.doAnswer { events += "去掉" }.`when`(service).stopForeground(anyBoolean())
        val switcher = Mockito.mock(NodeSwitcher::class.java)
        Mockito.`when`(switcher.updateGroup(any(), anyMap())).thenReturn("node-b")
        return Mockito.mock(ServiceNotification::class.java, Mockito.CALLS_REAL_METHODS).apply {
            set("service", service)
            set("commandClient", Mockito.mock(CommandClient::class.java))
            set("nodeClient", Mockito.mock(CommandClient::class.java))
            set("switcher", switcher)
            set("defaultGroup", { "proxy" })
            set("labels", NotificationLabels("Stop", "Next", "Choose", "Switched to {node}", "Starting", "Started", "Status", "Direct, no proxy"))
            set("notificationBuilder\$delegate", lazyOf(builder))
            set("receiverRegistered", true)
            set("profileName", "example")
        }
    }

    private fun ServiceNotification.set(field: String, value: Any) {
        ServiceNotification::class.java.getDeclaredField(field).apply {
            isAccessible = true
            set(this@set, value)
        }
    }

    private fun mockContext(): Context {
        val manager = Mockito.mock(NotificationManager::class.java)
        val context = Mockito.mock(Context::class.java)
        Mockito.`when`(context.applicationContext).thenReturn(context)
        Mockito.`when`(context.getSystemServiceName(NotificationManager::class.java))
            .thenReturn(Context.NOTIFICATION_SERVICE)
        Mockito.`when`(context.getSystemService(Context.NOTIFICATION_SERVICE)).thenReturn(manager)
        return context
    }

    // 只把 Context 写进 PluginManager 的私有字段，见 DefaultNetworkMonitorTest。notification 也是
    // lazy 属性，同一个 JVM 里一直是第一次取到的模拟对象，所以每条用例后清掉它的设置
    private fun setAppContext(context: Context?) {
        PluginManager::class.java.getDeclaredField("_appContext").apply {
            isAccessible = true
            set(null, context)
        }
    }
}
