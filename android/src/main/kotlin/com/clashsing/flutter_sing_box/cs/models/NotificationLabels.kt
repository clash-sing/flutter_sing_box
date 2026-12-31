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
    val starting: String,
    val started: String,
    val channel: String,
    val direct: String,
    val hiddenInNodeName: List<String> = emptyList(),
    val notNodeWords: List<String> = emptyList(),
    val lostTitle: String? = null,
    val lostText: String? = null,
    val lostChannel: String? = null,
) {
    /** 换好节点以后的提示。 */
    fun switched(node: String): String = switchedTo.replace("{node}", nodeName(node))

    /** 通知上写的节点名，去掉 [hiddenInNodeName]。 */
    fun nodeName(node: String): String =
        hiddenInNodeName.fold(node) { name, hidden -> name.replace(hidden, "") }.trim()

    companion object {
        private val json = Json { ignoreUnknownKeys = true }

        fun parse(raw: String?): NotificationLabels? =
            raw?.let { runCatching { json.decodeFromString<NotificationLabels>(it) }.getOrNull() }
    }
}
