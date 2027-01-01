package com.antonvanke.switchly.watch;

import android.animation.ValueAnimator;
import android.content.Context;
import android.graphics.*;
import android.graphics.drawable.*;
import android.os.SystemClock;
import android.text.TextUtils;
import android.util.TypedValue;
import android.view.*;
import android.view.animation.*;
import android.widget.*;
import java.util.Locale;

final class RoundPage extends ScrollView {
    static final int WHITE=0xfff7f8fa, DIM=0xffa6adb6, DARK=0xff1c1e21, INK=0xff0a1613;
    static final int MINT=0xff55e2c7, GOLD=0xffffbe62, BLUE=0xff8caeff, RED=0xffff827a;
    static final int BACK=1, NEXT=2, PHONE=3, CHECK=4, MIC=5, PC=6, PULSE=7, CHAT=8, PLAY=9,
            ARROW=10, SWAP=11, LOCK=12, HOUR=13, CLOSE=14, SETUP=15, LIST=16, STOP=17, CLOCK=18;
    private static final OvershootInterpolator SPRING = new OvershootInterpolator(1.18f);
    private final FrameLayout frame;
    private final float scale;
    private final boolean animate;
    private final java.util.function.IntConsumer swipe;
    private float startX,startY;
    private boolean swiping;
    private int end = 466;

    RoundPage(Context app, int diameter, int motion, java.util.function.IntConsumer swipe) {
        super(app);
        this.swipe = swipe;
        this.scale = diameter / 466f;
        this.animate = motion != 0 && ValueAnimator.areAnimatorsEnabled();
        setVerticalScrollBarEnabled(false);
        setOverScrollMode(OVER_SCROLL_NEVER);
        setBackgroundColor(Color.BLACK);
        setFillViewport(true);
        frame=new FrameLayout(app);
        frame.setClipChildren(false);
        addView(frame, new ScrollView.LayoutParams(-1, -2));
        if (animate) {
            frame.setTranslationX(Math.signum(motion) * px(52));
            frame.setScaleX(.935f);
            frame.setScaleY(.935f);
            frame.setAlpha(.36f);
            frame.animate().alpha(1).scaleX(1).scaleY(1).translationX(0).setDuration(330).setInterpolator(SPRING).start();
        }
    }

    private int px(float size) { return Math.round(size*scale); }

    <T extends View> T place(T v, int x, int y, int w, int h) {
        FrameLayout.LayoutParams p = new FrameLayout.LayoutParams(px(w),px(h));
        p.leftMargin=px(x); p.topMargin=px(y);
        frame.addView(v,p);
        end=Math.max(end,y+h);
        return v;
    }

    void finishPage() {
        frame.setMinimumHeight(px(end>466 ? end+92 : 466));
    }

    @Override public boolean dispatchTouchEvent(MotionEvent event) {
        if(swipe==null)return super.dispatchTouchEvent(event);
        int action=event.getActionMasked();
        if (action==MotionEvent.ACTION_DOWN) {
            startX=event.getX();startY=event.getY();swiping=false;
        }
        float dx=event.getX()-startX, dy=event.getY()-startY;
        if (action==MotionEvent.ACTION_MOVE && !swiping && Math.abs(dx)>px(30) && Math.abs(dx)>Math.abs(dy)*1.5f) {
            swiping=true;
            MotionEvent cancel=MotionEvent.obtain(event);
            cancel.setAction(MotionEvent.ACTION_CANCEL);
            super.dispatchTouchEvent(cancel);
            cancel.recycle();
        }
        if (!swiping) return super.dispatchTouchEvent(event);
        if (action==MotionEvent.ACTION_UP && Math.abs(dx)>px(61)) swipe.accept(dx>0?-1:1);
        return true;
    }

    @Override public boolean dispatchGenericMotionEvent(MotionEvent event) {
        if (event.isFromSource(InputDevice.SOURCE_ROTARY_ENCODER) && event.getAction()==MotionEvent.ACTION_SCROLL) {
            scrollBy(0,px(-event.getAxisValue(MotionEvent.AXIS_SCROLL)*75));
            return true;
        }
        return super.dispatchGenericMotionEvent(event);
    }

    private void style(TextView view,int size,int color,boolean bold) {
        view.setTextColor(color);
        view.setTextSize(TypedValue.COMPLEX_UNIT_PX,scale*size);
        view.setIncludeFontPadding(false);
        view.setGravity(Gravity.CENTER);
        view.setTypeface(Typeface.create(Typeface.SANS_SERIF,bold?600:400,false));
    }

