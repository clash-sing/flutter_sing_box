package com.clashsing.flutter_sing_box.cs

import com.clashsing.flutter_sing_box.cs.models.NotificationLabels
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

/** App 写的通知栏文字（JSON，Dart 侧是 `NotificationLabels.toJson`）。 */
internal class NotificationLabelsTest {

    @Test
    fun parsesWhatDartWrites() {
        val labels = NotificationLabels.parse(
            """{"stop":"断开","nextNode":"下一个节点","chooseNode":"选节点","switchedTo":"已换到 {node}","hiddenInNodeName":["🇹🇼"],"starting":"连接中","started":"已连接","channel":"连接状态","direct":"直连，不经过节点","notNodeWords":["剩余流量"],"lostTitle":"VPN 已断开","lostText":"正文","lostChannel":"意外断开"}""",
        )!!
        assertEquals("断开", labels.stop)
        assertEquals("已换到 node-a", labels.switched("node-a"))
        assertEquals("已换到 node-a", labels.switched("🇹🇼 node-a"))
        assertEquals("node-a", labels.nodeName("🇹🇼 node-a"))
        assertEquals(listOf("剩余流量"), labels.notNodeWords)
        assertEquals(
            listOf("连接中", "已连接", "连接状态", "直连，不经过节点"),
            listOf(labels.starting, labels.started, labels.channel, labels.direct),
        )
        assertEquals(listOf("VPN 已断开", "正文", "意外断开"), listOf(labels.lostTitle, labels.lostText, labels.lostChannel))
    }

    @Test
    fun missingOrBroken_isNull() {
        assertNull(NotificationLabels.parse(null))
        assertNull(NotificationLabels.parse("{"))
        assertNull(NotificationLabels.parse("""{"stop":"断开"}"""))
    }
}
