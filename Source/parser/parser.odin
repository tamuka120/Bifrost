// parser.odin
// Core state, token-stream navigation, and error reporting for Bifrost's
// recursive-descent SDL parser.
//
// Design overview:
//   - All AST nodes and error strings are allocated from `parser.allocator`
//     (expected to be an arena), so callers free everything in one shot.
//   - Parse errors are non-fatal: `expect` and `record_error` append formatted
//     diagnostics to `parser.errors` and let parsing continue so multiple
//     mistakes can be reported in a single pass.
package parser

import "core:fmt"
import "core:mem"
import "../ast"
import "../lexer"

// Parser holds the token stream, current read position, accumulated error
// messages, and the arena allocator used for all AST allocations.
Parser :: struct {
	tokens:    []lexer.Token,    // Flat token slice ending with .EOF
	cursor:    int,              // Index of the next unread token in `tokens`
	errors:    [dynamic]string,  // Human-readable diagnostics recorded during parsing
	allocator: mem.Allocator,    // Arena allocator backing all AST nodes and errors
}

// init prepares `parser` to parse `tokens`, allocating all AST nodes and error
// strings from `allocator`.
init :: proc(parser: ^Parser, tokens: []lexer.Token, allocator := context.allocator) {
	parser.tokens    = tokens
	parser.cursor    = 0
	parser.errors    = make([dynamic]string, allocator)
	parser.allocator = allocator
}

// ---------------------------------------------------------------------------
// Internal token-stream and diagnostic helpers
// ---------------------------------------------------------------------------

// peek returns the current unread token without advancing `parser.cursor`.
// If the cursor reaches the end of `tokens`, it safely returns the trailing
// .EOF sentinel token so callers never need separate bounds checks.
@(private = "package")
peek :: proc(parser: ^Parser) -> lexer.Token {
	if len(parser.tokens) == 0 {
		return lexer.Token{kind = .EOF}
	}
	if parser.cursor >= len(parser.tokens) {
		return parser.tokens[len(parser.tokens) - 1]
	}
	return parser.tokens[parser.cursor]
}

// advance consumes and returns the current token, moving `parser.cursor`
// forward by one. Once at .EOF, the cursor stops advancing so repeated calls
// continue returning .EOF.
@(private = "package")
advance :: proc(parser: ^Parser) -> lexer.Token {
	current_token := peek(parser)
	if current_token.kind != .EOF {
		parser.cursor += 1
	}
	return current_token
}

// expect verifies that the current token has kind `expected_kind`.
// On match, it consumes and returns the token with `matched = true`.
// On mismatch, it records an error in `parser.errors` and returns the current
// token *without* consuming it so enclosing loops can resynchronize cleanly.
@(private = "package")
expect :: proc(parser: ^Parser, expected_kind: lexer.Token_Kind) -> (token: lexer.Token, matched: bool) {
	current_token := peek(parser)
	if current_token.kind != expected_kind {
		record_error(
			parser,
			current_token.loc,
			"expected %v, got %v ('%s')",
			expected_kind,
			current_token.kind,
			current_token.text,
		)
		return current_token, false
	}
	return advance(parser), true
}

// record_error formats a diagnostic prefixed with "file:line:col: " into
// `parser.allocator` and appends it to `parser.errors`.
@(private = "package")
record_error :: proc(parser: ^Parser, loc: ast.Source_Loc, format_str: string, args: ..any) {
	location_prefix := ast.format_loc(loc, context.temp_allocator)
	message_body    := fmt.aprintf(format_str, ..args, allocator = context.temp_allocator)
	full_message    := fmt.aprintf("%s: %s", location_prefix, message_body, allocator = parser.allocator)
	append(&parser.errors, full_message)
}
