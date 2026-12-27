package studio.folio.app;

import android.app.Instrumentation;
import android.content.Context;
import android.content.Intent;
import android.os.Build;
import android.os.SystemClock;
import android.util.Base64;
import androidx.test.ext.junit.runners.AndroidJUnit4;
import androidx.test.platform.app.InstrumentationRegistry;
import org.json.JSONObject;
import org.junit.Test;
import org.junit.runner.RunWith;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicReference;
import static org.junit.Assert.*;

/** Runs only on the disposable emulator, using a local silence-only PCM fixture.
 * No real microphone recording, account, permission modification, or user data. */
@RunWith(AndroidJUnit4.class)
public final class VoiceAudioInstrumentedTest {
  private final Instrumentation ins = InstrumentationRegistry.getInstrumentation();
  private final Context context = ins.getTargetContext();
  private JSONObject call(MainActivity activity, String method, JSONObject args) throws Exception {
    AtomicReference<String> result = new AtomicReference<>();
    AtomicReference<Exception> error = new AtomicReference<>();
    CountDownLatch replied = new CountDownLatch(1);
    ins.runOnMainSync(() -> {
      try { activity.voiceAudio.handle(method, args, value -> { result.set(value); replied.countDown(); }); }
      catch (Exception e) { error.set(e); replied.countDown(); }
    });
    assertTrue("Voice bridge callback", replied.await(8, TimeUnit.SECONDS));
    if (error.get() != null) throw error.get();
    JSONObject response = new JSONObject(result.get());
    assertFalse(response.optString("error"), response.has("error"));
    return response;
  }
  private static String silence() {
    int count = 8000 * 3; // three seconds of silence
    ByteBuffer data = ByteBuffer.allocate(44 + count * 2).order(ByteOrder.LITTLE_ENDIAN);
    data.put("RIFF".getBytes(java.nio.charset.StandardCharsets.US_ASCII)).putInt(36 + count * 2);
    data.put("WAVEfmt ".getBytes(java.nio.charset.StandardCharsets.US_ASCII)).putInt(16);
    data.putShort((short)1).putShort((short)1).putInt(8000).putInt(16000).putShort((short)2).putShort((short)16);
    data.put("data".getBytes(java.nio.charset.StandardCharsets.US_ASCII)).putInt(count * 2);
    return Base64.encodeToString(data.array(), Base64.NO_WRAP);
  }
  @Test public void actualLocalPlaybackAndTokenIsolation() throws Exception {
    assertTrue("Voice QA requires a disposable emulator", Build.FINGERPRINT.contains("generic") ||
      Build.FINGERPRINT.contains("sdk_gphone") || Build.MODEL.contains("sdk_gphone"));
    assertNull("Synthetic QA must not attach to an existing app", MainActivity.widgetHost.get());
    MainActivity activity = (MainActivity)ins.startActivitySync(new Intent(context, MainActivity.class).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
    final String token = "voice-ci";
    try {
      JSONObject session = new JSONObject().put("session", token);
      JSONObject capture = call(activity, "voiceCaptureStatus", session).getJSONObject("value");
      assertFalse(capture.getBoolean("recording"));
      assertFalse(capture.getBoolean("ready"));
      JSONObject playing = call(activity, "voiceLoadPlayback", new JSONObject().put("session", token).put("data", silence()).put("name", "qa.wav")).getJSONObject("value");
      assertTrue(playing.getBoolean("loaded"));
      assertTrue(playing.getInt("durationMs") >= 2900);
      call(activity, "voiceSetPlaying", new JSONObject().put("session", token).put("playing", false));
      assertFalse(call(activity,"voicePlaybackStatus",session).getJSONObject("value").getBoolean("playing"));
      call(activity,"voiceSeek",new JSONObject().put("session",token).put("positionMs",1200));
      call(activity,"voiceReleasePlayback",new JSONObject().put("session","other"));
      assertTrue(call(activity,"voicePlaybackStatus",session).getJSONObject("value").getBoolean("loaded"));
      call(activity,"voiceReleasePlayback",session);
      assertFalse(call(activity,"voicePlaybackStatus",session).getJSONObject("value").getBoolean("loaded"));
      assertEquals("audio/mp4", MainActivity.exportMime("record.m4a"));
    } finally {
      ins.runOnMainSync(activity::finish);
      // Let the actual host's onStop/onDestroy release the media objects before
      // another isolated native test opens its own widget fixture.
      long end = SystemClock.elapsedRealtime() + 5000;
      while (MainActivity.widgetHost.get() != null && SystemClock.elapsedRealtime() < end) SystemClock.sleep(50);
      assertNull("Host closed", MainActivity.widgetHost.get());
    }
  }
}
