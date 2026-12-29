package studio.folio.app;

import android.content.Context;
import android.content.pm.PackageInfo;
import android.content.pm.PackageManager;
import android.util.Base64;
import androidx.core.content.FileProvider;
import androidx.test.ext.junit.runners.AndroidJUnit4;
import androidx.test.platform.app.InstrumentationRegistry;
import org.json.JSONArray;
import org.json.JSONObject;
import org.junit.Test;
import org.junit.runner.RunWith;
import java.io.File;
import java.io.FileOutputStream;
import java.nio.charset.StandardCharsets;
import java.security.KeyPair;
import java.security.KeyPairGenerator;
import java.security.MessageDigest;
import java.security.Signature;
import java.security.spec.MGF1ParameterSpec;
import java.security.spec.PSSParameterSpec;
import java.util.UUID;
import static org.junit.Assert.*;

@RunWith(AndroidJUnit4.class)
public final class AndroidUpdateInstrumentedTest {
  private final Context c=InstrumentationRegistry.getInstrumentation().getTargetContext();
  private PackageInfo current() throws Exception {
    return c.getPackageManager().getPackageInfo(c.getPackageName(),AndroidUpdateInstaller.SIGNER_FLAGS);
  }
  private static String b64(byte[] b){return Base64.encodeToString(b,Base64.NO_WRAP);}
  private static JSONObject signed(KeyPair key,String keyId,JSONObject m,int salt) throws Exception {
    return signedRaw(key,keyId,m.toString(),salt);
  }
  private static JSONObject signedRaw(KeyPair key,String keyId,String raw,int salt) throws Exception {
    byte[] data=raw.getBytes(StandardCharsets.UTF_8);
    Signature sig=Signature.getInstance("SHA256withRSA/PSS");sig.initSign(key.getPrivate());
    sig.setParameter(new PSSParameterSpec("SHA-256","MGF1",MGF1ParameterSpec.SHA256,salt,1));
    sig.update(data);
    return new JSONObject().put("manifestBase64",b64(data)).put("signatureBase64",b64(sig.sign())).put("keyId",keyId);
  }
  private JSONObject manifest(String version,long code,long size,String hash,String keyId) throws Exception {
    return new JSONObject().put("schemaVersion",1).put("repo","KTL-deep/MANGOnotes").put("tag","v"+version)
      .put("commitSha","0123456789012345678901234567890123456789").put("keyId",keyId).put("minUpdaterVersion","1.0.0")
      .put("androidVersionCode",code).put("databaseSchema",1).put("assets",new JSONArray().put(new JSONObject()
        .put("name",AndroidUpdateInstaller.APK).put("platform","android-arm64").put("size",size).put("sha256",hash))
        .put(new JSONObject().put("name","MANGOnotes-Windows-x64-Setup.exe").put("platform","windows-setup")
          .put("size",321).put("sha256",hash).put("packageManifestSha256",hash))
        .put(new JSONObject().put("name","MANGOnotes-Windows-x64-portable.zip").put("platform","windows-portable")
          .put("size",654).put("sha256",hash).put("packageManifestSha256",hash)));
  }
  private JSONObject args(String version,long code,long size,String hash) throws Exception {
    return new JSONObject().put("versionName",version).put("versionCode",code).put("size",size).put("sha256",hash)
      .put("databaseSchema",1).put("platform","android-arm64").put("packageManifestSha256",JSONObject.NULL);
  }
  interface Throwing {void run() throws Exception;}
  private static void rejected(Throwing action) throws Exception {
    try{action.run();fail("Expected validation rejection");}catch(SecurityException expected){}
  }
  @Test public void actualAndroidRsaPssPinAndManifestTampering() throws Exception {
    KeyPairGenerator gen=KeyPairGenerator.getInstance("RSA");gen.initialize(3072);KeyPair key=gen.generateKeyPair();
    String id="synthetic-test",spki=b64(key.getPublic().getEncoded());
    String hash=AndroidUpdateInstaller.hex(MessageDigest.getInstance("SHA-256").digest(new byte[]{1}));
    JSONObject m=manifest("9.8.7",1234,1,hash,id),proof=signed(key,id,m,32);
    assertNotNull(AndroidUpdateInstaller.verifyPinned(id,spki,proof));
    assertNull(AndroidUpdateInstaller.verifyPinned("different",spki,proof));
    assertNull(AndroidUpdateInstaller.verifyPinned(id,"",proof));
    JSONObject tampered=new JSONObject(proof.toString()).put("manifestBase64",b64(m.put("tag","v9.8.8").toString().getBytes(StandardCharsets.UTF_8)));
    assertNull(AndroidUpdateInstaller.verifyPinned(id,spki,tampered));
    byte[] sig=Base64.decode(proof.getString("signatureBase64"),Base64.NO_WRAP); sig[10]^=1;
    assertNull(AndroidUpdateInstaller.verifyPinned(id,spki,new JSONObject(proof.toString()).put("signatureBase64",b64(sig))));
    assertNull(AndroidUpdateInstaller.verifyPinned(id,spki,signed(key,"other",m,32)));
    JSONObject missingSetup=new JSONObject(m.toString());missingSetup.getJSONArray("assets").getJSONObject(1).remove("packageManifestSha256");
    assertNull(AndroidUpdateInstaller.verifyPinned(id,spki,signed(key,id,missingSetup,32)));
    JSONObject androidHash=new JSONObject(m.toString());androidHash.getJSONArray("assets").getJSONObject(0).put("packageManifestSha256",hash);
    assertNull(AndroidUpdateInstaller.verifyPinned(id,spki,signed(key,id,androidHash,32)));
    String duplicate="{\"keyId\":\""+id+"\",\"keyId\":\""+id+"\"}";
    assertNull(AndroidUpdateInstaller.verifyPinned(id,spki,signedRaw(key,id,duplicate,32)));
    String escaped="{\"keyId\":\""+id+"\",\"key\\u0049d\":\""+id+"\"}";
    assertNull(AndroidUpdateInstaller.verifyPinned(id,spki,signedRaw(key,id,escaped,32)));
    assertNull(AndroidUpdateInstaller.verifyPinned(id,b64(gen.generateKeyPair().getPublic().getEncoded()),proof));
  }

