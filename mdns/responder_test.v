module mdns

import net
import time
import webrtc.internal.codec
import webrtc.netaddr
import webrtc.transport

// ask sends a query to the responder and returns whatever it answers, or none
// on a timeout. The responder is bound to an ephemeral port in these tests, so
// every answer is unicast and no multicast group is involved.
fn ask(responder &Responder, query []u8, timeout time.Duration) ?[]u8 {
	mut conn := net.listen_udp('127.0.0.1:0') or { return none }
	defer {
		conn.close() or {}
	}
	destination := transport.socket_addr_to_net(netaddr.SocketAddr.parse('127.0.0.1:${responder.port}') or {
		return none
	}) or { return none }

	conn.write_to(destination, query) or { return none }
	conn.set_read_timeout(timeout)
	mut buf := []u8{len: max_response}
	n, _ := conn.read(mut buf) or { return none }
	return buf[..n]
}

fn test_responder_answers_an_a_query() ! {
	mut responder := Responder.new(port: 0)!
	defer {
		responder.close()
	}
	responder.register('test-name.local', [netaddr.IpAddr.v4(127, 0, 0, 1)])!
	responder.start()

	answer := ask(responder, encode_query('test-name.local')!, 2 * time.second) or {
		return error('the responder did not answer')
	}
	address := answer_for(answer, 'test-name.local') or {
		return error('the answer carries no address')
	}
	assert address.str() == '127.0.0.1'
}

fn test_responder_answers_an_aaaa_query() ! {
	mut responder := Responder.new(port: 0)!
	defer {
		responder.close()
	}
	loopback_v6 := netaddr.IpAddr.parse('::1')!
	responder.register('test-name.local', [loopback_v6])!
	responder.start()

	answer := ask(responder, encode_query('test-name.local')!, 2 * time.second) or {
		return error('the responder did not answer')
	}
	address := answer_for(answer, 'test-name.local') or {
		return error('the answer carries no address')
	}
	assert address.str() == '::1'
}

fn test_responder_ignores_a_name_it_does_not_own() ! {
	mut responder := Responder.new(port: 0)!
	defer {
		responder.close()
	}
	responder.register('test-name.local', [netaddr.IpAddr.v4(127, 0, 0, 1)])!
	responder.start()

	if _ := ask(responder, encode_query('someone-else.local')!, 300 * time.millisecond) {
		assert false, 'a query for another name must not be answered'
	}
}

fn test_register_rejects_a_name_that_is_not_local() ! {
	mut responder := Responder.new(port: 0)!
	defer {
		responder.close()
	}
	mut rejected := false
	responder.register('example.com', [netaddr.IpAddr.v4(127, 0, 0, 1)]) or { rejected = true }
	assert rejected
}

fn test_register_rejects_an_invalid_address() ! {
	mut responder := Responder.new(port: 0)!
	defer {
		responder.close()
	}
	mut rejected := false
	responder.register('test-name.local', [netaddr.IpAddr{}]) or { rejected = true }
	assert rejected
}

fn test_malformed_queries_are_ignored() ! {
	mut responder := Responder.new(port: 0)!
	defer {
		responder.close()
	}
	responder.register('test-name.local', [netaddr.IpAddr.v4(127, 0, 0, 1)])!

	// Every truncation of a valid query, plus a few byte patterns that are not
	// a query at all: parsing network input must fail closed, never panic.
	valid := encode_query('test-name.local')!
	for length in 0 .. valid.len {
		answer, _ := responder.answer(valid[..length])
		assert answer.len == 0
	}
	for garbage in [[u8(0xff), 0xff, 0xff], []u8{len: 12}, []u8{len: 1, init: 0x80}] {
		answer, _ := responder.answer(garbage)
		assert answer.len == 0
	}
}

fn test_goodbye_records_have_a_zero_ttl() ! {
	mut responder := Responder.new(port: 0)!
	defer {
		responder.close()
	}
	responder.register('test-name.local', [netaddr.IpAddr.v4(127, 0, 0, 1)])!

	packets := responder.goodbye_packets()
	assert packets.len == 1

	mut reader := codec.Reader.new(packets[0])
	_ := reader.u16('transaction id')!
	_ := reader.u16('flags')!
	questions := reader.u16('question count')!
	answers := reader.u16('answer count')!
	_ := reader.u16('authority count')!
	_ := reader.u16('additional count')!
	assert questions == 0
	assert answers == 1

	name := read_name(mut reader) or { return error('the goodbye name does not decode') }
	assert name == 'test-name.local'
	record_type_value := reader.u16('record type')!
	assert record_type_value == type_a
	_ := reader.u16('record class')!
	ttl := reader.u32('time to live')!
	assert ttl == 0
	length := reader.u16('record length')!
	body := reader.bytes(int(length), 'record data')!
	assert body == [u8(127), 0, 0, 1]
}
