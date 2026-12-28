package studio.folio.app;

import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.content.pm.ActivityInfo;
import android.content.pm.PackageManager;
import androidx.test.ext.junit.runners.AndroidJUnit4;
import androidx.test.platform.app.InstrumentationRegistry;
import org.json.JSONObject;
import org.junit.Test;
import org.junit.runner.RunWith;
import static org.junit.Assert.*;

/** Test-only validation of the native capability boundary; no microphone use. */
@RunWith(AndroidJUnit4.class)
public final class VoiceWidgetActionInstrumentedTest {
  @Test public void onlyStandaloneVoiceKindCanCreateVoiceEvent() throws Exception {
    Intent request=new Intent().putExtra(HomeWidgetProvider.EXTRA_ACTION,"voice")
        .putExtra(HomeWidgetProvider.EXTRA_NOTE,"").putExtra(HomeWidgetProvider.EXTRA_BLOCK,"");
    JSONObject event=WidgetActionActivity.voiceEvent(HomeWidgetProvider.VOICE,request);
    assertNotNull(event);
    assertEquals(2,event.length());
    assertEquals("androidWidget",event.getString("event"));
    assertEquals("voice",event.getString("action"));
    for(String kind:new String[]{"",HomeWidgetProvider.QUICK,HomeWidgetProvider.NOTE,HomeWidgetProvider.CHECK})
      assertNull(WidgetActionActivity.voiceEvent(kind,request));
    for(String action:new String[]{"new","open","checklists","search","toggle","record"})
      assertNull(WidgetActionActivity.voiceEvent(HomeWidgetProvider.VOICE,new Intent(request).putExtra(HomeWidgetProvider.EXTRA_ACTION,action)));
    assertNull(WidgetActionActivity.voiceEvent(HomeWidgetProvider.VOICE,new Intent(request).putExtra(HomeWidgetProvider.EXTRA_NOTE,"synthetic-note")));
    assertNull(WidgetActionActivity.voiceEvent(HomeWidgetProvider.VOICE,new Intent(request).putExtra(HomeWidgetProvider.EXTRA_BLOCK,"synthetic-block")));
    assertNull(WidgetActionActivity.voiceEvent(HomeWidgetProvider.VOICE,new Intent(request).putExtra(HomeWidgetProvider.EXTRA_EXPECTED,true)));
    assertNull(WidgetActionActivity.voiceEvent(HomeWidgetProvider.VOICE,new Intent(request).putExtra(HomeWidgetProvider.EXTRA_NOTE,1)));
    assertNull(WidgetActionActivity.voiceEvent(HomeWidgetProvider.VOICE,new Intent(request).putExtra(HomeWidgetProvider.EXTRA_EXPECTED,"false")));
    assertNull(WidgetActionActivity.voiceEvent(HomeWidgetProvider.VOICE,null));
    assertNull(WidgetActionActivity.consume("untrusted-capability"));
    assertNull(WidgetActionActivity.consume(null));
    Context c=InstrumentationRegistry.getInstrumentation().getTargetContext();
    PackageManager pm=c.getPackageManager();
    ActivityInfo route=pm.getActivityInfo(new ComponentName(c,WidgetActionActivity.class),0);
    assertFalse("Capability-generating Activity must not be exported",route.exported);
    ActivityInfo provider=pm.getReceiverInfo(new ComponentName(c,VoiceNoteWidgetProvider.class),0);
    assertFalse("Voice widget provider must not be exported",provider.exported);
  }
}
