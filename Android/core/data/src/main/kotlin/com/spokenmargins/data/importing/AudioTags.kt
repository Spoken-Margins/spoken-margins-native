package com.spokenmargins.data.importing

import android.content.Context
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMetadataRetriever
import android.net.Uri
import java.io.File

/** An audio file's duration and tags, which iPhone reads with AVFoundation. */
internal data class AudioTags(val title: String?, val author: String?, val durationMs: Long) {
    companion object {
        /** Null when the file can't be decoded as audio. */
        fun read(context: Context, file: File): AudioTags? {
            val retriever = MediaMetadataRetriever()
            return try {
                retriever.setDataSource(context, Uri.fromFile(file))
                fun tag(key: Int) = retriever.extractMetadata(key)?.trim()?.takeIf { it.isNotEmpty() }
                if (retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_HAS_AUDIO) == null && !hasAudioTrack(file)) return null
                AudioTags(
                    title = tag(MediaMetadataRetriever.METADATA_KEY_TITLE),
                    author = tag(MediaMetadataRetriever.METADATA_KEY_ARTIST) ?: tag(MediaMetadataRetriever.METADATA_KEY_AUTHOR),
                    durationMs = tag(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: 0,
                )
            } catch (_: RuntimeException) {
                null
            } finally {
                retriever.release()
            }
        }

        private fun hasAudioTrack(file: File): Boolean {
            val extractor = MediaExtractor()
            return try {
                extractor.setDataSource(file.path)
                (0 until extractor.trackCount).any {
                    extractor.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true
                }
            } catch (_: Exception) {
                false
            } finally {
                extractor.release()
            }
        }
    }
}
