package studio.folio.app;
import io.flutter.plugin.common.BasicMessageChannel;
import org.json.JSONObject;

/** Standard build intentionally contains no TinyASR engine or decoder. */
final class SpeechAudio {
  SpeechAudio(MainActivity activity) {}
  void clearOldCache() {}
  void close() {}
  void handle(String method, JSONObject args, BasicMessageChannel.Reply<String> reply) {
    if ("asrLibraryPath".equals(method)) MainActivity.ok(reply, null);
    else if ("asrCancel".equals(method) || "asrRelease".equals(method)) MainActivity.ok(reply, true);
    else MainActivity.fail(reply, new UnsupportedOperationException("Speech recognition unavailable in Mango."));
  }
}
