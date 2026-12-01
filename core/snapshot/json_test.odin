package snapshot

import "core:fmt"
import "core:log"
import "core:mem"
import "core:strings"
import "core:testing"
import "core:time"

// Odin compiles a package's _test.odin files into the package itself, so the
// helpers here are @(private).

// Writes `v` in a notation that the tests compare as text: objects and arrays
// as in JSON, integers in decimal, `<range>` for an integer literal out of
// range, `<frac>` for a literal with a fraction or an exponent, strings in
// quotes with the bytes below 0x20, `"`, `\`, and 0x7f as \xHH, and a `!` after
// a string whose `valid` flag is false.
@(private)
write_dump :: proc(sb: ^strings.Builder, v: Value) {
	switch x in v {
	case nil:
		strings.write_string(sb, "<nil>")
	case Null:
		strings.write_string(sb, "null")
	case bool:
		strings.write_string(sb, "true" if x else "false")
	case Number:
		switch x.kind {
		case .Integer:
			fmt.sbprintf(sb, "%d", x.value)
		case .Out_Of_Range:
			strings.write_string(sb, "<range>")
		case .Non_Integer:
			strings.write_string(sb, "<frac>")
		}
	case Json_String:
		write_dump_string(sb, x)
	case Json_Array:
		strings.write_byte(sb, '[')
		for item, i in x {
			if i > 0 {
				strings.write_byte(sb, ',')
			}
			write_dump(sb, item)
		}
		strings.write_byte(sb, ']')
	case Json_Object:
		strings.write_byte(sb, '{')
		for member, i in x {
			if i > 0 {
				strings.write_byte(sb, ',')
			}
			write_dump_string(sb, member.key)
			strings.write_byte(sb, ':')
			write_dump(sb, member.value)
		}
		strings.write_byte(sb, '}')
	}
}

@(private)
write_dump_string :: proc(sb: ^strings.Builder, s: Json_String) {
	strings.write_byte(sb, '"')
	for c in transmute([]byte)s.text {
		if c < 0x20 || c == '"' || c == '\\' || c == 0x7f {
			fmt.sbprintf(sb, "\\x%02x", c)
		} else {
			strings.write_byte(sb, c)
		}
	}
	strings.write_byte(sb, '"')
	if !s.valid {
		strings.write_byte(sb, '!')
	}
}

// Parses `text` into a fresh arena and returns the dump of the value. The
// caller deletes `dumped`.
@(private)
parse_dump :: proc(text: string, max_depth := 64) -> (dumped: string, rule: Rule, ok: bool) {
	arena: mem.Dynamic_Arena
	mem.dynamic_arena_init(&arena, context.allocator, context.allocator)
	defer mem.dynamic_arena_destroy(&arena)
	v: Value
	v, rule, ok = parse_line(text, mem.dynamic_arena_allocator(&arena), max_depth)
	if !ok {
		return "", rule, false
	}
	sb := strings.builder_make()
	write_dump(&sb, v)
	return strings.to_string(sb), rule, true
}

@(private)
Accept_Case :: struct {
	text: string,
	want: string,
}

@(private)
expect_accepted :: proc(t: ^testing.T, cases: []Accept_Case, loc := #caller_location) {
	for c in cases {
		dumped, rule, ok := parse_dump(c.text)
		defer delete(dumped)
		if !testing.expectf(
			t,
			ok,
			"%q was rejected as %s, want %q",
			c.text,
			rule_name(rule),
			c.want,
			loc = loc,
		) {
			continue
		}
		testing.expectf(
			t,
			dumped == c.want,
			"%q gave %q, want %q",
			c.text,
			dumped,
			c.want,
			loc = loc,
		)
	}
}

@(test)
test_json_accepts_structure :: proc(t: ^testing.T) {
	expect_accepted(
		t,
		[]Accept_Case {
			{`{}`, `{}`},
			{`{"a":1}`, `{"a":1}`},
			// Members stay in source order.
			{`{"b":1,"a":2,"c":3}`, `{"b":1,"a":2,"c":3}`},
			{`{"a":[],"b":{}}`, `{"a":[],"b":{}}`},
			{`{"a":[[1],[[]],[]]}`, `{"a":[[1],[[]],[]]}`},
			{`{"a":{"b":{"c":[{"d":true}]}}}`, `{"a":{"b":{"c":[{"d":true}]}}}`},
			{`{"t":true,"f":false,"n":null}`, `{"t":true,"f":false,"n":null}`},
			// JSON whitespace around and between the tokens, and a CR before the end of the line.
			{
				"  {\"a\" : [1, 2 ,\t{\"b\":null}] , \"c\":true,\"d\":false}\r",
				`{"a":[1,2,{"b":null}],"c":true,"d":false}`,
			},
			{"{\r\"a\"\t:\t1\r}", `{"a":1}`},
			// The parser takes any value; the reader requires an object.
			{`[1,2]`, `[1,2]`},
			{`"x"`, `"x"`},
			{`7`, `7`},
			{`null`, `null`},
			{`true`, `true`},
		},
	)
}

