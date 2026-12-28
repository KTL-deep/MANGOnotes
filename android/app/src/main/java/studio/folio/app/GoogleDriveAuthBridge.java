package studio.folio.app;

import android.content.Intent;
import io.flutter.plugin.common.BasicMessageChannel;
import org.json.JSONObject;

/** All current builds: contains no Google SDK, OAuth implementation or network call. */
final class GoogleDriveAuthBridge {
  GoogleDriveAuthBridge(MainActivity activity) {}
  boolean available() { return false; }
  void authorize(JSONObject args, BasicMessageChannel.Reply<String> reply) {
    JSONObject response = new JSONObject();
    try { response.put("status", "unavailable"); } catch (Exception ignored) {}
    MainActivity.ok(reply, response);
  }
  void clear(JSONObject args, BasicMessageChannel.Reply<String> reply) {
    // Never report a token revoked when no OAuth implementation exists.
    MainActivity.ok(reply, false);
  }
  boolean onActivityResult(int requestCode, int resultCode, Intent data) { return false; }
  void destroy() {}
}
