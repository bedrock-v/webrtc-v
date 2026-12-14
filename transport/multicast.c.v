module transport

import net

// Multicast UDP, for protocols that listen on a shared group port. The mDNS
// responder is the first user: every responder on the machine has to bind the
// same port and join the same group.
//
// This lives in transport rather than in the protocol module because it is the
// one place that already knows the platform's socket representation.

$if macos {
	#include <sys/socket.h>
	#include <netinet/in.h>
	#include <arpa/inet.h>
	#include <unistd.h>
}

// mdns_group is the link-local multicast group of RFC 6762.
pub const mdns_group = '224.0.0.251'

// multicast_ttl is the TTL RFC 6762 section 11 requires: the group is
// link-local, and a TTL of 255 keeps middleboxes from treating the packet as
// off-net. A lower value silently limits a query to the sender's subnet.
const multicast_ttl = 255

// listen_multicast binds a UDP socket to port on every interface and joins the
// mDNS group.
pub fn listen_multicast(port u16) !&net.UdpConn {
	mut conn := open_multicast_socket(port)!
	conn.join_multicast_group(mdns_group, '') or {
		conn.close() or {}
		return error('transport: joining ${mdns_group}: ${err.msg()}')
	}
	conn.set_multicast_ttl(multicast_ttl) or {
		conn.close() or {}
		return error('transport: setting the multicast TTL: ${err.msg()}')
	}
	return conn
}

// open_multicast_socket binds the port.
//
// net.listen_udp sets SO_REUSEADDR before binding, which shares the port
// wherever the system responder does the same. Darwin's mDNSResponder also
// sets SO_REUSEPORT, and net does not expose it, so on macOS the socket is
// configured by hand and then duplicated over the descriptor of a UdpConn.
// After that, timeouts, group membership and every read and write are net's.
fn open_multicast_socket(port u16) !&net.UdpConn {
	$if macos {
		mut conn := net.listen_udp('0.0.0.0:0') or {
			return error('transport: creating the multicast socket: ${err.msg()}')
		}
		fd := bind_shared(port) or {
			conn.close() or {}
			return err
		}
		duplicate(fd, conn.sock.handle) or {
			close_raw(fd)
			conn.close() or {}
			return err
		}
		net.close(fd) or {}
		return conn
	} $else {
		return net.listen_udp('0.0.0.0:${port}')
	}
}

// bind_shared creates a UDP socket bound to port with the reuse options set
// before the bind. The order matters: an option set afterwards does not change
// whether the bind would have been allowed, and sharing the port with the
// system responder is exactly a bind-time decision.
fn bind_shared(port u16) !int {
	$if macos {
		fd := int(C.socket(i32(C.AF_INET), i32(C.SOCK_DGRAM), 0))
		if fd < 0 {
			return error('transport: creating a socket failed')
		}
		mut one := 1
		if C.setsockopt(fd, C.SOL_SOCKET, C.SO_REUSEADDR, voidptr(&one), sizeof(one)) != 0 {
			close_raw(fd)
			return error('transport: setting SO_REUSEADDR failed')
		}
		if C.setsockopt(fd, C.SOL_SOCKET, C.SO_REUSEPORT, voidptr(&one), sizeof(one)) != 0 {
			close_raw(fd)
			return error('transport: setting SO_REUSEPORT failed')
		}
		local := net.new_ip(port, [u8(0), 0, 0, 0])
		if C.bind(fd, voidptr(&local), local.len()) != 0 {
			close_raw(fd)
			return error('transport: binding port ${port} failed')
		}
		return fd
	} $else {
		return 0
	}
}

// duplicate makes to refer to the same socket as from, closing whatever to
// referred to before.
fn duplicate(from int, to int) ! {
	$if macos {
		if C.dup2(from, to) < 0 {
			return error('transport: duplicating the socket failed')
		}
	}
}

// close_raw closes a descriptor that no UdpConn owns.
fn close_raw(fd int) {
	$if macos {
		C.close(fd)
	}
}