@(test)
test_json_accepts_strings :: proc(t: ^testing.T) {
	expect_accepted(
		t,
		[]Accept_Case {
			{`{"s":""}`, `{"s":""}`},
			{`{"s":"plain text"}`, `{"s":"plain text"}`},
			// Every escape of RFC 8259.
			{`{"s":"\"\\\/\b\f\n\r\t"}`, `{"s":"\x22\x5c/\x08\x0c\x0a\x0d\x09"}`},
			{`{"s":"\u0041\u00e9\u20AC"}`, "{\"s\":\"A\u00e9\u20ac\"}"},
			// A surrogate pair is one code point (U+1D11E).
			{`{"s":"\ud834\udd1e"}`, "{\"s\":\"\U0001D11E\"}"},
			{`{"s":"\uDBFF\uDFFF"}`, "{\"s\":\"\U0010FFFF\"}"},
			// Raw UTF-8 stays as it is.
			{"{\"s\":\"\u65e5\u672c\u8a9e \u00fc\"}", "{\"s\":\"\u65e5\u672c\u8a9e \u00fc\"}"},
			// Keys are strings, so they unescape too.
			{`{"a\nb":1,"\u0063":2}`, `{"a\x0ab":1,"c":2}`},
		},
	)
}

@(test)
test_json_numbers :: proc(t: ^testing.T) {
	expect_accepted(
		t,
		[]Accept_Case {
			// Integers in 0 ..= 2147483647.
			{`[0,7,42,2147483647]`, `[0,7,42,2147483647]`},
			// Out of range: over the maximum, over 32 bits, over 64 bits (never wrapped), negative.
			{`[2147483648]`, `[<range>]`},
			{`[4294967296]`, `[<range>]`},
			{`[9223372036854775807,9223372036854775808]`, `[<range>,<range>]`},
			{`[18446744073709551616,18446744073709551617]`, `[<range>,<range>]`},
			{`[99999999999999999999999]`, `[<range>]`},
			{`[100000000000000000000000000000000000000000000000000000000000]`, `[<range>]`},
			{`[-1,-0,-2147483648,-99999999999999999999999]`, `[<range>,<range>,<range>,<range>]`},
			// A fraction or an exponent makes it a non-integer, whatever its value.
			{`[1.5,0.0,-0.5,1.0]`, `[<frac>,<frac>,<frac>,<frac>]`},
			{`[1e3,1E+3,2.5e-3,0e0,1E2]`, `[<frac>,<frac>,<frac>,<frac>,<frac>]`},
			{`{"a":1,"b":2}`, `{"a":1,"b":2}`},
		},
	)
}

@(test)
test_json_strings_report_validity :: proc(t: ^testing.T) {
	arena: mem.Dynamic_Arena
	mem.dynamic_arena_init(&arena, context.allocator, context.allocator)
	defer mem.dynamic_arena_destroy(&arena)
	v, rule, ok := parse_line(`{"s":"caf\u00e9"}`, mem.dynamic_arena_allocator(&arena))
	if !testing.expectf(t, ok, "rejected as %s", rule_name(rule)) {
		return
	}
	object, is_object := v.(Json_Object)
	if !testing.expect(t, is_object && len(object) == 1) {
		return
	}
	s, is_string := object[0].value.(Json_String)
	testing.expect(t, is_string)
	testing.expect_value(t, s.text, "caf\u00e9")
	testing.expect(t, s.valid)
	testing.expect_value(t, object[0].key.text, "s")
	testing.expect(t, object[0].key.valid)
}

@(private)
Reject_Case :: struct {
	text: string,
	rule: Rule,
}

