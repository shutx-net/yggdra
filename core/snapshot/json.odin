// The strict JSON parser of the reader.
//
// core:encoding/json accepts what RFC 8259 forbids (trailing commas, leading
// zeros, raw control characters in strings), turns a lone surrogate escape
// into U+FFFD, wraps an integer beyond 64 bits, and reports a repeated key only
// as an opaque error. Each would accept an invalid stream or report the wrong
// rule, so the reader parses a line with the parser in this file.
package snapshot

import "core:mem"
import "core:slice"
import "core:strings"
import "core:unicode/utf8"

// The JSON null.
@(private)
Null :: struct {}

@(private)
Number_Kind :: enum u8 {
	Integer, // no fraction, no exponent, and in 0 ..= 2147483647
	Out_Of_Range, // an integer literal that is negative or over 2147483647
	Non_Integer, // a fraction or an exponent
}

@(private)
Number :: struct {
	kind:  Number_Kind,
	value: i32, // only for Integer
}

// `valid` is true when `text`, after unescaping, is valid UTF-8 without U+0000.
@(private)
Json_String :: struct {
	text:  string,
	valid: bool,
}

@(private)
Member :: struct {
	key:   Json_String,
	value: Value,
}

@(private)
Json_Array :: []Value

// The members in source order.
@(private)
Json_Object :: []Member

@(private)
Value :: union {
	Null,
	bool,
	Number,
	Json_String,
	Json_Array,
	Json_Object,
}

// The state of a parse. The scratch stacks hold the members and the values of
// the containers that are still open; a container's final slice is copied from
// the top of its stack into the arena, so every slice in the tree has exactly
// its length. A Parser is reused for every line of a stream.
@(private)
Parser :: struct {
	text:      string,
	pos:       int,
	depth:     int,
	max_depth: int,
	arena:     mem.Allocator,
	rule:      Rule, // why the parse failed
	duplicate: bool, // an object has a repeated key; reported once the line is known to be JSON
	values:    [dynamic]Value,
	members:   [dynamic]Member,
	keys:      [dynamic]string, // the keys of one object, sorted to find a repeat
	buf:       [dynamic]byte, // the unescaped text of the string being read
}

@(private)
parser_init :: proc(p: ^Parser, allocator := context.allocator) {
	p.values.allocator = allocator
	p.members.allocator = allocator
	p.keys.allocator = allocator
	p.buf.allocator = allocator
}

@(private)
parser_destroy :: proc(p: ^Parser) {
	delete(p.values)
	delete(p.members)
	delete(p.keys)
	delete(p.buf)
	p^ = {}
}

// Parses `text`, one line without its line feed, as exactly one JSON value
// into `arena`, which the caller resets once it has used the tree. Strings
// without escapes point into `text`. When it fails, `rule` says why (and only
// then).
@(private)
parse :: proc(
	p: ^Parser,
	text: string,
	arena: mem.Allocator,
	max_depth: int,
) -> (
	v: Value,
	rule: Rule,
	ok: bool,
) {
	p.text = text
	p.pos = 0
	p.depth = 0
	p.max_depth = max_depth
	p.arena = arena
	p.duplicate = false
	clear(&p.values)
	clear(&p.members)
	v, ok = parse_value(p)
	if !ok {
		return nil, p.rule, false
	}
	skip_space(p)
	if p.pos != len(p.text) {
		// A second value, or anything else behind the first.
		return nil, .Invalid_Json, false
	}
	// A repeated key is reported only for a line that is JSON otherwise.
	if p.duplicate {
		return nil, .Duplicate_Key, false
	}
	return v, p.rule, true
}

// parse with a Parser of its own: for tests and for callers that parse once.
// `max_depth` bounds the recursion; the reader passes the nesting limit.
@(private)
parse_line :: proc(
	text: string,
	arena: mem.Allocator,
	max_depth := 64,
) -> (
	v: Value,
	rule: Rule,
	ok: bool,
) {
	p: Parser
	parser_init(&p)
	defer parser_destroy(&p)
	return parse(&p, text, arena, max_depth)
}

@(private = "file")
fail :: proc(p: ^Parser, rule: Rule) -> bool {
	p.rule = rule
	return false
}

@(private = "file")
skip_space :: proc(p: ^Parser) {
	for p.pos < len(p.text) {
		switch p.text[p.pos] {
		case ' ', '\t', '\r', '\n':
			p.pos += 1
		case:
			return
		}
	}
}

