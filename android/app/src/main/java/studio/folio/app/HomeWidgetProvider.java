package studio.folio.app;

import android.app.PendingIntent;
import android.appwidget.AppWidgetManager;
import android.appwidget.AppWidgetProvider;
import android.content.*;
import android.content.res.Configuration;
import android.os.Bundle;
import android.net.Uri;
import android.view.View;
import android.widget.RemoteViews;
import java.text.DateFormat;
import java.util.Date;

/** Widget preferences contain only widget IDs and selected note IDs. */
public class HomeWidgetProvider extends AppWidgetProvider {
  static final String QUICK="quick", NOTE="note", CHECK="check";
  static final String EXTRA_KIND="kind", EXTRA_ACTION="widgetAction", EXTRA_BLOCK="block",
      EXTRA_EXPECTED="expected", EXTRA_NOTE="note";
  static final int[] ROWS={R.id.widget_row0,R.id.widget_row1,R.id.widget_row2,R.id.widget_row3};
  static android.content.SharedPreferences prefs(Context c) {
    return c.getSharedPreferences("mango_widgets",Context.MODE_PRIVATE);
  }
  static String key(int id) { return "note:"+id; }
  static String selected(Context c,int id) { return prefs(c).getString(key(id),""); }
  static String kind(Context c,int id) {
    android.appwidget.AppWidgetProviderInfo info=AppWidgetManager.getInstance(c).getAppWidgetInfo(id);
    if(info==null) return "";
    String name=info.provider.getClassName();
    if(name.equals(QuickNoteWidgetProvider.class.getName())) return QUICK;
    if(name.equals(PinnedNoteWidgetProvider.class.getName())) return NOTE;
    if(name.equals(ChecklistWidgetProvider.class.getName())) return CHECK;
    return "";
  }
  static PendingIntent action(Context c,int id,String type,String note,String block,boolean expected) {
    Intent i=new Intent(c,WidgetActionActivity.class).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK|Intent.FLAG_ACTIVITY_NO_ANIMATION)
        .setData(new Uri.Builder().scheme("mango-widget").authority("action")
            .appendPath(Integer.toString(id)).appendPath(type).appendPath(note).appendPath(block)
            .appendPath(Boolean.toString(expected)).build())
        .putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID,id)
        .putExtra(EXTRA_ACTION,type).putExtra(EXTRA_NOTE,note)
        .putExtra(EXTRA_BLOCK,block).putExtra(EXTRA_EXPECTED,expected);
    return PendingIntent.getActivity(c,id,i,PendingIntent.FLAG_IMMUTABLE|PendingIntent.FLAG_UPDATE_CURRENT);
  }
  static PendingIntent config(Context c,int id) {
    Intent i=new Intent(c,WidgetConfigActivity.class).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
      .setData(Uri.parse("mango-widget://config/"+id))
      .putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID,id);
    return PendingIntent.getActivity(c,id,i,PendingIntent.FLAG_IMMUTABLE|PendingIntent.FLAG_UPDATE_CURRENT);
  }
  @Override public void onUpdate(Context c,AppWidgetManager m,int[] ids) {
    for(int id:ids) render(c,id);
  }
  @Override public void onAppWidgetOptionsChanged(Context c,AppWidgetManager m,int id,Bundle options) {
    render(c,id);
  }
  @Override public void onDeleted(Context c,int[] ids) {
    android.content.SharedPreferences.Editor e=prefs(c).edit();
    for(int id:ids) e.remove(key(id));
    e.apply();
  }
  @Override public void onRestored(Context c,int[] oldIds,int[] newIds) {
    android.content.SharedPreferences.Editor e=prefs(c).edit();
    for(int i=0;i<oldIds.length;i++) {
      e.putString(key(newIds[i]),selected(c,oldIds[i])).remove(key(oldIds[i]));
    }
    e.apply();
    for(int id:newIds) render(c,id);
  }
  static void refresh(Context c) {
    AppWidgetManager m=AppWidgetManager.getInstance(c);
    for(Class<?> type:new Class<?>[]{QuickNoteWidgetProvider.class,PinnedNoteWidgetProvider.class,ChecklistWidgetProvider.class})
      for(int id:m.getAppWidgetIds(new ComponentName(c,type))) render(c,id);
    WidgetConfigActivity.refreshOpen();
  }
  static boolean hidden(Context c,String id) { return prefs(c).getBoolean("hidden:"+id,false); }
  static void unhide(Context c,String id) { prefs(c).edit().remove("hidden:"+id).apply(); }
  static void clearNote(Context c,String noteId) {
    prefs(c).edit().putBoolean("hidden:"+noteId,true).apply();
    AppWidgetManager m=AppWidgetManager.getInstance(c);
    for(Class<?> type:new Class<?>[]{PinnedNoteWidgetProvider.class,ChecklistWidgetProvider.class})
      for(int id:m.getAppWidgetIds(new ComponentName(c,type))) if(noteId.equals(selected(c,id))) render(c,id,true);
    WidgetConfigActivity.refreshOpen();
  }
  static void render(Context c,int id) { render(c,id,false); }
  static void render(Context c,int id,boolean hide) {
    String type=kind(c,id);
    if(type.isEmpty()) return;
    AppWidgetManager m=AppWidgetManager.getInstance(c);
    boolean quick=QUICK.equals(type), check=CHECK.equals(type);
    RemoteViews v=new RemoteViews(c.getPackageName(),quick?R.layout.quick_note_widget:
        check?R.layout.checklist_home_widget:R.layout.pinned_home_widget);
    try(WidgetNotes store=new WidgetNotes(c)) {
      String theme=store.pref("theme","light");
      boolean dark="dark".equals(theme)||("system".equals(theme)&&
        (c.getResources().getConfiguration().uiMode&Configuration.UI_MODE_NIGHT_MASK)==Configuration.UI_MODE_NIGHT_YES);
      int fg=dark?0xfff4f4f5:0xff202124, muted=dark?0xffa1a1aa:0xff60656d;
      int accent=accent(store.pref("accent","amber"),dark);
      v.setInt(R.id.widget_root,"setBackgroundResource",dark?R.drawable.widget_bg_dark:R.drawable.widget_bg);
      if(quick) {
        int width=m.getAppWidgetOptions(id).getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH,220);
        v.setViewVisibility(R.id.widget_check_action,width<160?View.GONE:View.VISIBLE);
        v.setViewVisibility(R.id.widget_search_action,width<160?View.GONE:View.VISIBLE);
        v.setTextColor(R.id.widget_create,fg); v.setTextColor(R.id.widget_check,fg); v.setTextColor(R.id.widget_search,fg);
        v.setTextColor(R.id.widget_create_icon,accent); v.setTextColor(R.id.widget_check_icon,accent);
        v.setTextColor(R.id.widget_search_icon,accent);
        v.setOnClickPendingIntent(R.id.widget_create_action,action(c,id,"new","","",false));
        v.setOnClickPendingIntent(R.id.widget_check_action,action(c,id,"checklists","","",false));
        v.setOnClickPendingIntent(R.id.widget_search_action,action(c,id,"search","","",false));
      } else {
        for(int field:new int[]{R.id.widget_title,R.id.widget_detail}) v.setTextColor(field,fg);
        v.setTextColor(R.id.widget_meta,muted); v.setTextColor(R.id.widget_config,accent);
        v.setOnClickPendingIntent(R.id.widget_config,config(c,id));
        String noteId=selected(c,id);
        WidgetNotes.Note n=hide||hidden(c,noteId)?null:store.find(noteId);
        if(check) for(int row:ROWS) { v.setTextViewText(row,""); v.setViewVisibility(row,View.GONE); }
        if(n==null || (check && n.items.isEmpty())) {
          v.setTextViewText(R.id.widget_title,c.getString(R.string.widget_unavailable));
          v.setTextViewText(R.id.widget_detail,c.getString(R.string.widget_choose));
          v.setTextViewText(R.id.widget_meta,"");
          v.setOnClickPendingIntent(R.id.widget_root,config(c,id));
        } else {
          v.setTextViewText(R.id.widget_title,n.title.isEmpty()?c.getString(R.string.widget_untitled):n.title);
          v.setOnClickPendingIntent(R.id.widget_root,action(c,id,"open",n.id,"",false));
          if(!check) {
            v.setTextViewText(R.id.widget_detail,n.preview.isEmpty()?c.getString(R.string.widget_empty):n.preview);
            v.setTextViewText(R.id.widget_meta,DateFormat.getDateInstance(DateFormat.MEDIUM).format(new Date(n.updated)));
          } else {
            int done=0; for(WidgetNotes.Item item:n.items) if(item.done) done++;
            v.setTextViewText(R.id.widget_meta,c.getString(R.string.widget_progress,done,n.items.size()));
            Bundle opts=m.getAppWidgetOptions(id);
            int height=opts.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT,180);
            int limit=Math.min(ROWS.length,Math.max(1,(height-70)/30));
            int show=Math.min(limit,n.items.size());
            v.setTextViewText(R.id.widget_detail,n.items.size()>show?c.getString(R.string.widget_more,n.items.size()-show):"");
            for(int i=0;i<show;i++) {
              WidgetNotes.Item item=n.items.get(i); int row=ROWS[i];
              v.setViewVisibility(row,View.VISIBLE);
              v.setTextColor(row,item.done?muted:fg);
              v.setTextViewText(row,(item.done?"☑  ":"☐  ")+(item.text.isEmpty()?c.getString(R.string.widget_empty_item):item.text));
              v.setOnClickPendingIntent(row,action(c,id,"toggle",n.id,item.id,item.done));
            }
          }
        }
      }
      m.updateAppWidget(id,v);
    } catch(RuntimeException ignored) {
      // Always overwrite an old host-side view with the empty layout on failure.
      m.updateAppWidget(id,new RemoteViews(c.getPackageName(),quick?R.layout.quick_note_widget:
          check?R.layout.checklist_home_widget:R.layout.pinned_home_widget));
    }
  }
  static int accent(String id,boolean dark) {
    switch(id) {
      case "blue":return dark?0xff60a5fa:0xff1d5fd6;
      case "sage":return dark?0xff52c487:0xff2a7b50;
      case "plum":return dark?0xffb794f4:0xff7647d8;
      case "coral":return dark?0xfff4846c:0xffc94c35;
      case "slate":return dark?0xff94a3b8:0xff475569;
      default:return dark?0xffffb90e:0xffa56800;
    }
  }
}
