package dev.isomer.runtime

// Isomer's AVFoundation on Android: the swift_ffi interface
// IsomerAudioInputHost declares (`AudioInputHost`, generated into
// SwiftUIBridge), over AudioRecord, handed to Swift through
// `installIsomerAudioInputHost` before the runtime starts
// (IsomerRuntime.prepare).
//
// - The microphone records mono Float32 at 16 kHz where the device allows
//   it (what speech wants), else at 48 or 44.1 kHz, on a thread of its own;
//   each chunk goes back to Swift as little-endian bytes.
// - The permission is the app manifest's RECORD_AUDIO
//   (isomer_android_app's `microphone`); without it the microphone is
//   restricted and the log says what to add. The request goes through the
//   hosting activity's activity-result registry, as CoreLocation's does.
// - AVAudioSession's active state is Android's transient audio focus:
//   others duck where the session asks them to, else pause.
// - Called from any thread: AVAudioEngine is used from an app's own actor.

import android.Manifest
import android.app.Activity
import android.app.Application
import android.content.Context
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.MediaRecorder
import android.os.Build
import android.os.Handler
import android.os.Looper
import androidx.activity.ComponentActivity
import androidx.activity.result.ActivityResultLauncher
import androidx.activity.result.contract.ActivityResultContracts
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.coroutines.Continuation
import kotlin.coroutines.resume
import kotlin.coroutines.suspendCoroutine

