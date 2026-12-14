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
	peer := net.new_ip(9999, [u8(127), 0, 0, 1])

	// Every truncation of a valid query, plus a few byte patterns that are not
	// a query at all: parsing network input must fail closed, never panic.
	valid := encode_query('test-name.local')!
	for length in 0 .. valid.len {
		answer, _ := responder.answer(valid[..length], peer)
		assert answer.len == 0
	}
	for garbage in [[u8(0xff), 0xff, 0xff], []u8{len: 12}, []u8{len: 1, init: 0x80}] {
		answer, _ := responder.answer(garbage, peer)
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

// Ask is one question in a hand-built query.
struct Ask {
	name    string
	qtype   u16 = type_a
	unicast bool
}

fn build_query(asks []Ask) []u8 {
	mut w := codec.Writer.new()
	w.u16(0)
	w.u16(0)
	w.u16(u16(asks.len))
	w.u16(0)
	w.u16(0)
	w.u16(0)
	for ask in asks {
		w.bytes(encode_name(ask.name) or { continue })
		w.u16(ask.qtype)
		w.u16(if ask.unicast { class_in | unicast_response_bit } else { class_in })
	}
	return w.buf
}

// count_records parses a response and returns the answer count it announces
// and the number of records actually present.
fn count_records(packet []u8) !(u16, int) {
	mut reader := codec.Reader.new(packet)
	_ := reader.u16('transaction id')!
	_ := reader.u16('flags')!
	_ := reader.u16('question count')!
	announced := reader.u16('answer count')!
	_ := reader.u16('authority count')!
	_ := reader.u16('additional count')!
	mut seen := 0
	for _ in 0 .. int(announced) {
		_ := read_name(mut reader) or { return error('a record name does not decode') }
		_ := reader.u16('record type')!
		_ := reader.u16('record class')!
		_ := reader.u32('time to live')!
		length := reader.u16('record length')!
		_ := reader.bytes(int(length), 'record data')!
		seen++
	}
	return announced, seen
}

fn test_a_duplicate_address_is_answered_once() ! {
	mut responder := Responder.new(port: 0)!
	defer {
		responder.close()
	}
	address := netaddr.IpAddr.v4(127, 0, 0, 1)
	// One address per interface means the same address arrives twice.
	responder.register('dup.local', [address])!
	responder.register('dup.local', [address])!

	peer := net.new_ip(9999, [u8(127), 0, 0, 1])
	// The same question twice is one record, not two.
	answer, _ := responder.answer(build_query([Ask{ name: 'dup.local' }, Ask{ name: 'dup.local' }]), peer)
	assert answer.len > 0
	announced, seen := count_records(answer)!
	assert announced == 1
	assert seen == 1
}

fn test_a_crowded_name_is_capped_at_one_datagram() ! {
	mut responder := Responder.new(port: 0)!
	defer {
		responder.close()
	}
	mut addresses := []netaddr.IpAddr{}
	for i in 0 .. 200 {
		addresses << netaddr.IpAddr.v4(10, 1, u8(i / 256), u8(i % 256))
	}
	responder.register('many.local', addresses)!

	peer := net.new_ip(9999, [u8(127), 0, 0, 1])
	answer, _ := responder.answer(build_query([Ask{ name: 'many.local' }]), peer)
	assert answer.len > 0
	assert answer.len <= max_response
	announced, seen := count_records(answer)!
	assert announced == seen
	assert int(announced) < addresses.len
}

fn test_unicast_is_decided_by_answered_questions_and_the_sender() ! {
	mut responder := Responder.new(port: 0)!
	defer {
		responder.close()
	}
	responder.register('mine.local', [netaddr.IpAddr.v4(127, 0, 0, 1)])!
	group_peer := net.new_ip(multicast_dns_port, [u8(127), 0, 0, 1])

	// The bit on a question we answer asks for a unicast reply.
	_, unicast := responder.answer(build_query([Ask{
		name:    'mine.local'
		unicast: true
	}]), group_peer)
	assert unicast

	// The same bit on a name we do not own must not change how the reply to
	// another question is sent.
	_, unicast2 := responder.answer(build_query([Ask{ name: 'mine.local' }, Ask{
		name:    'other.local'
		unicast: true
	}]), group_peer)
	assert !unicast2

	// A querier away from the multicast port cannot hear the group.
	legacy_peer := net.new_ip(9999, [u8(127), 0, 0, 1])
	_, unicast3 := responder.answer(build_query([Ask{ name: 'mine.local' }]), legacy_peer)
	assert unicast3
}
