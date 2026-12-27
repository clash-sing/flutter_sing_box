package com.clashsing.flutter_sing_box.cs

import com.clashsing.flutter_sing_box.cs.models.ClientGroup
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** 通知栏「下一个节点」：换到默认组里的哪个节点，换成以后报哪个名字。 */
internal class NodeSwitcherTest {

    private val switcher = NodeSwitcher { listOf("剩余流量", "Expire") }

    private fun group(selected: String, vararg items: Pair<String, String>, selectable: Boolean = true) =
        ClientGroup(
            tag = "proxy",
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
            switcher.updateGroup(group(current, *mixed))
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
            switcher.updateGroup(group(selected, *mixed))
            assertNull(switcher.next, "选中的是「$selected」")
        }
        switcher.updateGroup(group("node-a", "auto" to "urltest", "node-a" to "vmess"))
        assertNull(switcher.next)
        switcher.updateGroup(group("node-a", *mixed, selectable = false))
        assertNull(switcher.next)
        switcher.updateGroup(null)
        assertNull(switcher.next)
    }

    @Test
    fun next_skipsInfoEntries_byName() {
        val items = arrayOf("剩余流量：87 GB" to "vmess", "EXPIRE 示例" to "vmess", "node-a" to "vmess", "node-b" to "vmess")
        switcher.updateGroup(group("node-b", *items))
        assertEquals("node-a", switcher.next)
        switcher.updateGroup(group("node-a", *items.take(3).toTypedArray()))
        assertNull(switcher.next, "跳过以后只剩一个")
    }

    // 通知每秒问一次。大订阅有上千个节点，分组没变时不能每次都从头筛
    @Test
    fun next_doesNotScanItemsAgain_untilGroupOrWordsChange() {
        var words = listOf("剩余流量")
        var reads = 0
        val items = List(1000) { ClientGroup.GroupItem("node-$it", "vmess", 0, 0) }
        val counted = object : AbstractList<ClientGroup.GroupItem>() {
            override val size get() = items.size
            override fun get(index: Int) = items[index].also { reads++ }
        }
        val switcher = NodeSwitcher { words }
        switcher.updateGroup(group("node-0").copy(items = counted))
        assertEquals("node-1", switcher.next)
        val once = reads
        repeat(10) { assertEquals("node-1", switcher.next) }
        assertEquals(once, reads, "分组没变，不重新筛")
        words = listOf("node-1")
        assertEquals("node-2", switcher.next, "界面语言变了，按新的字筛")
        switcher.updateGroup(group("node-2").copy(items = items.filter { it.tag != "node-3" }))
        assertEquals("node-4", switcher.next, "换了分组")
    }

    @Test
    fun noNext_inDirectMode_backAfterLeavingIt() {
        switcher.updateGroup(group("node-a", *mixed))
        switcher.updateMode("Direct")
        assertNull(switcher.next)
        switcher.updateMode("Rule")
        assertEquals("node-b", switcher.next)
    }

    @Test
    fun reportsSwitched_onlyAfterKernelSwitched_andOnlyOnce() {
        switcher.updateGroup(group("node-a", *mixed))
        switcher.request()
        assertNull(switcher.updateGroup(group("node-a", *mixed)), "内核还没换过去")
        assertEquals("node-b", switcher.updateGroup(group("node-b", *mixed)))
        assertNull(switcher.updateGroup(group("node-b", *mixed)))
    }

    @Test
    fun doesNotReport_whenChangedElsewhere() {
        switcher.updateGroup(group("node-a", *mixed))
        assertNull(switcher.updateGroup(group("node-b", *mixed)), "在 App 里选的")
        switcher.request()
        assertNull(switcher.updateGroup(group("node-a", *mixed)), "点了以后又在 App 里选了别的")
        assertNull(switcher.updateGroup(group("node-c", *mixed)))
    }

    @Test
    fun current_isWhatDefaultGroupUses_andEmptyInDirectMode() {
        assertNull(switcher.current)
        switcher.updateGroup(group("node-a", *mixed))
        assertEquals("node-a", switcher.current)
        switcher.updateGroup(group("auto", *mixed))
        assertEquals("auto", switcher.current)
        switcher.updateMode("Direct")
        assertNull(switcher.current, "直连不经过节点")
        switcher.updateMode("Rule")
        switcher.updateGroup(group("", *mixed))
        assertNull(switcher.current)
    }

    // 用自动选择时要写出真正在走的节点，和 App 主页一致；还没测出结果时写组名
    @Test
    fun current_followsGroupsToTheNode_andNextStaysEmpty() {
        val selected = mapOf("proxy" to "手动分组", "手动分组" to "auto", "auto" to "node-c")
        switcher.updateGroup(group("手动分组", *mixed), selected)
        assertEquals("node-c", switcher.current)
        assertNull(switcher.next, "选中的是分组，不能替用户换掉")
        switcher.updateGroup(group("auto", *mixed), mapOf("proxy" to "auto", "auto" to ""))
        assertEquals("auto", switcher.current, "自动选择还没有结果")
    }

    @Test
    fun reset_forgetsDirectMode() {
        switcher.updateMode("Direct")
        assertTrue(switcher.direct)
        switcher.reset()
        assertFalse(switcher.direct, "断开以后，下一份订阅的模式还没到")
    }

    // 默认出站是直连或单个节点的订阅没有默认组，但还能打开 App 选别的分组
    @Test
    fun canChoose_onceGroupsArrive_evenWithoutDefaultGroup_butNotInDirectMode() {
        assertFalse(switcher.canChoose, "分组还没到")
        switcher.updateGroup(null)
        assertTrue(switcher.canChoose, "没有默认组")
        switcher.updateMode("Direct")
        assertFalse(switcher.canChoose, "直连不经过节点")
        switcher.updateMode("Rule")
        assertTrue(switcher.canChoose, "离开直连模式以后")
        switcher.reset()
        assertFalse(switcher.canChoose, "断开以后")
    }
}
