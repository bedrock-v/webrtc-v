# Changelog

All notable changes to this project are recorded here.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and
this project uses [Semantic Versioning](https://semver.org/spec/v2.0.0.html).
While the major version is 0, the public API may change in any minor release;
breaking changes are listed under **Changed** with a migration note.

## [Unreleased]

### Added

- Data channels now close by resetting both directions of their SCTP stream
  (RFC 8831 section 6.7). The channel stays in `closing` until both resets
  complete. Peers without RE-CONFIG still close locally. Stream identifiers
  remain reserved for the lifetime of the association.
- `sctp.Association.reset_stream` requests an outgoing stream reset.
  `sctp.Message.event` distinguishes application data (`.data`) from reset
  notifications returned by `recv` and `try_recv`.
- `PeerConnection.wait_state_change` waits for the connection state to differ
  from the supplied state and returns the latest state. `wait_connected` now
  uses it instead of polling every 5 ms.
- **`mdns`**: `mdns.Responder` answers A and AAAA queries for a registered
  `.local` name, so an application can signal a name rather than its addresses.
  A query is answered unicast when the querier sets the unicast-response bit
  (or asks from a non-5353 port) and multicast otherwise, and closing the
  responder announces every name with a zero TTL as RFC 6762 section 10.1
  requires. It binds the multicast DNS port with the reuse options set before
  the bind, joins the group on every interface and sets the multicast TTL, so it
  hears queries without relying on a system responder having joined the group
  already, and an answer only carries addresses of the interface the query
  arrived on, dropping a query whose interface cannot be determined.
- **`ice`**, **`webrtc`**: `mdns_host_candidates` (or
  `Configuration.ice_mdns_candidates`) signals host candidates by a random
  `.local` name registered with the responder instead of by their addresses
  (RFC 8828), so the addresses reach nothing that could not reach them anyway.
  Gathering fails rather than falling back to addresses when the responder
  cannot bind, and a failed gathering keeps reporting the failure instead of
  turning into a silent success on the next call. `mdns_responder` lets agents
  share one responder.
- **`sctp`**: message interleaving (RFC 8260). I-DATA and I-FORWARD-TSN are
  offered in the supported extensions of INIT and INIT ACK and used when the
  peer offers them too, with fragments of different streams sent in turn. A peer
  without them still gets DATA and FORWARD TSN. `message_interleaving` in the
  association config turns the offer off.

### Fixed

- A graceful SCTP shutdown now closes the data channels without marking the peer connection `disconnected`.
- Closing a peer connection sends SCTP ABORT followed by DTLS `close_notify`
  before closing the sockets. The peer can detect the close without waiting
  for ICE consent to expire.
- Closing a peer connection during setup could leave a background thread or
  transport running. Setup now registers threads under the same lock used by
  `close()` and checks for closure before attaching each transport.
- Data channels now enforce the peer's receive limit on sends and the local
  advertised limit on reassembly. Missing `max-message-size` defaults to 65,536
  bytes. Zero removes the peer limit. Invalid or out of range unsigned 32-bit
  values fail signaling.
- Abandoning a fragmented ordered I-DATA message after losing its first fragment
  no longer aborts reassembly of the remaining stream.

### Changed

- `Configuration.max_message_size` must fit in the 1 MiB receive window and be
  positive. Use `PeerConnection.peer_max_message_size()` for the peer's value
  and `statistics().max_message_size` for the effective send limit, which is
  zero before SCTP setup.
- Standalone SCTP keeps symmetric limits unless `Config.peer_max_message_size`
  is set. `Association.max_message_size()` reports receive capacity and
  `max_send_size()` accounts for the peer and the 4,096-fragment limit.
  Pace sends with `buffered_amount()` and retry on `queue_full` when the
  association reaches 8 MiB pending or 16,384 pending and in-flight chunks.

## [0.1.5] - 2026-10-29

Every agent can share one UDP port and a sender can see how much it has queued
that hasn't gone out. Nothing in the public API was removed or changed.

### Added

- **`ice`**, **`webrtc`**: `ice.UdpMux` lets every agent share one UDP port, set
  with `Configuration.ice_udp_mux` or `AgentConfig.udp_mux`. The mux binds the port
  on every local address and refuses a port somebody already holds. A Binding
  request is routed by the ufrag in its USERNAME, a response by its transaction
  ID, and anything else only to the agent that claimed the address it came from.
  An agent claims an address only once a check from it authenticated, so a
  forged packet can't take over a route. Server-reflexive lookups go out
  through the mux socket. A mux can't be combined with `port_pool`. The caller
  owns the mux and closes it after the agents using it. It has only been tested
  on Linux. On Windows, `SO_REUSEADDR` means something different and the check
  that the port is free hasn't been run there.
- **`sctp`**, **`datachannel`**, **`webrtc`**: `buffered_amount()` reports how
  many bytes sent on a stream are still queued, waiting for the congestion
  window or the peer's receive window as `RTCDataChannel.bufferedAmount` does.
  It is on `sctp.Association` (per stream), `datachannel.Channel` and
  `DataChannel`. Sending never waits for the peer and nothing caps the queue, so
  a peer that keeps acknowledging while advertising a zero window makes it grow
  for as long as the application sends. This is what an application watches to
  stop.

### Fixed

- **`ice`**: a server-reflexive lookup took the first response with its
  transaction ID, from any address. Both lookup paths, through a mux and on an
  agent's own socket, now accept a response only from the STUN server they asked.
- **`ice`**: closing a `UdpMux` left a reflexive lookup through it waiting
  until its next retransmission, up to the 2 s gather timeout. Closing it now
  ends the lookup at once with a `.closed` error.

## [0.1.4] - 2026-10-01

An mDNS answer that was never read, an address that could take a process down
from a log line and a module that no longer compiled.

### Fixed

- **`mdns`**: an answer was never matched to the name it carried, so a `.local`
  name never resolved and every query timed out. `read_name` copied its reader
  by assigning the parameter to a new variable, which a current compiler turns
  into a copy of the reference rather than of the value when the type comes from
  another module. The copy began past the end of the datagram, the first label
  read failed and a failed name discards the record it belongs to. The cursor
  is now built from the reader's buffer and position explicitly.
- **`netaddr`**: `IpAddr.is_valid()` reported an address with no family as
  valid, and `str()` then read octets it did not have. `Family` starts at four,
  a zero valued address answers zero to `octet_len()` and passed a check that
  only compared the two; formatting one indexed an empty array and ended the
  process. In `ice` that happened inside a debug line about an arriving
  datagram, so an agent could die while logging one. Such an address now reports
  invalid and formats as `<invalid>`.
- **`turn`**: the module did not compile. The retransmission log asked a doubled
  `time.Duration` for its milliseconds and `Duration` arithmetic yields a plain
  integer on a current compiler, which has no such method. The timeout is
  doubled before it is logged, where the schedule advanced anyway.

## [0.1.3] - 2026-09-17

Host candidates within a fixed port range, every interface on Windows, and the
negotiated parameters of a data channel.

### Added

- **`ice`**, **`webrtc`**: host candidates can be bound from a fixed port range
  through `ice.PortPool`, set with `Configuration.ice_port_pool` or
  `AgentConfig.port_pool`. Leaving it unset keeps letting the kernel choose,
  which suits a client; a server behind a firewall needs ports an operator can
  write a rule for. Every agent that should stay inside one range has to share
  one pool: sockets are opened with `SO_REUSEADDR`, so two agents binding the
  same port would both succeed and split each other's traffic. A port goes back
  to the pool when its agent closes, and gathering fails with a transport error
  once every port in the range is in use.
- **`webrtc`**: `DataChannel.negotiated()` and `DataChannel.protocol()` report
  whether a channel was declared by both applications rather than opened
  through DCEP and the subprotocol it was opened with, on the side that
  created it and on the side that received it.

### Fixed

- **`ice`**: Windows found local addresses by probing the routing table,
  giving one address per family, so a path over a secondary interface was never
  discovered. Addresses now come from every unicast address on every active
  adapter, IPv6 link-local addresses keep their zone and an interface filter
  matches either the friendly name or the adapter name.

### Changed

- **`README`**: documents that `sctp` does not support message interleaving
  (RFC 8260). A large message holds up every other message on every data
  channel until its last fragment is sent and RFC 8831's 16 KiB guidance.
- CI builds the V it tests against from a pinned source checkout instead of the
  latest release and the fake TURN relay the tests use moved to
  `internal/testrelay`. The turn tests no longer import `ice`.

## [0.1.2] - 2026-09-09

Two data channel defects that only appear under load and a build fix.

### Fixed

- **`sctp`**: the advertised receive window was never applied to arriving data.
  `my_receive_window` reached the peer in the INIT, the INIT-ACK and every SACK
  but nothing on the receive path consulted it, so a peer chose how much memory
  this end spent. Sending transmission sequence numbers above the cumulative
  point and never closing the gap retained 20 MB against a 64 KiB window and
  because the acknowledgement is rebuilt by sorting the gap list, one SACK cost
  33 ms at 80,000 outstanding chunks. Retention is now counted where a chunk is
  accepted and released where a message leaves for the application, so it covers
  reassembly and the delivery backlog as well as the gap list rather than
  whichever container a scan happened to look at.
- **`sctp`**: the chunk at the cumulative acknowledgement point is exempt from
  the window, because it is the one that releases everything waiting behind it.
  The test for it was only whether the chunk came next in sequence, which for a
  sender that never leaves a gap is every chunk, so the window applied to
  nothing at all for in order traffic. It now also requires a gap to be open.
  Retention can still exceed the window by one chunk while a gap is closing;
  it is closely rather than exactly enforced.
- **`sctp`**: the gap list and per stream reassembly are bounded by count as
  well as by bytes. A window measured in bytes still admits a million one-byte
  chunks, and a stream can hold thousands of messages begun and never finished
  whose payloads fit inside it.
- **`sctp`**: messages set aside when the delivery queue was full were appended
  to a backlog nothing ever read. An application that fell behind lost them
  permanently and the memory was never returned: 400 messages through a queue
  256 deep delivered 256. The backlog is now drained wherever it can make
  progress, in the order it was queued.

### Changed

- **`internal/aes`**: the reference comparisons against the standard library
  follow `crypto.aes.new_cipher` which now returns a Result upstream. Building
  the test suite requires a V new enough to have that signature.

## [0.1.1] - 2026-08-31

Connection establishment and handshake reliability.

### Fixed

- **`ice`**: data was accepted only from the selected candidate pair. The
  selected pair decides where data is sent, not where it may arrive from: a peer
  keeps using the path it chose until it learns of ours, and on a host with
  several interfaces the two differ for as long as the checks run - long enough
  to lose a whole DTLS flight. Any pair a check has succeeded on is accepted,
  which still refuses an address that never authenticated itself.
- **`ice`**: an agent never connected to a peer that signalled all of its
  candidates at once instead of trickling them. Resolving a `.local` candidate
  and opening a relay permission each spawn a thread, and either could run
  before gathering finished, which left the agent loop unstarted and no check
  ever sent.
- **`dtls`**: a record was dropped when the ChangeCipherSpec that unlocks its
  epoch was still in the same datagram. A peer sends its ChangeCipherSpec and
  its Finished together, and the Finished cannot be read until the record ahead
  of it has been acted on, which happens only once the whole datagram has been
  taken apart. Records from the next epoch are now held, up to a bound.
- **`dtls`**: a retransmitted flight was rebuilt rather than resent as it was
  first sent. A peer that missed the ChangeCipherSpec was left waiting on an
  epoch it could not enter.
- **`datachannel`**, **`sctp`**: a receive on a closed V channel completes with
  the zero value, so an empty message was handed to callers as though the peer
  had sent it. It is the association ending, and is now reported as closure.
- **`sctp`**: a user initiated abort is how a peer says it is leaving on
  purpose, and was logged as a warning.

## [0.1.0] - 2026-08-21

The first release: the whole stack, from the codecs up to a peer connection
carrying data channels, directly or through a TURN relay. Media is carried but
has no track layer above it, and the public API may still change before 1.0.

### Added

- **`netaddr`** - IPv4 and IPv6 address values with RFC 5952-conformant
  formatting, strict parsing (leading-zero octets and bare IPv6 hosts are
  rejected), scope identifiers, and classification helpers.
- **`logging`** - a leveled logger with a pluggable sink, quiet by default and
  configurable through `WEBRTC_LOG_LEVEL`.
- **`transport`** - conversion between `netaddr` values and the standard
  library's socket addresses, and the bound-address lookup ICE needs.
- **`stun`** - a complete RFC 8489 codec: message types, all registered
  attributes, XOR-MAPPED-ADDRESS, MESSAGE-INTEGRITY and MESSAGE-INTEGRITY-SHA256,
  FINGERPRINT, ERROR-CODE, the ICE attributes, and short- and long-term
  credential derivation. Verified against the RFC 5769 test vectors, including
  reproducing both digests byte for byte.
- **`stunclient`** - STUN over UDP with the RFC 8489 retransmission schedule and
  transaction matching.
- **`sdp`** - an RFC 8866 parser and serialiser that preserves attributes it does
  not understand, with typed accessors for the WebRTC attributes: bundle groups,
  ICE credentials, fingerprints, setup roles, rtpmap, fmtp, rtcp-fb, extmap,
  ssrc, msid and the SCTP attributes.
- **`rtp`** - RFC 3550 packets with RFC 8285 one-byte and two-byte header
  extensions, padding, contributing sources, and the sequence-number arithmetic
  SRTP depends on.
- **`rtcp`** - sender and receiver reports, SDES, BYE, APP, PLI, FIR, NACK, REMB
  and transport-wide congestion control feedback, with compound datagram handling
  and unknown packet types preserved intact.
- **`srtp`** - RFC 3711 with AES-CM and HMAC-SHA1 at 80 and 32 bits, and RFC 7714
  AES-GCM at 128 and 256 bits. Key derivation verified against the RFC 3711
  vectors. Includes replay detection and the DTLS-SRTP keying material split.
- **`ice`** - an RFC 8445 agent over UDP: candidate gathering from local
  interfaces and STUN servers, candidate parsing and serialisation, priority and
  foundation computation, pair formation and freezing, paced connectivity checks,
  role conflict resolution, peer-reflexive candidate discovery, nomination, and
  consent freshness per RFC 7675. Supports trickle ICE.
- **`dtls`** - DTLS 1.2 (RFC 6347) with the DTLS-SRTP profile (RFC 5764).
  Includes the record layer with per-epoch replay detection, handshake
  fragmentation and reassembly, the HelloVerifyRequest cookie exchange,
  retransmission with the RFC 6347 backoff, mutual authentication against the
  certificate fingerprints from signalling, extended master secret (RFC 7627),
  and keying material export for SRTP.
  - Cipher suite: `TLS_ECDHE_ECDSA_WITH_AES_128_GCM_SHA256`.
  - Self-signed P-256 certificate generation through a minimal ASN.1 DER
    encoder, verified against OpenSSL.
  - Runs over anything satisfying its `Transport` interface, which an
    `ice.Agent` does as written.
- **`sctp`** - SCTP (RFC 4960) over DTLS: the association handshake with its
  state cookie, DATA and SACK with gap blocks and duplicate reporting, message
  fragmentation and reassembly, ordered and unordered delivery per stream,
  retransmission with RFC 4960 round-trip estimation, fast retransmit,
  slow start and congestion avoidance, flow control through the advertised
  receive window, FORWARD_TSN handling, and graceful shutdown. Checksums use
  CRC-32c, verified against the CRC catalogue check value.
- **`datachannel`** - WebRTC data channels: the DCEP handshake of RFC 8832, the
  payload protocol identifiers of RFC 8831 including the empty-message forms,
  ordered and unordered channels, partial reliability, negotiated channels, and
  the RFC 8832 stream identifier parity that keeps the two ends apart.
- **`examples/ice-dtls`** - the secure media path end to end: ICE connectivity,
  a DTLS handshake over the selected pair, and SRTP keyed from it.
- **`examples/datachannel`** - the whole stack end to end, from ICE through to a
  data channel carrying messages.
- **`webrtc`** - the top-level `PeerConnection`: offer and answer generation and
  application with the JSEP state machine, BUNDLE onto one transport, the DTLS
  role settled from `a=setup` per RFC 5763, trickled or in-description
  candidates, and the transports brought up in order on a background thread.
  - Data channels created before or after the connection is up, and channels the
    peer opens delivered through `accept_data_channel`.
  - Media sections are negotiated and keyed: a demultiplexer sorts DTLS from
    RTP and RTCP per RFC 7983, and `send_rtp`, `recv_rtp`, `send_rtcp` and
    `recv_rtcp` work over SRTP contexts derived from the handshake.
  - `statistics()` reports one consistent snapshot of every transport.
- **`examples/peer-connection`** - a complete offer/answer exchange and a data
  channel, through the top-level API.
- **`internal/aes`** - AES in the encryption direction with the round tables,
  plus CTR and GCM. It replaces `crypto.aes` throughout DTLS and SRTP, which
  were the whole stack's throughput ceiling: measured in a `-prod` build,
  AES-GCM went from 3.0 MB/s to 119 MB/s, and a data channel from 2.0 MB/s to
  6.5 MB/s. Validated against the FIPS-197 vectors, the GCM specification's own
  vectors, an independent bit-at-a-time reference implementation in the tests,
  and differentially against the standard library.
- **`examples/throughput`** and `make bench` - a repeatable measurement of the
  data channel, so a performance claim can be checked rather than believed.
- **`turn`** - a TURN client (RFC 8656) over UDP: allocation with the long-term
  credential challenge, refresh, permissions, channel binding and both framings,
  with the allocation, its permissions and its channels kept alive by a
  maintenance thread. `ice` gathers relayed candidates from any configured
  relay and routes checks and data through the allocation, so the check list
  cannot tell a relayed pair from a direct one. The stack now connects two peers
  that have no path to each other, which is tested end to end against a relay
  implemented in the test suite.
- **`mdns`** - a multicast DNS resolver for the ".local" candidates of RFC 8828,
  which is what a browser signals instead of its private addresses. `ice` parses
  such a candidate instead of refusing it and resolves it on a background
  thread, so a local-network path is not lost. Registering a name for this end's
  own candidates is not implemented.
- **`stun`** - typed accessors for the TURN attributes: LIFETIME,
  REQUESTED-TRANSPORT, DATA, CHANNEL-NUMBER and DONT-FRAGMENT.
- **`ice`** - a gather policy (`all`, `no_host`, `relay_only`), exposed on a peer
  connection as `ice_gather_policy`. Under `no_host` the sockets are still bound
  but no host candidate is signalled, so a peer learns only what a STUN server
  saw. `relay_only` gathers relayed candidates and nothing else, and is refused
  outright when no relay is configured rather than silently falling back to
  disclosing local addresses.
- **`sctp`** - partial reliability on the sending side (RFC 3758). A stream can
  be given a retransmission limit or a deadline; a message that exhausts it is
  abandoned whole, and the peer is told to skip it with FORWARD_TSN. Nothing is
  abandoned unless the peer advertised support, and `Config.partial_reliability`
  turns the advertisement off. `datachannel` wires `max_retransmits` and
  `max_packet_lifetime` through to it in both directions, so an unreliable
  channel is now actually unreliable rather than merely labelled so.

### Fixed

- **Performance measurement**: the documented "about 50 KB/s on loopback,
  limited by the association loop's 20 ms tick" was wrong in both the number and
  the cause. It was measured in an unoptimised build, and the real limit was the
  standard library's AES. V's default build is not optimised, and this stack is
  CPU-bound on the cipher, so anything measured without `-prod` reports roughly a
  third of the real figure.

- **`sctp`**: the acknowledgement point started at zero rather than one below
  the initial transmission sequence number. Since that number is random, roughly
  half of all associations discarded every acknowledgement the peer sent, never
  opened the congestion window, and stalled permanently on any transfer larger
  than it.
- **`sctp`**: the per-chunk payload limit did not account for the four-byte chunk
  padding, so packets were one byte over the transport's maximum whenever that
  maximum was not itself a multiple of four - which is the case over DTLS.
- **`ice`**: a nominated candidate pair lost a priority comparison against an
  already-selected pair, so a controlled agent could ignore the nomination and
  keep using a path the peer had stopped using.
- **`ice`**: sorting an empty check list faulted inside V's stable sort, which
  an agent has whenever it gathers before the peer's candidates arrive.
- **`sctp`**: FORWARD_TSN discarded data the receiver had already accepted. The
  sender's acknowledgement point may legitimately cover transmission sequence
  numbers reported in a gap block, so skipping ahead has to deliver what
  arrived and skip only what did not; it deleted the lot, losing messages the
  sender believed were delivered.
- **`datachannel`**: `Manager.accept` returned a nil channel when the manager was
  closed while a caller was waiting, because a receive on a closed V channel
  completes with the zero value. Callers dereferenced it and crashed on
  shutdown.

[Unreleased]: https://github.com/bedrock-v/webrtc-v/compare/v0.1.5...HEAD
[0.1.5]: https://github.com/bedrock-v/webrtc-v/compare/v0.1.4...v0.1.5
[0.1.4]: https://github.com/bedrock-v/webrtc-v/compare/v0.1.3...v0.1.4
[0.1.3]: https://github.com/bedrock-v/webrtc-v/compare/v0.1.2...v0.1.3
[0.1.2]: https://github.com/bedrock-v/webrtc-v/compare/v0.1.1...v0.1.2
[0.1.1]: https://github.com/bedrock-v/webrtc-v/compare/v0.1.0...v0.1.1
[0.1.0]: https://github.com/bedrock-v/webrtc-v/releases/tag/v0.1.0
