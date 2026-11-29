package main

import (
	"bufio"
	"cmp"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"slices"
	"strings"
)

// The contract's vocabulary (docs/contract.md).
const (
	schemaVersion = 0

	kindPackage   = "package"
	kindType      = "type"
	kindInterface = "interface"
	kindFunction  = "function"
	kindMethod    = "method"

	edgeImports = "imports"
	edgeCalls   = "calls"

	certaintyEstablished = "established"
	certaintyUnresolved  = "unresolved"

	severityError   = "error"
	severityWarning = "warning"

	maxInteger = 1<<31 - 1
)

// The record types below list their fields in the canonical key order of the
// contract, and encoding/json writes struct fields in that order. Fields the
// contract marks as optional use omitempty. The Type field of every record is
// set by writeStream.

type header struct {
	Type          string       `json:"type"`
	SchemaVersion int          `json:"schema_version"`
	Analyzer      analyzerInfo `json:"analyzer"`
	Context       goContext    `json:"context"`
}

type analyzerInfo struct {
	Name    string `json:"name"`
	Version string `json:"version"`
}

// goContext lists the keys of header.context in bytewise order, which is the
// canonical order. BuildTags is never nil: a nil slice is written as null.
type goContext struct {
	BuildTags  []string `json:"build_tags"`
	CgoEnabled bool     `json:"cgo_enabled"`
	Downloads  bool     `json:"downloads"`
	GoVersion  string   `json:"go_version"`
	GOARCH     string   `json:"goarch"`
	GOOS       string   `json:"goos"`
	Module     string   `json:"module"`
}

type node struct {
	Type     string    `json:"type"`
	ID       string    `json:"id"`
	Kind     string    `json:"kind"`
	Name     string    `json:"name"`
	Parent   string    `json:"parent,omitempty"`
	External bool      `json:"external,omitempty"`
	Dir      string    `json:"dir,omitempty"`
	Loc      *location `json:"loc,omitempty"`
}

type edge struct {
	Type      string     `json:"type"`
	Kind      string     `json:"kind"`
	Source    string     `json:"source"`
	Target    string     `json:"target,omitempty"`
	Certainty string     `json:"certainty"`
	Sites     []location `json:"sites"`
}

type diagnostic struct {
	Type     string    `json:"type"`
	Severity string    `json:"severity"`
	Message  string    `json:"message"`
	Loc      *location `json:"loc,omitempty"`
}

// location is a position. A zero Line or Col is absent, which the contract
// allows only in the loc of a diagnostic.
type location struct {
	File string `json:"file"`
	Line int    `json:"line,omitempty"`
	Col  int    `json:"col,omitempty"`
}

type complete struct {
	Type        string `json:"type"`
	Nodes       int    `json:"nodes"`
	Edges       int    `json:"edges"`
	Diagnostics int    `json:"diagnostics"`
}

// graph is what an analysis produces, in any order and with duplicates.
// writeStream puts it into canonical form.
type graph struct {
	Nodes       []node
	Edges       []edge
	Diagnostics []diagnostic
}

// writeStream writes the record stream of h and g to w in the canonical form
// of the contract. It builds and checks the whole stream first: a graph that
// breaks a contract rule is an error, and nothing is written. Only the
// writes themselves can fail after that.
//
// The caller's slices are not modified. The Type fields are set here.
func writeStream(w io.Writer, h header, g graph) error {
	h, g = sanitized(h, g)
	slices.SortStableFunc(g.Nodes, func(a, b node) int { return strings.Compare(a.ID, b.ID) })
	edges, err := canonicalEdges(g.Edges)
	if err != nil {
		return fmt.Errorf("internal error: %w", err)
	}
	g.Edges = edges
	g.Diagnostics = canonicalDiagnostics(g.Diagnostics)
	if err := checkStream(h, g); err != nil {
		return fmt.Errorf("internal error: %w", err)
	}

	bw := bufio.NewWriter(w)
	enc := json.NewEncoder(bw)
	enc.SetEscapeHTML(false)
	// Encode appends the line feed that ends every record.
	var records []any
	records = append(records, h)
	for _, n := range g.Nodes {
		records = append(records, n)
	}
	for _, e := range g.Edges {
		records = append(records, e)
	}
	for _, d := range g.Diagnostics {
		records = append(records, d)
	}
	records = append(records, complete{
		Type:        "complete",
		Nodes:       len(g.Nodes),
		Edges:       len(g.Edges),
		Diagnostics: len(g.Diagnostics),
	})
	for _, r := range records {
		if err := enc.Encode(r); err != nil {
			return fmt.Errorf("cannot write the stream: %w", err)
		}
	}
	if err := bw.Flush(); err != nil {
		return fmt.Errorf("cannot write the stream: %w", err)
	}
	return nil
}

