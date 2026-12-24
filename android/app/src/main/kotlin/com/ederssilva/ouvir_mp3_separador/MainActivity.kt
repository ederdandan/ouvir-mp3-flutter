package com.ederssilva.ouvir_mp3_separador

import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import android.content.Intent
import android.os.Build
import java.io.File
import java.io.FileOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.concurrent.thread
import android.media.MediaCodecInfo
import android.media.MediaMuxer

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "separador/audio")
            .setMethodCallHandler { call, result ->
                if (call.method == "decode") {
                    val path = call.argument<String>("path")!!
                    val maxSeconds = call.argument<Int>("maxSeconds") ?: 60
                    val targetRate = call.argument<Int>("targetRate") ?: 44100
                    val mono = call.argument<Boolean>("mono") ?: false
                    thread {
                        try {
                            val out = decodeToRaw(path, maxSeconds, targetRate, mono)
                            runOnUiThread { result.success(out) }
                        } catch (e: Exception) {
                            runOnUiThread { result.error("decode", e.message, null) }
                        }
                    }
                } else if (call.method == "bgStart") {
                    if (Build.VERSION.SDK_INT >= 33) {
                        requestPermissions(arrayOf(android.Manifest.permission.POST_NOTIFICATIONS), 7)
                    }
                    val i = Intent(this, SeparacaoService::class.java)
                    i.putExtra("texto", call.argument<String>("texto"))
                    if (Build.VERSION.SDK_INT >= 26) startForegroundService(i) else startService(i)
                    result.success(true)
                } else if (call.method == "bgStop") {
                    stopService(Intent(this, SeparacaoService::class.java))
                    result.success(true)
                } else if (call.method == "converterM4a") {
                    // Copia leve pro envio (AAC 192k) com o codificador
                    // do proprio Android — sem ffmpeg embutido, que era
                    // a maior parte do tamanho do app.
                    val entrada = call.argument<String>("entrada")!!
                    val saida = call.argument<String>("saida")!!
                    thread {
                        try {
                            val bruto = decodeToRaw(entrada, 3600, 44100, false)
                            codificarAac(bruto["path"] as String,
                                bruto["frames"] as Int, saida)
                            runOnUiThread { result.success(true) }
                        } catch (e: Exception) {
                            runOnUiThread {
                                result.error("converterM4a", e.message, null)
                            }
                        }
                    }
                } else if (call.method == "converterWav") {
                    val entrada = call.argument<String>("entrada")!!
                    val saida = call.argument<String>("saida")!!
                    thread {
                        try {
                            val bruto = decodeToRaw(entrada, 3600, 44100, false)
                            val rawFile = File(bruto["path"] as String)
                            val frames = bruto["frames"] as Int
                            val dados = rawFile.readBytes()
                            FileOutputStream(saida).use { fos ->
                                val cab = ByteBuffer.allocate(44)
                                    .order(ByteOrder.LITTLE_ENDIAN)
                                val bytesAudio = frames * 2 * 2
                                cab.put("RIFF".toByteArray())
                                cab.putInt(36 + bytesAudio)
                                cab.put("WAVE".toByteArray())
                                cab.put("fmt ".toByteArray())
                                cab.putInt(16)
                                cab.putShort(1)
                                cab.putShort(2)
                                cab.putInt(44100)
                                cab.putInt(44100 * 4)
                                cab.putShort(4)
                                cab.putShort(16)
                                cab.put("data".toByteArray())
                                cab.putInt(bytesAudio)
                                fos.write(cab.array())
                                val floats = ByteBuffer.wrap(dados)
                                    .order(ByteOrder.LITTLE_ENDIAN)
                                    .asFloatBuffer()
                                val pcm = ByteBuffer.allocate(bytesAudio)
                                    .order(ByteOrder.LITTLE_ENDIAN)
                                for (i in 0 until frames * 2) {
                                    val v = (floats.get(i) * 32767)
                                        .toInt().coerceIn(-32768, 32767)
                                    pcm.putShort(v.toShort())
                                }
                                fos.write(pcm.array())
                            }
                            runOnUiThread { result.success(true) }
                        } catch (e: Exception) {
                            runOnUiThread {
                                result.error("converterWav", e.message, null)
                            }
                        }
                    }
                } else {
                    result.notImplemented()
                }
            }
    }

    private fun codificarAac(rawPath: String, frames: Int, saida: String) {
        val taxa = 44100
        val formato = MediaFormat.createAudioFormat(
            MediaFormat.MIMETYPE_AUDIO_AAC, taxa, 2)
        formato.setInteger(MediaFormat.KEY_AAC_PROFILE,
            MediaCodecInfo.CodecProfileLevel.AACObjectLC)
        formato.setInteger(MediaFormat.KEY_BIT_RATE, 192000)
        formato.setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, 16384)
        val codec = MediaCodec.createEncoderByType(
            MediaFormat.MIMETYPE_AUDIO_AAC)
        codec.configure(formato, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        codec.start()
        val muxer = MediaMuxer(saida, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
        var trilha = -1
        var muxerLigado = false
        val info = MediaCodec.BufferInfo()
        val entrada = java.io.FileInputStream(rawPath)
        var framesLidos = 0
        var fimEntrada = false
        var fimSaida = false
        while (!fimSaida) {
            if (!fimEntrada) {
                val idx = codec.dequeueInputBuffer(10000)
                if (idx >= 0) {
                    val buf = codec.getInputBuffer(idx)!!
                    buf.clear()
                    // 1024 quadros por vez: float estereo -> PCM 16 bits
                    val quadros = minOf(1024, frames - framesLidos)
                    if (quadros <= 0) {
                        codec.queueInputBuffer(idx, 0, 0,
                            framesLidos * 1000000L / taxa,
                            MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                        fimEntrada = true
                    } else {
                        val bytes = ByteArray(quadros * 2 * 4)
                        var lidos = 0
                        while (lidos < bytes.size) {
                            val r = entrada.read(bytes, lidos,
                                bytes.size - lidos)
                            if (r < 0) break
                            lidos += r
                        }
                        val floats = ByteBuffer.wrap(bytes)
                            .order(ByteOrder.LITTLE_ENDIAN).asFloatBuffer()
                        for (i in 0 until quadros * 2) {
                            val v = (floats.get(i) * 32767)
                                .toInt().coerceIn(-32768, 32767)
                            buf.putShort(v.toShort())
                        }
                        codec.queueInputBuffer(idx, 0, quadros * 4,
                            framesLidos * 1000000L / taxa, 0)
                        framesLidos += quadros
                    }
                }
            }
            val outIdx = codec.dequeueOutputBuffer(info, 10000)
            if (outIdx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                trilha = muxer.addTrack(codec.outputFormat)
                muxer.start()
                muxerLigado = true
            } else if (outIdx >= 0) {
                val buf = codec.getOutputBuffer(outIdx)!!
                if (info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG != 0) {
                    info.size = 0
                }
                if (info.size > 0 && muxerLigado) {
                    buf.position(info.offset)
                    buf.limit(info.offset + info.size)
                    muxer.writeSampleData(trilha, buf, info)
                }
                codec.releaseOutputBuffer(outIdx, false)
                if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) {
                    fimSaida = true
                }
            }
        }
        entrada.close()
        codec.stop()
        codec.release()
        if (muxerLigado) muxer.stop()
        muxer.release()
    }

    private fun decodeToRaw(path: String, maxSeconds: Int, targetRate: Int, mono: Boolean): Map<String, Any> {
        val extractor = MediaExtractor()
        extractor.setDataSource(path)
        var track = -1
        var format: MediaFormat? = null
        for (i in 0 until extractor.trackCount) {
            val f = extractor.getTrackFormat(i)
            if (f.getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true) {
                track = i
                format = f
                break
            }
        }
        require(track >= 0 && format != null) { "nenhuma trilha de audio" }
        extractor.selectTrack(track)
        var sampleRate = format!!.getInteger(MediaFormat.KEY_SAMPLE_RATE)
        var channels = format.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
        var pcmFloat = false
        val codec = MediaCodec.createDecoderByType(format.getString(MediaFormat.KEY_MIME)!!)
        codec.configure(format, null, null, 0)
        codec.start()

        val pcm = ArrayList<FloatArray>()
        var totalFrames = 0
        val maxFrames = maxSeconds * sampleRate
        val info = MediaCodec.BufferInfo()
        var inputDone = false
        var outputDone = false
        while (!outputDone && totalFrames < maxFrames) {
            if (!inputDone) {
                val inIdx = codec.dequeueInputBuffer(10000)
                if (inIdx >= 0) {
                    val buf = codec.getInputBuffer(inIdx)!!
                    val size = extractor.readSampleData(buf, 0)
                    if (size < 0) {
                        codec.queueInputBuffer(inIdx, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                        inputDone = true
                    } else {
                        codec.queueInputBuffer(inIdx, 0, size, extractor.sampleTime, 0)
                        extractor.advance()
                    }
                }
            }
            val outIdx = codec.dequeueOutputBuffer(info, 10000)
            if (outIdx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                val f = codec.outputFormat
                if (f.containsKey(MediaFormat.KEY_SAMPLE_RATE))
                    sampleRate = f.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                if (f.containsKey(MediaFormat.KEY_CHANNEL_COUNT))
                    channels = f.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                if (f.containsKey(MediaFormat.KEY_PCM_ENCODING))
                    pcmFloat = f.getInteger(MediaFormat.KEY_PCM_ENCODING) ==
                        android.media.AudioFormat.ENCODING_PCM_FLOAT
            }
            if (outIdx >= 0) {
                if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) outputDone = true
                val buf = codec.getOutputBuffer(outIdx)!!
                buf.position(info.offset)
                buf.limit(info.offset + info.size)
                val frames: Int
                val chunk: FloatArray
                if (pcmFloat) {
                    val floats = buf.order(ByteOrder.LITTLE_ENDIAN).asFloatBuffer()
                    frames = floats.remaining() / channels
                    chunk = FloatArray(frames * 2)
                    for (i in 0 until frames) {
                        val l = floats.get(i * channels)
                        val r = if (channels > 1) floats.get(i * channels + 1) else l
                        chunk[i * 2] = l
                        chunk[i * 2 + 1] = r
                    }
                } else {
                    val shorts = buf.order(ByteOrder.LITTLE_ENDIAN).asShortBuffer()
                    frames = shorts.remaining() / channels
                    chunk = FloatArray(frames * 2)
                    for (i in 0 until frames) {
                        val l = shorts.get(i * channels) / 32768f
                        val r = if (channels > 1) shorts.get(i * channels + 1) / 32768f else l
                        chunk[i * 2] = l
                        chunk[i * 2 + 1] = r
                    }
                }
                pcm.add(chunk)
                totalFrames += frames
                codec.releaseOutputBuffer(outIdx, false)
            }
        }
        codec.stop()
        codec.release()
        extractor.release()

        val all = FloatArray(totalFrames * 2)
        var pos = 0
        for (c in pcm) {
            System.arraycopy(c, 0, all, pos, c.size)
            pos += c.size
        }
        val outFrames = (totalFrames.toDouble() * targetRate / sampleRate).toInt()
        val outCh = if (mono) 1 else 2
        val out = FloatArray(outFrames * outCh)
        for (i in 0 until outFrames) {
            val src = i.toDouble() * sampleRate / targetRate
            val i0 = src.toInt().coerceAtMost(totalFrames - 1)
            val i1 = (i0 + 1).coerceAtMost(totalFrames - 1)
            val frac = (src - i0).toFloat()
            if (mono) {
                val a = (all[i0 * 2] + all[i0 * 2 + 1]) / 2
                val b = (all[i1 * 2] + all[i1 * 2 + 1]) / 2
                out[i] = a * (1 - frac) + b * frac
            } else {
                for (ch in 0..1) {
                    out[i * 2 + ch] = all[i0 * 2 + ch] * (1 - frac) + all[i1 * 2 + ch] * frac
                }
            }
        }
        val file = File(cacheDir, "audio-$targetRate-$outCh-$maxSeconds.raw")
        FileOutputStream(file).use { fos ->
            val bb = ByteBuffer.allocate(out.size * 4).order(ByteOrder.LITTLE_ENDIAN)
            bb.asFloatBuffer().put(out)
            fos.write(bb.array())
        }
        return mapOf("path" to file.absolutePath, "frames" to outFrames)
    }
}
