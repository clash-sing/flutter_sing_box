package io.nekohasekai.sfa.constant

object Action {
    const val SERVICE = "com.clashsing.vpn.SERVICE"
    const val SERVICE_CLOSE = "com.clashsing.vpn.SERVICE_CLOSE"

    // 修复 ‘serviceReload’
    const val SERVICE_RESTART = "io.nekohasekai.sfa.SERVICE_RESTART"
    // 通知栏「下一个节点」
    const val SERVICE_NEXT_NODE = "com.clashsing.vpn.SERVICE_NEXT_NODE"
    const val OPEN_URL = "com.clashsing.vpn.SERVICE_OPEN_URL"
}
