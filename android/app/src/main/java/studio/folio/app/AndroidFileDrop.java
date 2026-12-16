package studio.folio.app;

import android.app.Activity;
import android.content.ClipData;
import android.content.ClipDescription;
import android.content.ContentResolver;
import android.database.Cursor;
import android.net.Uri;
import android.os.Handler;
import android.os.Looper;
import android.provider.DocumentsContract;
import android.provider.OpenableColumns;
import android.util.Base64;
import android.view.DragAndDropPermissions;
import android.view.DragEvent;
import android.view.View;
import android.view.ViewGroup;
import android.webkit.MimeTypeMap;
import io.flutter.embedding.android.FlutterView;
import io.flutter.plugin.common.BasicMessageChannel;
import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.StringCodec;
import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/** Receives files from Android multi-window drag sources without persisting grants. */
final class AndroidFileDrop implements View.OnDragListener {
  private static final int MAX_FILES = 10;
  private static final int FILE_LIMIT = 25 * 1024 * 1024;
  private static final int BATCH_LIMIT = 40 * 1024 * 1024;

  private record Target(String token, double left, double top, double right, double bottom) {
    boolean contains(double x, double y) {
      return x >= left && x < right && y >= top && y < bottom;
    }
  }

  private final Activity activity;
  private final BasicMessageChannel<String> channel;
  private final Handler ui = new Handler(Looper.getMainLooper());
  private final ExecutorService worker = Executors.newSingleThreadExecutor();
  private FlutterView flutterView;
  private volatile Target target;
  private String dragToken;
  private boolean hovering;
  private boolean reading;
  private DragAndDropPermissions activeGrant;
  private volatile boolean closed;

  AndroidFileDrop(Activity activity, BinaryMessenger messenger) {
    this.activity = activity;
    channel = new BasicMessageChannel<>(messenger, "folio/file-drop", StringCodec.INSTANCE);
  }

  void attach(View root) {
    flutterView = findFlutterView(root);
    if (flutterView != null) flutterView.setOnDragListener(this);
  }

  private static FlutterView findFlutterView(View view) {
    if (view instanceof FlutterView) return (FlutterView) view;
    if (view instanceof ViewGroup) {
      ViewGroup group = (ViewGroup) view;
      for (int i = 0; i < group.getChildCount(); i++) {
        FlutterView child = findFlutterView(group.getChildAt(i));
        if (child != null) return child;
      }
    }
    return null;
  }

  boolean setTarget(JSONObject args) throws JSONException {
    Target next = new Target(args.getString("token"), args.getDouble("left"),
        args.getDouble("top"), args.getDouble("right"), args.getDouble("bottom"));
    if (closed || next.token().isEmpty() || !Double.isFinite(next.left()) ||
        !Double.isFinite(next.top()) || !Double.isFinite(next.right()) ||
        !Double.isFinite(next.bottom()) || next.right() <= next.left() ||
        next.bottom() <= next.top()) return false;
    if (target != null && !target.token().equals(next.token())) setHover(false);
    target = next;
    return flutterView != null;
  }

  boolean clearTarget(String token) {
    if (target == null || !target.token().equals(token)) return false;
    setHover(false);
    target = null;
    return true;
  }

  private boolean isCurrent(String token) {
    Target current = target;
    return !closed && current != null && token != null && current.token().equals(token);
  }

  private static boolean advertisesFiles(ClipDescription description) {
    if (description == null) return false;
    for (int i = 0; i < description.getMimeTypeCount(); i++) {
      String mime = description.getMimeType(i);
      if (mime != null && !DocumentsContract.Document.MIME_TYPE_DIR.equals(mime) &&
          (!mime.startsWith("text/") || "text/uri-list".equals(mime) ||
              "text/markdown".equals(mime) || "text/csv".equals(mime))) return true;
    }
    return false;
  }

  private boolean inside(View view, DragEvent event) {
    Target current = target;
    if (current == null || closed) return false;
    float density = view.getResources().getDisplayMetrics().density;
    if (!current.contains(event.getX() / density, event.getY() / density)) return false;
    if (dragToken == null) dragToken = current.token();
    return isCurrent(dragToken);
  }

  private void setHover(boolean over) {
    if (over == hovering) return;
    hovering = over;
    if (closed || dragToken == null) return;
    try {
      channel.send(new JSONObject().put("event", "hover").put("token", dragToken)
          .put("over", over).toString());
    } catch (JSONException ignored) { }
  }

