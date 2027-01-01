package dev.pokyu.sosoremote;

import org.junit.Test;
import static org.junit.Assert.*;

public final class DesktopViewportTest {
    @Test public void fitRejectsBarsAndZoomKeepsTheFocalPoint() {
        var view = new DesktopViewport();
        assertNull(view.position(0,0));
        view.layout(400,800,1600,900);
        assertNull(view.position(50,125));
        assertEquals(.25,view.position(100,400).x(),.0001);
        assertEquals(.5,view.position(100,400).y(),.0001);
        view.magnify(2,100,400);
        assertEquals(.25,view.position(100,400).x(),.0001);
        assertEquals(.5,view.position(100,400).y(),.0001);
        view.pan(10000,-10000);
        assertEquals(0,view.position(0,400).x(),.0001);
        assertNull(view.position(0,0));
        view.layout(800,400,1600,900);
        assertEquals(1,view.zoom,.0001);
        assertNull(view.position(20,200));
        assertEquals(.5,view.position(400,200).x(),.0001);
    }
    @Test public void resizingForKeyboardOrChangingRemotePixelSizeDoesNotOffsetTaps() {
        var view = new DesktopViewport();
        view.layout(1080,1500,1280,720);
        view.magnify(9,540,750);
        assertEquals(4,view.zoom,.0001);
        view.layout(1080,800,1280,720);
        assertEquals(.5,view.position(540,400).y(),.0001);
        view.layout(1080,800,900,1600);
        assertNull(view.position(20,550));
        view.layout(0,0,900,1600);
        assertNull(view.position(0,0));
    }
}
