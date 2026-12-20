package com.network.proxy.vpn.socket

import android.util.Log
import java.io.FileOutputStream
import java.io.IOException
import java.util.concurrent.BlockingDeque
import java.util.concurrent.LinkedBlockingDeque
import kotlin.concurrent.Volatile

class ClientPacketWriter(private val clientWriter: FileOutputStream) : Runnable {
    companion object {
        private const val TAG: String = "ClientPacketWriter"
        private const val MAX_PACKET_LEN = 32767
    }

    @Volatile
    private var shutdown = false

    private val packetQueue: BlockingDeque<ByteArray> = LinkedBlockingDeque(2048)

    fun write(data: ByteArray) {
        if (data.size > MAX_PACKET_LEN) {
            Log.w(TAG, "Dropping oversized packet: ${data.size} bytes")
            return
        }
        if (!packetQueue.offerLast(data)) {
            Log.w(TAG, "Packet queue full, dropping oldest packet")
            packetQueue.pollFirst()
            packetQueue.offerLast(data)
        }
    }

    fun shutdown() {
        this.shutdown = true
        packetQueue.clear()
    }

    override fun run() {
        while (!this.shutdown && clientWriter.channel.isOpen) {
            try {
                val data: ByteArray = this.packetQueue.take()
                try {
                    this.clientWriter.write(data)
                } catch (e: IOException) {
                    Log.e(TAG, "Error writing $shutdown data.length bytes to the VPN")
                    e.printStackTrace()
//                    this.packetQueue.addFirst(data) // Put the data back, so it's resent
                    Thread.sleep(10) // Add an arbitrary tiny pause, in case that helps
                }
            } catch (ignored: InterruptedException) {
            }
        }
    }
}
