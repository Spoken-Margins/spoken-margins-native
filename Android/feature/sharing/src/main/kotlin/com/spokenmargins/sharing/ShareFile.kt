package com.spokenmargins.sharing

import android.content.ClipData
import android.content.Context
import android.content.Intent
import androidx.core.content.FileProvider
import java.io.File

/** Hands a packet or a backup to Android's share sheet, readable only by the app the listener picks. */
internal fun shareFile(context: Context, path: String, subject: String): Boolean = runCatching {
    val uri = FileProvider.getUriForFile(context, "${context.packageName}.sharing", File(path))
    val send = Intent(Intent.ACTION_SEND)
        .setType(if (path.endsWith(".zip")) "application/zip" else "application/octet-stream")
        .putExtra(Intent.EXTRA_STREAM, uri)
        .putExtra(Intent.EXTRA_SUBJECT, subject)
        .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    send.clipData = ClipData.newRawUri(null, uri)
    context.startActivity(Intent.createChooser(send, null).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
}.isSuccess
