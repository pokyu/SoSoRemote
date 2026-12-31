package dev.pokyu.sosoremote;

/** Pixel-exact change detection. Padding to JPEG blocks avoids seams at crop edges. */
record FrameRegion(int x, int y, int width, int height) {
    static final int STILL = 1, PATCH = 2, CUMULATIVE = 3;

    FrameRegion union(FrameRegion other) {
        int left = Math.min(x,other.x), top = Math.min(y,other.y);
        int right = Math.max(x+width,other.x+other.width);
        int bottom = Math.max(y+height,other.y+other.height);
        return new FrameRegion(left,top,right-left,bottom-top);
    }
    static boolean matches(int type, long anchor, long previous) {
        return anchor > 0 && (type == CUMULATIVE ? anchor <= previous : anchor == previous);
    }

    static FrameRegion changes(int[] previous, int[] next, int width, int height) {
        if (width <= 0 || height <= 0 || width > 1600 || height > 1600 ||
                next.length != width*height || previous.length != next.length)
            throw new IllegalArgumentException("Dimensions");
        int left = width, top = height, right = -1, bottom = -1;
        for (int row=0;row<height;row++) {
            int offset = row*width;
            int start = 0, end = width-1;
            while (start < width && previous[offset+start] == next[offset+start]) start++;
            if (start == width) continue;
            while (end > start && previous[offset+end] == next[offset+end]) end--;
            left = Math.min(left,start);
            right = Math.max(right,end);
            top = Math.min(top,row);
            bottom = row;
        }
        if (right < 0) return null;
        left &= ~15;
        top &= ~15;
        right = Math.min(width,(right+16)&~15);
        bottom = Math.min(height,(bottom+16)&~15);
        return new FrameRegion(left,top,right-left,bottom-top);
    }
    boolean inside(int w,int h) {
        return x >= 0 && y >= 0 && width > 0 && height > 0 &&
                width <= w && height <= h && x <= w-width && y <= h-height;
    }
}
