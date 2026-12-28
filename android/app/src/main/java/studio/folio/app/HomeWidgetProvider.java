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
import java.util.Locale;

/** Widget preferences contain only widget IDs and selected note IDs. */
public class HomeWidgetProvider extends AppWidgetProvider {
  static final String QUICK="quick", NOTE="note", CHECK="check", VOICE="voice";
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
    if(info==null||info.provider==null||!c.getPackageName().equals(info.provider.getPackageName())) return "";
    String name=info.provider.getClassName();
    if(name.equals(QuickNoteWidgetProvider.class.getName())) return QUICK;
    if(name.equals(PinnedNoteWidgetProvider.class.getName())) return NOTE;
    if(name.equals(ChecklistWidgetProvider.class.getName())) return CHECK;
    if(name.equals(VoiceNoteWidgetProvider.class.getName())) return VOICE;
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
    Intent i=new Intent(c,WidgetConfigActivity.class)
      .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK|Intent.FLAG_ACTIVITY_MULTIPLE_TASK)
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
      if(this instanceof VoiceNoteWidgetProvider) e.remove(key(newIds[i])).remove(key(oldIds[i]));
      else e.putString(key(newIds[i]),selected(c,oldIds[i])).remove(key(oldIds[i]));
    }
    e.apply();
    for(int id:newIds) render(c,id);
  }
  static void refresh(Context c) {
    AppWidgetManager m=AppWidgetManager.getInstance(c);
    for(Class<?> type:new Class<?>[]{QuickNoteWidgetProvider.class,PinnedNoteWidgetProvider.class,ChecklistWidgetProvider.class,VoiceNoteWidgetProvider.class})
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
  static int layoutFor(String type) {
    if(VOICE.equals(type)) return R.layout.voice_note_widget;
    if(QUICK.equals(type)) return R.layout.quick_note_widget;
    if(CHECK.equals(type)) return R.layout.checklist_home_widget;
    return R.layout.pinned_home_widget;
  }
  private static void voiceAction(Context c,Context display,int id,RemoteViews v,int fg,int accent) {
    v.setTextViewText(R.id.widget_voice_caption,display.getString(R.string.widget_voice_action));
    v.setContentDescription(R.id.widget_root,display.getString(R.string.widget_voice_action));
    v.setTextColor(R.id.widget_voice_caption,fg);
    v.setImageViewIcon(R.id.widget_voice_icon,android.graphics.drawable.Icon.createWithResource(c,R.drawable.widget_ic_voice).setTint(accent));
    v.setOnClickPendingIntent(R.id.widget_root,action(c,id,"voice","","",false));
  }
  static void render(Context c,int id) { render(c,id,false); }
  static void render(Context c,int id,boolean hide) {
    String type=kind(c,id);
    if(type.isEmpty()) return;
    AppWidgetManager m=AppWidgetManager.getInstance(c);
    boolean quick=QUICK.equals(type), check=CHECK.equals(type), voice=VOICE.equals(type);
    RemoteViews v=new RemoteViews(c.getPackageName(),layoutFor(type));
    try(WidgetNotes store=new WidgetNotes(c)) {
      String theme=store.pref("theme","light");
      String lang=store.pref("language","en");
      Context display=localized(c,lang);
      boolean dark="dark".equals(theme)||("system".equals(theme)&&
        (c.getResources().getConfiguration().uiMode&Configuration.UI_MODE_NIGHT_MASK)==Configuration.UI_MODE_NIGHT_YES);
      int fg=dark?0xfff4f4f5:0xff202124, muted=dark?0xffa1a1aa:0xff60656d;
      int accent=accent(store.pref("accent","amber"),dark);
      v.setInt(R.id.widget_root,"setBackgroundResource",dark?R.drawable.widget_bg_dark:R.drawable.widget_bg);
      Bundle opts=m.getAppWidgetOptions(id);
      WidgetLayout metrics=new WidgetLayout(
          opts.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH,voice?112:220),
          opts.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT,(voice||quick)?48:check?180:120),
          c.getResources().getConfiguration().fontScale);
      metrics.apply(v,type);
      if(voice) {
        // Unlike pinned/checklist widgets, no note is selected or projected.
        voiceAction(c,display,id,v,fg,accent);
      } else if(quick) {
        v.setTextViewText(R.id.widget_create,display.getString(R.string.widget_new));
        v.setTextViewText(R.id.widget_check,display.getString(R.string.widget_checks));
        v.setTextViewText(R.id.widget_search,display.getString(R.string.widget_search));
        v.setContentDescription(R.id.widget_create_action,display.getString(R.string.widget_new));
        v.setContentDescription(R.id.widget_check_action,display.getString(R.string.widget_checks));
        v.setContentDescription(R.id.widget_search_action,display.getString(R.string.widget_search));
        v.setTextColor(R.id.widget_create,fg); v.setTextColor(R.id.widget_check,fg); v.setTextColor(R.id.widget_search,fg);
        v.setImageViewIcon(R.id.widget_create_icon,android.graphics.drawable.Icon.createWithResource(c,R.drawable.widget_ic_add).setTint(accent));
        v.setImageViewIcon(R.id.widget_check_icon,android.graphics.drawable.Icon.createWithResource(c,R.drawable.widget_ic_check).setTint(accent));
        v.setImageViewIcon(R.id.widget_search_icon,android.graphics.drawable.Icon.createWithResource(c,R.drawable.widget_ic_search).setTint(accent));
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
          v.setTextViewText(R.id.widget_title,display.getString(R.string.widget_unavailable));
          v.setTextViewText(R.id.widget_detail,display.getString(R.string.widget_choose));
          v.setTextViewText(R.id.widget_meta,"");
          v.setOnClickPendingIntent(R.id.widget_root,config(c,id));
        } else {
          v.setTextViewText(R.id.widget_title,n.title.isEmpty()?display.getString(R.string.widget_untitled):n.title);
          v.setOnClickPendingIntent(R.id.widget_root,action(c,id,"open",n.id,"",false));
          if(!check) {
            v.setTextViewText(R.id.widget_detail,n.preview.isEmpty()?display.getString(R.string.widget_empty):n.preview);
            v.setTextViewText(R.id.widget_meta,DateFormat.getDateInstance(metrics.shortDate?DateFormat.SHORT:DateFormat.MEDIUM,Locale.forLanguageTag(lang)).format(new Date(n.updated)));
          } else {
            int done=0; for(WidgetNotes.Item item:n.items) if(item.done) done++;
            v.setTextViewText(R.id.widget_meta,display.getString(R.string.widget_progress,done,n.items.size()));
            int show=Math.min(metrics.rows,n.items.size());
            v.setTextViewText(R.id.widget_detail,n.items.size()>show?display.getString(R.string.widget_more,n.items.size()-show):"");
            v.setViewVisibility(R.id.widget_detail,n.items.size()>show?View.VISIBLE:View.GONE);
            for(int i=0;i<show;i++) {
              WidgetNotes.Item item=n.items.get(i); int row=ROWS[i];
              v.setViewVisibility(row,View.VISIBLE);
              v.setTextColor(row,item.done?muted:fg);
              v.setTextViewText(row,(item.done?"☑  ":"☐  ")+(item.text.isEmpty()?display.getString(R.string.widget_empty_item):item.text));
              v.setOnClickPendingIntent(row,action(c,id,"toggle",n.id,item.id,item.done));
            }
          }
        }
      }
      m.updateAppWidget(id,v);
    } catch(RuntimeException ignored) {
      // Always overwrite an old host-side view with the empty layout on failure.
      RemoteViews fallback=new RemoteViews(c.getPackageName(),layoutFor(type));
      // A standalone voice shortcut remains useful even before settings exist.
      if(voice) voiceAction(c,c,id,fallback,0xff202124,accent("amber",false));
      m.updateAppWidget(id,fallback);
    }
  }
  static Context localized(Context context,String language) {
    Configuration config=new Configuration(context.getResources().getConfiguration());
    config.setLocale(Locale.forLanguageTag("ru".equals(language)?"ru":"en"));
    return context.createConfigurationContext(config);
  }
  static double luminance(int color) {
    double[] channel={((color>>16)&255)/255.0,((color>>8)&255)/255.0,(color&255)/255.0};
    for(int i=0;i<3;i++) channel[i]=channel[i]<=.04045?channel[i]/12.92:Math.pow((channel[i]+.055)/1.055,2.4);
    return .2126*channel[0]+.7152*channel[1]+.0722*channel[2];
  }
  static double contrast(int a,int b) {
    double x=luminance(a),y=luminance(b);
    return (Math.max(x,y)+.05)/(Math.min(x,y)+.05);
  }
  static int accessibleAccent(int raw,int background) {
    if(contrast(raw,background)>=4.5) return raw;
    int target=luminance(background)>.5?0:255;
    for(int step=1;step<=255;step++) {
      double f=step/255.0;
      int r=(int)Math.round(((raw>>16)&255)*(1-f)+target*f);
      int g=(int)Math.round(((raw>>8)&255)*(1-f)+target*f);
      int b=(int)Math.round((raw&255)*(1-f)+target*f);
      int color=0xff000000|(r<<16)|(g<<8)|b;
      if(contrast(color,background)>=4.5) return color;
    }
    return target==0?0xff000000:0xffffffff;
  }
  static int accent(String id,boolean dark) {
    if(id!=null&&id.matches("#[0-9a-fA-F]{6}")) {
      int raw=0xff000000|Integer.parseInt(id.substring(1),16);
      return accessibleAccent(raw,dark?0xff191a1c:0xffffffff);
    }
    // Keep the stable IDs and exact Natural Tones action tokens in FolioTheme.
    switch(id) {
      case "blue":return dark?0xff87acb8:0xff4c6a74;
      case "sage":return dark?0xff92ae84:0xff5a6b51;
      case "plum":return dark?0xffb0a0b8:0xff6e6175;
      case "coral":return dark?0xffcb9b82:0xff825e4c;
      case "slate":return dark?0xffa4a79e:0xff656760;
      default:return dark?0xffd0a05a:0xff7d6036;
    }
  }
}