    TextView text(String value,int x,int y,int width,int size,int color,boolean bold) {
        TextView v=new TextView(getContext());
        style(v,size,color,bold);
        v.setMaxLines(1);v.setEllipsize(TextUtils.TruncateAt.END);
        v.setText(value);
        return place(v,x-width/2,y-size*3/4,width,size*3/2);
    }

    TextView center(String value,int y,int width,int size,int color,boolean bold) {
        return text(value,233,y,width,size,color,bold);
    }

    int paragraph(String value,int y,int width,int size,int color,boolean bold) {
        TextView v=new TextView(getContext());
        style(v,size,color,bold);
        v.setText(value);
        v.setLineSpacing(px(5),1);
        v.measure(MeasureSpec.makeMeasureSpec(px(width),MeasureSpec.EXACTLY),MeasureSpec.makeMeasureSpec(0,MeasureSpec.UNSPECIFIED));
        int h=(int)Math.ceil(v.getMeasuredHeight()/scale)+2;
        place(v,(466-width)/2,y,width,h);
        return y+h;
    }

    int option(String value,int y,boolean chosen,Runnable action) {
        TextView v=new TextView(getContext());
        style(v,28,chosen?MINT:WHITE,chosen);
        v.setGravity(Gravity.START|Gravity.CENTER_VERTICAL);
        v.setText(value);
        v.measure(MeasureSpec.makeMeasureSpec(px(230),MeasureSpec.EXACTLY),MeasureSpec.makeMeasureSpec(0,MeasureSpec.UNSPECIFIED));
        int h=Math.max(67,(int)Math.ceil(v.getMeasuredHeight()/scale)+25);
        int cy=y+h/2;
        box(70,y,326,h,chosen?0xff13352f:DARK,36);
        dot(111,cy,16,chosen?MINT:0xff777e86);
        if(chosen)bounce(icon(CHECK,111,cy,22,INK),40);
        else dot(111,cy,13,DARK);
        place(v,146,y,230,h);
        tap(value,70,y-4,326,h+8,action);
        return y+h+8;
    }
    int reviewRow(String name,String value,int y,Runnable action) {
        int top=y;
        y=paragraph(name,y,320,22,DIM,false);
        y=paragraph(value,y,284,27,WHITE,true)+5;
        icon(NEXT,389,(top+y)/2,22,DIM);
        tap(name+" "+value,62,top,342,y-top,action);
        box(85,y,296,1,0xff2e3234,1);
        return y+6;
    }

    void clock() { clock(43,26); }
    void clock(int y,int size) {
        TextClock t=new TextClock(getContext());
        t.setFormat12Hour("HH:mm"); t.setFormat24Hour("HH:mm");
        style(t,size,WHITE,true);
        place(t,33,y-size*3/4,400,size*3/2);
    }

    void elapsed(long millis,boolean running) {
        int size=millis>=3_600_000 ? 68:96;
        TextView v=center(duration(millis),179,383,size,WHITE,true);
        v.setFontFeatureSettings("tnum");
        if (!running || millis<0) return;
        long base=SystemClock.elapsedRealtime()-millis;
        v.postDelayed(new Runnable() {
            @Override public void run() {
                if (!v.isAttachedToWindow()) return;
                long ms=SystemClock.elapsedRealtime()-base;
                if (ms>=3_600_000 && size>68) v.setTextSize(TypedValue.COMPLEX_UNIT_PX,68*scale);
                v.setText(duration(ms)); v.postDelayed(this,1000-ms%1000);
            }
        },1000-millis%1000);
    }
    static String duration(long ms) {
        if(ms<0)return "-";
        long s=ms/1000;
        return (s>=3600?String.format(Locale.ROOT,"%02d:",s/3600):"")+String.format(Locale.ROOT,"%02d:%02d",s/60%60,s%60);
    }

    View box(int left,int top,int w,int h,int color,int radius) {
        View v=new View(getContext());
        GradientDrawable shape=new GradientDrawable();
        shape.setCornerRadius(px(radius));shape.setColor(color);
        v.setBackground(shape);
        return place(v,left,top,w,h);
    }

    View dot(int x,int y,int radius,int color) {
        return box(x-radius,y-radius,2*radius,2*radius,color,radius);
    }

    private void bounce(View view,int delay) {
        if (!animate) return;
        view.setScaleX(.45f);view.setScaleY(.45f);
        view.animate().scaleX(1).scaleY(1).setStartDelay(delay).setInterpolator(new OvershootInterpolator(2.0f)).setDuration(365).start();
    }

