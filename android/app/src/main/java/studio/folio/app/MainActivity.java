package studio.folio.app;

import android.app.*;
import android.content.*;
import android.database.Cursor;
import android.database.sqlite.SQLiteDatabase;
import android.graphics.Bitmap;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.pdf.PdfRenderer;
import android.hardware.biometrics.BiometricPrompt;
import android.net.Uri;
import android.os.*;
import android.provider.MediaStore;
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
  BasicMessageChannel<String> nativeChannel;
  BasicMessageChannel.Reply<String> pending;
  byte[] exportBytes;
  File pendingScanFile;
  JSONObject pendingHostEvent;
  final Handler handler = new Handler(Looper.getMainLooper());

  @Override
  protected void onCreate(Bundle savedInstanceState) {
    super.onCreate(savedInstanceState);
    captureIntentPayload(getIntent(), false);
  }

  @Override
  protected void onNewIntent(Intent intent) {
    super.onNewIntent(intent);
    setIntent(intent);
    captureIntentPayload(intent, true);
  }

  void captureIntentPayload(Intent intent, boolean dispatchImmediately) {
    if (intent == null) return;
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
      } else if (ACTION_QUICK_NOTE.equals(action)) {
        event = new JSONObject();
        event.put("event", "androidQuickNote");
      }
      if (event != null) {
        if (dispatchImmediately && nativeChannel != null) {
          final String payload = event.toString();
          handler.post(() -> nativeChannel.send(payload));
        } else {
          pendingHostEvent = event;
        }
      }
    } catch (Exception ignored) {}
  }

  @Override
  public void configureFlutterEngine(FlutterEngine engine) {
    super.configureFlutterEngine(engine);
    // Screenshots and app-switcher thumbnails must not expose protected notes.
    getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);
    nativeChannel = new BasicMessageChannel<>(
        engine.getDartExecutor().getBinaryMessenger(),
        "folio/native",
        StringCodec.INSTANCE
    );
    nativeChannel.setMessageHandler((message, reply) -> {
      try {
        JSONObject j = new JSONObject(message), a = j.getJSONObject("args");
        switch (j.getString("method")) {
          case "directory": ok(reply, getFilesDir().getAbsolutePath()); break;
          case "consumePendingIntent": {
            JSONObject ev = pendingHostEvent;
            pendingHostEvent = null;
            ok(reply, ev == null ? JSONObject.NULL : ev);
            break;
          }
          case "dbOpen": db = SQLiteDatabase.openOrCreateDatabase(new File(getFilesDir(), "folio.sqlite"), null); ok(reply, true); break;
          case "dbExec": { String sql = a.getString("sql"); if (sql.toUpperCase().startsWith("PRAGMA")) { try (Cursor c = db.rawQuery(sql, null)) { c.moveToFirst(); } } else db.execSQL(sql); ok(reply, true); break; }
          case "dbQuery": { JSONArray rows = new JSONArray(); try (Cursor c = db.rawQuery(a.getString("sql"), null)) { while (c.moveToNext()) rows.put(c.isNull(0) ? "" : c.getString(0)); } ok(reply, rows); break; }
          case "pick": if (pending != null) throw new IllegalStateException("A file dialog is already open."); pending = reply; startActivityForResult(new Intent(Intent.ACTION_OPEN_DOCUMENT).setType("*/*").addCategory(Intent.CATEGORY_OPENABLE), 10); break;
          case "pickMultiple": if (pending != null) throw new IllegalStateException("A file dialog is already open."); pending = reply; startActivityForResult(new Intent(Intent.ACTION_OPEN_DOCUMENT).setType("*/*").addCategory(Intent.CATEGORY_OPENABLE).putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true), 12); break;
          case "scanDocument": {
            if (pending != null) throw new IllegalStateException("A capture dialog is already open.");
            File dir = new File(getCacheDir(), "preview");
            dir.mkdirs();
            File scanOut = new File(dir, "scan_" + System.currentTimeMillis() + ".jpg");
            pendingScanFile = scanOut;
            Uri uri = Uri.parse("content://studio.folio.app.preview/" + Uri.encode(scanOut.getName()));
            Intent cam = new Intent(MediaStore.ACTION_IMAGE_CAPTURE)
                .putExtra(MediaStore.EXTRA_OUTPUT, uri)
                .addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION | Intent.FLAG_GRANT_READ_URI_PERMISSION);
            pending = reply;
            startActivityForResult(cam, 13);
            break;
          }
          case "pdfInfo": ok(reply, pdfInfo(a.getString("data"))); break;
          case "pdfRenderPage": ok(reply, pdfRenderPage(a.getString("data"), a.optInt("page", 0), a.optInt("width", 1200))); break;
          case "export": if (pending != null) throw new IllegalStateException("A file dialog is already open."); pending = reply; exportBytes = Base64.decode(a.getString("data"), Base64.DEFAULT); startActivityForResult(new Intent(Intent.ACTION_CREATE_DOCUMENT).setType("application/octet-stream").addCategory(Intent.CATEGORY_OPENABLE).putExtra(Intent.EXTRA_TITLE, safe(a.getString("name"))), 11); break;
          case "open": { File dir = new File(getCacheDir(), "preview"); dir.mkdirs(); File f = new File(dir, safe(a.getString("name"))); try (FileOutputStream s = new FileOutputStream(f)) { s.write(Base64.decode(a.getString("data"), Base64.DEFAULT)); } Uri uri = Uri.parse("content://studio.folio.app.preview/" + Uri.encode(f.getName())); Intent intent = new Intent(Intent.ACTION_VIEW).setDataAndType(uri, getContentResolver().getType(uri)).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION); startActivity(intent); ok(reply, true); break; }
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

  static String safe(String name) { return new File(name.replace('\\', '_')).getName(); }

  void authenticate(Runnable yes, Runnable no) {
    java.util.concurrent.atomic.AtomicBoolean complete = new java.util.concurrent.atomic.AtomicBoolean(false);
    Runnable success = () -> { if (complete.compareAndSet(false, true)) yes.run(); };
    Runnable failure = () -> { if (complete.compareAndSet(false, true)) no.run(); };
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
    if (request != 10 && request != 11 && request != 12 && request != 13) return;
    BasicMessageChannel.Reply<String> reply = pending;
    pending = null;
    if (reply == null) return;
    if (request == 13) {
      File captured = pendingScanFile;
      pendingScanFile = null;
      if (result != RESULT_OK || captured == null || !captured.exists() || captured.length() == 0) {
        if (captured != null) captured.delete();
        ok(reply, null);
        return;
      }
      try {
        byte[] imgBytes = readFileBytes(captured, 25);
        captured.delete();
        JSONObject file = new JSONObject();
        file.put("name", captured.getName());
        file.put("data", Base64.encodeToString(imgBytes, Base64.NO_WRAP));
        ok(reply, file);
      } catch (Exception e) {
        captured.delete();
        fail(reply, e);
      }
      return;
    }
    if (result != RESULT_OK || data == null) {
      if (request == 11) ok(reply, false);
      else if (request == 12) ok(reply, new JSONArray());
      else ok(reply, null);
      return;
    }
    try {
      if (request == 11) {
        Uri uri = data.getData();
        try (OutputStream s = getContentResolver().openOutputStream(uri)) { s.write(exportBytes); }
        exportBytes = null;
        ok(reply, true);
      } else if (request == 12) {
        JSONArray list = new JSONArray();
        ClipData clip = data.getClipData();
        if (clip != null) {
          for (int idx = 0; idx < clip.getItemCount(); idx++) {
            Uri u = clip.getItemAt(idx).getUri();
            if (u != null) list.put(readUriAttachment(u));
          }
        } else if (data.getData() != null) {
          list.put(readUriAttachment(data.getData()));
        }
        ok(reply, list);
      } else {
        ok(reply, readUriAttachment(data.getData()));
      }
    } catch (Exception e) { fail(reply, e); }
  }

  JSONObject readUriAttachment(Uri uri) throws Exception {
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
    return file;
  }

  byte[] readFileBytes(File f, int maxMb) throws IOException {
    if (f.length() > maxMb * 1024L * 1024L) throw new IOException("File exceeds " + maxMb + " MB limit.");
    ByteArrayOutputStream out = new ByteArrayOutputStream((int) f.length());
    try (InputStream in = new FileInputStream(f)) {
      byte[] buf = new byte[8192];
      int n;
      while ((n = in.read(buf)) != -1) out.write(buf, 0, n);
    }
    return out.toByteArray();
  }

  JSONObject pdfInfo(String base64Pdf) throws Exception {
    File tmp = File.createTempFile("folio_pdf_", ".pdf", getCacheDir());
    try {
      try (FileOutputStream os = new FileOutputStream(tmp)) {
        os.write(Base64.decode(base64Pdf, Base64.DEFAULT));
      }
      try (ParcelFileDescriptor pfd = ParcelFileDescriptor.open(tmp, ParcelFileDescriptor.MODE_READ_ONLY);
           PdfRenderer renderer = new PdfRenderer(pfd)) {
        int count = renderer.getPageCount();
        JSONArray sizes = new JSONArray();
        int limit = Math.min(count, 200);
        for (int i = 0; i < limit; i++) {
          try (PdfRenderer.Page page = renderer.openPage(i)) {
            JSONObject sz = new JSONObject();
            sz.put("width", page.getWidth());
            sz.put("height", page.getHeight());
            sizes.put(sz);
          }
        }
        JSONObject res = new JSONObject();
        res.put("pageCount", count);
        res.put("isPasswordProtected", false);
        res.put("sizes", sizes);
        return res;
      }
    } finally {
      tmp.delete();
    }
  }

  JSONObject pdfRenderPage(String base64Pdf, int pageIndex, int targetWidth) throws Exception {
    File tmp = File.createTempFile("folio_pdf_", ".pdf", getCacheDir());
    try {
      try (FileOutputStream os = new FileOutputStream(tmp)) {
        os.write(Base64.decode(base64Pdf, Base64.DEFAULT));
      }
      try (ParcelFileDescriptor pfd = ParcelFileDescriptor.open(tmp, ParcelFileDescriptor.MODE_READ_ONLY);
           PdfRenderer renderer = new PdfRenderer(pfd)) {
        int count = renderer.getPageCount();
        if (count <= 0) throw new IllegalStateException("PDF document has no pages.");
        int clamped = Math.max(0, Math.min(pageIndex, count - 1));
        try (PdfRenderer.Page page = renderer.openPage(clamped)) {
          int destW = Math.max(120, Math.min(targetWidth, 2400));
          double aspect = page.getWidth() > 0 ? ((double) page.getHeight() / (double) page.getWidth()) : 1.414;
          int destH = Math.max(120, Math.min((int) Math.round(destW * aspect), 3600));
          Bitmap bmp = Bitmap.createBitmap(destW, destH, Bitmap.Config.ARGB_8888);
          try {
            Canvas canvas = new Canvas(bmp);
            canvas.drawColor(Color.WHITE);
            page.render(bmp, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY);
            ByteArrayOutputStream png = new ByteArrayOutputStream();
            bmp.compress(Bitmap.CompressFormat.PNG, 100, png);
            JSONObject res = new JSONObject();
            res.put("data", Base64.encodeToString(png.toByteArray(), Base64.NO_WRAP));
            res.put("width", destW);
            res.put("height", destH);
            res.put("pageCount", count);
            return res;
          } finally {
            bmp.recycle();
          }
        }
      }
    } finally {
      tmp.delete();
    }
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
