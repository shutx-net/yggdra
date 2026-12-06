# Graph Contract v0

This document defines the interface between an analyzer and the core: how an analyzer is run, and the record stream that it writes and the core reads. The same stream is both the analyzer's standard output and the content of a saved snapshot.

`schema_version` is `0`: experimental, with no compatibility promise. Readers reject every other version. Any change to this document changes the analyzer, the core, the fixtures, and the tests in the same change. The version becomes `1` when compatibility is first promised. What that means for the snapshots that users keep is in [Snapshots Kept Outside the Repository](#snapshots-kept-outside-the-repository).

## Process

An analyzer is a one-shot command. There is no handshake and no request channel.

```text
<analyzer> [flags] <dir>
```

- `<dir>` is a directory inside the project to analyze. Each analyzer defines its own flags.
- **stdout** carries the record stream and nothing else.
- **stderr** carries human-readable logs. Their content is not part of this contract.
- **stdin** is not used.
- **Exit status:** `0` means that the stream is complete. Any other status means that the analysis failed, and the core discards whatever was written.
- **Failures:** A problem in the analyzed source, however large, is a `diagnostic` in a complete stream with status `0`. An analyzer exits with another status only when it cannot write a correct `header` (invalid arguments, no project at `<dir>`, a missing toolchain) or cannot finish its own work (an internal error, a failed write).
- **Stopping:** The core stops an analyzer that must not finish, because its timeout passed or its stdout grew past the [stream size limit](#limits), with SIGTERM, and with SIGKILL when it is still running after a grace period. An analyzer that receives SIGTERM or SIGINT stops the processes it started and exits with a status other than `0`; the core discards its output. SIGKILL cannot be handled, so processes that an analyzer started can outlive it then.

The core accepts an analysis only when the status is `0` and the stream is valid. How the core enforces timeouts and reads the pipes is described in [initial-plan.md §5](initial-plan.md#5-analyzer-integration).

## Stream

- The stream is UTF-8 text with one record per line. Each line is one JSON object ([RFC 8259](https://www.rfc-editor.org/rfc/rfc8259)) and ends with a line feed, including the last line. Empty lines are invalid. JSON strings cannot contain a raw line break, so a reader can split the stream into lines before parsing.
- Records appear in this order: one `header`, all `node` records, all `edge` records, all `diagnostic` records, and one `complete`. Nothing follows `complete`. A stream that ends before `complete` is truncated and is rejected.
- Because nodes come before edges, a reader can check every reference in an edge as soon as it reads the edge. A `parent` may name a node that appears later in the stream, so a reader checks parents after it has read the last node.
- When the core saves a snapshot, it validates the whole stream first and then writes the analyzer's bytes unchanged. It never re-encodes records, so only the analyzer has to produce the canonical form.

## Values

- **Keys:** Every key a record may contain is listed below. Readers reject unknown keys and duplicate keys. The one exception is `header.context`: each analyzer defines its keys, and the core accepts them without knowing them. Duplicate keys are rejected there too.
- **Absent values:** A field without a value is omitted. `null` is never valid.
- **`external`** is omitted unless it is `true`. Writing `false` is invalid, so that each node has only one encoding.
- **Strings:** After unescaping, every string is valid UTF-8 and contains no U+0000. Strings described as non-empty must not be `""`.
- **Integers:** Integers are written in decimal, without a fraction or an exponent, and lie between 0 and 2147483647 (2³¹ − 1). `line` and `col` are at least 1.

## Records

Each table lists the keys in canonical order.

### `header`

| Key | Type | Presence | Meaning |
| --- | --- | --- | --- |
| `type` | `"header"` | Required | |
| `schema_version` | integer | Required | `0` |
| `analyzer` | object | Required | `name` and `version` of the analyzer, both non-empty strings, in that order |
| `context` | object | Required | The analysis configuration. Keys are defined by the analyzer; values are strings, booleans, or arrays of strings |

- Readers check `schema_version` before anything else in the header, so an unknown version is reported as such and not as a missing key.
- The core shows `context` to the user but does not interpret it. This lets each analyzer describe its configuration without the core containing language-specific code.
- `context` holds no timestamps, host names, user names, or absolute paths. A VCS revision may appear only when the working tree matches it exactly.

### `node`

| Key | Type | Presence | Meaning |
| --- | --- | --- | --- |
| `type` | `"node"` | Required | |
| `id` | string | Required | Non-empty and unique in the stream. The core compares IDs bytewise and does not interpret them |
| `kind` | string | Required | `package`, `type`, `interface`, `function`, or `method` |
| `name` | string | Required | Non-empty display name |
| `parent` | string | Required except for packages; absent for packages | The ID of the containing node |
| `external` | `true` | Optional | The node lies outside the analyzed code |
| `dir` | string | Required for packages that are not external; absent otherwise | The package's directory. The core groups packages by directory from this field |
| `loc` | [location](#locations) | Required for types, interfaces, functions, and methods that are not external; absent otherwise | The position of the declaration's name |

- **Containment:** The parent of a type, interface, or function is a package. The parent of a method is a type or an interface. The containment tree is therefore at most three levels deep and cannot contain a cycle.
- `interface` is a separate kind from `type` because a call to an interface method does not identify the code that runs.
- A node and its parent are either both external or both not external.
- External nodes have no `dir` or `loc`. Their files lie outside the root, at machine-specific paths.
- Files are not nodes. Every declaration carries its file in `loc`.

### `edge`

| Key | Type | Presence | Meaning |
| --- | --- | --- | --- |
| `type` | `"edge"` | Required | |
| `kind` | string | Required | `imports` or `calls` |
| `source` | string | Required | The ID of the node the relationship starts at |
| `target` | string | Required unless `certainty` is `unresolved`; absent then | The ID of the node the relationship points to |
| `certainty` | string | Required | `established` or `unresolved` |
| `sites` | array of [locations](#locations) | Required | Every place in the source that supports the edge. At least one, no two equal |

- **`imports`:** The source and the target are packages, and the certainty is `established`.
- **`calls`:** The source is a function, a method, or a package (for calls in package-level initializers). The target, when present, is a function or a method.
- No edge starts at an external node.
- An edge is identified by (`kind`, `source`, `target`) and appears at most once. Every occurrence of the relationship is one of its sites. An unresolved edge has no target, so all unresolved calls made by one declaration form a single edge.
- Analyzers never emit edges between collapsed groups. The core derives those from the edges of their descendants.

Certainty has three values. v0 accepts only the first two.

| Value | Meaning |
| --- | --- |
| `established` | A fact of the source under the recorded configuration, proven by the type checker. |
| `unresolved` | The relationship exists, but its target cannot be named. |
| `inferred` | Reserved for approximations, such as candidate implementations of an interface method. Rejected in v0, because nothing produces it yet. |

There are no numeric confidence scores. Evidence observed at run time, if it is ever added, gets its own value and is never folded into these.

### `diagnostic`

| Key | Type | Presence | Meaning |
| --- | --- | --- | --- |
| `type` | `"diagnostic"` | Required | |
| `severity` | string | Required | `error` or `warning` |
| `message` | string | Required | Non-empty. Contains no absolute paths |
| `loc` | [location](#locations) | Optional | Where the problem is, when it is known and inside the root |

- **`error`:** Part of the source could not be loaded or type-checked, so the graph lacks whatever that part would have contributed. A snapshot with error diagnostics is valid, but the viewer shows that the analysis is incomplete.
- **`warning`:** The graph is complete for the recorded configuration, but something deserves attention, such as files left out because the configuration excludes them.
- In a diagnostic's `loc`, `line` and `col` may be omitted when they are unknown. `col` may appear only together with `line`.
- The core cannot check `message` for paths. Keeping absolute paths out of it is the analyzer's obligation, enforced by the analyzer's tests.

### `complete`

| Key | Type | Presence | Meaning |
| --- | --- | --- | --- |
| `type` | `"complete"` | Required | |
| `nodes` | integer | Required | The number of `node` records |
| `edges` | integer | Required | The number of `edge` records |
| `diagnostics` | integer | Required | The number of `diagnostic` records |

### Locations

A location is an object with these keys:

| Key | Type | Presence | Meaning |
| --- | --- | --- | --- |
| `file` | string | Required | The file's path |
| `line` | integer | Required, except in diagnostics | 1-based line number |
| `col` | integer | Required, except in diagnostics | 1-based column, counted in bytes, not characters |

`file` and `dir` are paths relative to the analyzed root directory:

- Segments are separated by `/`. No segment is empty, `.`, or `..`, and the path does not start with `/`.
- `dir` is `.` for the root directory itself.
- Snapshots never contain absolute paths.

## Canonical Form

The same input and configuration produce byte-identical output. Writers:

- write keys in the order of the tables above, and the keys of `header.context` in bytewise order;
- write no whitespace outside strings;
- sort nodes by `id`;
- sort edges by (`source`, `kind`, `target`), with an absent target first;
- sort sites by (`file`, `line`, `col`);
- sort diagnostics by (`file`, `line`, `col`, `severity`, `message`), with absent values first, and drop exact duplicates;
- compare strings bytewise and integers numerically.

How strings are escaped is the writer's choice, as long as it does not vary between runs.

Readers do not check the canonical form: key order, whitespace, and sort order are not validated. The analyzer's golden tests check them.

## Validation

The core rejects a stream that breaks any rule in this document. It stops at the first violation it finds, and reports the 1-based line number and the name of the broken rule:

| Rule | Rejected |
| --- | --- |
| `invalid-utf8` | A line that is not valid UTF-8 |
| `empty-line` | An empty line |
| `limit-exceeded` | A line length, record count, stream size, or nesting depth over its [limit](#limits) |
| `invalid-json` | A line that is not exactly one JSON object |
| `missing-header` | A first line that is not a `header` |
| `unsupported-version` | A `schema_version` other than `0` |
| `record-order` | A record out of order, a second `header`, or a line after `complete` |
| `truncated` | A stream that ends before `complete`, or whose last line has no line feed |
| `unknown-record-type` | A record whose `type` is missing or is not one of the five record types |
| `unknown-key` | A key that the record's table does not list |
| `duplicate-key` | A key that appears twice in one object |
| `missing-key` | A required key that is absent, including `line` when `col` is present |
| `forbidden-key` | A key that must be absent in this record, such as `parent` on a package or `target` on an `unresolved` edge |
| `wrong-type` | A value of the wrong JSON type, including `null` |
| `invalid-string` | A string that is not valid UTF-8 after unescaping, that contains U+0000, or that is empty where a non-empty string is required |
| `invalid-integer` | A number with a fraction or an exponent, or outside its range |
| `invalid-value` | A `kind`, `certainty`, or `severity` that v0 does not accept, a `certainty` that the edge's kind does not allow, `"external": false`, or an empty `sites` |
| `invalid-path` | A `file` or `dir` that breaks the rules for [paths](#locations) |
| `duplicate-node` | A node with the ID of an earlier node |
| `duplicate-edge` | An edge with the (`kind`, `source`, `target`) of an earlier edge |
| `duplicate-site` | Two equal sites in one edge |
| `unknown-reference` | A `parent`, `source`, or `target` that names no node |
| `reference-kind` | A `parent`, `source`, or `target` that names a node of a kind the rules above do not allow |
| `external-mismatch` | A node whose `external` differs from its parent's, or an edge that starts at an external node |
| `count-mismatch` | A count in `complete` that differs from the number of records |

- A reference error is reported on the line of the record that contains the reference.
- A count mismatch is reported on the line of `complete`.
- A truncated stream is reported on the line where it ends: the line without a line feed, or the line after the last one.
- When a stream breaks several rules, which one a reader finds first is not specified beyond the order given for the [header](#header). Each invalid sample in the fixtures therefore breaks exactly one rule.
- `fixtures/snapshots/invalid/manifest.json` lists every invalid sample by `file`, with the `rule` that a reader must report and the 1-based `line` of the violation. For `limit-exceeded` samples it also gives the reader `limits` (`line_length`, `records`, `stream_size`, `nesting_depth`) under which the sample is read.
- `fixtures/snapshots/valid` and `fixtures/snapshots/golden` hold streams that every reader must accept.

## Limits

The same limits apply to an analyzer's output and to a saved snapshot. They are parameters of the reader, so tests can exceed small limits without large fixtures. The defaults below were checked against the snapshots of two real projects, which stay far below them ([initial-plan.md §9](initial-plan.md#9-implementation-sequence) gives the measurements). Design Phase 3 checked them again against snapshots of the same two projects with `calls` edges: the longest line is 79,159 bytes of 16 MiB, the most records are 32,085 of 4,000,000, the largest stream is 9,718,452 bytes of 1 GiB, and the nesting depth is 3 of 8. Design Phase 4 checked them against the largest streams of its measurements, which are those of the Go distribution's module `cmd`: the longest line is 144,601 bytes of 16 MiB (0.86 %), the most records are 104,986 of 4,000,000 (2.6 %), the largest stream is 30,938,788 bytes of 1 GiB (2.9 %), and the nesting depth is 3 of 8. The defaults stay as they are.

| Limit | Default |
| --- | --- |
| Line length, excluding the line feed | 16 MiB |
| Records | 4,000,000 |
| Stream size | 1 GiB |
| Nesting depth of arrays and objects | 8 |

- Valid records nest at most three levels deep: a record, `sites`, and a site. A line within the length limit can still nest deeply enough to overflow the stack of a recursive parser, so readers check the depth before parsing a line.
- `sites` has no limit of its own, so the line length limit is also the limit on the sites of one edge. If a real project exceeds it, the limit is raised, or a contract change caps the sites and records how many were dropped. The most sites on one edge in the real snapshots is 1,213, a `calls` edge of 79,159 bytes, so no cap is needed for them.
- How much of the analyzer's stderr the core keeps is the core's own policy, not part of this contract.

## Analyzer Conventions

The keys of `context`, the form of node IDs, and the positions reported in `loc` and `sites` are each analyzer's own conventions. The core does not depend on them. Those of the Go analyzer are defined in [go-analyzer.md](go-analyzer.md).

## Snapshots Kept Outside the Repository

A snapshot is a derived artifact. Its source of truth is the source code, so a snapshot that a user keeps (a file saved with `yggdra scan --output`, or one written by `yggdra open --output`) is a cache that can be made again. While `schema_version` is `0`, a release of the 0.x series makes this promise, and no more:

- A release reads the snapshots that the same release wrote.
- A snapshot of `schema_version` `0` that another release wrote may be read, or may be rejected. Version 0 has no compatibility promise, so a release may change a record, a key, or a rule. When it rejects a snapshot, it names the line and the rule, as for any invalid stream.
- Nothing converts an old snapshot. The remedy is to scan the source again.
- `analyzer.version` in the header names the release of the analyzer that wrote the snapshot. The release's number is the content of the file `VERSION` at the root of the repository ([development.md](development.md#version)).
- The version becomes `1` when compatibility is first promised. Comparing the snapshots of two commits needs that promise, so the version becomes `1` before that comparison is built.

## Example

The Go analyzer's output for a module `example.com/app` with two packages and one type error:

```jsonl
{"type":"header","schema_version":0,"analyzer":{"name":"go","version":"0.1.0"},"context":{"build_tags":[],"cgo_enabled":false,"downloads":false,"go_version":"go1.27.1","goarch":"amd64","goos":"linux","module":"example.com/app"}}
{"type":"node","id":"go:example.com/app/handler","kind":"package","name":"handler","dir":"handler"}
{"type":"node","id":"go:example.com/app/handler#GetUser","kind":"function","name":"GetUser","parent":"go:example.com/app/handler","loc":{"file":"handler/user.go","line":42,"col":6}}
{"type":"node","id":"go:example.com/app/service","kind":"package","name":"service","dir":"service"}
{"type":"node","id":"go:example.com/app/service#Store","kind":"interface","name":"Store","parent":"go:example.com/app/service","loc":{"file":"service/store.go","line":9,"col":6}}
{"type":"node","id":"go:example.com/app/service#Store.Find","kind":"method","name":"Find","parent":"go:example.com/app/service#Store","loc":{"file":"service/store.go","line":10,"col":2}}
{"type":"node","id":"go:fmt","kind":"package","name":"fmt","external":true}
{"type":"edge","kind":"imports","source":"go:example.com/app/handler","target":"go:example.com/app/service","certainty":"established","sites":[{"file":"handler/user.go","line":6,"col":2}]}
{"type":"edge","kind":"imports","source":"go:example.com/app/handler","target":"go:fmt","certainty":"established","sites":[{"file":"handler/user.go","line":4,"col":2}]}
{"type":"edge","kind":"calls","source":"go:example.com/app/handler#GetUser","certainty":"unresolved","sites":[{"file":"handler/user.go","line":51,"col":20}]}
{"type":"edge","kind":"calls","source":"go:example.com/app/handler#GetUser","target":"go:example.com/app/service#Store.Find","certainty":"established","sites":[{"file":"handler/user.go","line":43,"col":18}]}
{"type":"diagnostic","severity":"error","message":"undefined: Cache","loc":{"file":"service/store.go","line":20,"col":9}}
{"type":"complete","nodes":6,"edges":4,"diagnostics":1}
```

## Rationale

- **Unknown keys are rejected.** v0 has no compatibility promise, and every change updates the analyzer and the core together, so tolerating unknown keys would buy nothing. Rejecting them catches misspelled keys and a producer and consumer that have drifted apart. `header.context` is the one place an analyzer extends the format. Whether to keep rejecting, or to add a general extension mechanism, is decided when the version becomes `1`.
- **Rules have names.** A validator that rejects an invalid sample for the wrong reason must fail its tests. Each sample therefore states the rule it breaks, and the names are part of this contract.
- **One encoding per meaning.** Absent fields are omitted, `null` and `"external": false` are never written, and the core saves the analyzer's bytes unchanged. Equal inputs therefore give equal bytes, and golden tests can compare output byte for byte.
- **Sites are not capped.** Every displayed relationship keeps all of its evidence. The line length limit protects the reader instead, until measurements of real projects show whether a cap is needed.
