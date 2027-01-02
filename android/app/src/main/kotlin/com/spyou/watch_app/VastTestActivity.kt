package com.spyou.watch_app

import android.app.Activity
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.net.Uri
import android.graphics.Color
import android.view.WindowManager
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.ima.ImaAdsLoader
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.ui.PlayerView
import com.google.ads.interactivemedia.v3.api.AdEvent
import com.google.android.ump.UserMessagingPlatform

/**
 * User-initiated original guide only. IMA and Media3 own the same media item
 * and pre-roll timeline, so the actual content is prepared with the ad and
 * cannot play underneath it. No third-party stream or provider data is sent.
 */
@UnstableApi
class VastTestActivity : Activity() {
    private val handler = Handler(Looper.getMainLooper())
    private var player: ExoPlayer? = null
    private var loader: ImaAdsLoader? = null
    private var view: PlayerView? = null
    private var adPending = false
    private var fallbackPosted = false
    private var resumed = false
    private var resumePlayback = true
    private var closed = false
    private val startupTimeout = Runnable { if (adPending) fallbackToContent() }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        val playerView = PlayerView(this).apply {
            setBackgroundColor(Color.BLACK)
            useController = true
            setControllerHideDuringAds(true)
        }
        view = playerView
        setContentView(playerView)
        // No new ad on activity recreation, and no live request without consent.
        val allowAds = savedInstanceState == null &&
            intent.getBooleanExtra(EXTRA_ALLOW_ADS, false) &&
            UserMessagingPlatform.getConsentInformation(this).canRequestAds()
        startPlayer(allowAds)
    }

    private fun startPlayer(withAds: Boolean) {
        if (closed || isFinishing || isDestroyed) return
        disposePlayer()
        adPending = withAds
        val adView = view ?: return
        val itemBuilder = MediaItem.Builder().setUri(CONTENT_URL)
        try {
            val exoBuilder = ExoPlayer.Builder(this)
            if (withAds) {
                itemBuilder.setAdsConfiguration(
                    MediaItem.AdsConfiguration.Builder(Uri.parse(LIVE_TAG)).build()
                )
                val adsLoader = ImaAdsLoader.Builder(this)
                    .setAdEventListener { event ->
                        when (event.type) {
                            AdEvent.AdEventType.STARTED ->
                                handler.removeCallbacks(startupTimeout)
                            AdEvent.AdEventType.ALL_ADS_COMPLETED,
                            AdEvent.AdEventType.CONTENT_RESUME_REQUESTED -> {
                                adPending = false
                                handler.removeCallbacks(startupTimeout)
                            }
                            else -> Unit
                        }
                    }
                    .setAdErrorListener { fallbackToContent() }
                    .build()
                loader = adsLoader
                exoBuilder.setMediaSourceFactory(
                    DefaultMediaSourceFactory(this)
                        .setLocalAdInsertionComponents({ adsLoader }, adView)
                )
            }
            val exo = exoBuilder.build()
            player = exo
            loader?.setPlayer(exo)
            adView.player = exo
            exo.addListener(object : Player.Listener {
                override fun onIsPlayingChanged(isPlaying: Boolean) {
                    if (isPlaying && !exo.isPlayingAd) {
                        adPending = false
                        handler.removeCallbacks(startupTimeout)
                    }
                }
                override fun onPlayerError(error: PlaybackException) {
                    if (withAds && adPending) fallbackToContent()
                    else android.widget.Toast.makeText(
                        this@VastTestActivity, "Could not load this video. Please try again.",
                        android.widget.Toast.LENGTH_SHORT
                    ).show()
                }
            })
            exo.setMediaItem(itemBuilder.build())
            // The actual original video and its ad timeline prepare together.
            // The IMA integration gates content playback until the pre-roll
            // finishes/skips or reports no ad. User may always press Back.
            if (withAds) handler.postDelayed(startupTimeout, 12_000)
            exo.prepare()
            exo.playWhenReady = resumed && resumePlayback
        } catch (_: Exception) {
            if (withAds) fallbackToContent()
            else android.widget.Toast.makeText(
                this, "Could not load this video. Please try again.",
                android.widget.Toast.LENGTH_SHORT
            ).show()
        }
    }

    private fun fallbackToContent() {
        if (!adPending || fallbackPosted || closed || isFinishing) return
        fallbackPosted = true
        handler.removeCallbacks(startupTimeout)
        // Outside Media3 callbacks: release the ad path, then open the exact
        // same owned source with no ad. Never replay a failed ad request.
        handler.post {
            if (!closed && !isFinishing && !isDestroyed && adPending) {
                startPlayer(false)
            }
        }
    }

    private fun disposePlayer() {
        handler.removeCallbacks(startupTimeout)
        view?.player = null
        loader?.setPlayer(null)
        player?.release()
        loader?.release()
        player = null
        loader = null
    }

    override fun onResume() {
        super.onResume()
        resumed = true
        if (!closed && resumePlayback) player?.play()
    }

    override fun onPause() {
        resumed = false
        resumePlayback = player?.playWhenReady ?: resumePlayback
        player?.pause()
        super.onPause()
    }

    @Deprecated("System Back closes the guide and cancels playback")
    override fun onBackPressed() {
        closed = true
        player?.pause()
        setResult(RESULT_OK)
        finish()
    }

    override fun onDestroy() {
        closed = true
        handler.removeCallbacksAndMessages(null)
        disposePlayer()
        view = null
        super.onDestroy()
    }

    companion object {
        internal const val EXTRA_ALLOW_ADS = "animeplexOriginalGuideAllowAds"
        internal const val CONTENT_URL =
            "https://abhishek.dpdns.org/assets/discover-animeplex.mp4"
        // Only the actual guide this description page describes is monetized.
        // Non-personalized requests in addition to the UMP consent gate;
        // IMA supplies per-request correlator and the app/device signals.
        internal const val LIVE_TAG =
            "https://pubads.g.doubleclick.net/gampad/ads?iu=/23422646990/animeplex_preroll" +
            "&description_url=https%3A%2F%2Fabhishek.dpdns.org%2Fvideos%2Fdiscover-animeplex%2F" +
            "&npa=1&sz=640x360&max_ad_duration=15000&gdfp_req=1&unviewed_position_start=1" +
            "&output=vast&env=vp&impl=s&correlator=&vad_type=linear&plcmt=1&vpa=click"
    }
}
