package studio.folio.app;

import android.content.Context;
import android.database.Cursor;
import android.database.sqlite.SQLiteDatabase;
import android.util.JsonReader;
import android.util.JsonToken;
import java.io.StringReader;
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
  /** Read only access-control fields first. Skip (do not parse into a
   * tree or retain) all title/body/tag/attachment data until permitted. */
  static JSONObject accessFields(String raw) throws Exception {
    JSONObject meta=new JSONObject();
    try(JsonReader r=new JsonReader(new StringReader(raw))) {
      r.beginObject();
      while(r.hasNext()) {
        String key=r.nextName();
        if(java.util.Arrays.asList("id","folder","cipher").contains(key)) {
          if(r.peek()==JsonToken.STRING) {
            String value=r.nextString();
            // The cipher itself is not needed, only whether it exists.
            meta.put(key,"cipher".equals(key)&&!value.isEmpty()?"present":value);
          } else if(r.peek()==JsonToken.NULL) { r.nextNull(); }
          else { throw new IllegalArgumentException("Invalid note metadata"); }
        } else if("locked".equals(key)||"purged".equals(key)) {
          if(r.peek()!=JsonToken.BOOLEAN) throw new IllegalArgumentException("Invalid note metadata");
          meta.put(key,r.nextBoolean());
        } else if("deleted".equals(key)) {
          if(r.peek()==JsonToken.NULL) r.nextNull();
          else { r.skipValue(); meta.put(key,true); }
        } else r.skipValue();
      }
      r.endObject();
    }
    return meta;
  }
  static Note project(JSONObject j) {
    if (!eligible(j)) return null;
    String title=bounded(j.optString("title",""), 120);
    StringBuilder preview=new StringBuilder();
    List<Item> items=new ArrayList<>();
    HashSet<String> ids=new HashSet<>(), duplicates=new HashSet<>();
    JSONArray blocks=j.optJSONArray("blocks");
    if (blocks != null) {
      for (int i=0;i<blocks.length();i++) {
        JSONObject b=blocks.optJSONObject(i);
        if (b==null) continue;
        String type=b.optString("type"), id=b.optString("id");
        if (!"text".equals(type) && !"check".equals(type)) continue;
        String text=bounded(b.optString("text",""),160);
        if ("check".equals(type) && !id.isEmpty()) {
          if(ids.add(id)) items.add(new Item(id,text,b.optBoolean("done")));
          else duplicates.add(id);
        }
        if (title.isEmpty() && !text.isEmpty()) title=bounded(text,120);
        else if (preview.length()<240 && !text.isEmpty()) preview.append(text).append(' ');
      }
    }
    items.removeIf(item->duplicates.contains(item.id));
    return new Note(j.optString("id"),title,bounded(preview.toString(),240),
        j.optLong("updated"),items);
  }
  boolean accessible(JSONObject json) {
    if (!eligible(json) || HomeWidgetProvider.hidden(context,json.optString("id"))) return false;
    String folder=json.optString("folder","notes");
    HashSet<String> visited=new HashSet<>();
    while(folder!=null&&!java.util.Arrays.asList("notes","quick_notes","imported","call_recordings").contains(folder)) {
      if(!visited.add(folder)) return false;
      try (Cursor c=db.rawQuery("SELECT payload FROM records WHERE kind='folder' AND id=?",new String[]{folder})) {
        if (!c.moveToFirst()) return false;
        JSONObject f=new JSONObject(c.getString(0));
        if(f.optBoolean("removed")||!f.isNull("rule")) return false;
        folder=f.isNull("parent")?null:f.optString("parent");
      } catch (Exception ignored) { return false; }
    }
    return true;
  }
  Note find(String id) {
    if (db==null || id==null || id.isEmpty()) return null;
    try (Cursor c=db.rawQuery("SELECT payload FROM records WHERE kind='note' AND id=?",new String[]{id})) {
      if (c.moveToFirst()) {
        String raw=c.getString(0);
        if (accessible(accessFields(raw))) return project(new JSONObject(raw));
      }
    } catch (Exception ignored) {}
    return null;
  }
  List<Note> list(boolean checklist) {
    List<Note> notes=new ArrayList<>();
    if (db==null) return notes;
    try (Cursor c=db.rawQuery("SELECT payload FROM records WHERE kind='note'", null)) {
      while(c.moveToNext()) {
        String raw=c.getString(0);
        if (!accessible(accessFields(raw))) continue;
        Note n=project(new JSONObject(raw));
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
