package studio.folio.app;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.app.Service;
import android.content.Context;
import android.content.Intent;
import android.content.pm.ServiceInfo;
import android.os.Build;
import android.os.Handler;
import android.os.IBinder;
import android.os.Looper;

/**
 * Gives an already-started WebDAV exchange foreground lifetime.
 * It has no credentials, network worker, scheduler or restart path.
 * Entry points and lifecycle callbacks are serialized on the Android UI thread.
 */
public final class ShardedDavSyncService extends Service {
  private static final String CHANNEL = "mango-webdav";
  private static final int NOTICE_ID = 5051;
  private static final long BACKSTOP_MS = 15 * 60 * 1000;
  private static ShardedDavSyncService active;
  private static boolean wanted;
  private final Handler handler = new Handler(Looper.getMainLooper());
  private final Runnable backstop = () -> stopSelf();

  static boolean begin(Context context) {
    wanted = true;
    try {
      context.startForegroundService(new Intent(context, ShardedDavSyncService.class));
      return true;
    } catch (IllegalStateException | SecurityException notAllowed) {
      wanted = false;
      return false;
    }
  }

  static void finish() {
    wanted = false;
    // If onStartCommand has not run, let it meet Android's foreground
    // startup requirement first, then immediately stop.
    if (active != null) active.stopSelf();
  }

  @Override public int onStartCommand(Intent intent, int flags, int startId) {
    active = this;
    final NotificationManager manager = getSystemService(NotificationManager.class);
    manager.createNotificationChannel(new NotificationChannel(
        CHANNEL, getString(R.string.dav_sync_channel), NotificationManager.IMPORTANCE_LOW));
    final Intent open = new Intent(this, MainActivity.class);
    final PendingIntent tap = PendingIntent.getActivity(this, 0, open, PendingIntent.FLAG_IMMUTABLE);
    final Notification notice = new Notification.Builder(this, CHANNEL)
        .setContentTitle(getString(R.string.dav_sync_running))
        .setSmallIcon(android.R.drawable.stat_notify_sync)
        .setContentIntent(tap)
        .setOngoing(true)
        .build();
    try {
      if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
        startForeground(NOTICE_ID, notice, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC);
      } else {
        startForeground(NOTICE_ID, notice);
      }
    } catch (IllegalStateException | SecurityException notAllowed) {
      stopSelf(startId);
      return START_NOT_STICKY;
    }
    handler.removeCallbacks(backstop);
    if (wanted) {
      handler.postDelayed(backstop, BACKSTOP_MS);
    } else {
      stopSelf(startId);
    }
    return START_NOT_STICKY;
  }

  @Override public void onTimeout(int startId, int foregroundServiceType) {
    stopSelf(startId);
  }

  @Override public void onDestroy() {
    handler.removeCallbacks(backstop);
    stopForeground(STOP_FOREGROUND_REMOVE);
    if (active == this) active = null;
    super.onDestroy();
  }

  @Override public IBinder onBind(Intent intent) {
    return null;
  }
}
