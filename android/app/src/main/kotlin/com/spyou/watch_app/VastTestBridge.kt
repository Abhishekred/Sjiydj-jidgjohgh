package com.spyou.watch_app

import android.app.Activity
import android.content.Intent
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/** One foreground test ad at a time; never accepts arbitrary URLs from Dart. */
object VastTestBridge {
    private const val REQUEST = 7005
    private const val CHANNEL = "animeplex/vast_test"
    private var host: Activity? = null
    private var channel: MethodChannel? = null
    private var pending: MethodChannel.Result? = null

    fun register(engine: FlutterEngine, activity: Activity) {
        if (host === activity && channel != null) return
        host = activity
        val ch = MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL)
        channel = ch
        ch.setMethodCallHandler { call, result ->
            when {
                call.method != "show" -> result.notImplemented()
                activity.isFinishing || activity.isDestroyed -> result.success(false)
                pending != null -> result.success(false)
                else -> {
                    pending = result
                    try {
                        activity.startActivityForResult(
                            Intent(activity, VastTestActivity::class.java), REQUEST)
                    } catch (_: Exception) {
                        pending = null
                        result.success(true)
                    }
                }
            }
        }
    }

    fun onActivityResult(requestCode: Int, resultCode: Int): Boolean {
        if (requestCode != REQUEST) return false
        val result = pending
        pending = null
        result?.success(resultCode == Activity.RESULT_OK)
        return true
    }

    fun dispose(activity: Activity) {
        if (host !== activity) return
        pending?.success(false)
        pending = null
        channel?.setMethodCallHandler(null)
        channel = null
        host = null
    }
}
