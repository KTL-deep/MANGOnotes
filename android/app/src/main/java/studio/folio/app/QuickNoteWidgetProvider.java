package studio.folio.app;

import android.app.PendingIntent;
import android.appwidget.AppWidgetManager;
import android.appwidget.AppWidgetProvider;
import android.content.Context;
import android.content.Intent;
import android.widget.RemoteViews;

/**
 * Compact rounded Android Home Screen Widget that opens MANGOnotes directly
 * into Quick Note capture mode in one tap.
 */
public class QuickNoteWidgetProvider extends AppWidgetProvider {
  @Override
  public void onUpdate(Context context, AppWidgetManager manager, int[] appWidgetIds) {
    for (int widgetId : appWidgetIds) {
      Intent intent = new Intent(context, MainActivity.class);
      intent.setAction(MainActivity.ACTION_QUICK_NOTE);
      intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_SINGLE_TOP);
      PendingIntent pi = PendingIntent.getActivity(
          context,
          3000 + widgetId,
          intent,
          PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE
      );
      RemoteViews views = new RemoteViews(context.getPackageName(), R.layout.quick_note_widget);
      views.setOnClickPendingIntent(R.id.quick_note_widget_root, pi);
      manager.updateAppWidget(widgetId, views);
    }
  }
}
