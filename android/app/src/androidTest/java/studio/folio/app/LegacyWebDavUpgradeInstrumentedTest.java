package studio.folio.app;

import android.app.Instrumentation;
import android.content.Context;
import android.content.Intent;
import android.database.Cursor;
import android.database.sqlite.SQLiteDatabase;
import android.os.Build;
import androidx.test.ext.junit.runners.AndroidJUnit4;
import androidx.test.platform.app.InstrumentationRegistry;
import org.junit.Assume;
import org.junit.Test;
import org.junit.runner.RunWith;
import java.io.File;
import java.io.FileOutputStream;
import java.nio.charset.StandardCharsets;
import static org.junit.Assert.*;

/** Test-only synthetic fixture, explicitly invoked before/after CI upgrade.
 * The previous target app itself seals the credential with its native key.
 * Normal connectedDebugAndroidTest does not execute these fixture mutations. */
@RunWith(AndroidJUnit4.class)
public final class LegacyWebDavUpgradeInstrumentedTest {
  private static final String PASSWORD = "synthetic-webdav-upgrade-only";
  private static final String ARCHIVED_AUTH = "{\"accountId\":\"synthetic-android-edition-account\",\"email\":\"synthetic@example.invalid\",\"refreshToken\":\"synthetic-archived-only\"}";
  private static final String AUTH_FILE = ".google-drive-auth.enc";
  private final Instrumentation ins = InstrumentationRegistry.getInstrumentation();
  private final Context context = ins.getTargetContext();

  private void requireFlag(String flag) {
    Assume.assumeTrue("true".equals(InstrumentationRegistry.getArguments().getString(flag)));
    assertTrue("Legacy upgrade fixture requires a disposable emulator",
      Build.FINGERPRINT.contains("generic") ||
      Build.FINGERPRINT.contains("sdk_gphone") || Build.MODEL.contains("sdk_gphone"));
  }

  private MainActivity start() {
    return (MainActivity) ins.startActivitySync(
      new Intent(context, MainActivity.class).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
  }

  @Test public void seedLegacyCredential() throws Exception {
    requireFlag("mangoLegacyUpgradeSeed");
    MainActivity previous = start();
    try {
      String sealed = previous.encrypt(PASSWORD);
      assertTrue("The previous native target must seal its credential", sealed.contains(":"));
      try (FileOutputStream stream = context.openFileOutput(
          "legacy-upgrade-credential.txt", Context.MODE_PRIVATE)) {
        stream.write(sealed.getBytes(StandardCharsets.UTF_8));
      }
    } finally {
      ins.runOnMainSync(previous::finish);
    }
  }

  @Test public void verifyLegacyCredential() throws Exception {
    requireFlag("mangoLegacyUpgradeVerify");
    MainActivity candidate = start();
    try {
      File dbFile = new File(context.getFilesDir(), "folio.sqlite");
      try (SQLiteDatabase db = SQLiteDatabase.openDatabase(
          dbFile.getAbsolutePath(), null, SQLiteDatabase.OPEN_READONLY);
          Cursor result = db.rawQuery(
            "SELECT value FROM settings WHERE id=?", new String[]{"webDavPassCipher"})) {
        assertTrue("Credential must survive the update", result.moveToFirst());
        // Compare only a disposable synthetic value; never print any payload.
        assertTrue("Updated native target must decrypt the previous credential",
          PASSWORD.equals(candidate.decrypt(result.getString(0))));
      }
    } finally {
      ins.runOnMainSync(candidate::finish);
    }
  }
  @Test public void seedArchivedDriveCredential() throws Exception {
    requireFlag("mangoArchivedDriveSeed");
    MainActivity previous = start();
    try {
      File auth = new File(context.getFilesDir(), AUTH_FILE);
      assertFalse("Fresh fixture only", auth.exists());
      String sealed = previous.encrypt(ARCHIVED_AUTH);
      assertTrue(sealed.contains(":"));
      try (FileOutputStream stream = context.openFileOutput(AUTH_FILE, Context.MODE_PRIVATE)) {
        stream.write(sealed.getBytes(StandardCharsets.UTF_8));
      }
    } finally { ins.runOnMainSync(previous::finish); }
  }

  @Test public void verifyArchivedDriveCredential() throws Exception {
    requireFlag("mangoArchivedDriveVerify");
    MainActivity candidate = start();
    try {
      File auth = new File(context.getFilesDir(), AUTH_FILE);
      assertTrue("Archived credential remains present", auth.isFile());
      try (java.io.FileInputStream stream = context.openFileInput(AUTH_FILE)) {
        java.io.ByteArrayOutputStream data = new java.io.ByteArrayOutputStream();
        byte[] buffer = new byte[4096]; int count;
        while ((count = stream.read(buffer)) != -1) data.write(buffer,0,count);
        assertTrue("Updated native target decrypts the saved synthetic auth",
          ARCHIVED_AUTH.equals(candidate.decrypt(data.toString("UTF-8"))));
      }
    } finally { ins.runOnMainSync(candidate::finish); }
  }

}
