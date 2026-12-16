package studio.folio.app;

import android.graphics.Bitmap;
import android.graphics.Color;
import android.graphics.pdf.PdfRenderer;
import android.os.ParcelFileDescriptor;
import android.util.Base64;
import org.json.JSONObject;
import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;

final class PdfPreview {
  static JSONObject render(File cache, String data, int index, int maxEdge) throws Exception {
    if (data.length() > 35000000) throw new IOException("PDF exceeds the preview limit.");
    File temp = File.createTempFile("pdf-preview-", ".tmp", cache);
    ParcelFileDescriptor fd = null;
    try {
      try (FileOutputStream stream = new FileOutputStream(temp)) {
        stream.write(Base64.decode(data, Base64.DEFAULT));
      }
      fd = ParcelFileDescriptor.open(temp, ParcelFileDescriptor.MODE_READ_ONLY);
      if (!temp.delete()) throw new IOException("Cannot remove the private PDF scratch file.");
      try (PdfRenderer renderer = new PdfRenderer(fd)) {
        fd = null;
        if (index < 0 || index >= renderer.getPageCount()) throw new IOException("PDF page does not exist.");
        try (PdfRenderer.Page page = renderer.openPage(index)) {
          int edge = Math.max(64, Math.min(1600, maxEdge));
          int longest = Math.max(page.getWidth(), page.getHeight());
          if (longest <= 0) throw new IOException("Invalid PDF page size.");
          int width = Math.max(1, (int) Math.round((double) page.getWidth() * edge / longest));
          int height = Math.max(1, (int) Math.round((double) page.getHeight() * edge / longest));
          Bitmap bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888);
          try {
            bitmap.eraseColor(Color.WHITE);
            page.render(bitmap, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY);
            ByteArrayOutputStream out = new ByteArrayOutputStream();
            if (!bitmap.compress(Bitmap.CompressFormat.PNG, 100, out))
              throw new IOException("Unable to encode PDF preview.");
            return new JSONObject().put("pageCount", renderer.getPageCount())
                .put("data", Base64.encodeToString(out.toByteArray(), Base64.NO_WRAP));
          } finally {
            bitmap.recycle();
          }
        }
      }
    } finally {
      if (fd != null) fd.close();
      if (temp.exists()) temp.delete();
    }
  }
  private PdfPreview() {}
}
