package com.prettylisavpn.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class MarketingTest {
    @Test fun claimIsBoundToTestPathAndCanonicalId() {
        val code = "a4fec675-2bc5-4c9f-b15a-299b456ea342"
        val url = "https://test.prettylisavpn.com/open-android/?claim=$code"
        assertEquals(code, Marketing.claim(url))
        assertNull(Marketing.claim(url.replace("test.", "")))
        assertNull(Marketing.claim(url + "&extra"))
        assertNull(Marketing.claim(url.replace("https:", "http:")))
        assertNull(Marketing.claim(null))
        assertEquals(code, Marketing.claim(url.replace("test.", ""), true))
        assertNull(Marketing.claim(url, true))
        assertEquals(code, Marketing.copiedClaim("plv-install:$code"))
        assertNull(Marketing.copiedClaim(code))
        assertNull(Marketing.copiedClaim("plv-install:$code?secret"))
        assertNull(Marketing.copiedClaim("plv-install:" + "x".repeat(36)))
    }
}