// cleanString replaces every byte that is not valid UTF-8 and every U+0000
// with U+FFFD, so that the string is valid in the contract.
func cleanString(s string) string {
	s = strings.ToValidUTF8(s, "�")
	return strings.ReplaceAll(s, "\x00", "�")
}

func cleanLocation(l *location) *location {
	if l == nil {
		return nil
	}
	return &location{File: cleanString(l.File), Line: l.Line, Col: l.Col}
}

// sanitized returns copies of h and g in which every string is valid and the
// Type fields are set. Sorting needs valid strings, because the contract
// compares what a reader sees.
func sanitized(h header, g graph) (header, graph) {
	h.Type = "header"
	h.Analyzer.Name = cleanString(h.Analyzer.Name)
	h.Analyzer.Version = cleanString(h.Analyzer.Version)
	tags := make([]string, len(h.Context.BuildTags))
	for i, t := range h.Context.BuildTags {
		tags[i] = cleanString(t)
	}
	h.Context.BuildTags = tags
	h.Context.GoVersion = cleanString(h.Context.GoVersion)
	h.Context.GOARCH = cleanString(h.Context.GOARCH)
	h.Context.GOOS = cleanString(h.Context.GOOS)
	h.Context.Module = cleanString(h.Context.Module)

	nodes := make([]node, len(g.Nodes))
	for i, n := range g.Nodes {
		nodes[i] = node{
			Type:     "node",
			ID:       cleanString(n.ID),
			Kind:     cleanString(n.Kind),
			Name:     cleanString(n.Name),
			Parent:   cleanString(n.Parent),
			External: n.External,
			Dir:      cleanString(n.Dir),
			Loc:      cleanLocation(n.Loc),
		}
	}
	edges := make([]edge, len(g.Edges))
	for i, e := range g.Edges {
		sites := make([]location, len(e.Sites))
		for j, s := range e.Sites {
			sites[j] = *cleanLocation(&s)
		}
		edges[i] = edge{
			Type:      "edge",
			Kind:      cleanString(e.Kind),
			Source:    cleanString(e.Source),
			Target:    cleanString(e.Target),
			Certainty: cleanString(e.Certainty),
			Sites:     sites,
		}
	}
	diagnostics := make([]diagnostic, len(g.Diagnostics))
	for i, d := range g.Diagnostics {
		diagnostics[i] = diagnostic{
			Type:     "diagnostic",
			Severity: cleanString(d.Severity),
			Message:  cleanString(d.Message),
			Loc:      cleanLocation(d.Loc),
		}
	}
	return h, graph{Nodes: nodes, Edges: edges, Diagnostics: diagnostics}
}

func compareLocations(a, b location) int {
	return cmp.Or(
		strings.Compare(a.File, b.File),
		cmp.Compare(a.Line, b.Line),
		cmp.Compare(a.Col, b.Col),
	)
}

