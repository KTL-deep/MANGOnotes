package studio.folio.app;

import android.content.Context;
import android.widget.RemoteViews;
import android.widget.TextView;
import android.widget.FrameLayout;
import androidx.test.ext.junit.runners.AndroidJUnit4;
import androidx.test.platform.app.InstrumentationRegistry;
import org.json.JSONArray;
import org.json.JSONObject;
import org.junit.Test;
import org.junit.runner.RunWith;
import static org.junit.Assert.*;

@RunWith(AndroidJUnit4.class)
public final class WidgetProjectionInstrumentedTest {
  private JSONObject fixture() throws Exception {
    return new JSONObject().put("id","fake").put("folder","notes")
        .put("title","Synthetic").put("updated",1)
        .put("blocks",new JSONArray().put(new JSONObject().put("id","a")
          .put("type","check").put("text","One").put("done",true))
          .put(new JSONObject().put("id","b").put("type","check").put("text","Two"))
          .put(new JSONObject().put("type","file").put("name","secret.jpg").put("data","secret bytes")));
  }
  @Test public void projectionOmitsPrivateNotesAndAttachments() throws Exception {
    WidgetNotes.Note n=WidgetNotes.project(fixture());
    assertNotNull(n);
    assertEquals("Synthetic",n.title); assertEquals(2,n.items.size());
    assertTrue(n.items.get(0).done); assertFalse(n.items.get(1).done);
    assertFalse(n.preview.contains("secret"));
    for(String field:new String[]{"locked","purged"})
      assertNull(WidgetNotes.project(fixture().put(field,true)));
    assertNull(WidgetNotes.project(fixture().put("deleted",1)));
    assertNull(WidgetNotes.project(fixture().put("cipher","opaque")));
    assertEquals("😀…",WidgetNotes.bounded("😀😀",1));
    JSONObject metadata=WidgetNotes.accessFields(fixture().put("locked",true).toString());
    assertFalse(metadata.has("title"));
    assertFalse(metadata.has("blocks"));
    assertFalse(WidgetNotes.eligible(metadata));
    JSONObject duplicate=fixture();
    duplicate.getJSONArray("blocks").put(new JSONObject().put("id","a").put("type","text").put("text","duplicate ID"));
    assertEquals(1,WidgetNotes.project(duplicate).items.size());
    assertEquals("b",WidgetNotes.project(duplicate).items.get(0).id);
  }
  @Test public void layoutsInflateWithNoCachedText() {
    Context c=InstrumentationRegistry.getInstrumentation().getTargetContext();
    InstrumentationRegistry.getInstrumentation().runOnMainSync(()->{
      for(int layout:new int[]{R.layout.quick_note_widget,R.layout.pinned_home_widget,R.layout.checklist_home_widget}) {
        RemoteViews v=new RemoteViews(c.getPackageName(),layout);
        android.view.View applied=v.apply(c,new FrameLayout(c));
        assertNotNull(applied.findViewById(R.id.widget_root));
        TextView title=applied.findViewById(R.id.widget_title);
        if(title!=null) assertEquals(c.getString(R.string.widget_unavailable),title.getText().toString());
      }
    });
  }
}
