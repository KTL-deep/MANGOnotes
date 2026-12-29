package studio.folio.app;

import android.content.ClipData;
import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.content.pm.ApplicationInfo;
import android.content.pm.PackageInfo;
import android.content.pm.PackageManager;
import android.content.pm.ResolveInfo;
import android.net.Uri;
import android.provider.Settings;
import android.util.Base64;
import androidx.core.content.FileProvider;
import io.flutter.plugin.common.BasicMessageChannel;
import org.json.JSONArray;
import org.json.JSONObject;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.security.KeyFactory;
import java.security.MessageDigest;
import java.security.Signature;
import java.security.interfaces.RSAPublicKey;
import java.security.spec.MGF1ParameterSpec;
import java.security.spec.PSSParameterSpec;
import java.security.spec.X509EncodedKeySpec;
import java.util.Arrays;
import java.util.Enumeration;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.zip.ZipEntry;
import java.util.zip.ZipFile;

/** An explicit foreground hand-off to Android's installer, never a silent update. */
final class AndroidUpdateInstaller {
  static final String PACKAGE = "studio.folio.app";
  static final String APK = "MANGOnotes-Android-arm64-v8a.apk";
  static final String MIME = "application/vnd.android.package-archive";
  static final long MAX_APK = 128L*1024*1024;
  static final int REQUEST = 41;
  // Android 9 archive parser initializes SigningInfo only when GET_SIGNATURES
  // is also present. Never compare the legacy signatures array: it can expose
  // an old rotation certificate rather than the current APK signer.
  static final int SIGNER_FLAGS=PackageManager.GET_SIGNING_CERTIFICATES|PackageManager.GET_SIGNATURES;
  private static final String REPO = "KTL-deep/MANGOnotes";
  private static final int MAX_MANIFEST = 64*1024;
  private final MainActivity host;
  private final ExecutorService worker = Executors.newSingleThreadExecutor();
  private boolean checking;
  private long generation;
  private long payloadGeneration;
  private File installing;
  private Uri granted;

  AndroidUpdateInstaller(MainActivity host) { this.host=host; }

  static File root(Context c) {
    try {
      // Android aliases /data/user/0 to /data/data; canonicalize the OS-owned
      // cache directory once, then forbid symlinks below our own update root.
      return new File(c.getCacheDir().getCanonicalFile(),"update");
    } catch(IOException e) { throw new IllegalStateException("Update storage unavailable"); }
  }
  private boolean standard() { return PACKAGE.equals(host.getPackageName()); }
  private String cacheDirectory() {
    if(!supported())return null;
    try {
      File cache=root(host);
      if(!cache.equals(cache.getCanonicalFile()) || (!cache.isDirectory()&&!cache.mkdir()))return null;
      return cache.getAbsolutePath();
    } catch(Exception e) {return null;}
  }
  boolean permitted() { return standard() && host.getPackageManager().canRequestPackageInstalls(); }
  boolean supported() {
    if(!standard()||!Arrays.asList(android.os.Build.SUPPORTED_ABIS).contains("arm64-v8a"))return false;
    try {
      String id=host.getString(R.string.mango_update_key_id),spki=host.getString(R.string.mango_update_public_spki);
      byte[] der=decode(spki,1024);
      RSAPublicKey key=(RSAPublicKey)KeyFactory.getInstance("RSA").generatePublic(new X509EncodedKeySpec(der));
      return key.getModulus().bitLength()==3072 &&
          id.equals("rsa3072-"+hex(MessageDigest.getInstance("SHA-256").digest(der)).substring(0,16));
    } catch(Exception e) {return false;}
  }

