package com.clashsing.flutter_sing_box.cs

import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.StandardMethodCodec
import io.nekohasekai.sfa.constant.Status
import io.nekohasekai.sfa.utils.CommandClient
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.cancel
import org.mockito.Mockito
import java.nio.ByteBuffer
import kotlin.test.AfterTest
import kotlin.test.Test

/** 状态连接（内核每秒推送一次流量）只在 Dart 监听 `connected_status_event` 时开着。 */
internal class SingBoxConnectorStatusTest {

    private val messenger = FakeMessenger()
    private val status = Mockito.mock(CommandClient::class.java)
    private val group = Mockito.mock(CommandClient::class.java)
    private val clashMode = Mockito.mock(CommandClient::class.java)
    private val log = Mockito.mock(CommandClient::class.java)
    private val scope = CoroutineScope(Dispatchers.Default)
    private val connector = SingBoxConnector(messenger).apply {
        statusClient = status
        groupClient = group
        clashModeClient = clashMode
        logClient = log
        coroutineScope = scope
    }

    @AfterTest
    fun tearDown() = scope.cancel()

    @Test
    fun serviceStarted_withoutListener_connectsAllButStatus() {
        connector.proxyStatus = Status.Started

        connector.connectClient()

        Mockito.verify(status, Mockito.never()).connect()
        Mockito.verify(group).connect()
        Mockito.verify(clashMode).connect()
        Mockito.verify(log).connect()
    }

    @Test
    fun serviceStarted_withListener_connectsStatus() {
        messenger.send("listen")
        // 监听会在后台线程里同步一次：等它按「未启动」断开之后再启动，后面的连接就只能来自启动
        Mockito.verify(status, Mockito.timeout(2000)).disconnect()
        connector.proxyStatus = Status.Started

        connector.connectClient()

        Mockito.verify(status).connect()
    }

    @Test
    fun cancelThenListen_whileStarted_disconnectsAndReconnectsOnlyStatus() {
        connector.proxyStatus = Status.Started
        messenger.send("listen")
        Mockito.verify(status, Mockito.timeout(2000)).connect()
        Mockito.clearInvocations(status)

        messenger.send("cancel")
        Mockito.verify(status, Mockito.timeout(2000)).disconnect()
        Mockito.verify(status, Mockito.never()).connect()

        messenger.send("listen")
        Mockito.verify(status, Mockito.timeout(2000)).connect()
        Mockito.verifyNoInteractions(group, clashMode, log)
    }

    @Test
    fun listen_whileStopped_doesNotConnectStatus() {
        connector.proxyStatus = Status.Stopped

        messenger.send("listen")

        // 连接在后台线程里做：等它走到「断开」这一支，再看有没有连接
        Mockito.verify(status, Mockito.timeout(2000)).disconnect()
        Mockito.verify(status, Mockito.never()).connect()
    }

    private class FakeMessenger : BinaryMessenger {
        private val handlers = mutableMapOf<String, BinaryMessenger.BinaryMessageHandler?>()

        fun send(method: String) {
            val message = StandardMethodCodec.INSTANCE.encodeMethodCall(MethodCall(method, null))
            message.flip()
            handlers["connected_status_event"]!!.onMessage(message) {}
        }

        override fun setMessageHandler(channel: String, handler: BinaryMessenger.BinaryMessageHandler?) {
            handlers[channel] = handler
        }

        override fun send(channel: String, message: ByteBuffer?) {}

        override fun send(channel: String, message: ByteBuffer?, callback: BinaryMessenger.BinaryReply?) {}
    }
}
