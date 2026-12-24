package dev.triasbrata.sshbox

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * The `sshbox/speech` channel of lib/src/dictation.dart: Android's recogniser,
 * the on-device one where Dart asks for that. It calls Dart with `level` (0 to
 * 1), `text` (a piece of what was said, and whether it is done) and `failed`.
 * The words are never logged.
 */
class Dictation(private val activity: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "sshbox/speech")
    private val main = Handler(Looper.getMainLooper())

    private var recognizer: SpeechRecognizer? = null
    private var onDevice = true

    /** A start waiting for the microphone to be allowed. */
    private var asking: MethodChannel.Result? = null

    /** A stop waiting for the last words. */
    private var stopped: MethodChannel.Result? = null
    private val giveUp = Runnable { finished() }

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "support" -> result.success(
                    mapOf(
                        "device" to onDeviceAvailable(),
                        "system" to SpeechRecognizer.isRecognitionAvailable(activity),
                    ),
                )
                "start" -> start(call.argument<Boolean>("onDevice") ?: true, result)
                "stop" -> stop(result)
                "cancel" -> {
                    end()
                    result.success(null)
                }
                "openSettings" -> {
                    activity.startActivity(
                        Intent(
                            Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                            Uri.fromParts("package", activity.packageName, null),
                        ),
                    )
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun onDeviceAvailable() =
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
            SpeechRecognizer.isOnDeviceRecognitionAvailable(activity)

    private fun start(device: Boolean, result: MethodChannel.Result) {
        end()
        onDevice = device
        if (activity.checkSelfPermission(Manifest.permission.RECORD_AUDIO) ==
            PackageManager.PERMISSION_GRANTED
        ) {
            listen(result)
        } else {
            asking = result
            activity.requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), PERMISSION)
        }
    }

    /** The activity's answer to [start]'s question. */
    fun permission(requestCode: Int, grants: IntArray) {
        if (requestCode != PERMISSION) return
        val result = asking ?: return
        asking = null
        if (grants.firstOrNull() == PackageManager.PERMISSION_GRANTED) {
            listen(result)
        } else {
            result.error("denied", null, null)
        }
    }

    private fun listen(result: MethodChannel.Result) {
        // Never to the service unless it was chosen.
        val made = when {
            !onDevice -> SpeechRecognizer.createSpeechRecognizer(activity)
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.S && onDeviceAvailable() ->
                SpeechRecognizer.createOnDeviceSpeechRecognizer(activity)
            else -> return result.error(
                "failed",
                "This device cannot recognise speech on its own.",
                null,
            )
        }
        recognizer = made
        made.setRecognitionListener(listener)
        hear()
        result.success(null)
    }

    private fun hear() {
        recognizer?.startListening(
            Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH)
                .putExtra(
                    RecognizerIntent.EXTRA_LANGUAGE_MODEL,
                    RecognizerIntent.LANGUAGE_MODEL_FREE_FORM,
                )
                .putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true),
        )
    }

    private val listener = object : RecognitionListener {
        override fun onRmsChanged(rmsdB: Float) {
            // About -2 is silence and 10 is loud.
            channel.invokeMethod("level", ((rmsdB + 2) / 12.0).coerceIn(0.0, 1.0))
        }

        override fun onPartialResults(results: Bundle?) = heard(results, false)

        override fun onResults(results: Bundle?) {
            heard(results, true)
            // Android stops at a pause: listen on until told to stop.
            if (stopped != null) finished() else main.post { hear() }
        }

        override fun onError(error: Int) {
            when {
                stopped != null -> finished()
                error == SpeechRecognizer.ERROR_NO_MATCH ||
                    error == SpeechRecognizer.ERROR_SPEECH_TIMEOUT -> main.post { hear() }
                else -> channel.invokeMethod("failed", why(error))
            }
        }

        override fun onReadyForSpeech(params: Bundle?) {}
        override fun onBeginningOfSpeech() {}
        override fun onBufferReceived(buffer: ByteArray?) {}
        override fun onEndOfSpeech() {}
        override fun onEvent(eventType: Int, params: Bundle?) {}
    }

    private fun heard(results: Bundle?, done: Boolean) {
        val said = results
            ?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
            ?.firstOrNull() ?: return
        channel.invokeMethod("text", mapOf("text" to said, "done" to done))
    }

    private fun why(error: Int) = when (error) {
        SpeechRecognizer.ERROR_AUDIO -> "The microphone could not be read."
        SpeechRecognizer.ERROR_NETWORK, SpeechRecognizer.ERROR_NETWORK_TIMEOUT ->
            "The speech service could not be reached."
        // ERROR_LANGUAGE_NOT_SUPPORTED and _UNAVAILABLE, Android 12 on.
        12, 13 -> "The speech language is not on this device yet. Add it in system settings."
        else -> "Speech recognition stopped (error $error)."
    }

    private fun stop(result: MethodChannel.Result) {
        val listening = recognizer ?: return result.success(null)
        stopped = result
        listening.stopListening()
        main.postDelayed(giveUp, 5000)
    }

    private fun finished() {
        val result = stopped
        stopped = null
        end()
        result?.success(null)
    }

    /** Lets go of the microphone. */
    fun end() {
        main.removeCallbacksAndMessages(null)
        recognizer?.destroy()
        recognizer = null
        asking?.success(null)
        asking = null
        stopped?.success(null)
        stopped = null
    }

    private companion object {
        const val PERMISSION = 4107
    }
}
