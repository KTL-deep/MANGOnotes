// SPDX-License-Identifier: GPL-3.0-or-later
package studio.folio.app;

import android.media.AudioFormat;
import android.media.MediaCodec;
import android.media.MediaExtractor;
import android.media.MediaFormat;
import android.os.SystemClock;
import android.util.Base64;
import io.flutter.plugin.common.BasicMessageChannel;
import org.json.JSONObject;
import java.io.*;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.atomic.AtomicBoolean;

/** Bounded, cancellable conversion of an existing local voice-note AAC/M4A
 * attachment to signed 16-bit mono 16 kHz WAV. No network, microphone,
 * external storage, model or transcript operations in this platform bridge. */
final class SpeechAudio {
  static final int LIMIT_BYTES = 25 * 1024 * 1024;
  static final int RATE = 16000, MAX_SAMPLES = RATE * 60 * 20;
  private static final long MAX_US = 20L * 60 * 1000000;
  private static final AtomicBoolean SWEPT = new AtomicBoolean();
  private final MainActivity host;
  private final ExecutorService worker = Executors.newSingleThreadExecutor();
  private Job job;
  private boolean closed;
  private static final class Job {
    final String token;
    volatile boolean cancelled;
    boolean decoding = true;
    volatile String stage = "input";
    File wav;
    Job(String token) { this.token = token; }
  }

  SpeechAudio(MainActivity activity) { host = activity; }
  private File dir() throws IOException {
    File path = new File(host.getCacheDir(), "mango-asr");
    if (!path.isDirectory() && !path.mkdirs()) throw new IOException("Recognition cache unavailable.");
    return path;
  }
  void clearOldCache() {
    if (!SWEPT.compareAndSet(false, true)) return;
    try {
      File[] files = dir().listFiles();
      if (files != null) for (File file : files)
        if (file.isFile() && file.getName().startsWith("speech-")) file.delete();
    } catch (IOException ignored) {}
  }
  private String libraryPath() {
    File library = new File(host.getApplicationInfo().nativeLibraryDir, "libtinyasr.so");
    return library.isFile() ? library.getAbsolutePath() : null;
  }
  private static String token(JSONObject args) throws Exception {
    String value = args.getString("session");
    if (!value.matches("[a-zA-Z0-9_-]{1,128}")) throw new IllegalArgumentException("Invalid recognition session.");
    return value;
  }
  synchronized void handle(String method, JSONObject args, BasicMessageChannel.Reply<String> reply) throws Exception {
    if ("asrLibraryPath".equals(method)) { MainActivity.ok(reply, libraryPath()); return; }
    String token = token(args);
    switch (method) {
      case "asrCancel":
        if (job != null && job.token.equals(token)) job.cancelled = true;
        MainActivity.ok(reply, true); return;
      case "asrRelease":
        if (job != null && job.token.equals(token)) {
          job.cancelled = true;
          if (!job.decoding) { delete(job.wav); job = null; }
        }
        MainActivity.ok(reply, true); return;
      case "asrDecode":
        if (closed || libraryPath() == null) throw new IllegalStateException("Recognition unavailable.");
        if (job != null) throw new IllegalStateException("Another recognition is active.");
        String data = args.getString("data");
        if (data.isEmpty() || data.length() > ((LIMIT_BYTES + 2L) / 3) * 4)
          throw new IllegalArgumentException("Audio exceeds limit.");
        Job next = new Job(token);
        job = next;
        try { worker.submit(() -> prepare(next, data, reply)); }
        catch (RuntimeException e) { job = null; throw e; }
        return;
      default: throw new UnsupportedOperationException("Unknown recognition operation.");
    }
  }
  private static void delete(File file) { if (file != null) file.delete(); }
  private static void check(Job next) throws IOException {
    if (next.cancelled || Thread.currentThread().isInterrupted()) throw new IOException("Recognition cancelled.");
  }
  private void prepare(Job next, String encoded, BasicMessageChannel.Reply<String> reply) {
    File input = null, output = null;
    Exception failure = null;
    try {
      check(next);
      // Decode only on the background worker and only after the encoded bound.
      byte[] bytes = Base64.decode(encoded, Base64.NO_WRAP);
      if (bytes.length == 0 || bytes.length > LIMIT_BYTES) throw new IOException("Audio exceeds limit.");
      input = File.createTempFile("speech-", ".m4a", dir());
      try (FileOutputStream stream = new FileOutputStream(input)) { stream.write(bytes); }
      bytes = null;
      check(next);
      output = File.createTempFile("speech-", ".wav", dir());
      decode(input, output, next);
      check(next);
    } catch (Exception e) { failure = e; }
    finally { delete(input); }
    final File result = output;
    final Exception error = failure;
    // Keep an active job while the callback is pending; a concurrent cancel
    // or release flips the same flag, which the UI callback rechecks.
    host.handler.post(() -> {
      synchronized (SpeechAudio.this) {
        next.decoding = false;
        if (job != next || closed || next.cancelled || error != null) {
          delete(result);
          if (job == next) job = null;
          // Do not return MediaCodec/extractor paths, raw messages or audio.
          String diagnosis = error == null ? "" : " [" + next.stage + "/" +
              error.getClass().getSimpleName() +
              (error instanceof MediaCodec.CodecException ?
                  "/" + ((MediaCodec.CodecException) error).getErrorCode() : "") + "]";
          MainActivity.fail(reply, new IOException(next.cancelled || closed ? "Recognition cancelled." :
              "Audio decode failed." + diagnosis));
          return;
        }
        next.wav = result;
        try { MainActivity.ok(reply, new JSONObject().put("path", result.getAbsolutePath())); }
        catch (Exception e) { delete(result); job = null; MainActivity.fail(reply, new IOException("Audio decode failed.")); }
      }
    });
  }
  synchronized void close() {
    closed = true;
    if (job != null) {
      job.cancelled = true;
      if (!job.decoding) { delete(job.wav); job = null; }
    }
    worker.shutdownNow();
  }