// canonicalEdges merges edges with equal (kind, source, target) into one that
// has all their sites, without duplicates and sorted, and sorts the edges by
// (source, kind, target). An absent target is the empty string, which sorts
// first.
func canonicalEdges(edges []edge) ([]edge, error) {
	slices.SortStableFunc(edges, func(a, b edge) int {
		return cmp.Or(
			strings.Compare(a.Source, b.Source),
			strings.Compare(a.Kind, b.Kind),
			strings.Compare(a.Target, b.Target),
		)
	})
	merged := make([]edge, 0, len(edges))
	for _, e := range edges {
		if n := len(merged); n > 0 {
			last := &merged[n-1]
			if last.Source == e.Source && last.Kind == e.Kind && last.Target == e.Target {
				if last.Certainty != e.Certainty {
					return nil, fmt.Errorf("edge %s %s -> %s has two certainties: %q and %q",
						e.Kind, e.Source, e.Target, last.Certainty, e.Certainty)
				}
				last.Sites = append(last.Sites, e.Sites...)
				continue
			}
		}
		merged = append(merged, e)
	}
	for i := range merged {
		sites := merged[i].Sites
		slices.SortStableFunc(sites, compareLocations)
		merged[i].Sites = slices.Compact(sites)
	}
	return merged, nil
}

// canonicalDiagnostics sorts diagnostics by (file, line, col, severity,
// message) and drops exact duplicates. A diagnostic without a loc has an empty
// file, and an absent line or col is 0, so absent values sort first.
func canonicalDiagnostics(diagnostics []diagnostic) []diagnostic {
	locOf := func(d diagnostic) location {
		if d.Loc == nil {
			return location{}
		}
		return *d.Loc
	}
	slices.SortStableFunc(diagnostics, func(a, b diagnostic) int {
		return cmp.Or(
			compareLocations(locOf(a), locOf(b)),
			strings.Compare(a.Severity, b.Severity),
			strings.Compare(a.Message, b.Message),
		)
	})
	return slices.CompactFunc(diagnostics, func(a, b diagnostic) bool {
		return a.Severity == b.Severity && a.Message == b.Message && locOf(a) == locOf(b) &&
			(a.Loc == nil) == (b.Loc == nil)
	})
}

// validPath reports whether p is a path of the contract: segments separated by
// '/', none of them empty, '.', or '..', and no leading '/'. A dir may also be
// the single segment ".", which stands for the root.
func validPath(p string, isDir bool) bool {
	if isDir && p == "." {
		return true
	}
	if p == "" || p[0] == '/' {
		return false
	}
	for _, seg := range strings.Split(p, "/") {
		if seg == "" || seg == "." || seg == ".." {
			return false
		}
	}
	return true
}

// checkLocation checks a location against the contract. A position is
// required everywhere except in the loc of a diagnostic.
func checkLocation(l *location, positionRequired bool) error {
	if !validPath(l.File, false) {
		return fmt.Errorf("invalid path %q", l.File)
	}
	if l.Line < 0 || l.Line > maxInteger || l.Col < 0 || l.Col > maxInteger {
		return fmt.Errorf("%s: line %d or col %d is out of range", l.File, l.Line, l.Col)
	}
	if positionRequired && (l.Line < 1 || l.Col < 1) {
		return fmt.Errorf("%s: line %d and col %d must both be at least 1", l.File, l.Line, l.Col)
	}
	if l.Col != 0 && l.Line == 0 {
		return fmt.Errorf("%s: col %d without a line", l.File, l.Col)
	}
	return nil
}

