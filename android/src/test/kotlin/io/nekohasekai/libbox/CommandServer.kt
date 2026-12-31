package io.nekohasekai.libbox

/**
 * 代替内核库里的同名类：真的那个一加载就要装载原生库，单元测试里没有。
 * 只有 [io.nekohasekai.sfa.bg.BoxService] 用到的几个方法。
 */
class CommandServer(
    @Suppress("unused") private val handler: CommandServerHandler,
    @Suppress("unused") private val platform: PlatformInterface,
) {
    companion object {
        /** 按顺序记下调用。 */
        val calls: MutableList<String> = java.util.Collections.synchronizedList(mutableListOf())

        /** 启动期间做什么：正常返回是启动成功，或者被 [closeService] 打断（内核打断时也不报错）。 */
        var onStart: () -> Unit = {}
        var onNeedWifiState: () -> Unit = {}

        /** 命令服务自己启动时做什么，在内核启动以前。 */
        var onServerStart: () -> Unit = {}

        fun reset() {
            calls.clear()
            onStart = {}
            onNeedWifiState = {}
            onServerStart = {}
        }
    }

    fun start() = onServerStart()

    fun startOrReloadService(@Suppress("unused") config: String, @Suppress("unused") options: OverrideOptions) {
        calls += "启动内核"
        onStart()
    }

    fun closeService() {
        calls += "关闭内核"
    }

    fun close() {
        calls += "关闭服务端"
    }

    fun needWIFIState(): Boolean {
        onNeedWifiState()
        return false
    }

    fun setError(@Suppress("unused") message: String) = Unit

    fun pause() = Unit

    fun wake() = Unit
}

class OverrideOptions {
    var autoRedirect = false
}
