package io.nekohasekai.sfa.bg

import com.tencent.mmkv.MMKV
import org.mockito.ArgumentMatchers.any
import org.mockito.Mockito

/** App 写进 MMKV 的通知文字。SettingsManager 是单例，第一次读设置时留住存储，所以各个测试类共用这一份。 */
internal object StoredLabels {
    const val EXAMPLE =
        """{"stop":"Stop","nextNode":"Next","chooseNode":"Choose","switchedTo":"","starting":"","started":"","channel":"","direct":"Direct, no proxy"}"""

    var json: String? = EXAMPLE

    val mmkv: MMKV = Mockito.mock(MMKV::class.java).also {
        Mockito.`when`(it.decodeString(any())).thenAnswer { json }
    }
}