  private static void decode(File input, File output, Job next) throws Exception {
    MediaExtractor extractor = new MediaExtractor();
    MediaCodec codec = null;
    try (RandomAccessFile wav = new RandomAccessFile(output, "rw")) {
      next.stage = "extractor";
      extractor.setDataSource(input.getAbsolutePath());
      MediaFormat format = null;
      for (int i = 0; i < extractor.getTrackCount(); i++) {
        MediaFormat candidate = extractor.getTrackFormat(i);
        String mime = candidate.getString(MediaFormat.KEY_MIME);
        if ("audio/mp4a-latm".equals(mime)) { extractor.selectTrack(i); format = candidate; break; }
      }
      if (format == null) throw new IOException("Unsupported voice note.");
      long expectedUs = format.containsKey(MediaFormat.KEY_DURATION) ? format.getLong(MediaFormat.KEY_DURATION) : 0;
      if (expectedUs > MAX_US) throw new IOException("Recording exceeds length limit.");
      // Explicitly rewind the chosen track before the very first AAC access
      // unit. Some extractors' initial state is not the first sync sample.
      extractor.seekTo(0, MediaExtractor.SEEK_TO_PREVIOUS_SYNC);
      next.stage = "configure";
      // Pass only the AAC decoder parameters, not container edit-list
      // metadata (encoder delay/padding, duration, seek hints). Extractor
      // already resolves the timeline; forwarding its trim keys can make
      // codec implementations discard the same samples a second time.
      // Older AOSP MPEG4Extractor versions also computed AAC encoder delay
      // using movie rather than audio-track time scale; keep the priming PCM
      // instead of accepting buggy container-derived delay values.
      MediaFormat decoderFormat = MediaFormat.createAudioFormat(
          format.getString(MediaFormat.KEY_MIME),
          format.getInteger(MediaFormat.KEY_SAMPLE_RATE),
          format.getInteger(MediaFormat.KEY_CHANNEL_COUNT));
      for (int i = 0; i < 4; ++i) {
        String key = "csd-" + i;
        if (format.containsKey(key)) {
          ByteBuffer csd = format.getByteBuffer(key);
          if (csd != null) decoderFormat.setByteBuffer(key, csd.duplicate());
        }
      }
      if (format.containsKey(MediaFormat.KEY_AAC_PROFILE))
        decoderFormat.setInteger(MediaFormat.KEY_AAC_PROFILE, format.getInteger(MediaFormat.KEY_AAC_PROFILE));
      decoderFormat.setInteger(MediaFormat.KEY_PCM_ENCODING, AudioFormat.ENCODING_PCM_16BIT);
      codec = MediaCodec.createDecoderByType(decoderFormat.getString(MediaFormat.KEY_MIME));
      codec.configure(decoderFormat, null, null, 0);
      codec.start();
      wav.setLength(0);
      wav.write(new byte[44]);
      // A byte buffer keeps I/O bounded; flushing to file in blocks also
      // avoids one disk write per sample.
      Writer writer = new Writer(wav);
      Resampler resampler = null;
      boolean inputEnded = false, outputEnded = false;
      MediaCodec.BufferInfo info = new MediaCodec.BufferInfo();
      long progress = SystemClock.elapsedRealtime();
      long shift = Long.MIN_VALUE, lastTime = 0;
      int rate = 0, channels = 0, encoding = 0;
      while (!outputEnded) {
        check(next);
        if (SystemClock.elapsedRealtime() - progress > 15000)
          throw new IOException("Audio decoder stalled.");
        if (!inputEnded) {
          next.stage = "input-buffer";
          int index = codec.dequeueInputBuffer(10000);
          if (index >= 0) {
            ByteBuffer data = codec.getInputBuffer(index);
            if (data == null) throw new IOException("Audio decoder lacks buffer.");
            data.clear();
            int count = extractor.readSampleData(data, 0);
            if (count < 0) {
              codec.queueInputBuffer(index, 0, 0, lastTime, MediaCodec.BUFFER_FLAG_END_OF_STREAM);
              inputEnded = true;
            } else {
              long time = extractor.getSampleTime();
              // A valid first AAC packet can have negative presentation
              // time because of encoder priming (e.g. -64ms). It still
              // contains a complete access unit and must reach the decoder.
              next.stage = "sample-time";
              if (time < -250000 || time > MAX_US || count > data.capacity())
                throw new IOException("Recording exceeds length limit.");
              if (shift == Long.MIN_VALUE) shift = Math.min(0L, time);
              long normalized = time - shift;
              if (normalized < 0) normalized = 0;
              lastTime = normalized;
              codec.queueInputBuffer(index, 0, count, normalized, 0);
              extractor.advance();
            }
            progress = SystemClock.elapsedRealtime();
          }
        }
        next.stage = "output-buffer";
        int index = codec.dequeueOutputBuffer(info, 10000);
        if (index == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
          next.stage = "pcm-format";
          MediaFormat decoded = codec.getOutputFormat();
          int newRate = decoded.getInteger(MediaFormat.KEY_SAMPLE_RATE);
          int newChannels = decoded.getInteger(MediaFormat.KEY_CHANNEL_COUNT);
          int newEncoding = decoded.containsKey(MediaFormat.KEY_PCM_ENCODING)
              ? decoded.getInteger(MediaFormat.KEY_PCM_ENCODING) : AudioFormat.ENCODING_PCM_16BIT;
          if (newRate < 8000 || newRate > 192000 || newChannels < 1 || newChannels > 2 ||
              (newEncoding != AudioFormat.ENCODING_PCM_16BIT && newEncoding != AudioFormat.ENCODING_PCM_FLOAT))
            throw new IOException("Unsupported PCM format.");
          if (resampler != null && (newRate != rate || newChannels != channels || newEncoding != encoding))
            throw new IOException("Audio format changed during decode.");
          rate = newRate; channels = newChannels; encoding = newEncoding;
          if (resampler == null) resampler = new Resampler(rate, writer);
          progress = SystemClock.elapsedRealtime();
        } else if (index >= 0) {
          try {
            if (info.size > 0) {
              next.stage = "pcm-data";
              ByteBuffer data = codec.getOutputBuffer(index);
              if (data == null || resampler == null || info.offset < 0 || info.size < 0 ||
                  (long) info.offset + info.size > data.capacity())
                throw new IOException("Invalid PCM buffer.");
              data.clear(); data.position(info.offset); data.limit(info.offset + info.size);
              data.order(ByteOrder.LITTLE_ENDIAN);
              int width = encoding == AudioFormat.ENCODING_PCM_FLOAT ? 4 : 2;
              int frame = channels * width;
              if (info.size % frame != 0) throw new IOException("Truncated PCM frame.");
              int frames = 0;
              while (data.remaining() >= frame) {
                if ((frames++ & 2047) == 0) check(next);
                double sum = 0;
                for (int ch = 0; ch < channels; ch++) {
                  if (width == 2) sum += data.getShort() / 32768.0;
                  else {
                    float sample = data.getFloat();
                    if (!Float.isFinite(sample)) throw new IOException("Invalid PCM sample.");
                    sum += Math.max(-1, Math.min(1, sample));
                  }
                }
                resampler.push(sum / channels);
              }
            }
            outputEnded = (info.flags & MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0;
            progress = SystemClock.elapsedRealtime();
          } finally { codec.releaseOutputBuffer(index, false); }
        }
      }
      next.stage = "pcm-length";
      if (resampler == null || writer.samples == 0) throw new IOException("No decoded speech.");
      // Fail closed on materially shortened output rather than quietly
      // transcribing a truncated recording. Allow bounded timestamp/priming
      // rounding, without padding synthetic samples or changing the audio.
      long actualUs = writer.samples * 1000000L / RATE;
      if (expectedUs > 0 && actualUs + 300000L < expectedUs)
        throw new IOException("Decoded recording is incomplete.");
      writer.flush();
      int size = writer.samples * 2;
      ByteBuffer header = ByteBuffer.allocate(44).order(ByteOrder.LITTLE_ENDIAN);
      header.put(new byte[]{'R','I','F','F'}).putInt(size + 36);
      header.put(new byte[]{'W','A','V','E','f','m','t',' '}).putInt(16);
      header.putShort((short) 1).putShort((short) 1).putInt(RATE).putInt(RATE * 2);
      header.putShort((short) 2).putShort((short) 16);
      header.put(new byte[]{'d','a','t','a'}).putInt(size);
      wav.seek(0); wav.write(header.array()); wav.setLength(44L + size);
    } finally {
      if (codec != null) {
        try { codec.stop(); } catch (RuntimeException ignored) {}
        codec.release();
      }
      extractor.release();
    }
  }

  /** Exact integer-ratio weighted box resampling; keeps fractional bucket
   * state across buffers and averages stereo before resampling. */
  private static final class Resampler {
    final int inputRate;
    final Writer writer;
    int units;
    double sum;
    Resampler(int rate, Writer writer) { inputRate = rate; this.writer = writer; }
    void push(double value) throws IOException {
      int remaining = RATE;
      while (remaining > 0) {
        int n = Math.min(inputRate - units, remaining);
        sum += value * n; units += n; remaining -= n;
        if (units == inputRate) {
          writer.push(sum / inputRate);
          units = 0; sum = 0;
        }
      }
    }
  }
  private static final class Writer {
    final RandomAccessFile file;
    final byte[] bytes = new byte[16384];
    int used, samples;
    Writer(RandomAccessFile file) { this.file = file; }
    void push(double value) throws IOException {
      if (samples >= MAX_SAMPLES) throw new IOException("Recording exceeds length limit.");
      int pcm = (int) Math.round(Math.max(-1, Math.min(32767.0 / 32768.0, value)) * 32768.0);
      bytes[used++] = (byte) pcm; bytes[used++] = (byte) (pcm >> 8); samples++;
      if (used == bytes.length) flush();
    }
    void flush() throws IOException { if (used > 0) { file.write(bytes, 0, used); used = 0; } }
  }
}
