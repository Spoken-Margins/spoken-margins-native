package com.spokenmargins.design

/** `4:07`, or `1:04:07` from an hour up. */
fun clock(ms: Long): String {
    val seconds = ms.coerceAtLeast(0) / 1000
    val tail = "%02d".format(seconds % 60)
    return if (seconds >= 3600) "${seconds / 3600}:${"%02d".format(seconds / 60 % 60)}:$tail" else "${seconds / 60}:$tail"
}
