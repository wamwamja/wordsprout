package com.wordsprout.android

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.SystemClock
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.Inet4Address
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.SocketTimeoutException
import java.nio.BufferUnderflowException
import java.nio.ByteBuffer
import java.util.UUID
import java.util.concurrent.ThreadLocalRandom

/** A DNS-SD browse on the home subnet when mDNS multicast is unavailable. */
internal object LibraryBroadcastDiscovery {
    private const val port = 47840
    private val question = listOf("_wordsprout-sync", "_tcp", "local").let { labels ->
        ByteBuffer.allocate(labels.sumOf { it.length + 1 } + 5).apply {
            for (label in labels) {
                put(label.length.toByte())
                put(label.toByteArray(Charsets.US_ASCII))
            }
            put(0)
            putShort(12) // PTR
            putShort(1) // IN
        }.array()
    }

    @Suppress("DEPRECATION")
    fun discover(context: Context): List<Map<String, String>> {
        val connectivity = context.getSystemService(ConnectivityManager::class.java) ?: return emptyList()
        val wifi = (sequenceOf(connectivity.activeNetwork).filterNotNull() + connectivity.allNetworks.asSequence())
            .firstOrNull { connectivity.getNetworkCapabilities(it)?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true }
            ?: return emptyList()
        val local = connectivity.getLinkProperties(wifi)?.linkAddresses?.firstOrNull {
            it.address is Inet4Address && it.prefixLength in 1..30
        } ?: return emptyList()
        val mask = -1 shl (32 - local.prefixLength)
        val subnet = ByteBuffer.wrap(local.address.address).int and mask
        val target = InetAddress.getByAddress(ByteBuffer.allocate(4).putInt(subnet or mask.inv()).array())
        val id = ThreadLocalRandom.current().nextInt(1, 65536)
        val query = ByteBuffer.allocate(12 + question.size).apply {
            putShort(id.toShort())
            putShort(0)
            putShort(1)
            putShort(0)
            putShort(0)
            putShort(0)
            put(question)
        }.array()

        val hosts = linkedMapOf<String, Map<String, String>>()
        DatagramSocket(null).use { socket ->
            socket.broadcast = true
            wifi.bindSocket(socket)
            socket.bind(InetSocketAddress(local.address, 0))
            val outbound = DatagramPacket(query, query.size, target, port)
            val incoming = DatagramPacket(ByteArray(1232), 1232)
            repeat(2) {
                socket.send(outbound)
                val deadline = SystemClock.elapsedRealtime() + 550
                while (SystemClock.elapsedRealtime() < deadline) {
                    socket.soTimeout = (deadline - SystemClock.elapsedRealtime()).coerceAtLeast(1).toInt()
                    incoming.length = incoming.data.size
                    try {
                        socket.receive(incoming)
                    } catch (_: SocketTimeoutException) {
                        break
                    }
                    val source = incoming.address as? Inet4Address ?: continue
                    if (incoming.port != port || (ByteBuffer.wrap(source.address).int and mask) != subnet) continue
                    val host = parseReply(incoming, source, id) ?: continue
                    hosts[host.getValue("address")] = host
                }
                if (hosts.isNotEmpty()) return hosts.values.toList()
            }
        }
        return hosts.values.toList()
    }

    private fun parseReply(packet: DatagramPacket, source: Inet4Address, id: Int): Map<String, String>? {
        try {
            val reader = ByteBuffer.wrap(packet.data, 0, packet.length)
            if (reader.unsignedShort() != id || (reader.unsignedShort() and 0xff0f) != 0x8400) return null
            if (reader.unsignedShort() != 1) return null
            val answers = reader.unsignedShort()
            val records = answers + reader.unsignedShort() + reader.unsignedShort()
            if (answers == 0 || records > 16) return null
            val echo = ByteArray(question.size).also { reader.get(it) }
            if (!echo.contentEquals(question)) return null

            repeat(records) {
                reader.skipName()
                val type = reader.unsignedShort()
                val klass = reader.unsignedShort()
                val ttl = reader.int
                val length = reader.unsignedShort()
                if (length > reader.remaining()) return null
                val end = reader.position() + length
                if (type == 16 && (klass and 0x7fff) == 1 && ttl > 0) {
                    val entries = mutableMapOf<String, String>()
                    while (reader.position() < end) {
                        val size = reader.get().toInt() and 0xff
                        if (size > end - reader.position()) return null
                        val item = ByteArray(size).also { reader.get(it) }.toString(Charsets.UTF_8)
                        val separator = item.indexOf('=')
                        if (separator > 0) entries[item.substring(0, separator)] = item.substring(separator + 1)
                    }
                    val ip = source.hostAddress ?: return null
                    val servicePort = entries["port"]?.toIntOrNull() ?: return null
                    if (entries["proto"] != "1" || entries["ipv4"] != ip || servicePort !in 1..65535) return null
                    val server = UUID.fromString(entries["server_id"] ?: return null).toString()
                    return mapOf("name" to "wordsprout-${server.take(8)}", "address" to "$ip:$servicePort", "server_id" to server)
                }
                reader.position(end)
            }
        } catch (_: BufferUnderflowException) {
            return null
        } catch (_: IllegalArgumentException) {
            return null
        }
        return null
    }

    private fun ByteBuffer.unsignedShort(): Int = short.toInt() and 0xffff

    private fun ByteBuffer.skipName() {
        while (true) {
            val size = get().toInt() and 0xff
            when {
                size == 0 -> return
                size and 0xc0 == 0xc0 -> {
                    get() // compressed name pointer
                    return
                }
                size > 63 || size > remaining() -> throw IllegalArgumentException("Invalid DNS name")
                else -> position(position() + size)
            }
        }
    }
}
