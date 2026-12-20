package com.network.proxy.vpn.util

import android.content.Context
import android.net.ConnectivityManager
import android.os.Build
import android.os.Process
import android.system.OsConstants
import android.util.Log
import androidx.annotation.RequiresApi
import com.network.proxy.ProxyVpnService
import com.network.proxy.plugin.ProcessInfo
import com.network.proxy.plugin.RootCapturePlugin
import com.network.proxy.vpn.Connection
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.BufferedReader
import java.io.InputStreamReader
import java.io.OutputStreamWriter
import java.net.InetAddress
import java.net.InetSocketAddress
import java.nio.ByteOrder
import java.nio.channels.SocketChannel
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit

/**
 * Process & original-destination resolver supporting BOTH VPN mode and Root mode.
 *
 * In Root mode (`iptables -t nat -j REDIRECT`), ProxyVpnService is not running so
 * localPortCache / remoteAddressCache are empty. We use a persistent `su` shell reading
 * `/proc/net/tcp` and `/proc/net/tcp6` (handling IPv4-mapped IPv6, ARM64 little-endian
 * hex IPs, TIME_WAIT uid=0 noise, and multi-user / cloned app UIDs).
 */
class ProcessInfoManager private constructor() {
    companion object {
        @Suppress("all")
        val instance = ProcessInfoManager()
        private const val TAG = "ProcessInfoManager"
        private const val USER_UID_RANGE = 100_000
        private const val SNAPSHOT_TTL_MS = 120L
        private const val SU_END_MARKER = "__PP_PROC_END__"
    }

    class NetworkInfo(val uid: Int, val remoteHost: String, val remotePort: Int)
    class RemoteAddress(val host: String, val port: Int)

    private data class ProcSocketEntry(
        val localIp: String,
        val localPort: Int,
        val remIp: String,
        val remPort: Int,
        val state: String,
        val uid: Int
    )

    private val localPortCache = SimpleCache<Int, NetworkInfo>(10_000, 60, TimeUnit.SECONDS)
    private val rootPortCache = SimpleCache<String, NetworkInfo>(10_000, 15, TimeUnit.SECONDS)
    private val remoteAddressCache = SimpleCache<Int, RemoteAddress>(10_000, 60, TimeUnit.SECONDS)
    private val appInfoCache = SimpleCache<Int, ProcessInfo>(10_000, 300, TimeUnit.SECONDS)
    private val rootUidPackageCache = ConcurrentHashMap<Int, String>()

    @Volatile
    var activity: Context? = null

    @Volatile
    var appContext: Context? = null

    private val context: Context?
        get() = appContext ?: activity

    private val rootShellLock = Any()
    private var rootShellProcess: java.lang.Process? = null
    private var rootShellWriter: OutputStreamWriter? = null
    private var rootShellReader: BufferedReader? = null

    @Volatile
    private var lastSnapshotTimeMs: Long = 0L

    @Volatile
    private var lastSnapshot: List<ProcSocketEntry> = emptyList()

    fun clearRootCaches() {
        rootUidPackageCache.clear()
        lastSnapshot = emptyList()
        lastSnapshotTimeMs = 0L
        closeRootShell()
    }

    fun removePort(host: String?, localPort: Int) {
        if (localPort <= 0) return
        rootPortCache.remove(rootCacheKey(host, localPort))
    }

    private fun rootCacheKey(host: String?, port: Int): String = "${normalizeIp(host)}:$port"

    private fun normalizeIp(ip: String?): String {
        if (ip.isNullOrBlank()) return ""
        val cleaned = ip.trim().removePrefix("[").removeSuffix("]")
        return if (cleaned.startsWith("::ffff:", ignoreCase = true)) {
            cleaned.substring(7)
        } else {
            cleaned
        }
    }

    @RequiresApi(Build.VERSION_CODES.N)
    fun setConnectionOwnerUid(connection: Connection) {
        val localPort = recordRemoteAddress(connection)
        CoroutineScope(Dispatchers.IO).launch {
            val port = localPort ?: recordRemoteAddress(connection)
            val sourceAddress = InetSocketAddress(PacketUtil.intToIPAddress(connection.sourceIp), connection.sourcePort)
            val destinationAddress = InetSocketAddress(
                PacketUtil.intToIPAddress(connection.destinationIp), connection.destinationPort
            )
            val uid = getProcessInfoUid(sourceAddress, destinationAddress)
            if (uid != null && uid != Process.INVALID_UID && port != null) {
                localPortCache.put(port, NetworkInfo(uid, destinationAddress.hostString, destinationAddress.port))
            }
        }
    }

