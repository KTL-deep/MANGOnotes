package studio.folio.app;

import android.os.SystemClock;
import java.io.IOException;
import java.net.URI;
import java.net.SocketTimeoutException;
import java.net.URL;
import javax.net.ssl.HttpsURLConnection;
import javax.net.ssl.SSLException;
import org.json.JSONException;
import org.json.JSONObject;

/** Opt-in platform-stack comparison. Never used to sync or authenticate. */
final class WebDavHttpsProbe {
  private WebDavHttpsProbe() {}

  static JSONObject result(String outcome, long elapsed, int status) {
    JSONObject out = new JSONObject();
    try {
      out.put("outcome", outcome);
      out.put("elapsedMs", elapsed);
      if (status >= 100 && status <= 599) out.put("status", status);
    } catch (JSONException ignored) {}
    return out;
  }

  static JSONObject check(String rawOrigin) {
    long started = SystemClock.elapsedRealtime();
    HttpsURLConnection connection = null;
    String outcome = "unavailable";
    int status = 0;
    try {
      URI origin = URI.create(rawOrigin);
      if (!"https".equals(origin.getScheme()) || origin.getHost() == null
          || origin.getUserInfo() != null || origin.getRawQuery() != null
          || origin.getRawFragment() != null || !origin.getRawPath().isEmpty()) {
        return result(outcome, 0, 0);
      }
      URL target = new URL("https", origin.getHost(), origin.getPort(), "/status.php");
      // Default Android certificate and hostname verification, default routing.
      // No app password, WebDAV path, body retrieval or redirect.
      connection = (HttpsURLConnection) target.openConnection();
      connection.setRequestMethod("HEAD");
      connection.setInstanceFollowRedirects(false);
      connection.setUseCaches(false);
      connection.setRequestProperty("Cache-Control", "no-cache");
      connection.setRequestProperty("Connection", "close");
      connection.setConnectTimeout(5000);
      connection.setReadTimeout(5000);
      status = connection.getResponseCode();
      outcome = status >= 100 && status <= 599 ? "ok" : "unavailable";
    } catch (SocketTimeoutException ignored) {
      outcome = "timeout";
    } catch (SSLException ignored) {
      outcome = "tls";
    } catch (IOException ignored) {
      outcome = "socket";
    } catch (RuntimeException ignored) {
      // Invalid input or unavailable platform support. Never log the exception.
    } finally {
      if (connection != null) connection.disconnect();
    }
    return result(outcome, SystemClock.elapsedRealtime() - started, status);
  }
}
