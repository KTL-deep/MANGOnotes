package studio.folio.app;

import android.app.Activity;
import android.appwidget.AppWidgetManager;
import android.content.Intent;
import android.os.Bundle;
import android.widget.Toast;
import org.json.JSONObject;
import java.util.UUID;

/**
 * Non-exported, immutable PendingIntent route. The public MainActivity accepts
 * only a one-use capability created here (never arbitrary note/block extras).
 * Toggle is delivered to the existing Flutter repository while its engine is
 * ready; if no engine is live, open the real app and apply the same command.
 */
public class WidgetActionActivity extends Activity {
  static final String ACTION="studio.folio.app.WIDGET_EVENT";
  private static final java.util.LinkedHashMap<String,JSONObject> pending=new java.util.LinkedHashMap<>();
  static JSONObject consume(String supplied) {
    return supplied==null?null:pending.remove(supplied);
  }
  static JSONObject voiceEvent(String kind,Intent source) throws org.json.JSONException {
    if(source==null||!HomeWidgetProvider.VOICE.equals(kind)||!"voice".equals(source.getStringExtra(HomeWidgetProvider.EXTRA_ACTION))) return null;
    // No note, block, or toggle state may accompany a standalone voice action.
    Bundle extras=source.getExtras();
    if(extras!=null) {
      Object note=extras.get(HomeWidgetProvider.EXTRA_NOTE), block=extras.get(HomeWidgetProvider.EXTRA_BLOCK);
      Object expected=extras.get(HomeWidgetProvider.EXTRA_EXPECTED);
      if((note!=null&&!"".equals(note))||(block!=null&&!"".equals(block))||
          (expected!=null&&!Boolean.FALSE.equals(expected))) return null;
    }
    return new JSONObject().put("event","androidWidget").put("action","voice");
  }
  @Override public void onCreate(Bundle state) {
    super.onCreate(state);
    int id=getIntent().getIntExtra(AppWidgetManager.EXTRA_APPWIDGET_ID,-1);
    String kind=HomeWidgetProvider.kind(this,id);
    String action=getIntent().getStringExtra(HomeWidgetProvider.EXTRA_ACTION);
    if(action==null||kind.isEmpty()||("voice".equals(action)&&!HomeWidgetProvider.VOICE.equals(kind))) {finish();return;}
    try {
      JSONObject event=new JSONObject().put("event","androidWidget").put("action",action);
      if(HomeWidgetProvider.VOICE.equals(kind)) {
        event=voiceEvent(kind,getIntent());
        if(event==null) {finish();return;}
      } else if(HomeWidgetProvider.QUICK.equals(kind)) {
        if(!java.util.Arrays.asList("new","checklists","search").contains(action)) {finish();return;}
      } else {
        String noteId=getIntent().getStringExtra(HomeWidgetProvider.EXTRA_NOTE);
        if(noteId==null||!noteId.equals(HomeWidgetProvider.selected(this,id))) {finish();return;}
        try(WidgetNotes store=new WidgetNotes(this)) {
          WidgetNotes.Note n=store.find(noteId);
          if(n==null) {HomeWidgetProvider.render(this,id);finish();return;}
          event.put("noteId",noteId);
          if("toggle".equals(action)&&HomeWidgetProvider.CHECK.equals(kind)) {
            String block=getIntent().getStringExtra(HomeWidgetProvider.EXTRA_BLOCK);
            boolean expected=getIntent().getBooleanExtra(HomeWidgetProvider.EXTRA_EXPECTED,false);
            WidgetNotes.Item item=n.items.stream().filter(x->x.id.equals(block)).findFirst().orElse(null);
            if(item==null||item.done!=expected) {HomeWidgetProvider.render(this,id);finish();return;}
            event.put("blockId",block).put("expected",expected);
            if(MainActivity.sendWidgetToggle(event)) {finish();return;}
          } else if(!"open".equals(action)) {finish();return;}
        }
      }
      String token=UUID.randomUUID().toString();
      if(pending.size()>=16) pending.remove(pending.keySet().iterator().next());
      pending.put(token,event);
      Intent i=new Intent(this,MainActivity.class).setAction(ACTION)
          .putExtra("capability",token)
          .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK|Intent.FLAG_ACTIVITY_SINGLE_TOP|Intent.FLAG_ACTIVITY_CLEAR_TOP);
      startActivity(i);
    } catch(Exception ignored) {
      Toast.makeText(this,R.string.widget_unavailable,Toast.LENGTH_SHORT).show();
    }
    finish();
  }
}
