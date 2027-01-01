package dev.pokyu.sosoremote;

import org.junit.Test;

import java.security.GeneralSecurityException;
import java.util.UUID;

import static org.junit.Assert.*;

public final class SessionTest {
    @Test public void onlyAnInvitationMayNameAMacAsItsViewer() throws Exception {
        UUID id = UUID.randomUUID();
        var source = new org.json.JSONObject().put("id",id.toString()).put("name","Studio").put("platform","mac");
        assertThrows(org.json.JSONException.class,() -> SoSoRemote.Peer.read(source));
        SoSoRemote.Peer mac = SoSoRemote.Peer.read(source,true);
        assertEquals(id,mac.id());
        assertEquals("Mac",mac.label());
        assertFalse(mac.android());
        for (String kind : java.util.List.of("android","iPhone","iPad")) {
            source.put("platform",kind);
            assertEquals(kind,SoSoRemote.Peer.read(source).platform());
            assertEquals(kind,SoSoRemote.Peer.read(source,true).platform());
        }
        source.put("platform","other");
        assertThrows(org.json.JSONException.class,() -> SoSoRemote.Peer.read(source,true));
    }
    private static TouchPolicy.Touch drag(int rev, long frame) {
        return new TouchPolicy.Touch(0.25f,0.31f,0.9f,0.46f,230,rev,frame);
    }
    @Test public void androidMayTemporarilyRemoveTheForegroundWindowDuringRotation() {
        var window = new TouchPolicy.WindowTarget();
        window.focused(80, "com.android.deskclock", true);
        assertEquals(80, window.current(1000, -1));
        window.removed(80, 1020);
        assertEquals(-1, window.current(1025, 1000));
        window.added(69, 1030);
        assertEquals(-1, window.current(1030, 1000));
        window.added(80, 1040);
        assertEquals(-1, window.current(1040, -1)); // no rotation yet
        assertEquals(80, window.current(1080, 1050));
        assertEquals(80, window.current(8100, 1050));
        window.removed(80, 8100);
        window.focused(69, "com.android.systemui", true);
        window.added(80, 8200);
        assertEquals(-1, window.current(8201, 8100)); // sensitive intervening state
        window.focused(80, "com.android.deskclock", true);
        window.removed(80, 9000);
        window.added(80, 11800);
        assertEquals(-1, window.current(11810, 11800)); // late reuse
        window.focused(80, "com.android.deskclock", true);
        window.removed(80, 12000);
        window.added(80, 12005);
        assertEquals(-1, window.current(12006, 7400)); // unrelated rotation
        window.clear();
        assertEquals(-1, window.current(12006, 12000));
        window.focused(80, "com.android.deskclock", true);
        window.removed(80, 14450);
        window.added(80, 15900);
        assertEquals(-1, window.current(15901, 13000)); // time limits cannot accumulate
    }

    @Test public void aSecondaryWindowCannotReplaceTheForegroundTargetOrGrantControl() {
        var window = new TouchPolicy.WindowTarget();
        String clock = "com.android.deskclock";
        window.focused(254, "com.android.settings", true);
        window.focused(269, clock, true);
        window.focused(270, clock, false);
        assertEquals(269, window.current(4000, 0));
        window.removed(270, 4005);
        assertEquals(269, window.current(4010, 0));
        window.focused(271, clock, true);
        assertEquals(271, window.current(4100, 0));
        window.focused(272, "com.android.permissioncontroller", false);
        assertEquals(-1, window.current(4110, 0));
        window.focused(273, clock, false);
        assertEquals(-1, window.current(4120, 0));
        window.focused(274, clock, true);
        window.focused(-1, clock, false);
        assertEquals(-1, window.current(4300, 0));
        window.focused(275, clock, true);
        window.focused(276, null, false);
        assertEquals(-1, window.current(4400, 0));
        window.focused(277, clock, true);
        window.removed(277, 4500);
        window.focused(278, clock, false);
        window.added(277, 4510);
        assertEquals(-1, window.current(4600, 4490));
    }

