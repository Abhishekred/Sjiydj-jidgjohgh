package com.spyou.watch_app.cloudstream

import android.content.Context
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import androidx.fragment.app.DialogFragment
import androidx.fragment.app.Fragment
import androidx.fragment.app.FragmentManager
import dalvik.system.PathClassLoader

/**
 * Suppress unsolicited donation/support modals from installed CloudStream
 * extensions. Only extension-owned DialogFragments and unambiguous fundraising
 * class names match; settings, login, permission and security dialogs remain.
 * App-owned prompts and repository links are unaffected.
 */
internal object ExtensionDonationDialogs : FragmentManager.FragmentLifecycleCallbacks() {
    private val knownDialogs = setOf(
        "com.phisher98.donation.DonationDialogFragment",
        "com.phisher98.donation.DonationBottomSheet",
        "com.cncverse.donation.DonationDialogFragment",
    )
    private val fundraising = listOf(
        "donation", "donate", "fundraising", "fundraiser", "sponsorship",
        "sponsor", "supportus", "supportrepo", "reposupport",
        "supportextension", "extensionsupport",
    )
    private val legitimate = listOf(
        "settings", "confirmation", "confirm", "permission", "security",
        "captcha", "cloudflare", "login", "auth", "error", "verify",
        "verification", "challenge",
    )

    fun isBlockedDialogClassName(name: String): Boolean {
        if (name in knownDialogs) return true
        val shortName = name.substringAfterLast('.').lowercase()
        if (legitimate.any { shortName.contains(it) }) return false
        if (!shortName.contains("dialog") && !shortName.contains("bottomsheet")) return false
        if (fundraising.any { shortName.contains(it) }) return true
        // A generic SupportDialog or NoticeDialog is ambiguous unless its
        // package is explicitly about donations/fundraising.
        val namespace = name.substringBeforeLast('.', "").lowercase().split('.')
        return namespace.any {
            it in setOf("donation", "donations", "donate", "fundraising", "fundraiser", "sponsorship")
        }
    }

    private fun shouldBlock(fragment: Fragment): Boolean {
        if (fragment !is DialogFragment) return false
        val loader = fragment.javaClass.classLoader
        // PluginHost creates a separate PathClassLoader per installed .cs3.
        // Never affect application or framework classes.
        if (loader !is PathClassLoader || loader === ExtensionDonationDialogs::class.java.classLoader) return false
        return isBlockedDialogClassName(fragment.javaClass.name)
    }

    fun install(manager: FragmentManager) {
        manager.registerFragmentLifecycleCallbacks(this, true)
    }

    override fun onFragmentPreAttached(fm: FragmentManager, f: Fragment, context: Context) {
        if (f is DialogFragment && shouldBlock(f)) f.showsDialog = false
    }

    override fun onFragmentCreated(fm: FragmentManager, f: Fragment, savedInstanceState: Bundle?) {
        if (f !is DialogFragment || !shouldBlock(f)) return
        // DialogFragment may reset showsDialog in onCreate, before its window.
        f.showsDialog = false
        Handler(Looper.getMainLooper()).post {
            if (f.isAdded && !fm.isDestroyed) f.dismissAllowingStateLoss()
        }
    }
}
