#+feature dynamic-literals
// lexer.odin
// Tokenizer (lexer) for the Bifrost SDL language.
//
// Converts a raw UTF-8 string into a flat sequence of Token values.
// All Token.text fields are slices pointing directly into the original source
// buffer — no extra heap allocation is needed per token.
//
// Supported token classes:
//   Identifiers / keywords  (module struct enum proc)
//   Integer literals        (decimal only, e.g. 42)
//   Punctuation             ({ } ( ) [ ] ^ , : ; = ->)
//   Line comments           (// ... \n)   — silently discarded
//   Whitespace              — silently discarded

package main

import types "Types"
import "core:mem"
import "core:unicode/utf8"

// ---------------------------------------------------------------------------
// Token kinds
// ---------------------------------------------------------------------------

Token_Kind :: enum {
    Invalid,
    EOF,

    // Literals
    Identifier,
    Integer_Literal,

    // Punctuation
    LBrace,    // {
    RBrace,    // }
    LParen,    // (
    RParen,    // )
    LBracket,  // [
    RBracket,  // ]
    Caret,     // ^
    Comma,     // ,
    Colon,     // :
    Semicolon, // ;
    Equals,    // =
    Arrow,     // ->

    // Keywords
    Kw_Module,
    Kw_Struct,
    Kw_Enum,
    Kw_Proc,
    Kw_File,
    Kw_Extern,
    Kw_Odin_Import,
    Kw_Cpp_Include,
    Kw_Odin,
    Kw_Cpp,

    // Compound literals
    String_Literal, // double-quoted text;  Token.text holds the content WITHOUT the surrounding quotes
}

Token :: struct {
    kind: Token_Kind,
    text: string,   // slice into the source buffer
    loc:  types.Source_Loc,
}

// ---------------------------------------------------------------------------
// Lexer state
// ---------------------------------------------------------------------------

Lexer :: struct {
    src:    string,
    file:   string,
    cursor: int,
    line:   int,
    col:    int,
}

// lexer_init prepares a Lexer to scan the given source string.
// `file` is the path string embedded in every Source_Loc for error messages;
// it is not read from disk here — the caller is responsible for loading `src`.
// Line and column counters start at 1 to match editor conventions.
lexer_init :: proc(lexer: ^Lexer, src: string, file: string) {
    lexer.src    = src
    lexer.file   = file
    lexer.cursor = 0
    lexer.line   = 1
    lexer.col    = 1
}

// ---------------------------------------------------------------------------
// Internal helpers
// ---------------------------------------------------------------------------

// lexer_peek returns the rune at the current cursor position without
// consuming it or advancing any state.  Returns 0 (NUL) at end-of-input
// so callers can treat it as a sentinel without a separate bounds check.
@(private="file")
lexer_peek :: proc(lexer: ^Lexer) -> rune {
    if lexer.cursor >= len(lexer.src) do return 0
    decoded_rune, _ := utf8.decode_rune_in_string(lexer.src[lexer.cursor:])
    return decoded_rune
}

// lexer_advance consumes and returns the rune at the current cursor.
// The cursor is moved forward by the UTF-8 byte width of the rune.
// Newlines reset `col` to 1 and increment `line`, keeping Source_Loc
// values accurate for multi-line source files.
// Returns 0 (NUL) when already at end-of-input; it is safe to call
// past EOF and the state will remain unchanged.
@(private="file")
lexer_advance :: proc(lexer: ^Lexer) -> rune {
    if lexer.cursor >= len(lexer.src) do return 0
    decoded_rune, byte_width := utf8.decode_rune_in_string(lexer.src[lexer.cursor:])
    lexer.cursor += byte_width
    if decoded_rune == '\n' {
        lexer.line += 1
        lexer.col   = 1
    } else {
        lexer.col += 1
    }
    return decoded_rune
}

// lexer_skip_whitespace_and_comments advances the cursor past any whitespace
// characters (space, tab, CR, LF) and C-style line comments (// ... newline).
// Block comments are not supported by the SDL grammar.
// Called at the start of every lexer_next invocation so that actual tokens
// are never preceded by invisible characters.
// The comment detection checks the next byte directly (lexer.src[cursor+1]) as an
// optimisation — '/' is ASCII so a single-byte check is always safe here.
@(private="file")
lexer_skip_whitespace_and_comments :: proc(lexer: ^Lexer) {
    for lexer.cursor < len(lexer.src) {
        current_rune := lexer_peek(lexer)
        switch {
        case current_rune == ' '  || current_rune == '\t' || current_rune == '\r' || current_rune == '\n':
            lexer_advance(lexer)

        // Line comment: // ...
        case current_rune == '/' && lexer.cursor + 1 < len(lexer.src) && lexer.src[lexer.cursor + 1] == '/':
            for lexer.cursor < len(lexer.src) && lexer_peek(lexer) != '\n' {
                lexer_advance(lexer)
            }

        case:
            return
        }
    }
}

@(private="file")
KEYWORDS := map[string]Token_Kind {
    "module"      = .Kw_Module,
    "struct"      = .Kw_Struct,
    "enum"        = .Kw_Enum,
    "proc"        = .Kw_Proc,
    "file"        = .Kw_File,
    "extern"      = .Kw_Extern,
    "odin_import" = .Kw_Odin_Import,
    "cpp_include" = .Kw_Cpp_Include,
    "odin"        = .Kw_Odin,
    "cpp"         = .Kw_Cpp,
}

