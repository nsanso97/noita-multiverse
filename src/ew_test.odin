package main

import "core:testing"

@(test)
ew_decode_samples :: proc(t: ^testing.T) {
	s, ok := ew_decode_run_info({0x09, 0, 0, 0, 0x90, 0x00, 0x87, 0x47, 0xaf, 0x3c, 0xc5, 0x85, 0x2b, 0x2e})
	testing.expect(t, ok)
	testing.expect_value(t, s, 3326899831916414855)
	s, ok = ew_decode_run_info({2, 0, 0, 0, 0x20, 0x06, 0x00})
	testing.expect(t, ok)
	testing.expect_value(t, s, 0)
	s, ok = ew_decode_run_info({3, 0, 0, 0, 0x30, 0x04, 0x00, 0x01})
	testing.expect(t, ok)
	testing.expect_value(t, s, 256)
	s, ok = ew_decode_run_info({5, 0, 0, 0, 0x50, 0x02, 0x15, 0xcd, 0x5b, 0x07})
	testing.expect(t, ok)
	testing.expect_value(t, s, 123456789)
	s, ok = ew_decode_run_info({9, 0, 0, 0, 0x90, 0x00, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff})
	testing.expect(t, ok)
	testing.expect_value(t, s, max(u64))
}

@(test)
ew_decode_rejects :: proc(t: ^testing.T) {
	bad := [][]u8 {
		{},
		{2, 0, 0, 0, 0x20},
		{2, 0, 0, 0, 0x20, 0x06, 0x00, 0x00}, // trailing
		{2, 0, 0, 0, 0x30, 0x06, 0x00}, // token != size
		{2, 0, 0, 0, 0x21, 0x06, 0x00}, // match nibble
		{2, 0, 0, 0, 0x20, 0x05, 0x00}, // bad header
		{3, 0, 0, 0, 0x30, 0x06, 0x00, 0x01}, // width mismatch
		{2, 0, 0, 0, 0x20, 0x04, 0x00}, // short
		{15, 0, 0, 0, 0xF0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0}, // >= 15
	}
	for b in bad {
		_, ok := ew_decode_run_info(b)
		testing.expect(t, !ok)
	}
}

@(test)
ew_noita_seed_values :: proc(t: ^testing.T) {
	testing.expect_value(t, ew_noita_seed(3326899831916414855), 3802027940)
	testing.expect_value(t, ew_noita_seed(12345), 12345)
	testing.expect_value(t, ew_noita_seed(0), 1)
}

TCP_HEAD :: "  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode\n"

@(test)
ew_tcp_real_situation :: proc(t: ^testing.T) {
	tcp ::
		TCP_HEAD +
		"   0: 0100007F:52FF 00000000:0000 0A 00000000:00000000 00:00000000 00000000  1000        0 295069 1 0000000000000000 100 0 0 10 0\n" +
		"   1: 0100007F:A186 0100007F:52FF 01 00000000:00000000 00:00000000 00000000  1000        0 301184 1 0000000000000000 20 4 30 10 -1\n" +
		"   2: 0100007F:52FF 0100007F:A186 01 00000000:00000000 00:00000000 00000000  1000        0 272135 1 0000000000000000 20 4 30 10 -1\n"
	testing.expect(t, ew_tcp_connected({tcp, TCP_HEAD}, {295069, 272135}))
	testing.expect(t, ew_tcp_connected({tcp}, {295069})) // via remote port
	testing.expect(t, !ew_tcp_connected({tcp}, {301184})) // not a listener
	testing.expect(t, !ew_tcp_connected({tcp}, {}))
}

@(test)
ew_tcp_negatives :: proc(t: ^testing.T) {
	LISTEN_ONLY ::
		TCP_HEAD +
		"   0: 0100007F:52FF 00000000:0000 0A 00000000:00000000 00:00000000 00000000  1000        0 295069 1 0\n"
	testing.expect(t, !ew_tcp_connected({LISTEN_ONLY}, {295069}))
	unrelated :=
		LISTEN_ONLY +
		"   1: 0100007F:A186 0100007F:1F90 01 00000000:00000000 00:00000000 00000000  1000        0 5 1 0\n"
	testing.expect(t, !ew_tcp_connected({unrelated}, {295069}))
	remote_host :=
		LISTEN_ONLY +
		"   1: 0100007F:52FF 0A00A8C0:A186 01 00000000:00000000 00:00000000 00000000  1000        0 6 1 0\n"
	testing.expect(t, !ew_tcp_connected({remote_host}, {295069}))
	tcp6 ::
		TCP_HEAD +
		"   0: 00000000000000000000000001000000:52FF 00000000000000000000000000000000:0000 0A 0:0 0:0 0 1000 0 700 1 0\n" +
		"   1: 0000000000000000FFFF00000100007F:A186 0000000000000000FFFF00000100007F:52FF 01 0:0 0:0 0 1000 0 701 1 0\n"
	testing.expect(t, ew_tcp_connected({tcp6}, {700}))
}
