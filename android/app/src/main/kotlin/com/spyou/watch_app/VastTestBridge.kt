package com.spyou.watch_app

import android.app.Activity
import android.content.Intent
import android.os.Handler
import android.os.Looper
import com.google.android.ump.ConsentInformation
import com.google.android.ump.ConsentRequestParameters
import com.google.android.ump.UserMessagingPlatform
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/** One user-initiated original guide at a time. No arbitrary media or ad URLs. */
object VastTestBridge {
    private const val REQUEST = 7005
    private const val CHANNEL = "animeplex/vast_test"
    private val handler = Handler(Looper.getMainLooper())
    private var host: Activity? = null
    private var channel: MethodChannel? = null
    private var pending: MethodChannel.Result? = null

    // Update the current session's consent information on app launch. Privacy
    // forms are presented on user-initiated entry to the guide, before any ad.
    fun register(engine: FlutterEngine, activity: Activity) {
        if (host === activity && channel != null) return
        host = activity
        val ch = MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL)
        channel = ch
        val info = UserMessagingPlatform.getConsentInformation(activity)
        runCatching {
            info.requestConsentInfoUpdate(
                activity, ConsentRequestParameters.Builder().build(), {}, {}
            )
        }
        ch.setMethodCallHandler { call, result ->
            when (call.method) {
                "privacyRequired" -> result.success(
                    info.privacyOptionsRequirementStatus ==
                        ConsentInformation.PrivacyOptionsRequirementStatus.REQUIRED
                )
                "privacyOptions" -> {
                    if (activity.isFinishing || activity.isDestroyed ||
                        info.privacyOptionsRequirementStatus !=
                        ConsentInformation.PrivacyOptionsRequirementStatus.REQUIRED) {
                        result.success(null)
                    } else {
                        UserMessagingPlatform.showPrivacyOptionsForm(activity) { _ ->
                            result.success(null)
                        }
                    }
                }
                "openGuide" -> {
                    if (call.arguments != null || activity.isFinishing ||
                        activity.isDestroyed || pending != null) {
                        result.success(false)
                    } else {
                        pending = result
                        openWithConsent(activity, info, result)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun openWithConsent(
        activity: Activity,
        info: ConsentInformation,
        result: MethodChannel.Result
    ) {
        var launched = false
        fun launch(allowAds: Boolean) {
            if (launched || pending !== result || host !== activity) return
            launched = true
            if (activity.isFinishing || activity.isDestroyed) {
                pending = null
                result.success(false)
                return
            }
            try {
                activity.startActivityForResult(
                    Intent(activity, VastTestActivity::class.java)
                        .putExtra(VastTestActivity.EXTRA_ALLOW_ADS, allowAds),
                    REQUEST
                )
            } catch (_: Exception) {
                pending = null
                result.success(false)
            }
        }
        // A failed or slow privacy request is not a reason to block the guide.
        // Never time out an actual displayed form; only the network refresh.
        val timeout = Runnable { launch(false) }
        handler.postDelayed(timeout, 8_000)
        try {
            info.requestConsentInfoUpdate(
                activity,
                ConsentRequestParameters.Builder().build(),
                {
                    handler.removeCallbacks(timeout)
                    if (!launched && pending === result && host === activity &&
                        !activity.isFinishing && !activity.isDestroyed) {
                        UserMessagingPlatform.loadAndShowConsentFormIfRequired(activity) { error ->
                            launch(error == null && info.canRequestAds())
                        }
                    }
                },
                { _ ->
                    handler.removeCallbacks(timeout)
                    launch(false)
                }
            )
        } catch (_: Exception) {
            handler.removeCallbacks(timeout)
            launch(false)
        }
    }

    fun onActivityResult(requestCode: Int, resultCode: Int): Boolean {
        if (requestCode != REQUEST) return false
        val result = pending
        pending = null
        // The user could close the opened guide with system Back. That is success.
        result?.success(true)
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
