package com.clashsing.flutter_sing_box.cs

import com.clashsing.flutter_sing_box.cs.models.ClientGroup

/**
 * 通知栏「下一个节点」：默认组里按订阅顺序的下一个节点。
 *
 * 只在真实节点里换，跳过自动选择、子分组、直连和拒绝，也跳过名字里带 [notNodeWords] 的
 * （订阅里写剩余流量、到期时间的条目），到最后以后回到第一个。
 * 分组和模式由内核推送过来，方法在不同的线程上调用。
 */
internal class NodeSwitcher(private val notNodeWords: () -> List<String>) {

    private companion object {
        val NOT_NODES = setOf("selector", "urltest", "direct", "block")
    }

    private var group: ClientGroup? = null
    private var groupsArrived = false
    private var direct = false

    /** 点了「下一个节点」、内核还没换过去：从哪个节点换到哪个。 */
    private var switching: Pair<String, String>? = null

    /** 默认组现在选中的：节点，或者自动选择那一组。直连模式不经过节点，是 null。 */
    @get:Synchronized
    val current: String?
        get() = group?.selected?.takeIf { it.isNotEmpty() && !direct }

    /** 分组到了，也不是直连模式：打开 App 能选节点。默认出站不是分组的订阅没有 [current]，也能选。 */
    @get:Synchronized
    val canChoose: Boolean
        get() = groupsArrived && !direct

    /** 断开以后忘掉这份订阅的分组。 */
    @Synchronized
    fun reset() {
        updateGroup(null)
        groupsArrived = false
    }

    /**
     * 下一个节点。没有可换的时候是 null：正在用的不是默认组里直接选中的节点，只有一个节点，
     * 或者是直连模式（换了也用不上）。
     */
    @get:Synchronized
    val next: String?
        get() {
            val current = group?.takeIf { it.selectable && !direct } ?: return null
            val words = notNodeWords()
            val nodes = current.items.filter { it.type !in NOT_NODES }.map { it.tag }
                .filter { tag -> words.none { tag.contains(it, ignoreCase = true) } }
            val index = nodes.indexOf(current.selected)
            return if (index < 0 || nodes.size < 2) null else nodes[(index + 1) % nodes.size]
        }

    /** 更新默认组，订阅没有默认组时是 null。刚按 [request] 换好时返回换到的节点，只返回一次；在别处换的不算。 */
    @Synchronized
    fun updateGroup(newGroup: ClientGroup?): String? {
        group = newGroup
        groupsArrived = true
        val (from, to) = switching ?: return null
        val selected = newGroup?.selected
        if (selected == from) return null
        switching = null
        return to.takeIf { it == selected }
    }

    @Synchronized
    fun updateMode(mode: String) {
        direct = mode.equals("direct", ignoreCase = true)
    }

    /** 开始换：返回（分组，要换到的节点），由调用方发给内核。 */
    @Synchronized
    fun request(): Pair<String, String>? {
        val to = next ?: return null
        val current = group ?: return null
        switching = current.selected to to
        return current.tag to to
    }
}
