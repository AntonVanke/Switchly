package com.antonvanke.switchly.watch;

import android.Manifest;
import android.app.Activity;
import android.app.Dialog;
import android.app.KeyguardManager;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.graphics.Color;
import android.os.Build;
import android.os.Bundle;
import android.os.SystemClock;
import android.text.InputType;
import android.util.TypedValue;
import android.view.*;
import android.view.inputmethod.*;
import android.widget.*;
import org.json.*;
import java.text.SimpleDateFormat;
import java.util.*;
import java.util.function.Consumer;

import static com.antonvanke.switchly.watch.RoundPage.*;
import static com.antonvanke.switchly.watch.WatchState.obj;

public final class WatchActivity extends Activity {
    private enum Page { PAIR, HOME, MENU, UNLINK, FACE, TASKS, ACTIVITY, PROMPT, REVIEW, RESUME,
        QUOTA, ACCOUNTS, ACCOUNT, SPEED, AVERAGE, RECORD, MANUAL, DRAFT, MODE, RECEIPT, FORGET, MESSAGE, BUSY }
    private final Deque<Page> previous=new ArrayDeque<>();
    private WatchClient client;
    private FrameLayout root;
    private RoundPage ui;
    private Page page=Page.PAIR;
    private JSONObject selectedAccount;
    private String period="7d", text="", target="", turn="", request="", status="", detail="", speechKey="";
    private JSONArray questions=new JSONArray();
    private int questionIndex;
    private boolean editingAnswer,active;
    private Dialog keyboard;
    private WatchSpeech speech;
    private TextView spoken;
    private String lastRender="",stateKey="";
    private boolean touching;
    private long settlingUntil;
    private final Runnable refreshView=this::changed;
    private int operation;
    private static final int NOTIFICATIONS=30;

