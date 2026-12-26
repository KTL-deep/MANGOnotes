package studio.folio.app;

import android.content.Context;
import android.database.Cursor;
import android.database.sqlite.SQLiteDatabase;
import java.io.File;
import java.util.ArrayList;
import java.util.List;
import java.util.HashSet;
import org.json.JSONArray;
import org.json.JSONObject;

/** Read-only projection. Nothing from a note is persisted by the widget. */
final class WidgetNotes implements AutoCloseable {
  final SQLiteDatabase db;
  final Context context;
  WidgetNotes(Context context) {
    this.context=context;
    SQLiteDatabase opened = null;
    try {
      File file = new File(context.getFilesDir(), "folio.sqlite");
      if (file.isFile()) opened = SQLiteDatabase.openDatabase(file.getPath(), null,
          SQLiteDatabase.OPEN_READONLY | SQLiteDatabase.NO_LOCALIZED_COLLATORS);
    } catch (RuntimeException ignored) {}
    db = opened;
  }
  public void close() { if (db != null) db.close(); }

  static final class Item {
    final String id, text;
    final boolean done;
    Item(String id, String text, boolean done) { this.id=id; this.text=text; this.done=done; }
  }
  static final class Note {
    final String id, title, preview;
    final long updated;
    final List<Item> items;
    Note(String id, String title, String preview, long updated, List<Item> items) {
      this.id=id; this.title=title; this.preview=preview; this.updated=updated; this.items=items;
    }
  }
  static String bounded(String value, int max) {
    String clean=value.replaceAll("\\s+", " ").trim();
    int count=clean.codePointCount(0, clean.length());
    return count <= max ? clean : clean.substring(0, clean.offsetByCodePoints(0,max))+"…";
  }
  static boolean eligible(JSONObject j) {
    return !j.optBoolean("locked", false) && !j.optBoolean("purged", false)
        && j.isNull("deleted") && j.optString("cipher", "").isEmpty()
        && !j.optString("id", "").isEmpty() && !"deleted".equals(j.optString("folder"));
  }
  static Note project(JSONObject j) {
    if (!eligible(j)) return null;
    String title=bounded(j.optString("title",""), 120);
    StringBuilder preview=new StringBuilder();
    List<Item> items=new ArrayList<>();
    HashSet<String> ids=new HashSet<>();
    JSONArray blocks=j.optJSONArray("blocks");
    if (blocks != null) {
      for (int i=0;i<blocks.length();i++) {
        JSONObject b=blocks.optJSONObject(i);
        if (b==null) continue;
        String type=b.optString("type"), id=b.optString("id");
        if (!"text".equals(type) && !"check".equals(type)) continue;
        String text=bounded(b.optString("text",""),160);
        if ("check".equals(type) && !id.isEmpty() && ids.add(id))
          items.add(new Item(id,text,b.optBoolean("done")));
        if (title.isEmpty() && !text.isEmpty()) title=bounded(text,120);
        else if (preview.length()<240 && !text.isEmpty()) preview.append(text).append(' ');
      }
    }
    return new Note(j.optString("id"),title,bounded(preview.toString(),240),
        j.optLong("updated"),items);
  }
  boolean accessible(JSONObject json) {
    if (!eligible(json) || HomeWidgetProvider.hidden(context,json.optString("id"))) return false;
    String folder=json.optString("folder","notes");
    if (java.util.Arrays.asList("notes","quick_notes","imported","call_recordings").contains(folder)) return true;
    try (Cursor c=db.rawQuery("SELECT payload FROM records WHERE kind='folder' AND id=?",new String[]{folder})) {
      if (!c.moveToFirst()) return false;
      JSONObject f=new JSONObject(c.getString(0));
      return !f.optBoolean("removed") && f.isNull("rule");
    } catch (Exception ignored) { return false; }
  }
  Note find(String id) {
    if (db==null || id==null || id.isEmpty()) return null;
    try (Cursor c=db.rawQuery("SELECT payload FROM records WHERE kind='note' AND id=?",new String[]{id})) {
      if (c.moveToFirst()) {
        JSONObject j=new JSONObject(c.getString(0));
        if (accessible(j)) return project(j);
      }
    } catch (Exception ignored) {}
    return null;
  }
  List<Note> list(boolean checklist) {
    List<Note> notes=new ArrayList<>();
    if (db==null) return notes;
    try (Cursor c=db.rawQuery("SELECT payload FROM records WHERE kind='note'", null)) {
      while(c.moveToNext()) {
        JSONObject j=new JSONObject(c.getString(0));
        if (!accessible(j)) continue;
        Note n=project(j);
        if (n!=null && (!checklist || !n.items.isEmpty()))
          notes.add(new Note(n.id,n.title,"",n.updated,java.util.Collections.emptyList()));
      }
      notes.sort((a,b)->Long.compare(b.updated,a.updated));
    } catch (Exception ignored) { notes.clear(); }
    return notes;
  }
  String pref(String key,String fallback) {
    if (db!=null) try(Cursor c=db.rawQuery("SELECT value FROM settings WHERE id=?",new String[]{key})) {
      if(c.moveToFirst()) return c.getString(0);
    } catch(RuntimeException ignored) {}
    return fallback;
  }
}
