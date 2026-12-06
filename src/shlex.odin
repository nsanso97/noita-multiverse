package main

import "core:strings"

// POSIX shell word splitting, matching the Rust shlex crate 1.3 the proxy uses for --launch-cmd:
// space, tab and newline separate words (not \r); a `#` at the start of a word is a comment to the
// end of the line; '...' is literal, "..." honours backslash only before $ ` " \ and newline, a bare
// backslash escapes the next byte (backslash-newline vanishes but still starts a word). No expansion.
// ok is false for an unterminated quote or a trailing backslash.
shlex_split :: proc(s: string, allocator := context.allocator) -> (args: [dynamic]string, ok: bool) {
	context.allocator = allocator
	b: strings.Builder
	strings.builder_init(&b, context.temp_allocator)
	i := 0
	for {
		skip: for i < len(s) {
			switch s[i] {
			case ' ', '\t', '\n': i += 1
			case '#':
				for i < len(s) {
					c := s[i]
					i += 1
					if c == '\n' {break}
				}
			case: break skip
			}
		}
		if i >= len(s) {break}
		strings.builder_reset(&b)
		word: for i < len(s) {
			c := s[i]
			i += 1
			switch c {
			case ' ', '\t', '\n': break word
			case '\\':
				if i >= len(s) {return args, false}
				if s[i] != '\n' {strings.write_byte(&b, s[i])}
				i += 1
			case '\'':
				end := strings.index_byte(s[i:], '\'')
				if end < 0 {return args, false}
				strings.write_string(&b, s[i:i + end])
				i += end + 1
			case '"':
				closed := false
				for i < len(s) {
					d := s[i]
					i += 1
					if d == '"' {closed = true; break}
					if d == '\\' {
						if i >= len(s) {return args, false}
						switch s[i] {
						case '$', '`', '"', '\\': d = s[i]; i += 1
						case '\n': i += 1; continue
						}
					}
					strings.write_byte(&b, d)
				}
				if !closed {return args, false}
			case:
				strings.write_byte(&b, c)
			}
		}
		append(&args, strings.clone(strings.to_string(b)))
	}
	return args, true
}

// Windows command-line rules (CommandLineToArgvW, post-2008): argv[0] is the program: up to the
// next quote if it starts with one, else up to the first blank, backslashes literal. In the rest
// blanks (space, tab) separate arguments, quotes group, 2n backslashes before a quote give n, 2n+1
// give n and a literal quote, and `""` inside quotes is a literal quote. Leading blanks are skipped.
// ok is false for an open quote.
winargs_split :: proc(s: string, allocator := context.allocator) -> (args: [dynamic]string, ok: bool) {
	context.allocator = allocator
	blank :: proc(c: u8) -> bool {return c == ' ' || c == '\t'}
	i := 0
	for i < len(s) && blank(s[i]) {i += 1}
	if i >= len(s) {return args, true}
	if s[i] == '"' {
		end := strings.index_byte(s[i + 1:], '"')
		if end < 0 {return args, false}
		append(&args, strings.clone(s[i + 1:i + 1 + end]))
		i += end + 2
	} else {
		st := i
		for i < len(s) && !blank(s[i]) {i += 1}
		append(&args, strings.clone(s[st:i]))
	}
	b: strings.Builder
	strings.builder_init(&b, context.temp_allocator)
	for {
		for i < len(s) && blank(s[i]) {i += 1}
		if i >= len(s) {break}
		strings.builder_reset(&b)
		quoted := false
		for i < len(s) {
			c := s[i]
			if !quoted && blank(c) {break}
			switch c {
			case '\\':
				n := 0
				for i < len(s) && s[i] == '\\' {n += 1; i += 1}
				quote_next := i < len(s) && s[i] == '"'
				for _ in 0 ..< (quote_next ? n / 2 : n) {strings.write_byte(&b, '\\')}
				if quote_next && n % 2 == 1 {strings.write_byte(&b, '"'); i += 1}
			case '"':
				i += 1
				if quoted && i < len(s) && s[i] == '"' {
					strings.write_byte(&b, '"')
					i += 1
				} else {
					quoted = !quoted
				}
			case:
				strings.write_byte(&b, c)
				i += 1
			}
		}
		if quoted {return args, false}
		append(&args, strings.clone(strings.to_string(b)))
	}
	return args, true
}
