package studio.folio.app;

import android.app.PendingIntent;
import android.content.Intent;
import android.os.Build;
import android.service.quicksettings.Tile;
import android.service.quicksettings.TileService;

/**
 * Android Quick Settings Tile allowing 1-tap Quick Note creation from the
 * notification shade on top of any app.
 */
public class QuickNoteTileService extends TileService {
  @Override
  public void onStartListening() {
    super.onStartListening();
    Tile tile = getQsTile();
    if (tile != null) {
      tile.setState(Tile.STATE_INACTIVE);
      tile.updateTile();
    }
  }

  @Override
  public void onClick() {
    super.onClick();
    Intent intent = new Intent(this, MainActivity.class);
    intent.setAction(MainActivity.ACTION_QUICK_NOTE);
    intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_SINGLE_TOP);
    if (Build.VERSION.SDK_INT >= 34) {
      PendingIntent pi = PendingIntent.getActivity(
          this,
          2001,
          intent,
          PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE
      );
      startActivityAndCollapse(pi);
    } else {
      @SuppressWarnings("deprecation")
      Runnable launch = () -> startActivityAndCollapse(intent);
      launch.run();
    }
  }
}
