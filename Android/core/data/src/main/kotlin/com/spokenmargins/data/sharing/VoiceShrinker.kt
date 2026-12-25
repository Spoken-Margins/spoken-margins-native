package com.spokenmargins.data.sharing

import android.content.Context
import android.net.Uri
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.util.UnstableApi
import androidx.media3.transformer.AudioEncoderSettings
import androidx.media3.transformer.Composition
import androidx.media3.transformer.DefaultEncoderFactory
import androidx.media3.transformer.EditedMediaItem
import androidx.media3.transformer.ExportException
import androidx.media3.transformer.ExportResult
import androidx.media3.transformer.Transformer
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import java.io.File
import kotlin.coroutines.resume

/** Re-encodes one voice recording smaller before it is sent. The stored recording is never touched. */
fun interface VoiceShrinker {
    /** True when [destination] now holds a copy. */
    suspend fun shrink(source: File, destination: File): Boolean
}

/** AAC in `.m4a`, which every shipped iPhone build accepts. The iPhone sends HE-AAC at 24 kbps; this is AAC at 32. */
@androidx.annotation.OptIn(UnstableApi::class)
class Media3VoiceShrinker(private val context: Context) : VoiceShrinker {
    // Transformer must be built and started on a thread with a Looper.
    override suspend fun shrink(source: File, destination: File): Boolean = withContext(Dispatchers.Main) {
        suspendCancellableCoroutine { done ->
            val encoder = DefaultEncoderFactory.Builder(context)
                .setRequestedAudioEncoderSettings(AudioEncoderSettings.Builder().setBitrate(32_000).build())
                .build()
            val transformer = Transformer.Builder(context)
                .setAudioMimeType(MimeTypes.AUDIO_AAC)
                .setEncoderFactory(encoder)
                .addListener(object : Transformer.Listener {
                    override fun onCompleted(composition: Composition, exportResult: ExportResult) = done.resume(true)
                    override fun onError(composition: Composition, exportResult: ExportResult, exportException: ExportException) =
                        done.resume(false)
                })
                .build()
            done.invokeOnCancellation { context.mainExecutor.execute { transformer.cancel() } }
            transformer.start(EditedMediaItem.Builder(MediaItem.fromUri(Uri.fromFile(source))).setRemoveVideo(true).build(), destination.path)
        }
    }
}
