package studio.folio.app;

import android.Manifest;
import android.content.pm.PackageManager;
import android.media.MediaPlayer;
import android.media.MediaRecorder;
import android.os.Build;
import android.os.SystemClock;
import android.util.Base64;
import io.flutter.plugin.common.BasicMessageChannel;
import org.json.JSONObject;
import java.io.*;

/** Local microphone capture and playback only; operations run on the host UI
 * thread. No service, background capture, network or exported temp files. */
final class VoiceAudio {
  static final int REQUEST_MIC = 0x564f;
  static final int LIMIT_BYTES = 25 * 1024 * 1024;
  private static final int MAX_MS = 20 * 60 * 1000;
  private static final java.util.concurrent.atomic.AtomicBoolean CACHE_SWEPT = new java.util.concurrent.atomic.AtomicBoolean();
  private final Runnable stopAtLimit = this::stopCapture;
  private final MainActivity host;
  private MediaRecorder recorder;
  private String captureToken;
  private File captureFile;
  private long captureStarted;
  private int capturedMs;
  private boolean ready, foreground = true;
  private BasicMessageChannel.Reply<String> pendingPermission;
  private String pendingToken;
  private MediaPlayer player;
  private File playFile;
  private String playToken;
  private boolean playbackCompleted;

  VoiceAudio(MainActivity host) { this.host = host; }
  private File dir() throws IOException {
    File dir = new File(host.getCacheDir(), "mango-voice");
    if (!dir.exists() && !dir.mkdirs()) throw new IOException("Voice cache unavailable.");
    return dir;
  }
  // The host is singleTop. Remove only files made by this component, never
  // the actual attachment store or other preview/cache files.
  void clearOldCache() {
    // Another Activity of this same process may still own an audio file.
    if (!CACHE_SWEPT.compareAndSet(false, true)) return;
    try {
      File[] files = dir().listFiles();
      if (files != null) for (File file : files) if (file.isFile()
          && (file.getName().startsWith("record-") || file.getName().startsWith("play-"))) file.delete();
    } catch (IOException ignored) { }
  }
  private static boolean same(String a, String b) { return a != null && a.equals(b); }
  private static String token(JSONObject args) throws Exception {
    String token = args.getString("session");
    if (!token.matches("[a-zA-Z0-9_-]{1,128}")) throw new IllegalArgumentException("Invalid voice session.");
    return token;
  }
  void handle(String method, JSONObject args, BasicMessageChannel.Reply<String> reply) throws Exception {
    final String token = token(args);
    switch (method) {
      case "voiceStartCapture": start(token, reply); return;
      case "voiceCaptureStatus": MainActivity.ok(reply, captureStatus(token)); return;
      case "voiceFinishCapture": MainActivity.ok(reply, finish(token)); return;
      case "voiceCancelCapture": cancel(token); MainActivity.ok(reply, true); return;
      case "voiceLoadPlayback": MainActivity.ok(reply, load(token, args.getString("data"), args.getString("name"))); return;
      case "voicePlaybackStatus": MainActivity.ok(reply, playbackStatus(token)); return;
      case "voiceSetPlaying": MainActivity.ok(reply, setPlaying(token, args.getBoolean("playing"))); return;
      case "voiceSeek": MainActivity.ok(reply, seek(token, args.getInt("positionMs"))); return;
      case "voiceReleasePlayback": if (same(playToken, token)) releasePlayer(); MainActivity.ok(reply, true); return;
      default: throw new UnsupportedOperationException("Unknown audio operation.");
    }
  }
  private void start(String token, BasicMessageChannel.Reply<String> reply) throws Exception {
    if (!foreground || host.isFinishing()) throw new IllegalStateException("Recording requires an open note.");
    if (pendingPermission != null || recorder != null || captureToken != null) throw new IllegalStateException("Another recording is active.");
    if (host.checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
      pendingPermission = reply;
      pendingToken = token;
      try { host.requestPermissions(new String[]{Manifest.permission.RECORD_AUDIO}, REQUEST_MIC); }
      catch (Exception e) { pendingPermission = null; pendingToken = null; throw e; }
      return;
    }
    begin(token);
    MainActivity.ok(reply, true);
  }
  void onPermissionResult(int requestCode, int[] grants) {
    if (requestCode != REQUEST_MIC || pendingPermission == null) return;
    BasicMessageChannel.Reply<String> reply = pendingPermission;
    String token = pendingToken;
    pendingPermission = null;
    pendingToken = null;
    if (grants.length == 0 || grants[0] != PackageManager.PERMISSION_GRANTED || !foreground) {
      MainActivity.ok(reply, false); return;
    }
    try { begin(token); MainActivity.ok(reply, true); }
    catch (Exception e) { MainActivity.fail(reply, e); }
  }
  @SuppressWarnings("deprecation")
  private void begin(String token) throws Exception {
    if (!foreground || host.isFinishing()) throw new IllegalStateException("Recording requires an open note.");
    releasePlayer();
    captureFile = File.createTempFile("record-", ".m4a", dir());
    captureToken = token;
    capturedMs = 0; ready = false;
    final MediaRecorder next = Build.VERSION.SDK_INT >= Build.VERSION_CODES.S ? new MediaRecorder(host) : new MediaRecorder();
    recorder = next;
    try {
      next.setAudioSource(MediaRecorder.AudioSource.MIC);
      next.setOutputFormat(MediaRecorder.OutputFormat.MPEG_4);
      next.setAudioEncoder(MediaRecorder.AudioEncoder.AAC);
      next.setAudioChannels(1);
      next.setAudioSamplingRate(44100);
      next.setAudioEncodingBitRate(64000);
      // Explicitly stop below the native safety cap, while the muxer is
      // still in its RECORDING state. Some devices auto-stop at the cap.
      next.setMaxDuration(MAX_MS + 30000);
      // Leave space for the muxer's final metadata.
      next.setMaxFileSize(LIMIT_BYTES - 128 * 1024);
      next.setOutputFile(captureFile.getAbsolutePath());
      next.setOnInfoListener((mr, what, extra) -> {
        if (recorder == mr && (what == MediaRecorder.MEDIA_RECORDER_INFO_MAX_DURATION_REACHED
            || what == MediaRecorder.MEDIA_RECORDER_INFO_MAX_FILESIZE_REACHED)) stopCapture();
      });
      next.setOnErrorListener((mr, what, extra) -> { if (recorder == mr) { discardCapture(); } });
      next.prepare();
      next.start();
      captureStarted = SystemClock.elapsedRealtime();
      host.handler.postDelayed(stopAtLimit, MAX_MS);
    } catch (Exception e) { discardCapture(); throw e; }
  }
  private int elapsed() { return recorder != null ? (int)Math.min(MAX_MS, Math.max(0, SystemClock.elapsedRealtime() - captureStarted)) : capturedMs; }
  // Retain a finalized partial recording after interruption. Saving requires
  // explicit confirmation in the note; the microphone is no longer active.
  private void stopCapture() {
    host.handler.removeCallbacks(stopAtLimit);
    MediaRecorder current = recorder;
    if (current == null) return;
    capturedMs = elapsed();
    recorder = null;
    try {
      current.stop();
      ready = captureFile != null && captureFile.length() > 0 && captureFile.length() <= LIMIT_BYTES;
    } catch (Exception e) { ready = false; }
    finally { try { current.release(); } catch (Exception ignored) {} }
    if (!ready) discardCapture();
  }
  private void discardCapture() {
    host.handler.removeCallbacks(stopAtLimit);
    MediaRecorder current = recorder;
    recorder = null;
    if (current != null) {
      try { current.stop(); } catch (Exception ignored) {}
      try { current.release(); } catch (Exception ignored) {}
    }
    if (captureFile != null) captureFile.delete();
    captureFile = null; captureToken = null; capturedMs = 0; ready = false;
  }
  private void cancel(String token) {
    if (same(pendingToken, token)) {
      BasicMessageChannel.Reply<String> reply = pendingPermission;
      pendingPermission = null; pendingToken = null;
      if (reply != null) MainActivity.ok(reply, false);
    }
    if (same(captureToken, token)) discardCapture();
  }
  static double normalizedAmplitude(int peak) {
    return Math.max(0d, Math.min(1d, peak / 32767d));
  }
  private JSONObject captureStatus(String token) throws Exception {
    boolean owns = same(captureToken, token);
    JSONObject state = new JSONObject().put("recording", owns && recorder != null)
        .put("ready", owns && ready).put("durationMs", owns ? elapsed() : 0);
    // MediaRecorder already owns the microphone. Only poll the peak from its
    // exact current foreground session; no parallel audio input or reused peak.
    if (owns && recorder != null && foreground && host.hasWindowFocus()) {
      try { state.put("amplitude", normalizedAmplitude(recorder.getMaxAmplitude())); }
      catch (RuntimeException ignored) { /* Platform/recorder unavailable; omit sample. */ }
    }
    return state;
  }
  private Object finish(String token) throws Exception {
    if (!same(captureToken, token)) return null;
    stopCapture();
    if (!ready || captureFile == null) return null;
    try {
      byte[] bytes = readBounded(captureFile);
      int duration = capturedMs;
      // Duration from actual local container; fall back only if metadata isn't available.
      android.media.MediaMetadataRetriever mmr = new android.media.MediaMetadataRetriever();
      try {
        mmr.setDataSource(captureFile.getAbsolutePath());
        String raw = mmr.extractMetadata(android.media.MediaMetadataRetriever.METADATA_KEY_DURATION);
        if (raw != null) duration = Integer.parseInt(raw);
      } catch (Exception ignored) {} finally { try { mmr.release(); } catch (Exception ignored) {} }
      if (duration <= 0) return null;
      return new JSONObject().put("data", Base64.encodeToString(bytes, Base64.NO_WRAP)).put("durationMs", duration);
    } finally { discardCapture(); }
  }
  private static byte[] readBounded(File file) throws IOException {
    if (file.length() <= 0 || file.length() > LIMIT_BYTES) throw new IOException("Invalid audio size.");
    try (InputStream input = new FileInputStream(file); ByteArrayOutputStream out = new ByteArrayOutputStream()) {
      byte[] buffer = new byte[16384]; int n;
      while ((n = input.read(buffer)) != -1) { if (out.size() + n > LIMIT_BYTES) throw new IOException("Audio too large."); out.write(buffer, 0, n); }
      return out.toByteArray();
    }
  }
  private String extension(String name) throws IOException {
    String lower = name.toLowerCase(java.util.Locale.ROOT);
    for (String ext : new String[]{".m4a", ".mp3", ".wav", ".ogg"}) if (lower.endsWith(ext)) return ext;
    throw new IOException("Unsupported audio type.");
  }
  private JSONObject load(String token, String data, String name) throws Exception {
    if (!foreground || recorder != null || pendingPermission != null) throw new IllegalStateException("Audio unavailable while recording.");
    if (data.length() > 35 * 1024 * 1024) throw new IOException("Audio too large.");
    byte[] bytes = Base64.decode(data, Base64.DEFAULT);
    if (bytes.length == 0 || bytes.length > LIMIT_BYTES) throw new IOException("Invalid audio size.");
    releasePlayer();
    playFile = File.createTempFile("play-", extension(name), dir());
    try {
      try (OutputStream out = new FileOutputStream(playFile)) { out.write(bytes); }
      MediaPlayer next = new MediaPlayer();
      player = next; playToken = token; playbackCompleted = false;
      next.setAudioAttributes(new android.media.AudioAttributes.Builder()
          .setUsage(android.media.AudioAttributes.USAGE_MEDIA).setContentType(android.media.AudioAttributes.CONTENT_TYPE_SPEECH).build());
      next.setDataSource(playFile.getAbsolutePath());
      next.setOnCompletionListener(mp -> { if (player == mp) playbackCompleted = true; });
      next.setOnErrorListener((mp, what, extra) -> { if (player == mp) releasePlayer(); return true; });
      next.prepare(); next.start();
      return playbackStatus(token);
    } catch (Exception e) { releasePlayer(); throw e; }
  }
  private JSONObject playbackStatus(String token) throws Exception {
    boolean owns = same(playToken, token) && player != null;
    return new JSONObject().put("loaded", owns).put("playing", owns && player.isPlaying())
        .put("positionMs", owns ? playbackCompleted ? player.getDuration() : player.getCurrentPosition() : 0)
        .put("durationMs", owns ? player.getDuration() : 0);
  }
  private JSONObject setPlaying(String token, boolean playing) throws Exception {
    if (same(playToken, token) && player != null) {
      if (playing && foreground) { if (playbackCompleted) { player.seekTo(0); playbackCompleted = false; } player.start(); }
      else if (player.isPlaying()) player.pause();
    }
    return playbackStatus(token);
  }
  private JSONObject seek(String token, int position) throws Exception {
    if (same(playToken, token) && player != null) {
      player.seekTo(Math.min(player.getDuration(), Math.max(0, position)));
      playbackCompleted = false;
    }
    return playbackStatus(token);
  }
  private void releasePlayer() {
    MediaPlayer current = player; player = null; playToken = null; playbackCompleted = false;
    if (current != null) { try { current.release(); } catch (Exception ignored) {} }
    if (playFile != null) playFile.delete();
    playFile = null;
  }
  void onStart() { foreground = true; }
  void onStop() { foreground = false; stopCapture(); releasePlayer(); }
  void close() {
    onStop();
    if (pendingPermission != null) MainActivity.ok(pendingPermission, false);
    pendingPermission = null; pendingToken = null;
    discardCapture(); releasePlayer();
  }
}
