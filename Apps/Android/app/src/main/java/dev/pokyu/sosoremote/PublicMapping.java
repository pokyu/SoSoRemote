package dev.pokyu.sosoremote;

import java.io.IOException;
import java.net.DatagramPacket;
import java.net.DatagramSocket;
import java.net.Inet4Address;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.SocketTimeoutException;
import java.nio.ByteBuffer;
import java.security.SecureRandom;
import java.util.Arrays;

/** IPv4 server-reflexive address only. No LAN candidates or port forwarding. */
record PublicMapping(int ip,int port) {
    boolean valid() {
        int a = ip >>> 24, b = (ip >>> 16)&255, c = (ip >>> 8)&255;
        return port >= 1024 && port <= 65535 && a > 0 && a < 224 && a != 10 && a != 127 &&
                !(a == 100 && b >= 64 && b <= 127) && !(a == 169 && b == 254) &&
                !(a == 172 && b >= 16 && b <= 31) && !(a == 192 && (b == 168 || b == 0 || (b == 88 && c == 99))) &&
                !(a == 198 && (b == 18 || b == 19 || (b == 51 && c == 100))) && !(a == 203 && b == 0 && c == 113);
    }
    byte[] bytes() { return ByteBuffer.allocate(6).putInt(ip).putShort((short)port).array(); }
    static PublicMapping read(byte[] data) {
        if (data.length != 6) return null;
        ByteBuffer input = ByteBuffer.wrap(data);
        PublicMapping endpoint = new PublicMapping(input.getInt(),input.getShort()&65535);
        return endpoint.valid() ? endpoint : null;
    }
    InetSocketAddress address() throws IOException {
        if (!valid()) throw new IOException("No public path");
        return new InetSocketAddress(InetAddress.getByAddress(Arrays.copyOf(bytes(),4)),port);
    }

    private static final int MAGIC = 0x2112a442;
    static PublicMapping discover(DatagramSocket socket) throws IOException {
        for (InetAddress server : InetAddress.getAllByName("stun.cloudflare.com")) {
            if (!(server instanceof Inet4Address)) continue;
            byte[] tx = new byte[12];
            new SecureRandom().nextBytes(tx);
            byte[] request = ByteBuffer.allocate(20).putInt(0x00010000).putInt(MAGIC).put(tx).array();
            socket.setSoTimeout(680);
            for (int n=0;n<3;n++) {
                socket.send(new DatagramPacket(request,request.length,server,3478));
                DatagramPacket reply = new DatagramPacket(new byte[1500],1500);
                try { socket.receive(reply); } catch (SocketTimeoutException e) { continue; }
                if (!reply.getAddress().equals(server) || reply.getPort() != 3478) continue;
                PublicMapping endpoint = response(tx,reply.getData(),reply.getLength());
                if (endpoint != null) return endpoint;
            }
            break;
        }
        return null;
    }
    static PublicMapping response(byte[] tx,byte[] data,int length) {
        if (length < 20 || data.length < length || tx.length != 12) return null;
        ByteBuffer packet = ByteBuffer.wrap(data,0,length);
        if (packet.getShort() != 0x0101 || (packet.getShort() & 65535) != length-20 ||
                packet.getInt() != MAGIC || !Arrays.equals(Arrays.copyOfRange(data,8,20),tx)) return null;
        for (int pos=20;pos+4 <= length;) {
            int attribute = packet.getInt(pos);
            if (attribute == 0x00200008 && pos+12 <= length && packet.get(pos+5) == 1) {
                int ip = packet.getInt(pos+8)^MAGIC;
                int port = (packet.getShort(pos+6)&65535)^0x2112;
                PublicMapping candidate = new PublicMapping(ip,port);
                return candidate.valid() ? candidate : null;
            }
            pos += 4 + (((attribute & 65535)+3)&~3);
        }
        return null;
    }
}
