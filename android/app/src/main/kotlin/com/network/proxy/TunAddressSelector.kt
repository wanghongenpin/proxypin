package com.network.proxy

/**
 * IPv4 网段。地址使用无符号 32 位值的 Long 表示，避免有符号 Int 掩码运算。
 */
internal data class Ipv4Prefix(val address: Long, val prefixLength: Int) {
    fun contains(other: Long): Boolean {
        if (address !in IPV4_RANGE || other !in IPV4_RANGE || prefixLength !in 0..32) return false
        if (prefixLength == 0) return true

        val mask = (IPV4_MASK shl (32 - prefixLength)) and IPV4_MASK
        return address and mask == other and mask
    }

    companion object {
        fun create(address: Long, prefixLength: Int): Ipv4Prefix? {
            if (address !in IPV4_RANGE || prefixLength !in 0..32) return null
            return Ipv4Prefix(address, prefixLength)
        }
    }
}

/** 从非 VPN 网络采集的 IPv4 信息。默认路由不应放入 [routes]。 */
internal data class PhysicalIpv4Snapshot(
    val linkPrefixes: Set<Ipv4Prefix> = emptySet(),
    val routes: Set<Ipv4Prefix> = emptySet(),
    val exactAddresses: Set<Long> = emptySet(),
)

internal object TunAddressSelector {
    private val candidates = listOf(
        "10.0.0.2",
        "10.0.0.3",
        "100.64.0.2",
        "100.64.0.3",
        "198.18.0.2",
        "198.18.0.3",
        "172.31.255.254",
        "192.168.255.254",
    ).map { parseIpv4(it)!! }

    /**
     * 当前地址安全时优先保留，避免普通网络属性回调导致 VPN 反复重建。
     * 返回 null 表示当前快照下没有已知安全的候选地址。
     */
    fun select(snapshot: PhysicalIpv4Snapshot, currentAddress: Long? = null): Long? {
        if (currentAddress != null && isSafe(currentAddress, snapshot)) return currentAddress
        return candidates.firstOrNull { isSafe(it, snapshot) }
    }

    fun parseIpv4(value: String): Long? {
        val parts = value.split('.')
        if (parts.size != 4) return null

        var result = 0L
        for (part in parts) {
            if (part.isEmpty() || part.length > 3 || part.any { it !in '0'..'9' }) return null
            val octet = part.toIntOrNull() ?: return null
            if (octet !in 0..255) return null
            result = (result shl 8) or octet.toLong()
        }
        return result
    }

    fun formatIpv4(address: Long): String {
        require(address in IPV4_RANGE)
        return (0 until 4).joinToString(".") { index ->
            ((address shr (24 - index * 8)) and 0xff).toString()
        }
    }

    private fun isSafe(address: Long, snapshot: PhysicalIpv4Snapshot): Boolean {
        if (address !in IPV4_RANGE || address in snapshot.exactAddresses) return false
        if (snapshot.linkPrefixes.any { it.contains(address) }) return false
        return snapshot.routes.none { it.prefixLength != 0 && it.contains(address) }
    }
}

private const val IPV4_MASK = 0xffff_ffffL
private val IPV4_RANGE = 0L..IPV4_MASK
