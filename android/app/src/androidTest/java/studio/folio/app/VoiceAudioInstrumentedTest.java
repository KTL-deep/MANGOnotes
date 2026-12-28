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
import org.junit.Assume;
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
  @Test public void amplitudeNormalizationIsFiniteAndBounded() {
    assertEquals(0d, VoiceAudio.normalizedAmplitude(-1), 0d);
    assertEquals(0d, VoiceAudio.normalizedAmplitude(0), 0d);
    assertEquals(16384d/32767d, VoiceAudio.normalizedAmplitude(16384), 1e-12);
    assertEquals(1d, VoiceAudio.normalizedAmplitude(32767), 0d);
    assertEquals(1d, VoiceAudio.normalizedAmplitude(Integer.MAX_VALUE), 0d);
  }

  /** Optional real MediaRecorder on a disposable emulator with explicitly
   * pre-granted synthetic audio permission. Never asks a real device for mic. */
  @Test public void actualForegroundCaptureAmplitudeAndStaleIsolationWhenAvailable() throws Exception {
    Assume.assumeTrue("Synthetic emulator only",Build.FINGERPRINT.contains("generic") ||
      Build.FINGERPRINT.contains("sdk_gphone") || Build.MODEL.contains("sdk_gphone"));
    Assume.assumeTrue("Synthetic microphone permission not pre-granted",
      context.checkSelfPermission(android.Manifest.permission.RECORD_AUDIO)==android.content.pm.PackageManager.PERMISSION_GRANTED);
    assertNull("No existing repository for synthetic capture test",MainActivity.widgetHost.get());
    MainActivity activity=(MainActivity)ins.startActivitySync(new Intent(context,MainActivity.class).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
    JSONObject session=new JSONObject().put("session","voice-amplitude-ci");
    JSONObject other=new JSONObject().put("session","voice-amplitude-stale");
    try {
      long limit=SystemClock.elapsedRealtime()+5000;
      while(!activity.hasWindowFocus()&&SystemClock.elapsedRealtime()<limit) SystemClock.sleep(50);
      Assume.assumeTrue("Synthetic foreground window unavailable",activity.hasWindowFocus());
      try {
        Assume.assumeTrue("Emulator capture unavailable",call(activity,"voiceStartCapture",session).getBoolean("value"));
      } catch(Exception failure) { Assume.assumeNoException("Emulator MediaRecorder unavailable",failure); }
      boolean sampled=false;
      for(int i=0;i<5;i++) {
        SystemClock.sleep(200);
        JSONObject live=call(activity,"voiceCaptureStatus",session).getJSONObject("value");
        assertTrue("Actual emulator capture remains active",live.getBoolean("recording"));
        if(live.has("amplitude")) {
          double peak=live.getDouble("amplitude");
          assertTrue("Finite normalized microphone peak",Double.isFinite(peak)&&peak>=0d&&peak<=1d);
          sampled=true;
        }
        JSONObject stale=call(activity,"voiceCaptureStatus",other).getJSONObject("value");
        assertFalse(stale.getBoolean("recording"));
        assertFalse("Stale session cannot read microphone peak",stale.has("amplitude"));
      }
      assertTrue("Active focused recorder returned an actual normalized peak",sampled);
      // Actual background transition stops the native recording; do not save it.
      ins.runOnMainSync(()->activity.moveTaskToBack(true));
      long stoppedBy=SystemClock.elapsedRealtime()+5000;
      JSONObject stopped;
      do {
        SystemClock.sleep(100);
        stopped=call(activity,"voiceCaptureStatus",session).getJSONObject("value");
      } while(stopped.getBoolean("recording")&&SystemClock.elapsedRealtime()<stoppedBy);
      assertFalse(stopped.getBoolean("recording"));
      assertFalse("Stopped/background capture has no peak",stopped.has("amplitude"));
      call(activity,"voiceCancelCapture",session);
      assertFalse(call(activity,"voiceCaptureStatus",session).getJSONObject("value").has("amplitude"));
    } finally {
      try { call(activity,"voiceCancelCapture",session); } finally {
        ins.runOnMainSync(activity::finishAndRemoveTask);
        long end=SystemClock.elapsedRealtime()+5000;
        while(MainActivity.widgetHost.get()!=null&&SystemClock.elapsedRealtime()<end) SystemClock.sleep(50);
        assertNull("Synthetic capture host closed",MainActivity.widgetHost.get());
      }
    }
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
      assertFalse("Inactive microphone has no amplitude",capture.has("amplitude"));
      assertFalse(call(activity,"voiceCaptureStatus",new JSONObject().put("session","stale")).getJSONObject("value").has("amplitude"));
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
