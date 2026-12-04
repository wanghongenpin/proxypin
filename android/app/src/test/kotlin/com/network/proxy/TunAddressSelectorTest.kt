package com.network.proxy

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class TunAddressSelectorTest {
    private val legacyAddress = address("10.0.0.2")

    @Test
    fun `empty snapshot keeps legacy address`() {
        assertEquals(legacyAddress, TunAddressSelector.select(PhysicalIpv4Snapshot()))
    }

    @Test
    fun `issue 1025 physical subnet avoids original ten network`() {
        val snapshot = PhysicalIpv4Snapshot(
            linkPrefixes = prefixes("10.0.0.32" to 24),
            exactAddresses = addresses("10.0.0.32", "10.0.0.2"),
        )

        val selected = TunAddressSelector.select(snapshot)

        assertEquals(address("100.64.0.2"), selected)
        assertFalse(prefix(24, "10.0.0.32").contains(selected!!))
    }

    @Test
    fun `gateway or DNS exact match is rejected without excluding whole subnet`() {
        val snapshot = PhysicalIpv4Snapshot(exactAddresses = addresses("10.0.0.2"))

        assertEquals(address("10.0.0.3"), TunAddressSelector.select(snapshot))
    }

    @Test
    fun `candidate in non-default route is rejected`() {
        val snapshot = PhysicalIpv4Snapshot(
            routes = prefixes("10.0.0.0" to 24, "100.64.0.0" to 10),
        )

        assertEquals(address("198.18.0.2"), TunAddressSelector.select(snapshot))
    }

    @Test
    fun `default route destination does not reject every candidate`() {
        val snapshot = PhysicalIpv4Snapshot(routes = prefixes("0.0.0.0" to 0))

        assertEquals(legacyAddress, TunAddressSelector.select(snapshot))
    }

    @Test
    fun `default route gateway remains an exact conflict`() {
        val snapshot = PhysicalIpv4Snapshot(
            routes = prefixes("0.0.0.0" to 0),
            exactAddresses = addresses("10.0.0.2", "10.0.0.3"),
        )

        assertEquals(address("100.64.0.2"), TunAddressSelector.select(snapshot))
    }

    @Test
    fun `safe current address is retained even outside candidate list`() {
        val current = address("172.20.10.9")

        assertEquals(current, TunAddressSelector.select(PhysicalIpv4Snapshot(), current))
    }

    @Test
    fun `conflicting current address is replaced`() {
        val snapshot = PhysicalIpv4Snapshot(exactAddresses = addresses("10.0.0.2"))

        assertEquals(address("10.0.0.3"), TunAddressSelector.select(snapshot, legacyAddress))
    }

    @Test
    fun `selection is stable across multiple networks and duplicate entries`() {
        val snapshot = PhysicalIpv4Snapshot(
            linkPrefixes = prefixes("192.168.1.20" to 24, "192.168.1.20" to 24),
            routes = prefixes("10.0.0.0" to 8, "10.0.0.0" to 8),
            exactAddresses = addresses("100.64.0.2", "100.64.0.2"),
        )

        assertEquals(address("100.64.0.3"), TunAddressSelector.select(snapshot))
        assertEquals(TunAddressSelector.select(snapshot), TunAddressSelector.select(snapshot))
    }

    @Test
    fun `returns null when non-default routes cover all IPv4 addresses`() {
        val snapshot = PhysicalIpv4Snapshot(
            routes = prefixes("0.0.0.0" to 1, "128.0.0.0" to 1),
        )

        assertNull(TunAddressSelector.select(snapshot))
    }

    @Test
    fun `IPv4 parser is strict and never requires hostname lookup`() {
        assertEquals(0L, TunAddressSelector.parseIpv4("0.0.0.0"))
        assertEquals(0xffff_ffffL, TunAddressSelector.parseIpv4("255.255.255.255"))
        assertNull(TunAddressSelector.parseIpv4("256.0.0.1"))
        assertNull(TunAddressSelector.parseIpv4("10.0.0"))
        assertNull(TunAddressSelector.parseIpv4("10.0.0.1.2"))
        assertNull(TunAddressSelector.parseIpv4("10.0.0.-1"))
        assertNull(TunAddressSelector.parseIpv4("10.0.0.+1"))
        assertNull(TunAddressSelector.parseIpv4(" 10.0.0.1"))
        assertNull(TunAddressSelector.parseIpv4("localhost"))
        assertNull(TunAddressSelector.parseIpv4("2001:db8::1"))
    }

    @Test
    fun `prefix boundaries handle zero and thirty two bit shifts`() {
        assertTrue(prefix(0, "203.0.113.7").contains(address("10.0.0.2")))
        assertTrue(prefix(1, "0.0.0.0").contains(address("127.255.255.255")))
        assertFalse(prefix(1, "0.0.0.0").contains(address("128.0.0.0")))
        assertTrue(prefix(31, "192.0.2.0").contains(address("192.0.2.1")))
        assertFalse(prefix(31, "192.0.2.0").contains(address("192.0.2.2")))
        assertTrue(prefix(32, "192.0.2.1").contains(address("192.0.2.1")))
        assertFalse(prefix(32, "192.0.2.1").contains(address("192.0.2.2")))
    }

    @Test
    fun `invalid prefix and address values cannot match`() {
        assertNull(Ipv4Prefix.create(legacyAddress, -1))
        assertNull(Ipv4Prefix.create(legacyAddress, 33))
        assertNull(Ipv4Prefix.create(0x1_0000_0000L, 24))
        assertFalse(Ipv4Prefix(legacyAddress, 33).contains(legacyAddress))
        assertFalse(Ipv4Prefix(legacyAddress, 24).contains(-1))
    }

    private fun address(value: String): Long = TunAddressSelector.parseIpv4(value)!!

    private fun addresses(vararg values: String): Set<Long> = values.mapTo(linkedSetOf(), ::address)

    private fun prefix(length: Int, value: String): Ipv4Prefix = Ipv4Prefix.create(address(value), length)!!

    private fun prefixes(vararg values: Pair<String, Int>): Set<Ipv4Prefix> =
        values.mapTo(linkedSetOf()) { prefix(it.second, it.first) }
}
