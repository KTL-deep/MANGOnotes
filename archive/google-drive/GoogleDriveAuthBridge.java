package studio.folio.app;

import android.accounts.Account;
import android.app.Activity;
import android.content.Intent;
import com.google.android.gms.auth.api.identity.AuthorizationClient;
import com.google.android.gms.auth.api.identity.AuthorizationRequest;
import com.google.android.gms.auth.api.identity.AuthorizationResult;
import com.google.android.gms.auth.api.identity.ClearTokenRequest;
import com.google.android.gms.auth.api.identity.Identity;
import com.google.android.gms.common.ConnectionResult;
import com.google.android.gms.common.GoogleApiAvailability;
import com.google.android.gms.common.api.Scope;
import com.google.android.gms.common.api.ApiException;
import com.google.android.gms.common.api.CommonStatusCodes;
import io.flutter.plugin.common.BasicMessageChannel;
import java.util.Collections;
import org.json.JSONArray;
import org.json.JSONObject;

/** On-device Google authorization only; never returns a server auth code or refresh token. */
final class GoogleDriveAuthBridge {
  static final int REQUEST_AUTHORIZE = 0x4D47;
  static final String DRIVE_FILE = "https://www.googleapis.com/auth/drive.file";
  private final MainActivity activity;
  private BasicMessageChannel.Reply<String> active;
  private boolean interactive;
  private boolean destroyed;

  GoogleDriveAuthBridge(MainActivity activity) { this.activity = activity; }

  boolean available() {
    try {
      return !destroyed && GoogleApiAvailability.getInstance()
          .isGooglePlayServicesAvailable(activity) == ConnectionResult.SUCCESS;
    } catch (RuntimeException | LinkageError ignored) { return false; }
  }

  void authorize(JSONObject args, BasicMessageChannel.Reply<String> reply) {
    if (!available()) { respond(reply, "unavailable"); return; }
    if (active != null) { respond(reply, "busy"); return; }
    interactive = args.optBoolean("interactive", false);
    boolean chooseAccount = args.optBoolean("chooseAccount", false);
    String account = args.optString("email", "");
    String previous = args.optString("previousAccessToken", "");
    // Silent operations may never select another account or start an Activity.
    if (!interactive && (account.isEmpty() || chooseAccount)) {
      respond(reply, "reauth"); return;
    }
    active = reply;
    // Bound a stalled silent task. Ignore its late completion via reply identity.
    if (!interactive) activity.getWindow().getDecorView().postDelayed(() -> finish(reply, "failed"), 18000);
    try {
      AuthorizationClient client = Identity.getAuthorizationClient(activity);
      AuthorizationRequest.Builder builder = AuthorizationRequest.builder()
          .setRequestedScopes(Collections.singletonList(new Scope(DRIVE_FILE)))
          .setOptOutIncludingGrantedScopes(true);
      if (interactive && chooseAccount) {
        builder.setPrompt(AuthorizationRequest.Prompt.SELECT_ACCOUNT);
      } else if (!account.isEmpty()) {
        builder.setAccount(new Account(account, "com.google"));
      }
      AuthorizationRequest request = builder.build();
      if (!previous.isEmpty()) {
        // Retry after an expired/401 token using the official local cache API.
        client.clearToken(ClearTokenRequest.builder().setToken(previous).build())
            .addOnSuccessListener(ignored -> { if (active == reply) run(client, request, reply); })
            .addOnFailureListener(ignored -> finish(reply, "failed"));
      } else run(client, request, reply);
    } catch (RuntimeException | LinkageError ignored) { finish(reply, "failed"); }
  }

  private void run(AuthorizationClient client, AuthorizationRequest request,
                   BasicMessageChannel.Reply<String> reply) {
    if (active != reply || destroyed) return;
    try {
      client.authorize(request)
          .addOnSuccessListener(result -> {
            if (active != reply || destroyed) return;
            if (result.hasResolution()) {
              if (!interactive) { finish(reply, "reauth"); return; }
              try {
                activity.startIntentSenderForResult(result.getPendingIntent().getIntentSender(),
                    REQUEST_AUTHORIZE, null, 0, 0, 0);
              } catch (Exception ignored) { finish(reply, "failed"); }
            } else deliver(reply, result);
          })
          .addOnFailureListener(error -> finish(reply, !interactive && error instanceof ApiException &&
              ((ApiException) error).getStatusCode() == CommonStatusCodes.SIGN_IN_REQUIRED
              ? "reauth" : "failed"));
    } catch (RuntimeException | LinkageError ignored) { finish(reply, "failed"); }
  }

  boolean onActivityResult(int requestCode, int resultCode, Intent data) {
    if (requestCode != REQUEST_AUTHORIZE) return false;
    BasicMessageChannel.Reply<String> reply = active;
    if (reply == null) return true; // activity was recreated/cancelled
    if (resultCode != Activity.RESULT_OK || data == null) {
      finish(reply, "cancelled"); return true;
    }
    try {
      deliver(reply, Identity.getAuthorizationClient(activity).getAuthorizationResultFromIntent(data));
    } catch (Exception | LinkageError ignored) { finish(reply, "failed"); }
    return true;
  }

  private void deliver(BasicMessageChannel.Reply<String> reply, AuthorizationResult result) {
    if (active != reply || destroyed) return;
    String token = result.getAccessToken();
    if (token == null || token.isEmpty() ||
        result.getGrantedScopes() == null ||
        !result.getGrantedScopes().contains(DRIVE_FILE)) {
      finish(reply, "reauth"); return;
    }
    try {
      JSONObject response = new JSONObject();
      response.put("status", "ok");
      response.put("accessToken", token);
      response.put("scopes", new JSONArray(result.getGrantedScopes()));
      // GMS manages actual expiration; Dart asks GMS periodically, not a stored refresh token.
      active = null;
      MainActivity.ok(reply, response);
    } catch (Exception ignored) { finish(reply, "failed"); }
  }

  void clear(JSONObject args, BasicMessageChannel.Reply<String> reply) {
    String token = args.optString("accessToken", "");
    if (token.isEmpty() || !available()) { MainActivity.ok(reply, true); return; }
    try {
      Identity.getAuthorizationClient(activity)
          .clearToken(ClearTokenRequest.builder().setToken(token).build())
          .addOnSuccessListener(ignored -> MainActivity.ok(reply, true))
          .addOnFailureListener(ignored -> MainActivity.ok(reply, false));
    } catch (RuntimeException | LinkageError ignored) { MainActivity.ok(reply, false); }
  }

  void destroy() {
    destroyed = true;
    if (active != null) finish(active, "cancelled");
  }

  private void finish(BasicMessageChannel.Reply<String> reply, String status) {
    if (active != reply) return;
    active = null;
    respond(reply, status);
  }

  private static void respond(BasicMessageChannel.Reply<String> reply, String status) {
    JSONObject response = new JSONObject();
    try { response.put("status", status); } catch (Exception ignored) {}
    MainActivity.ok(reply, response);
  }
}
