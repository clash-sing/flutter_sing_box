package io.nekohasekai.sfa.ktx

import android.net.IpPrefix
import android.os.Build
import androidx.annotation.RequiresApi
import io.nekohasekai.libbox.ConnectionIterator
import io.nekohasekai.libbox.LogEntry
import io.nekohasekai.libbox.LogIterator
import io.nekohasekai.libbox.RoutePrefix
import io.nekohasekai.libbox.StringBox
import io.nekohasekai.libbox.StringIterator
import java.net.InetAddress
import io.nekohasekai.libbox.Connection as LibboxConnection

val StringBox?.unwrap: String
    get() {
        if (this == null) return ""
        return value
    }

fun Iterable<String>.toStringIterator(): StringIterator {
    return object : StringIterator {
        val iterator = iterator()

        override fun len(): Int {
            // not used by core
            return 0
        }

        override fun hasNext(): Boolean = iterator.hasNext()

        override fun next(): String = iterator.next()
    }
}

fun StringIterator.toList(): List<String> = mutableListOf<String>().apply {
    while (hasNext()) {
        add(next())
    }
}

fun LogIterator.toList(): List<LogEntry> = mutableListOf<LogEntry>().apply {
    while (hasNext()) {
        add(next())
    }
}

@RequiresApi(Build.VERSION_CODES.TIRAMISU)
fun RoutePrefix.toIpPrefix() = IpPrefix(InetAddress.getByName(address()), prefix())

fun ConnectionIterator.toList(): List<LibboxConnection> = mutableListOf<LibboxConnection>().apply {
    while (hasNext()) {
        add(next())
    }
}

/** IPv4 地址 [address] 所在网段（前缀长度 [prefix]）的网络地址。 */
fun ipv4Network(address: String, prefix: Int): String {
    val value = address.split('.').fold(0L) { acc, part -> acc shl 8 or part.toLong() }
    val network = value ushr (32 - prefix) shl (32 - prefix)
    return listOf(24, 16, 8, 0).joinToString(".") { (network ushr it and 0xFF).toString() }
}