class AndroidAudioInputHost(context: Context) : AudioInputHost {
    private val context = context.applicationContext
    private val audio = this.context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    private val preferences = this.context.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE)
    private val main = Handler(Looper.getMainLooper())

    // The recording: guarded by `lock`; the thread reads until `recording` ends.
    private val lock = Any()
    private var record: AudioRecord? = null
    private var thread: Thread? = null
    @Volatile private var recording = false

    private var focus: AudioFocusRequest? = null
    private val focusListener = AudioManager.OnAudioFocusChangeListener { }

    // The permission request (main thread only), as AndroidLocationHost's.
    private val waiting = mutableListOf<Continuation<Int>>()
    private var launcher: ActivityResultLauncher<String>? = null
    private var launcherActivity: Activity? = null

    init {
        (context.applicationContext as? Application)?.registerActivityLifecycleCallbacks(ActivityWatch())
    }

    // MARK: The permission

    private val declared by lazy {
        try {
            val info = context.packageManager.getPackageInfo(context.packageName, PackageManager.GET_PERMISSIONS)
            info.requestedPermissions?.contains(Manifest.permission.RECORD_AUDIO) == true
        } catch (e: Exception) {
            false
        }
    }
    private var warnedUndeclared = false

    override fun authorization(): Int {
        if (!declared) {
            if (!warnedUndeclared) {
                warnedUndeclared = true
                android.util.Log.w(
                    "Isomer",
                    "AVFoundation: the app's manifest doesn't declare RECORD_AUDIO, so the microphone is restricted " +
                        "(isomer_android_app's `microphone`, or the app's own manifest)",
                )
            }
            return RESTRICTED
        }
        if (context.checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED) return AUTHORIZED
        return if (preferences.getBoolean(ASKED, false)) DENIED else NOT_DETERMINED
    }

    override suspend fun requestAuthorization(): Int = suspendCoroutine { continuation ->
        main.post {
            val current = authorization()
            val activity = NativeBridge.activity?.get() as? ComponentActivity
            if (current != NOT_DETERMINED || (activity == null && waiting.isEmpty())) {
                if (activity == null && current == NOT_DETERMINED) {
                    android.util.Log.w("Isomer", "AVFoundation: no ComponentActivity hosts the app, so the permission can't be asked for")
                }
                continuation.resume(current)
                return@post
            }
            waiting.add(continuation)
            if (waiting.size > 1 || activity == null) return@post
            register(activity).launch(Manifest.permission.RECORD_AUDIO)
        }
    }

    /** The request's launcher in `activity`, under the one key the registry
     *  keeps across the activity's recreation. */
    private fun register(activity: ComponentActivity): ActivityResultLauncher<String> {
        launcher?.unregister()
        val registered = activity.activityResultRegistry.register(
            PERMISSION_KEY, ActivityResultContracts.RequestPermission(),
        ) { answered() }
        launcher = registered
        launcherActivity = activity
        return registered
    }

    private fun answered() {
        preferences.edit().putBoolean(ASKED, true).apply()
        launcher?.unregister()
        launcher = null
        launcherActivity = null
        val status = authorization()
        val resumed = waiting.toList()
        waiting.clear()
        for (continuation in resumed) continuation.resume(status)
    }

    private inner class ActivityWatch : Application.ActivityLifecycleCallbacks {
        override fun onActivityCreated(activity: Activity, savedInstanceState: android.os.Bundle?) {
            if (waiting.isNotEmpty() && savedInstanceState != null && activity is ComponentActivity) register(activity)
        }
        override fun onActivityDestroyed(activity: Activity) {
            if (activity === launcherActivity) {
                launcher?.unregister()
                launcher = null
                launcherActivity = null
            }
        }
        override fun onActivityStarted(activity: Activity) {}
        override fun onActivityResumed(activity: Activity) {}
        override fun onActivityPaused(activity: Activity) {}
        override fun onActivityStopped(activity: Activity) {}
        override fun onActivitySaveInstanceState(activity: Activity, outState: android.os.Bundle) {}
    }

    // MARK: The microphone

    private val hasMicrophone by lazy { context.packageManager.hasSystemFeature(PackageManager.FEATURE_MICROPHONE) }

    /** The rate it records at: the first of RATES the device takes. */
    private val rate by lazy {
        RATES.firstOrNull { AudioRecord.getMinBufferSize(it, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_FLOAT) > 0 } ?: 0
    }

    override fun inputSampleRate(): Double = if (hasMicrophone) rate.toDouble() else 0.0

    override fun inputChannels(): Int = if (hasMicrophone && rate > 0) 1 else 0

    override fun startInput(frames: Int): Boolean = synchronized(lock) {
        if (recording) return true
        if (!hasMicrophone || rate == 0 || authorization() != AUTHORIZED) return false
        val chunk = frames.coerceIn(64, rate)
        val minimum = AudioRecord.getMinBufferSize(rate, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_FLOAT)
        val made = try {
            AudioRecord(
                MediaRecorder.AudioSource.VOICE_RECOGNITION, rate, AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_FLOAT, maxOf(minimum, chunk * 4 * 2),
            )
        } catch (e: SecurityException) {
            return false
        } catch (e: IllegalArgumentException) {
            return false
        }
        if (made.state != AudioRecord.STATE_INITIALIZED) {
            made.release()
            return false
        }
        try {
            made.startRecording()
        } catch (e: IllegalStateException) {
            made.release()
            return false
        }
        record = made
        recording = true
        thread = Thread({ read(made, chunk) }, "IsomerAudioInput").apply {
            priority = Thread.MAX_PRIORITY
            start()
        }
        true
    }

    /** Reads chunks until stopped, handing each to Swift. */
    private fun read(record: AudioRecord, frames: Int) {
        val samples = FloatArray(frames)
        val bytes = ByteBuffer.allocate(frames * 4).order(ByteOrder.LITTLE_ENDIAN)
        while (recording) {
            val read = record.read(samples, 0, frames, AudioRecord.READ_BLOCKING)
            if (read < 0) break
            if (read == 0 || !recording) continue
            bytes.clear()
            bytes.asFloatBuffer().put(samples, 0, read)
            SwiftUIBridge.isomerAudioInputReceived(samples = bytes.array().copyOf(read * 4))
        }
    }

    override fun stopInput() {
        val stopping: AudioRecord?
        val reader: Thread?
        synchronized(lock) {
            if (!recording) return
            recording = false
            stopping = record
            reader = thread
            record = null
            thread = null
        }
        // stop() ends a blocking read; the thread then finds `recording`
        // false, so no chunk goes to Swift after this returns.
        try { stopping?.stop() } catch (e: IllegalStateException) {}
        reader?.join(1_000)
        stopping?.release()
    }

    // MARK: Audio focus

    override fun requestFocus(duckOthers: Boolean): Boolean {
        val gain = if (duckOthers) AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK else AudioManager.AUDIOFOCUS_GAIN_TRANSIENT
        val result = if (Build.VERSION.SDK_INT >= 26) {
            val request = AudioFocusRequest.Builder(gain)
                .setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_ASSISTANT)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                        .build(),
                )
                .setOnAudioFocusChangeListener(focusListener)
                .build()
            synchronized(lock) { focus = request }
            audio.requestAudioFocus(request)
        } else {
            @Suppress("DEPRECATION")
            audio.requestAudioFocus(focusListener, AudioManager.STREAM_MUSIC, gain)
        }
        return result == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
    }

    override fun abandonFocus() {
        if (Build.VERSION.SDK_INT >= 26) {
            val request = synchronized(lock) { focus.also { focus = null } } ?: return
            audio.abandonAudioFocusRequest(request)
        } else {
            @Suppress("DEPRECATION")
            audio.abandonAudioFocus(focusListener)
        }
    }

    companion object {
        // IsomerAudioAuthorization's (AVAuthorizationStatus).
        const val NOT_DETERMINED = 0
        const val RESTRICTED = 1
        const val DENIED = 2
        const val AUTHORIZED = 3

        private val RATES = listOf(16_000, 48_000, 44_100)
        private const val PREFERENCES = "dev.isomer.audio"
        private const val ASKED = "asked"
        private const val PERMISSION_KEY = "dev.isomer.audio.permission"
        private var installed = false

        /** Installs the host as AVFoundation's microphone; once. */
        @Synchronized
        fun install(context: Context) {
            if (installed) return
            installed = true
            SwiftUIBridge.installIsomerAudioInputHost(host = AndroidAudioInputHost(context))
        }
    }
}