// ---------------------------------------------------------------------------
// Public: scan the next token
// ---------------------------------------------------------------------------

// lexer_next returns the next meaningful token from the source, consuming
// the bytes that form it.  Whitespace and comments are silently skipped
// before each token.  The returned Token.text is a zero-copy slice of the
// underlying source buffer, so no allocation takes place per token.
//
// Token recognition priority:
//   1. End-of-file  — returns .EOF without advancing.
//   2. Single-character punctuation  — matched in the outer switch.
//   3. Two-character  ->  arrow  — detected when '-' is seen.
//   4. Double-quoted string literals  — characters between " and ";  Token.text holds
//      the content WITHOUT the surrounding quote characters.  Escape sequences are
//      not supported; the grammar only uses simple identifier-like strings in quotes.
//   5. Decimal integer literals  — any run of ASCII digits.
//   6. Identifiers and keywords  — leading underscore or letter, followed by
//      any mix of letters, digits, and underscores.  After collecting the
//      text the KEYWORDS map is consulted; if the text is a reserved word
//      the appropriate keyword Token_Kind is used instead of .Identifier.
//   7. Unrecognised characters produce a .Invalid token (not a fatal error;
//      the parser will record the problem).
lexer_next :: proc(lexer: ^Lexer) -> Token {
    lexer_skip_whitespace_and_comments(lexer)

    loc := types.Source_Loc{file = lexer.file, line = lexer.line, col = lexer.col}

    if lexer.cursor >= len(lexer.src) {
        return Token{kind = .EOF, loc = loc}
    }

    start        := lexer.cursor
    current_rune := lexer_advance(lexer)

    switch current_rune {
    case '{': return Token{.LBrace,   lexer.src[start:lexer.cursor], loc}
    case '}': return Token{.RBrace,   lexer.src[start:lexer.cursor], loc}
    case '(': return Token{.LParen,   lexer.src[start:lexer.cursor], loc}
    case ')': return Token{.RParen,   lexer.src[start:lexer.cursor], loc}
    case '[': return Token{.LBracket, lexer.src[start:lexer.cursor], loc}
    case ']': return Token{.RBracket, lexer.src[start:lexer.cursor], loc}
    case '^': return Token{.Caret,    lexer.src[start:lexer.cursor], loc}
    case ',': return Token{.Comma,    lexer.src[start:lexer.cursor], loc}
    case ':': return Token{.Colon,    lexer.src[start:lexer.cursor], loc}
    case ';': return Token{.Semicolon,lexer.src[start:lexer.cursor], loc}
    case '=': return Token{.Equals,   lexer.src[start:lexer.cursor], loc}

    case '"':
        // Consume characters until the closing '"' or end-of-input.
        for lexer_peek(lexer) != '"' && lexer_peek(lexer) != 0 {
            lexer_advance(lexer)
        }
        if lexer_peek(lexer) == '"' {
            lexer_advance(lexer) // consume the closing '"'
        }
        // Slice the source excluding the opening and closing quote characters.
        return Token{.String_Literal, lexer.src[start + 1:lexer.cursor - 1], loc}

    case '-':
        if lexer_peek(lexer) == '>' {
            lexer_advance(lexer)
            return Token{.Arrow, lexer.src[start:lexer.cursor], loc}
        }

    case:
        // Integer literal
        if current_rune >= '0' && current_rune <= '9' {
            for lexer_peek(lexer) >= '0' && lexer_peek(lexer) <= '9' {
                lexer_advance(lexer)
            }
            return Token{.Integer_Literal, lexer.src[start:lexer.cursor], loc}
        }

        // Identifier or keyword
        if current_rune == '_' || (current_rune >= 'a' && current_rune <= 'z') || (current_rune >= 'A' && current_rune <= 'Z') {
            for {
                next_rune := lexer_peek(lexer)
                if next_rune == '_' || (next_rune >= 'a' && next_rune <= 'z') || (next_rune >= 'A' && next_rune <= 'Z') || (next_rune >= '0' && next_rune <= '9') {
                    lexer_advance(lexer)
                } else {
                    break
                }
            }
            text := lexer.src[start:lexer.cursor]
            if keyword_kind, found := KEYWORDS[text]; found {
                return Token{keyword_kind, text, loc}
            }
            return Token{.Identifier, text, loc}
        }
    }

    return Token{.Invalid, lexer.src[start:lexer.cursor], loc}
}

// ---------------------------------------------------------------------------
// Tokenize entire source into a slice (useful for look-ahead in parser)
// ---------------------------------------------------------------------------

// tokenize lexes the entire `src` string in one pass and returns all tokens
// (including the terminal .EOF token) as a contiguous slice allocated from
// `allocator`.  The single-pass materialisation means the parser can do
// arbitrary look-ahead by indexing into the slice rather than buffering.
// All Token.text values remain as slices into `src`, so `src` must outlive
// the returned slice.
tokenize :: proc(src: string, file: string, allocator: mem.Allocator) -> []Token {
    lexer: Lexer
    lexer_init(&lexer, src, file)

    tokens := make([dynamic]Token, allocator)
    for {
        token := lexer_next(&lexer)
        append(&tokens, token)
        if token.kind == .EOF do break
    }
    return tokens[:]
}