    private final class Target extends Button {
        final int left, top, width, height;
        Target(String label,int x,int y,int w,int h,Runnable click) {
            super(RoundPage.this.getContext(),null,0);
            left=x;top=y;width=w;height=h;
            setBackground(null);
            setStateListAnimator(null);
            setContentDescription(label);
            setOnClickListener(v->click.run());
            setFocusable(true);
        }
        @Override public void setPressed(boolean pressed) {
            super.setPressed(pressed);
            if (!ValueAnimator.areAnimatorsEnabled()) return;
            int first=px(left-2),last=px(left+width+2),upper=px(top-2),lower=px(top+height+2);
            for(int i=0;i<frame.getChildCount();i++) {
                View item=frame.getChildAt(i);
                if(item instanceof Target || item.getLeft()<first || item.getRight()>last ||
                        item.getTop()<upper || item.getBottom()>lower)continue;
                item.setPivotX(px(left+width/2f)-item.getLeft());
                item.setPivotY(px(top+height/2f)-item.getTop());
                float f=pressed?.926f:1;
                item.animate().scaleX(f).scaleY(f).setDuration(pressed?80:320)
                        .setInterpolator(pressed?new DecelerateInterpolator():SPRING).start();
            }
        }
    }
    void tap(String label,int x,int y,int w,int h,Runnable action) {
        place(new Target(label,x,y,w,h,action),x,y,w,h);
    }
    void roundBtn(int glyph,String label,int x,int y,int r,int bg,int fg,Runnable action) {
        dot(x,y,r,bg);
        icon(glyph,x,y,r+3,fg);
        int d=Math.max(r,40);
        tap(label,x-d,y-d,d*2,d*2,action);
    }
    void back(Runnable action) { roundBtn(BACK,"返回",110,83,28,DARK,WHITE,action); }

    void button(String label,int y,int width,int color,Runnable action) {
        button(label,y,width,color,0,action);
    }
    void button(String label,int y,int width,int color,int glyph,Runnable action) {
        int ink=color==DARK?WHITE:INK;
        int x=(466-width)/2;
        box(x,y,width,78,color,39);
        if (glyph!=0) icon(glyph,x+43,y+39,34,ink);
        text(label,233+(glyph==0?0:21),y+39,width-(glyph==0?24:72),30,ink,true);
        tap(label,x,y,width,78,action);
    }

    void dots(int index) {
        for (int i=0;i<3;i++) {
            int x=233+(i-1)*23;
            if (index==i) box(x-9,428,18,8,MINT,4);
            else dot(x,432,4,0xff505458);
        }
    }

    private interface Draw { void path(Canvas c,Paint paint,float progress); }
    private View graphic(int x,int y,int w,int h,boolean motion,Draw draw) {
        View graphic=new View(getContext()) {
            final Paint paint=new Paint(Paint.ANTI_ALIAS_FLAG);
            @Override protected void onDraw(Canvas c) {
                paint.setStrokeCap(Paint.Cap.ROUND); paint.setStrokeJoin(Paint.Join.ROUND);
                c.scale(getWidth()/(float)w,getHeight()/(float)h);
                draw.path(c,paint,getScaleProgress());
            }
            private float getScaleProgress() { return getTag() instanceof Float ? (Float)getTag():1f; }
        };
        if (animate && motion) {
            ValueAnimator animator=ValueAnimator.ofFloat(0f,1f);
            animator.setInterpolator(new OvershootInterpolator(.85f));animator.setDuration(560);
            animator.addUpdateListener(a->{graphic.setTag(a.getAnimatedValue());graphic.invalidate();});
            animator.start();
        }
        return place(graphic,x,y,w,h);
    }

    void ring(int radius,int thickness,int span,double percent,int color) {
        graphic(0,0,466,466,true,(c,p,f)->{
            p.setStyle(Paint.Style.STROKE);p.setStrokeWidth(thickness);
            p.setColor(0xff222629);
            RectF rect=new RectF(233-radius,233-radius,233+radius,233+radius);
            c.drawArc(rect,-90-span,span*2,false,p);
            if(!(percent>0))return;
            p.setShader(new LinearGradient(96,412,341,35,color==BLUE?0xff576cea:0xff129484,color,Shader.TileMode.CLAMP));
            c.drawArc(rect,-90-span,(float)(span*2*Math.min(1,percent/100*f)),false,p);
            p.setShader(null);
        });
    }
    void bars(double[] samples) {
        double high=1;
        for (double n:samples) if(n>high)high=n;
        final double max=high;
        graphic(58,216,350,87,true,(c,p,f)->{
            p.setStyle(Paint.Style.FILL);
            float step=350f/samples.length;
            for (int i=0;i<samples.length;i++){
                float h=samples[i]>0?(float)(82*samples[i]/max)*f:4;
                p.setColor(samples[i]>0?MINT:0xff34393a);
                float x=i*step;
                c.drawRoundRect(x+step*.15f,87-h,x+step*.85f,87,step*.3f,step*.3f,p);
            }
        });
    }
    void ticks() {
        graphic(0,0,466,466,false,(c,p,f)->{
            for (int i=0;i<60;i++) {
                p.setColor(i%5==0?0xff868e92:0xff42484d);
                p.setStrokeWidth(i%5==0?5:3);
                c.drawLine(233,10,233,i%5==0?26:19,p);
                c.rotate(6,233,233);
            }
        });
    }
    void statusIcon(int icon,int color,int y) {
        bounce(dot(233,y,60,(color&0xffffff)|0x17000000),0);
        bounce(dot(233,y,45,(color&0xffffff)|0x20000000),45);
        bounce(icon(icon,233,y,51,color),75);
    }

