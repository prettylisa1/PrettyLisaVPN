package com.prettylisavpn.android.data

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class BillingPortalTest {
    @Test fun portalCannotRedirectToAnotherHostOrPutTokenInQuery() {
        val url = "${com.prettylisavpn.android.BuildConfig.WEBSITE_BASE_URL}/account/#handoff=" + "a".repeat(43)
        assertTrue(validBillingPortal(url))
        for (value in listOf(url.replace(java.net.URI(url).host, java.net.URI(url).host + ".evil.test"), url.replace("#", "?"), url + "&redirect=evil", "javascript:alert(1)")) {
            assertFalse(validBillingPortal(value))
        }
    }
}
