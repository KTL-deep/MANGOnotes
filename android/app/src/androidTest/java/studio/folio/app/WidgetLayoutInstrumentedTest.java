package studio.folio.app;

import android.content.Context;
import android.content.res.Configuration;
import android.view.View;
import android.view.ViewGroup;
import android.widget.FrameLayout;
import android.widget.RemoteViews;
import android.widget.TextView;
import androidx.test.ext.junit.runners.AndroidJUnit4;
import androidx.test.platform.app.InstrumentationRegistry;
import org.junit.Test;
import org.junit.runner.RunWith;
import static org.junit.Assert.*;

/** Actual Android RemoteViews layout, not a Flutter mock. Width/height, text
 * and display-scale combinations check containment and line clipping. */
@RunWith(AndroidJUnit4.class)
public final class WidgetLayoutInstrumentedTest {
  private static final String LONG="Очень длинное название заметки с подробным описанием";
  static void assertContained(View view,String scenario) {
    if(view.getVisibility()!=View.VISIBLE) return;
    if(view.getParent() instanceof ViewGroup) {
      ViewGroup parent=(ViewGroup)view.getParent();
      assertTrue(scenario+" negative left "+view.getId(),view.getLeft()>=0);
      assertTrue(scenario+" negative top "+view.getId(),view.getTop()>=0);
      assertTrue(scenario+" right overflow "+view.getId(),view.getRight()<=parent.getWidth()+1);
      assertTrue(scenario+" bottom overflow "+view.getId(),view.getBottom()<=parent.getHeight()+1);
    }
    if(view instanceof TextView) {
      TextView text=(TextView)view;
      if(text.getText().length()>0&&text.getLayout()!=null) {
        int inner=text.getHeight()-text.getCompoundPaddingTop()-text.getCompoundPaddingBottom();
        assertTrue(scenario+" clipped line "+view.getId()+" layout="+text.getLayout().getHeight()+" inner="+inner,
            text.getLayout().getHeight()<=inner+1);
      }
    }
    if(view instanceof ViewGroup) {
      ViewGroup group=(ViewGroup)view;
      for(int i=0;i<group.getChildCount();i++) assertContained(group.getChildAt(i),scenario);
      // A linear widget's visible siblings must never overlap.
      for(int a=0;a<group.getChildCount();a++) for(int b=a+1;b<group.getChildCount();b++) {
        View x=group.getChildAt(a),y=group.getChildAt(b);
        if(x.getVisibility()!=View.VISIBLE||y.getVisibility()!=View.VISIBLE) continue;
        boolean overlap=x.getLeft()<y.getRight()&&x.getRight()>y.getLeft()
            &&x.getTop()<y.getBottom()&&x.getBottom()>y.getTop();
        assertFalse(scenario+" sibling overlap "+x.getId()+"/"+y.getId(),overlap);
      }
    }
  }

  @Test public void customHexAccentMaintainsContrastOnWidgetSurfaces() {
    for(String hex:new String[]{"#000000","#FFFFFF","#FFFF00","#1A1A1A","#FF0000","#A0A0A0","#0099FF"}) {
      int light=HomeWidgetProvider.accent(hex,false);
      int dark=HomeWidgetProvider.accent(hex,true);
      assertTrue(HomeWidgetProvider.contrast(light,0xffffffff)>=4.5);
      assertTrue(HomeWidgetProvider.contrast(dark,0xff191a1c)>=4.5);
    }
  }

  @Test public void naturalToneWidgetAccentsMatchAppTheme() {
    String[] ids={"amber","sage","blue","plum","coral","slate"};
    int[] light={0xff7d6036,0xff5a6b51,0xff4c6a74,0xff6e6175,0xff825e4c,0xff656760};
    int[] dark={0xffd0a05a,0xff92ae84,0xff87acb8,0xffb0a0b8,0xffcb9b82,0xffa4a79e};
    for(int i=0;i<ids.length;i++) {
      assertEquals(ids[i],light[i],HomeWidgetProvider.accent(ids[i],false));
      assertEquals(ids[i],dark[i],HomeWidgetProvider.accent(ids[i],true));
      assertTrue(HomeWidgetProvider.contrast(light[i],0xffffffff)>=4.5);
      assertTrue(HomeWidgetProvider.contrast(dark[i],0xff191a1c)>=4.5);
    }
  }