  @Override public boolean onDrag(View view, DragEvent event) {
    switch (event.getAction()) {
      case DragEvent.ACTION_DRAG_STARTED:
        setHover(false);
        dragToken = null;
        return !reading && target != null && advertisesFiles(event.getClipDescription());
      case DragEvent.ACTION_DRAG_ENTERED:
      case DragEvent.ACTION_DRAG_LOCATION:
        setHover(inside(view, event));
        return true;
      case DragEvent.ACTION_DRAG_EXITED:
        setHover(false);
        return true;
      case DragEvent.ACTION_DRAG_ENDED:
        setHover(false);
        dragToken = null;
        return true;
      case DragEvent.ACTION_DROP:
        boolean eligible = !reading && inside(view, event);
        setHover(false);
        return eligible && readDrop(event, dragToken);
      default:
        return false;
    }
  }

  private boolean readDrop(DragEvent event, String token) {
    ClipData data = event.getClipData();
    if (data == null) return false;
    List<Uri> uris = new ArrayList<>();
    for (int i = 0; i < Math.min(data.getItemCount(), MAX_FILES); i++) {
      Uri uri = data.getItemAt(i).getUri();
      if (uri != null && ContentResolver.SCHEME_CONTENT.equals(uri.getScheme()) &&
          uri.getAuthority() != null) uris.add(uri);
    }
    if (uris.isEmpty()) return false;
    final DragAndDropPermissions grant;
    try {
      grant = activity.requestDragAndDropPermissions(event);
    } catch (SecurityException invalidGrant) {
      return false;
    }

    reading = true;
    activeGrant = grant;
    int skipped = data.getItemCount() - uris.size();
    try {
      worker.execute(() -> {
        String message = null;
        try {
          message = readFiles(token, uris, skipped);
        } finally {
          final String payload = message;
          ui.post(() -> {
            releaseGrant();
            reading = false;
            if (payload != null && isCurrent(token)) channel.send(payload);
          });
        }
      });
    } catch (RuntimeException rejected) {
      reading = false;
      releaseGrant();
      return false;
    }
    return true;
  }

  private String readFiles(String token, List<Uri> uris, int skipped) {
    ContentResolver resolver = activity.getContentResolver();
    JSONArray files = new JSONArray();
    int remaining = BATCH_LIMIT;
    for (Uri uri : uris) {
      if (!isCurrent(token)) return null;
      try {
        String mime = resolver.getType(uri);
        if (DocumentsContract.Document.MIME_TYPE_DIR.equals(mime)) throw new IOException("Directory");
        int limit = Math.min(FILE_LIMIT, remaining);
        String name = fileName(resolver, uri, limit);
        if (mime != null && name.lastIndexOf('.') <= 0) {
          String suffix = MimeTypeMap.getSingleton().getExtensionFromMimeType(mime);
          if (suffix != null && suffix.matches("[A-Za-z0-9]+")) name += "." + suffix;
        }
        ByteArrayOutputStream bytes = new ByteArrayOutputStream();
        try (InputStream input = resolver.openInputStream(uri)) {
          if (input == null) throw new IOException("File unavailable");
          byte[] chunk = new byte[8192];
          for (int count; (count = input.read(chunk, 0,
              Math.min(chunk.length, limit - bytes.size() + 1))) != -1;) {
            if (!isCurrent(token)) return null;
            if (count > limit - bytes.size()) throw new IOException("File too large");
            bytes.write(chunk, 0, count);
          }
        }
        remaining -= bytes.size();
        files.put(new JSONObject().put("name", name)
            .put("data", Base64.encodeToString(bytes.toByteArray(), Base64.NO_WRAP)));
      } catch (IOException | RuntimeException | JSONException unavailable) {
        skipped++;
      }
    }
    if (!isCurrent(token)) return null;
    try {
      return new JSONObject().put("event", "drop").put("token", token)
          .put("files", files).put("skipped", skipped).toString();
    } catch (JSONException impossible) {
      return null;
    }
  }

  private static String fileName(ContentResolver resolver, Uri uri, int limit) throws IOException {
    String name = null;
    try (Cursor cursor = resolver.query(uri,
        new String[]{OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE}, null, null, null)) {
      if (cursor != null && cursor.moveToFirst()) {
        int size = cursor.getColumnIndex(OpenableColumns.SIZE);
        if (size >= 0 && !cursor.isNull(size) && cursor.getLong(size) > limit) {
          throw new IOException("File too large");
        }
        int display = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME);
        if (display >= 0) name = cursor.getString(display);
      }
    } catch (IllegalArgumentException ignored) {
      // Some providers implement streams, but not OpenableColumns.
    }
    if (name == null || name.trim().isEmpty()) name = "Attachment";
    return name.replaceAll("[/\\\\\\p{Cntrl}]", "_");
  }

  private void releaseGrant() {
    DragAndDropPermissions grant = activeGrant;
    activeGrant = null;
    if (grant != null) {
      try { grant.release(); }
      catch (RuntimeException ignored) { }
    }
  }

  void close() {
    closed = true;
    target = null;
    if (flutterView != null) flutterView.setOnDragListener(null);
    releaseGrant();
    worker.shutdownNow();
  }
}
