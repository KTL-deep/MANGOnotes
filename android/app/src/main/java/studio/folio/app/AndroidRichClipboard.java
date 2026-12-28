package studio.folio.app;

import android.app.Activity;
import android.content.ClipData;
import android.content.ClipboardManager;
import android.content.Context;
import android.text.Html;
import android.text.Spanned;
import org.json.JSONException;
import org.json.JSONObject;

/** Read only the text/HTML already present in an explicitly requested paste.
 * No Clipboard listeners, content resolver calls, URI or Intent coercion. */
final class AndroidRichClipboard {
  private static final int MAX_TEXT = 1_000_000;
  private static final int MAX_HTML = 2_000_000;
  private static final int MAX_SPANNED_TEXT = 128_000;
  private static final int MAX_SPANS = 4_096;

  private AndroidRichClipboard() {}

  private static JSONObject value(String text, String html) {
    JSONObject result = new JSONObject();
    try {
      result.put("text", text);
      result.put("html", html == null ? JSONObject.NULL : html);
      return result;
    } catch (JSONException impossible) {
      throw new IllegalStateException("Clipboard result could not be encoded", impossible);
    }
  }

  static JSONObject read(Activity host) {
    // Android permits clipboard reads only for a foreground, focused window.
    // Return an empty value rather than asking another service to coerce URIs.
    if (!host.hasWindowFocus()) return value("", null);
    try {
      ClipboardManager manager = (ClipboardManager) host.getSystemService(Context.CLIPBOARD_SERVICE);
      if (manager == null) return value("", null);
      ClipData clip = manager.getPrimaryClip();
      if (clip == null || clip.getItemCount() == 0) return value("", null);
      ClipData.Item item = clip.getItemAt(0);
      if (item == null) return value("", null);
      CharSequence text = item.getText();
      // Do not call coerceToText()/coerceToHtmlText(): both can resolve an
      // external content URI. A URI-only or Intent-only item is not text.
      if (text == null || text.length() > MAX_TEXT) return value("", null);
      String plain = text.toString();
      String html = item.getHtmlText();
      if (html == null && text instanceof Spanned && text.length() <= MAX_SPANNED_TEXT) {
        // Some Android apps copy styled Spannables without a text/html MIME
        // representation. Serialization does not open links or read URI data.
        try {
          Spanned span = (Spanned) text;
          if (span.getSpans(0, span.length(), Object.class).length <= MAX_SPANS) {
            html = Html.toHtml(span, Html.TO_HTML_PARAGRAPH_LINES_CONSECUTIVE);
          }
        } catch (RuntimeException ignored) { html = null; }
      }
      if (html != null && html.length() > MAX_HTML) html = null;
      return value(plain, html);
    } catch (RuntimeException unavailable) {
      // A revoked clipboard permission, malformed item or focus race must not
      // crash the editor or log clipboard contents.
      return value("", null);
    }
  }
}