  @Test public void strictVersionAssetAndSizeHashBinding() throws Exception {
    PackageInfo installed=current(); long code=installed.getLongVersionCode()+1;
    String version="999.1.1",hash="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
    JSONObject m=manifest(version,code,123,hash,"synthetic"),a=args(version,code,123,hash);
    assertEquals(code,AndroidUpdateInstaller.expected(m,a,installed).versionCode);
    rejected(()->AndroidUpdateInstaller.expected(m,args(version,code,124,hash),installed));
    rejected(()->AndroidUpdateInstaller.expected(m,args(version,code,123,"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"),installed));
    rejected(()->AndroidUpdateInstaller.expected(m,args(version,code-1,123,hash),installed));
    rejected(()->AndroidUpdateInstaller.expected(manifest(installed.versionName,code,123,hash,"synthetic"),args(installed.versionName,code,123,hash),installed));
    rejected(()->AndroidUpdateInstaller.expected(manifest(version,code-1,123,hash,"synthetic"),args(version,code-1,123,hash),installed));
    rejected(()->AndroidUpdateInstaller.expected(manifest(version,code,AndroidUpdateInstaller.MAX_APK+1,hash,"synthetic"),args(version,code,AndroidUpdateInstaller.MAX_APK+1,hash),installed));
    rejected(()->AndroidUpdateInstaller.expected(manifest("999.1.1-beta",code,123,hash,"synthetic"),args("999.1.1-beta",code,123,hash),installed));
    JSONObject wrongAsset=new JSONObject(m.toString());wrongAsset.getJSONArray("assets").getJSONObject(0).put("name","other.apk");
    rejected(()->AndroidUpdateInstaller.expected(wrongAsset,a,installed));
    JSONObject duplicate=new JSONObject(m.toString());duplicate.getJSONArray("assets").put(duplicate.getJSONArray("assets").getJSONObject(0));
    rejected(()->AndroidUpdateInstaller.expected(duplicate,a,installed));
    JSONObject missingSetup=new JSONObject(m.toString());missingSetup.getJSONArray("assets").getJSONObject(1).remove("packageManifestSha256");
    rejected(()->AndroidUpdateInstaller.expected(missingSetup,a,installed));
    JSONObject missingPortable=new JSONObject(m.toString());missingPortable.getJSONArray("assets").getJSONObject(2).remove("packageManifestSha256");
    rejected(()->AndroidUpdateInstaller.expected(missingPortable,a,installed));
    JSONObject wrongSetupHash=new JSONObject(m.toString());wrongSetupHash.getJSONArray("assets").getJSONObject(1).put("packageManifestSha256","bad");
    rejected(()->AndroidUpdateInstaller.expected(wrongSetupHash,a,installed));
    JSONObject androidHash=new JSONObject(m.toString());androidHash.getJSONArray("assets").getJSONObject(0).put("packageManifestSha256",hash);
    rejected(()->AndroidUpdateInstaller.expected(androidHash,a,installed));
    JSONObject extraMetadata=new JSONObject(m.toString());extraMetadata.put("untrusted",true);
    rejected(()->AndroidUpdateInstaller.expected(extraMetadata,a,installed));
  }

