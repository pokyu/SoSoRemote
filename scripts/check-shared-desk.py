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
            sock.sendall(struct.pack('>BBHHHH',3,0,0,0,960,600))
            assert stream.read(16) == struct.pack('>HHHHHHI',0,1,0,0,960,600,0)
            return stream.read(960*600*4)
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
    for down in (1, 0):
        b.sendall(struct.pack('>BBHH',5,down,125,224))
    time.sleep(.15)
    checked = first()
    assert checked != english and checked == second()
    if len(sys.argv) > 2:
        from PIL import Image
        Image.frombytes('RGB',(960,600),checked,'raw','BGRX').save(sys.argv[2])
    print('Two RFB clients: English, Unicode, backspace, checkbox and equal frames passed')
