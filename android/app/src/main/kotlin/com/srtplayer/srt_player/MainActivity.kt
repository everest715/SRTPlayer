package com.srtplayer.srt_player

import android.app.Activity
import android.media.MediaRecorder
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.content.Intent
import android.net.Uri
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.UUID

class MainActivity : FlutterActivity() {
    private var session: MediaSession? = null

    private fun setTransport(channel: MethodChannel, running: Boolean?) {
        if (running == null) {
            session?.release()
            session = null
            return
        }
        val active = session ?: MediaSession(this, "Shadowing").also {
            session = it
            it.setCallback(object : MediaSession.Callback() {
                override fun onPlay() = channel.invokeMethod("play", null)
                override fun onPause() = channel.invokeMethod("pause", null)
                override fun onSkipToNext() = channel.invokeMethod("next", null)
                override fun onSkipToPrevious() = channel.invokeMethod("previous", null)
            })
            it.isActive = true
        }
        active.setPlaybackState(PlaybackState.Builder()
            .setActions(PlaybackState.ACTION_PLAY or PlaybackState.ACTION_PAUSE or
                PlaybackState.ACTION_PLAY_PAUSE or PlaybackState.ACTION_SKIP_TO_NEXT or
                PlaybackState.ACTION_SKIP_TO_PREVIOUS)
            .setState(if (running) PlaybackState.STATE_PLAYING else PlaybackState.STATE_PAUSED,
                PlaybackState.PLAYBACK_POSITION_UNKNOWN, if (running) 1f else 0f)
            .build())
    }

    private var recorder: MediaRecorder? = null

    @Suppress("DEPRECATION")
    private fun record(): String {
        check(recorder == null)
        val file = File.createTempFile("shadow-", ".m4a", cacheDir)
        val mic = MediaRecorder()
        try {
            mic.setAudioSource(MediaRecorder.AudioSource.MIC)
            mic.setOutputFormat(MediaRecorder.OutputFormat.MPEG_4)
            mic.setAudioEncoder(MediaRecorder.AudioEncoder.AAC)
            mic.setAudioSamplingRate(44100)
            mic.setOutputFile(file.path)
            mic.prepare()
            mic.start()
            recorder = mic
            return file.path
        } catch (error: Exception) {
            mic.release()
            file.delete()
            throw error
        }
    }

    private fun stopMic() {
        val mic = recorder ?: return
        recorder = null
        try { mic.stop() } finally { mic.release() }
    }

    override fun onPause() {
        runCatching { stopMic() }
        super.onPause()
    }

    override fun onDestroy() {
        session?.release()
        session = null
        super.onDestroy()
    }

    private val pickFolder = 3481
    private var pending: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val training = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "srt_player/training")
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "srt_player/voice")
            .setMethodCallHandler { call, result ->
                try {
                    when (call.method) {
                        "start" -> result.success(record())
                        "stop" -> { stopMic(); result.success(null) }
                        "level" -> result.success((recorder?.maxAmplitude ?: 0) / 32768.0)
                        else -> result.notImplemented()
                    }
                } catch (e: Exception) {
                    result.error("microphone", e.message, null)
                }
            }
        training.setMethodCallHandler { call, result ->
                if (call.method == "media") {
                    setTransport(training, call.arguments as? Boolean)
                    result.success(null)
                } else if (call.method == "awake") {
                    window.decorView.keepScreenOn = call.arguments == true
                    result.success(null)
                } else result.notImplemented()
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "srt_player/folders")
            .setMethodCallHandler { call, result ->
                when {
                    call.method != "pick" -> result.notImplemented()
                    pending != null -> result.error("busy", "正在选择目录", null)
                    else -> {
                        pending = result
                        try {
                            startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT_TREE), pickFolder)
                        } catch (e: Exception) {
                            pending = null
                            result.error("picker", e.message, null)
                        }
                    }
                }
            }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode != pickFolder) {
            super.onActivityResult(requestCode, resultCode, data)
            return
        }
        val result = pending ?: return
        pending = null
        val tree = data?.data
        if (resultCode != Activity.RESULT_OK || tree == null) {
            result.success(null)
            return
        }
        Thread {
            val stage = File(cacheDir, "srt-" + UUID.randomUUID())
            try {
                check(stage.mkdir())
                val name = copyFolder(tree, stage)
                runOnUiThread { result.success(mapOf("name" to name, "path" to stage.path)) }
            } catch (e: Exception) {
                stage.deleteRecursively()
                runOnUiThread { result.error("folder", e.message, null) }
            }
        }.start()
    }

    private fun copyFolder(tree: Uri, stage: File): String {
        val id = DocumentsContract.getTreeDocumentId(tree)
        val root = DocumentsContract.buildDocumentUriUsingTree(tree, id)
        val name = contentResolver.query(root, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
            ?.use { if (it.moveToFirst()) it.getString(0) else null } ?: "导入"
        val children = DocumentsContract.buildChildDocumentsUriUsingTree(tree, id)
        val fields = arrayOf(DocumentsContract.Document.COLUMN_DOCUMENT_ID,
            OpenableColumns.DISPLAY_NAME, DocumentsContract.Document.COLUMN_MIME_TYPE)
        val cursor = contentResolver.query(children, fields, null, null, null)
            ?: error("无法读取目录")
        cursor.use {
            while (it.moveToNext()) {
                val filename = it.getString(1) ?: continue
                if (it.getString(2) == DocumentsContract.Document.MIME_TYPE_DIR) continue
                if (filename != File(filename).name ||
                    !(filename.endsWith(".mp3", true) || filename.endsWith(".srt", true) || filename.endsWith(".words.json", true))) continue
                val source = DocumentsContract.buildDocumentUriUsingTree(tree, it.getString(0))
                val dest = File(stage, filename)
                check(dest.createNewFile()) { "重名文件 $filename" }
                checkNotNull(contentResolver.openInputStream(source)).use { input ->
                    dest.outputStream().use { output -> input.copyTo(output) }
                }
            }
        }
        return name
    }
}
