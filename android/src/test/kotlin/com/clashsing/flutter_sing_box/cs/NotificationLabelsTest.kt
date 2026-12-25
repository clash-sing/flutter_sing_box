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
            """{"stop":"断开","nextNode":"换一个","chooseNode":"选节点","switchedTo":"已换到 {node}","hiddenInNodeName":["🇹🇼"]}""",
        )!!
        assertEquals("断开", labels.stop)
        assertEquals("已换到 node-a", labels.switched("node-a"))
        assertEquals("已换到 node-a", labels.switched("🇹🇼 node-a"))
    }

    @Test
    fun missingOrBroken_isNull() {
        assertNull(NotificationLabels.parse(null))
        assertNull(NotificationLabels.parse("{"))
        assertNull(NotificationLabels.parse("""{"stop":"断开"}"""))
    }
}