@(private)
expect_rejected :: proc(t: ^testing.T, cases: []Reject_Case, loc := #caller_location) {
	for c in cases {
		dumped, rule, ok := parse_dump(c.text)
		defer delete(dumped)
		if !testing.expectf(
			t,
			!ok,
			"%q was accepted as %q, want %s",
			c.text,
			dumped,
			rule_name(c.rule),
			loc = loc,
		) {
			continue
		}
		testing.expectf(
			t,
			rule == c.rule,
			"%q was rejected as %s, want %s",
			c.text,
			rule_name(rule),
			rule_name(c.rule),
			loc = loc,
		)
	}
}

@(test)
test_json_rejects_malformed_structure :: proc(t: ^testing.T) {
	expect_rejected(
		t,
		[]Reject_Case {
			// Trailing, doubled, and leading commas.
			{`{"a":1,}`, .Invalid_Json},
			{`[1,2,]`, .Invalid_Json},
			{`{"a":1,,"b":2}`, .Invalid_Json},
			{`[1,,2]`, .Invalid_Json},
			{`[,1]`, .Invalid_Json},
			{`{,"a":1}`, .Invalid_Json},
			{`{,}`, .Invalid_Json},
			{`[,]`, .Invalid_Json},
			// Missing separators and members.
			{`{"a":1 "b":2}`, .Invalid_Json},
			{`[1 2]`, .Invalid_Json},
			{`{"a" 1}`, .Invalid_Json},
			{`{"a"::1}`, .Invalid_Json},
			{`{"a":}`, .Invalid_Json},
			{`{:1}`, .Invalid_Json},
			// Keys must be double-quoted strings, and so must strings.
			{`{1:2}`, .Invalid_Json},
			{`{a:1}`, .Invalid_Json},
			{`{'a':1}`, .Invalid_Json},
			{`{"a":'b'}`, .Invalid_Json},
			// Truncated and mismatched.
			{`{"a":1`, .Invalid_Json},
			{`{"a"`, .Invalid_Json},
			{`{"a":`, .Invalid_Json},
			{`{`, .Invalid_Json},
			{`[`, .Invalid_Json},
			{`[1,2`, .Invalid_Json},
			{`{"a":[1,2}`, .Invalid_Json},
			{`{"a":{"b":1]}`, .Invalid_Json},
			{`]`, .Invalid_Json},
			{`}`, .Invalid_Json},
			{``, .Invalid_Json},
			{`   `, .Invalid_Json},
			// Comments.
			{`{"a":1}//x`, .Invalid_Json},
			{`/*x*/{"a":1}`, .Invalid_Json},
			{`{"a":1/*x*/}`, .Invalid_Json},
			{`{"a":1}#x`, .Invalid_Json},
			{`//x`, .Invalid_Json},
		},
	)
}

