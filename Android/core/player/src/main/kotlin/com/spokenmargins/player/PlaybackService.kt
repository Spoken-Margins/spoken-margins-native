package com.spokenmargins.player

import android.app.PendingIntent
import android.net.Uri
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.Player
import androidx.media3.session.CommandButton
import androidx.media3.session.LibraryResult
import androidx.media3.session.MediaLibraryService
import androidx.media3.session.MediaSession
import com.google.common.collect.ImmutableList
import com.google.common.util.concurrent.ListenableFuture
import com.google.common.util.concurrent.SettableFuture
import com.spokenmargins.contracts.LibraryItem
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch

/** Keeps playback alive off screen and lets Android Auto browse the Library. */
class PlaybackService : MediaLibraryService() {
    private val scope = MainScope()
    private var session: MediaLibrarySession? = null

    private val host get() = application as PlayerHost

    override fun onCreate() {
        super.onCreate()
        val buttons = listOf(
            CommandButton.Builder(CommandButton.ICON_SKIP_BACK).setDisplayName("Skip back")
                .setPlayerCommand(Player.COMMAND_SEEK_BACK).build(),
            CommandButton.Builder(CommandButton.ICON_SKIP_FORWARD).setDisplayName("Skip forward")
                .setPlayerCommand(Player.COMMAND_SEEK_FORWARD).build(),
        )
        val builder = MediaLibrarySession.Builder(this, host.playback.sessionPlayer, Browse())
            .setMediaButtonPreferences(buttons)
        packageManager.getLaunchIntentForPackage(packageName)?.let {
            builder.setSessionActivity(PendingIntent.getActivity(this, 0, it, PendingIntent.FLAG_IMMUTABLE))
        }
        session = builder.build()
    }

    override fun onGetSession(controllerInfo: MediaSession.ControllerInfo) = session

    override fun onDestroy() {
        session?.release() // the player belongs to the app and stays
        session = null
        scope.cancel()
        super.onDestroy()
    }

    private fun <T : Any> later(work: suspend () -> T): ListenableFuture<T> {
        val result = SettableFuture.create<T>()
        scope.launch {
            try {
                host.openPlayback()
                result.set(work())
            } catch (failed: Exception) {
                result.setException(failed)
            }
        }
        return result
    }

    private inner class Browse : MediaLibrarySession.Callback {
        override fun onGetLibraryRoot(session: MediaLibrarySession, browser: MediaSession.ControllerInfo, params: LibraryParams?) =
            later { LibraryResult.ofItem(folder(ROOT, "Spoken Margins"), params) }

        override fun onGetChildren(
            session: MediaLibrarySession, browser: MediaSession.ControllerInfo, parentId: String, page: Int, pageSize: Int,
            params: LibraryParams?,
        ) = later {
            val all = children(parentId)
            val from = (page.toLong() * pageSize).coerceAtMost(all.size.toLong()).toInt()
            LibraryResult.ofItemList(ImmutableList.copyOf(all.subList(from, (from.toLong() + pageSize).coerceAtMost(all.size.toLong()).toInt())), params)
        }

        override fun onGetItem(session: MediaLibrarySession, browser: MediaSession.ControllerInfo, mediaId: String) = later {
            val item = host.playback.library.item(mediaId).first()
            if (item == null) LibraryResult.ofError<MediaItem>(androidx.media3.session.SessionError.ERROR_BAD_VALUE)
            else LibraryResult.ofItem(playable(item), null)
        }

        override fun onAddMediaItems(mediaSession: MediaSession, controller: MediaSession.ControllerInfo, mediaItems: List<MediaItem>) =
            later { mediaItems.toMutableList() }

        /** A headset's play button after the app was closed. */
        override fun onPlaybackResumption(
            mediaSession: MediaSession, controller: MediaSession.ControllerInfo, isForPlayback: Boolean,
        ) = later {
            val id = checkNotNull(host.playback.store.lastItemId) { "Nothing has been played yet." }
            val item = checkNotNull(host.playback.library.item(id).first()) { "That item is gone." }
            val place = host.playback.store.place(id)?.positionMs ?: 0
            MediaSession.MediaItemsWithStartPosition(listOf(playable(item)), 0, place)
        }
    }

    internal suspend fun children(parentId: String): List<MediaItem> {
        val items = host.playback.library.items.first()
        val byId = items.associateBy { it.id }
        return when (parentId) {
            ROOT -> listOf(folder(CONTINUE, "Continue"), folder(QUEUE, "Up next"), folder(LIBRARY, "Library"))
            CONTINUE -> items.filter { !it.finished && (it.progress != null || it.id == host.playback.store.lastItemId) }.map(::playable)
            QUEUE -> host.playback.store.queue.mapNotNull { byId[it] }.map(::playable)
            LIBRARY -> items.filter { !it.finished }.map(::playable)
            else -> emptyList()
        }
    }

    private fun folder(id: String, title: String) = MediaItem.Builder().setMediaId(id)
        .setMediaMetadata(MediaMetadata.Builder().setTitle(title).setIsBrowsable(true).setIsPlayable(false).build())
        .build()

    private fun playable(item: LibraryItem) = MediaItem.Builder().setMediaId(item.id)
        .setMediaMetadata(MediaMetadata.Builder().setTitle(item.title).setArtist(item.sourceTitle ?: item.author)
            .setArtworkUri(item.artworkURL?.let(Uri::parse)).setIsBrowsable(false).setIsPlayable(true).build())
        .build()

    companion object {
        const val ROOT = "root"
        const val CONTINUE = "continue"
        const val QUEUE = "queue"
        const val LIBRARY = "library"
    }
}
