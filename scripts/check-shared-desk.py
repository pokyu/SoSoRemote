"""Run two loopback viewers against a disposable shared desk executable."""
import socket, struct, subprocess, sys, time
from contextlib import ExitStack

with ExitStack() as stack:
    process = stack.enter_context(subprocess.Popen([sys.argv[1]], stdout=subprocess.PIPE))
    stack.callback(process.terminate)
    port = int(process.stdout.readline())

    def client():
        sock = stack.enter_context(socket.create_connection(('127.0.0.1', port), timeout=4))
        stream = stack.enter_context(sock.makefile('rb'))
        assert stream.read(12) == b'RFB 003.008\n'
        sock.sendall(b'RFB 003.008\n')
        assert stream.read(2) == bytes([1, 1])
        sock.sendall(bytes([1]))
        assert stream.read(4) == bytes(4)
        sock.sendall(bytes([1]))
        header = stream.read(24)
        stream.read(int.from_bytes(header[-4:], 'big'))
        def frame():
            sock.sendall(struct.pack('>BBHHHH',3,0,0,0,640,960))
            assert stream.read(16) == struct.pack('>HHHHHHI',0,1,0,0,640,960,0)
            return stream.read(640*960*4)
        return sock, frame

    a, first = client()
    b, second = client()
    initial = first()
    assert initial == second()

    def edit(sock, code):
        for down in (1, 0):
            sock.sendall(struct.pack('>BBHI',4,down,0,code))
        time.sleep(.15)
        picture = first()
        assert picture == second()
        return picture

    english = edit(a, ord('A'))
    assert english != initial
    assert edit(b, 0x01000000 | ord('中')) != english
    assert edit(a, 0xff08) == english
    def click(sock, x, y):
        for down in (1, 0):
            sock.sendall(struct.pack('>BBHH',5,down,x,y))
        time.sleep(.15)
        picture = first()
        assert picture == second()
        return picture

    # Construct the same line through two independent edit sequences. The
    # framebuffer includes the caret, so matching requires identical placement.
    chinese = lambda c: 0x01000000 | ord(c)
    edit(a, chinese('中'))
    expected = edit(b, chinese('文'))
    edit(a, 0xff51)  # Left
    edit(b, 0xff08)  # Delete 中
    edit(a, chinese('中'))
    assert edit(b, 0xff53) == expected  # Right
    click(b, 137, 265)
    edit(a, 0xffff)  # Forward delete A at start
    edit(b, ord('A'))
    assert edit(a, 0xff57) == expected  # End
    click(a, 187, 265)  # After A中
    assert edit(b, 0xffff) != expected
    assert edit(a, chinese('文')) == expected
    edit(b, 0xff08)
    assert edit(a, 0xff08) == english
    for down in (1, 0):
        b.sendall(struct.pack('>BBHH',5,down,85,265))
    time.sleep(.15)
    checked = first()
    assert checked != english and checked == second()
    if len(sys.argv) > 2:
        from PIL import Image
        Image.frombytes('RGB',(640,960),checked,'raw','BGRX').save(sys.argv[2])
    print('Two RFB clients: English, Unicode, caret, insertion, deletion, checkbox and equal frames passed')