    @Test public void rotationRecoversOnlyWhenTheSameWindowIsSafeAgain() {
        int start = TouchPolicy.windowRevision(0, true, true);
        TouchPolicy gate = new TouchPolicy();
        gate.reset(start);
        gate.delivered(1, start, 900);
        // A transient overlay can be present during the last rotation callback.
        int blocked = TouchPolicy.windowRevision(start, false, true);
        assertFalse(TouchPolicy.acceptsInput(blocked));
        gate.reset(blocked);
        assertFalse(gate.allowed(drag(start, 1), 955));
        assertEquals(blocked, TouchPolicy.windowRevision(blocked, false, false));
        int recovered = TouchPolicy.windowRevision(blocked, true, false);
        assertTrue(TouchPolicy.acceptsInput(recovered));
        assertNotEquals(start, recovered);
        gate.reset(recovered);
        assertFalse(gate.allowed(drag(start, 1), 1020));
        assertFalse(gate.allowed(drag(recovered, 1), 1020));
        gate.delivered(2, recovered, 1040);
        assertTrue(gate.allowed(drag(recovered, 2), 1100));
        assertEquals(recovered, TouchPolicy.windowRevision(recovered, true, false));
        assertFalse(TouchPolicy.acceptsInput(TouchPolicy.windowRevision(recovered, false, false)));
        assertNotEquals(recovered, TouchPolicy.windowRevision(recovered, true, true));
        assertEquals(1, TouchPolicy.windowRevision(TouchPolicy.VIEW_ONLY - 1, true, true));
    }
    @Test public void bitrateMayChangeDuringASwipeButTheInputAreaMayNot() {
        int revision = 9;
        // The two bitmaps fit into exactly the same part of the viewer.
        assertTrue(TouchPolicy.sameInputArea(revision,260,520,revision,320,640));
        assertTrue(TouchPolicy.sameInputArea(revision,1280,640,revision,640,320));
        assertTrue(TouchPolicy.sameInputArea(revision,296,640,revision,240,520));
        assertTrue(TouchPolicy.sameInputArea(revision,640,296,revision,520,240));
        assertFalse(TouchPolicy.sameInputArea(revision,260,520,revision,322,640));
        assertFalse(TouchPolicy.sameInputArea(revision,260,520,revision,520,260));
        assertFalse(TouchPolicy.sameInputArea(revision,260,520,revision+1,260,520));
        assertFalse(TouchPolicy.sameInputArea(revision,0,520,revision,0,640));
        int blocked = revision | TouchPolicy.VIEW_ONLY;
        assertFalse(TouchPolicy.sameInputArea(blocked,260,520,blocked,260,520));
    }

    @Test public void aDecodedPictureIsNotYetThePictureUnderTheFinger() {
        var a = new TouchPolicy.Picture(11,23,260,520,900);
        var b = new TouchPolicy.Picture(12,24,260,520,990);
        assertFalse(a.usable(b,1000)); // B arrived, but only A has been painted.
        assertTrue(b.usable(b,1000));
        var next = new TouchPolicy.Picture(12,25,320,640,1000);
        assertTrue(b.usable(next,1010)); // same window, scaled bitmap awaiting paint
        assertEquals(24,new TouchPolicy.Press(b,0.1f,0.2f).finish(0.1f,0.2f,65).frame());
        assertFalse(b.usable(null,1010));
        assertFalse(next.usable(b,1010));
        assertFalse(next.usable(new TouchPolicy.Picture(12,26,640,320,1001),1010));
        assertFalse(next.usable(new TouchPolicy.Picture(12 | TouchPolicy.VIEW_ONLY,27,320,640,1001),1010));
    }

