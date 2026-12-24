package com.spokenmargins.player

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager

/** Speech is paused, never talked over, so ducking is turned down too. */
class SystemAudioFocus(context: Context) : AudioFocus {
    var engine: PlaybackEngine? = null
    private val manager = context.getSystemService(AudioManager::class.java)
    private var held = false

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

    private val focusRequest = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
        .setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA)
            .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build())
        .setWillPauseWhenDucked(true)
        .setOnAudioFocusChangeListener(focusListener)
        .build()

    override fun request(): Boolean {
        if (held) return true
        held = manager.requestAudioFocus(focusRequest) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
        return held
    }

    override fun abandon() {
        manager.abandonAudioFocusRequest(focusRequest)
        held = false
    }
}
