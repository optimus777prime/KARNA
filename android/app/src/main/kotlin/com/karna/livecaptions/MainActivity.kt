package com.karna.livecaptions

import android.content.Context
import android.content.Intent
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val audioChannelName = "com.karna.livecaptions/audio"
    private val textChannelName = "com.karna.livecaptions/text"
    private var didSwitchToCommunicationMode = false

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            audioChannelName,
        ).setMethodCallHandler { call, result ->
            val audioManager = getSystemService(Context.AUDIO_SERVICE) as AudioManager
            when (call.method) {
                "setSpeakerphone" -> {
                    val enable = call.argument<Boolean>("enable")
                    if (enable == null) {
                        result.error(
                            "INVALID_ARGUMENT",
                            "Expected non-null boolean argument 'enable'.",
                            null,
                        )
                        return@setMethodCallHandler
                    }
                    try {
                        val success = applySpeakerphoneState(audioManager, enable)
                        result.success(success)
                    } catch (e: SecurityException) {
                        result.error("AUDIO_PERMISSION_DENIED", e.message, null)
                    } catch (e: Exception) {
                        result.error("AUDIO_ERROR", e.message, null)
                    }
                }

                "isSpeakerphoneOn" -> {
                    try {
                        result.success(readSpeakerphoneState(audioManager))
                    } catch (e: Exception) {
                        result.error("AUDIO_ERROR", e.message, null)
                    }
                }

                else -> result.notImplemented()
            }
        }

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            textChannelName,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "shareText" -> {
                    val text = call.argument<String>("text")
                    val subject = call.argument<String>("subject")
                    if (text.isNullOrBlank()) {
                        result.error(
                            "INVALID_ARGUMENT",
                            "Expected non-empty string argument 'text'.",
                            null,
                        )
                        return@setMethodCallHandler
                    }
                    try {
                        val sendIntent = Intent(Intent.ACTION_SEND).apply {
                            type = "text/plain"
                            putExtra(Intent.EXTRA_TEXT, text)
                            if (!subject.isNullOrBlank()) {
                                putExtra(Intent.EXTRA_SUBJECT, subject)
                            }
                        }
                        val chooser = Intent.createChooser(sendIntent, subject ?: "Share")
                        startActivity(chooser)
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("SHARE_ERROR", e.message, null)
                    }
                }

                else -> result.notImplemented()
            }
        }
    }

    private fun applySpeakerphoneState(audioManager: AudioManager, enable: Boolean): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            return if (enable) {
                val speakerDevice = audioManager.availableCommunicationDevices.firstOrNull {
                    it.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER
                }
                if (speakerDevice != null) {
                    audioManager.setCommunicationDevice(speakerDevice)
                } else {
                    setLegacySpeakerphone(audioManager, true)
                }
            } else {
                audioManager.clearCommunicationDevice()
                setLegacySpeakerphone(audioManager, false)
                true
            }
        }

        return setLegacySpeakerphone(audioManager, enable)
    }

    @Suppress("DEPRECATION")
    private fun setLegacySpeakerphone(audioManager: AudioManager, enable: Boolean): Boolean {
        if (enable && audioManager.mode == AudioManager.MODE_NORMAL) {
            audioManager.mode = AudioManager.MODE_IN_COMMUNICATION
            didSwitchToCommunicationMode = true
        }
        audioManager.isSpeakerphoneOn = enable
        if (!enable && didSwitchToCommunicationMode) {
            audioManager.mode = AudioManager.MODE_NORMAL
            didSwitchToCommunicationMode = false
        }
        return audioManager.isSpeakerphoneOn
    }

    @Suppress("DEPRECATION")
    private fun readSpeakerphoneState(audioManager: AudioManager): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            val activeType = audioManager.communicationDevice?.type
            if (activeType == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER) {
                return true
            }
        }
        return audioManager.isSpeakerphoneOn
    }

    override fun onDestroy() {
        val audioManager = getSystemService(Context.AUDIO_SERVICE) as AudioManager
        if (didSwitchToCommunicationMode) {
            try {
                audioManager.mode = AudioManager.MODE_NORMAL
            } catch (_: Exception) {
                // Ignore teardown errors when system audio state has already changed.
            } finally {
                didSwitchToCommunicationMode = false
            }
        }
        super.onDestroy()
    }
}