    private fun recordRemoteAddress(connection: Connection): Int? {
        val channel = connection.channel
        if (channel !is SocketChannel || !channel.isOpen) return null
        return try {
            val localPort = (channel.localAddress as InetSocketAddress).port
            val destinationHost = PacketUtil.intToIPAddress(connection.destinationIp)
            remoteAddressCache.put(localPort, RemoteAddress(destinationHost, connection.destinationPort))
            localPort
        } catch (e: Exception) {
            Log.w(TAG, "recordRemoteAddress", e)
            null
        }
    }

    fun removeConnection(connection: Connection) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return
        val channel = connection.channel
        if (channel is SocketChannel && channel.isOpen) {
            try {
                val localAddress = channel.localAddress as InetSocketAddress
                localPortCache.remove(localAddress.port)
                remoteAddressCache.remove(localAddress.port)
            } catch (e: java.nio.channels.ClosedChannelException) {
                Log.w(TAG, "removeConnection", e)
            }
        }
    }

    @RequiresApi(Build.VERSION_CODES.N)
    private fun getProcessInfoUid(
        localAddress: InetSocketAddress, remoteAddress: InetSocketAddress
    ): Int? {
        val ctx = context ?: return null
        try {
            val cm = ctx.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
            val uid = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                cm.getConnectionOwnerUid(OsConstants.IPPROTO_TCP, localAddress, remoteAddress)
            } else {
                val method = ConnectivityManager::class.java.getMethod(
                    "getConnectionOwnerUid",
                    Int::class.javaPrimitiveType,
                    InetSocketAddress::class.java,
                    InetSocketAddress::class.java
                )
                method.invoke(cm, OsConstants.IPPROTO_TCP, localAddress, remoteAddress) as Int
            }
            if (uid != Process.INVALID_UID) return uid
        } catch (e: Exception) {
            Log.w(TAG, "Exception in getProcessInfoUid", e)
            return null
        }
        return null
    }

    suspend fun getProcessInfoByPort(host: String?, localPort: Int): ProcessInfo? {
        if (localPort <= 0) return null

        // 1. VPN-mode cache
        localPortCache.get(localPort)?.let { info ->
            return buildProcessInfoResult(info)
        }

        // 2. Root-mode lookup via /proc/net/tcp & /proc/net/tcp6
        if (RootCapturePlugin.isRunning) {
            return withContext(Dispatchers.IO) {
                val key = rootCacheKey(host, localPort)
                rootPortCache.get(key)?.let { cached ->
                    return@withContext buildProcessInfoResult(cached)
                }
                val resolved = resolveRootNetworkInfo(host, localPort) ?: return@withContext null
                rootPortCache.put(key, resolved)
                buildProcessInfoResult(resolved)
            }
        }

        // 3. VPN-mode fallback via ConnectivityManager
        if (host == null || ProxyVpnService.host == null || ProxyVpnService.port <= 0) {
            return null
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            return withContext(Dispatchers.IO) {
                val localAddress = InetSocketAddress(host, localPort)
                val remoteAddress = InetSocketAddress(ProxyVpnService.host, ProxyVpnService.port)
                val uid = getProcessInfoUid(localAddress, remoteAddress)
                if (uid == null || uid == Process.INVALID_UID) return@withContext null
                val info = NetworkInfo(uid, remoteAddress.hostString, remoteAddress.port)
                localPortCache.put(localPort, info)
                buildProcessInfoResult(info)
            }
        }
        return null
    }

    private fun buildProcessInfoResult(info: NetworkInfo): ProcessInfo? {
        val processInfo = getProcessInfo(info.uid) ?: return null
        val result = processInfo.copy()
        result["remoteHost"] = info.remoteHost
        result["remotePort"] = info.remotePort
        return result
    }

    fun getRemoteAddressByPort(localPort: Int, host: String? = null): Map<String, Any>? {
        remoteAddressCache.get(localPort)?.let { address ->
            return mapOf("remoteHost" to address.host, "remotePort" to address.port)
        }
        localPortCache.get(localPort)?.let { info ->
            return mapOf("remoteHost" to info.remoteHost, "remotePort" to info.remotePort)
        }
        if (RootCapturePlugin.isRunning && localPort > 0) {
            val key = rootCacheKey(host, localPort)
            val info = rootPortCache.get(key) ?: resolveRootNetworkInfo(host, localPort)?.also {
                rootPortCache.put(key, it)
            }
            if (info != null && !isProxyLoopback(info.remoteHost, info.remotePort)) {
                return mapOf("remoteHost" to info.remoteHost, "remotePort" to info.remotePort)
            }
        }
        return null
    }

    private fun isProxyLoopback(host: String, port: Int): Boolean {
        val norm = normalizeIp(host)
        return (norm == "127.0.0.1" || norm == "::1") && port == RootCapturePlugin.proxyPort
    }

    private fun resolveRootNetworkInfo(host: String?, localPort: Int): NetworkInfo? {
        val normHost = normalizeIp(host)
        val now = System.currentTimeMillis()
        var entries = if (now - lastSnapshotTimeMs <= SNAPSHOT_TTL_MS && lastSnapshot.isNotEmpty()) {
            lastSnapshot
        } else {
            refreshProcNetSnapshot()
        }
        findMatchingEntry(entries, normHost, localPort)?.let {
            return NetworkInfo(it.uid, it.remIp, it.remPort)
        }
        // Snapshot may predate a brand-new connection; refresh once immediately.
        entries = refreshProcNetSnapshot()
        return findMatchingEntry(entries, normHost, localPort)?.let {
            NetworkInfo(it.uid, it.remIp, it.remPort)
        }
    }

    private fun findMatchingEntry(
        entries: List<ProcSocketEntry>,
        normHost: String,
        localPort: Int
    ): ProcSocketEntry? {
        val myUid = context?.applicationInfo?.uid ?: -1
        val proxyPort = RootCapturePlugin.proxyPort
        var best: ProcSocketEntry? = null
        var bestScore = Int.MIN_VALUE

        for (e in entries) {
            if (e.localPort != localPort) continue
            if (e.state == "0A") continue // Skip LISTEN sockets
            if (e.localPort == proxyPort && e.uid == myUid) continue
            val isTimeWait = e.state == "06"
            if (isTimeWait && e.uid == 0) continue // Linux prints dummy uid=0 for TIME_WAIT

            var score = 0
            if (normHost.isNotEmpty() && e.localIp == normHost) score += 100
            if (e.state == "01" || e.state == "02" || e.state == "03") score += 40
            else if (!isTimeWait) score += 20
            if (e.uid != myUid) score += 10
            if (e.uid > 0) score += 5

            if (score > bestScore) {
                bestScore = score
                best = e
            }
        }
        return best
    }

    private fun refreshProcNetSnapshot(): List<ProcSocketEntry> {
        val output = execPersistentSu("cat /proc/net/tcp /proc/net/tcp6 2>/dev/null") ?: return emptyList()
        val parsed = parseProcNetTcp(output)
        lastSnapshot = parsed
        lastSnapshotTimeMs = System.currentTimeMillis()
        return parsed
    }

    private fun execPersistentSu(cmd: String): String? {
        synchronized(rootShellLock) {
            repeat(2) {
                try {
                    ensureRootShell()
                    val writer = rootShellWriter ?: return@repeat
                    val reader = rootShellReader ?: return@repeat
                    writer.write("$cmd\necho $SU_END_MARKER\n")
                    writer.flush()
                    val sb = StringBuilder()
                    while (true) {
                        val line = reader.readLine() ?: throw IllegalStateException("su EOF")
                        if (line == SU_END_MARKER) break
                        sb.append(line).append('\n')
                    }
                    return sb.toString()
                } catch (e: Exception) {
                    Log.w(TAG, "Persistent su read failed, resetting shell", e)
                    closeRootShell()
                }
            }
        }
        return null
    }

    private fun ensureRootShell() {
        val proc = rootShellProcess
        if (proc != null) {
            try {
                proc.exitValue()
                closeRootShell()
            } catch (_: IllegalThreadStateException) {
                return
            }
        }
        val newProc = ProcessBuilder("su").redirectErrorStream(true).start()
        rootShellProcess = newProc
        rootShellWriter = OutputStreamWriter(newProc.outputStream, Charsets.UTF_8)
        rootShellReader = BufferedReader(InputStreamReader(newProc.inputStream, Charsets.UTF_8))
    }

    private fun closeRootShell() {
        try { rootShellWriter?.close() } catch (_: Exception) {}
        try { rootShellReader?.close() } catch (_: Exception) {}
        try { rootShellProcess?.destroyForcibly() } catch (_: Exception) {}
        rootShellWriter = null
        rootShellReader = null
        rootShellProcess = null
    }

    private fun parseProcNetTcp(raw: String): List<ProcSocketEntry> {
        val result = ArrayList<ProcSocketEntry>(128)
        for (line in raw.lineSequence()) {
            val trimmed = line.trim()
            if (trimmed.isEmpty() || trimmed.startsWith("sl")) continue
            val parts = trimmed.split(Regex("\\s+"))
            if (parts.size < 8) continue
            val localParts = parts[1].split(':')
            val remParts = parts[2].split(':')
            if (localParts.size != 2 || remParts.size != 2) continue
            val localPort = localParts[1].toIntOrNull(16) ?: continue
            val remPort = remParts[1].toIntOrNull(16) ?: continue
            val uid = parts[7].toIntOrNull() ?: continue
            val localIp = parseProcHexIp(localParts[0]) ?: continue
            val remIp = parseProcHexIp(remParts[0]) ?: continue
            result.add(ProcSocketEntry(localIp, localPort, remIp, remPort, parts[3], uid))
        }
        return result
    }

    private fun parseProcHexIp(hex: String): String? {
        val isLittleEndian = ByteOrder.nativeOrder() == ByteOrder.LITTLE_ENDIAN
        return when (hex.length) {
            8 -> {
                val b = hexToBytes(hex) ?: return null
                if (isLittleEndian) {
                    "${b[3].toInt() and 0xFF}.${b[2].toInt() and 0xFF}.${b[1].toInt() and 0xFF}.${b[0].toInt() and 0xFF}"
                } else {
                    "${b[0].toInt() and 0xFF}.${b[1].toInt() and 0xFF}.${b[2].toInt() and 0xFF}.${b[3].toInt() and 0xFF}"
                }
            }
            32 -> {
                val out = ByteArray(16)
                for (w in 0 until 4) {
                    val wordBytes = hexToBytes(hex.substring(w * 8, w * 8 + 8)) ?: return null
                    val dst = w * 4
                    if (isLittleEndian) {
                        out[dst] = wordBytes[3]
                        out[dst + 1] = wordBytes[2]
                        out[dst + 2] = wordBytes[1]
                        out[dst + 3] = wordBytes[0]
                    } else {
                        System.arraycopy(wordBytes, 0, out, dst, 4)
                    }
                }
                var isV4Mapped = out[10] == 0xFF.toByte() && out[11] == 0xFF.toByte()
                if (isV4Mapped) {
                    for (i in 0 until 10) {
                        if (out[i] != 0.toByte()) {
                            isV4Mapped = false
                            break
                        }
                    }
                }
                if (isV4Mapped) {
                    "${out[12].toInt() and 0xFF}.${out[13].toInt() and 0xFF}.${out[14].toInt() and 0xFF}.${out[15].toInt() and 0xFF}"
                } else {
                    try {
                        InetAddress.getByAddress(out).hostAddress
                    } catch (_: Exception) {
                        null
                    }
                }
            }
            else -> null
        }
    }

    private fun hexToBytes(hex: String): ByteArray? {
        val len = hex.length
        if (len % 2 != 0) return null
        val out = ByteArray(len / 2)
        for (i in 0 until len step 2) {
            val hi = Character.digit(hex[i], 16)
            val lo = Character.digit(hex[i + 1], 16)
            if (hi == -1 || lo == -1) return null
            out[i / 2] = ((hi shl 4) + lo).toByte()
        }
        return out
    }

    private fun getProcessInfo(uid: Int): ProcessInfo? {
        appInfoCache.get(uid)?.let { return it }

        val pm = context?.packageManager ?: return null
        val userId = uid / USER_UID_RANGE
        val appId = uid % USER_UID_RANGE

        val candidates = ArrayList<String>()
        fun addPackagesForUid(queryUid: Int) {
            try {
                pm.getPackagesForUid(queryUid)?.let { candidates.addAll(it) }
            } catch (e: Exception) {
                Log.w(TAG, "getPackagesForUid failed for $queryUid", e)
            }
        }

        addPackagesForUid(uid)
        if (candidates.isEmpty() && userId > 0) {
            addPackagesForUid(appId)
        }
        if (candidates.isEmpty() && RootCapturePlugin.isRunning) {
            val pkg = rootUidPackageCache[uid] ?: resolvePackageForUidViaRoot(uid, userId)
            if (pkg != null) candidates.add(pkg)
        }

        val ordered = candidates.distinct().sortedByDescending { pkg ->
            try { pm.getLaunchIntentForPackage(pkg) != null } catch (_: Exception) { false }
        }

        for (pkgName in ordered) {
            try {
                val app = pm.getApplicationInfo(pkgName, 0)
                val info = ProcessInfo.create(pm, app)
                appInfoCache.put(uid, info)
                return info
            } catch (_: Exception) {
            }
        }

        val fallbackName = try { pm.getNameForUid(uid) } catch (_: Exception) { null }
        if (!fallbackName.isNullOrBlank()) {
            val info = ProcessInfo(fallbackName, fallbackName, ByteArray(0), "")
            appInfoCache.put(uid, info)
            return info
        }
        return null
    }

    private fun resolvePackageForUidViaRoot(uid: Int, userId: Int): String? {
        val output = execPersistentSu(
            "cmd package list packages -U --user $userId 2>/dev/null; pm list packages -U --user $userId 2>/dev/null"
        ) ?: return null
        val regex = Regex("""package:([^\s]+)\s+uid:([\d,]+)""")
        for (line in output.lineSequence()) {
            val m = regex.find(line) ?: continue
            val pkg = m.groupValues[1]
            for (rawUid in m.groupValues[2].split(',')) {
                val parsedUid = rawUid.toIntOrNull() ?: continue
                rootUidPackageCache.putIfAbsent(parsedUid, pkg)
            }
        }
        return rootUidPackageCache[uid]
    }
}
