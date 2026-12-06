package main

import "core:strings"

// POSIX shell word splitting, like Rust's shlex (the proxy's --launch-cmd rules): whitespace
// separates words, '...' is literal, "..." honours backslash only before $ ` " \ and newline,
// a bare backslash escapes the next byte (backslash-newline vanishes). No expansion, no operators.
// ok is false for an unterminated quote or a trailing backslash.
shlex_split :: proc(s: string, allocator := context.allocator) -> (args: [dynamic]string, ok: bool) {
	context.allocator = allocator
	b: strings.Builder
	strings.builder_init(&b, context.temp_allocator)
	in_word := false
	i := 0
	flush :: proc(args: ^[dynamic]string, b: ^strings.Builder, in_word: ^bool) {
		if in_word^ {append(args, strings.clone(strings.to_string(b^)))}
		strings.builder_reset(b)
		in_word^ = false
	}
	for i < len(s) {
		c := s[i]
		i += 1
		switch c {
		case ' ', '\t', '\n', '\r': flush(&args, &b, &in_word)
		case '\\':
			if i >= len(s) {return args, false}
			if s[i] != '\n' {strings.write_byte(&b, s[i]); in_word = true}
			i += 1
		case '\'':
			in_word = true
			end := strings.index_byte(s[i:], '\'')
			if end < 0 {return args, false}
			strings.write_string(&b, s[i:i + end])
			i += end + 1
		case '"':
			in_word = true
			closed := false
			for i < len(s) {
				d := s[i]
				i += 1
				if d == '"' {closed = true; break}
				if d == '\\' && i < len(s) {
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
			in_word = true
		}
	}
	flush(&args, &b, &in_word)
	return args, true
}

// Windows command-line rules (CommandLineToArgvW): backslashes are literal except before a quote
// (2n of them give n, 2n+1 give n and a literal quote); quotes group. ok is false for an open quote.
winargs_split :: proc(s: string, allocator := context.allocator) -> (args: [dynamic]string, ok: bool) {
	context.allocator = allocator
	b: strings.Builder
	strings.builder_init(&b, context.temp_allocator)
	in_word, quoted := false, false
	i := 0
	for i < len(s) {
		c := s[i]
		switch c {
		case ' ', '\t', '\n', '\r':
			if quoted {strings.write_byte(&b, c); i += 1; continue}
			if in_word {append(&args, strings.clone(strings.to_string(b))); strings.builder_reset(&b); in_word = false}
			i += 1
		case '\\':
			n := 0
			for i < len(s) && s[i] == '\\' {n += 1; i += 1}
			in_word = true
			if i < len(s) && s[i] == '"' {
				for _ in 0 ..< n / 2 {strings.write_byte(&b, '\\')}
				if n % 2 == 1 {strings.write_byte(&b, '"'); i += 1}
			} else {
				for _ in 0 ..< n {strings.write_byte(&b, '\\')}
			}
		case '"':
			quoted = !quoted
			in_word = true
			i += 1
		case:
			strings.write_byte(&b, c)
			in_word = true
			i += 1
		}
	}
	if quoted {return args, false}
	if in_word {append(&args, strings.clone(strings.to_string(b)))}
	return args, true
}
