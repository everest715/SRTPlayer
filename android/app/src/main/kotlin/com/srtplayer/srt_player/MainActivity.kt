package com.srtplayer.srt_player

import android.app.Activity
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
    private val pickFolder = 3481
    private var pending: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "srt_player/training")
            .setMethodCallHandler { call, result ->
                if (call.method == "awake") {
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
            OpenableColumns.DISPLAY_NAME, OpenableColumns.MIME_TYPE)
        val cursor = contentResolver.query(children, fields, null, null, null)
            ?: error("无法读取目录")
        cursor.use {
            while (it.moveToNext()) {
                val filename = it.getString(1) ?: continue
                if (it.getString(2) == DocumentsContract.Document.MIME_TYPE_DIR) continue
                if (filename != File(filename).name ||
                    !(filename.endsWith(".mp3", true) || filename.endsWith(".srt", true))) continue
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
