package io.nekohasekai.sfa.bg

import android.app.ActivityManager
import android.app.ActivityManager.RunningAppProcessInfo
import android.app.Notification
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import androidx.core.app.NotificationCompat
import com.clashsing.flutter_sing_box.cs.PluginManager
import com.tencent.mmkv.MMKV
import org.mockito.ArgumentMatchers.any
import org.mockito.ArgumentMatchers.anyInt
import org.mockito.Mockito
import java.util.Collections
import kotlin.test.AfterTest
import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/** 重启服务以后没有启动成功、界面又不在前台：发一条通知。别的停下都不发。 */
internal class ConnectionLostNoticeTest {

    private companion object {
        const val PACKAGE = "com.example.app"
    }

    private val events = Collections.synchronizedList(mutableListOf<String>())
    private val manager = Mockito.mock(NotificationManager::class.java)
    private val activities = Mockito.mock(ActivityManager::class.java)
    private val extras = mutableListOf<Any?>()
    private val pending = mutableListOf<() -> Unit>()

    @BeforeTest
    fun setUp() {
        Mockito.doAnswer { events += "发布" }.`when`(manager).notify(anyInt(), any())
        Mockito.doAnswer { events += "去掉" }.`when`(manager).cancel(anyInt())
        ConnectionLostNotice.later = { pending += it }
        // 上一条用例没走完的重启不带过来
        run { ConnectionLostNotice.onStarted() }
        events.clear()
    }

    @AfterTest
    fun tearDown() {
        StoredLabels.json = StoredLabels.EXAMPLE
    }

    @Test
    fun restartFails_whileUiIsHidden_postsOnce() {
        run {
            ConnectionLostNotice.onRestart()
            ConnectionLostNotice.onFailed()
        }
        assertEquals(listOf("发布"), events)

        // 之后在 App 里再连、又失败：界面上写着，不再发
        run { ConnectionLostNotice.onFailed() }
        assertEquals(listOf("发布"), events, "同一次断开发了两条")
    }

    @Test
    fun failsWithoutRestart_postsNothing() {
        run { ConnectionLostNotice.onFailed() }
        assertEquals(emptyList(), events, "用户自己点连接失败，不发")
    }

    @Test
    fun restartFails_whileUiStaysVisible_postsNothing() {
        failWhileUiIsVisible()
        var asked = 0
        while (askAgain(RunningAppProcessInfo.IMPORTANCE_FOREGROUND)) assertTrue(++asked < 100, "一直在问")
        assertEquals(emptyList(), events, "界面上已经写着连接失败")
    }

    // 点了更新马上离开 App：刚离开时系统仍说界面看得见
    @Test
    fun uiLeavesRightAfterTheFailure_postsOnce() {
        failWhileUiIsVisible()
        askAgain(RunningAppProcessInfo.IMPORTANCE_FOREGROUND)
        assertEquals(emptyList(), events)

        askAgain(RunningAppProcessInfo.IMPORTANCE_CACHED)
        assertEquals(listOf("发布"), events)
        while (askAgain(RunningAppProcessInfo.IMPORTANCE_CACHED)) Unit
        assertEquals(listOf("发布"), events, "同一次断开发了两条")
    }

    // 失败以后马上又连：这一次的结果自己会说
    @Test
    fun connectingAgain_dropsTheEarlierFailure() {
        failWhileUiIsVisible()
        run { ConnectionLostNotice.onStarting() }
        while (askAgain(RunningAppProcessInfo.IMPORTANCE_CACHED)) Unit
        assertEquals(emptyList(), events)
    }

    @Test
    fun startingAfterRestart_isStillARestart() {
        run {
            ConnectionLostNotice.onRestart()
            ConnectionLostNotice.onStarting()
            ConnectionLostNotice.onFailed()
        }
        assertEquals(listOf("发布"), events)
    }

    private fun failWhileUiIsVisible() {
        run(uiImportance = RunningAppProcessInfo.IMPORTANCE_FOREGROUND) {
            ConnectionLostNotice.onRestart()
            ConnectionLostNotice.onFailed()
        }
    }

    /** 过一会儿再问一次界面看不看得见，这时界面是 [uiImportance]。没有要再问的时返回 false。 */
    private fun askAgain(uiImportance: Int): Boolean {
        val next = pending.removeFirstOrNull() ?: return false
        run(uiImportance = uiImportance) { next() }
        return true
    }

    // 关着屏时界面还在最上面，但是看不见
    @Test
    fun restartFails_withScreenOffOverTheApp_posts() {
        run(uiImportance = RunningAppProcessInfo.IMPORTANCE_TOP_SLEEPING) {
            ConnectionLostNotice.onRestart()
            ConnectionLostNotice.onFailed()
        }
        assertEquals(listOf("发布"), events)
    }

    // 服务自己的进程带着前台服务，不能当成界面在前台
    @Test
    fun serviceProcess_isNotTheUi() {
        run(uiImportance = null) {
            ConnectionLostNotice.onRestart()
            ConnectionLostNotice.onFailed()
        }
        assertEquals(listOf("发布"), events)
    }

