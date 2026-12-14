module ice

import net
import time
import webrtc.mdns
import webrtc.netaddr
import webrtc.transport

// query_for builds a one-question multicast DNS query by hand: the mdns
// module's encoder is private to it, and what this test checks is ICE's side
// of the wiring.
fn query_for(name string, family netaddr.Family) []u8 {
	mut query := [u8(0), 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0]
	for label in name.trim_right('.').split('.') {
		query << u8(label.len)
		query << label.bytes()
	}
	query << u8(0)
	qtype := if family == .ipv6 { u16(28) } else { u16(1) }
	query << u8(qtype >> 8)
	query << u8(qtype)
	// Class IN with the unicast-response bit, so the answer comes back to the
	// ephemeral port this test reads from.
	query << u8(0x80)
	query << u8(1)
	return query
}

fn test_mdns_host_candidates_are_named_and_answered() ! {
	// An ephemeral port, so the test neither needs the multicast group nor
	// fights the system responder for port 5353.
	mut responder := mdns.Responder.new(port: 0)!
	responder.start()
	defer {
		responder.close()
	}

	mut agent := Agent.new(
		mdns_host_candidates: true
		mdns_responder:       responder
	)!
	defer {
		agent.close()
	}
	agent.gather()!

	mut named := ?Candidate(none)
	for candidate in agent.local_candidates() {
		if candidate.hostname != '' {
			named = candidate
			break
		}
	}
	candidate := named or { return error('no host candidate carries an mDNS name') }
	assert candidate.hostname.ends_with('.local')

	mut conn := net.listen_udp('127.0.0.1:0')!
	defer {
		conn.close() or {}
	}
	destination := transport.socket_addr_to_net(netaddr.SocketAddr.parse('127.0.0.1:${responder.port}')!)!
	conn.write_to(destination, query_for(candidate.hostname, candidate.address.ip.family))!
	conn.set_read_timeout(2 * time.second)
	mut buf := []u8{len: 4096}
	n, _ := conn.read(mut buf)!
	answer := buf[..n].clone()
	assert answer.len > 12
	octets := candidate.address.ip.octets
	start := answer.len - octets.len
	assert answer[start..] == octets
}

fn test_host_candidates_carry_addresses_by_default() ! {
	mut agent := Agent.new()!
	defer {
		agent.close()
	}
	agent.gather()!

	candidates := agent.local_candidates()
	assert candidates.len > 0
	for candidate in candidates {
		assert candidate.hostname == ''
	}
}

// ask_responder sends query to the responder and returns the reply, or an
// empty slice when nothing answers within timeout.
fn ask_responder(responder &mdns.Responder, query []u8, timeout time.Duration) []u8 {
	mut conn := net.listen_udp('127.0.0.1:0') or { return []u8{} }
	defer {
		conn.close() or {}
	}
	destination := transport.socket_addr_to_net(netaddr.SocketAddr.parse('127.0.0.1:${responder.port}') or {
		return []u8{}
	}) or {
		return []u8{}
	}
	conn.write_to(destination, query) or { return []u8{} }
	conn.set_read_timeout(timeout)
	mut buf := []u8{len: 4096}
	n, _ := conn.read(mut buf) or { return []u8{} }
	return buf[..n]
}

fn test_closing_an_agent_withdraws_its_names_from_a_shared_responder() ! {
	mut responder := mdns.Responder.new(port: 0)!
	responder.start()
	defer {
		responder.close()
	}

	mut agent := Agent.new(
		mdns_host_candidates: true
		mdns_responder:       responder
	)!
	agent.gather()!

	mut named := []Candidate{}
	for candidate in agent.local_candidates() {
		if candidate.hostname != '' {
			named << candidate
		}
	}
	assert named.len > 0
	// Positive control: while the agent is open, its names are answered.
	for candidate in named {
		query := query_for(candidate.hostname, candidate.address.ip.family)
		assert ask_responder(responder, query, 2 * time.second).len > 0
	}

	agent.close()

	// The shared responder stays open, but answers for this agent's names must
	// stop: they point at an address this connection no longer has.
	for candidate in named {
		query := query_for(candidate.hostname, candidate.address.ip.family)
		assert ask_responder(responder, query, 500 * time.millisecond).len == 0
	}
	responder.register('still-here.local', [netaddr.IpAddr.v4(127, 0, 0, 1)])!
	assert ask_responder(responder, query_for('still-here.local', .ipv4), 2 * time.second).len > 0
}
