package com.prettylisavpn.android

import com.google.gson.Gson
import com.prettylisavpn.android.data.Device
import com.prettylisavpn.android.data.report
import com.prettylisavpn.android.vpn.TrafficList
import com.prettylisavpn.android.vpn.TrafficSelection
import org.junit.Assert.*
import org.junit.Test

class RemoteTest {
    @Test fun onlyAnotherActiveTVCanBeManaged() {
        val tv = Device("1", "Android TV", false, "", null, platform = "ANDROID_TV")
        assertTrue(tv.manageableTV)
        assertFalse(tv.copy(current = true).manageableTV)
        assertFalse(tv.copy(active = false).manageableTV)
        assertFalse(tv.copy(pending = true).manageableTV)
        assertFalse(tv.copy(platform = "ANDROID").manageableTV)
        assertFalse(tv.copy(platform = null).manageableTV)
    }

    @Test fun onlyCatalogIdsAreShared() {
        val local = TrafficSelection(include = TrafficList(masks = listOf("private.example")))
        val report = local.report(listOf("wireguard"))
        assertFalse(Gson().toJson(report).contains("private.example"))
        assertEquals(local.include, report.resolve(local, emptyList()).include)
        assertTrue(runCatching { report.copy(include = listOf("missing")).resolve(local, emptyList()) }.isFailure)
    }
}