    View icon(int glyph,int x,int y,int size,int color) {
        return graphic(x-size/2,y-size/2,size,size,false,(c,p,f)->{
            c.scale(size/24f,size/24f);
            p.setColor(color);p.setStyle(Paint.Style.STROKE);p.setStrokeWidth(2.1f);
            Path d=new Path();
            switch (glyph) {
                case BACK: d.moveTo(15,5);d.lineTo(8,12);d.lineTo(15,19);break;
                case NEXT: d.moveTo(9,5);d.lineTo(16,12);d.lineTo(9,19);break;
                case ARROW: d.moveTo(4,12);d.lineTo(20,12);d.moveTo(14,6);d.lineTo(20,12);d.lineTo(14,18);break;
                case PHONE: c.drawRoundRect(6,2,18,22,2,2,p);c.drawLine(11,19,13,19,p);break;
                case PC: c.drawRoundRect(2,4,22,18,2,2,p);c.drawLine(8,21,16,21,p);c.drawLine(12,18,12,21,p);break;
                case MIC:
                    c.drawRoundRect(8,2,16,15,4,4,p);
                    c.drawArc(5,4,19,18,0,180,false,p);
                    c.drawLine(12,18,12,22,p);c.drawLine(9,22,15,22,p);break;
                case CHECK: d.moveTo(4,12);d.lineTo(10,18);d.lineTo(20,6);break;
                case CLOSE: c.drawLine(6,6,18,18,p);c.drawLine(6,18,18,6,p);break;
                case PULSE:
                    d.moveTo(2,12);d.lineTo(7,12);d.lineTo(10,4);d.lineTo(14,20);d.lineTo(17,12);d.lineTo(22,12);break;
                case PLAY: d.moveTo(7,4);d.lineTo(19,12);d.lineTo(7,20);d.close();break;
                case STOP: p.setStyle(Paint.Style.FILL);c.drawRoundRect(5,5,19,19,2,2,p);break;
                case SWAP:
                    d.moveTo(3,7);d.lineTo(20,7);d.lineTo(16,3);d.moveTo(21,17);d.lineTo(4,17);d.lineTo(8,21);break;
                case LOCK:
                    c.drawRoundRect(4,10,20,22,2,2,p);c.drawLine(12,15,12,17,p);
                    d.moveTo(7,10);d.lineTo(7,7);d.cubicTo(7,0,17,0,17,7);d.lineTo(17,10);break;
                case HOUR:
                    d.moveTo(6,3);d.lineTo(18,3);d.lineTo(18,6);d.lineTo(6,18);d.lineTo(6,21);
                    d.lineTo(18,21);d.lineTo(18,18);d.lineTo(6,6);d.close();break;
                case LIST:
                    for(int i=5;i<20;i+=7){c.drawLine(8,i,21,i,p);c.drawPoint(3,i,p);}break;
                case CLOCK:
                    c.drawCircle(12,12,10,p);d.moveTo(12,5);d.lineTo(12,12);d.lineTo(17,14);break;
                case SETUP:
                    c.drawCircle(12,12,3,p);c.drawCircle(12,12,8,p);
                    for(int i=0;i<8;i++){c.drawLine(12,2,12,4,p);c.rotate(45,12,12);}break;
                case CHAT:
                    d.arcTo(new RectF(2,2,22,21),145,332);
                    d.lineTo(2,22);d.close();
                    d.moveTo(9,9);d.cubicTo(9,4,18,6,14,11);d.lineTo(12,13);
                    c.drawPoint(12,16,p);break;
            }
            c.drawPath(d,p);
        });
    }
}
