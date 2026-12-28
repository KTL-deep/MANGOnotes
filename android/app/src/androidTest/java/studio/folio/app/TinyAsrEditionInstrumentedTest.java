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
import org.junit.Assume;
import org.junit.Test;
import org.junit.runner.RunWith;
import java.io.*;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicReference;
import static org.junit.Assert.*;

/** Actual AAC decoder and native edition boundary, on disposable CI emulators. */
@RunWith(AndroidJUnit4.class)
public final class TinyAsrEditionInstrumentedTest {
  private final Instrumentation ins = InstrumentationRegistry.getInstrumentation();
  private final Context target = ins.getTargetContext();
  private boolean flag(String name) { return "true".equals(InstrumentationRegistry.getArguments().getString(name)); }
  private MainActivity start() {
    assertTrue("Disposable emulator only", Build.FINGERPRINT.contains("generic") ||
        Build.FINGERPRINT.contains("sdk_gphone") || Build.MODEL.contains("sdk_gphone"));
    return (MainActivity) ins.startActivitySync(new Intent(target,MainActivity.class).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
  }
  private JSONObject call(MainActivity activity, String method, JSONObject args) throws Exception {
    AtomicReference<String> result = new AtomicReference<>();
    AtomicReference<Exception> error = new AtomicReference<>();
    CountDownLatch replied = new CountDownLatch(1);
    ins.runOnMainSync(() -> {
      try { activity.speechAudio.handle(method,args,value->{result.set(value);replied.countDown();}); }
      catch (Exception e) { error.set(e);replied.countDown(); }
    });
    assertTrue("Native ASR bridge reply",replied.await(60,TimeUnit.SECONDS));
    if (error.get()!=null) throw error.get();
    return new JSONObject(result.get());
  }
  @Test public void standardExcludesVoiceEngine() throws Exception {
    Assume.assumeTrue(flag("mangoStandardEdition"));
    MainActivity host = start();
    try {
      try {
        target.getClassLoader().loadClass("com.google.android.gms.auth.api.identity.AuthorizationClient");
        fail("GMS code present in Mango");
      } catch (ClassNotFoundException expected) { /* archived */ }
      assertFalse(host.googleDriveAuth.available());
      assertTrue(call(host,"asrLibraryPath",new JSONObject()).isNull("value"));
      assertFalse(new File(target.getApplicationInfo().nativeLibraryDir,"libtinyasr.so").exists());
    } finally { ins.runOnMainSync(host::finish); }
  }
  @Test public void speechDecodesExistingM4aAndExcludesGms() throws Exception {
    Assume.assumeTrue(flag("mangoSpeechEdition"));
    MainActivity host = start();
    try {
      try {
        target.getClassLoader().loadClass("com.google.android.gms.auth.api.identity.AuthorizationClient");
        fail("GMS code present in Mango Voice");
      } catch (ClassNotFoundException expected) {}
      assertFalse(host.googleDriveAuth.available());
      String path=call(host,"asrLibraryPath",new JSONObject()).getString("value");
      assertTrue(new File(path).isFile());
      for (String language : new String[]{"english","russian","ukrainian"}) {
      ByteArrayOutputStream data=new ByteArrayOutputStream();
      try(InputStream input=ins.getContext().getAssets().open("tinyasr-"+language+".m4a")){
        byte[] chunk=new byte[8192];int count;
        while((count=input.read(chunk))!=-1)data.write(chunk,0,count);
      }
      JSONObject decoded=call(host,"asrDecode",new JSONObject().put("session","fixture").put("data",
          Base64.encodeToString(data.toByteArray(),Base64.NO_WRAP)));
      assertFalse(decoded.optString("error"),decoded.has("error"));
      File wav=new File(decoded.getJSONObject("value").getString("path"));
      assertTrue(wav.isFile());
      assertEquals(new File(target.getCacheDir(),"mango-asr").getCanonicalFile(),wav.getCanonicalFile().getParentFile());
      try(RandomAccessFile r=new RandomAccessFile(wav,"r")){
        byte[] header=new byte[44];r.readFully(header);ByteBuffer b=ByteBuffer.wrap(header).order(ByteOrder.LITTLE_ENDIAN);
        assertEquals(1,b.getShort(20));assertEquals(1,b.getShort(22));assertEquals(16000,b.getInt(24));assertEquals(16,b.getShort(34));
        int size=b.getInt(40);assertEquals(44L+size,r.length());
        double expected = language.equals("english") ? 3.870 : language.equals("russian") ? 15.000 : 5.877;
        double actual = size / (16000.0 * 2);
        assertEquals("Decoded AAC duration must preserve the beginning and the end: "+language,expected,actual,0.15);
      }
      // Only a synthetic QA asset is copied for the test executable.
      try(InputStream from=new FileInputStream(wav);OutputStream to=target.openFileOutput("tinyasr-fixture-"+language+".wav",Context.MODE_PRIVATE)){
        byte[] chunk=new byte[8192];int count;while((count=from.read(chunk))!=-1)to.write(chunk,0,count);
      }
      call(host,"asrRelease",new JSONObject().put("session","not-fixture"));assertTrue(wav.exists());
      call(host,"asrRelease",new JSONObject().put("session","fixture"));assertFalse(wav.exists());
      }
      JSONObject malformed=call(host,"asrDecode",new JSONObject().put("session","invalid").put("data","AAAA"));
      assertTrue(malformed.has("error"));
    } finally { ins.runOnMainSync(host::finish); }
  }
}
