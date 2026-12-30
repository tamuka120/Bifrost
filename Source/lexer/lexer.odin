// lexer.odin
// Single-pass UTF-8 tokenizer for Bifrost SDL files.
//
// Converts a raw UTF-8 source string into a flat []Token slice so the parser
// can look ahead arbitrarily by indexing into the slice. Every Token.text is a
// zero-copy slice into `src`, avoiding per-token string allocations.
package lexer

import "core:unicode/utf8"
import "../ast"

// Lexer tracks the current byte offset and 1-based line/column position
// while scanning an SDL source string.
Lexer :: struct {
	src:    string, // Complete UTF-8 SDL source buffer
	file:   string, // File path embedded in each Token's Source_Loc
	cursor: int,    // Current byte offset into `src`
	line:   int,    // 1-based current line number
	col:    int,    // 1-based current column number (in runes)
}

// init resets `lex` to the beginning of `src` (line 1, column 1).
// `file` is only used for error reporting; this procedure does not read disk.
init :: proc(lex: ^Lexer, src: string, file: string) {
	lex.src    = src
	lex.file   = file
	lex.cursor = 0
	lex.line   = 1
	lex.col    = 1
}

// tokenize scans the entire `src` buffer in one pass and returns a slice of
// tokens allocated from `allocator`, ending with a .EOF token.
// `src` must remain valid for as long as the returned tokens are used.
tokenize :: proc(src: string, file: string, allocator := context.allocator) -> []Token {
	lex: Lexer
	init(&lex, src, file)

	tokens := make([dynamic]Token, allocator)
	for {
		token := next_token(&lex)
		append(&tokens, token)
		if token.kind == .EOF do break
	}
	return tokens[:]
}

// next_token skips any leading whitespace or `//` line comments, then scans
// and returns the next Token from `lex`. Returns .EOF once `src` is exhausted
// and .Invalid for unrecognized characters or unterminated string literals.
next_token :: proc(lex: ^Lexer) -> Token {
	skip_trivia(lex)

	loc := ast.Source_Loc{file = lex.file, line = lex.line, col = lex.col}
	if lex.cursor >= len(lex.src) {
		return Token{kind = .EOF, loc = loc}
	}

	start        := lex.cursor
	current_rune := advance(lex)

	switch current_rune {
	case '{': return Token{.LBrace,    lex.src[start:lex.cursor], loc}
	case '}': return Token{.RBrace,    lex.src[start:lex.cursor], loc}
	case '(': return Token{.LParen,    lex.src[start:lex.cursor], loc}
	case ')': return Token{.RParen,    lex.src[start:lex.cursor], loc}
	case '[': return Token{.LBracket,  lex.src[start:lex.cursor], loc}
	case ']': return Token{.RBracket,  lex.src[start:lex.cursor], loc}
	case '^': return Token{.Caret,     lex.src[start:lex.cursor], loc}
	case ',': return Token{.Comma,     lex.src[start:lex.cursor], loc}
	case ':': return Token{.Colon,     lex.src[start:lex.cursor], loc}
	case ';': return Token{.Semicolon, lex.src[start:lex.cursor], loc}
	case '=': return Token{.Equals,    lex.src[start:lex.cursor], loc}

	case '"':
		return scan_string(lex, start, loc)

	case '-':
		if peek(lex) == '>' {
			advance(lex)
			return Token{.Arrow, lex.src[start:lex.cursor], loc}
		}
		if is_digit(peek(lex)) {
			return scan_number(lex, start, loc)
		}

	case:
		if is_digit(current_rune) {
			return scan_number(lex, start, loc)
		}
		if is_ident_start(current_rune) {
			return scan_identifier(lex, start, loc)
		}
	}

	return Token{.Invalid, lex.src[start:lex.cursor], loc}
}

// ---------------------------------------------------------------------------
// Internal scanner helpers
// ---------------------------------------------------------------------------

// peek decodes and returns the next UTF-8 rune at `lex.cursor` without
// advancing the cursor. Returns 0 (NUL) at end-of-input as a safe sentinel.
@(private = "file")
peek :: proc(lex: ^Lexer) -> rune {
	if lex.cursor >= len(lex.src) do return 0
	decoded_rune, _ := utf8.decode_rune_in_string(lex.src[lex.cursor:])
	return decoded_rune
}

