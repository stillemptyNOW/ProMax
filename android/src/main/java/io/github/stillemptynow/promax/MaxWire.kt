package io.github.stillemptynow.promax

import net.jpountz.lz4.LZ4Factory
import org.msgpack.core.MessagePack
import org.msgpack.core.MessagePacker
import org.msgpack.core.MessageUnpacker
import org.msgpack.value.ValueType
import org.json.JSONObject
import org.json.JSONArray
import java.nio.ByteBuffer

internal data class MaxFrame(val cmd:Int, val seq:Int, val op:Int, val fields:JSONObject)

internal object MaxWire {
    const val LIMIT = 16 * 1024 * 1024

    private fun MessagePacker.writeItem(item:Any?) {
        when (item) {
            is String -> packString(item)
            is Boolean -> packBoolean(item)
            is Number -> packLong(item.toLong())
            is JSONObject -> {
                packMapHeader(item.length())
                for (key in item.keys()) {
                    packString(key)
                    writeItem(item.get(key))
                }
            }
            is JSONArray -> {
                packArrayHeader(item.length())
                repeat(item.length()) { writeItem(item.get(it)) }
            }
            else -> packNil()
        }
    }

    fun packet(op:Int, seq:Int, body:JSONObject?, cmd:Int = 0):ByteArray {
        val content = MessagePack.newDefaultBufferPacker().use {
            if (body != null) it.writeItem(body)
            it.toByteArray()
        }
        require(content.size < LIMIT)
        return ByteBuffer.allocate(10 + content.size).put(10.toByte()).put(cmd.toByte())
            .putShort(seq.toShort()).putShort(op.toShort()).putInt(content.size).put(content).array()
    }

    fun decode(data:ByteArray):MaxFrame {
        require(data.size in 10..LIMIT+10)
        val buffer = ByteBuffer.wrap(data)
        require(buffer.get().toInt() == 10)
        val cmd = buffer.get().toInt()
        val seq = buffer.short.toInt() and 65535
        val op = buffer.short.toInt() and 65535
        val flags = buffer.int
        val ratio = flags ushr 24
        val length = flags and 0xffffff
        require(length == data.size - 10)
        if (length == 0) return MaxFrame(cmd,seq,op,JSONObject())
        val content = if (ratio == 0) data.copyOfRange(10,data.size) else {
            val max = minOf(LIMIT.toLong(),length.toLong()*ratio*16).toInt()
            LZ4Factory.safeInstance().safeDecompressor().decompress(data,10,length,max)
        }
        val fields = MessagePack.newDefaultUnpacker(content).use {
            val obj = Reader(it,content.size).read(0)
            require(!it.hasNext())
            if (obj is JSONObject) obj else {
                require(cmd == 0 || obj === JSONObject.NULL)
                JSONObject()
            }
        }
        return MaxFrame(cmd,seq,op,fields)
    }

    private class Reader(val stream: MessageUnpacker, val size:Int) {
        var budget = 400000
        private fun bytes(n:Int):ByteArray {
            require(n >= 0 && n <= size - stream.totalReadBytes)
            return stream.readPayload(n)
        }
        fun read(depth:Int):Any {
            require(depth < 48 && --budget >= 0)
            return when(stream.nextFormat.valueType) {
                ValueType.NIL -> { stream.unpackNil(); JSONObject.NULL }
                ValueType.BOOLEAN -> stream.unpackBoolean()
                ValueType.INTEGER -> stream.unpackBigInteger().toLong()
                ValueType.FLOAT -> stream.unpackDouble()
                ValueType.STRING -> bytes(stream.unpackRawStringHeader()).decodeToString()
                ValueType.BINARY -> bytes(stream.unpackBinaryHeader())
                ValueType.EXTENSION -> bytes(stream.unpackExtensionTypeHeader().length)
                ValueType.ARRAY -> JSONArray().apply {
                    val count = stream.unpackArrayHeader()
                    require(count in 0..budget)
                    repeat(count) { put(read(depth+1)) }
                }
                ValueType.MAP -> JSONObject().apply {
                    val count = stream.unpackMapHeader()
                    require(count in 0..budget/2)
                    repeat(count) {
                        val key = read(depth+1)
                        require(key is String || key is Long)
                        put(key.toString(),read(depth+1))
                    }
                }
                else -> error("Некорректный формат")
            }
        }
    }
}
