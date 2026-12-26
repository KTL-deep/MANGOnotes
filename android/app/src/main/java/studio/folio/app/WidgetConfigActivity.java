package studio.folio.app;

import android.app.Activity;
import android.appwidget.AppWidgetManager;
import android.content.Intent;
import android.os.Bundle;
import android.view.WindowManager;
import android.widget.*;
import java.util.List;

/** Launcher configuration contains only eligible note titles, never full bodies. */
public class WidgetConfigActivity extends Activity {
  @Override public void onCreate(Bundle state) {
    super.onCreate(state);
    getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);
    int id=getIntent().getIntExtra(AppWidgetManager.EXTRA_APPWIDGET_ID,AppWidgetManager.INVALID_APPWIDGET_ID);
    Intent result=new Intent().putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID,id);
    setResult(RESULT_CANCELED,result);
    String kind=HomeWidgetProvider.kind(this,id);
    if(!HomeWidgetProvider.NOTE.equals(kind)&&!HomeWidgetProvider.CHECK.equals(kind)) {finish();return;}
    LinearLayout root=new LinearLayout(this);
    root.setOrientation(LinearLayout.VERTICAL);
    int dp=(int)(16*getResources().getDisplayMetrics().density);
    root.setPadding(dp,dp,dp,dp);
    TextView title=new TextView(this);
    title.setText(R.string.widget_choose); title.setTextSize(20);
    root.addView(title);
    ListView list=new ListView(this);
    root.addView(list,new LinearLayout.LayoutParams(-1,0,1));
    Button cancel=new Button(this); cancel.setText(android.R.string.cancel); cancel.setOnClickListener(v->finish());
    root.addView(cancel);
    try(WidgetNotes store=new WidgetNotes(this)) {
      boolean checklist=HomeWidgetProvider.CHECK.equals(kind);
      List<WidgetNotes.Note> notes=store.list(checklist);
      String[] titles=new String[notes.size()];
      for(int i=0;i<notes.size();i++) titles[i]=notes.get(i).title.isEmpty()?getString(R.string.widget_untitled):notes.get(i).title;
      if(notes.isEmpty()) title.setText(R.string.widget_no_notes);
      list.setAdapter(new ArrayAdapter<>(this,android.R.layout.simple_list_item_1,titles));
      list.setOnItemClickListener((parent,view,position,row)->{
        String noteId=notes.get(position).id;
        // Revalidate after the user chooses, in case sync changed the note.
        try(WidgetNotes current=new WidgetNotes(this)) {
          WidgetNotes.Note n=current.find(noteId);
          if(n==null || (checklist&&n.items.isEmpty())) {
            Toast.makeText(this,R.string.widget_unavailable,Toast.LENGTH_SHORT).show(); finish();return;
          }
        }
        HomeWidgetProvider.prefs(this).edit().putString(HomeWidgetProvider.key(id),noteId).apply();
        HomeWidgetProvider.render(this,id);
        setResult(RESULT_OK,result); finish();
      });
    }
    setContentView(root);
  }
}
