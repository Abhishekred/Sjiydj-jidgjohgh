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

/**
 * Standalone test pre-roll, deliberately independent of the real content,
 * its provider URLs, credentials, watch history and selected playback engine.
 * Only Google's published non-revenue sample tag is used.
 */
@UnstableApi
class VastTestActivity : Activity() {
    private val handler = Handler(Looper.getMainLooper())
    private var player: ExoPlayer? = null
    private var loader: ImaAdsLoader? = null
    private var view: PlayerView? = null
    private var finished = false
    private var started = false
    private val startupTimeout = Runnable { complete(true) }
    private val playbackTimeout = Runnable { complete(true) }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        if (savedInstanceState != null) {
            complete(true)
            return
        }
        try {
            val adView = PlayerView(this).apply {
                setBackgroundColor(Color.BLACK)
                useController = false
            }
            view = adView
            setContentView(adView)
            // Google's sample media is used strictly as a test placeholder;
            // the activity ends before content playback becomes visible.
            val item = MediaItem.Builder()
                .setUri("https://storage.googleapis.com/gvabox/media/samples/stock.mp4")
                .setAdsConfiguration(MediaItem.AdsConfiguration.Builder(Uri.parse(TEST_TAG)).build())
                .build()
            val adsLoader = ImaAdsLoader.Builder(this)
                .setAdEventListener { event ->
                    when (event.type) {
                        AdEvent.AdEventType.STARTED -> {
                            if (!started) {
                                started = true
                                handler.removeCallbacks(startupTimeout)
                                handler.postDelayed(playbackTimeout, 60_000)
                            }
                        }
                        AdEvent.AdEventType.ALL_ADS_COMPLETED,
                        AdEvent.AdEventType.CONTENT_RESUME_REQUESTED -> complete(true)
                        else -> Unit
                    }
                }
                .setAdErrorListener { complete(true) }
                .build()
            loader = adsLoader
            val mediaSources = DefaultMediaSourceFactory(this)
                .setLocalAdInsertionComponents({ adsLoader }, adView)
            val exo = ExoPlayer.Builder(this)
                .setMediaSourceFactory(mediaSources)
                .build()
            player = exo
            adsLoader.setPlayer(exo)
            adView.player = exo
            exo.addListener(object : Player.Listener {
                override fun onPlayerError(error: PlaybackException) = complete(true)
                override fun onIsPlayingChanged(isPlaying: Boolean) {
                    if (isPlaying && !exo.isPlayingAd) complete(true)
                }
                override fun onPlaybackStateChanged(state: Int) {
                    if (state == Player.STATE_ENDED) complete(true)
                }
            })
            exo.setMediaItem(item)
            handler.postDelayed(startupTimeout, 10_000)
            exo.prepare()
            exo.playWhenReady = true
        } catch (_: Exception) {
            complete(true)
        }
    }

    /** Posted outside Media3 callbacks so disposal never re-enters the loader. */
    private fun complete(proceed: Boolean) {
        if (finished) return
        finished = true
        handler.removeCallbacks(startupTimeout)
        handler.removeCallbacks(playbackTimeout)
        handler.post {
            player?.pause()
            setResult(if (proceed) RESULT_OK else RESULT_CANCELED)
            finish()
        }
    }

    override fun onResume() {
        super.onResume()
        if (!finished) player?.play()
    }

    override fun onPause() {
        player?.pause()
        super.onPause()
    }

    @Deprecated("Use system Back to cancel this test playback")
    override fun onBackPressed() = complete(false)

    override fun onDestroy() {
        handler.removeCallbacksAndMessages(null)
        view?.player = null
        loader?.setPlayer(null)
        player?.release()
        loader?.release()
        player = null
        loader = null
        view = null
        super.onDestroy()
    }

    companion object {
        // https://developers.google.com/interactive-media-ads/docs/sdks/android/client-side/tags
        internal const val TEST_TAG =
            "https://pubads.g.doubleclick.net/gampad/ads?iu=/21775744923/external/single_preroll_skippable" +
            "&sz=640x480&ciu_szs=300x250%2C728x90&gdfp_req=1&output=vast" +
            "&unviewed_position_start=1&env=vp&correlator="
    }
}