// advance consumes one UTF-8 rune at `lex.cursor`, moves the cursor forward
// by its byte width, and updates `line` and `col` (resetting `col` to 1 on
// `\n`). Safe to call at end-of-input (returns 0 without modifying state).
@(private = "file")
advance :: proc(lex: ^Lexer) -> rune {
	if lex.cursor >= len(lex.src) do return 0
	decoded_rune, width := utf8.decode_rune_in_string(lex.src[lex.cursor:])
	lex.cursor += width
	if decoded_rune == '\n' {
		lex.line += 1
		lex.col   = 1
	} else {
		lex.col += 1
	}
	return decoded_rune
}

// skip_trivia advances past ASCII whitespace and `// ... \n` line comments.
// Block comments (`/* ... */`) are not part of the SDL grammar.
@(private = "file")
skip_trivia :: proc(lex: ^Lexer) {
	for lex.cursor < len(lex.src) {
		current_rune := peek(lex)
		switch {
		case current_rune == ' ' || current_rune == '\t' || current_rune == '\r' || current_rune == '\n':
			advance(lex)

		case current_rune == '/' && lex.cursor + 1 < len(lex.src) && lex.src[lex.cursor + 1] == '/':
			for lex.cursor < len(lex.src) && peek(lex) != '\n' {
				advance(lex)
			}

		case:
			return
		}
	}
}

// scan_string consumes characters after an opening `"` up to the closing `"`.
// Supports backslash escapes (`\"`, `\\`) so embedded quotes do not terminate
// the literal early. Returns .String_Literal with outer quotes stripped, or
// .Invalid if end-of-input is reached before a closing quote.
@(private = "file")
scan_string :: proc(lex: ^Lexer, start: int, loc: ast.Source_Loc) -> Token {
	for peek(lex) != '"' && peek(lex) != 0 {
		if peek(lex) == '\\' {
			advance(lex)
			if peek(lex) != 0 {
				advance(lex)
			}
			continue
		}
		advance(lex)
	}
	if peek(lex) != '"' {
		return Token{.Invalid, lex.src[start:lex.cursor], loc}
	}
	advance(lex) // consume closing '"'
	return Token{.String_Literal, lex.src[start + 1 : lex.cursor - 1], loc}
}

// scan_number consumes a contiguous run of ASCII decimal digits and returns
// an .Integer_Literal token.
@(private = "file")
scan_number :: proc(lex: ^Lexer, start: int, loc: ast.Source_Loc) -> Token {
	for is_digit(peek(lex)) {
		advance(lex)
	}
	return Token{.Integer_Literal, lex.src[start:lex.cursor], loc}
}

// scan_identifier consumes an identifier (starting at `start`) and classifies
// it as either a reserved keyword or an .Identifier token.
@(private = "file")
scan_identifier :: proc(lex: ^Lexer, start: int, loc: ast.Source_Loc) -> Token {
	for is_ident_continue(peek(lex)) {
		advance(lex)
	}
	text := lex.src[start:lex.cursor]
	return Token{lookup_keyword(text), text, loc}
}

// is_digit reports whether `current_rune` is an ASCII decimal digit ('0'..'9').
@(private = "file")
is_digit :: proc(current_rune: rune) -> bool {
	return current_rune >= '0' && current_rune <= '9'
}

// is_ident_start reports whether `current_rune` can begin an SDL identifier
// ('_' or ASCII letter).
@(private = "file")
is_ident_start :: proc(current_rune: rune) -> bool {
	return current_rune == '_' || (current_rune >= 'a' && current_rune <= 'z') || (current_rune >= 'A' && current_rune <= 'Z')
}

// is_ident_continue reports whether `current_rune` can appear after the first
// character of an SDL identifier ('_', ASCII letter, or ASCII digit).
@(private = "file")
is_ident_continue :: proc(current_rune: rune) -> bool {
	return is_ident_start(current_rune) || is_digit(current_rune)
}