  @Test public void privateCopyIntegrityAndFileProviderScope() throws Exception {
    File stage=new File(AndroidUpdateInstaller.root(c),"ready/payload-stage-"+UUID.randomUUID());assertTrue(stage.mkdirs());
    File ready=new File(stage,AndroidUpdateInstaller.APK);
    File outside=new File(c.getFilesDir(),"synthetic-private-record-"+UUID.randomUUID()+".apk");
    byte[] bytes="synthetic test data".getBytes(StandardCharsets.UTF_8);
    try(FileOutputStream s=new FileOutputStream(ready)){s.write(bytes);}
    try(FileOutputStream s=new FileOutputStream(outside)){s.write(bytes);}
    String hash=AndroidUpdateInstaller.hex(MessageDigest.getInstance("SHA-256").digest(bytes));
    AndroidUpdateInstaller.Expected exp=new AndroidUpdateInstaller.Expected("9.8.7",1234,hash,bytes.length);
    File linkedStage=new File(stage.getParentFile(),"payload-stage-"+UUID.randomUUID());assertTrue(linkedStage.mkdir());
    File copy=null,link=new File(linkedStage,AndroidUpdateInstaller.APK);
    try {
      assertEquals(ready,AndroidUpdateInstaller.stagedFile(c,ready.getAbsolutePath()));
      rejected(()->AndroidUpdateInstaller.stagedFile(c,outside.getAbsolutePath()));
      rejected(()->AndroidUpdateInstaller.stagedFile(c,new File(stage,"../"+stage.getName()+"/"+AndroidUpdateInstaller.APK).getAbsolutePath()));
      android.system.Os.symlink(outside.getAbsolutePath(),link.getAbsolutePath());
      rejected(()->AndroidUpdateInstaller.stagedFile(c,link.getAbsolutePath()));
      rejected(()->AndroidUpdateInstaller.sealedCopy(c,ready,new AndroidUpdateInstaller.Expected("9.8.7",1234,"0000000000000000000000000000000000000000000000000000000000000000",bytes.length)));
      rejected(()->AndroidUpdateInstaller.sealedCopy(c,ready,new AndroidUpdateInstaller.Expected("9.8.7",1234,hash,bytes.length+1)));
      copy=AndroidUpdateInstaller.sealedCopy(c,ready,exp);
      assertFalse(copy.equals(ready));
      assertEquals("content",FileProvider.getUriForFile(c,c.getPackageName()+".updates",copy).getScheme());
      try{FileProvider.getUriForFile(c,c.getPackageName()+".updates",ready);fail("Staged download must not be externally shared");}catch(IllegalArgumentException expected){}
      try{FileProvider.getUriForFile(c,c.getPackageName()+".updates",outside);fail("Private notes/files must not be externally shared");}catch(IllegalArgumentException expected){}
      try(FileOutputStream s=new FileOutputStream(ready)){s.write(new byte[]{0});}
      assertEquals(bytes.length,copy.length());
      // Actual installed APK parses with a real current certificate and is not
      // an acceptable update when its version is equal to installed.
      PackageInfo installed=current();
      PackageInfo archive=c.getPackageManager().getPackageArchiveInfo(c.getApplicationInfo().sourceDir,AndroidUpdateInstaller.SIGNER_FLAGS);
      assertNotNull(archive);assertTrue(AndroidUpdateInstaller.sameSigner(installed,archive));
      rejected(()->AndroidUpdateInstaller.checkPackage(c.getPackageManager(),installed,new File(c.getApplicationInfo().sourceDir),exp));
    } finally {if(copy!=null)copy.delete();link.delete();ready.delete();stage.delete();linkedStage.delete();outside.delete();}
  }
  @Test public void actualSignedApkPackageVersionCertificateAndAbi() throws Exception {
    // CI invokes fixture generator before this test class. Fail explicitly if
    // fixtures are absent so the security gate cannot accidentally pass skipped.
    Context test=InstrumentationRegistry.getInstrumentation().getContext();
    File dir=new File(c.getCacheDir(),"synthetic-apk-check-"+UUID.randomUUID());assertTrue(dir.mkdirs());
    PackageInfo installed=current();
    AndroidUpdateInstaller.Expected exp=new AndroidUpdateInstaller.Expected("999.1.1",1000000,"unused",1);
    try {
      for(String n:new String[]{"valid","wrong-package","wrong-signer","wrong-version","wrong-abi","wrong-code","debuggable"}) {
        File fixture=new File(dir,n+".apk");
        try(java.io.InputStream in=test.getAssets().open(n+".apk"); FileOutputStream out=new FileOutputStream(fixture)) {
          byte[] bytes=new byte[4096];int read;while((read=in.read(bytes))!=-1)out.write(bytes,0,read);
        }
        try {
          if(n.equals("valid")) AndroidUpdateInstaller.checkPackage(c.getPackageManager(),installed,fixture,exp);
          else {
            PackageInfo parsed=c.getPackageManager().getPackageArchiveInfo(fixture.getAbsolutePath(),AndroidUpdateInstaller.SIGNER_FLAGS);
            try{AndroidUpdateInstaller.checkPackage(c.getPackageManager(),installed,fixture,exp);
              fail("Unexpected fixture accepted: "+n+" flags="+(parsed==null||parsed.applicationInfo==null?"null":parsed.applicationInfo.flags)+" code="+(parsed==null?"null":parsed.getLongVersionCode()));
            }catch(SecurityException expected){}
          }
        } finally {fixture.delete();}
      }
    } finally {dir.delete();}
  }