    private static JSONObject child(JSONObject object,String name){
        JSONObject item=object.optJSONObject(name);
        return item==null?new JSONObject():item;
    }
    private static JSONArray array(JSONObject object,String name){
        JSONArray list=object.optJSONArray(name);
        return list==null?new JSONArray():list;
    }
    private static String date(String pattern,long time){
        return new SimpleDateFormat(pattern,Locale.CHINA).format(new Date(time));
    }
    private static String line(String value){return value.replaceAll("\\s+"," ").trim();}
    private static boolean running(String phase){
        return "running".equals(phase)||"thinking".equals(phase)||"reconnecting".equals(phase);
    }
    private static String label(String phase){
        switch (phase){
            case "waiting":return "等待回答";
            case "thinking":return "思考中";
            case "running":return "正在执行";
            case "reconnecting":return "重连中";
            case "failed":return "执行失败";
            case "paused":return "已暂停";
            case "approval":return "等待审批";
            default:return "已结束";
        }
    }
    private JSONObject data(){return client.overview;}
    private String id(){return data().optString("threadId");}
    private JSONObject history(){return child(data(),"history");}
    private String phase(){return history().optString("state",thread().optString("state"));}
    private String activeTurn(){return history().optString("turnId",history().optString("steerTurnId"));}
    private JSONObject thread(){
        JSONArray list=array(data(),"threads");
        for(int i=0;i<list.length();i++)if(id().equals(list.optJSONObject(i).optString("id")))return list.optJSONObject(i);
        return new JSONObject();
    }
    private String title(){return line(thread().optString("title",id().isEmpty()?"暂无任务":"当前任务"));}
    private JSONObject prompt(){
        JSONArray list=array(history(),"items");
        for(int i=list.length()-1;i>=0;i--){
            JSONObject row=list.optJSONObject(i);
            if ("question".equals(row.optString("kind"))&&!row.optString("requestId").isEmpty()&&!row.has("answered"))return row;
        }
        return new JSONObject();
    }
    private boolean approval(){
        if("approval".equals(phase()))return true;
        JSONArray a=array(history(),"items");
        for(int i=a.length()-1;i>=0;i--){
            JSONObject item=a.optJSONObject(i);
            if("approval".equals(item.optString("kind"))&&!item.has("answered"))return true;
        }
        return false;
    }
    private JSONObject current(){
        JSONArray accounts=array(data(),"accounts");
        for(int i=0;i<accounts.length();i++)if(accounts.optJSONObject(i).optBoolean("current"))return accounts.optJSONObject(i);
        return new JSONObject();
    }
    private static JSONObject quota(JSONObject account,String unit){return child(child(account,"quotas"),unit);}
    private static String percent(JSONObject quota){return quota.has("remaining")?quota.optInt("remaining")+"%":"-";}
    private String issue(){
        if(!client.error.isEmpty())return client.error;
        if(!client.online)return client.status.isEmpty()?"等待 Mac 上线":client.status;
        return data().optString("issue");
    }
    @Override protected void onCreate(Bundle state){
        super.onCreate(state);
        client=WatchClient.get(this);
        root=new FrameLayout(this);
        root.setBackgroundColor(Color.BLACK);
        setContentView(root);
        getWindow().setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE);
        root.addOnLayoutChangeListener((v,x,y,r,b,ox,oy,or,ob)->{
            // Add the first page after the root finishes its own layout pass.
            if(active && ((r-x)!=(or-ox)||(b-y)!=(ob-oy)))root.post(()->render(0));
        });
        destination(getIntent());
        if(state!=null && client.paired && state.containsKey("page")){
            target=state.getString("target",""); turn=state.getString("turn","");
            text=draft("voice:"+target).optString("text");request=state.getString("request","");
            speechKey=state.getString("speechKey","");
            questionIndex=state.getInt("questionIndex");
            editingAnswer=state.getBoolean("editingAnswer");
            questions=array(prompt(),"questions");
            page=Page.valueOf(state.getString("page"));
            if(page==Page.RECORD || page==Page.BUSY || page==Page.MESSAGE || page==Page.ACCOUNT ||
                    ((page==Page.PROMPT||page==Page.REVIEW)&&questionIndex>=questions.length()))page=Page.HOME;
        }
    }
    @Override protected void onSaveInstanceState(Bundle state){
        super.onSaveInstanceState(state);
        state.putString("page",page.name());state.putString("target",target);state.putString("turn",turn);
        state.putString("request",request);state.putString("speechKey",speechKey);
        state.putInt("questionIndex",questionIndex);state.putBoolean("editingAnswer",editingAnswer);
    }
    @Override protected void onNewIntent(Intent intent){
        super.onNewIntent(intent);
        setIntent(intent);
        destination(intent);
        changed();
    }
    private void destination(Intent intent){
        stopListening();
        if(keyboard!=null)keyboard.dismiss();
        operation++;
        previous.clear();
        String task=intent.getStringExtra("task");
        page=!client.paired?Page.PAIR:intent.getBooleanExtra("face",false)?Page.FACE:
                client.receipt!=null?Page.RECEIPT:Page.HOME;
        if(client.paired && task!=null && !task.isEmpty())client.select(task);
        lastRender="";
    }
    @Override public void onWindowFocusChanged(boolean focus){
        super.onWindowFocusChanged(focus);
        if(focus){
            getWindow().getDecorView().setSystemUiVisibility(View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY|
                    View.SYSTEM_UI_FLAG_FULLSCREEN|View.SYSTEM_UI_FLAG_HIDE_NAVIGATION);
            if(active&&root.getChildCount()==0)render(0);
        }
    }
    @Override protected void onStart(){
        super.onStart();active=true;
        client.attach(this::changed);
        changed();
    }
    @Override protected void onStop(){
        active=false;
        touching=false;
        root.removeCallbacks(refreshView);
        client.setSpeedVisible(false);
        client.detach();
        if(speech!=null&&!speech.systemPending()){
            stopListening();
            if(page==Page.RECORD)page=previous.isEmpty()?Page.HOME:previous.pop();
        }
        lastRender="";
        super.onStop();
    }
    @Override protected void onDestroy(){
        if(keyboard!=null)keyboard.dismiss();
        stopListening();super.onDestroy();
    }

    @Override public boolean dispatchTouchEvent(MotionEvent event){
        int action=event.getActionMasked();
        if(action==MotionEvent.ACTION_DOWN)touching=true;
        boolean handled=super.dispatchTouchEvent(event);
        if(action==MotionEvent.ACTION_UP || action==MotionEvent.ACTION_CANCEL){
            touching=false;
            settlingUntil=Math.max(settlingUntil,SystemClock.uptimeMillis()+320);
        }
        return handled;
    }
    private String contentKey(){
        return page+"|"+client.online+client.status+client.code+client.verify+client.error+client.background+
                client.selected+client.pairing+client.receipt+data().toString();
    }
    private void changed(){
        if(!active)return;
        if(!client.paired&&page!=Page.PAIR){destination(new Intent());text="";selectedAccount=null;questions=new JSONArray();}
        if(client.paired&&page==Page.PAIR){previous.clear();page=client.receipt!=null?Page.RECEIPT:Page.HOME;}
        root.removeCallbacks(refreshView);
        if(contentKey().equals(lastRender))return;
        long settling=settlingUntil-SystemClock.uptimeMillis();
        if(client.paired && stateKey.equals(screenKey()) && (touching||settling>0)){
            root.postDelayed(refreshView,Math.max(60,settling));
            return;
        }
        render(0);
    }
    private void open(Page to){
        previous.push(page);page=to;render(1);
    }
    private void main(Page to){
        stopListening();
        if(keyboard!=null)keyboard.dismiss();
        operation++;
        previous.clear();page=to;render(1);
    }
    private void back(){
        if(page==Page.RECORD)stopListening();
        if(page==Page.BUSY)operation++;
        if(page==Page.PROMPT&&questionIndex>0&&!editingAnswer){
            questionIndex--;saveStep();render(-1);return;
        }
        if(!previous.isEmpty()){
            page=previous.pop();
            if(page==Page.PROMPT)editingAnswer=false;
            render(-1);
        }else if(page==Page.PAIR&&client.pairing)client.cancelPair();
        else if(page==Page.HOME||page==Page.PAIR)finish();
        else main(Page.HOME);
    }
    @Override public void onBackPressed(){back();}
    private void swipe(int direction){
        if(page==Page.HOME){open(direction>0?Page.QUOTA:Page.TASKS);return;}
        if(page==Page.QUOTA){if(direction>0)open(Page.SPEED);else main(Page.HOME);return;}
        if(direction<0)back();
    }
    private void message(String title,String explanation){
        status=title;detail=explanation;
        if(page==Page.BUSY||page==Page.RECORD){page=Page.MESSAGE;render(1);}
        else open(Page.MESSAGE);
    }
    private void top(String title){
        ui.clock();ui.back(this::back);
        ui.center(title,93,177,31,WHITE,true);
    }

    private String screenKey(){
        String key=page.name();
        if(page==Page.RECEIPT&&client.receipt!=null)key+=client.receipt.optString("state");
        if(page==Page.PAIR)key+=client.pairing+":"+!client.verify.isEmpty();
        if(page==Page.HOME)key+=client.online+":"+id()+":"+phase();
        if(page==Page.SPEED)key+=child(data(),"speed").has("samples");
        return key;
    }
    private void render(int motion) {
        if(!active || root.getWidth()==0 || root.getHeight()==0)return;
        if(getSystemService(KeyguardManager.class).isDeviceLocked()){
            root.removeAllViews();return;
        }
        if(page==Page.RECORD&&speech!=null&&speech.wave().getParent()!=null)return;
        client.setSpeedVisible(page==Page.SPEED || page==Page.AVERAGE);
        String key=screenKey();
        if(motion==0 && !stateKey.isEmpty() && !stateKey.equals(key))motion=1;
        stateKey=key;
        lastRender=contentKey();
        if(motion!=0)settlingUntil=SystemClock.uptimeMillis()+560;
        int size=Math.min(root.getWidth(),root.getHeight());
        int offset=motion==0&&ui!=null?ui.getScrollY():0;
        ui=new RoundPage(this,size,motion,this::swipe);
        switch(page){
            case PAIR:pair();break;
            case HOME:home();break;
            case MENU:settings();break;
            case UNLINK:
                ui.clock();ui.back(this::back);ui.statusIcon(CLOSE,RED,133);
                ui.center("解除配对？",226,370,42,WHITE,true);
                ui.center("清除本表的配对和草稿",282,376,26,DIM,false);
                ui.button("解除配对",333,242,RED,()->{client.unlink();changed();});break;
            case TASKS:tasks();break;
            case ACTIVITY:activity();break;
            case FACE:face();break;
            case QUOTA:quotaPage();break;
            case ACCOUNTS:accounts();break;
            case ACCOUNT:account();break;
            case SPEED:case AVERAGE:speed();break;
            case PROMPT:case REVIEW:answer();break;
            case RECORD:record();break;
            case MANUAL:
                ui.clock();ui.back(this::back);ui.statusIcon(MIC,GOLD,132);
                ui.center(status,227,365,28,WHITE,true);
                ui.button("输入文字",277,263,MINT,()->input("补充指令",text,false,words->{back();updateDraft(words);}));
                ui.center("重试",394,174,26,DIM,false);
                ui.tap("重试",141,358,184,72,()->{back();listen("");});
                break;
            case DRAFT:case MODE:voiceDraft();break;
            case RESUME:
                ui.clock();ui.back(this::back);ui.statusIcon(PLAY,MINT,130);
                ui.center("继续执行？",225,350,41,WHITE,true);
                ui.center(title(),283,354,30,DIM,false);
                ui.button("继续任务",333,228,MINT,this::resume);break;
            case RECEIPT:case FORGET:receipt();break;
            case BUSY:
                ui.clock();ui.statusIcon(HOUR,MINT,143);
                ui.center(status,249,390,38,WHITE,true);
                ui.center("等待 Mac 回执",314,316,28,DIM,false);break;
            case MESSAGE:
                ui.clock();ui.back(this::back);
                int y=ui.paragraph(status,134,350,36,WHITE,true)+20;
                y=ui.paragraph(detail,y,358,27,DIM,false)+27;
                ui.button("知道了",Math.max(y,319),234,DARK,this::back);break;
        }
        ui.finishPage();
        root.removeAllViews();
        root.addView(ui,new FrameLayout.LayoutParams(size,size,Gravity.CENTER));
        if(offset>0){RoundPage p=ui;p.post(()->p.scrollTo(0,offset));}
    }

    private void pair(){
        ui.clock();
        if(client.pairing){
            boolean verify=!client.verify.isEmpty();
            String value=verify?client.verify:client.code;
            ui.center(verify?"核对两端数字":"手表配对码",102,318,31,verify?GOLD:MINT,true);
            if(!verify&&value.length()==8)value=value.substring(0,4)+" "+value.substring(4);
            ui.center(value,186,406,verify?77:70,WHITE,true);
            int y=ui.paragraph(client.status,248,354,27,DIM,false)+15;
            ui.button("取消配对",Math.max(329,y),242,DARK,client::cancelPair);
        }else{
            ui.icon(SWAP,233,101,60,MINT);
            ui.center("Switchly",168,368,54,WHITE,true);
            int y=ui.paragraph(client.error.isEmpty()?"Mac 设置 → 手机控制\n选择「配对手表」":client.error,216,354,26,client.error.isEmpty()?DIM:GOLD,false)+23;
            ui.button("配对 Mac",y,272,MINT,()->client.pair(client.host));
            ui.center("中继地址",y+119,234,26,DIM,true);
            ui.tap("更改中继地址",124,y+82,218,72,()->input("中继地址",client.host,true,client::pair));
        }
    }
    private void settings(){
        top("设置");
        int y=ui.paragraph(client.host,136,322,23,DIM,false)+8;
        y=ui.paragraph(issue().isEmpty()?client.status:issue(),y,337,24,issue().isEmpty()?MINT:GOLD,false)+21;
        ui.button("表盘速览",y,292,DARK,CLOCK,()->open(Page.FACE));y+=90;
        ui.button(client.background?"关闭任务提醒":"开启任务提醒",y,292,client.background?DARK:MINT,this::toggleAlerts);y+=90;
        ui.button("重新连接",y,292,DARK,()->{client.reconnect();back();});y+=90;
        ui.button("解除配对",y,292,DARK,()->open(Page.UNLINK));
    }
    private void toggleAlerts(){
        if(!client.background&&Build.VERSION.SDK_INT>=33&&checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS)!=PackageManager.PERMISSION_GRANTED){
            requestPermissions(new String[]{Manifest.permission.POST_NOTIFICATIONS},NOTIFICATIONS);
            return;
        }
        setAlerts(!client.background);
    }
    private void setAlerts(boolean value){
        client.setBackground(value);
        if(client.background!=value)message("请检查通知权限","请在系统设置中允许 Switchly 发送通知");
        else render(0);
    }
    @Override public void onRequestPermissionsResult(int code,String[] permissions,int[] grants){
        super.onRequestPermissionsResult(code,permissions,grants);
        boolean allowed=grants.length>0&&grants[0]==PackageManager.PERMISSION_GRANTED;
        if(code==NOTIFICATIONS){
            if(allowed)setAlerts(true);
            else message("任务提醒未开启","请在系统设置中允许通知");
        }
        if(code==WatchSpeech.PERMISSION && speech!=null){
            if(allowed)speech.start();else speech.system();
        }
    }
    @Override protected void onActivityResult(int code,int result,Intent data){
        super.onActivityResult(code,result,data);
        if(code==WatchSpeech.SYSTEM && speech!=null)speech.received(result==RESULT_OK?data:null);
    }

    private long elapsed(){
        JSONObject row=history().has("startedAt")||history().has("durationMs")?history():thread();
        if(row.has("durationMs"))return row.optLong("durationMs");
        if(!row.has("startedAt")||!running(phase())&&!"waiting".equals(phase()))return -1;
        return Math.max(0,System.currentTimeMillis()-(long)(1000*row.optDouble("startedAt")));
    }
    private boolean switching(){
        return !client.selected.isEmpty()&&!client.selected.equals(id());
    }
    private void home(){
        JSONObject q=quota(current(),"5h");
        ui.ring(219,12,137,q.optDouble("remaining"),MINT);
        ui.clock();
        ui.tap("表盘速览",174,17,118,52,()->open(Page.FACE));
        ui.roundBtn(LIST,"选择任务",107,108,27,DARK,WHITE,()->open(Page.TASKS));
        ui.roundBtn(SETUP,"设置",359,108,27,DARK,WHITE,()->open(Page.MENU));
        ui.dot(155,100,6,client.online?MINT:GOLD);
        ui.text(data().optString("host","Mac"),244,100,151,26,WHITE,false);
        if(!client.online || switching() || id().isEmpty() || !issue().isEmpty()){
            String state=issue();
            if(state.isEmpty())state=switching()||data().length()==0?"正在同步…":"暂无任务";
            ui.center(state,193,368,34,WHITE,true);
            ui.center(client.online?"Mac 已连接":"请检查手表和 Mac 的网络",246,350,25,DIM,false);
            ui.button(client.online?"刷新":"重新连接",291,270,MINT,()->{
                if(client.online)client.refresh();else client.reconnect();
            });
            ui.tap("查看连接状态",82,148,302,121,()->open(Page.MENU));
        }else{
            long duration=elapsed();
            String state=phase();
            if(duration>=0)ui.elapsed(duration,!history().has("durationMs")&&(running(state)||"waiting".equals(state)));
            else ui.center(label(state),185,356,50,WHITE,true);
            ui.center(title(),249,357,32,WHITE,true);
            ui.tap("任务活动",69,149,328,126,()->{client.select(id());open(Page.ACTIVITY);});
            int count=array(prompt(),"questions").length();
            if(client.receipt!=null){
                boolean ok="ok".equals(client.receipt.optString("state"));
                ui.button(ok?"已收到回执":"查看回执",292,282,ok?MINT:GOLD,ok?CHECK:HOUR,()->open(Page.RECEIPT));
            }else if(count>0)ui.button(count+" 题待回答",292,296,GOLD,CHAT,this::startAnswer);
            else if(approval())ui.button("等待审批",292,278,GOLD,LOCK,()->open(Page.ACTIVITY));
            else if(running(state)){
                ui.box(76,292,218,78,0xff12342f,39);
                ui.icon(PULSE,113,331,31,MINT);
                ui.text(label(state),204,331,153,30,MINT,true);
                ui.tap("正在执行",76,292,218,78,()->{client.select(id());open(Page.ACTIVITY);});
                ui.roundBtn(MIC,"语音补充",349,331,39,MINT,INK,this::beginVoice);
            }else if(history().has("resumeTurnId")){
                ui.button("继续任务",292,278,0xffd4d9e0,PLAY,this::confirmResume);
            }else ui.button("idle".equals(state)?"任务已完成":label(state),292,286,
                    "idle".equals(state)?MINT:GOLD,"idle".equals(state)?CHECK:LIST,()->open(Page.ACTIVITY));
        }
        ui.center("5 小时剩余 "+percent(q),399,268,24,MINT,true);
        ui.tap("查看额度",123,374,220,82,()->open(Page.QUOTA));
        ui.dots(0);
    }

    private void face(){
        ui.ticks();
        ui.center(date("M 月 d 日   E",System.currentTimeMillis()),84,308,27,DIM,false);
        ui.clock(180,116);
        ui.tap("当前任务",55,112,356,121,()->main(Page.HOME));
        ui.icon(SWAP,141,269,31,MINT);
        ui.text("5 小时  "+percent(quota(current(),"5h")),262,269,196,29,MINT,true);
        ui.tap("查看额度",105,237,256,67,()->open(Page.QUOTA));
        int count=array(prompt(),"questions").length();
        String state=!client.online?"未连接":count>0?count+" 题待答":approval()?"待审批":id().isEmpty()?"暂无任务":label(phase());
        ui.button(state,311,236,count>0||!client.online||approval()?GOLD:MINT,count>0?CHAT:PULSE,
                ()->{if(count>0&&client.online)startAnswer();else main(Page.HOME);});
    }
    private void tasks(){
        top("任务");
        ui.button(client.selected.isEmpty()?"自动选择中":"恢复自动选择",140,305,client.selected.isEmpty()?MINT:DARK,()->{
            client.select("");main(Page.HOME);
        });
        JSONArray rows=array(data(),"threads");
        int y=236;
        for(int i=0;i<rows.length();i++){
            JSONObject item=rows.optJSONObject(i);
            String task=item.optString("id"),name=line(item.optString("title"));
            String group=item.optString("project"), state=item.optString("state");
            boolean chosen=id().equals(task);
            ui.box(63,y,340,101,chosen?0xff12342f:DARK,41);
            ui.center(name,y+32,292,29,chosen?MINT:WHITE,true);
            ui.center(label(state)+(group.isEmpty()?"":" · "+group),y+70,281,23,"waiting".equals(state)?GOLD:DIM,false);
            ui.tap(name+" "+label(state)+" "+group,63,y,340,101,()->{client.select(task);main(Page.HOME);});
            y+=112;
        }
        if(rows.length()==0)ui.center("暂无任务",291,328,30,DIM,false);
    }
    private void activity(){
        top("任务活动");
        if(approval()){
            ui.statusIcon(LOCK,GOLD,178);
            ui.center("请在 Mac 上审批",278,374,38,WHITE,true);
            ui.button("知道了",335,219,DARK,this::back);
            return;
        }
        String state=phase();
        JSONArray items=array(history(),"items");
        List<String> logs=new ArrayList<>();
        for(int i=items.length()-1;i>=0 && logs.size()<3;i--){
            JSONObject item=items.optJSONObject(i);
            String kind=item.optString("kind");
            if(!"activity".equals(kind)&&!"error".equals(kind))continue;
            String value=item.optString("title");
            if(value.isEmpty())value=item.optString("text");
            if(!value.isEmpty())logs.add(line(value));
        }
        if("idle".equals(state)&&history().has("durationMs")){
            ui.statusIcon(CHECK,MINT,171);
            ui.center("任务已完成",264,348,39,WHITE,true);
            ui.center(title()+" · "+RoundPage.duration(elapsed()),308,328,25,DIM,false);
            ui.button("手机查看",343,235,DARK,PHONE,this::handoffThread);
        }else{
            if(logs.isEmpty())logs.add(label(state));
            if(logs.size()>1)ui.box(84,168,4,62*(logs.size()-1),0xff34383b,2);
            for(int i=0;i<logs.size();i++){
                int y=168+i*62;
                String entry=logs.get(i);
                ui.dot(86,y,i==0?10:7,i==0?MINT:0xff59626c);
                ui.text(entry,252,y,279,28,i==0?WHITE:DIM,i==0).setGravity(Gravity.START|Gravity.CENTER_VERTICAL);
                ui.tap(entry,70,y-30,324,60,()->message("活动详情",entry));
            }
            if(prompt().length()>0)ui.button("去回答",335,242,GOLD,CHAT,this::startAnswer);
            else if(history().has("resumeTurnId"))ui.button("继续任务",335,244,MINT,PLAY,this::confirmResume);
            else ui.button("手机查看",335,242,DARK,PHONE,this::handoffThread);
        }
        int y=ui.paragraph(title(),464,335,28,WHITE,true)+8;
        y=ui.paragraph(thread().optString("project"),y,336,23,DIM,false)+23;
        if(history().has("blockedReason"))y=ui.paragraph(history().optString("blockedReason"),y,335,25,GOLD,false)+18;
        ui.button("切换任务",y,292,DARK,LIST,()->open(Page.TASKS));
    }

    private static String initials(JSONObject user){
        String name=user.optString("name");
        if(name.isEmpty()||name.startsWith("账号 "))return "A"+user.optInt("id");
        int n=name.offsetByCodePoints(0,Math.min(2,name.codePointCount(0,name.length())));
        return name.substring(0,n).toUpperCase(Locale.ROOT);
    }
    private void avatar(JSONObject user,int x,int y,int r){
        int[] colors={0xff008a75,0xff3477d9,0xff9a5d31,0xff7651b7,0xff207e68,0xff637891};
        ui.dot(x,y,r,colors[Math.floorMod(user.optInt("id"),colors.length)]);
        ui.text(initials(user),x,y,r*2-4,Math.round(r*.77f),WHITE,true);
    }
    private void quotaPage(){
        JSONObject user=current();
        ui.ring(220,13,136,quota(user,"5h").optDouble("remaining"),MINT);
        ui.ring(197,13,134,quota(user,"7d").optDouble("remaining"),BLUE);
        if(user.length()>0)avatar(user,141,107,20);
        ui.text(user.optString("name","未登录"),260,107,182,28,WHITE,true);
        ui.box(232,167,2,120,0xff25272a,1);
        for(int i=0;i<2;i++){
            String key=i==0?"5h":"7d";
            JSONObject q=quota(user,key);
            int x=147+i*172;
            String label=i==0?"5 小时剩余":"7 天剩余";
            ui.text(label,x,170,163,24,i==0?MINT:BLUE,true);
            int value=q.optInt("remaining",0);
            ui.text(q.has("remaining")?String.valueOf(value):"-",x-13,224,107,value>=100?53:66,WHITE,true);
            if(q.has("remaining"))ui.text("%",x+49,232,32,31,WHITE,true);
            String reset=q.has("resetAt")?date(i==0?"HH:mm":"M/d",(long)(1000*q.optDouble("resetAt")))+" 重置":"-";
            ui.text(reset,x,283,158,23,DIM,false);
            ui.tap(label,x-75,134,150,173,()->{period=key;open(Page.ACCOUNTS);});
        }
        ui.button("查看账号",327,241,DARK,SWAP,()->{period="7d";open(Page.ACCOUNTS);});
        ui.dots(1);
    }
    private void accounts(){
        top(period.equals("5h")?"5 小时剩余":"7 天剩余");
        JSONArray list=array(data(),"accounts");
        if(list.length()==0)ui.center("暂无账号",232,328,32,DIM,false);
        for(int i=0;i<list.length();i++){
            JSONObject item=list.optJSONObject(i),q=quota(item,period);
            int y=171+i*92;
            String name=item.optString("name");
            avatar(item,89,y,26);
            String nameTag=name+(item.optBoolean("current")?" ✓":"");
            ui.text(nameTag,210,y-9,164,27,item.optBoolean("current")?MINT:WHITE,true).setGravity(Gravity.CENTER_VERTICAL|Gravity.START);
            ui.text(item.optBoolean("authorizationExpired")?"失效":percent(q),341,y-9,80,26,item.optBoolean("authorizationExpired")?GOLD:MINT,true);
            ui.box(128,y+17,246,7,0xff282d30,4);
            if(q.optInt("remaining")>0)ui.box(128,y+17,Math.min(246,Math.round(q.optInt("remaining")*2.46f)),7,MINT,4);
            ui.tap(name+" "+percent(q),57,y-40,342,83,()->{selectedAccount=item;open(Page.ACCOUNT);});
        }
    }
    private void account(){
        JSONObject item=selectedAccount;
        ui.clock();ui.back(this::back);
        avatar(item,233,116,42);
        ui.center(item.optString("name"),202,362,37,WHITE,true);
        ui.center((period.equals("5h")?"5 小时":"7 天")+"剩余 "+percent(quota(item,period)),259,355,31,MINT,true);
        boolean current=item.optBoolean("current"),authorized=item.optBoolean("authorized");
        ui.center(current?"当前账号":authorized?"切换会重开 ChatGPT":"请在 Mac 重新授权",304,342,24,DIM,false);
        if(!current&&authorized)ui.button("手机确认",339,247,DARK,PHONE,()->{
            JSONArray accounts=array(data(),"accounts");
            for(int i=0;i<accounts.length();i++){
                JSONObject a=accounts.optJSONObject(i);
                if(a.optInt("id")==item.optInt("id")&&a.optString("name").equals(item.optString("name"))&&a.optBoolean("authorized")&&!a.optBoolean("current")){
                    handoff(obj("accountId",a.optInt("id")));return;
                }
            }
            message("账号已变化","请重新选择目标账号");
        });
        else ui.button("知道了",339,223,DARK,this::back);
    }
    private static String speedValue(JSONObject speed,String key){
        double v=speed.optDouble(key,Double.NaN);
        return Double.isNaN(v)?"-":String.format(Locale.ROOT,"%.1f",v);
    }
    private void speed(){
        JSONObject s=child(data(),"speed");
        String model=s.optString("model","暂无速度数据");
        if(page==Page.AVERAGE){
            top("输出速度");
            ui.center(model,149,335,27,MINT,true);
            String[] labels={"当前","24 小时均速","7 天基线"},keys={"current","average","baseline"};
            for(int i=0;i<3;i++){
                ui.text(labels[i],160,212+59*i,182,28,DIM,false).setGravity(Gravity.START|Gravity.CENTER_VERTICAL);
                ui.text(speedValue(s,keys[i]),316,212+59*i,127,32,WHITE,true).setGravity(Gravity.END|Gravity.CENTER_VERTICAL);
            }
            ui.center("Token/s",390,214,24,DIM,false);
        }else{
            ui.clock();ui.center("模型输出速度",98,277,30,WHITE,true);
            String value=speedValue(s,"current");
            ui.text(value,183,177,243,value.length()>5?62:77,WHITE,true);
            ui.text("Token/s",350,195,93,23,DIM,false);
            JSONArray samples=array(s,"samples");
            if(samples.length()>0){
                double[] values=new double[samples.length()];
                for(int i=0;i<values.length;i++)values[i]=samples.optDouble(i,Double.NaN);
                ui.bars(values);
            }
            ui.center(samples.length()==0?"暂无小时统计":"近 24 小时",333,316,23,DIM,false);
            ui.center(model,380,264,27,WHITE,true);
            ui.tap("速度对比",57,109,352,298,()->open(Page.AVERAGE));ui.dots(2);
        }
    }

    private JSONObject draft(String key){return child(client.draft,key);}
    private boolean save(String key,JSONObject item){
        JSONObject value=new JSONObject();
        try{
            Iterator<String> keys=client.draft.keys();
            while(keys.hasNext()){
                String k=keys.next();
                if(!key.equals(k))value.put(k,client.draft.opt(k));
            }
            if(item!=null)value.put(key,item);
        }catch(JSONException ex){throw new IllegalArgumentException(ex);}
        if(client.saveDraft(value))return true;
        message("无法保存草稿","请检查手表存储空间");
        return false;
    }
    private void startAnswer(){
        JSONObject p=prompt();
        request=p.optString("requestId");
        questions=array(p,"questions");
        if(request.isEmpty()||questions.length()==0){message("没有待回答问题","请刷新后再试");return;}
        target=id();turn=activeTurn();
        client.select(target);
        questionIndex=Math.min(draft(request).optInt("step"),questions.length()-1);
        editingAnswer=false;
        open(Page.PROMPT);
    }
    private String qid(int index){return questions.optJSONObject(index).optString("id");}
    private JSONObject entry(int index){return child(draft(request),"q:"+qid(index));}
    private JSONArray parts(int index){
        JSONObject row=entry(index);
        JSONArray values=new JSONArray();
        if(!row.optString("choice").isEmpty())values.put(row.optString("choice"));
        if(!row.optString("note").isEmpty())values.put(row.optString("note"));
        return values;
    }
    private boolean saveStep(){
        JSONObject card=draft(request);
        try {card.put("step",questionIndex);}
        catch(JSONException invalid){throw new IllegalArgumentException(invalid);}
        return save(request,card);
    }
    private void changeEntry(String choice,String note,boolean proceed){
        JSONObject card=draft(request);
        try{card.put("q:"+qid(questionIndex),obj("choice",choice,"note",note));}
        catch(JSONException invalid){throw new IllegalArgumentException(invalid);}
        if(!save(request,card))return;
        if(proceed)advance();
        else render(0);
    }
    private void advance(){
        if(parts(questionIndex).length()==0)return;
        if(editingAnswer){editingAnswer=false;back();return;}
        if(questionIndex==questions.length()-1){open(Page.REVIEW);return;}
        questionIndex++;
        if(saveStep())render(1);
    }
    private boolean validPrompt(){
        return target.equals(id())&&turn.equals(activeTurn())&&request.equals(prompt().optString("requestId"))
                &&sameQuestions(array(prompt(),"questions"));
    }
    private boolean sameQuestions(JSONArray live){
        if(live.length()!=questions.length())return false;
        for(int i=0;i<questions.length();i++){
            JSONObject old=questions.optJSONObject(i),next=live.optJSONObject(i);
            if(!old.optString("id").equals(next.optString("id"))||
                    !old.optString("question").equals(next.optString("question")))return false;
            JSONArray before=array(old,"options"),after=array(next,"options");
            if(before.length()!=after.length())return false;
            for(int j=0;j<before.length();j++)if(!before.optJSONObject(j).optString("label")
                    .equals(after.optJSONObject(j).optString("label")))return false;
        }
        return true;
    }
    private void answer(){
        if(!validPrompt()){
            ui.clock();ui.statusIcon(CHAT,GOLD,136);
            ui.center("提问已更新",235,360,40,WHITE,true);
            ui.center("请回到原任务核对",291,347,28,DIM,false);
            ui.button("查看任务",339,238,MINT,()->main(Page.HOME));
            return;
        }
        if(page==Page.REVIEW){
            top("核对回答");
            ui.center(title(),145,334,26,DIM,false);
            int y=168;
            for(int i=0;i<questions.length();i++){
                final int index=i;
                String name=questions.optJSONObject(i).optString("question");
                JSONObject answer=entry(i);
                String choice=answer.optString("choice"),note=answer.optString("note");
                String value=choice.isEmpty()?note:note.isEmpty()?choice:choice+"\n"+note;
                y=ui.reviewRow(name,value.isEmpty()?"请补充回答":value,y,()->{
                    editingAnswer=true;questionIndex=index;open(Page.PROMPT);
                });
            }
            ui.button("提交回答",actionY(y+8,325),258,MINT,CHECK,this::submitAnswers);
            return;
        }
        ui.roundBtn(BACK,"返回",118,70,27,DARK,WHITE,this::back);
        ui.roundBtn(PHONE,"在手机上回答",348,70,27,DARK,WHITE,this::handoffThread);
        ui.center("第 "+(questionIndex+1)+" / "+questions.length()+" 题",68,145,25,GOLD,true);
        JSONObject q=questions.optJSONObject(questionIndex),saved=entry(questionIndex);
        String choice=saved.optString("choice"),note=saved.optString("note");
        String content=q.optString("question");
        int y=ui.paragraph(content,105,343,content.length()>12?29:32,WHITE,true)+12;
        JSONArray options=array(q,"options");
        for(int i=0;i<options.length();i++){
            JSONObject a=options.optJSONObject(i);
            String option=a.optString("label"),description=a.optString("description");
            y=ui.option(option+(description.isEmpty()?"":"\n"+description),y,option.equals(choice),
                    ()->changeEntry(option,note,true));
        }
        if(!note.isEmpty())y=ui.paragraph(note,y+9,315,28,MINT,false)+18;
        String action=note.isEmpty()?(choice.isEmpty()?"输入回答":"补充说明"):"修改文字";
        if(y>=405 && y<466)y=474;
        y=Math.max(y,334);
        ui.box(119,y,151,61,DARK,31);
        ui.text(action,194,y+30,135,25,WHITE,true);
        ui.tap(action,115,y-3,155,70,()->input(action,note,false,value->changeEntry(choice,value,!value.isEmpty())));
        ui.dot(310,y+30,31,DARK);ui.icon(MIC,310,y+30,33,MINT);
        ui.tap("语音回答",273,y-3,74,70,()->listen(qid(questionIndex)));
        y+=79;
        if(y>=407&&y<465)y=477;
        if(!choice.isEmpty()){
            ui.button("取消选择",y,275,DARK,()->changeEntry("",note,false));y+=90;
        }
        if(parts(questionIndex).length()>0)
            ui.button(editingAnswer?"完成":questionIndex==questions.length()-1?"核对回答":"下一题",y,278,MINT,this::advance);
    }
    private int actionY(int y,int min) {
        if (y<=352 || y>=466) return Math.max(y,min);
        if(y<=405) {
            ui.icon(NEXT,233,y+21,27,DIM).setRotation(90);
            ui.tap("向下滚动",152,y,162,58,()->ui.fullScroll(View.FOCUS_DOWN));
        }
        return 476;
    }

    private void submitAnswers(){
        if(!validPrompt()){render(0);return;}
        Map<String,JSONArray> answers=new LinkedHashMap<>();
        for(int i=0;i<questions.length();i++){
            if(parts(i).length()==0){
                editingAnswer=true;questionIndex=i;open(Page.PROMPT);return;
            }
            answers.put(qid(i),parts(i));
        }
        submit("answer",obj("threadId",target,"requestId",request,"answers",new JSONObject(answers)));
    }

    private void input(String title,String initial,boolean domain,Consumer<String> result){
        Dialog dialog=new Dialog(this,android.R.style.Theme_Material_NoActionBar_Fullscreen);
        keyboard=dialog;
        int generation=operation;
        dialog.setOnDismissListener(d->{if(keyboard==dialog)keyboard=null;});
        int size=Math.min(root.getWidth(),root.getHeight());
        RoundPage panel=new RoundPage(this,size,1,null);
        panel.clock();
        panel.center(title,103,305,32,WHITE,true);
        panel.box(53,146,360,139,DARK,36);
        EditText field=new EditText(dialog.getContext());
        field.setText(initial);field.setTextColor(WHITE);
        field.setContentDescription(title);
        field.setTextSize(TypedValue.COMPLEX_UNIT_PX,size*28f/466);
        field.setBackground(null);field.setPadding(0,0,0,0);
        field.setGravity(Gravity.CENTER);
        field.setInputType(InputType.TYPE_CLASS_TEXT|(domain?InputType.TYPE_TEXT_VARIATION_URI:
                InputType.TYPE_TEXT_FLAG_MULTI_LINE|InputType.TYPE_TEXT_FLAG_CAP_SENTENCES));
        field.setMaxLines(domain?1:3);field.setHorizontallyScrolling(domain);
        field.setSelection(initial.length());
        field.setImeOptions(domain?EditorInfo.IME_ACTION_DONE:EditorInfo.IME_ACTION_NONE);
        panel.place(field,72,155,322,121);
        Runnable commit=()->{
            if(!dialog.isShowing())return;
            dialog.dismiss();
            if(generation==operation && (domain?!client.paired:client.paired))result.accept(field.getText().toString().trim());
        };
        field.setOnEditorActionListener((v,action,event)->{
            if(action!=EditorInfo.IME_ACTION_DONE)return false;
            commit.run();
            return true;
        });
        panel.roundBtn(CLOSE,"取消",166,357,45,DARK,WHITE,dialog::dismiss);
        panel.roundBtn(CHECK,"完成",300,357,45,MINT,INK,commit);
        panel.finishPage();
        dialog.setContentView(panel,new FrameLayout.LayoutParams(size,size,Gravity.CENTER));
        Window window=dialog.getWindow();
        window.setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_ADJUST_PAN);
        window.getDecorView().setSystemUiVisibility(View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY|
                View.SYSTEM_UI_FLAG_FULLSCREEN|View.SYSTEM_UI_FLAG_HIDE_NAVIGATION);
        dialog.show();
        field.requestFocus();
        field.post(()->getSystemService(InputMethodManager.class).showSoftInput(field,0));
    }

    private void beginVoice(){
        if(!client.online||!running(phase())||activeTurn().isEmpty()){message("任务已更新","请回到原任务查看");return;}
        if(WatchState.outstanding(client.receipt)){open(Page.RECEIPT);return;}
        target=id();turn=activeTurn();
        client.select(target);
        JSONObject saved=draft("voice:"+target);
        text=saved.optString("text");
        if(!text.isEmpty())open(Page.DRAFT);
        else listen("");
    }
    private void listen(String key){
        speechKey=key;
        speech=new WatchSpeech(this,new WatchSpeech.Listener(){
            @Override public void partial(String words){if(spoken!=null)spoken.setText(words);}
            @Override public void complete(String words){
                if(page!=Page.RECORD)return;
                back();
                if(!speechKey.isEmpty()){
                    if(validPrompt()&&qid(questionIndex).equals(speechKey))changeEntry(entry(questionIndex).optString("choice"),words,true);
                    return;
                }
                updateDraft(words);
            }
            @Override public void noSpeech(String reason){
                if(page!=Page.RECORD)return;
                stopListening();
                status=reason;detail="可改用文字输入";
                page=speechKey.isEmpty()?Page.MANUAL:Page.MESSAGE;render(1);
            }
        });
        open(Page.RECORD);
        speech.start();
    }
    private void record(){
        if(speech==null){main(Page.HOME);return;}
        ui.clock();ui.back(this::back);
        ui.center("语音输入",105,266,32,WHITE,true);
        ui.place(speech.wave(),72,149,322,117);
        spoken=ui.center("正在准备…",300,353,29,WHITE,false);
        ui.roundBtn(STOP,"结束听写",233,382,40,MINT,INK,()->{
            if(speech!=null)speech.stop();
        });
    }
    private void stopListening(){
        if(speech!=null){speech.cancel();speech=null;}
        spoken=null;
    }
    private void updateDraft(String words){
        if(words.isEmpty())return;
        if(!save("voice:"+target,obj("text",words,"turnId",turn)))return;
        text=words;
        if(page!=Page.DRAFT)open(Page.DRAFT);else render(0);
    }
    private void voiceDraft(){
        boolean choose=page==Page.MODE;
        top(choose?"发送方式":"指令草稿");
        int y=ui.paragraph(text,139,355,text.length()>10?29:36,WHITE,true)+22;
        if(!choose){
            ui.center(title(),y+17,341,25,DIM,false);
            boolean prior=!turn.equals(draft("voice:"+target).optString("turnId"));
            if(prior){
                ui.center("这是上轮的草稿",y+56,311,25,GOLD,false);
                y+=35;
                ui.button("用于当前任务",y+53,269,MINT,()->updateDraft(text));
            }else ui.button("选择发送方式",y+53,269,MINT,()->open(Page.MODE));
            ui.button("重新说",y+142,241,DARK,MIC,()->listen(""));
            ui.button("修改文字",y+231,242,DARK,()->input("补充指令",text,false,this::updateDraft));
            ui.button("清空草稿",y+320,229,DARK,()->{if(save("voice:"+target,null)){text="";back();}});
        }else{
            y=Math.max(y,210);
            ui.button("立即引导",y,306,MINT,ARROW,()->sendVoice(false));
            ui.button("结束后跟随",y+99,283,DARK,HOUR,()->sendVoice(true));
        }
    }
    private void sendVoice(boolean follow){
        if(!turn.equals(activeTurn())||!target.equals(id())||!running(phase())){
            message("任务已更新","指令草稿已保留，请回到原任务核对");return;
        }
        JSONObject h=history();
        if(!h.optBoolean(follow?"canQueue":"canSteer")||h.optBoolean("modelBusy")){
            message("暂时无法发送",h.optString("blockedReason","请等待当前任务恢复"));return;
        }
        submit(follow?"enqueue":"send",obj("threadId",target,"text",text,"mode",follow?"follow":"steer",
                "expectedTurnId",turn,"lastTurnId",h.optString("lastTurnId",turn)));
    }
    private void submit(String method,JSONObject params){
        if(WatchState.outstanding(client.receipt)){open(Page.RECEIPT);return;}
        if(!client.online){message("等待 Mac 上线","草稿已保留，请重连后再提交");return;}
        if(client.submit(method,params))main(Page.RECEIPT);
        else message("暂时无法提交",issue());
    }
    private void receipt(){
        JSONObject ticket=client.receipt;
        if(ticket==null){ui.center("暂无回执",228,350,34,DIM,true);return;}
        String state=ticket.optString("state"),method=ticket.optString("method");
        boolean answer="answer".equals(method),follow="enqueue".equals(method);
        ui.clock();
        if(page==Page.FORGET&&WatchState.outstanding(ticket)){
            ui.back(this::back);
            ui.center("已核对原任务？",157,361,37,WHITE,true);
            ui.paragraph("移除回执后不会再查询。请勿重复提交。",210,324,27,GOLD,false);
            ui.button("移除回执",327,240,DARK,this::dismiss);
        }else if("ok".equals(state)){
            ui.statusIcon(answer||!follow?CHECK:HOUR,MINT,127);
            ui.center(answer?"Mac 已收到回答":follow?"已加入跟随队列":"已发送引导",230,399,40,WHITE,true);
            ui.center(answer?"已核对原提问":follow?"本轮完成后发送":"已追加到当前任务",286,380,27,DIM,false);
            ui.button("查看任务",332,230,DARK,this::dismiss);
        }else if("failed".equals(state)){
            ui.statusIcon(CLOSE,GOLD,112);
            ui.center("提交未完成",212,372,38,WHITE,true);
            int y=ui.paragraph(ticket.optString("error","请核对原对话"),253,348,26,DIM,false);
            ui.button("回到任务",Math.max(y+24,332),245,DARK,this::dismiss);
        }else{
            boolean wait="pending".equals(state)&&client.online;
            ui.statusIcon(HOUR,wait?MINT:GOLD,116);
            ui.center(wait?"正在提交":answer?"回答待核对":"消息待核对",210,376,40,WHITE,true);
            String reason=client.online?ticket.optString("error"):issue();
            int y=ui.paragraph(reason.isEmpty()?"等待 Mac 回执":reason,250,349,26,DIM,false);
            y=Math.max(y+14,327);
            ui.button(client.online?"核对状态":"重新连接",y,246,GOLD,()->{if(client.online)client.recheck();else client.reconnect();});
            if(!wait)ui.button("已核对原任务",y+90,292,DARK,()->open(Page.FORGET));
        }
    }
    private void dismiss(){
        JSONObject receipt=client.receipt;
        if(receipt!=null){
            JSONObject params=child(receipt,"params");
            if("ok".equals(receipt.optString("state"))){
                String key=params.optString("requestId","voice:"+params.optString("threadId"));
                if(!save(key,null))return;
            }
            client.select(params.optString("threadId"));
        }
        main(Page.HOME);
        client.dismissReceipt();
        client.refresh();
    }
    private void confirmResume(){
        target=id();turn=history().optString("resumeTurnId");
        client.select(target);
        open(Page.RESUME);
    }
    private void resume(){
        if(!target.equals(id())||turn.isEmpty()||!turn.equals(history().optString("resumeTurnId"))){
            message("原任务已更新","请核对后再继续");return;
        }
        status="正在继续任务";
        int token=++operation;open(Page.BUSY);
        client.request("continueTask",obj("threadId",target,"expectedTurnId",turn),(result,error)->{
            if(token!=operation||isDestroyed())return;
            if(!error.isEmpty()){message("尚未确认继续",error);return;}
            if(result!=null&&result.optBoolean("continued")&&target.equals(result.optString("threadId"))&&
                    !result.optString("turnId").isEmpty()&&!turn.equals(result.optString("turnId"))){
                main(Page.HOME);client.refresh();
            }else message("尚未确认继续","请在 Mac 核对原任务");
        });
    }
    private void handoffThread(){handoff(obj("threadId",id()));}
    private void handoff(JSONObject params){
        status="正在转到手机";
        int token=++operation;
        open(Page.BUSY);
        client.request("watch.handoff",params,(result,error)->{
            if(token!=operation||isDestroyed())return;
            if(!error.isEmpty()){message("未能转到手机",error);return;}
            message("请在手机上继续",result.optInt("online")>0?"请在手机端点开手表请求":"请在 5 分钟内打开手机端接收");
        });
    }
}
