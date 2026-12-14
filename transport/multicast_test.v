module transport

import net
import time
import webrtc.netaddr

fn test_listen_multicast_binds_and_carries_datagrams() ! {
	// Port 0 keeps this off the mDNS port, so the test does not need the group
	// to deliver anything: what it checks is that the socket configured by
	// hand is the one the UdpConn drives.
	mut listener := listen_multicast(0)!
	defer {
		listener.close() or {}
	}
	bound := local_addr(listener)!
	assert bound.port > 0

	mut sender := net.listen_udp('127.0.0.1:0')!
	defer {
		sender.close() or {}
	}
	destination := socket_addr_to_net(netaddr.SocketAddr.new(netaddr.IpAddr.v4(127, 0, 0, 1), bound.port))!
	sender.write_to(destination, 'hello'.bytes())!

	listener.set_read_timeout(2 * time.second)
	mut buf := []u8{len: 16}
	n, _ := listener.read(mut buf)!
	assert buf[..n].bytestr() == 'hello'
}