    @Test
    fun reconnected_removesIt_andForgetsTheRestart() {
        run {
            ConnectionLostNotice.onRestart()
            ConnectionLostNotice.onStarted()
        }
        assertEquals(listOf("去掉"), events)

        run { ConnectionLostNotice.onFailed() }
        assertEquals(listOf("去掉"), events, "重新连上以后，下一次用户自己点连接失败也发了")
    }

    // 重启以后一直在连接，用户点了断开；之后再连、又失败
    @Test
    fun stoppedByUser_forgetsTheRestart() {
        run {
            ConnectionLostNotice.onRestart()
            ConnectionLostNotice.onStopped()
            ConnectionLostNotice.onFailed()
        }
        assertEquals(emptyList(), events)
    }

    @Test
    fun writesAppTexts_andFallsBackToEnglish() {
        val texts = """"stop":"","nextNode":"","chooseNode":"","switchedTo":"","starting":"","started":"","channel":"","direct":"""""
        StoredLabels.json = """{$texts,"lostTitle":"标题","lostText":"正文","lostChannel":"类别"}"""
        assertEquals(listOf<Any?>("标题", "正文"), titleAndText())

        // 旧版 App 写的文字里没有这几项
        for (raw in listOf(null, "{$texts}")) {
            StoredLabels.json = raw
            assertEquals(listOf<Any?>("res", "res"), titleAndText(), "$raw")
        }
    }

    // 点开要到主页：App 停在别的页时，主页上的「连接失败」看不到
    @Test
    fun tapping_asksTheAppForHome() {
        run {
            ConnectionLostNotice.onRestart()
            ConnectionLostNotice.onFailed()
        }
        assertTrue(ServiceNotification.EXTRA_SHOW_HOME in extras)
    }

    private fun titleAndText(): List<Any?> {
        val calls = run {
            ConnectionLostNotice.onRestart()
            ConnectionLostNotice.onFailed()
        }
        return listOf("setContentTitle", "setContentText").map { name -> calls.single { it.method.name == name }.arguments[0] }
    }

    /** 执行一段，返回这期间对通知构造器的调用。[uiImportance] 为空时没有界面进程。 */
    private fun run(
        uiImportance: Int? = RunningAppProcessInfo.IMPORTANCE_CACHED,
        block: () -> Unit,
    ): List<org.mockito.invocation.Invocation> {
        Mockito.`when`(activities.runningAppProcesses).thenReturn(
            listOfNotNull(
                process("$PACKAGE:remote", RunningAppProcessInfo.IMPORTANCE_FOREGROUND),
                uiImportance?.let { process(PACKAGE, it) },
            ),
        )
        val builders = mutableListOf<NotificationCompat.Builder>()
        val intents = Mockito.withSettings().defaultAnswer { call ->
            if (call.method.name == "putExtra") extras += call.arguments[0]
            Mockito.RETURNS_SELF.answer(call)
        }
        val selfBuilder = Mockito.withSettings().defaultAnswer { call ->
            if (call.method.name == "build") Mockito.mock(Notification::class.java) else Mockito.RETURNS_SELF.answer(call)
        }
        Mockito.mockStatic(PendingIntent::class.java) { Mockito.mock(PendingIntent::class.java) }.use {
            Mockito.mockConstruction(Intent::class.java, intents).use {
                Mockito.mockConstruction(NotificationCompat.Builder::class.java, selfBuilder) { b, _ -> builders += b }.use {
                    Mockito.mockConstruction(NotificationCompat.BigTextStyle::class.java, Mockito.withSettings().defaultAnswer(Mockito.RETURNS_SELF)).use {
                        Mockito.mockStatic(MMKV::class.java) { StoredLabels.mmkv }.use {
                            Mockito.mockSingleton(PluginManager).use {
                                val context = context()
                                Mockito.`when`(PluginManager.appContext).thenReturn(context)
                                Mockito.`when`(PluginManager.notification).thenReturn(manager)
                                Mockito.`when`(PluginManager.launchIntent).thenReturn(Mockito.mock(Intent::class.java))
                                block()
                            }
                        }
                    }
                }
            }
        }
        return builders.flatMap { Mockito.mockingDetails(it).invocations.toList() }
    }

    private fun context(): Context = Mockito.mock(Context::class.java).also {
        Mockito.`when`(it.packageName).thenReturn(PACKAGE)
        Mockito.`when`(it.getString(anyInt())).thenReturn("res")
        Mockito.`when`(it.getSystemServiceName(ActivityManager::class.java)).thenReturn(Context.ACTIVITY_SERVICE)
        Mockito.`when`(it.getSystemService(Context.ACTIVITY_SERVICE)).thenReturn(activities)
    }

    private fun process(name: String, importance: Int) = RunningAppProcessInfo().also {
        it.processName = name
        it.importance = importance
    }
}
