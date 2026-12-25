package com.clashsing.flutter_sing_box.cs

import com.clashsing.flutter_sing_box.cs.models.ClientGroup
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

/** 通知栏「换一个」：换到默认组里的哪个节点，换成以后报哪个名字。 */
internal class NodeSwitcherTest {

    private val switcher = NodeSwitcher { "proxy" }

    private fun group(selected: String, vararg items: Pair<String, String>, selectable: Boolean = true, tag: String = "proxy") =
        ClientGroup(
            tag = tag,
            type = "selector",
            selectable = selectable,
            selected = selected,
            isExpand = false,
            items = items.map { ClientGroup.GroupItem(it.first, it.second, 0, 0) },
        )

    private val mixed = arrayOf(
        "auto" to "urltest", "node-a" to "shadowsocks", "direct" to "direct", "node-b" to "vmess",
        "手动分组" to "selector", "reject" to "block", "node-c" to "trojan",
    )

    @Test
    fun next_walksRealNodesInOrder_andWraps() {
        val seen = mutableListOf<String>()
        var current = "node-a"
        repeat(4) {
            switcher.updateGroups(listOf(group("x", "x" to "vmess", tag = "other"), group(current, *mixed)))
            val (tag, next) = switcher.request()!!
            assertEquals("proxy", tag)
            seen += next
            current = next
        }
        assertEquals(listOf("node-b", "node-c", "node-a", "node-b"), seen)
    }

    @Test
    fun noNext_whenNotOnARealNode_orOnlyOne() {
        for (selected in listOf("auto", "手动分组", "direct", "")) {
            switcher.updateGroups(listOf(group(selected, *mixed)))
            assertNull(switcher.next, "选中的是「$selected」")
        }
        switcher.updateGroups(listOf(group("node-a", "auto" to "urltest", "node-a" to "vmess")))
        assertNull(switcher.next)
        switcher.updateGroups(listOf(group("node-a", *mixed, selectable = false)))
        assertNull(switcher.next)
        switcher.updateGroups(emptyList())
        assertNull(switcher.next)
    }

    @Test
    fun noNext_inDirectMode_backAfterLeavingIt() {
        switcher.updateGroups(listOf(group("node-a", *mixed)))
        switcher.updateMode("Direct")
        assertNull(switcher.next)
        switcher.updateMode("Rule")
        assertEquals("node-b", switcher.next)
    }

    @Test
    fun reportsSwitched_onlyAfterKernelSwitched_andOnlyOnce() {
        switcher.updateGroups(listOf(group("node-a", *mixed)))
        switcher.request()
        assertNull(switcher.updateGroups(listOf(group("node-a", *mixed))), "内核还没换过去")
        assertEquals("node-b", switcher.updateGroups(listOf(group("node-b", *mixed))))
        assertNull(switcher.updateGroups(listOf(group("node-b", *mixed))))
    }

    @Test
    fun doesNotReport_whenChangedElsewhere() {
        switcher.updateGroups(listOf(group("node-a", *mixed)))
        assertNull(switcher.updateGroups(listOf(group("node-b", *mixed))), "在 App 里选的")
        switcher.request()
        assertNull(switcher.updateGroups(listOf(group("node-a", *mixed))), "点了以后又在 App 里选了别的")
        assertNull(switcher.updateGroups(listOf(group("node-c", *mixed))))
    }
}
