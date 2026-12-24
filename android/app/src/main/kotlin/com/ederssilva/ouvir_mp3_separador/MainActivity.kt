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
import com.yausername.youtubedl_android.YoutubeDL
import com.yausername.youtubedl_android.YoutubeDLRequest
import com.yausername.ffmpeg.FFmpeg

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
                } else if (call.method == "youtube") {
                    val url = call.argument<String>("url")!!
                    val pasta = call.argument<String>("pasta")!!
                    thread {
                        try {
                            val velho = File(applicationContext.noBackupFilesDir,
                                "youtubedl-android")
                            val marca = File(velho, "python311.ok")
                            if (!marca.exists()) {
                                velho.deleteRecursively()
                                velho.mkdirs()
                                marca.writeText("ok")
                            }
                            YoutubeDL.getInstance().init(applicationContext)
                            FFmpeg.getInstance().init(applicationContext)
                            try {
                                YoutubeDL.getInstance().updateYoutubeDL(applicationContext, YoutubeDL.UpdateChannel.STABLE)
                            } catch (e: Exception) { }
                            val info = YoutubeDL.getInstance().getInfo(url)
                            val req = YoutubeDLRequest(url)
                            req.addOption("-x")
                            req.addOption("--audio-format", "mp3")
                            req.addOption("--audio-quality", "192K")
                            req.addOption("--no-playlist")
                            req.addOption("-o", "$pasta/musica.%(ext)s")
                            YoutubeDL.getInstance().execute(req)
                            runOnUiThread {
                                result.success(info.title ?: "Do YouTube")
                            }
                        } catch (e: Exception) {
                            runOnUiThread {
                                result.error("youtube", e.message, null)
                            }
                        }
                    }
                } else if (call.method == "converterMp3") {
                    val entrada = call.argument<String>("entrada")!!
                    val saida = call.argument<String>("saida")!!
                    thread {
                        try {
                            FFmpeg.getInstance().init(applicationContext)
                            // a lib so expoe init; o binario extraido fica na
                            // pasta do youtubedl-android — procura e roda direto
                            val base = File(applicationContext.noBackupFilesDir,
                                "youtubedl-android")
                            val bin = base.walkTopDown().firstOrNull {
                                it.isFile && (it.name == "ffmpeg" ||
                                    it.name == "libffmpeg.so")
                            } ?: throw Exception("ffmpeg nao encontrado")
                            bin.setExecutable(true)
                            // copia leve so pro envio: 192k estereo 44.1k
                            val pb = ProcessBuilder(bin.absolutePath,
                                "-y", "-i", entrada, "-vn",
                                "-ac", "2", "-ar", "44100",
                                "-b:a", "192k", saida)
                            pb.environment()["LD_LIBRARY_PATH"] =
                                bin.parentFile?.absolutePath ?: ""
                            pb.redirectErrorStream(true)
                            val proc = pb.start()
                            proc.inputStream.readBytes()
                            val rc = proc.waitFor()
                            if (rc != 0 || !File(saida).exists()) {
                                throw Exception("ffmpeg rc=$rc")
                            }
                            runOnUiThread { result.success(true) }
                        } catch (e: Exception) {
                            runOnUiThread {
                                result.error("converterMp3", e.message, null)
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
