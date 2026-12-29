package studio.folio.app;

import android.app.*;
import android.content.*;
import android.database.Cursor;
import android.database.sqlite.SQLiteDatabase;
import android.hardware.biometrics.BiometricPrompt;
import android.net.Uri;
import android.os.*;
import android.provider.OpenableColumns;
import android.security.keystore.*;
import android.util.Base64;
import android.view.WindowManager;
import io.flutter.embedding.android.FlutterActivity;
import io.flutter.embedding.engine.FlutterEngine;
import io.flutter.plugin.common.BasicMessageChannel;
import io.flutter.plugin.common.StringCodec;
import org.json.*;
import java.io.*;
import java.nio.charset.StandardCharsets;
import java.security.KeyStore;
import javax.crypto.*;
import javax.crypto.spec.GCMParameterSpec;

public class MainActivity extends FlutterActivity {
  public static final String ACTION_QUICK_NOTE = "studio.folio.app.ACTION_QUICK_NOTE";

  SQLiteDatabase db;
  SQLiteDatabase searchDb;
  BasicMessageChannel<String> nativeChannel;
  AndroidFileDrop fileDrop;
  final GoogleDriveAuthBridge googleDriveAuth = new GoogleDriveAuthBridge(this);
  final VoiceAudio voiceAudio = new VoiceAudio(this);
  final SpeechAudio speechAudio = new SpeechAudio(this);
  final AndroidUpdateInstaller updates = new AndroidUpdateInstaller(this);
  BasicMessageChannel.Reply<String> pending;
  byte[] exportBytes;
  final java.util.ArrayDeque<JSONObject> pendingHostEvents = new java.util.ArrayDeque<>();
  static java.lang.ref.WeakReference<MainActivity> widgetHost = new java.lang.ref.WeakReference<>(null);
  boolean widgetReady = false;
  // Start private until Flutter supplies the state of this activity's note.
  private boolean screenProtected = true;
  private boolean foreground = false;
  private int privateAuthentications = 0;

  boolean isUpdateForeground() {
    return foreground && hasWindowFocus() && !isFinishing() && !isDestroyed() && privateAuthentications == 0;
  }

