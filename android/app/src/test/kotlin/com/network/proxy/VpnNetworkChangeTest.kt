package com.network.proxy

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class VpnNetworkChangeTest {
    @Test
    fun `first upstream callback does not reset existing connections`() {
        assertFalse(
            shouldResetConnectionsAfterNetworkChange(
                hadUnderlyingNetwork = false,
                previousNetworkMatches = false
            )
        )
    }

    @Test
    fun `link properties update on the same upstream does not reset connections`() {
        assertFalse(
            shouldResetConnectionsAfterNetworkChange(
                hadUnderlyingNetwork = true,
                previousNetworkMatches = true
            )
        )
    }

    @Test
    fun `different upstream resets connections`() {
        assertTrue(
            shouldResetConnectionsAfterNetworkChange(
                hadUnderlyingNetwork = true,
                previousNetworkMatches = false
            )
        )
    }

    @Test
    fun `break-before-make after onLost resets connections on new upstream`() {
        // onLost 先把 activeNetwork 置空，随后新网络 onAvailable 时 previous 为 null。
        assertTrue(
            shouldResetConnectionsAfterNetworkChange(
                hadUnderlyingNetwork = true,
                previousNetworkMatches = false
            )
        )
    }
}
