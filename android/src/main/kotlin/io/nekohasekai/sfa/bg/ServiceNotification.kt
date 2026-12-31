package io.nekohasekai.sfa.bg

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Build
import android.os.SystemClock
import android.util.Log
import androidx.annotation.StringRes
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.lifecycle.MutableLiveData
import com.clashsing.flutter_sing_box.R
import com.clashsing.flutter_sing_box.cs.NodeSwitcher
import com.clashsing.flutter_sing_box.cs.PluginManager
import com.clashsing.flutter_sing_box.cs.models.ClientGroup
import com.clashsing.flutter_sing_box.cs.models.NotificationLabels
import com.clashsing.flutter_sing_box.utils.ProfileManager
import com.clashsing.flutter_sing_box.utils.SettingsManager
import io.nekohasekai.libbox.Libbox
import io.nekohasekai.libbox.OutboundGroup
import io.nekohasekai.libbox.StatusMessage
import io.nekohasekai.sfa.constant.Action
import io.nekohasekai.sfa.constant.Status
import io.nekohasekai.sfa.utils.CommandClient
import kotlinx.coroutines.DelicateCoroutinesApi
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.GlobalScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

class ServiceNotification(private val status: MutableLiveData<Status>, private val service: Service) :
    BroadcastReceiver(),
    CommandClient.Handler {
    companion object {
        private const val notificationId = 1
        private const val notificationChannel = "service"

        /** 「已换到 …」显示多久，之后换回网速。 */
        private const val SWITCHED_NOTICE_MS = 4_000L

        /** 点通知栏「选节点」打开 App 时，启动 intent 带的 extra（Boolean）。 */
        const val EXTRA_CHOOSE_NODE = "com.clashsing.flutter_sing_box.CHOOSE_NODE"

        /** 点「重新连接时出错」的通知打开 App 时，启动 intent 带的 extra（Boolean），见 [ConnectionLostNotice]。 */
        const val EXTRA_SHOW_HOME = "com.clashsing.flutter_sing_box.SHOW_HOME"
        val flags =
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0

        /** 网速那一行。箭头在各自的数字前面，用固定的空格隔开：用制表符时，箭头离后一个数字更近。 */
        fun trafficLine(uplink: String, downlink: String) = "↑ $uplink/s   ↓ $downlink/s"

        /** 只写类型：内核的报错原文带分组名和节点名。 */
        internal fun logSwitchFailure(error: Throwable) {
            Log.w("ServiceNotification", "换节点失败：${error.javaClass.simpleName}")
        }

        fun checkPermission(): Boolean {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
                return true
            }
            return PluginManager.notification.areNotificationsEnabled()
        }
    }

    @OptIn(DelicateCoroutinesApi::class)
    private val commandClient =
        CommandClient(GlobalScope, CommandClient.ConnectionType.Status, this)

    /** 换节点那一颗按钮要的分组和模式。和流量分开连：它出错不影响网速显示。App 没给文字时不连。 */
    @OptIn(DelicateCoroutinesApi::class)
    private val nodeClient =
        CommandClient(
            GlobalScope,
            listOf(CommandClient.ConnectionType.Groups, CommandClient.ConnectionType.ClashMode),
            this,
        )
    private val switcher = NodeSwitcher { labels?.notNodeWords.orEmpty() }
    private val defaultGroup: () -> String? = ProfileManager::getDefaultGroup

    @Volatile
    private var receiverRegistered = false

    /** 通知上现在的按钮和标题是按什么写的（文字的原文，能不能直接换，节点，是不是直连）；没变时不重写。 */
    private var actionsKey: List<Any?>? = null

    @Volatile
    private var labels: NotificationLabels? = null

    /** 「已换到 …」显示到什么时候（开机后的毫秒数）。 */
    private var noticeUntil = 0L

    /** 订阅名。 */
    private var profileName = "sing-box"

    private val notificationBuilder by lazy {
        NotificationCompat.Builder(service, notificationChannel).setShowWhen(false).setOngoing(true)
            .setContentTitle("Clash Sing").setOnlyAlertOnce(true)
            .setSmallIcon(R.drawable.ic_menu)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .setContentIntent(
                PendingIntent.getActivity(
                    service,
                    0,
                    PluginManager.launchIntent.setFlags(Intent.FLAG_ACTIVITY_REORDER_TO_FRONT),
                    flags,
                ),
            )
            .setPriority(NotificationCompat.PRIORITY_LOW)
            // Android 12 及以上可能把前台服务的通知推迟最多 10 秒才显示
            .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
    }

    /**
     * 按钮：断开；App 给了文字、连上以后再加一颗换节点——能直接换时是「下一个节点」，不能时是「选节点」
     * （打开 App），标题换成现在走的节点。直连模式不经过节点，标题写直连，也没有第二颗按钮；其它模式下，默认出站不是分组的订阅标题写订阅名。文字每次重新读：App 里换了界面语言，下一次刷新就跟上。
     */
    private fun syncActions() {
        val raw = SettingsManager.notificationLabels
        val node = if (raw != null && receiverRegistered) switcher.current else null
        val canSwitch = if (raw != null && receiverRegistered && switcher.canChoose) switcher.next != null else null
        val direct = raw != null && receiverRegistered && switcher.direct
        val key = listOf(raw, canSwitch, node, direct)
        if (key == actionsKey) return
        actionsKey = key
        val texts = NotificationLabels.parse(raw)
        labels = texts
        setTitle(if (direct) texts?.direct else node?.let { texts?.nodeName(it) })
        notificationBuilder.clearActions()
        notificationBuilder.addAction(
            0,
            texts?.stop ?: service.getText(R.string.stop),
            broadcast(Action.SERVICE_CLOSE),
        )
        if (texts == null || canSwitch == null) return
        if (canSwitch) {
            notificationBuilder.addAction(0, texts.nextNode, broadcast(Action.SERVICE_NEXT_NODE))
        } else {
            val open = Intent(PluginManager.launchIntent)
                .setFlags(Intent.FLAG_ACTIVITY_REORDER_TO_FRONT)
                .putExtra(EXTRA_CHOOSE_NODE, true)
            notificationBuilder.addAction(0, texts.chooseNode, PendingIntent.getActivity(service, 1, open, flags))
        }
    }

    /** 知道流量走哪里时标题写它（节点，或者直连）、副标题写订阅名：各家系统不保证显示副标题，只放次要的。 */
    private fun setTitle(route: String?) {
        notificationBuilder.setContentTitle(route ?: profileName).setSubText(profileName.takeIf { route != null })
    }

    private fun broadcast(action: String): PendingIntent =
        PendingIntent.getBroadcast(service, 0, Intent(action).setPackage(service.packageName), flags)

    /** 点了「下一个节点」。换好以后内核会推送新的分组，见 [updateGroups]。 */
    @OptIn(DelicateCoroutinesApi::class)
    fun switchNode() {
        val (group, node) = switcher.request() ?: return
        GlobalScope.launch(Dispatchers.IO) {
            runCatching { Libbox.newStandaloneCommandClient().selectOutbound(group, node) }
                .onFailure(::logSwitchFailure)
        }
    }

    fun show(lastProfileName: String, @StringRes contentTextId: Int) {
        val texts = NotificationLabels.parse(SettingsManager.notificationLabels)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            PluginManager.notification.createNotificationChannel(
                NotificationChannel(
                    notificationChannel,
                    texts?.channel ?: "Service Notifications",
                    NotificationManager.IMPORTANCE_LOW,
                ),
            )
        }
        val content = when (contentTextId) {
            R.string.status_starting -> texts?.starting
            R.string.status_started -> texts?.started
            else -> null
        }
        synchronized(this) {
            profileName = lastProfileName.takeIf { it.isNotBlank() } ?: "sing-box"
            actionsKey = null
            syncActions()
            service.startForeground(
                notificationId,
                notificationBuilder
                    .setContentText(content ?: service.getString(contentTextId)).build(),
            )
        }
    }

    suspend fun start() {
        if (SettingsManager.dynamicNotification) {
            val started = withContext(Dispatchers.Main) {
                if (status.value != Status.Started) return@withContext false
                synchronized(this@ServiceNotification) {
                    if (!receiverRegistered) registerReceiver()
                }
                true
            }
            if (started) connect()
        }
    }

    /** 屏幕关着（例如后台更新订阅以后重启服务）或者没有通知权限时不连，亮屏时再试。 */
    private fun connect() {
        if (!PluginManager.powerManager.isInteractive || !checkPermission()) return
        synchronized(commandClient) {
            if (!receiverRegistered) return
            commandClient.connect()
            if (SettingsManager.notificationLabels != null) nodeClient.connect()
        }
    }

    private fun disconnect() {
        synchronized(commandClient) {
            commandClient.disconnect()
            nodeClient.disconnect()
        }
    }

    private fun registerReceiver() {
        service.registerReceiver(
            this,
            IntentFilter().apply {
                addAction(Intent.ACTION_SCREEN_ON)
                addAction(Intent.ACTION_SCREEN_OFF)
            },
        )
        receiverRegistered = true
    }

    override fun updateStatus(status: StatusMessage) {
        val content = trafficLine(Libbox.formatBytes(status.uplink), Libbox.formatBytes(status.downlink))
        synchronized(this) {
            if (!receiverRegistered) return
            syncActions()
            if (SystemClock.elapsedRealtime() >= noticeUntil) notificationBuilder.setContentText(content)
            PluginManager.notification.notify(notificationId, notificationBuilder.build())
        }
    }

    override fun updateGroups(newGroups: MutableList<OutboundGroup>) {
        val tag = defaultGroup()
        val group = newGroups.firstOrNull { it.tag == tag }?.let(::ClientGroup)
        val selections = newGroups.associate { it.tag to it.selected }
        synchronized(this) {
            if (!receiverRegistered) return
            val switched = switcher.updateGroup(group, selections) ?: return
            val texts = labels ?: return
            noticeUntil = SystemClock.elapsedRealtime() + SWITCHED_NOTICE_MS
            setTitle(texts.nodeName(switched))
            PluginManager.notification.notify(
                notificationId,
                notificationBuilder.setContentText(texts.switched(switched)).build(),
            )
        }
    }

    override fun initializeClashMode(modeList: List<String>, currentMode: String) = switcher.updateMode(currentMode)

    override fun updateClashMode(newMode: String) = switcher.updateMode(newMode)

    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            Intent.ACTION_SCREEN_ON -> {
                connect()
            }

            Intent.ACTION_SCREEN_OFF -> {
                disconnect()
            }
        }
    }

    fun close() {
        // 断开连接时，回调可能已经在执行。和回调用同一把锁：去掉通知以后，回调不会再把它发出来
        synchronized(this) {
            val registered = receiverRegistered
            receiverRegistered = false
            // 服务可能不销毁、接着连别的订阅：不清掉的话，新分组到达之前标题写的是旧节点
            switcher.reset()
            ServiceCompat.stopForeground(service, ServiceCompat.STOP_FOREGROUND_REMOVE)
            if (registered) service.unregisterReceiver(this)
        }
        disconnect()
    }
}