  private void applyCapturePolicy() {
    // On older Android versions FLAG_SECURE also protects task snapshots.
    if (screenProtected || !foreground || privateAuthentications > 0) {
      getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);
    } else {
      getWindow().clearFlags(WindowManager.LayoutParams.FLAG_SECURE);
    }
  }

  @Override protected void onResume() {
    super.onResume();
    foreground = true;
    applyCapturePolicy();
  }

  @Override protected void onPause() {
    foreground = false;
    applyCapturePolicy();
    super.onPause();
  }
  static boolean sendWidgetToggle(JSONObject event) {
    MainActivity host = widgetHost.get();
    if (host == null || !host.widgetReady || host.isDestroyed() || host.nativeChannel == null) return false;
    host.nativeChannel.send(event.toString(), response -> {
      if (!"widgetApplied".equals(response)) {
        HomeWidgetProvider.refresh(host);
        android.widget.Toast.makeText(host, R.string.widget_unavailable,
            android.widget.Toast.LENGTH_SHORT).show();
      }
    });
    return true;
  }
  boolean isDriveQa() { return "studio.folio.app.qa".equals(getPackageName()); }
  final Runnable refreshWidgets = () -> HomeWidgetProvider.refresh(this);
  void scheduleWidgetRefresh() {
    if (isDriveQa()) return;
    handler.removeCallbacks(refreshWidgets);
    handler.postDelayed(refreshWidgets, 100);
  }
  final Handler handler = new Handler(Looper.getMainLooper());

  final java.util.concurrent.ThreadPoolExecutor pdfPreviews =
      new java.util.concurrent.ThreadPoolExecutor(1, 1, 0,
          java.util.concurrent.TimeUnit.MILLISECONDS,
          new java.util.concurrent.ArrayBlockingQueue<>(4));

  @Override
  protected void onDestroy() {
    googleDriveAuth.destroy();
    voiceAudio.close();
    speechAudio.close();
    updates.close();
    widgetReady=false;
    if (widgetHost.get()==this) widgetHost.clear();
    handler.removeCallbacks(refreshWidgets);
    if (fileDrop != null) fileDrop.close();
    pdfPreviews.shutdown();
    super.onDestroy();
  }

  @Override
  protected void onCreate(Bundle savedInstanceState) {
    super.onCreate(savedInstanceState);
    voiceAudio.clearOldCache();
    speechAudio.clearOldCache();
    if (fileDrop != null) fileDrop.attach(findViewById(android.R.id.content));
    if (!isDriveQa()) widgetHost = new java.lang.ref.WeakReference<>(this);
    captureIntentPayload(getIntent(), false);
  }

  @Override
  public void onConfigurationChanged(android.content.res.Configuration config) {
    super.onConfigurationChanged(config);
    scheduleWidgetRefresh();
  }

  @Override
  protected void onStart() { super.onStart(); voiceAudio.onStart(); }

  @Override
  protected void onStop() { voiceAudio.onStop(); super.onStop(); }

  @Override
  public void onRequestPermissionsResult(int requestCode, String[] permissions, int[] grantResults) {
    super.onRequestPermissionsResult(requestCode, permissions, grantResults);
    voiceAudio.onPermissionResult(requestCode, grantResults);
  }

  @Override
  protected void onNewIntent(Intent intent) {
    super.onNewIntent(intent);
    setIntent(intent);
    captureIntentPayload(intent, true);
  }

  void captureIntentPayload(Intent intent, boolean dispatchImmediately) {
    if (intent == null || isDriveQa()) return;
    String action = intent.getAction();
    try {
      JSONObject event = null;
      if (Intent.ACTION_SEND.equals(action) && "text/plain".equals(intent.getType())) {
        String sharedText = intent.getStringExtra(Intent.EXTRA_TEXT);
        String sharedSubject = intent.getStringExtra(Intent.EXTRA_SUBJECT);
        if (sharedText != null && !sharedText.trim().isEmpty()) {
          event = new JSONObject();
          event.put("event", "androidShare");
          event.put("text", sharedText.trim());
          event.put("subject", sharedSubject == null ? "" : sharedSubject.trim());
        }
      } else if (WidgetActionActivity.ACTION.equals(action)) {
        event = WidgetActionActivity.consume(intent.getStringExtra("capability"));
      } else if (ACTION_QUICK_NOTE.equals(action)) {
        event = new JSONObject();
        event.put("event", "androidQuickNote");
      }
      if (event != null) {
        if (dispatchImmediately) updates.cancelForUserPayload();
        if (dispatchImmediately && nativeChannel != null && widgetReady) {
          final String payload = event.toString();
          handler.post(() -> nativeChannel.send(payload));
        } else {
          pendingHostEvents.addLast(event);
        }
      }
    } catch (Exception ignored) {}
  }

  @Override
  public void configureFlutterEngine(FlutterEngine engine) {
    super.configureFlutterEngine(engine);
    // Screenshots while ordinary/unlocked are allowed; task snapshots remain private.
    applyCapturePolicy();
    if (Build.VERSION.SDK_INT >= 33) setRecentsScreenshotEnabled(false);
    fileDrop = new AndroidFileDrop(this, engine.getDartExecutor().getBinaryMessenger());
    nativeChannel = new BasicMessageChannel<>(
        engine.getDartExecutor().getBinaryMessenger(),
        "folio/native",
        StringCodec.INSTANCE
    );
    nativeChannel.setMessageHandler((message, reply) -> {
      try {
        JSONObject j = new JSONObject(message), a = j.getJSONObject("args");
        switch (j.getString("method")) {
          case "androidUpdateCapability": case "androidUpdateInstallerPending": case "androidUpdatePayloadGeneration": case "updateCacheDirectory": case "verifyUpdateManifest": case "canInstallAndroidUpdate":
          case "openAndroidInstallSettings": case "installAndroidUpdate":
            updates.handle(j.getString("method"), a, reply); break;
          case "setScreenProtected":
            screenProtected = a.getBoolean("protected");
            applyCapturePolicy();
            ok(reply, true); break;
          case "voiceStartCapture": case "voiceCaptureStatus": case "voiceFinishCapture":
          case "voiceCancelCapture": case "voiceLoadPlayback": case "voicePlaybackStatus":
          case "voiceSetPlaying": case "voiceSeek": case "voiceReleasePlayback":
            voiceAudio.handle(j.getString("method"), a, reply); break;
          case "asrLibraryPath": case "asrDecode": case "asrCancel": case "asrRelease":
            speechAudio.handle(j.getString("method"), a, reply); break;
          case "setFileDropTarget": ok(reply, fileDrop.setTarget(a)); break;
          case "clearFileDropTarget": ok(reply, fileDrop.clearTarget(a.getString("token"))); break;
          case "renderPdfPage": {
            final String payload = a.getString("data");
            final int index = a.getInt("index"), edge = a.getInt("maxEdge");
            pdfPreviews.execute(() -> {
              try {
                JSONObject rendered = PdfPreview.render(getCacheDir(), payload, index, edge);
                handler.post(() -> ok(reply, rendered));
              } catch (Exception e) {
                handler.post(() -> fail(reply, e));
              }
            });
            break;
          }
          case "readClipboardRich": ok(reply, AndroidRichClipboard.read(this)); break;
          case "directory": ok(reply, getFilesDir().getAbsolutePath()); break;
          case "widgetReady": widgetReady = true; scheduleWidgetRefresh(); ok(reply, true); break;
          case "widgetHide": HomeWidgetProvider.clearNote(this, a.getString("noteId")); ok(reply,true); break;
          case "notifyChanged": if(a.has("noteId") && a.optBoolean("widgetAllow",false)) HomeWidgetProvider.unhide(this,a.getString("noteId")); scheduleWidgetRefresh(); ok(reply,true); break;
          case "consumePendingIntent": {
            JSONObject ev = pendingHostEvents.pollFirst();
            ok(reply, ev == null ? JSONObject.NULL : ev);
            break;
          }
          case "searchDbOpen": if (searchDb != null) searchDb.close(); searchDb = SQLiteDatabase.create(null); ok(reply, true); break;
          case "searchDbClose": if (searchDb != null) { searchDb.close(); searchDb = null; } ok(reply, true); break;
          case "searchDbExec": { String sql = a.getString("sql"); if (sql.startsWith("PRAGMA")) { try (Cursor c = searchDb.rawQuery(sql, null)) { c.moveToFirst(); } } else searchDb.execSQL(sql); ok(reply, true); break; }
          case "searchDbQuery": { JSONArray rows = new JSONArray(); try (Cursor c = searchDb.rawQuery(a.getString("sql"), null)) { while (c.moveToNext()) rows.put(c.getString(0)); } ok(reply, rows); break; }
          case "dbOpen": db = SQLiteDatabase.openOrCreateDatabase(new File(getFilesDir(), "folio.sqlite"), null); ok(reply, true); break;
          case "dbExec": { String sql = a.getString("sql"); if (sql.toUpperCase().startsWith("PRAGMA")) { try (Cursor c = db.rawQuery(sql, null)) { c.moveToFirst(); } } else { db.execSQL(sql); if (!db.inTransaction()) scheduleWidgetRefresh(); } ok(reply, true); break; }
          case "dbQuery": { JSONArray rows = new JSONArray(); try (Cursor c = db.rawQuery(a.getString("sql"), null)) { while (c.moveToNext()) rows.put(c.isNull(0) ? "" : c.getString(0)); } ok(reply, rows); break; }
          case "pick": if (pending != null) throw new IllegalStateException("A file dialog is already open."); pending = reply; startActivityForResult(new Intent(Intent.ACTION_OPEN_DOCUMENT).setType("*/*").addCategory(Intent.CATEGORY_OPENABLE), 10); break;
          case "export": {
            if (pending != null) throw new IllegalStateException("A file dialog is already open.");
            final String name = safe(a.getString("name"));
            final byte[] data = Base64.decode(a.getString("data"), Base64.DEFAULT);
            pending = reply;
            exportBytes = data;
            try {
              startActivityForResult(new Intent(Intent.ACTION_CREATE_DOCUMENT)
                  .setType(exportMime(name)).addCategory(Intent.CATEGORY_OPENABLE)
                  .putExtra(Intent.EXTRA_TITLE, name), 11);
            } catch (Exception e) {
              pending = null;
              exportBytes = null;
              throw e;
            }
            break;
          }
          case "open": { File dir = new File(getCacheDir(), "preview"); dir.mkdirs(); File f = new File(dir, safe(a.getString("name"))); try (FileOutputStream s = new FileOutputStream(f)) { s.write(Base64.decode(a.getString("data"), Base64.DEFAULT)); } Uri uri = Uri.parse("content://" + getPackageName() + ".preview/" + Uri.encode(f.getName())); Intent intent = new Intent(Intent.ACTION_VIEW).setDataAndType(uri, getContentResolver().getType(uri)).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION); startActivity(intent); ok(reply, true); break; }
          case "googleDriveQaProfile": ok(reply, isDriveQa()); break;
          case "googleDriveAvailability": ok(reply, googleDriveAuth.available()); break;
          case "openUrl": { String raw = a.getString("url").trim(); Uri uri = Uri.parse(raw); String scheme = uri.getScheme() == null ? "" : uri.getScheme().toLowerCase(); if (scheme.equals("javascript") || scheme.equals("vbscript") || scheme.equals("data") || scheme.isEmpty()) throw new IllegalArgumentException("Unsupported URI scheme."); startActivity(new Intent(Intent.ACTION_VIEW, uri)); ok(reply, true); break; }
          case "authenticate": authenticate(() -> ok(reply, true), () -> ok(reply, false)); break;
          case "protect": ok(reply, encrypt(a.getString("data"))); break;
          case "unprotectSecret": ok(reply, decrypt(a.getString("data"))); break;
          case "unprotect": { String data = a.getString("data"); authenticate(() -> { try { ok(reply, decrypt(data)); } catch (Exception e) { fail(reply, e); } }, () -> fail(reply, new SecurityException("Device verification was cancelled or is unavailable."))); break; }
          case "quit": ok(reply, true); finish(); break;
          default: throw new UnsupportedOperationException(j.getString("method"));
        }
      } catch (Exception e) { fail(reply, e); }
    });
  }

  static String exportMime(String name) {
    final String lower = name.toLowerCase(java.util.Locale.ROOT);
    if (lower.endsWith(".pdf")) return "application/pdf";
    if (lower.endsWith(".m4a")) return "audio/mp4";
    if (lower.endsWith(".mp3")) return "audio/mpeg";
    if (lower.endsWith(".wav")) return "audio/wav";
    if (lower.endsWith(".ogg")) return "audio/ogg";
    if (lower.endsWith(".html") || lower.endsWith(".htm")) return "text/html";
    return "application/octet-stream";
  }

  static String safe(String name) { return new File(name.replace('\\', '_')).getName(); }

  void authenticate(Runnable yes, Runnable no) {
    java.util.concurrent.atomic.AtomicBoolean complete = new java.util.concurrent.atomic.AtomicBoolean(false);
    privateAuthentications++;
    applyCapturePolicy();
    Runnable success = () -> { if (complete.compareAndSet(false, true)) {
      try { yes.run(); } finally { privateAuthentications--; applyCapturePolicy(); }
    } };
    Runnable failure = () -> { if (complete.compareAndSet(false, true)) {
      try { no.run(); } finally { privateAuthentications--; applyCapturePolicy(); }
    } };
    try {
    BiometricPrompt.Builder builder = new BiometricPrompt.Builder(this)
        .setTitle("Protected note")
        .setSubtitle("Verify your identity to access this note");
    if (Build.VERSION.SDK_INT >= 30) {
      builder.setAllowedAuthenticators(
          android.hardware.biometrics.BiometricManager.Authenticators.BIOMETRIC_STRONG
              | android.hardware.biometrics.BiometricManager.Authenticators.DEVICE_CREDENTIAL
      );
    } else {
      builder.setNegativeButton("Cancel", getMainExecutor(), (d, w) -> failure.run());
    }
    builder.build().authenticate(
        new CancellationSignal(),
        getMainExecutor(),
        new BiometricPrompt.AuthenticationCallback() {
          @Override public void onAuthenticationSucceeded(BiometricPrompt.AuthenticationResult result) { success.run(); }
          @Override public void onAuthenticationError(int code, CharSequence text) { failure.run(); }
        }
    );
    } catch (RuntimeException e) { failure.run(); }
  }

  javax.crypto.SecretKey key() throws Exception {
    KeyStore store = KeyStore.getInstance("AndroidKeyStore");
    store.load(null);
    if (!store.containsAlias("FolioNotes")) {
      KeyGenerator g = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore");
      g.init(new KeyGenParameterSpec.Builder("FolioNotes", KeyProperties.PURPOSE_ENCRYPT | KeyProperties.PURPOSE_DECRYPT)
          .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
          .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
          .build());
      g.generateKey();
    }
    return (javax.crypto.SecretKey) store.getKey("FolioNotes", null);
  }

  String encrypt(String value) throws Exception {
    Cipher c = Cipher.getInstance("AES/GCM/NoPadding");
    c.init(Cipher.ENCRYPT_MODE, key());
    byte[] encrypted = c.doFinal(value.getBytes(StandardCharsets.UTF_8));
    return Base64.encodeToString(c.getIV(), Base64.NO_WRAP) + ":" + Base64.encodeToString(encrypted, Base64.NO_WRAP);
  }

  String decrypt(String value) throws Exception {
    String[] parts = value.split(":");
    Cipher c = Cipher.getInstance("AES/GCM/NoPadding");
    c.init(Cipher.DECRYPT_MODE, key(), new GCMParameterSpec(128, Base64.decode(parts[0], Base64.DEFAULT)));
    return new String(c.doFinal(Base64.decode(parts[1], Base64.DEFAULT)), StandardCharsets.UTF_8);
  }

  @Override
  public void onActivityResult(int request, int result, Intent data) {
    super.onActivityResult(request, result, data);
    if (googleDriveAuth.onActivityResult(request, result, data)) return;
    if (updates.onActivityResult(request)) return;
    if (request != 10 && request != 11) return;
    BasicMessageChannel.Reply<String> reply = pending;
    pending = null;
    if (reply == null) return;
    if (result != RESULT_OK || data == null) { ok(reply, request == 11 ? false : null); return; }
    try {
      Uri uri = data.getData();
      if (request == 11) {
        try (OutputStream s = getContentResolver().openOutputStream(uri)) { s.write(exportBytes); }
        exportBytes = null;
        ok(reply, true);
      } else {
        String name = "Attachment";
        try (Cursor c = getContentResolver().query(uri, null, null, null, null)) {
          if (c != null && c.moveToFirst()) {
            int i = c.getColumnIndex(OpenableColumns.DISPLAY_NAME);
            if (i >= 0) name = c.getString(i);
          }
        }
        int limit = name.toLowerCase().endsWith(".folio") ? 256 : 25;
        ByteArrayOutputStream bytes = new ByteArrayOutputStream();
        try (InputStream s = getContentResolver().openInputStream(uri)) {
          byte[] buffer = new byte[8192];
          int count;
          while ((count = s.read(buffer)) != -1) {
            bytes.write(buffer, 0, count);
            if (bytes.size() > limit * 1024 * 1024) throw new IOException("Choose a file smaller than 25 MB.");
          }
        }
        JSONObject file = new JSONObject();
        file.put("name", name);
        file.put("data", Base64.encodeToString(bytes.toByteArray(), Base64.NO_WRAP));
        ok(reply, file);
      }
    } catch (Exception e) { fail(reply, e); }
  }

  static void ok(BasicMessageChannel.Reply<String> reply, Object value) {
    try {
      JSONObject r = new JSONObject();
      r.put("value", value == null ? JSONObject.NULL : value);
      reply.reply(r.toString());
    } catch (Exception e) { fail(reply, e); }
  }

  static void fail(BasicMessageChannel.Reply<String> reply, Exception e) {
    try {
      JSONObject r = new JSONObject();
      r.put("error", e.getMessage() == null ? e.toString() : e.getMessage());
      reply.reply(r.toString());
    } catch (Exception ignored) {
      reply.reply("{\"error\":\"Native operation failed\"}");
    }
  }
}
