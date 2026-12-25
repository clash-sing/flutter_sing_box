package com.clashsing.flutter_sing_box.cs.models

import android.annotation.SuppressLint
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json

/** 通知栏按钮和提示的文字，由 App 按界面语言写入。Dart 侧是 `NotificationLabels`，两边一起改。 */
@SuppressLint("UnsafeOptInUsageError")
@Serializable
internal data class NotificationLabels(
    val stop: String,
    val nextNode: String,
    val chooseNode: String,
    val switchedTo: String,
    val hiddenInNodeName: List<String> = emptyList(),
) {
    /** 换好节点以后的提示。 */
    fun switched(node: String): String {
        val name = hiddenInNodeName.fold(node) { name, hidden -> name.replace(hidden, "") }.trim()
        return switchedTo.replace("{node}", name)
    }

    companion object {
        private val json = Json { ignoreUnknownKeys = true }

        fun parse(raw: String?): NotificationLabels? =
            raw?.let { runCatching { json.decodeFromString<NotificationLabels>(it) }.getOrNull() }
    }
}
