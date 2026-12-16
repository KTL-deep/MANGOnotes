package studio.folio.app;

import android.graphics.Color;
import android.graphics.Paint;
import android.graphics.pdf.PdfDocument;
import android.util.Base64;
import androidx.test.ext.junit.runners.AndroidJUnit4;
import androidx.test.platform.app.InstrumentationRegistry;
import org.json.JSONObject;
import org.junit.Test;
import org.junit.runner.RunWith;
import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.IOException;
import static org.junit.Assert.*;

@RunWith(AndroidJUnit4.class)
public final class PdfPreviewInstrumentedTest {
  private String fixture() throws IOException {
    PdfDocument document = new PdfDocument();
    try (ByteArrayOutputStream output = new ByteArrayOutputStream()) {
      for (int i = 0; i < 2; i++) {
        PdfDocument.Page page = document.startPage(new PdfDocument.PageInfo.Builder(100, 160, i + 1).create());
        Paint paint = new Paint();
        paint.setColor(Color.BLACK);
        paint.setTextSize(12);
        page.getCanvas().drawText("MANGO " + i, 10, 30, paint);
        document.finishPage(page);
      }
      document.writeTo(output);
      return Base64.encodeToString(output.toByteArray(), Base64.NO_WRAP);
    } finally {
      document.close();
    }
  }
  @Test public void exportDocumentsHaveCorrectMimeType() {
    assertEquals("application/pdf", MainActivity.exportMime("Note.PDF"));
    assertEquals("text/html", MainActivity.exportMime("Note.html"));
    assertEquals("application/octet-stream", MainActivity.exportMime("backup.folio"));
  }
  @Test public void rendersBothPagesAndRejectsOutOfRange() throws Exception {
    File privateCache = InstrumentationRegistry.getInstrumentation().getTargetContext().getCacheDir();
    String data = fixture();
    for (int i = 0; i < 2; i++) {
      JSONObject r = PdfPreview.render(privateCache, data, i, 200);
      assertEquals(2, r.getInt("pageCount"));
      byte[] png = Base64.decode(r.getString("data"), Base64.DEFAULT);
      assertTrue(png.length > 8);
      assertEquals((byte) 0x89, png[0]);
      assertEquals((byte) 'P', png[1]);
      assertEquals((byte) 'N', png[2]);
      assertEquals((byte) 'G', png[3]);
    }
    try {
      PdfPreview.render(privateCache, data, 2, 200);
      fail("out-of-range page accepted");
    } catch (IOException expected) { /* expected */ }
    File[] leftovers = privateCache.listFiles((dir, name) -> name.startsWith("pdf-preview-") && name.endsWith(".tmp"));
    assertNotNull(leftovers);
    assertEquals(0, leftovers.length);
  }
}
