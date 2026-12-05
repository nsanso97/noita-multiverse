package main

import win "core:sys/windows"

shell_open :: proc(url: string) -> Err {
	r := win.ShellExecuteW(nil, win.L("open"), win.utf8_to_wstring(url), nil, nil, win.SW_SHOWNORMAL)
	if uintptr(r) <= 32 {return "could not open Steam"}
	return nil
}
