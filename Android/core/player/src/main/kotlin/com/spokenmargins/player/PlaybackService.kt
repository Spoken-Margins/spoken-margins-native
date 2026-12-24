package com.spokenmargins.player

import android.app.PendingIntent
import android.net.Uri
import android.os.Bundle
import android.os.Process
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.Player
import androidx.media3.session.CommandButton
import androidx.media3.session.LibraryResult
import androidx.media3.session.MediaConstants
import androidx.media3.session.MediaLibraryService
import androidx.media3.session.MediaSession
import androidx.media3.session.SessionCommand
import androidx.media3.session.SessionError
import androidx.media3.session.SessionResult
import com.google.common.collect.ImmutableList
import com.google.common.util.concurrent.Futures
import com.google.common.util.concurrent.ListenableFuture
import com.google.common.util.concurrent.SettableFuture
import com.spokenmargins.contracts.ItemKind
import com.spokenmargins.contracts.LibraryItem
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.catch
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map

/** Keeps playback alive off screen, and is what Android Auto browses and presses. */
class PlaybackService : MediaLibraryService() {
    private val scope = MainScope()
    internal var session: MediaLibrarySession? = null
        private set
    private var justMarked: Job? = null
    internal val car: MediaLibrarySession.Callback = Car()

    private val host get() = application as PlayerHost

    /** False in a build whose application doesn't offer a player yet; the car then finds nothing, and nothing crashes. */
    private val hosted get() = application is PlayerHost

    override fun onCreate() {
        super.onCreate()
        if (!hosted) return
        val builder = MediaLibrarySession.Builder(this, host.playback.sessionPlayer, car)
            .setMediaButtonPreferences(buttons(marked = false))
        packageManager.getLaunchIntentForPackage(packageName)?.let {
            builder.setSessionActivity(PendingIntent.getActivity(this, 0, it, PendingIntent.FLAG_IMMUTABLE))
        }
        session = builder.build()
        scope.launch {
            host.openPlayback()
            // A car keeps showing a list until it is told the list moved.
            val playback = host.playback
            combine(playback.library.items, playback.engine.state.map { it.itemId to it.queue }.distinctUntilChanged()) { items, _ -> items }
                .catch { } // a car keeps the list it has
                .collect {
                    for (parent in listOf(CONTINUE, QUEUE, LIBRARY)) {
                        session?.notifyChildrenChanged(parent, children(parent).size, null)
                    }
                }
        }
    }

    internal fun buttons(marked: Boolean): List<CommandButton> = buildList {
        add(CommandButton.Builder(CommandButton.ICON_SKIP_BACK).setDisplayName("Skip back")
            .setPlayerCommand(Player.COMMAND_SEEK_BACK).build())
        add(CommandButton.Builder(CommandButton.ICON_SKIP_FORWARD).setDisplayName("Skip forward")
            .setPlayerCommand(Player.COMMAND_SEEK_FORWARD).build())
        // One press and no talking: recording while driving isn't offered, and Android keeps the microphone from a
        // service a car button reaches. The icon changes shape, not only colour, to say it worked.
        if (host.playback.marker != null) {
            add(CommandButton.Builder(if (marked) CommandButton.ICON_BOOKMARK_FILLED else CommandButton.ICON_BOOKMARK_UNFILLED)
                .setDisplayName(if (marked) "Marked" else "Mark this spot")
                .setSessionCommand(MARK).build())
        }
    }

