package studio.folio.app;

import android.util.TypedValue;
import android.view.View;
import android.widget.RemoteViews;

/** Conservative layout budget in dp. Always preserve actions/title/count/date;
 * cap widget font scale only when space is constrained, never clip a row. */
final class WidgetLayout {
  final int width, height, rows, previewLines;
  final float textScale, quickLabelSize, voiceLabelSize;
  final boolean quickLabels, threeActions, shortDate, voiceLabels;

  WidgetLayout(int width,int height,float fontScale) {
    this.width=Math.max(1,width);
    this.height=Math.max(1,height);
    textScale=Math.max(.85f,Math.min(fontScale,1.5f));
    threeActions=width>=160;
    int actions=threeActions?3:1;
    quickLabelSize=Math.min(11f*textScale,(width-8f)/(actions*6.6f));
    quickLabels=quickLabelSize>=9f&&height>=8+Math.ceil(21*1.2f)+Math.ceil(quickLabelSize*1.3f);
    // A microphone is always visible. A caption is optional at very narrow
    // sizes; reserve enough space for the longer Russian text at any density.
    voiceLabelSize=Math.min(12f*textScale,Math.min((this.width-8f)/10.2f,(this.height-32f)/1.4f));
    voiceLabels=voiceLabelSize>=10f;
    int meta=(int)Math.ceil(12f*textScale*1.4f);
    int previewSpace=height-16-40-meta-6;
    previewLines=Math.max(0,Math.min(5,previewSpace/(int)Math.ceil(13f*textScale*1.4f)));
    int more=(int)Math.ceil(11f*textScale*1.4f);
    int row=(int)Math.ceil(Math.max(30f,13f*textScale*1.4f));
    rows=Math.max(0,Math.min(4,(height-16-32-meta-more)/row));
    shortDate=width<190f*textScale;
  }

  private static void size(RemoteViews v,int id,float dp) {
    v.setTextViewTextSize(id,TypedValue.COMPLEX_UNIT_DIP,dp);
  }

  void apply(RemoteViews v,String type) {
    if(HomeWidgetProvider.VOICE.equals(type)) {
      v.setViewVisibility(R.id.widget_voice_caption,voiceLabels?View.VISIBLE:View.GONE);
      size(v,R.id.widget_voice_caption,Math.max(10f,voiceLabelSize));
    } else if(HomeWidgetProvider.QUICK.equals(type)) {
      v.setViewVisibility(R.id.widget_check_action,threeActions?View.VISIBLE:View.GONE);
      v.setViewVisibility(R.id.widget_search_action,threeActions?View.VISIBLE:View.GONE);
      for(int id:new int[]{R.id.widget_create,R.id.widget_check,R.id.widget_search}) {
        v.setViewVisibility(id,quickLabels?View.VISIBLE:View.GONE);
        size(v,id,Math.max(9,quickLabelSize));
      }
    } else {
      size(v,R.id.widget_title,15f*textScale);
      size(v,R.id.widget_config,20f);
      size(v,R.id.widget_meta,12f*textScale);
      if(HomeWidgetProvider.CHECK.equals(type)) {
        size(v,R.id.widget_detail,11f*textScale);
        for(int id:HomeWidgetProvider.ROWS) size(v,id,13f*textScale);
      } else {
        size(v,R.id.widget_detail,13f*textScale);
        v.setInt(R.id.widget_detail,"setMaxLines",Math.max(1,previewLines));
        v.setViewVisibility(R.id.widget_detail,previewLines>0?View.VISIBLE:View.GONE);
      }
    }
  }
}