    @Test public void frameAtTheStartOfASwipeCannotBorrowTimeFromANewerImage() {
        var painted = new TouchPolicy.Picture(5,72,320,640,1000);
        var newer = new TouchPolicy.Picture(5,73,260,520,2000);
        var press = new TouchPolicy.Press(painted,0.2f,0.3f);
        assertTrue(painted.usable(newer,2750));
        assertFalse(painted.usable(newer,2800));
        assertFalse(painted.usable(painted,999));
        assertFalse(painted.usable(new TouchPolicy.Picture(6,74,260,520,1300),1400));
        TouchPolicy.Touch swipe = press.finish(0.7f,0.8f,210);
        assertEquals(72,swipe.frame());
        assertEquals(5,swipe.revision());
        assertEquals(0.2f,swipe.x(),0);
        TouchPolicy gate = new TouchPolicy();
        gate.reset(5);
        gate.delivered(72,5,900);
        gate.delivered(73,5,2600);
        assertFalse(gate.allowed(swipe,3401));
        assertTrue(gate.allowed(drag(5,73),3401));
    }

    @Test public void touchNeedsVisibleRecentFrameOfCurrentWindow() throws Exception {
        TouchPolicy gate = new TouchPolicy();
        gate.reset(1);
        assertFalse(gate.allowed(drag(1,2),1000));
        gate.delivered(2,1,950);
        assertFalse(gate.allowed(drag(1,2),900));
        assertFalse(gate.allowed(drag(2,2),1000));
        assertFalse(gate.allowed(drag(1,3),1000));
        assertTrue(gate.allowed(TouchPolicy.Touch.decode(drag(1,2).encode()),1000));
        assertFalse(gate.allowed(drag(1,2),1010));
        assertFalse(gate.allowed(drag(1,2),950+TouchPolicy.MAX_AGE_MS+1));
        gate.reset(2);
        gate.delivered(3,1,4000);
        assertFalse(gate.allowed(drag(1,2),4001));
        assertFalse(gate.allowed(drag(1,3),4001));
        gate.delivered(4,2,4000);
        assertTrue(gate.allowed(drag(2,4),4010));
        gate.reset(0);
        assertFalse(gate.allowed(drag(2,4),4100));
    }
    @Test public void queuedCapturesMustLeaveTimeForAnInteractiveRoundTrip() {
        assertFalse(CaptureAge.recent(-1,40));
        assertFalse(CaptureAge.recent(101,100));
        assertTrue(CaptureAge.recent(100,100));
        assertTrue(CaptureAge.recent(100,350));
        assertFalse(CaptureAge.recent(100,351));
        assertFalse(CaptureAge.recent(100,901));
    }
    @Test public void missingFirstImageRetriesOnlyOnTheBoundWindow() {
        CaptureAge time = new CaptureAge();
        assertFalse(time.needsRefresh(3,false,0,900));
        time.bind(3,1000);
        assertFalse(time.needsRefresh(3,false,0,1499));
        assertTrue(time.needsRefresh(3,false,0,1500));
        assertTrue(time.request(3,1500));
        assertFalse(time.needsRefresh(3,false,0,1750));
        assertTrue(time.needsRefresh(3,false,0,2000));
        time.observe(3,2001);
        assertFalse(time.needsRefresh(3,true,1910,2020));
        int view = TouchPolicy.VIEW_ONLY | 4;
        time.bind(view,2200);
        assertEquals(-1,time.captured(3));
        assertFalse(time.request(3,2600));
        assertFalse(time.needsRefresh(3,false,0,2700));
        assertTrue(time.needsRefresh(view,false,0,2700));
        assertFalse(time.needsRefresh(view,true,0,2700));
        time.observe(3,2750);
        assertEquals(-1,time.captured(3));
        assertEquals(-1,time.captured(view));
    }
    @Test public void idleHeartbeatDoesNotRefreshCaptureOrGrantWindowAccess() {
        TouchPolicy gate = new TouchPolicy();
        CaptureAge time = new CaptureAge();
        gate.reset(1);
        assertFalse(time.canConfirm(1,0,0));
        time.bind(1,10);
        time.observe(1,100);
        assertFalse(time.canConfirm(1,0,90));
        assertTrue(time.canConfirm(1,0,350));
        assertFalse(time.canConfirm(1,0,351));
        assertFalse(time.canConfirm(1,100,140));
        assertFalse(time.canConfirm(2,0,140));
        gate.delivered(15,1,time.captured(1));
        assertFalse(gate.allowed(drag(1,15),2700));
        time.observe(1,2750);
        gate.delivered(16,1,time.captured(1));
        assertTrue(gate.allowed(drag(1,16),2760));
        gate.reset(2);
        gate.delivered(17,2,time.captured(2));
        assertFalse(gate.allowed(drag(2,17),2770));
        int restricted = TouchPolicy.VIEW_ONLY | 3;
        gate.reset(restricted);
        gate.delivered(18,restricted,2800);
        assertFalse(gate.allowed(drag(restricted,18),2810));
        assertFalse(gate.allowed(drag(3,18),2811));
    }
    @Test public void legacyDisplayKeepsSideNavigationOutsideTheGestureArea() {
        // API 29 three-button navigation moves to either edge when rotated.
        int width = 1440;
        int side = TouchPolicy.legacySideInset(width,720,1344,96);
        assertEquals(96,side);
        assertEquals(1344,width-side);
        assertEquals(96,TouchPolicy.legacySideInset(width,720,width,96));
        assertEquals(120,TouchPolicy.legacySideInset(width,720,1320,96));
        assertEquals(0,TouchPolicy.legacySideInset(720,width,720,96));
        assertEquals(48,TouchPolicy.legacySideInset(720,width,672,96));
        // Geometry from the previous rotation must leave the rectangle empty.
        assertTrue(TouchPolicy.legacySideInset(720,width,1344,96) >= 360);
        assertTrue(TouchPolicy.legacySideInset(width,720,0,96) >= 720);
    }
    @Test public void refuseUnsafeGesturesAndPermissionScreens() {
        for (float invalid : new float[]{Float.NaN,-0.01f,1.05f,Float.POSITIVE_INFINITY}) {
            assertFalse(new TouchPolicy.Touch(invalid,0,0,0,60,1,1).valid());
            assertFalse(new TouchPolicy.Touch(0,0,0,invalid,60,1,1).valid());
        }
        assertFalse(new TouchPolicy.Touch(0,0,1,1,5000,1,1).valid());
        assertFalse(new TouchPolicy.Touch(0,0,1,1,-1,1,1).valid());
        assertTrue(TouchPolicy.sensitive("com.android.systemui"));
        assertTrue(TouchPolicy.sensitive("com.android.settings"));
        assertTrue(TouchPolicy.sensitive("com.google.android.permissioncontroller"));
        assertTrue(TouchPolicy.sensitive(null));
        assertFalse(TouchPolicy.sensitive("com.android.deskclock"));
    }
    @Test public void capBacklogAndRecoverFromStalledViewer() {
        FramePacer sender = new FramePacer();
        assertTrue(sender.available(0));
        sender.sent(1,0,true,700,null);
        assertFalse(sender.available(40));
        assertFalse(sender.available(2000));
        assertEquals(-1,sender.acknowledged(10,2001));
        assertEquals(0,sender.base());
        assertFalse(sender.available(2100));
        assertEquals(2140,sender.acknowledged(1,2140));
        assertEquals(1,sender.base());
        assertTrue(sender.dimension() < 760);
        assertTrue(sender.available(2200));
        sender.sent(2,2200,false,73,null);
        assertTrue(sender.available(2250));
        assertEquals(-1,sender.acknowledged(2,3000));
        assertEquals(1,sender.base());
        sender.sent(3,3500,true,1500,null);
        assertFalse(sender.available(5600));
        assertTrue(sender.available(10001));
        assertEquals(0,sender.base());
        assertEquals(-1,sender.acknowledged(3,10003));
    }
    @Test public void congestedControlRelayLeavesRoomForANewCapture() {
        FramePacer sender = new FramePacer();
        sender.enableRegions();
        FrameRegion update = new FrameRegion(8,8,48,48);
        sender.sent(1,0,true,5500,null);
        sender.acknowledged(1,800);
        sender.sent(2,800,true,2000,update);
        sender.acknowledged(2,1600);
        sender.sent(3,1600,true,3300,update);
        sender.sent(4,1840,true,3800,update);
        assertTrue(sender.available(2080,false)); // view-only keeps the existing motion budget
        assertFalse(sender.available(2080,true));
        // A late ACK reduces the window to one. Permit just one small
        // in-flight update to be followed by a fresh picture.
        sender.acknowledged(3,3000);
        assertFalse(sender.available(3000,false));
        assertTrue(sender.available(3000,true));
        sender.sent(5,3000,true,2200,update);
        assertFalse(sender.available(3340,true));
        sender.acknowledged(4,3460);
        assertFalse(sender.available(3619,true));
        assertTrue(sender.available(3620,true));
        assertFalse(sender.available(4350,true));
        sender.path(true);
        assertFalse(sender.available(3630,true));
    }

