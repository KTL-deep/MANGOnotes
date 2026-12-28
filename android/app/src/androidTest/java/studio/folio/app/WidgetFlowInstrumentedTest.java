package studio.folio.app;

import android.app.Activity;
import android.app.Instrumentation;
import android.appwidget.AppWidgetHost;
import android.appwidget.AppWidgetHostView;
import android.appwidget.AppWidgetManager;
import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.database.sqlite.SQLiteDatabase;
import android.os.Build;
import android.os.SystemClock;
import android.view.View;
import android.widget.ListView;
import android.widget.TextView;
import androidx.test.ext.junit.runners.AndroidJUnit4;
import androidx.test.platform.app.InstrumentationRegistry;
import org.json.JSONArray;
import org.json.JSONObject;
import org.junit.Test;
import org.junit.runner.RunWith;
import java.io.File;
import java.util.concurrent.atomic.AtomicReference;
import java.util.function.BooleanSupplier;
import static org.junit.Assert.*;

/**
 * Disposable CI emulator only. Real AppWidgetHost binds the actual provider,
 * invokes the configuration Activity, then sends row PendingIntents through
 * RemoteViews. No test-only production routes or direct checkbox DB writes.
 */
@RunWith(AndroidJUnit4.class)
public final class WidgetFlowInstrumentedTest {
  private final Instrumentation ins=InstrumentationRegistry.getInstrumentation();
  private final Context c=ins.getTargetContext();
  private final String fixture="widget-ci-"+java.util.UUID.randomUUID();
  private void waitUntil(String reason,BooleanSupplier condition) {
    long limit=SystemClock.elapsedRealtime()+30000;
    while(SystemClock.elapsedRealtime()<limit) {
      if(condition.getAsBoolean()) return;
      SystemClock.sleep(200);
    }
    fail(reason);
  }
  private String text(AppWidgetHostView view,int id) {
    AtomicReference<String> result=new AtomicReference<>("");
    ins.runOnMainSync(()->{
      TextView field=view.findViewById(id);
      if(field!=null) result.set(field.getText().toString());
    });
    return result.get();
  }
  private void seed() throws Exception {
    assertTrue("Widget flow must run only on a disposable emulator",
      Build.FINGERPRINT.contains("generic")||Build.FINGERPRINT.contains("sdk_gphone")
          ||Build.MODEL.contains("sdk_gphone"));
    assertNull("No already-running repository may receive synthetic fixture writes",MainActivity.widgetHost.get());
    try(SQLiteDatabase db=SQLiteDatabase.openOrCreateDatabase(new File(c.getFilesDir(),"folio.sqlite"),null)) {
      db.execSQL("CREATE TABLE IF NOT EXISTS records(id TEXT PRIMARY KEY,kind TEXT NOT NULL,payload TEXT NOT NULL)");
      db.execSQL("CREATE TABLE IF NOT EXISTS settings(id TEXT PRIMARY KEY,value TEXT NOT NULL)");
      JSONObject n=new JSONObject().put("id",fixture).put("folder","notes")
          .put("title","Mango widget synthetic test").put("tags","").put("cipher","")
          .put("locked",false).put("purged",false).put("pinned",false)
          .put("created",System.currentTimeMillis()).put("updated",System.currentTimeMillis())
          .put("deleted",JSONObject.NULL).put("blocks",new JSONArray().put(new JSONObject()
              .put("id","task").put("type","check").put("text","Check this").put("done",false)
              .put("marks",new JSONArray())));
      JSONArray blocks=n.getJSONArray("blocks");
      for(int i=1;i<=4;i++) blocks.put(new JSONObject().put("id","task"+i)
          .put("type","check").put("text","Synthetic item "+i).put("done",false)
          .put("marks",new JSONArray()));
      db.execSQL("INSERT INTO records VALUES(?,'note',?)",new Object[]{fixture,n.toString()});
    }
  }
  private Activity choose(int widgetId) {
    Intent i=new Intent(c,WidgetConfigActivity.class).setAction(AppWidgetManager.ACTION_APPWIDGET_CONFIGURE)
        // The real gear PendingIntent is similarly isolated. A reused task
        // would bring the previous host surface forward instead of creating
        // a chooser for the new widget ID.
        .setData(android.net.Uri.parse("mango-widget://config/"+widgetId+"/"+java.util.UUID.randomUUID()))
        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK|Intent.FLAG_ACTIVITY_MULTIPLE_TASK)
        .putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID,widgetId);
    return ins.startActivitySync(i);
  }
  private void selectFixture(Activity selector) {
      waitUntil("Chooser built list",()->{
        AtomicReference<Boolean> found=new AtomicReference<>(false);
        ins.runOnMainSync(()->{
          ListView list=findList(selector.getWindow().getDecorView());
          found.set(list!=null&&list.getAdapter()!=null);
        });
        return found.get();
      });
      ins.runOnMainSync(()->{
        ListView list=findList(selector.getWindow().getDecorView());
        assertNotNull(list);
        int target=-1;
        for(int p=0;p<list.getCount();p++)
          if("Mango widget synthetic test".equals(list.getItemAtPosition(p).toString())) target=p;
        assertTrue("Synthetic note shown in configuration",target>=0);
        list.performItemClick(null,target,list.getItemIdAtPosition(target));
      });
  }
  private boolean stored(boolean done) {
    try(WidgetNotes store=new WidgetNotes(c)) {
      WidgetNotes.Note n=store.find(fixture);
      return n!=null&&n.items.size()==5&&n.items.get(0).done==done;
    }
  }
  private void resize(AppWidgetManager manager,int id,AppWidgetHostView view,int w,int h) {
    android.os.Bundle options=new android.os.Bundle();
    options.putInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH,w);
    options.putInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT,h);
    options.putInt(AppWidgetManager.OPTION_APPWIDGET_MAX_WIDTH,w);
    options.putInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT,h);
    ins.runOnMainSync(()->{
      manager.updateAppWidgetOptions(id,options);
      HomeWidgetProvider.render(c,id);
    });
    WidgetLayout expected=new WidgetLayout(w,h,c.getResources().getConfiguration().fontScale);
    String kind=HomeWidgetProvider.kind(c,id);
    waitUntil("Widget updated for width/height "+w+"×"+h,()->{
      AtomicReference<Boolean> ready=new AtomicReference<>(false);
      ins.runOnMainSync(()->{
        if(HomeWidgetProvider.CHECK.equals(kind)) {
          int count=0;
          for(int row:HomeWidgetProvider.ROWS) {
            View item=view.findViewById(row);
            if(item!=null&&item.getVisibility()==View.VISIBLE) count++;
          }
          TextView first=view.findViewById(R.id.widget_row0);
          ready.set(count==expected.rows&&first!=null&&first.getText().toString().contains("Check this"));
        } else if(HomeWidgetProvider.NOTE.equals(kind)) {
          TextView detail=view.findViewById(R.id.widget_detail);
          ready.set(detail!=null&&detail.getMaxLines()==Math.max(1,expected.previewLines)
              &&detail.getText().toString().contains("Check this"));
        } else if(HomeWidgetProvider.VOICE.equals(kind)) {
          View caption=view.findViewById(R.id.widget_voice_caption);
          View mic=view.findViewById(R.id.widget_voice_icon);
          ready.set(caption!=null&&mic!=null&&mic.getVisibility()==View.VISIBLE&&
              (caption.getVisibility()==View.VISIBLE)==expected.voiceLabels);
        } else {
          View caption=view.findViewById(R.id.widget_create);
          View check=view.findViewById(R.id.widget_check_action);
          ready.set(caption!=null&&check!=null&&
              (caption.getVisibility()==View.VISIBLE)==expected.quickLabels&&
              (check.getVisibility()==View.VISIBLE)==expected.threeActions);
        }
      });
      return ready.get();
    });
    // AppWidgetHost has its own padding and actual child dimensions.
    ins.runOnMainSync(()->{
      float dp=c.getResources().getDisplayMetrics().density;
      int pxw=Math.round(w*dp)+view.getPaddingLeft()+view.getPaddingRight();
      int pxh=Math.round(h*dp)+view.getPaddingTop()+view.getPaddingBottom();
      view.measure(View.MeasureSpec.makeMeasureSpec(pxw,View.MeasureSpec.EXACTLY),
          View.MeasureSpec.makeMeasureSpec(pxh,View.MeasureSpec.EXACTLY));
      view.layout(0,0,pxw,pxh);
      if(view.getChildCount()>0) WidgetLayoutInstrumentedTest.assertContained(view.getChildAt(0),"Bound host resized "+w+"×"+h);
    });
  }
  private void screenshot(AppWidgetHostView host,String name) {
    ins.runOnMainSync(()->{
      View root=host.getChildAt(0);
      assertTrue(root.getWidth()>0&&root.getHeight()>0);
      android.graphics.Bitmap image=android.graphics.Bitmap.createBitmap(
          root.getWidth(),root.getHeight(),android.graphics.Bitmap.Config.ARGB_8888);
      root.draw(new android.graphics.Canvas(image));
      File output=new File(c.getFilesDir(),"widget-qa"); output.mkdirs();
      try(java.io.FileOutputStream stream=new java.io.FileOutputStream(new File(output,name+".png"))) {
        assertTrue(image.compress(android.graphics.Bitmap.CompressFormat.PNG,100,stream));
      } catch(java.io.IOException e) {throw new AssertionError(e);}
      finally {image.recycle();}
    });
  }
  private AppWidgetHostView hostView(AppWidgetHost host,AppWidgetManager manager,int id,Activity surface) {
    AtomicReference<AppWidgetHostView> ref=new AtomicReference<>();
    ins.runOnMainSync(()->{
      AppWidgetHostView v=host.createView(c,id,manager.getAppWidgetInfo(id));
      surface.setContentView(v);
      ref.set(v);
      HomeWidgetProvider.render(c,id);
    });
    return ref.get();
  }
  private int noteCount() {
    try(WidgetNotes store=new WidgetNotes(c);
        android.database.Cursor q=store.db.rawQuery("SELECT count(*) FROM records WHERE kind='note'",null)) {
      return q.moveToFirst()?q.getInt(0):-1;
    } catch(Exception ignored) {return -1;}
  }
  private long openedAt() {
    try(WidgetNotes store=new WidgetNotes(c);
        android.database.Cursor q=store.db.rawQuery("SELECT opened_at FROM recent_notes WHERE note_id=?",new String[]{fixture})) {
      return q.moveToFirst()?q.getLong(0):-1;
    } catch(Exception ignored) {return -1;}
  }
  private int voiceCacheFiles() {
    File[] files=new File(c.getCacheDir(),"mango-voice").listFiles((dir,name)->name.startsWith("record-")&&name.endsWith(".m4a"));
    return files==null?0:files.length;
  }
  private static boolean nodeHasLabel(android.view.accessibility.AccessibilityNodeInfo node,String... labels) {
    if(node==null) return false;
    try {
      String text=String.valueOf(node.getText()), desc=String.valueOf(node.getContentDescription());
      for(String label:labels) if(label.equals(text)||label.equals(desc)) return true;
      for(int i=0;i<node.getChildCount();i++) if(nodeHasLabel(node.getChild(i),labels)) return true;
      return false;
    } finally { node.recycle(); }
  }
  private boolean voiceReady() {
    try { return nodeHasLabel(ins.getUiAutomation().getRootInActiveWindow(),"Record","Записать"); }
    catch(RuntimeException ignored) { return false; }
  }
  private boolean focused(MainActivity owner) {
    AtomicReference<Boolean> focused=new AtomicReference<>(false);
    ins.runOnMainSync(()->focused.set(owner.hasWindowFocus()&&!owner.isFinishing()));
    return focused.get();
  }
  private boolean imeVisible(MainActivity owner) {
    if(Build.VERSION.SDK_INT<30) return false;
    AtomicReference<Boolean> shown=new AtomicReference<>(false);
    ins.runOnMainSync(()->{
      android.view.WindowInsets insets=owner.getWindow().getDecorView().getRootWindowInsets();
      shown.set(insets!=null&&insets.isVisible(android.view.WindowInsets.Type.ime()));
    });
    return shown.get();
  }
  private void systemBack() {
    // Inject through the real system focus rather than Instrumentation's
    // app-window key delivery during an Activity/PendingIntent transition.
    long down=SystemClock.uptimeMillis();
    android.app.UiAutomation ui=ins.getUiAutomation();
    assertTrue("System Back down accepted",ui.injectInputEvent(new android.view.KeyEvent(
        down,down,android.view.KeyEvent.ACTION_DOWN,android.view.KeyEvent.KEYCODE_BACK,0),true));
    assertTrue("System Back up accepted",ui.injectInputEvent(new android.view.KeyEvent(
        down,SystemClock.uptimeMillis(),android.view.KeyEvent.ACTION_UP,android.view.KeyEvent.KEYCODE_BACK,0),true));
  }
  private void cancelVoice() {
    MainActivity owner=MainActivity.widgetHost.get();
    assertNotNull(owner);
    // The accessible dialog may appear before the native Activity has focus.
    // Following the quick-new-note action, Android can also keep its IME
    // visible temporarily: the first Back belongs to the keyboard, not Mango.
    waitUntil("Voice confirmation has real foreground window focus",()->focused(owner)&&voiceReady());
    boolean keyboardBack=imeVisible(owner);
    if(keyboardBack) {
      systemBack();
      waitUntil("Back dismissed visible keyboard",()->!imeVisible(owner));
    }
    if(!keyboardBack||voiceReady()) {
      waitUntil("Voice confirmation focused with keyboard hidden",()->focused(owner)&&!imeVisible(owner)&&voiceReady());
      ins.waitForIdleSync();
      systemBack();
      waitUntil("Foreground voice confirmation dismissed",()->!voiceReady());
    }
    // A Back that simply backgrounds Mango is not successful dismissal.
    assertSame(owner,MainActivity.widgetHost.get());
    waitUntil("Mango remains foreground after cancel",()->focused(owner)&&!voiceReady());
  }
  private void backToHost() {
    MainActivity owner=MainActivity.widgetHost.get();
    assertNotNull(owner);
    ins.runOnMainSync(()->owner.moveTaskToBack(true));
  }
  @Test public void actualHostConfigurationAndColdWarmToggle() throws Exception {
    seed();
    AppWidgetManager manager=AppWidgetManager.getInstance(c);
    AppWidgetHost host=new AppWidgetHost(c,8027);
    int id=host.allocateAppWidgetId();
    int pinnedId=host.allocateAppWidgetId(), quickId=host.allocateAppWidgetId(), voiceId=host.allocateAppWidgetId();
    Activity config=null;
    try {
      assertTrue("CI must grant widget bind permission to the synthetic host",
          manager.bindAppWidgetIdIfAllowed(id,new ComponentName(c,ChecklistWidgetProvider.class)));
      android.os.Bundle options=new android.os.Bundle();
      options.putInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH,260);
      options.putInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT,220);
      manager.updateAppWidgetOptions(id,options);
      config=choose(id);
      selectFixture(config);
      assertEquals(fixture,HomeWidgetProvider.selected(c,id));

      // Keep a real foreground configuration Activity as the host surface so
      // Android applies the same RemoteViews/PendingIntent path as a launcher.
      config=choose(id);
      final Activity surface=config;
      AtomicReference<AppWidgetHostView> ref=new AtomicReference<>();
      ins.runOnMainSync(()->{
        host.startListening();
        AppWidgetHostView view=host.createView(c,id,manager.getAppWidgetInfo(id));
        surface.setContentView(view);
        ref.set(view);
        HomeWidgetProvider.render(c,id);
      });
      AppWidgetHostView view=ref.get();
      waitUntil("Widget displays selected checklist",()->text(view,R.id.widget_row0).contains("Check this"));
      assertTrue(stored(false));
      resize(manager,id,view,160,180);
      resize(manager,id,view,480,360);
      resize(manager,id,view,220,220);
      screenshot(view,"checklist");

      // Cold repository: tap the actual rendered item, which must open Mango.
      ins.runOnMainSync(()->assertTrue(view.findViewById(R.id.widget_row0).performClick()));
      waitUntil("Cold action persisted on real app startup",()->stored(true));
      waitUntil("Cold action updated actual widget host",()->text(view,R.id.widget_row0).startsWith("☑"));
      MainActivity engineOwner=MainActivity.widgetHost.get();
      assertNotNull(engineOwner);
      assertTrue(engineOwner.widgetReady);

      // Warm repository: show the host over the main app and click again.
      // Keep the existing MainActivity/engine, do not create another Library.
      ins.runOnMainSync(()->engineOwner.moveTaskToBack(true));
      waitUntil("Warm action starts from a rendered checked row",()->text(view,R.id.widget_row0).startsWith("☑"));
      ins.runOnMainSync(()->assertTrue(view.findViewById(R.id.widget_row0).performClick()));
      waitUntil("Warm action persisted via existing Flutter repository",()->stored(false));
      waitUntil("Warm action updated actual widget host",()->text(view,R.id.widget_row0).startsWith("☐"));
      assertSame(engineOwner,MainActivity.widgetHost.get());

      // A host restart reconstructs the view from the persisted selection
      // and the committed database rather than a cached preview.
      ins.runOnMainSync(()->{
        host.stopListening();
        host.startListening();
        HomeWidgetProvider.render(c,id);
      });
      waitUntil("Host restart shows committed state",()->text(view,R.id.widget_row0).startsWith("☐"));
      assertEquals(fixture,HomeWidgetProvider.selected(c,id));
      ins.runOnMainSync(engineOwner::finishAndRemoveTask);
      waitUntil("Android disposed original Flutter host",()->MainActivity.widgetHost.get()==null);
      ins.runOnMainSync(()->assertTrue(view.findViewById(R.id.widget_row0).performClick()));
      waitUntil("Fresh Flutter engine loads persisted selection and saves next cold toggle",()->stored(true));
      waitUntil("Widget host refreshed after cold restart",()->text(view,R.id.widget_row0).startsWith("☑"));

      // Bind/configure the real pinned-note provider and verify its exact
      // note target via the normal persisted opened-history record.
      backToHost();
      assertTrue(manager.bindAppWidgetIdIfAllowed(pinnedId,new ComponentName(c,PinnedNoteWidgetProvider.class)));
      Activity pinSelector=choose(pinnedId);
      selectFixture(pinSelector);
      assertEquals(fixture,HomeWidgetProvider.selected(c,pinnedId));
      Activity pinSurface=choose(pinnedId);
      AppWidgetHostView pinView=hostView(host,manager,pinnedId,pinSurface);
      waitUntil("Pinned widget shows title, preview and date",()->
          text(pinView,R.id.widget_title).equals("Mango widget synthetic test")
              &&text(pinView,R.id.widget_detail).contains("Check this")
              &&!text(pinView,R.id.widget_meta).isEmpty());
      resize(manager,pinnedId,pinView,160,120);
      resize(manager,pinnedId,pinView,480,300);
      resize(manager,pinnedId,pinView,260,180);
      screenshot(pinView,"pinned-note");
      long previousOpen=openedAt();
      SystemClock.sleep(300);
      ins.runOnMainSync(()->assertTrue(pinView.findViewById(R.id.widget_root).performClick()));
      waitUntil("Pinned widget opens precisely the selected note",()->openedAt()>previousOpen);

      // Quick actions bind as a distinct provider with all three controls.
      backToHost();
      assertTrue(manager.bindAppWidgetIdIfAllowed(quickId,new ComponentName(c,QuickNoteWidgetProvider.class)));
      android.os.Bundle quickOptions=new android.os.Bundle();
      quickOptions.putInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH,220);
      quickOptions.putInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT,48);
      manager.updateAppWidgetOptions(quickId,quickOptions);
      AppWidgetHostView quickView=hostView(host,manager,quickId,pinSurface);
      waitUntil("Quick widget appears",()->!text(quickView,R.id.widget_create).isEmpty());
      resize(manager,quickId,quickView,160,48);
      resize(manager,quickId,quickView,480,120);
      resize(manager,quickId,quickView,220,48);
      screenshot(quickView,"quick-actions");
      int countBefore=noteCount();
      assertTrue(countBefore>=1);
      ins.runOnMainSync(()->assertTrue(quickView.findViewById(R.id.widget_search_action).performClick()));
      SystemClock.sleep(1100);
      assertEquals("Search never creates a note",countBefore,noteCount());
      backToHost();
      ins.runOnMainSync(()->assertTrue(quickView.findViewById(R.id.widget_check_action).performClick()));
      SystemClock.sleep(1100);
      assertEquals("Checklist filter never creates a note",countBefore,noteCount());
      backToHost();
      ins.runOnMainSync(()->assertTrue(quickView.findViewById(R.id.widget_create_action).performClick()));
      waitUntil("New note action creates exactly one note",()->noteCount()==countBefore+1);

      // Fourth provider has no note selection, renders at 1x1 and wide sizes,
      // and opens the actual foreground confirmation from both warm and cold app.
      backToHost();
      assertTrue(manager.bindAppWidgetIdIfAllowed(voiceId,new ComponentName(c,VoiceNoteWidgetProvider.class)));
      assertEquals(HomeWidgetProvider.VOICE,HomeWidgetProvider.kind(c,voiceId));
      assertNull("Voice widget has no note configuration",manager.getAppWidgetInfo(voiceId).configure);
      assertEquals("",HomeWidgetProvider.selected(c,voiceId));
      AppWidgetHostView voiceView=hostView(host,manager,voiceId,pinSurface);
      waitUntil("Voice widget appears with caption",()->!text(voiceView,R.id.widget_voice_caption).isEmpty());
      resize(manager,voiceId,voiceView,56,48);
      screenshot(voiceView,"voice-min");
      resize(manager,voiceId,voiceView,320,120);
      screenshot(voiceView,"voice-wide");
      resize(manager,voiceId,voiceView,160,56);
      screenshot(voiceView,"voice-default");
      int voiceNotesBefore=noteCount(), voiceFilesBefore=voiceCacheFiles();
      assertTrue(voiceNotesBefore>=1);
      MainActivity warmVoiceOwner=MainActivity.widgetHost.get();
      assertNotNull(warmVoiceOwner);
      ins.runOnMainSync(()->assertTrue(voiceView.findViewById(R.id.widget_root).performClick()));
      waitUntil("Warm voice widget opens foreground Record confirmation",this::voiceReady);
      assertSame(warmVoiceOwner,MainActivity.widgetHost.get());
      assertEquals("Voice confirmation must not create an empty note",voiceNotesBefore,noteCount());
      assertTrue("Voice confirmation has not opened microphone or recording file",voiceCacheFiles()<=voiceFilesBefore);
      cancelVoice();
      assertEquals(voiceNotesBefore,noteCount());
      backToHost();
      ins.runOnMainSync(warmVoiceOwner::finishAndRemoveTask);
      waitUntil("Android disposed previous voice host",()->MainActivity.widgetHost.get()==null);
      ins.runOnMainSync(()->assertTrue(voiceView.findViewById(R.id.widget_root).performClick()));
      waitUntil("Cold voice widget opens foreground Record confirmation",this::voiceReady);
      assertNotNull(MainActivity.widgetHost.get());
      assertNotSame(warmVoiceOwner,MainActivity.widgetHost.get());
      assertEquals("Cold voice confirmation must not make an empty note",voiceNotesBefore,noteCount());
      assertTrue("Cold voice confirmation has not started capture",voiceCacheFiles()<=voiceFilesBefore);
      cancelVoice();
      assertEquals(voiceNotesBefore,noteCount());

      // Remove the visible text before a protected/deleted state is committed.
      ins.runOnMainSync(()->HomeWidgetProvider.clearNote(c,fixture));
      waitUntil("Invalidated widget does not display previous checklist",
          ()->!text(view,R.id.widget_row0).contains("Check this"));
      waitUntil("Pinned widget also clears previously visible title and preview",()->
          !text(pinView,R.id.widget_title).contains("Mango widget synthetic test")
              &&!text(pinView,R.id.widget_detail).contains("Check this"));
      assertFalse("Voice remains available when a note is invalidated",text(voiceView,R.id.widget_voice_caption).isEmpty());
      assertEquals("",HomeWidgetProvider.selected(c,voiceId));
      ins.runOnMainSync(pinSurface::finish);
    } finally {
      final Activity surface=config;
      ins.runOnMainSync(()->{
        if(surface!=null&&!surface.isFinishing()) surface.finish();
        host.stopListening();
        host.deleteAppWidgetId(id);
        host.deleteAppWidgetId(pinnedId);
        host.deleteAppWidgetId(quickId);
        host.deleteAppWidgetId(voiceId);
      });
    }
  }

  private static ListView findList(View view) {
    if(view instanceof ListView) return (ListView)view;
    if(view instanceof android.view.ViewGroup) {
      android.view.ViewGroup group=(android.view.ViewGroup)view;
      for(int i=0;i<group.getChildCount();i++) {
        ListView result=findList(group.getChildAt(i)); if(result!=null) return result;
      }
    }
    return null;
  }
}