@(private = "file")
parse_value :: proc(p: ^Parser) -> (v: Value, ok: bool) {
	skip_space(p)
	if p.pos >= len(p.text) {
		return nil, fail(p, .Invalid_Json)
	}
	switch p.text[p.pos] {
	case '{':
		return parse_object(p)
	case '[':
		return parse_array(p)
	case '"':
		s := parse_string(p) or_return
		return s, true
	case 't':
		return parse_literal(p, "true", true)
	case 'f':
		return parse_literal(p, "false", false)
	case 'n':
		return parse_literal(p, "null", Null{})
	case '-', '0' ..= '9':
		return parse_number(p)
	}
	return nil, fail(p, .Invalid_Json)
}

@(private = "file")
parse_literal :: proc(p: ^Parser, word: string, value: Value) -> (v: Value, ok: bool) {
	if !strings.has_prefix(p.text[p.pos:], word) {
		return nil, fail(p, .Invalid_Json)
	}
	p.pos += len(word)
	return value, true
}

// Steps into an array or an object.
@(private = "file")
enter :: proc(p: ^Parser) -> bool {
	p.depth += 1
	if p.depth > p.max_depth {
		return fail(p, .Limit_Exceeded)
	}
	p.pos += 1 // the opening bracket
	return true
}

@(private = "file")
parse_object :: proc(p: ^Parser) -> (v: Value, ok: bool) {
	enter(p) or_return
	base := len(p.members)
	skip_space(p)
	if p.pos < len(p.text) && p.text[p.pos] == '}' {
		p.pos += 1
	} else {
		for {
			skip_space(p)
			if p.pos >= len(p.text) || p.text[p.pos] != '"' {
				return nil, fail(p, .Invalid_Json)
			}
			key := parse_string(p) or_return
			skip_space(p)
			if p.pos >= len(p.text) || p.text[p.pos] != ':' {
				return nil, fail(p, .Invalid_Json)
			}
			p.pos += 1
			value := parse_value(p) or_return
			append(&p.members, Member{key, value})
			skip_space(p)
			if p.pos >= len(p.text) {
				return nil, fail(p, .Invalid_Json)
			}
			p.pos += 1
			switch p.text[p.pos - 1] {
			case ',':
				continue
			case '}':
			case:
				return nil, fail(p, .Invalid_Json)
			}
			break
		}
	}
	members := make([]Member, len(p.members) - base, p.arena)
	copy(members, p.members[base:])
	resize(&p.members, base)
	p.depth -= 1
	if has_repeated_key(p, members) {
		p.duplicate = true
	}
	return Json_Object(members), true
}

// Reports whether two members have the same key after unescaping. It sorts a
// copy of the keys, so an object of a million keys costs O(k log k), not
// O(k^2).
@(private = "file")
has_repeated_key :: proc(p: ^Parser, members: []Member) -> bool {
	if len(members) < 2 {
		return false
	}
	clear(&p.keys)
	for member in members {
		append(&p.keys, member.key.text)
	}
	slice.sort(p.keys[:])
	for i in 1 ..< len(p.keys) {
		if p.keys[i - 1] == p.keys[i] {
			return true
		}
	}
	return false
}

@(private = "file")
parse_array :: proc(p: ^Parser) -> (v: Value, ok: bool) {
	enter(p) or_return
	base := len(p.values)
	skip_space(p)
	if p.pos < len(p.text) && p.text[p.pos] == ']' {
		p.pos += 1
	} else {
		for {
			item := parse_value(p) or_return
			append(&p.values, item)
			skip_space(p)
			if p.pos >= len(p.text) {
				return nil, fail(p, .Invalid_Json)
			}
			p.pos += 1
			switch p.text[p.pos - 1] {
			case ',':
				continue
			case ']':
			case:
				return nil, fail(p, .Invalid_Json)
			}
			break
		}
	}
	items := make([]Value, len(p.values) - base, p.arena)
	copy(items, p.values[base:])
	resize(&p.values, base)
	p.depth -= 1
	return Json_Array(items), true
}

@(private = "file")
is_digit :: proc(c: byte) -> bool {
	return c >= '0' && c <= '9'
}

// Skips at least one digit, starting at index `i`, and returns the index
// behind them.
@(private = "file")
skip_digits :: proc(p: ^Parser, i: int) -> (next: int, ok: bool) {
	next = i
	for next < len(p.text) && is_digit(p.text[next]) {
		next += 1
	}
	if next == i {
		return i, fail(p, .Invalid_Json)
	}
	return next, true
}