    @Test public void aNewOrOverloadedChannelCannotBorrowAnExtraFrame() {
        FramePacer sender = new FramePacer();
        sender.enableRegions();
        sender.sent(1,0,true,7500,null);
        assertFalse(sender.available(700,true)); // no round trip or confirmed base yet
        sender.acknowledged(1,1500);
        sender.sent(2,1500,true,13000,null);
        assertFalse(sender.available(2400,true));
        sender.invalidate();
        sender.sent(3,2700,true,800,null);
        assertFalse(sender.available(3400,true)); // prior window's ACK cannot qualify this one
    }

    @Test public void relayAllowsMotionButOnlyUsesTheLatestConfirmedPixelsForPatches() {
        FramePacer sender = new FramePacer();
        sender.sent(1,0,true,5500,null);
        assertFalse(sender.available(350));
        assertEquals(720,sender.acknowledged(1,720));
        assertEquals(1,sender.base());
        sender.sent(2,720,true,3000,null);
        assertEquals(0,sender.base());
        assertFalse(sender.available(820));
        assertTrue(sender.available(951));
        sender.sent(3,951,true,4100,null);
        assertFalse(sender.available(1250));
        assertEquals(0,sender.base());
        assertEquals(686,sender.acknowledged(3,1637));
        assertEquals(-1,sender.acknowledged(2,1710));
        assertEquals(3,sender.base());
        sender.sent(4,1710,true,98*1024,null);
        assertFalse(sender.available(2010));
        assertEquals(710,sender.acknowledged(4,2420));
        sender.sent(5,2420,true,3100,null);
        sender.sent(6,2670,true,3100,null);
        assertEquals(700,sender.acknowledged(5,3120));
        assertEquals(0,sender.base());
        sender.path(true);
        assertFalse(sender.available(3220));
        assertEquals(601,sender.acknowledged(6,3271));
        assertTrue(sender.available(3290));
        assertEquals(6,sender.base());
        sender.sent(7,3290,true,4500,null);
        assertFalse(sender.available(4330));
        assertTrue(sender.available(10000));
        assertEquals(0,sender.base());
    }
    @Test public void cumulativePatchesRepairAllSkippedFramesIncludingRevertedPixels() {
        int width = 128, height = 160;
        java.util.Random random = new java.util.Random(7);
        for (int mask=0;mask<32;mask++) {
            FramePacer sender = new FramePacer();
            sender.sent(1,0,true,1000,null);
            sender.acknowledged(1,10);
            int[] source = new int[width*height], viewer = source.clone();
            long reference = 1;
            for (int step=0; step<6; step++) {
                int[] latest = source.clone();
                int index = step < 2 ? 10 : random.nextInt(latest.length);
                latest[index] = step==1 ? 0 : step+1;
                FrameRegion damage = FrameRegion.changes(source,latest,width,height);
                if (step == 1) {
                    assertNull(sender.covering(damage)); // No capability, use a full image.
                    sender.enableRegions();
                }
                FrameRegion patch = sender.covering(damage);
                assertTrue(patch.inside(width,height));
                if (step==5 || ((1<<step)&mask)!=0) {
                    assertTrue(FrameRegion.matches(FrameRegion.CUMULATIVE,sender.anchor(),reference));
                    for (int y = patch.y(); y<patch.y()+patch.height(); y++)
                        System.arraycopy(latest,y*width+patch.x(),viewer,y*width+patch.x(),patch.width());
                    assertArrayEquals(latest,viewer);
                    reference = 2+step;
                }
                sender.sent(step+2,20+step,true,100,damage);
                source = latest;
            }
            sender.acknowledged(7,450);
            FrameRegion next = new FrameRegion(40,40,5,5);
            assertEquals(next,sender.covering(next));
            sender.sent(8,460,true,1100,null); // Rotation or new window.
            assertNull(sender.covering(next));
            sender.acknowledged(8,900);
            assertEquals(next,sender.covering(next));
        }
        assertFalse(FrameRegion.matches(FrameRegion.PATCH,3,4));
        assertFalse(FrameRegion.matches(FrameRegion.CUMULATIVE,5,4));
        assertFalse(FrameRegion.matches(FrameRegion.CUMULATIVE,0,4));
    }
    @Test public void stationaryInputWaitsForACaptureWithReturnTimeToSpare() {
        CaptureAge time = new CaptureAge();
        TouchPolicy policy = new TouchPolicy();
        policy.reset(6);
        time.bind(6,0);
        time.observe(6,10);
        assertFalse(time.needsRefresh(6,true,12,531));
        assertTrue(time.needsRefresh(6,true,12,532));
        assertFalse(time.canConfirm(6,12,540));
        time.observe(6,552);
        assertTrue(time.canConfirm(6,12,565));
        assertFalse(time.needsRefresh(6,true,12,565));
        policy.delivered(9,6,time.captured(6));
        assertFalse(time.canConfirm(6,565,590));
        assertTrue(policy.allowed(drag(6,9),565 + 850 + 1100));
        assertFalse(policy.allowed(drag(6,9),552 + TouchPolicy.MAX_AGE_MS + 1));
    }

