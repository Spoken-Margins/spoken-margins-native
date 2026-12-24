package com.spokenmargins.player

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.os.Build

/** Speech is paused, never talked over, so ducking is turned down too. */
class SystemAudioFocus(context: Context) : AudioFocus {
    var engine: PlaybackEngine? = null
    private val manager = context.getSystemService(AudioManager::class.java)
    private var held = false
    private var share = Share.Alone

    val focusListener = AudioManager.OnAudioFocusChangeListener { change ->
        when (change) {
            AudioManager.AUDIOFOCUS_GAIN -> {
                held = true
                engine?.onFocusGained()
            }
            AudioManager.AUDIOFOCUS_LOSS -> {
                held = false
                engine?.onFocusLost(transient = false)
            }
            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT, AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK -> {
                held = false // Play during a call must ask again, and be refused
                engine?.onFocusLost(transient = true)
            }
        }
    }

    private val alone = request(AudioManager.AUDIOFOCUS_GAIN)
    private val lowerOthers = request(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK)

    private fun request(gain: Int) = AudioFocusRequest.Builder(gain)
        .setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA)
            .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build())
        .setWillPauseWhenDucked(true)
        .setOnAudioFocusChangeListener(focusListener)
        .build()

    private val current get() = if (share == Share.MixAndLower) lowerOthers else alone

    init {
        // Mixing without lowering holds no focus, so a call would not be heard about. The phone's mode says.
        if (Build.VERSION.SDK_INT >= 31) {
            manager.addOnModeChangedListener(context.mainExecutor) { mode ->
                if (share == Share.Mix) {
                    if (mode == AudioManager.MODE_NORMAL) engine?.onFocusGained() else engine?.onFocusLost(transient = true)
                }
            }
        }
    }

    override fun request(): Boolean {
        if (share == Share.Mix) return manager.mode == AudioManager.MODE_NORMAL
        if (held) return true
        held = manager.requestAudioFocus(current) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
        return held
    }

    override fun abandon() {
        manager.abandonAudioFocusRequest(current)
        held = false
    }

    override fun share(share: Share) {
        if (share == this.share) return
        if (held) abandon()
        this.share = share
    }
}
