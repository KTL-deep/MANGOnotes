package studio.folio.app;

import android.app.Instrumentation;
import android.content.ClipData;
import android.content.ClipboardManager;
import android.content.Context;
import android.content.Intent;
import android.graphics.Typeface;
import android.net.Uri;
import android.os.Build;
import android.os.SystemClock;
import android.text.SpannableString;
import android.text.Spanned;
import android.text.style.StyleSpan;
import androidx.test.ext.junit.runners.AndroidJUnit4;
import androidx.test.platform.app.InstrumentationRegistry;
import org.json.JSONObject;
import org.junit.Assume;
import org.junit.Test;
import org.junit.runner.RunWith;
import java.util.concurrent.atomic.AtomicReference;
import static org.junit.Assert.*;

/** Only synthetic clipboard fixtures on the disposable Android CI emulator. */
@RunWith(AndroidJUnit4.class)
public final class RichClipboardInstrumentedTest {
  private final Instrumentation ins = InstrumentationRegistry.getInstrumentation();
  private final Context target = ins.getTargetContext();

  private MainActivity start() {
    Assume.assumeTrue(Build.FINGERPRINT.contains("generic") ||
      Build.FINGERPRINT.contains("sdk_gphone") || Build.MODEL.contains("sdk_gphone"));
    MainActivity host = (MainActivity) ins.startActivitySync(new Intent(target,MainActivity.class)
        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
    for (int i=0;i<50 && !host.hasWindowFocus();i++) {
      ins.waitForIdleSync(); SystemClock.sleep(100);
    }
    assertTrue("Clipboard fixture needs foreground focus", host.hasWindowFocus());
    return host;
  }

  private JSONObject read(MainActivity host, ClipData fixture) {
    AtomicReference<JSONObject> result = new AtomicReference<>();
    ins.runOnMainSync(() -> {
      ClipboardManager manager = (ClipboardManager) host.getSystemService(Context.CLIPBOARD_SERVICE);
      manager.setPrimaryClip(fixture);
      result.set(AndroidRichClipboard.read(host));
    });
    assertNotNull(result.get()); return result.get();
  }

  @Test public void explicitPasteRetainsHtmlPlainSpansAndRefusesUriOnly() throws Exception {
    MainActivity host = start();
    try {
      String plain="SyntheticBold\nSyntheticTask";
      String html="<b>SyntheticBold</b><br><i>SyntheticTask</i>";
      JSONObject rich=read(host,ClipData.newHtmlText("Synthetic QA",plain,html));
      assertEquals(plain,rich.getString("text")); assertEquals(html,rich.getString("html"));
      JSONObject simple=read(host,ClipData.newPlainText("Synthetic QA","Plain text"));
      assertEquals("Plain text",simple.getString("text"));assertTrue(simple.isNull("html"));
      SpannableString styled=new SpannableString("SyntheticStyled");
      styled.setSpan(new StyleSpan(Typeface.BOLD),0,styled.length(),Spanned.SPAN_EXCLUSIVE_EXCLUSIVE);
      JSONObject spans=read(host,ClipData.newPlainText("Synthetic QA",styled));
      assertEquals("SyntheticStyled",spans.getString("text"));
      assertTrue(spans.getString("html").contains("<b>"));
      JSONObject uri=read(host,ClipData.newRawUri("Synthetic QA",Uri.parse("content://studio.folio.app.invalid/not-a-real-provider")));
      assertEquals("",uri.getString("text")); assertTrue(uri.isNull("html"));
    } finally {
      ins.runOnMainSync(() -> {
        ClipboardManager manager=(ClipboardManager)host.getSystemService(Context.CLIPBOARD_SERVICE);
        manager.clearPrimaryClip();host.finish();
      });
    }
  }
}