    @Test public void newWindowAndNewPathCannotReuseOldImageOrDelayedAck() {
        FramePacer sender = new FramePacer();
        sender.enableRegions();
        sender.sent(1,0,true,7000,null);
        sender.acknowledged(1,700);
        FrameRegion patch = new FrameRegion(16,16,16,16);
        sender.sent(2,750,true,900,patch);
        sender.invalidate();
        assertTrue(sender.available(754));
        assertEquals(-1,sender.acknowledged(2,1400));
        assertEquals(0,sender.anchor());
        assertNull(sender.covering(patch));
    }
    @Test public void compareUnalignedScreenEdgesAndPreventInvalidCrop() {
        int w=243,h=413;
        int[] original = new int[w*h], state = new int[w*h];
        assertNull(FrameRegion.changes(original,state,w,h));
        state[w*h-1] = 10;
        FrameRegion area = FrameRegion.changes(original,state,w,h);
        assertEquals(new FrameRegion(240,400,3,13),area);
        state[98*w+37] = 12;
        assertEquals(new FrameRegion(32,96,211,317),FrameRegion.changes(original,state,w,h));
        assertTrue(area.inside(w,h));
        assertFalse(area.inside(w-1,h));
        assertFalse(new FrameRegion(Integer.MAX_VALUE,0,8,8).inside(w,h));
        assertFalse(new FrameRegion(0,0,0,5).inside(w,h));
    }
    @Test public void invitationsBindRolesAndMode() throws Exception {
        AssistCipher.Offer viewer = new AssistCipher.Offer(), host = new AssistCipher.Offer();
        UUID id = UUID.randomUUID(), a = UUID.randomUUID(), b = UUID.randomUUID();
        AssistCipher source = new AssistCipher(host,viewer.publicKey(),id,a,b,"control",true);
        AssistCipher target = new AssistCipher(viewer,host.publicKey(),id,a,b,"control",false);
        byte[] plain = {1,2,3};
        byte[] first = source.seal(plain);
        assertThrows(GeneralSecurityException.class,()->source.open(first));
        assertThrows(GeneralSecurityException.class,()->new AssistCipher(viewer,host.publicKey(),id,b,a,"control",false).open(first));
        AssistCipher guest = new AssistCipher(viewer,host.publicKey(),id,a,b,"view",false);
        assertThrows(GeneralSecurityException.class,()->guest.open(first));
        assertThrows(GeneralSecurityException.class,()->guest.seal(plain));
        assertArrayEquals(plain,target.open(first));
        assertThrows(GeneralSecurityException.class,()->target.open(first));
        assertThrows(GeneralSecurityException.class,()->target.seal(new byte[2048]));
        assertArrayEquals(plain,source.open(target.seal(plain)));
    }

