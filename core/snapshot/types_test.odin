package snapshot

import "core:testing"

// The names of the Validation table of docs/contract.md, in its order.
@(private)
CONTRACT_RULE_NAMES :: [Rule]string {
	.Invalid_Utf8        = "invalid-utf8",
	.Empty_Line          = "empty-line",
	.Limit_Exceeded      = "limit-exceeded",
	.Invalid_Json        = "invalid-json",
	.Missing_Header      = "missing-header",
	.Unsupported_Version = "unsupported-version",
	.Record_Order        = "record-order",
	.Truncated           = "truncated",
	.Unknown_Record_Type = "unknown-record-type",
	.Unknown_Key         = "unknown-key",
	.Duplicate_Key       = "duplicate-key",
	.Missing_Key         = "missing-key",
	.Forbidden_Key       = "forbidden-key",
	.Wrong_Type          = "wrong-type",
	.Invalid_String      = "invalid-string",
	.Invalid_Integer     = "invalid-integer",
	.Invalid_Value       = "invalid-value",
	.Invalid_Path        = "invalid-path",
	.Duplicate_Node      = "duplicate-node",
	.Duplicate_Edge      = "duplicate-edge",
	.Duplicate_Site      = "duplicate-site",
	.Unknown_Reference   = "unknown-reference",
	.Reference_Kind      = "reference-kind",
	.External_Mismatch   = "external-mismatch",
	.Count_Mismatch      = "count-mismatch",
}

@(test)
test_rule_names :: proc(t: ^testing.T) {
	expected := CONTRACT_RULE_NAMES
	testing.expect_value(t, len(Rule), 25)
	for rule in Rule {
		if !testing.expectf(
			t,
			rule_name(rule) == expected[rule],
			"rule_name(%v) is %q, want %q",
			rule,
			rule_name(rule),
			expected[rule],
		) {
			break
		}
	}
	// Each name belongs to one rule only.
	for a in Rule {
		for b in Rule {
			if a != b && rule_name(a) == rule_name(b) {
				testing.expectf(t, false, "%v and %v share the name %q", a, b, rule_name(a))
				return
			}
		}
	}
}
