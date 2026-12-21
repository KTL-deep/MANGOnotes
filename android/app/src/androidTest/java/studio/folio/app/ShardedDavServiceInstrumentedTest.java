package studio.folio.app;

import android.app.ActivityManager;
import android.content.Context;
import android.os.SystemClock;
import androidx.test.core.app.ActivityScenario;
import androidx.test.ext.junit.runners.AndroidJUnit4;
import androidx.test.platform.app.InstrumentationRegistry;
import org.junit.Test;
import org.junit.runner.RunWith;

import static org.junit.Assert.assertTrue;
import static org.junit.Assert.assertFalse;

@RunWith(AndroidJUnit4.class)
public class ShardedDavServiceInstrumentedTest {
  @SuppressWarnings("deprecation")  // Android exposes our own services.
  private boolean running() {
    Context context = InstrumentationRegistry.getInstrumentation().getTargetContext();
    ActivityManager manager = context.getSystemService(ActivityManager.class);
    for (ActivityManager.RunningServiceInfo status : manager.getRunningServices(30)) {
      if (ShardedDavSyncService.class.getName().equals(status.service.getClassName())) {
        return status.foreground;
      }
    }
    return false;
  }

  private boolean await(boolean wanted) {
    final long deadline = SystemClock.elapsedRealtime() + 5000;
    while (SystemClock.elapsedRealtime() < deadline) {
      if (running() == wanted) return running();
      SystemClock.sleep(50);
    }
    return running();
  }

  @Test public void visibleAppBeginsAndFinishesForegroundTransfer() {
    try (ActivityScenario<MainActivity> app = ActivityScenario.launch(MainActivity.class)) {
      app.onActivity(activity -> assertTrue(ShardedDavSyncService.begin(activity)));
      try {
        assertTrue(await(true));
      } finally {
        app.onActivity(activity -> ShardedDavSyncService.finish());
      }
      assertFalse(await(false));
    }
  }
}
