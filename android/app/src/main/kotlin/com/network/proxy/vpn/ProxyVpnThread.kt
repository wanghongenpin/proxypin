package com.network.proxy.vpn

import android.os.ParcelFileDescriptor
import android.util.Log
import com.network.proxy.ProxyVpnService.Companion.MAX_PACKET_LEN
import com.network.proxy.vpn.socket.ClientPacketWriter
import com.network.proxy.vpn.socket.SocketNIODataService
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.InterruptedIOException
import java.net.InetSocketAddress
import java.nio.ByteBuffer
import java.util.concurrent.TimeUnit


/**
 * VPN线程，负责处理VPN接收到的数据包
 * @author wanghongen
 */
class ProxyVpnThread(
    vpnInterface: ParcelFileDescriptor,
    proxyHost: String,
    proxyPort: Int,
    proxyPassDomains: ArrayList<String>? = null,
) : Thread("Vpn thread") {
    companion object {
        const val TAG = "ProxyVpnThread"
    }

    @Volatile
    private var running = false

    @Volatile
    private var stopping = false

    private val vpnReadChannel = FileInputStream(vpnInterface.fileDescriptor).channel

    // 此VPN接收的来自上游服务器的数据包
    private val vpnWriteStream = FileOutputStream(vpnInterface.fileDescriptor)
    private val vpnPacketWriter = ClientPacketWriter(vpnWriteStream)
    private val vpnPacketWriterThread = Thread(vpnPacketWriter)

    // Background service & task for non-blocking socket
    private val nioService = SocketNIODataService(vpnPacketWriter)
    private val dataServiceThread = Thread(nioService, "Socket NIO thread")

    private val manager = ConnectionManager.instance.apply {
        //流量转发到代理地址
        this.proxyAddress = InetSocketAddress(proxyHost, proxyPort)
        this.proxyPassDomains = proxyPassDomains
    }

    private val handler = ConnectionHandler(manager, nioService, vpnPacketWriter)

    private var currentThread: Thread? = null

    override fun run() {
        Log.i(TAG, "Vpn thread starting")
        currentThread = currentThread()
        if (stopping) return

        dataServiceThread.start()
        vpnPacketWriterThread.start()

        val readBuffer = ByteBuffer.allocate(MAX_PACKET_LEN)
        running = !stopping
        try {
            while (running) {
                try {
                    val length = vpnReadChannel.read(readBuffer)

                    if (length > 0) {
                        try {
                            readBuffer.flip()
                            handler.handlePacket(readBuffer)
                        } catch (e: Exception) {
                            val errorMessage = (e.message ?: e.toString())
                            Log.e(TAG, errorMessage, e)
                        }

                        readBuffer.clear()
                    } else {
                        sleep(50)
                    }
                } catch (e: InterruptedException) {
                    Log.i(TAG, "Sleep interrupted: " + e.message)
                } catch (e: InterruptedIOException) {
                    Log.i(TAG, "Read interrupted: " + e.message)
                } catch (e: Exception) {
                    val errorMessage = (e.message ?: e.toString())
                    Log.e(TAG, errorMessage, e)
                    if (!vpnReadChannel.isOpen) {
                        Log.i(TAG, "VPN read channel closed")
                        running = false
                    }
                }
            }
        } finally {
            running = false
            nioService.shutdown()
            dataServiceThread.interrupt()
            vpnPacketWriter.shutdown()
            vpnPacketWriterThread.interrupt()
            Log.i(TAG, "Vpn thread stop")
        }
    }

    @Synchronized
    fun stopThread() {
        if (stopping) return
        stopping = true
        running = false
        nioService.shutdown()
        dataServiceThread.interrupt()

        vpnPacketWriter.shutdown()
        vpnPacketWriterThread.interrupt()
        currentThread?.interrupt()

        try {
            vpnReadChannel.close()
        } catch (e: Exception) {
            Log.w(TAG, "Failed to close VPN read channel", e)
        }
    }

    /** 等待主线程及辅助线程退出，防止旧 worker 在隧道重建后操作共享连接表。 */
    fun awaitTermination(timeoutMillis: Long): Boolean {
        val threads = listOf(this, dataServiceThread, vpnPacketWriterThread)
        val deadline = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(timeoutMillis)
        for (thread in threads) {
            val remaining = TimeUnit.NANOSECONDS.toMillis(deadline - System.nanoTime())
            if (remaining <= 0) break
            try {
                thread.join(remaining)
            } catch (e: InterruptedException) {
                Thread.currentThread().interrupt()
                return false
            }
        }
        return threads.none { it.isAlive }
    }

}
