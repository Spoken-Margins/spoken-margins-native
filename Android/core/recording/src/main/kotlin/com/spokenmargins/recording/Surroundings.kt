package com.spokenmargins.recording

import android.app.ActivityManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioAttributes
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.MediaPlayer
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import com.spokenmargins.bridge.SwiftCore
import kotlinx.serialization.Serializable
import java.io.File
import java.util.Base64

/** What the rest of the phone does to a recording. */
enum class Interruption {
    /** A call or the assistant took the audio for now. */
    Call,
    /** Another app took the audio for good. */
    TakenOver,
    HeadphonesRemoved,
    /** The call is over. */
    Over,
}

fun interface Interruptions {
    /** Reports events until the returned function is called. */
    fun watch(on: (Interruption) -> Unit): () -> Unit
}

class PhoneInterruptions(private val context: Context) : Interruptions {
    override fun watch(on: (Interruption) -> Unit): () -> Unit {
        val audio = context.getSystemService(AudioManager::class.java)
        val main = Handler(Looper.getMainLooper())
        val focus = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT)
            .setAudioAttributes(
                AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_VOICE_COMMUNICATION)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build())
            .setOnAudioFocusChangeListener({ change ->
                when (change) {
                    AudioManager.AUDIOFOCUS_GAIN -> on(Interruption.Over)
                    AudioManager.AUDIOFOCUS_LOSS -> on(Interruption.TakenOver)
                    AudioManager.AUDIOFOCUS_LOSS_TRANSIENT -> on(Interruption.Call)
                }
            }, main)
            .build()
        audio.requestAudioFocus(focus)
        val noisy = object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) = on(Interruption.HeadphonesRemoved)
        }
        val filter = IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY)
        if (Build.VERSION.SDK_INT >= 33) context.registerReceiver(noisy, filter, Context.RECEIVER_NOT_EXPORTED)
        else context.registerReceiver(noisy, filter)
        // A headset's microphone can leave without the "becoming noisy" notice, which is about what is playing.
        val devices = object : AudioDeviceCallback() {
            override fun onAudioDevicesRemoved(removed: Array<out AudioDeviceInfo>) {
                if (removed.any { it.isSource && it.type in HEADSETS }) on(Interruption.HeadphonesRemoved)
            }
        }
        audio.registerAudioDeviceCallback(devices, main)
        var watching = true
        return {
            if (watching) {
                watching = false
                context.unregisterReceiver(noisy)
                audio.unregisterAudioDeviceCallback(devices)
                audio.abandonAudioFocusRequest(focus)
            }
        }
    }

    private companion object {
        val HEADSETS = setOf(
            AudioDeviceInfo.TYPE_WIRED_HEADSET, AudioDeviceInfo.TYPE_BLUETOOTH_SCO, AudioDeviceInfo.TYPE_USB_HEADSET,
            AudioDeviceInfo.TYPE_BLE_HEADSET)
    }
}

/** A short sound that says what happened to a Margin, for a listener who isn't looking. */
fun interface Cues {
    suspend fun play(name: String)
}

/** The iPhone's cues, made by the same code. */
class PhoneCues(private val context: Context) : Cues {
    @Serializable private data class Name(val name: String)
    @Serializable private data class Sound(val wav: String, val repeats: Boolean)

    override suspend fun play(name: String) {
        runCatching {
            val sound: Sound = SwiftCore.call("margins.cue", Name(name))
            val file = File(context.cacheDir, "cue-$name.wav")
            if (!file.exists()) file.writeBytes(Base64.getDecoder().decode(sound.wav))
            MediaPlayer().apply {
                setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_ASSISTANCE_SONIFICATION).build())
                setDataSource(file.path)
                setOnCompletionListener { it.release() }
                prepare()
                setVolume(0.5f, 0.5f)
                start()
            }
        }
    }
}

fun appIsOnScreen(): Boolean {
    val process = ActivityManager.RunningAppProcessInfo()
    ActivityManager.getMyMemoryState(process)
    return process.importance <= ActivityManager.RunningAppProcessInfo.IMPORTANCE_VISIBLE
}

fun thermalIsSerious(context: Context): Boolean =
    Build.VERSION.SDK_INT >= 29 &&
        context.getSystemService(PowerManager::class.java).currentThermalStatus >= PowerManager.THERMAL_STATUS_SEVERE
