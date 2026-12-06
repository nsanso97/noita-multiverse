package main

foreign import iphlpapi "system:iphlpapi.lib"

@(default_calling_convention = "system")
foreign iphlpapi {
	GetExtendedTcpTable :: proc(table: rawptr, size: ^u32, order: i32, af: u32, class: i32, reserved: u32) -> u32 ---
}

@(private = "file") TCP_TABLE_OWNER_PID_ALL :: 5
@(private = "file") AF_INET :: 2
@(private = "file") AF_INET6 :: 23
@(private = "file") ST_ESTAB :: 5
@(private = "file") ST_LISTEN :: 2

@(private = "file")
Row :: struct {
	port:  u16,
	state: u32,
	pid:   u32,
}

@(private = "file")
ew_rows :: proc(af: u32, out: ^[dynamic]Row) {
	size: u32
	GetExtendedTcpTable(nil, &size, 0, af, TCP_TABLE_OWNER_PID_ALL, 0)
	if size == 0 {return}
	for _ in 0 ..< 4 { // table can grow between calls
		buf := make([]u8, size + 4096, context.temp_allocator)
		size = u32(len(buf))
		if GetExtendedTcpTable(raw_data(buf), &size, 0, af, TCP_TABLE_OWNER_PID_ALL, 0) != 0 {continue}
		n := int((^u32)(raw_data(buf))^)
		// v4 row: state, laddr, lport, raddr, rport, pid (24 B)
		// v6 row: laddr[16], scope, lport, raddr[16], scope, rport, state, pid (56 B)
		stride, o_state, o_lport, o_pid := 24, 0, 8, 20
		if af == AF_INET6 {stride, o_state, o_lport, o_pid = 56, 48, 20, 52}
		for i in 0 ..< n {
			base := 4 + i * stride
			if base + stride > len(buf) {break}
			r := buf[base:]
			state := (^u32)(&r[o_state])^
			lp := (^u32)(&r[o_lport])^
			pid := (^u32)(&r[o_pid])^
			port := u16(lp & 0xFF) << 8 | u16((lp >> 8) & 0xFF) // network order
			append(out, Row{port, state, pid})
		}
		return
	}
}

// True if a client is connected to a port the proxy listens on.
ew_connected :: proc(proxy_pid: int) -> bool {
	rows := make([dynamic]Row, context.temp_allocator)
	ew_rows(AF_INET, &rows)
	ew_rows(AF_INET6, &rows)
	listen := make([dynamic]u16, context.temp_allocator)
	for r in rows {
		if r.state == ST_LISTEN && int(r.pid) == proxy_pid {append(&listen, r.port)}
	}
	for r in rows {
		if r.state != ST_ESTAB || int(r.pid) != proxy_pid {continue}
		for p in listen {
			if r.port == p {return true}
		}
	}
	return false
}
