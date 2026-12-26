package studio.folio.app;

import android.app.Activity;
import android.appwidget.AppWidgetManager;
import android.content.Intent;
import android.os.Bundle;
import android.view.WindowManager;
import android.widget.*;
import java.util.List;
import java.lang.ref.WeakReference;

/** Launcher configuration contains only eligible note titles, never full bodies. */
public class WidgetConfigActivity extends Activity {
  private static WeakReference<WidgetConfigActivity> current=new WeakReference<>(null);
  static void refreshOpen() {
    WidgetConfigActivity chooser=current.get();
    if(chooser!=null&&!chooser.isFinishing()&&!chooser.isDestroyed()) chooser.refreshList();
  }
  private int id;
  private boolean checklist;
  private TextView title;
  private ListView list;
  @Override protected void attachBaseContext(android.content.Context base) {
    try(WidgetNotes store=new WidgetNotes(base)) {
      super.attachBaseContext(HomeWidgetProvider.localized(base,store.pref("language","en")));
    }
  }
  @Override public void onCreate(Bundle state) {
    try(WidgetNotes store=new WidgetNotes(this)) {
      String theme=store.pref("theme","light");
      if("dark".equals(theme)||("system".equals(theme)&&
          (getResources().getConfiguration().uiMode&android.content.res.Configuration.UI_MODE_NIGHT_MASK)
              ==android.content.res.Configuration.UI_MODE_NIGHT_YES)) {
        setTheme(android.R.style.Theme_Material_NoActionBar);
      }
    }
    super.onCreate(state);
    getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);
    id=getIntent().getIntExtra(AppWidgetManager.EXTRA_APPWIDGET_ID,AppWidgetManager.INVALID_APPWIDGET_ID);
    Intent result=new Intent().putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID,id);
    setResult(RESULT_CANCELED,result);
    String kind=HomeWidgetProvider.kind(this,id);
    if(!HomeWidgetProvider.NOTE.equals(kind)&&!HomeWidgetProvider.CHECK.equals(kind)) {finish();return;}
    checklist=HomeWidgetProvider.CHECK.equals(kind);
    LinearLayout root=new LinearLayout(this);
    root.setOrientation(LinearLayout.VERTICAL);
    int dp=(int)(16*getResources().getDisplayMetrics().density);
    root.setPadding(dp,dp,dp,dp);
    title=new TextView(this);
    title.setTextSize(20);
    root.addView(title);
    list=new ListView(this);
    root.addView(list,new LinearLayout.LayoutParams(-1,0,1));
    Button cancel=new Button(this); cancel.setText(android.R.string.cancel); cancel.setOnClickListener(v->finish());
    root.addView(cancel);
    setContentView(root);
    current=new WeakReference<>(this);
    list.post(this::refreshList);
  }
  @Override public void onResume() {
    super.onResume();
    if(list!=null) list.post(this::refreshList);
  }
  @Override public void onDestroy() {
    if(current.get()==this) current.clear();
    super.onDestroy();
  }
  private void refreshList() {
    if(list==null || isFinishing() || !list.isAttachedToWindow()) return;
    try(WidgetNotes store=new WidgetNotes(this)) {
      List<WidgetNotes.Note> notes=store.list(checklist);
      String[] titles=new String[notes.size()];
      for(int i=0;i<notes.size();i++) titles[i]=notes.get(i).title.isEmpty()?getString(R.string.widget_untitled):notes.get(i).title;
      title.setText(notes.isEmpty()?R.string.widget_no_notes:R.string.widget_choose);
      list.setAdapter(new ArrayAdapter<>(this,android.R.layout.simple_list_item_1,titles));
      list.setOnItemClickListener((parent,view,position,row)->{
        String noteId=notes.get(position).id;
        // Revalidate after the user chooses, in case sync changed the note.
        try(WidgetNotes currentStore=new WidgetNotes(this)) {
          WidgetNotes.Note n=currentStore.find(noteId);
          if(n==null || (checklist&&n.items.isEmpty())) {
            Toast.makeText(this,R.string.widget_unavailable,Toast.LENGTH_SHORT).show(); refreshList();return;
          }
        }
        HomeWidgetProvider.prefs(this).edit().putString(HomeWidgetProvider.key(id),noteId).apply();
        HomeWidgetProvider.render(this,id);
        setResult(RESULT_OK,new Intent().putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID,id)); finish();
      });
    }
  }
}
