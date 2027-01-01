package com.antonvanke.switchly.watch;

import android.Manifest;
import android.app.Activity;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.graphics.Canvas;
import android.graphics.Paint;
import android.os.Bundle;
import android.speech.RecognitionListener;
import android.speech.RecognizerIntent;
import android.speech.SpeechRecognizer;
import android.view.View;
import java.util.List;

final class WatchSpeech implements RecognitionListener {
    static final int PERMISSION=31, SYSTEM=32;
    private final Activity app;
    private final Listener sink;
    private final Intent request = new Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH)
            .putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL,RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
            .putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS,true)
            .putExtra(RecognizerIntent.EXTRA_LANGUAGE,"zh-CN");
    private SpeechRecognizer engine;
    private boolean pending;

    interface Listener {
        void partial(String value);
        void complete(String value);
        void noSpeech(String reason);
    }

    static final class Wave extends View {
        private final Paint paint=new Paint(Paint.ANTI_ALIAS_FLAG);
        private final float[] levels=new float[25];
        private float energy;
        private boolean moving;
        Wave(Activity context) {
            super(context);
            paint.setColor(RoundPage.MINT);
        }
        void input(float db){
            energy=Math.max(0,Math.min(1,(db+2)/12));
            if (!moving) { moving=true;postOnAnimation(this::step); }
        }
        private void step() {
            if(!isAttachedToWindow())return;
            System.arraycopy(levels,1,levels,0,levels.length-1);
            levels[levels.length-1]=energy;
            energy*=.72f;
            float max=0;
            for(float level:levels)max=Math.max(max,level);
            invalidate();
            moving=max>.01f;
            if(moving)postDelayed(this::step,45);
        }
        @Override protected void onDraw(Canvas canvas){
            float dx=getWidth()/(float)levels.length;
            for(int i=0;i<levels.length;i++){
                float h=getHeight()*(.065f+.91f*levels[i]);
                float y=(getHeight()-h)/2;
                canvas.drawRoundRect((i+.18f)*dx,y,(i+.82f)*dx,y+h,dx/2,dx/2,paint);
            }
        }
    }
    private final Wave wave;
    WatchSpeech(Activity activity,Listener listener) {
        app=activity;sink=listener;wave=new Wave(activity);
    }
    Wave wave(){return wave;}
    boolean systemPending(){return pending;}
    void start() {
        pending=false;
        if(!SpeechRecognizer.isRecognitionAvailable(app)){system();return;}
        if(app.checkSelfPermission(Manifest.permission.RECORD_AUDIO)!=PackageManager.PERMISSION_GRANTED){
            pending=true;
            app.requestPermissions(new String[]{Manifest.permission.RECORD_AUDIO},PERMISSION);
            return;
        }
        try{
            engine=SpeechRecognizer.createSpeechRecognizer(app);
            engine.setRecognitionListener(this);
            engine.startListening(request);
        }catch(RuntimeException e){system();}
    }
    void stop(){if(engine!=null)engine.stopListening();}
    void cancel() {
        pending=false;
        if(engine!=null) {
            SpeechRecognizer r=engine;
            engine=null;
            r.cancel();
            r.destroy();
        }
    }
    void system() {
        cancel();
        try{
            pending=true;
            app.startActivityForResult(request,SYSTEM);
        }catch(RuntimeException e){
            pending=false;
            sink.noSpeech("没有可用的听写服务");
        }
    }
    void received(Intent data) {
        if(!pending)return;
        pending=false;
        result(data==null?null:data.getStringArrayListExtra(RecognizerIntent.EXTRA_RESULTS));
    }
    private void result(List<String> values) {
        cancel();
        if(values==null || values.isEmpty() || values.get(0).trim().isEmpty())sink.noSpeech("没有听清，请重试");
        else sink.complete(values.get(0).trim());
    }
    @Override public void onReadyForSpeech(Bundle params){sink.partial("正在听");}
    @Override public void onBeginningOfSpeech(){sink.partial("正在听");}
    @Override public void onRmsChanged(float rms){wave.input(rms);}
    @Override public void onBufferReceived(byte[] buffer){}
    @Override public void onEndOfSpeech(){sink.partial("正在识别");}
    @Override public void onError(int error){
        if(engine==null)return;
        if(error==SpeechRecognizer.ERROR_CLIENT || error==SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS){system();return;}
        cancel();
        sink.noSpeech(error==SpeechRecognizer.ERROR_NETWORK || error==SpeechRecognizer.ERROR_NETWORK_TIMEOUT?
                "听写网络异常":"没有听清，请重试");
    }
    @Override public void onResults(Bundle results) {
        if(engine!=null)result(results.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION));
    }
    @Override public void onPartialResults(Bundle results){
        List<String> words=results.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION);
        if(words!=null&&!words.isEmpty())sink.partial(words.get(0));
    }
    @Override public void onEvent(int eventType,Bundle params){}
}
