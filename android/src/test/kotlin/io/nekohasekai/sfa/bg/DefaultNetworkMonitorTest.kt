package io.nekohasekai.sfa.bg

import android.content.Context
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import com.clashsing.flutter_sing_box.cs.PluginManager
import io.nekohasekai.libbox.InterfaceUpdateListener
import org.mockito.ArgumentMatchers.anyBoolean
import org.mockito.ArgumentMatchers.anyInt
import org.mockito.ArgumentMatchers.anyString
import org.mockito.Mockito
import java.net.NetworkInterface
import kotlin.test.AfterTest
import kotlin.test.Test

internal class DefaultNetworkMonitorTest {

    @AfterTest
    fun tearDown() {
        DefaultNetworkMonitor.setListener(null)
        DefaultNetworkMonitor.defaultNetwork = null
        setAppContext(null)
    }

    @Test
    fun setListener_reportsDefaultInterfaceOnce() {
        // 用本机真实存在的网卡名，NetworkInterface.getByName 第一次就能取到 index
        val iface = NetworkInterface.getNetworkInterfaces().toList().first()
        val network = Mockito.mock(Network::class.java)
        val linkProperties = Mockito.mock(LinkProperties::class.java)
        Mockito.`when`(linkProperties.interfaceName).thenReturn(iface.name)
        val connectivity = Mockito.mock(ConnectivityManager::class.java)
        Mockito.`when`(connectivity.getLinkProperties(network)).thenReturn(linkProperties)
        setAppContext(mockContext(connectivity))
        DefaultNetworkMonitor.defaultNetwork = network
        val listener = Mockito.mock(InterfaceUpdateListener::class.java)

        DefaultNetworkMonitor.setListener(listener)

        // 链路属性和网卡 index 都已就绪时只上报一次；重试循环只用于两者尚未就绪的情况
        Mockito.verify(listener, Mockito.times(1))
            .updateDefaultInterface(anyString(), anyInt(), anyBoolean(), anyBoolean())
        Mockito.verify(listener).updateDefaultInterface(iface.name, iface.index, false, false)
    }

    private fun mockContext(connectivity: ConnectivityManager): Context {
        val context = Mockito.mock(Context::class.java)
        Mockito.`when`(context.applicationContext).thenReturn(context)
        Mockito.`when`(context.getSystemService(ConnectivityManager::class.java)).thenReturn(connectivity)
        Mockito.`when`(context.getSystemService(Context.CONNECTIVITY_SERVICE)).thenReturn(connectivity)
        Mockito.`when`(context.getSystemServiceName(ConnectivityManager::class.java))
            .thenReturn(Context.CONNECTIVITY_SERVICE)
        return context
    }

    // PluginManager.init 会初始化 MMKV 与 libbox 的原生库，JVM 单元测试里加载不了，
    // 这里只把 Context 写进它的私有字段，让 connectivity 取到模拟对象。connectivity 是
    // lazy 属性，第一次取到的模拟对象在同一个 JVM 里一直有效，清掉 Context 也不会重取；
    // 再加用例时要共用这个模拟对象
    private fun setAppContext(context: Context?) {
        PluginManager::class.java.getDeclaredField("_appContext").apply {
            isAccessible = true
            set(null, context)
        }
    }
}