@(test)
test_json_rejects_malformed_values :: proc(t: ^testing.T) {
	expect_rejected(
		t,
		[]Reject_Case {
			// Numbers: leading zeros, a plus sign, a bare fraction, an empty fraction or exponent, and
			// the words that other parsers take for numbers.
			{`[01]`, .Invalid_Json},
			{`[00]`, .Invalid_Json},
			{`[-01]`, .Invalid_Json},
			{`[+1]`, .Invalid_Json},
			{`[.5]`, .Invalid_Json},
			{`[1.]`, .Invalid_Json},
			{`[1.e5]`, .Invalid_Json},
			{`[1e]`, .Invalid_Json},
			{`[1e+]`, .Invalid_Json},
			{`[1E-]`, .Invalid_Json},
			{`[0e]`, .Invalid_Json},
			{`[-]`, .Invalid_Json},
			{`[--1]`, .Invalid_Json},
			{`[- 1]`, .Invalid_Json},
			{`[0x10]`, .Invalid_Json},
			{`[1_000]`, .Invalid_Json},
			{`[2.3.4]`, .Invalid_Json},
			{`[1a]`, .Invalid_Json},
			{`[NaN]`, .Invalid_Json},
			{`[nan]`, .Invalid_Json},
			{`[Infinity]`, .Invalid_Json},
			{`[-Infinity]`, .Invalid_Json},
			// Literals.
			{`[tru]`, .Invalid_Json},
			{`[True]`, .Invalid_Json},
			{`[nul]`, .Invalid_Json},
			{`[NULL]`, .Invalid_Json},
			{`[truee]`, .Invalid_Json},
			{`[nulll]`, .Invalid_Json},
			{`[falsy]`, .Invalid_Json},
			{`[undefined]`, .Invalid_Json},
			// Raw control characters inside a string, a raw tab included.
			{"{\"a\":\"x\ty\"}", .Invalid_Json},
			{"{\"a\":\"x\ny\"}", .Invalid_Json},
			{"{\"a\":\"x\x00y\"}", .Invalid_Json},
			{"{\"a\":\"x\x1fy\"}", .Invalid_Json},
			{"{\"a\x01\":1}", .Invalid_Json},
			// Escapes: unknown, short, not hex, and a string that does not end.
			{`{"a":"\q"}`, .Invalid_Json},
			{`{"a":"\x41"}`, .Invalid_Json},
			{`{"a":"\U0041"}`, .Invalid_Json},
			{`{"a":"\'"}`, .Invalid_Json},
			{`{"a":"\ "}`, .Invalid_Json},
			{`{"a":"\u"}`, .Invalid_Json},
			{`{"a":"\u12"}`, .Invalid_Json},
			{`{"a":"\u12G4"}`, .Invalid_Json},
			{`{"a":"x`, .Invalid_Json},
			{`{"a":"x\`, .Invalid_Json},
			{`{"a":"abc\"}`, .Invalid_Json},
		},
	)
}

@(test)
test_json_rejects_a_second_value :: proc(t: ^testing.T) {
	expect_rejected(
		t,
		[]Reject_Case {
			{`{} {}`, .Invalid_Json},
			{`{}{}`, .Invalid_Json},
			{`{"a":1}{"b":2}`, .Invalid_Json},
			{`{}x`, .Invalid_Json},
			{`{} }`, .Invalid_Json},
			{`{} ,`, .Invalid_Json},
			{`[1] 2`, .Invalid_Json},
			{`1 2`, .Invalid_Json},
			{`truefalse`, .Invalid_Json},
			{`"a" "b"`, .Invalid_Json},
		},
	)
}

// A string with an escape that cannot be represented parses, and says so.
@(test)
test_json_marks_invalid_strings :: proc(t: ^testing.T) {
	Case :: struct {
		text:  string,
		valid: bool,
	}
	cases := []Case {
		{`{"s":"plain"}`, true},
		{`{"s":"café"}`, true},
		{`{"s":"𝄞"}`, true},
		{`{"s":"􏿿"}`, true},
		// U+0000.
		{`{"s":"\u0000"}`, false},
		{`{"s":"a\u0000b"}`, false},
		// A surrogate that is not half of a pair.
		{`{"s":"\ud800"}`, false},
		{`{"s":"\udc00"}`, false},
		{`{"s":"\udfff"}`, false},
		{`{"s":"\ud800x"}`, false},
		{`{"s":"\ud800A"}`, false},
		{`{"s":"\ud800\ud800"}`, false},
		{`{"s":"\udc00\ud800"}`, false},
		{`{"s":"x\ud800"}`, false},
	}
	for c in cases {
		arena: mem.Dynamic_Arena
		mem.dynamic_arena_init(&arena, context.allocator, context.allocator)
		defer mem.dynamic_arena_destroy(&arena)
		v, rule, ok := parse_line(c.text, mem.dynamic_arena_allocator(&arena))
		if !testing.expectf(t, ok, "%q was rejected as %s", c.text, rule_name(rule)) {
			continue
		}
		object, is_object := v.(Json_Object)
		if !testing.expectf(
			t,
			is_object && len(object) == 1,
			"%q is not an object of one member",
			c.text,
		) {
			continue
		}
		s, is_string := object[0].value.(Json_String)
		testing.expectf(t, is_string, "%q: the member is not a string", c.text)
		testing.expectf(
			t,
			s.valid == c.valid,
			"%q: valid is %v, want %v",
			c.text,
			s.valid,
			c.valid,
		)
	}
}

@(test)
test_json_rejects_duplicate_keys :: proc(t: ^testing.T) {
	expect_rejected(
		t,
		[]Reject_Case {
			{`{"a":1,"a":2}`, .Duplicate_Key},
			{`{"a":1,"b":2,"c":3,"a":4}`, .Duplicate_Key},
			{`{"":1,"":2}`, .Duplicate_Key},
			// At depth 2 and 3, and inside an array.
			{`{"x":{"a":1,"a":2}}`, .Duplicate_Key},
			{`{"x":{"y":{"a":1,"a":2}}}`, .Duplicate_Key},
			{`{"x":[{"a":1,"a":2}]}`, .Duplicate_Key},
			{`{"a":{"a":1},"a":2}`, .Duplicate_Key},
			// Keys are equal after unescaping.
			{`{"a":1,"a":2}`, .Duplicate_Key},
			{`{"a\nb":1,"a\u000ab":2}`, .Duplicate_Key},
		},
	)
	// Keys that differ, or that repeat in different objects, are fine.
	expect_accepted(
		t,
		[]Accept_Case {
			{`{"a":1,"A":2}`, `{"a":1,"A":2}`},
			{`{"a":{"a":1}}`, `{"a":{"a":1}}`},
			{`{"a":[{"a":1},{"a":2}]}`, `{"a":[{"a":1},{"a":2}]}`},
			{`{"a":1,"ab":2,"b":3}`, `{"a":1,"ab":2,"b":3}`},
		},
	)
}

// An object may carry a million keys inside the line limit, so the check for a
// repeated key must not compare every pair.
@(test)
test_json_detects_a_repeated_key_in_a_large_object :: proc(t: ^testing.T) {
	KEYS :: 100_000
	sb := strings.builder_make()
	defer strings.builder_destroy(&sb)
	strings.write_byte(&sb, '{')
	for i in 0 ..< KEYS {
		fmt.sbprintf(&sb, `"k%d":%d,`, i, i % 10)
	}
	// The repeat of the first key comes last.
	strings.write_string(&sb, `"k0":1}`)

	start := time.tick_now()
	dumped, rule, ok := parse_dump(strings.to_string(sb))
	defer delete(dumped)
	elapsed := time.tick_since(start)
	testing.expect(t, !ok, "the repeated key was not found")
	testing.expect_value(t, rule, Rule.Duplicate_Key)
	testing.expectf(t, elapsed < 5 * time.Second, "the check took %v", elapsed)
	log.infof("a repeated key among %d keys: found in %v", KEYS, elapsed)

	// The same object without the repeat is accepted.
	strings.builder_reset(&sb)
	strings.write_byte(&sb, '{')
	for i in 0 ..< KEYS {
		fmt.sbprintf(&sb, `"k%d":%d,`, i, i % 10)
	}
	strings.write_string(&sb, `"last":1}`)
	dumped_ok, rule_ok, accepted := parse_dump(strings.to_string(sb))
	defer delete(dumped_ok)
	testing.expectf(t, accepted, "rejected as %s", rule_name(rule_ok))
}

// The reader checks the nesting depth before it parses a line; the parser
// has a bound of its own, so that no caller can make it recurse without one.
@(test)
test_json_bounds_its_recursion :: proc(t: ^testing.T) {
	expect_rejected_at_depth :: proc(
		t: ^testing.T,
		text: string,
		max_depth: int,
		loc := #caller_location,
	) {
		dumped, rule, ok := parse_dump(text, max_depth)
		defer delete(dumped)
		testing.expectf(t, !ok, "%q was accepted at depth %d", text, max_depth, loc = loc)
		testing.expect_value(t, rule, Rule.Limit_Exceeded, loc = loc)
	}
	expect_rejected_at_depth(t, `[[[[1]]]]`, 3)
	expect_rejected_at_depth(t, `{"a":{"b":{"c":{}}}}`, 3)
	expect_rejected_at_depth(t, `{"a":[{"b":[1]}]}`, 3)
	expect_rejected_at_depth(t, `[[]]`, 1)
	// The same inputs fit when the bound is as deep as they are.
	expect_accepted_at_depth :: proc(
		t: ^testing.T,
		text: string,
		max_depth: int,
		loc := #caller_location,
	) {
		dumped, rule, ok := parse_dump(text, max_depth)
		defer delete(dumped)
		testing.expectf(
			t,
			ok,
			"%q was rejected as %s at depth %d",
			text,
			rule_name(rule),
			max_depth,
			loc = loc,
		)
	}
	expect_accepted_at_depth(t, `[[[[1]]]]`, 4)
	expect_accepted_at_depth(t, `{"a":{"b":{"c":{}}}}`, 4)
	expect_accepted_at_depth(t, `{"a":[{"b":[1]}]}`, 4)
	expect_accepted_at_depth(t, `[[]]`, 2)
}

// A line of a million brackets stops at the bound, long before the stack is
// used up. Without the bound, the recursion overflows the stack and the whole
// test run crashes, so this is a test of its own.
@(test)
test_json_survives_a_million_open_brackets :: proc(t: ^testing.T) {
	deep := strings.repeat("[", 1_000_000)
	defer delete(deep)
	dumped, rule, ok := parse_dump(deep, 8)
	defer delete(dumped)
	testing.expect(t, !ok)
	testing.expect_value(t, rule, Rule.Limit_Exceeded)
}
