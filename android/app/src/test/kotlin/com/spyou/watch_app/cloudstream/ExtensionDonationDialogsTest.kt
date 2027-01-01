package com.spyou.watch_app.cloudstream

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ExtensionDonationDialogsTest {
    private fun blocked(name: String) = ExtensionDonationDialogs.isBlockedDialogClassName(name)

    @Test fun blocksKnownAndOtherUnambiguousFundingPrompts() {
        assertTrue(blocked("com.phisher98.donation.DonationDialogFragment"))
        assertTrue(blocked("com.phisher98.donation.DonationBottomSheet"))
        assertTrue(blocked("com.cncverse.donation.DonationDialogFragment"))
        assertTrue(blocked("com.other.repo.DonationDialogFragment"))
        assertTrue(blocked("org.example.SupportRepoBottomSheet"))
        assertTrue(blocked("org.example.fundraising.NoticeDialog"))
        assertTrue(blocked("org.example.SponsorshipDialog"))
    }

    @Test fun retainsNormalAndExplicitActionDialogs() {
        assertFalse(blocked("com.phisher98.settings.PluginSettingsDialog"))
        assertFalse(blocked("com.cncverse.cloudflare.CloudflareDialogFragment"))
        assertFalse(blocked("org.example.support.SupportDialog"))
        assertFalse(blocked("org.example.repo.RepoWarningDialog"))
        assertFalse(blocked("org.example.donation.DonationSettingsDialog"))
        assertFalse(blocked("org.example.donation.DonationErrorDialog"))
        assertFalse(blocked("org.example.donation.DonationConfirmationDialog"))
        assertFalse(blocked("org.example.repo.SupportPermissionDialog"))
        assertFalse(blocked("org.example.donation.BannerView"))
    }
}