    @Test public void rejectLanAndInvalidDiscoveryReplies() {
        byte[] tx = new byte[12];
        byte[] packet = java.nio.ByteBuffer.allocate(32).putInt(0x0101000c).putInt(0x2112a442)
                .put(tx).putInt(0x00200008).putInt(0x00010bb8 ^ 0x2112).putInt(0x08080808 ^ 0x2112a442).array();
        assertEquals(new PublicMapping(0x08080808,3000),PublicMapping.response(tx,packet,32));
        assertNull(PublicMapping.response(tx,packet,31));
        packet[8] = 1;
        assertNull(PublicMapping.response(tx,packet,32));
        for (int ip : new int[]{0,0x7f000001,0xa9fe0102,0xc0a80001,0x0a000005,0xac100101,
                0x64400102,0xcb007113,0xe0000011,0xffffffff})
            assertNull(PublicMapping.read(new PublicMapping(ip,3000).bytes()));
        assertFalse(new PublicMapping(0x08080808,443).valid());
    }

    @Test public void reassembleSignedFragmentsOnceAndBindDirection() throws Exception {
        AssistCipher.Offer viewer = new AssistCipher.Offer(), host = new AssistCipher.Offer();
        UUID id = UUID.randomUUID(), a = UUID.randomUUID(), b = UUID.randomUUID();
        AssistCipher source = new AssistCipher(host,viewer.publicKey(),id,a,b,"view",true);
        AssistCipher target = new AssistCipher(viewer,host.publicKey(),id,a,b,"view",false);
        byte[] candidate = new PublicMapping(0x08080808,3000).bytes();
        String sealed = source.datagrams.sealHint(candidate);
        assertEquals(48,sealed.length());
        assertArrayEquals(candidate,target.datagrams.openHint(sealed));
        assertThrows(GeneralSecurityException.class,()->source.datagrams.openHint(sealed));
        DatagramRecords receiver = new DatagramRecords(AssistCipher.FRAME_LIMIT);
        byte[] frame = source.seal(new byte[2300]);
        for (int i : new int[]{2,0,2,1,0}) {
            byte[] datagram = source.datagrams.sign(DatagramRecords.chunk(frame,1,i));
            assertTrue(target.datagrams.verified(datagram,datagram.length));
            assertFalse(source.datagrams.verified(datagram,datagram.length));
            byte[] result = receiver.add(datagram,datagram.length);
            if (i == 1) assertArrayEquals(frame,result);
            else assertNull(result);
            datagram[15] ^= 1;
            assertFalse(target.datagrams.verified(datagram,datagram.length));
        }
        byte[] oversized = source.datagrams.sign(DatagramRecords.chunk(frame,2,0));
        assertNull(new DatagramRecords(2048).add(oversized,oversized.length));
    }
}