@(private = "file")
parse_number :: proc(p: ^Parser) -> (v: Value, ok: bool) {
	text := p.text
	i := p.pos
	negative := false
	if text[i] == '-' {
		negative = true
		i += 1
	}
	// The integer part is 0, or a digit other than 0 and more digits. Digits
	// are accumulated only while they fit, so a literal of any length ends as
	// "out of range" and never wraps around.
	if i >= len(text) || !is_digit(text[i]) {
		return nil, fail(p, .Invalid_Json)
	}
	value: i64
	out_of_range := false
	if text[i] == '0' {
		i += 1
		if i < len(text) && is_digit(text[i]) {
			return nil, fail(p, .Invalid_Json) // a leading zero
		}
	}
	for i < len(text) && is_digit(text[i]) {
		if !out_of_range {
			value = value * 10 + i64(text[i] - '0')
			if value > i64(max(i32)) {
				out_of_range = true
			}
		}
		i += 1
	}
	non_integer := false
	if i < len(text) && text[i] == '.' {
		non_integer = true
		i += 1
		i = skip_digits(p, i) or_return
	}
	if i < len(text) && (text[i] == 'e' || text[i] == 'E') {
		non_integer = true
		i += 1
		if i < len(text) && (text[i] == '+' || text[i] == '-') {
			i += 1
		}
		i = skip_digits(p, i) or_return
	}
	p.pos = i
	switch {
	case non_integer:
		return Number{kind = .Non_Integer}, true
	case negative || out_of_range:
		return Number{kind = .Out_Of_Range}, true
	}
	return Number{kind = .Integer, value = i32(value)}, true
}

// Reads the four hex digits that follow a \u escape; `i` is the index of the
// first digit.
@(private = "file")
hex4 :: proc(text: string, i: int) -> (r: u32, ok: bool) {
	if i + 4 > len(text) {
		return 0, false
	}
	for k in 0 ..< 4 {
		c := text[i + k]
		d: u32
		switch c {
		case '0' ..= '9':
			d = u32(c - '0')
		case 'a' ..= 'f':
			d = u32(c - 'a') + 10
		case 'A' ..= 'F':
			d = u32(c - 'A') + 10
		case:
			return 0, false
		}
		r = r << 4 | d
	}
	return r, true
}

@(private = "file")
parse_string :: proc(p: ^Parser) -> (s: Json_String, ok: bool) {
	text := p.text
	start := p.pos + 1 // after the opening quote
	i := start
	for i < len(text) && text[i] != '"' && text[i] != '\\' {
		if text[i] < 0x20 {
			return {}, fail(p, .Invalid_Json) // a raw control character
		}
		i += 1
	}
	if i >= len(text) {
		return {}, fail(p, .Invalid_Json)
	}
	if text[i] == '"' {
		// No escape: the text is a part of the line.
		p.pos = i + 1
		str := text[start:i]
		return Json_String{str, utf8.valid_string(str)}, true
	}
	clear(&p.buf)
	append(&p.buf, ..transmute([]byte)text[start:i])
	// An escape that cannot stand for a character (U+0000, a surrogate that is
	// not half of a pair) is kept out of the text and marks the string invalid.
	escapes_valid := true
	for i < len(text) {
		c := text[i]
		if c == '"' {
			p.pos = i + 1
			str, _ := strings.clone(string(p.buf[:]), p.arena)
			return Json_String{str, escapes_valid && utf8.valid_string(str)}, true
		}
		if c < 0x20 {
			return {}, fail(p, .Invalid_Json)
		}
		if c != '\\' {
			append(&p.buf, c)
			i += 1
			continue
		}
		i += 1
		if i >= len(text) {
			break
		}
		switch text[i] {
		case '"', '\\', '/':
			append(&p.buf, text[i])
		case 'b':
			append(&p.buf, 0x08)
		case 'f':
			append(&p.buf, 0x0c)
		case 'n':
			append(&p.buf, '\n')
		case 'r':
			append(&p.buf, '\r')
		case 't':
			append(&p.buf, '\t')
		case 'u':
			r, hex_ok := hex4(text, i + 1)
			if !hex_ok {
				return {}, fail(p, .Invalid_Json)
			}
			i += 4
			switch {
			case r >= 0xd800 && r <= 0xdfff:
				// A high surrogate takes the low surrogate that follows it.
				paired := false
				if r <= 0xdbff && strings.has_prefix(text[i + 1:], "\\u") {
					low, low_ok := hex4(text, i + 3)
					if low_ok && low >= 0xdc00 && low <= 0xdfff {
						r = 0x10000 + (r - 0xd800) << 10 + (low - 0xdc00)
						i += 6
						paired = true
					}
				}
				if !paired {
					escapes_valid = false
					r = utf8.RUNE_ERROR
				}
			case r == 0:
				escapes_valid = false
			}
			encoded, n := utf8.encode_rune(rune(r))
			append(&p.buf, ..encoded[:n])
		case:
			return {}, fail(p, .Invalid_Json)
		}
		i += 1
	}
	return {}, fail(p, .Invalid_Json)
}
