package dev.pokyu.sosoremote;

/** One transform for the video layer, JPEG fallback, touch, mouse and zoom. */
final class DesktopViewport {
    record Point(double x,double y) {}
    private int viewW,viewH,sourceW,sourceH;
    private Point anchor;
    void focus(Point point) { anchor=point; }
    float zoom = 1, left, top, width, height;

    void layout(int w,int h,int pixelsWide,int pixelsHigh) {
        if (viewW==w && viewH==h && sourceW==pixelsWide && sourceH==pixelsHigh) return;
        float scale = zoom;
        Point pin = anchor != null ? anchor : position(viewW/2f,viewH/2f);
        boolean keep = scale>1 && pin!=null && viewW>0 && viewH>0 && w>0 && h>0 &&
                sourceW==pixelsWide && sourceH==pixelsHigh;
        double x = keep ? (left+pin.x()*width)/viewW : 0;
        double y = keep ? (top+pin.y()*height)/viewH : 0;
        viewW=w;
        viewH=h;
        sourceW=pixelsWide;
        sourceH=pixelsHigh;
        fit();
        if (keep) {
            width*=scale;
            height*=scale;
            zoom=scale;
            left=(float)(w*x-pin.x()*width);
            top=(float)(h*y-pin.y()*height);
            pan(0,0);
            anchor=pin;
        }
    }
    void fit() {
        anchor=null;
        zoom = 1;
        float factor = sourceW>0 && sourceH>0 ? Math.min((float)viewW/sourceW,(float)viewH/sourceH) : 0;
        width = sourceW*factor;
        height = sourceH*factor;
        left = (viewW-width)/2;
        top = (viewH-height)/2;
    }
    void magnify(float factor,float x,float y) {
        if (width<=0 || height<=0 || !Float.isFinite(factor) || factor<=0) return;
        float next = Math.max(1,Math.min(4,zoom*factor));
        float ratio = next/zoom;
        width *= ratio;
        height *= ratio;
        left = x-(x-left)*ratio;
        top = y-(y-top)*ratio;
        zoom = next;
        pan(0,0);
    }
    void pan(float dx,float dy) {
        anchor=null;
        left = width<=viewW ? (viewW-width)/2 : Math.max(viewW-width,Math.min(0,left+dx));
        top = height<=viewH ? (viewH-height)/2 : Math.max(viewH-height,Math.min(0,top+dy));
    }
    Point position(float x,float y) {
        if (width<=0 || height<=0 || !Float.isFinite(x) || !Float.isFinite(y) ||
                x<left || y<top || x>left+width || y>top+height) return null;
        return new Point(Math.min(1,Math.max(0,(x-left)/width)),Math.min(1,Math.max(0,(y-top)/height)));
    }
}