    private suspend fun mark(): Boolean {
        val marker = host.playback.marker ?: return false
        val (itemId, place) = host.playback.engine.placeNow() ?: return false
        marker.mark(itemId, place)
        justMarked?.cancel()
        justMarked = scope.launch {
            session?.setMediaButtonPreferences(buttons(marked = true))
            delay(MARKED_MS)
            session?.setMediaButtonPreferences(buttons(marked = false))
        }
        return true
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

    private fun <T> page(all: List<T>, page: Int, pageSize: Int): ImmutableList<T> {
        val from = (page.toLong() * pageSize).coerceIn(0, all.size.toLong())
        val to = (from + pageSize).coerceAtMost(all.size.toLong())
        return ImmutableList.copyOf(all.subList(from.toInt(), to.toInt()))
    }

    private inner class Car : MediaLibrarySession.Callback {
        /**
         * The service is exported for cars and Bluetooth, so any app can knock. Only this app, what Android itself
         * trusts and the car may list the Library or press play.
         */
        override fun onConnect(session: MediaSession, controller: MediaSession.ControllerInfo): MediaSession.ConnectionResult =
            if (!(controller.uid == Process.myUid() || controller.isTrusted ||
                    session.isAutomotiveController(controller) || session.isAutoCompanionController(controller))
            ) MediaSession.ConnectionResult.reject()
            else MediaSession.ConnectionResult.AcceptedResultBuilder(session)
                .setAvailableSessionCommands(
                    MediaSession.ConnectionResult.DEFAULT_SESSION_AND_LIBRARY_COMMANDS.buildUpon().add(MARK).build())
                .build()

        /** A car's "next" is a button on a screen, not a double press: it only ever skips. */
        override fun onPlayerCommandRequest(session: MediaSession, controller: MediaSession.ControllerInfo, playerCommand: Int): Int {
            val car = session.isAutomotiveController(controller) || session.isAutoCompanionController(controller)
            if (car && playerCommand == Player.COMMAND_SEEK_TO_NEXT) {
                host.playback.engine.skipForward()
                return SessionResult.RESULT_INFO_SKIPPED
            }
            return SessionResult.RESULT_SUCCESS
        }

        override fun onCustomCommand(
            session: MediaSession, controller: MediaSession.ControllerInfo, customCommand: SessionCommand, args: Bundle,
        ): ListenableFuture<SessionResult> = later {
            val done = customCommand.customAction == MARK.customAction && mark()
            SessionResult(if (done) SessionResult.RESULT_SUCCESS else SessionError.ERROR_UNKNOWN)
        }

        override fun onGetLibraryRoot(session: MediaLibrarySession, browser: MediaSession.ControllerInfo, params: LibraryParams?) =
            // Answered at once: a car, System UI or Bluetooth blocks the main thread until it is.
            Futures.immediateFuture(LibraryResult.ofItem(folder(ROOT, "Spoken Margins"), params))

        override fun onGetChildren(
            session: MediaLibrarySession, browser: MediaSession.ControllerInfo, parentId: String, page: Int, pageSize: Int,
            params: LibraryParams?,
        ) = later { LibraryResult.ofItemList(page(children(parentId), page, pageSize), params) }

        override fun onGetItem(session: MediaLibrarySession, browser: MediaSession.ControllerInfo, mediaId: String) = later {
            val item = host.playback.library.item(mediaId).first()
            if (item == null) LibraryResult.ofError<MediaItem>(SessionError.ERROR_BAD_VALUE)
            else LibraryResult.ofItem(playable(item), null)
        }

        override fun onSearch(
            session: MediaLibrarySession, browser: MediaSession.ControllerInfo, query: String, params: LibraryParams?,
        ) = later {
            session.notifySearchResultChanged(browser, query, host.playback.library.search(query).size, params)
            LibraryResult.ofVoid(params)
        }

        override fun onGetSearchResult(
            session: MediaLibrarySession, browser: MediaSession.ControllerInfo, query: String, page: Int, pageSize: Int,
            params: LibraryParams?,
        ) = later { LibraryResult.ofItemList(page(host.playback.library.search(query).map(::playable), page, pageSize), params) }

        /** A tapped row arrives with its id; "play the salt one" arrives with only the words that were said. */
        override fun onAddMediaItems(mediaSession: MediaSession, controller: MediaSession.ControllerInfo, mediaItems: List<MediaItem>) =
            later { mediaItems.map { resolve(it) }.toMutableList() }

        /** A headset's or car's play button after the app was closed. */
        override fun onPlaybackResumption(
            mediaSession: MediaSession, controller: MediaSession.ControllerInfo, isForPlayback: Boolean,
        ) = later {
            val id = checkNotNull(host.playback.store.lastItemId) { "Nothing has been played yet." }
            val item = checkNotNull(host.playback.library.item(id).first()) { "That item is gone." }
            val place = host.playback.store.place(id)?.positionMs ?: 0
            MediaSession.MediaItemsWithStartPosition(listOf(playable(item)), 0, place)
        }
    }

    internal suspend fun resolve(requested: MediaItem): MediaItem {
        val words = requested.requestMetadata.searchQuery
        if (requested.mediaId.isNotEmpty() || words == null) return requested
        // "Play Spoken Margins", with nothing named, carries on.
        val found = if (words.isBlank()) children(CONTINUE).firstOrNull()
        else host.playback.library.search(words.trim()).firstOrNull()?.let(::playable)
        return checkNotNull(found) { "Nothing in the Library matches that." }
    }

    internal suspend fun children(parentId: String): List<MediaItem> {
        val items = host.playback.library.items.first()
        val byId = items.associateBy { it.id }
        val last = host.playback.store.lastItemId
        return when (parentId) {
            ROOT -> listOf(folder(CONTINUE, "Continue"), folder(QUEUE, "Up next"), folder(LIBRARY, "Library"))
            CONTINUE -> items.filter { !it.finished && (it.progress != null || it.id == last) }
                .sortedByDescending { it.id == last }.map(::playable)
            QUEUE -> host.playback.store.queue.mapNotNull(byId::get).map(::playable)
            LIBRARY -> items.filter { !it.finished }.map(::playable)
            else -> emptyList()
        }
    }

    private fun folder(id: String, title: String) = MediaItem.Builder().setMediaId(id)
        .setMediaMetadata(MediaMetadata.Builder().setTitle(title).setIsBrowsable(true).setIsPlayable(false).build())
        .build()

    /** A row, with the bar a car draws for how far in the listener is. */
    private fun playable(item: LibraryItem): MediaItem {
        val extras = Bundle()
        val progress = item.progress
        extras.putInt(MediaConstants.EXTRAS_KEY_COMPLETION_STATUS, when {
            item.finished -> MediaConstants.EXTRAS_VALUE_COMPLETION_STATUS_FULLY_PLAYED
            progress != null -> MediaConstants.EXTRAS_VALUE_COMPLETION_STATUS_PARTIALLY_PLAYED
            else -> MediaConstants.EXTRAS_VALUE_COMPLETION_STATUS_NOT_PLAYED
        })
        if (progress != null) extras.putDouble(MediaConstants.EXTRAS_KEY_COMPLETION_PERCENTAGE, progress.toDouble().coerceIn(0.0, 1.0))
        return MediaItem.Builder().setMediaId(item.id)
            .setMediaMetadata(MediaMetadata.Builder().setTitle(item.title).setArtist(item.sourceTitle ?: item.author)
                .setArtworkUri(item.artworkURL?.let(Uri::parse)).setIsBrowsable(false).setIsPlayable(true)
                .setMediaType(if (item.kind == ItemKind.Audio) MediaMetadata.MEDIA_TYPE_PODCAST_EPISODE else MediaMetadata.MEDIA_TYPE_AUDIO_BOOK_CHAPTER)
                .setExtras(extras).build())
            .build()
    }

    companion object {
        const val ROOT = "root"
        const val CONTINUE = "continue"
        const val QUEUE = "queue"
        const val LIBRARY = "library"
        val MARK = SessionCommand("com.spokenmargins.MARK", Bundle.EMPTY)
        private const val MARKED_MS = 3_000L
    }
}
