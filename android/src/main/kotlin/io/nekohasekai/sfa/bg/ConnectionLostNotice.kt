package io.nekohasekai.sfa.bg

import android.app.ActivityManager
import android.app.ActivityManager.RunningAppProcessInfo
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Intent
import android.os.Build
import android.os.Handler
import android.os.Looper
import androidx.annotation.StringRes
import androidx.annotation.VisibleForTesting
import androidx.core.app.NotificationCompat
import androidx.core.content.getSystemService
import com.clashsing.flutter_sing_box.R
import com.clashsing.flutter_sing_box.cs.PluginManager
import com.clashsing.flutter_sing_box.cs.models.NotificationLabels
import com.clashsing.flutter_sing_box.utils.SettingsManager

/**
 * 重启服务以后没有启动成功时的通知：隧道已经关了，流量直接走网络，常驻通知也没有了，界面又不在前台，
 * 不说的话用户不知道（例如后台更新订阅，新的配置启动不了）。
 *
 * 只管重启：用户自己断开、换用别的 VPN、第一次连接失败都不发。服务的进程自己崩溃时发不了。
 */
internal object ConnectionLostNotice {
    /** 和常驻通知（1）分开：那一条跟着前台服务一起去掉。 */
    private const val ID = 2
    private const val CHANNEL = "connection_lost"

    /** 正在启动的这一次是重启带来的。服务重启前后可能不是同一个对象，所以不放在服务里。 */
    @Volatile
    private var restarting = false

    /** 失败以后在等界面离开前台的是第几次；数变了，前面等着的就作废。只在主线程上用。 */
    private var waits = 0

    @VisibleForTesting
    var later: (() -> Unit) -> Unit = { Handler(Looper.getMainLooper()).postDelayed(it, 500) }

    fun onRestart() {
        restarting = true
    }

    /** 又开始连接：前一次失败不用再说。重启带来的启动也经过这里，所以不动 [restarting]。 */
    fun onStarting() {
        waits++
    }

    fun onStarted() {
        restarting = false
        PluginManager.notification.cancel(ID)
    }

    /** 用户断开，或者被别的 VPN 接管。 */
    fun onStopped() {
        restarting = false
    }

    fun onFailed() {
        if (!restarting) return
        restarting = false
        postOnceHidden(++waits, 10)
    }

    /** 用户点了更新就离开时，这一刻界面还算看得见，所以再问几次，每次隔 0.5 秒。 */
    private fun postOnceHidden(wait: Int, left: Int) {
        if (wait != waits) return
        if (!uiVisible()) {
            post()
        } else if (left > 0) {
            later { postOnceHidden(wait, left - 1) }
        }
    }

    /** 界面看得见时，失败写在界面上。界面在主进程，服务在另一个进程，只能问系统。 */
    private fun uiVisible(): Boolean {
        val context = PluginManager.appContext
        return context.getSystemService<ActivityManager>()?.runningAppProcesses.orEmpty().any {
            it.processName == context.packageName && it.importance <= RunningAppProcessInfo.IMPORTANCE_VISIBLE
        }
    }

    private fun post() {
        val context = PluginManager.appContext
        val texts = NotificationLabels.parse(SettingsManager.notificationLabels)
        fun text(given: String?, @StringRes fallback: Int) = given ?: context.getString(fallback)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            PluginManager.notification.createNotificationChannel(
                NotificationChannel(
                    CHANNEL,
                    text(texts?.lostChannel, R.string.connection_lost_channel),
                    NotificationManager.IMPORTANCE_DEFAULT,
                ),
            )
        }
        val body = text(texts?.lostText, R.string.connection_lost_text)
        val open = Intent(PluginManager.launchIntent)
            .setFlags(Intent.FLAG_ACTIVITY_REORDER_TO_FRONT)
            .putExtra(ServiceNotification.EXTRA_SHOW_HOME, true)
        PluginManager.notification.notify(
            ID,
            NotificationCompat.Builder(context, CHANNEL)
                .setContentTitle(text(texts?.lostTitle, R.string.connection_lost_title))
                .setContentText(body)
                // 正文一行写不下，展开以后看得全
                .setStyle(NotificationCompat.BigTextStyle().bigText(body))
                .setSmallIcon(R.drawable.ic_menu)
                .setCategory(NotificationCompat.CATEGORY_ERROR)
                .setContentIntent(PendingIntent.getActivity(context, 2, open, ServiceNotification.flags))
                .setAutoCancel(true)
                .build(),
        )
    }
}
