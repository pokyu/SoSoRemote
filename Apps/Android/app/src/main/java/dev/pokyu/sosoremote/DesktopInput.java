package dev.pokyu.sosoremote;

import org.json.JSONException;
import org.json.JSONObject;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.List;

/** Value-only input. No Android IME context or clipboard accompanies a commit. */
record DesktopInput(String kind,double x,double y,int code,int count,int flags,
                    String characters,boolean momentary) {
    static final int SHIFT=0x20000, CONTROL=0x40000, OPTION=0x80000, COMMAND=0x100000;

    static DesktopInput release() { return new DesktopInput("release",0,0,0,1,0,null,false); }
    static DesktopInput mouse(String kind,double x,double y,int button,int count,int flags) {
        if (!(x>=0 && x<=1 && y>=0 && y<=1 && button>=0 && button<=1 && count>=1 && count<=3))
            throw new IllegalArgumentException("Outside picture");
        return new DesktopInput(kind,x,y,button,count,flags,null,false);
    }
    static DesktopInput scroll(double x,double y) {
        return new DesktopInput("scroll",Math.max(-10000,Math.min(10000,x)),
                Math.max(-10000,Math.min(10000,y)),0,1,0,null,false);
    }
    static DesktopInput key(boolean down,int code,int flags,boolean tap) {
        if (code < 0 || code > 127) throw new IllegalArgumentException("Unsupported key");
        return new DesktopInput(down ? "keyDown" : "keyUp",0,0,code,1,flags,null,tap);
    }
    static List<DesktopInput> tap(int code,int flags) {
        return List.of(key(true,code,flags,true),key(false,code,flags,true));
    }

    private static void commit(ArrayList<DesktopInput> events,StringBuilder text) {
        if (text.length() == 0) return;
        events.add(new DesktopInput("keyDown",0,0,255,1,0,text.toString(),false));
        text.setLength(0);
    }
    static List<DesktopInput> text(String value) {
        ArrayList<DesktopInput> events = new ArrayList<>();
        StringBuilder text = new StringBuilder();
        for (int i=0;i<value.length();) {
            int c = value.codePointAt(i);
            i += Character.charCount(c);
            if (c == '\r' || c == '\n' || c == '\t') {
                if (c == '\r' && i < value.length() && value.charAt(i) == '\n') i++;
                commit(events,text);
                events.addAll(tap(c == '\t' ? 48 : 36,0));
            } else if (!Character.isISOControl(c) && (c < 0xd800 || c > 0xdfff)) {
                if (text.length()+Character.charCount(c)>20) commit(events,text);
                text.appendCodePoint(c);
            }
        }
        commit(events,text);
        return events;
    }

    boolean replaceable() { return kind.equals("move") || kind.equals("drag"); }
    JSONObject json() throws JSONException {
        JSONObject event = new JSONObject().put("kind",kind).put("x",x).put("y",y)
                .put("code",code).put("count",count).put("flags",flags&0x1e0000);
        if (characters != null) event.put("characters",characters);
        if (momentary) event.put("momentary",true);
        return event;
    }
    byte[] bytes() throws JSONException { return json().toString().getBytes(StandardCharsets.UTF_8); }

    static byte[] welcome(JSONObject route,boolean modern,int codecs) throws JSONException {
        JSONObject event = release().json();
        if (route != null) event.put("route",route);
        if (modern) event.put("frameControl","compact1").put("videoCodecs",codecs).put("supportsLZFSE",false);
        return event.toString().getBytes(StandardCharsets.UTF_8);
    }
    static byte[] ack(long id,double arrival) throws JSONException {
        return release().json().put("frameControl","ack1").put("frameID",id)
                .put("arrival",arrival).toString().getBytes(StandardCharsets.UTF_8);
    }
}
