package io.nekohasekai.sfa.ktx

import kotlin.test.Test
import kotlin.test.assertEquals

internal class Ipv4NetworkTest {
    @Test
    fun hostBitsAreCleared() {
        assertEquals("172.19.0.0", ipv4Network("172.19.0.1", 30))
        assertEquals("172.19.0.4", ipv4Network("172.19.0.5", 30))
        assertEquals("10.8.0.0", ipv4Network("10.8.7.6", 16))
        assertEquals("198.18.3.4", ipv4Network("198.18.3.4", 32))
        assertEquals("0.0.0.0", ipv4Network("198.18.3.4", 0))
    }
}