  void handle(String method, JSONObject args, BasicMessageChannel.Reply<String> reply) {
    switch(method) {
      case "androidUpdateCapability":
        MainActivity.ok(reply,supported()); return;
      case "androidUpdateInstallerPending":
        MainActivity.ok(reply,checking||installing!=null); return;
      case "androidUpdatePayloadGeneration":
        MainActivity.ok(reply,payloadGeneration); return;
      case "updateCacheDirectory":
        MainActivity.ok(reply,cacheDirectory()); return;
      case "verifyUpdateManifest":
        MainActivity.ok(reply,standard() && verifiedManifest(host,args)!=null); return;
      case "canInstallAndroidUpdate":
        MainActivity.ok(reply,permitted()); return;
      case "openAndroidInstallSettings":
        // Opening Settings is a separate explicit UI request. Returning from
        // Settings never triggers an install or grants permission ourselves.
        try {
          if (!standard() || !host.isUpdateForeground() || checking || installing!=null) {
            MainActivity.ok(reply,false); return;
          }
          host.startActivity(new Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
              Uri.parse("package:"+PACKAGE)));
          MainActivity.ok(reply,true);
        } catch(Exception e) { MainActivity.ok(reply,false); }
        return;
      case "installAndroidUpdate": install(args,reply); return;
      default: MainActivity.ok(reply,"unavailable");
    }
  }

  static byte[] decode(String value,int max) {
    if(value.length()>((max+2)/3)*4 || !value.matches("[A-Za-z0-9+/]+={0,2}"))
      throw new IllegalArgumentException("Invalid signature encoding");
    byte[] bytes=Base64.decode(value,Base64.NO_WRAP);
    if(bytes.length>max || !Base64.encodeToString(bytes,Base64.NO_WRAP).equals(value))
      throw new IllegalArgumentException("Invalid signature encoding");
    return bytes;
  }

  /** A testable verifier; production callers always take the pin from resources. */
  static JSONObject verifyPinned(String keyId,String spki,JSONObject args) {
    try {
      if(!keyId.matches("[A-Za-z0-9._-]{1,80}") || !keyId.equals(args.getString("keyId"))) return null;
      byte[] raw=decode(args.getString("manifestBase64"),MAX_MANIFEST);
      byte[] signature=decode(args.getString("signatureBase64"),384);
      if(signature.length!=384) return null;
      RSAPublicKey publicKey=(RSAPublicKey)KeyFactory.getInstance("RSA").generatePublic(
          new X509EncodedKeySpec(decode(spki,1024)));
      if(publicKey.getModulus().bitLength()!=3072) return null;
      Signature verifier=Signature.getInstance("SHA256withRSA/PSS");
      verifier.initVerify(publicKey);
      verifier.setParameter(new PSSParameterSpec("SHA-256","MGF1",MGF1ParameterSpec.SHA256,32,1));
      verifier.update(raw);
      if(!verifier.verify(signature)) return null;
      // Reject malformed UTF-8 rather than turning signed bytes into a different JSON string.
      String text=new String(raw,StandardCharsets.UTF_8);
      if(!Arrays.equals(text.getBytes(StandardCharsets.UTF_8),raw)) return null;
      // Android JSONObject silently overwrites duplicate keys. Independently
      // scan strict JSON first, including escaped duplicate names and limits.
      try(android.util.JsonReader reader=new android.util.JsonReader(new java.io.StringReader(text))) {
        reader.setLenient(false);
        if(reader.peek()!=android.util.JsonToken.BEGIN_OBJECT)return null;
        scanJson(reader,0,new int[]{0});
        if(reader.peek()!=android.util.JsonToken.END_DOCUMENT)return null;
      }
      JSONObject manifest=new JSONObject(text);
      if(!keyId.equals(manifest.getString("keyId"))) return null;
      validateManifestShape(manifest);
      return manifest;
    } catch(Exception e) { return null; }
  }

  private static void scanJson(android.util.JsonReader reader,int depth,int[] total) throws IOException {
    if(depth>16||++total[0]>4096)throw new IOException("Manifest structure limit");
    switch(reader.peek()) {
      case BEGIN_OBJECT:
        java.util.HashSet<String> names=new java.util.HashSet<>();
        reader.beginObject();
        while(reader.hasNext()) {
          if(!names.add(reader.nextName()))throw new IOException("Duplicate manifest key");
          scanJson(reader,depth+1,total);
        }
        reader.endObject(); break;
      case BEGIN_ARRAY:
        reader.beginArray();while(reader.hasNext())scanJson(reader,depth+1,total);reader.endArray();break;
      case STRING: case NUMBER: reader.nextString();break;
      case BOOLEAN: reader.nextBoolean();break;
      case NULL: reader.nextNull();break;
      default: throw new IOException("Invalid manifest JSON structure");
    }
  }

  static JSONObject verifiedManifest(Context c,JSONObject args) {
    return verifyPinned(c.getString(R.string.mango_update_key_id),
        c.getString(R.string.mango_update_public_spki),args);
  }

  static long integer(JSONObject object,String key) throws Exception {
    Object n=object.get(key);
    if(!(n instanceof Integer || n instanceof Long)) throw new SecurityException("Invalid integer metadata");
    return ((Number)n).longValue();
  }
  private static int[] stable(String version) {
    if(version==null || !version.matches("(0|[1-9][0-9]{0,8})\\.(0|[1-9][0-9]{0,8})\\.(0|[1-9][0-9]{0,8})"))
      throw new SecurityException("Invalid stable version");
    String[] p=version.split("\\.");
    return new int[]{Integer.parseInt(p[0]),Integer.parseInt(p[1]),Integer.parseInt(p[2])};
  }
  static int compare(String a,String b) {
    int[] x=stable(a),y=stable(b);
    for(int i=0;i<3;i++){int cmp=Integer.compare(x[i],y[i]); if(cmp!=0)return cmp;}
    return 0;
  }

  static final class Expected {
    final String version,sha256;
    final long versionCode,size;
    Expected(String version,long code,String sha,long size){this.version=version;this.versionCode=code;this.sha256=sha;this.size=size;}
  }

  private static boolean exactFields(JSONObject object,String... fields) {
    if(object.length()!=fields.length)return false;
    for(String field:fields)if(!object.has(field))return false;
    return true;
  }
  private static String strictString(JSONObject object,String field) throws Exception {
    Object value=object.get(field);
    if(!(value instanceof String))throw new SecurityException("Invalid manifest field");
    return (String)value;
  }
  // Validate the entire signed release, even when the caller installs just
  // the Android artifact. Both Windows inventories are mandatory; Android
  // must not claim any Windows package inventory hash.
  static void validateManifestShape(JSONObject signed) {
    try {
      if(signed==null||!exactFields(signed,"schemaVersion","repo","tag","commitSha","keyId",
          "minUpdaterVersion","androidVersionCode","databaseSchema","assets")||
          integer(signed,"schemaVersion")!=1||!REPO.equals(strictString(signed,"repo"))||
          !strictString(signed,"commitSha").matches("[0-9a-f]{40}")||
          !strictString(signed,"keyId").matches("[A-Za-z0-9._-]{1,80}")||
          integer(signed,"androidVersionCode")<1||integer(signed,"androidVersionCode")>Integer.MAX_VALUE||
          integer(signed,"databaseSchema")<1||integer(signed,"databaseSchema")>1000000)
        throw new SecurityException("Invalid signed release fields");
      String tag=strictString(signed,"tag");
      if(!tag.startsWith("v"))throw new SecurityException("Invalid release tag");
      stable(tag.substring(1));stable(strictString(signed,"minUpdaterVersion"));
      JSONArray assets=signed.getJSONArray("assets");
      if(assets.length()!=3)throw new SecurityException("Expected all three release artifacts");
      java.util.HashSet<String> seen=new java.util.HashSet<>();
      for(int i=0;i<assets.length();i++) {
        JSONObject asset=assets.getJSONObject(i);
        String platform=strictString(asset,"platform"),name=strictString(asset,"name");
        if(!seen.add(platform))throw new SecurityException("Duplicate update platform");
        long max;String canonical;boolean windows;
        switch(platform) {
          case "android-arm64":canonical=APK;max=MAX_APK;windows=false;break;
          case "windows-setup":canonical="MANGOnotes-Windows-x64-Setup.exe";max=256L*1024*1024;windows=true;break;
          case "windows-portable":canonical="MANGOnotes-Windows-x64-portable.zip";max=512L*1024*1024;windows=true;break;
          default:throw new SecurityException("Unknown update platform");
        }
        if(!canonical.equals(name)||
            !(windows?exactFields(asset,"name","platform","size","sha256","packageManifestSha256"):
                      exactFields(asset,"name","platform","size","sha256"))||
            integer(asset,"size")<1||integer(asset,"size")>max||
            !strictString(asset,"sha256").matches("[0-9a-f]{64}")||
            (windows&&!strictString(asset,"packageManifestSha256").matches("[0-9a-f]{64}")))
          throw new SecurityException("Invalid signed artifact fields");
      }
    } catch(Exception e) {throw new SecurityException("Invalid signed release manifest",e);}
  }

  static Expected expected(JSONObject signed,JSONObject args,PackageInfo installed) throws Exception {
    validateManifestShape(signed);
    if(signed==null || !PACKAGE.equals(installed.packageName) || integer(signed,"schemaVersion")!=1 ||
        !REPO.equals(signed.getString("repo")) || !signed.getString("commitSha").matches("[0-9a-f]{40}") ||
        integer(signed,"databaseSchema")<1 || integer(signed,"databaseSchema")>1000000 ||
        integer(args,"databaseSchema")!=integer(signed,"databaseSchema") ||
        !"android-arm64".equals(args.getString("platform")) || !args.isNull("packageManifestSha256")) throw new SecurityException("Invalid manifest metadata");
    String version=args.getString("versionName");
    long code=integer(args,"versionCode"), size=integer(args,"size");
    String hash=args.getString("sha256");
    if(!("v"+version).equals(signed.getString("tag")) || compare(version,installed.versionName)<=0 ||
        compare(signed.getString("minUpdaterVersion"),installed.versionName)>0 ||
        code<=installed.getLongVersionCode() || code>Integer.MAX_VALUE ||
        integer(signed,"androidVersionCode")!=code || size<=0 || size>MAX_APK || !hash.matches("[0-9a-f]{64}"))
      throw new SecurityException("Invalid version or artifact metadata");
    JSONArray assets=signed.getJSONArray("assets");
    if(assets.length()>8) throw new SecurityException("Invalid asset list");
    int matches=0;
    for(int i=0;i<assets.length();i++) {
      JSONObject asset=assets.getJSONObject(i);
      String name=asset.getString("name"),platform=asset.getString("platform");
      if(APK.equals(name)||"android-arm64".equals(platform)) {
        if(!APK.equals(name)||!"android-arm64".equals(platform)||integer(asset,"size")!=size||
            !hash.equals(asset.getString("sha256"))) throw new SecurityException("Invalid APK manifest binding");
        matches++;
      }
    }
    if(matches!=1) throw new SecurityException("Missing or duplicate APK manifest binding");
    return new Expected(version,code,hash,size);
  }

  static File stagedFile(Context c,String path) throws IOException {
    File ready=new File(root(c),"ready").getAbsoluteFile();
    File file=new File(path);
    File stage=file.getParentFile();
    if(!file.isAbsolute() || !APK.equals(file.getName()) || stage==null ||
        !stage.getName().matches("payload-stage-[A-Za-z0-9_-]{1,112}") || !ready.equals(stage.getParentFile()) ||
        !ready.equals(ready.getCanonicalFile()) || !file.equals(file.getCanonicalFile()) || !file.isFile())
      throw new SecurityException("Invalid staged APK path");
    return file;
  }

  static String hex(byte[] bytes) {
    final char[] chars="0123456789abcdef".toCharArray(),out=new char[bytes.length*2];
    for(int i=0;i<bytes.length;i++){out[i*2]=chars[(bytes[i]>>4)&15];out[i*2+1]=chars[bytes[i]&15];}
    return new String(out);
  }

  /** Copy into a distinct private FileProvider-only directory while hashing.
   * The downloader's ready file may be replaced or cleaned after this returns. */
  static File sealedCopy(Context c,File source,Expected expected) throws Exception {
    File dir=new File(root(c),"install").getAbsoluteFile();
    if(!dir.equals(dir.getCanonicalFile()))throw new SecurityException("Invalid install storage");
    if(!dir.isDirectory()&&!dir.mkdirs())throw new IOException("Update storage unavailable");
    // An successful package replacement may kill Mango before activity result.
    // Reclaim only old native-created copies; don't delete a current hand-off.
    File[] old=dir.listFiles();
    long cutoff=System.currentTimeMillis()-24L*60*60*1000;
    if(old!=null)for(File entry:old) {
      if(entry.getName().matches("verified-[A-Za-z0-9_-]+\\.apk") && entry.isFile() &&
          entry.equals(entry.getCanonicalFile()) && entry.lastModified()<cutoff)entry.delete();
    }
    if(source.length()!=expected.size)throw new SecurityException("Invalid APK size");
    File copy=File.createTempFile("verified-",".apk",dir);
    boolean keep=false;
    try {
      MessageDigest digest=MessageDigest.getInstance("SHA-256");
      long total=0;
      try(FileInputStream in=new FileInputStream(source); FileOutputStream out=new FileOutputStream(copy)) {
        byte[] buffer=new byte[128*1024]; int n;
        while((n=in.read(buffer))!=-1) {
          if(Thread.currentThread().isInterrupted())throw new IOException("Update cancelled");
          total+=n;
          if(total>expected.size)throw new SecurityException("Invalid APK size");
          digest.update(buffer,0,n); out.write(buffer,0,n);
        }
        out.getFD().sync();
      }
      if(total!=expected.size || !expected.sha256.equals(hex(digest.digest())) || !copy.setReadOnly())
        throw new SecurityException("APK integrity mismatch");
      keep=true; return copy;
    } finally { if(!keep)copy.delete(); }
  }

  static boolean sameSigner(PackageInfo current,PackageInfo candidate) {
    if(current.signingInfo==null||candidate.signingInfo==null)return false;
    android.content.pm.Signature[] a=current.signingInfo.getApkContentsSigners(),b=candidate.signingInfo.getApkContentsSigners();
    // The distributed Mango APK has one permanent signing certificate. Do not
    // accept a prior signing history, an added signer, or a rotation silently.
    return a!=null&&b!=null&&a.length==1&&b.length==1&&MessageDigest.isEqual(a[0].toByteArray(),b[0].toByteArray());
  }

  static void checkArm64(File file) throws Exception {
    boolean app=false,flutter=false,asr=false;
    try(ZipFile zip=new ZipFile(file)) {
      Enumeration<? extends ZipEntry> entries=zip.entries();
      while(entries.hasMoreElements()) {
        ZipEntry e=entries.nextElement(); String name=e.getName();
        if(name.startsWith("lib/")&&!e.isDirectory()) {
          if(!name.matches("lib/arm64-v8a/[A-Za-z0-9._+-]+\\.so"))throw new SecurityException("Unexpected APK ABI");
          // ELF64 little-endian e_machine=EM_AARCH64, not merely a renamed x86 library.
          byte[] elf=new byte[20];
          try(java.io.InputStream in=zip.getInputStream(e)) {
            int offset=0,n;
            while(offset<elf.length&&(n=in.read(elf,offset,elf.length-offset))>0)offset+=n;
            if(offset!=elf.length||elf[0]!=0x7f||elf[1]!='E'||elf[2]!='L'||elf[3]!='F'||elf[4]!=2||elf[5]!=1||
                (elf[18]&255)!=183||elf[19]!=0)throw new SecurityException("Invalid ARM64 library");
          }
          if(name.equals("lib/arm64-v8a/libapp.so")){if(app)throw new SecurityException("Duplicate ABI library");app=true;}
          if(name.equals("lib/arm64-v8a/libflutter.so")){if(flutter)throw new SecurityException("Duplicate ABI library");flutter=true;}
          if(name.equals("lib/arm64-v8a/libtinyasr.so")){if(asr)throw new SecurityException("Duplicate ABI library");asr=true;}
        }
      }
    }
    if(!app||!flutter||!asr)throw new SecurityException("Missing canonical ARM64 libraries");
  }

  /** Archive ApplicationInfo.flags may be zero on newer Android. Read the
   * exact sealed APK's compiled manifest via public resource APIs as well. */
  static void checkReleaseManifest(PackageManager pm,ApplicationInfo info,File file,Expected expected) throws Exception {
    ApplicationInfo archive=new ApplicationInfo(info);
    archive.sourceDir=file.getAbsolutePath(); archive.publicSourceDir=archive.sourceDir;
    android.content.res.Resources resources=pm.getResourcesForApplication(archive);
    String ns="http://schemas.android.com/apk/res/android";
    boolean manifest=false,application=false;
    try(android.content.res.XmlResourceParser parser=resources.getAssets().openXmlResourceParser("AndroidManifest.xml")) {
      int event;
      while((event=parser.next())!=org.xmlpull.v1.XmlPullParser.END_DOCUMENT) {
        if(event!=org.xmlpull.v1.XmlPullParser.START_TAG)continue;
        if(parser.getDepth()==1 && parser.getName().equals("manifest")) {
          if(!PACKAGE.equals(parser.getAttributeValue(null,"package"))||
              parser.getAttributeIntValue(ns,"versionCode",-1)!=expected.versionCode||
              parser.getAttributeIntValue(ns,"versionCodeMajor",0)!=0)
            throw new SecurityException("Compiled APK manifest mismatch");
          manifest=true;
        }
        if(parser.getDepth()==2&&parser.getName().equals("application")) {
          String value=parser.getAttributeValue(ns,"debuggable");
          if(application||parser.getAttributeResourceValue(ns,"debuggable",0)!=0||
              (value!=null&&!"false".equals(value))||parser.getAttributeBooleanValue(ns,"debuggable",false))
            throw new SecurityException("APK is debuggable or unverifiable");
          application=true;
        }
      }
    }
    if(!manifest||!application)throw new SecurityException("Missing compiled APK manifest");
  }

  static void checkPackage(PackageManager pm,PackageInfo current,File file,Expected expected) throws Exception {
    PackageInfo candidate=pm.getPackageArchiveInfo(file.getAbsolutePath(),SIGNER_FLAGS);
    if(candidate==null||candidate.applicationInfo==null||
        (candidate.applicationInfo.flags&ApplicationInfo.FLAG_DEBUGGABLE)!=0||
        !PACKAGE.equals(candidate.packageName)||candidate.getLongVersionCode()!=expected.versionCode||
        !expected.version.equals(candidate.versionName)||!sameSigner(current,candidate)||
        (candidate.splitNames!=null&&candidate.splitNames.length>0))throw new SecurityException("APK package or signer mismatch");
    checkReleaseManifest(pm,candidate.applicationInfo,file,expected);
    checkArm64(file);
  }

  private void install(JSONObject args,BasicMessageChannel.Reply<String> reply) {
    if(!standard()||!host.isUpdateForeground()||checking||installing!=null) {
      MainActivity.ok(reply,"unavailable"); return;
    }
    try {
      if(integer(args,"payloadGeneration")!=payloadGeneration){MainActivity.ok(reply,"unavailable");return;}
    } catch(Exception e){MainActivity.ok(reply,"unavailable");return;}
    if(!permitted()){MainActivity.ok(reply,"permissionRequired");return;}
    if(!supported()){MainActivity.ok(reply,"unavailable");return;}
    checking=true;
    final long requestGeneration=++generation;
    worker.execute(()->{
      File copy=null;
      try {
        JSONObject manifest=verifiedManifest(host,args);
        PackageManager pm=host.getPackageManager();
        PackageInfo current=pm.getPackageInfo(PACKAGE,SIGNER_FLAGS);
        Expected metadata=expected(manifest,args,current);
        File source=stagedFile(host,args.getString("stagedPath"));
        copy=sealedCopy(host,source,metadata);
        checkPackage(pm,current,copy,metadata);
        final File validated=copy;
        host.handler.post(()->launch(validated,requestGeneration,reply));
      } catch(Exception e) {
        if(copy!=null)copy.delete();
        host.handler.post(()->{
          if(requestGeneration!=generation){MainActivity.ok(reply,"unavailable");return;}
          checking=false;MainActivity.ok(reply,"rejected");
        });
      }
    });
  }

  private void launch(File file,long requestGeneration,BasicMessageChannel.Reply<String> reply) {
    if(requestGeneration!=generation){file.delete();MainActivity.ok(reply,"unavailable");return;}
    checking=false;
    if(!host.isUpdateForeground()||installing!=null) {file.delete();MainActivity.ok(reply,"unavailable");return;}
    if(!permitted()){file.delete();MainActivity.ok(reply,"permissionRequired");return;}
    try {
      Uri uri=FileProvider.getUriForFile(host,PACKAGE+".updates",file);
      Intent intent=new Intent(Intent.ACTION_INSTALL_PACKAGE).setDataAndType(uri,MIME)
          .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
          .putExtra(Intent.EXTRA_RETURN_RESULT,true);
      intent.setClipData(ClipData.newRawUri(APK,uri));
      // Never hand the private APK to an arbitrary third-party MIME handler.
      ResolveInfo target=host.getPackageManager().resolveActivity(intent,
          PackageManager.MATCH_DEFAULT_ONLY|PackageManager.MATCH_SYSTEM_ONLY);
      if(target==null||target.activityInfo==null||target.activityInfo.applicationInfo==null||
          (target.activityInfo.applicationInfo.flags&(ApplicationInfo.FLAG_SYSTEM|ApplicationInfo.FLAG_UPDATED_SYSTEM_APP))==0)
        throw new SecurityException("System package installer unavailable");
      intent.setComponent(new ComponentName(target.activityInfo.packageName,target.activityInfo.name));
      installing=file; granted=uri;
      host.startActivityForResult(intent,REQUEST);
      MainActivity.ok(reply,"launched");
    } catch(Exception e) {
      clearInstall(); file.delete(); MainActivity.ok(reply,"unavailable");
    }
  }

  // Called on the Activity UI thread only after a real external user payload
  // has been parsed. Do not lose that payload or launch a stale confirmation.
  void cancelForUserPayload() {
    ++payloadGeneration;
    if(checking) { ++generation; checking=false; }
    if(installing!=null) {
      // Do not assume finish succeeded: retain the pending barrier until
      // Android delivers the actual ActivityResult for this hand-off.
      try{host.finishActivity(REQUEST);}catch(RuntimeException ignored){}
    }
  }

  private void clearInstall() {
    if(granted!=null)try{host.revokeUriPermission(granted,Intent.FLAG_GRANT_READ_URI_PERMISSION);}catch(SecurityException ignored){}
    if(installing!=null)installing.delete();
    granted=null; installing=null;
  }
  boolean onActivityResult(int request) {
    if(request!=REQUEST)return false;
    clearInstall(); // cancellation leaves the original checked download for explicit retry.
    return true;
  }
  void close() {
    worker.shutdownNow();
    // Do not revoke an active installer hand-off from onDestroy; installation
    // itself may destroy Mango. System URI permissions expire with the task.
  }
}