  private static void waitFor(String message,java.util.function.BooleanSupplier condition) throws Exception {
    long deadline=android.os.SystemClock.elapsedRealtime()+15000;
    while(android.os.SystemClock.elapsedRealtime()<deadline){if(condition.getAsBoolean())return;android.os.SystemClock.sleep(150);}
    fail(message);
  }
  private Object bridge(MainActivity owner,String method,JSONObject args) throws Exception {
    android.app.Instrumentation ins=InstrumentationRegistry.getInstrumentation();
    java.util.concurrent.atomic.AtomicReference<String> result=new java.util.concurrent.atomic.AtomicReference<>();
    java.util.concurrent.CountDownLatch latch=new java.util.concurrent.CountDownLatch(1);
    ins.runOnMainSync(()->owner.updates.handle(method,args,value->{result.set(value);latch.countDown();}));
    assertTrue("Native update method returns",latch.await(20,java.util.concurrent.TimeUnit.SECONDS));
    return new JSONObject(result.get()).get("value");
  }
  @Test public void actualUnknownSourcePermissionDeniedAndSettingsCancelled() throws Exception {
    // Never set the permission by adb/appops; exercise the real OS permission
    // screen and leave it off. This cannot install anything or open a record.
    assertFalse(c.getPackageManager().canRequestPackageInstalls());
    android.app.Instrumentation ins=InstrumentationRegistry.getInstrumentation();
    MainActivity owner=(MainActivity)ins.startActivitySync(new android.content.Intent(c,MainActivity.class)
        .addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK));
    try {
      waitFor("Mango foreground",()->owner.hasWindowFocus());
      if(!owner.updates.supported()) {
        assertEquals(false,bridge(owner,"androidUpdateCapability",new JSONObject()));
        assertEquals(JSONObject.NULL,bridge(owner,"updateCacheDirectory",new JSONObject()));
      }
      assertEquals(false,bridge(owner,"androidUpdateInstallerPending",new JSONObject()));
      assertEquals(false,bridge(owner,"canInstallAndroidUpdate",new JSONObject()));
      long snapshot=((Number)bridge(owner,"androidUpdatePayloadGeneration",new JSONObject())).longValue();
      assertEquals("unavailable",bridge(owner,"installAndroidUpdate",new JSONObject()));
      ins.runOnMainSync(owner.updates::cancelForUserPayload);
      assertEquals(snapshot+1,((Number)bridge(owner,"androidUpdatePayloadGeneration",new JSONObject())).longValue());
      assertEquals("unavailable",bridge(owner,"installAndroidUpdate",new JSONObject().put("payloadGeneration",snapshot)));
      assertEquals("permissionRequired",bridge(owner,"installAndroidUpdate",new JSONObject().put("payloadGeneration",snapshot+1)));
      assertEquals(true,bridge(owner,"openAndroidInstallSettings",new JSONObject()));
      waitFor("Android settings foreground",()->!owner.hasWindowFocus());
      android.os.SystemClock.sleep(400);
      long now=android.os.SystemClock.uptimeMillis();android.app.UiAutomation ui=ins.getUiAutomation();
      assertTrue(ui.injectInputEvent(new android.view.KeyEvent(now,now,0,android.view.KeyEvent.KEYCODE_BACK,0),true));
      assertTrue(ui.injectInputEvent(new android.view.KeyEvent(now,android.os.SystemClock.uptimeMillis(),1,android.view.KeyEvent.KEYCODE_BACK,0),true));
      waitFor("Cancel Settings returns to Mango",()->owner.hasWindowFocus());
      assertEquals(false,bridge(owner,"canInstallAndroidUpdate",new JSONObject()));
      assertEquals("permissionRequired",bridge(owner,"installAndroidUpdate",new JSONObject().put("payloadGeneration",snapshot+1)));
      assertEquals(false,bridge(owner,"androidUpdateInstallerPending",new JSONObject()));
      // Deterministically simulate a worker completion already queued before
      // a new user payload. Reflection is test-only; production has no bypass.
      java.lang.reflect.Field checking=AndroidUpdateInstaller.class.getDeclaredField("checking");checking.setAccessible(true);
      java.lang.reflect.Field generation=AndroidUpdateInstaller.class.getDeclaredField("generation");generation.setAccessible(true);
      java.lang.reflect.Method launch=AndroidUpdateInstaller.class.getDeclaredMethod("launch",File.class,long.class,io.flutter.plugin.common.BasicMessageChannel.Reply.class);launch.setAccessible(true);
      File stale=File.createTempFile("synthetic-stale-",".apk",c.getCacheDir());
      java.util.concurrent.atomic.AtomicReference<String> staleReply=new java.util.concurrent.atomic.AtomicReference<>();
      try {
        ins.runOnMainSync(()->{
          try {
            checking.setBoolean(owner.updates,true);long old=generation.getLong(owner.updates);
            owner.updates.cancelForUserPayload();
            launch.invoke(owner.updates,stale,old,(io.flutter.plugin.common.BasicMessageChannel.Reply<String>)staleReply::set);
          } catch(Exception e){throw new AssertionError(e);}
        });
        assertFalse(stale.exists());assertEquals("unavailable",new JSONObject(staleReply.get()).getString("value"));
        assertEquals(false,bridge(owner,"androidUpdateInstallerPending",new JSONObject()));
      } finally {stale.delete();}
      // Even if Settings had changed the permission, no pending installation is
      // created by returning; the explicit update action is the only entry.
      assertFalse(c.getPackageManager().canRequestPackageInstalls());
      assertNull(AndroidUpdateInstaller.verifiedManifest(c,new JSONObject()));
    } finally {
      ins.runOnMainSync(owner::finishAndRemoveTask);
      waitFor("Mango test host disposed",()->owner.isDestroyed()&&MainActivity.widgetHost.get()!=owner);
    }
  }

}
