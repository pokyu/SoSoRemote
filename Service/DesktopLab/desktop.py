"""Non-networked X11 fixture. Only stdin and stdout cross the VM boundary."""
import io
import json
import os
from pathlib import Path
import struct
import subprocess
import sys
import threading
import time

from PIL import Image
from Xlib import display, X, XK
from Xlib.ext import xtest

W,H = 1040,650
home = Path(os.environ["HOME"])
home.mkdir(mode=0o700, exist_ok=True)
os.environ['XDG_RUNTIME_DIR'] = str(home)
os.environ['NO_AT_BRIDGE'] = '1'
doc = home / 'Remote-Test.txt'
doc.write_text('')
css=home/'.config/gtk-3.0/gtk.css'
css.parent.mkdir(parents=True,exist_ok=True)
css.write_text('textview text {font: 22px "DejaVu Sans Mono"; color: #16314a; background-color: #f6f9fc;}')


def start(*args):
    return subprocess.Popen(args,stdin=subprocess.DEVNULL,stdout=subprocess.DEVNULL)

Path("/tmp/.X11-unix").mkdir(mode=0o1777, exist_ok=True)
start("Xvfb",":91","-screen","0",f"{W}x{H}x24","-nolisten","tcp")
for _ in range(60):
    try:
        screen = display.Display()
        break
    except Exception:
        time.sleep(.1)
root = screen.screen().root
root.change_attributes(background_pixel=0x25476a)
root.clear_area()
screen.sync()
start("openbox","--sm-disable")
time.sleep(.6)
start("dbus-run-session","--","mousepad",str(doc))
time.sleep(1.7)
keys = dict(enumerate('asdfhgzxcv bqwer'))
keys.update({16:'y',17:'t',18:'1',19:'2',20:'3',21:'4',22:'6',23:'5',24:'equal',25:'9',
             26:'7',27:'minus',28:'8',29:'0',30:'bracketright',31:'o',32:'u',33:'bracketleft',
             34:'i',35:'p',36:'Return',37:'l',38:'j',39:'apostrophe',40:'k',41:'semicolon',
             42:'backslash',43:'comma',44:'slash',45:'n',46:'m',47:'period',48:'Tab',49:'space',
             50:'grave',51:'BackSpace',53:'Escape',117:'Delete',123:'Left',124:'Right',125:'Down',126:'Up'})
def inputs():
    bus = display.Display()
    held=set()
    pressed=False
    secondary=False
    observed=[]
    def key(symbol, down):
        code=bus.keysym_to_keycode(XK.string_to_keysym(symbol))
        if not code: return
        xtest.fake_input(bus, X.KeyPress if down else X.KeyRelease,code)
        if down: held.add(symbol)
        else: held.discard(symbol)
    for line in sys.stdin:
        msg=json.loads(line)
        kind=msg['kind']
        # The mobile UI fixture begins in view-only mode. Check the first
        # operating events without recording keystrokes or clipboard contents.
        if kind != 'release' and len(observed) < 2:
            intended=(kind in ('down','up') and msg['code']==0 and
                      abs(msg['x']-.5)<.006 and abs(msg['y']-.5)<.01)
            observed.append(kind if intended else 'other')
            (home/'first-inputs').write_text(' '.join(observed))
        if kind in ('down','up','move','drag'):
            xtest.fake_input(bus,X.MotionNotify,x=round(msg['x']*(W-1)),y=round(msg['y']*(H-1)))
            if kind in ('down','up'):
                xtest.fake_input(bus,X.ButtonPress if kind=='down' else X.ButtonRelease,1 if msg['code']==0 else 3)
                bus.sync()
                pos=bus.screen().root.query_pointer()
                if kind=='down':
                    pressed=bool(pos.mask & X.Button1Mask)
                    secondary=bool(pos.mask & X.Button3Mask)
                elif secondary and not (pos.mask & X.Button3Mask):
                    (home/'right-click').write_text(f'{pos.root_x} {pos.root_y}')
                    secondary=False
                elif pressed and not (pos.mask & X.Button1Mask):
                    (home/'click').write_text(f'{pos.root_x} {pos.root_y}')
                    pressed=False
        elif kind=='keyDown' and msg['code']==255 and msg.get('characters'):
            # Model the atomic Unicode event pair used by the Mac host for committed text.
            for ch in msg['characters']:
                if not (ch.isascii() and ch.isprintable()): continue
                symbol='space' if ch==' ' else ch
                key(symbol, True)
                key(symbol, False)
        elif kind in ('keyDown','keyUp') and msg['code'] in keys:
            for symbol,mask in [('Shift_L',0x20000),('Control_L',0x140000),('Alt_L',0x80000)]:
                if bool(msg['flags'] & mask) != (symbol in held): key(symbol,symbol not in held)
            key(keys[msg['code']],kind=='keyDown')
            if kind=='keyUp':
                for symbol in ['Shift_L','Control_L','Alt_L']:
                    if symbol in held: key(symbol,False)
        elif kind=='scroll':
            button=4 if msg['y']>0 else 5
            xtest.fake_input(bus,X.ButtonPress,button)
            xtest.fake_input(bus,X.ButtonRelease,button)
        elif kind=='release':
            for symbol in list(held): key(symbol,False)
            for button in (1,3): xtest.fake_input(bus,X.ButtonRelease,button)
        bus.sync()
    os._exit(0)

threading.Thread(target=inputs,daemon=True).start()
last=None
saved=None
while True:
    raw=root.get_image(0,0,W,H,X.ZPixmap,0xffffffff).data
    if saved is None and doc.is_file() and doc.stat().st_size < 128 and doc.read_bytes().strip()==b"remote ready 123":
        saved=time.monotonic()
    verified=saved is not None and .3 < time.monotonic()-saved < 30
    state=(raw,verified)
    if state!=last:
        image=Image.frombytes("RGB",(W,H),raw,"raw","BGRX")
        out=io.BytesIO()
        image.save(out,'JPEG',quality=90)
        data=out.getvalue()
        sys.stdout.buffer.write(struct.pack('>I',len(data) | (0x80000000 if verified else 0))+data)
        last=state
    time.sleep(.016)