  @Test public void actualRemoteViewsFitMinMaxAcrossFontAndScreenScales() {
    Context base=InstrumentationRegistry.getInstrumentation().getTargetContext();
    InstrumentationRegistry.getInstrumentation().runOnMainSync(()->{
      for(int density:new int[]{160,240,320}) for(float font:new float[]{.85f,1f,1.3f,1.5f,2f}) {
        Configuration config=new Configuration(base.getResources().getConfiguration());
        config.densityDpi=density; config.fontScale=font; config.setLocale(java.util.Locale.forLanguageTag("ru"));
        Context c=base.createConfigurationContext(config);
        for(String kind:new String[]{HomeWidgetProvider.QUICK,HomeWidgetProvider.NOTE,HomeWidgetProvider.CHECK,HomeWidgetProvider.VOICE}) {
          int[][] sizes=HomeWidgetProvider.VOICE.equals(kind)
              ?new int[][]{{56,48},{96,48},{112,48},{160,48},{220,72},{320,120}}
              :HomeWidgetProvider.QUICK.equals(kind)
              ?new int[][]{{160,48},{220,48},{480,120}}
              :HomeWidgetProvider.NOTE.equals(kind)
                  ?new int[][]{{160,120},{220,120},{260,180},{480,300}}
                  :new int[][]{{160,180},{220,180},{260,220},{480,360}};
          for(int[] s:sizes) {
            WidgetLayout metrics=new WidgetLayout(s[0],s[1],font);
            int layout=HomeWidgetProvider.layoutFor(kind);
            RemoteViews v=new RemoteViews(base.getPackageName(),layout);
            metrics.apply(v,kind);
            if(HomeWidgetProvider.VOICE.equals(kind)) {
              v.setTextViewText(R.id.widget_voice_caption,c.getString(R.string.widget_voice_action));
              v.setContentDescription(R.id.widget_root,c.getString(R.string.widget_voice_action));
            } else if(HomeWidgetProvider.QUICK.equals(kind)) {
              v.setTextViewText(R.id.widget_create,"Заметка");
              v.setTextViewText(R.id.widget_check,"Чек-листы");
              v.setTextViewText(R.id.widget_search,"Поиск");
            } else {
              v.setTextViewText(R.id.widget_title,LONG);
              v.setTextViewText(R.id.widget_meta,HomeWidgetProvider.CHECK.equals(kind)?"2 из 5":"26.12.26");
              v.setTextViewText(R.id.widget_detail,HomeWidgetProvider.CHECK.equals(kind)?"Ещё 3":LONG+" "+LONG+" "+LONG);
              if(HomeWidgetProvider.CHECK.equals(kind)) for(int i=0;i<metrics.rows;i++) {
                v.setViewVisibility(HomeWidgetProvider.ROWS[i],View.VISIBLE);
                v.setTextViewText(HomeWidgetProvider.ROWS[i],"☐ "+LONG);
              }
            }
            FrameLayout parent=new FrameLayout(c);
            View root=v.apply(c,parent);
            assertEquals("RemoteViews use requested font scale",font,
                root.getResources().getConfiguration().fontScale,.01f);
            assertEquals("RemoteViews use requested display density",density,
                root.getResources().getDisplayMetrics().densityDpi);
            parent.addView(root,new FrameLayout.LayoutParams(-1,-1));
            float dp=c.getResources().getDisplayMetrics().density;
            int w=Math.round(s[0]*dp),h=Math.round(s[1]*dp);
            parent.measure(View.MeasureSpec.makeMeasureSpec(w,View.MeasureSpec.EXACTLY),
                View.MeasureSpec.makeMeasureSpec(h,View.MeasureSpec.EXACTLY));
            parent.layout(0,0,w,h);
            assertContained(root,kind+" "+s[0]+"×"+s[1]+" dp / density "+density+" / font "+font);
            if(HomeWidgetProvider.VOICE.equals(kind)) {
              assertEquals(View.VISIBLE,root.findViewById(R.id.widget_voice_icon).getVisibility());
              assertEquals(c.getString(R.string.widget_voice_action),root.getContentDescription());
              TextView caption=root.findViewById(R.id.widget_voice_caption);
              assertEquals(metrics.voiceLabels?View.VISIBLE:View.GONE,caption.getVisibility());
              if(metrics.voiceLabels) assertEquals("Visible voice caption must not be ellipsized",0,caption.getLayout().getEllipsisCount(0));
              assertNull("Voice widget never contains a selected note title",root.findViewById(R.id.widget_title));
              assertNull("Voice widget never contains a note preview",root.findViewById(R.id.widget_detail));
            }
            if(HomeWidgetProvider.QUICK.equals(kind)) for(int id:new int[]{R.id.widget_create_action,R.id.widget_check_action,R.id.widget_search_action}) {
              assertEquals(View.VISIBLE,root.findViewById(id).getVisibility());
            }
          }
        }
      }
    });
  }
}