// checkStream checks the sorted and merged stream against the rules of the
// contract that a writer can break. The core validates every stream again;
// this check keeps an analyzer bug from reaching it as a rejected snapshot.
func checkStream(h header, g graph) error {
	if h.SchemaVersion != schemaVersion {
		return fmt.Errorf("schema_version is %d, not %d", h.SchemaVersion, schemaVersion)
	}
	if h.Analyzer.Name == "" || h.Analyzer.Version == "" {
		return errors.New("the analyzer name and version must not be empty")
	}

	byID := make(map[string]*node, len(g.Nodes))
	for i := range g.Nodes {
		n := &g.Nodes[i]
		if n.ID == "" {
			return errors.New("a node has an empty id")
		}
		if _, dup := byID[n.ID]; dup {
			return fmt.Errorf("duplicate node id %q", n.ID)
		}
		byID[n.ID] = n
		if err := checkNode(n); err != nil {
			return fmt.Errorf("node %q: %w", n.ID, err)
		}
	}
	for i := range g.Nodes {
		n := &g.Nodes[i]
		if n.Kind == kindPackage {
			continue
		}
		parent, ok := byID[n.Parent]
		if !ok {
			return fmt.Errorf("node %q: parent %q names no node", n.ID, n.Parent)
		}
		if n.Kind == kindMethod {
			if parent.Kind != kindType && parent.Kind != kindInterface {
				return fmt.Errorf("node %q: the parent of a method must be a type or an interface, not a %s", n.ID, parent.Kind)
			}
		} else if parent.Kind != kindPackage {
			return fmt.Errorf("node %q: the parent of a %s must be a package, not a %s", n.ID, n.Kind, parent.Kind)
		}
		if parent.External != n.External {
			return fmt.Errorf("node %q: external differs from its parent's", n.ID)
		}
	}

	for _, e := range g.Edges {
		if err := checkEdge(e, byID); err != nil {
			return fmt.Errorf("edge %s %q -> %q: %w", e.Kind, e.Source, e.Target, err)
		}
	}

	for _, d := range g.Diagnostics {
		if d.Severity != severityError && d.Severity != severityWarning {
			return fmt.Errorf("diagnostic %q: invalid severity %q", d.Message, d.Severity)
		}
		if d.Message == "" {
			return errors.New("a diagnostic has an empty message")
		}
		if d.Loc != nil {
			if err := checkLocation(d.Loc, false); err != nil {
				return fmt.Errorf("diagnostic %q: %w", d.Message, err)
			}
		}
	}
	return nil
}

func checkNode(n *node) error {
	switch n.Kind {
	case kindPackage, kindType, kindInterface, kindFunction, kindMethod:
	default:
		return fmt.Errorf("invalid kind %q", n.Kind)
	}
	if n.Name == "" {
		return errors.New("empty name")
	}
	if n.Kind == kindPackage {
		if n.Parent != "" {
			return errors.New("a package has no parent")
		}
		if n.Loc != nil {
			return errors.New("a package has no loc")
		}
		switch {
		case n.External && n.Dir != "":
			return errors.New("an external package has no dir")
		case !n.External && !validPath(n.Dir, true):
			return fmt.Errorf("invalid dir %q", n.Dir)
		}
		return nil
	}
	if n.Parent == "" {
		return errors.New("missing parent")
	}
	if n.Dir != "" {
		return errors.New("only a package has a dir")
	}
	switch {
	case n.External && n.Loc != nil:
		return errors.New("an external node has no loc")
	case !n.External && n.Loc == nil:
		return errors.New("missing loc")
	case n.Loc != nil:
		return checkLocation(n.Loc, true)
	}
	return nil
}

func checkEdge(e edge, byID map[string]*node) error {
	if e.Kind != edgeImports && e.Kind != edgeCalls {
		return fmt.Errorf("invalid kind %q", e.Kind)
	}
	source, ok := byID[e.Source]
	if !ok {
		return errors.New("the source names no node")
	}
	if source.External {
		return errors.New("an edge cannot start at an external node")
	}
	switch e.Certainty {
	case certaintyEstablished:
		if e.Target == "" {
			return errors.New("an established edge needs a target")
		}
	case certaintyUnresolved:
		if e.Target != "" {
			return errors.New("an unresolved edge has no target")
		}
	default:
		return fmt.Errorf("invalid certainty %q", e.Certainty)
	}

	var target *node
	if e.Target != "" {
		if target, ok = byID[e.Target]; !ok {
			return errors.New("the target names no node")
		}
	}
	switch e.Kind {
	case edgeImports:
		if e.Certainty != certaintyEstablished {
			return errors.New("an import is established")
		}
		if source.Kind != kindPackage || target.Kind != kindPackage {
			return errors.New("an import connects two packages")
		}
	case edgeCalls:
		if source.Kind != kindFunction && source.Kind != kindMethod && source.Kind != kindPackage {
			return fmt.Errorf("a call cannot start at a %s", source.Kind)
		}
		if target != nil && target.Kind != kindFunction && target.Kind != kindMethod {
			return fmt.Errorf("a call cannot target a %s", target.Kind)
		}
	}

	if len(e.Sites) == 0 {
		return errors.New("no sites")
	}
	for i := range e.Sites {
		if err := checkLocation(&e.Sites[i], true); err != nil {
			return err
		}
	}
	return nil
}
