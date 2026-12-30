// token.odin
// Token types and reserved-keyword lookup for the Bifrost SDL lexer.
package lexer

import "../ast"

// Token_Kind enumerates every lexical element the SDL scanner can produce.
Token_Kind :: enum {
	Invalid, // Unrecognized character or unterminated string literal
	EOF,     // End of input (always emitted as the final token)

	// Literals and identifiers
	Identifier,      // User-defined name (module, struct, proc, type, etc.)
	Integer_Literal, // Unsigned decimal integer (e.g., 42)
	String_Literal,  // Double-quoted text; `Token.text` excludes the quotes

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

	// Reserved keywords
	Kw_Module,      // module
	Kw_Struct,      // struct
	Kw_Enum,        // enum
	Kw_Proc,        // proc
	Kw_Callback,    // callback
	Kw_Opaque,      // opaque
	Kw_Handle,      // handle
	Kw_Use,         // use
	Kw_File,        // file
	Kw_Extern,      // extern
	Kw_Odin_Import, // odin_import
	Kw_Cpp_Include, // cpp_include
	Kw_Odin,        // odin
	Kw_Cpp,         // cpp
}

// Token represents one scanned lexical unit from an SDL source file.
// `text` is a zero-copy slice pointing directly into the input source string,
// so the source buffer must outlive any Token values referencing it.
Token :: struct {
	kind: Token_Kind,
	text: string,
	loc:  ast.Source_Loc,
}

// lookup_keyword returns the reserved Token_Kind for `text` if it matches an
// SDL keyword, or .Identifier for any other identifier.
lookup_keyword :: proc(text: string) -> Token_Kind {
	switch text {
	case "module":      return .Kw_Module
	case "struct":      return .Kw_Struct
	case "enum":        return .Kw_Enum
	case "proc":        return .Kw_Proc
	case "callback":    return .Kw_Callback
	case "opaque":      return .Kw_Opaque
	case "handle":      return .Kw_Handle
	case "use":         return .Kw_Use
	case "file":        return .Kw_File
	case "extern":      return .Kw_Extern
	case "odin_import": return .Kw_Odin_Import
	case "cpp_include": return .Kw_Cpp_Include
	case "odin":        return .Kw_Odin
	case "cpp":         return .Kw_Cpp
	case:               return .Identifier
	}
}
