// parser.odin
// Recursive-descent parser for the Bifrost SDL grammar.
//
// The parser consumes a flat []Token slice produced by tokenize() and builds
// a heap-allocated AST whose nodes are all owned by the arena allocator
// passed to parser_init.  This means the caller can free the entire AST in
// one shot by calling free_all on the arena — no per-node cleanup required.
//
// Error handling strategy:
//   Errors are non-fatal by default.  When expect() fails it appends a
//   human-readable message to parser.errors and returns the *current* token rather
//   than aborting.  This lets the parser continue and collect multiple errors
//   in a single pass.  Callers should check len(parser.errors) > 0 after
//   parse_file and abort code generation if any errors were recorded.

package main

import "core:fmt"
import "core:strconv"
import "core:mem"
import types "Types"

// ---------------------------------------------------------------------------
// Parser state
// ---------------------------------------------------------------------------

// Parser holds all mutable state for a single parse pass.
// `tokens`  — the flat token array produced by tokenize(); never modified.
// `cursor`  — index of the next token to be read.
// `errors`  — accumulates diagnostics; non-empty means the parse failed.
// `alloc`   — arena allocator used for every AST node allocation.
Parser :: struct {
    tokens:  []Token,
    cursor:  int,
    errors:  [dynamic]string,
    alloc:   mem.Allocator,
}

// parser_init prepares a Parser to process the given token slice.
// All AST allocations will use `allocator`, which should be an arena.
parser_init :: proc(parser: ^Parser, tokens: []Token, allocator: mem.Allocator) {
    parser.tokens = tokens
    parser.cursor = 0
    parser.errors = make([dynamic]string, allocator)
    parser.alloc  = allocator
}

// ---------------------------------------------------------------------------
// Internal helpers
// ---------------------------------------------------------------------------

// peek returns the current token without consuming it.
// If the cursor is past the end of the token slice (which includes the .EOF
// sentinel) the last token (always .EOF) is returned, making bounds checking
// at call sites unnecessary.
@(private="file")
peek :: proc(parser: ^Parser) -> Token {
    if parser.cursor >= len(parser.tokens) {
        return parser.tokens[len(parser.tokens) - 1]  // EOF token
    }
    return parser.tokens[parser.cursor]
}

// advance consumes and returns the current token, moving the cursor forward.
// When already at .EOF the cursor is not incremented further — repeated
// calls will keep returning the .EOF token safely.
@(private="file")
advance :: proc(parser: ^Parser) -> Token {
    current_token := peek(parser)
    if current_token.kind != .EOF do parser.cursor += 1
    return current_token
}

// expect asserts that the current token has the given kind.
// On success it consumes and returns the token with ok=true.
// On failure it records a diagnostic in parser.errors describing what was found
// vs. what was expected, returns the current (wrong) token with ok=false,
// and does NOT consume the token — this lets the grammar continue trying
// to resynchronise rather than losing a potentially significant token.
@(private="file")
expect :: proc(parser: ^Parser, kind: Token_Kind) -> (Token, bool) {
    current_token := peek(parser)
    if current_token.kind != kind {
        append(&parser.errors, fmt.aprintf(
            "%s:%d:%d: expected %v, got %v ('%s')",
            current_token.loc.file, current_token.loc.line, current_token.loc.col, kind, current_token.kind, current_token.text,
            allocator = parser.alloc,
        ))
        return current_token, false
    }
    return advance(parser), true
}

// ---------------------------------------------------------------------------
// Type parsing
// ---------------------------------------------------------------------------

// parse_type parses a single type expression starting at the current token.
// Types are recursive: a pointer or array type contains another type, handled
// by re-entering parse_type recursively.
//
//   ^T       — pointer: consume '^', then parse inner type
//   []T      — slice:   consume '[', no integer, consume ']', then inner type
//   [N]T     — array:   consume '[', parse int literal N, consume ']', then inner type
//   Identifier — named:   consume identifier, store in .name
//
// An unrecognised leading token records an error and returns a dummy .Named
// node with name "<error>" so that the rest of the parser can continue.
@(private="file")
parse_type :: proc(parser: ^Parser) -> ^types.SDL_Type {
    type_node := new(types.SDL_Type, parser.alloc)
    type_node.loc = peek(parser).loc

    #partial switch peek(parser).kind {

    // Pointer: ^T
    case .Caret:
        advance(parser)
        type_node.kind = .Pointer
        type_node.elem = parse_type(parser)

    // Array or Slice: [N]T  or  []T
    case .LBracket:
        advance(parser)
        if peek(parser).kind == .Integer_Literal {
            literal_token := advance(parser)
            type_node.kind      = .Array
            parsed, _ := strconv.parse_int(literal_token.text)
            type_node.array_len = parsed
        } else {
            type_node.kind = .Slice
        }
        expect(parser, .RBracket)
        type_node.elem = parse_type(parser)

    // Named type
    case .Identifier:
        identifier_token := advance(parser)
        type_node.kind = .Named
        type_node.name = identifier_token.text

    case:
        append(&parser.errors, fmt.aprintf(
            "%s:%d:%d: expected type, got '%s'",
            peek(parser).loc.file, peek(parser).loc.line, peek(parser).loc.col, peek(parser).text,
            allocator = parser.alloc,
        ))
        type_node.kind = .Named
        type_node.name = "<error>"
    }

    return type_node
}

// ---------------------------------------------------------------------------
// Field  (inside struct)
// ---------------------------------------------------------------------------

// parse_field parses one struct member declaration: `name: Type;`
// The semicolon terminator is required; its absence is recorded as an error
// but parsing continues from wherever the cursor currently sits.
@(private="file")
parse_field :: proc(parser: ^Parser) -> types.SDL_Field {
    field: types.SDL_Field
    field.loc = peek(parser).loc

    name_token, _ := expect(parser, .Identifier)
    field.name = name_token.text

    expect(parser, .Colon)
    field.type = parse_type(parser)
    expect(parser, .Semicolon)

    return field
}

// ---------------------------------------------------------------------------
// Struct declaration
// ---------------------------------------------------------------------------

// parse_struct parses one `struct Name { field* }` block.
// Fields are parsed in a loop until the closing '}' or EOF is reached,
// allowing the parser to survive a missing closing brace and keep going.
@(private="file")
parse_struct :: proc(parser: ^Parser) -> ^types.SDL_Struct {
    loc := peek(parser).loc
    expect(parser, .Kw_Struct)

    name_token, _ := expect(parser, .Identifier)
    expect(parser, .LBrace)

    sdl_struct := new(types.SDL_Struct, parser.alloc)
    sdl_struct.loc    = loc
    sdl_struct.name   = name_token.text
    sdl_struct.fields = make([dynamic]types.SDL_Field, parser.alloc)

    for peek(parser).kind != .RBrace && peek(parser).kind != .EOF {
        append(&sdl_struct.fields, parse_field(parser))
    }
    expect(parser, .RBrace)
    return sdl_struct
}

// ---------------------------------------------------------------------------
// Enum declaration
// ---------------------------------------------------------------------------

// parse_enum parses one `enum Name { variant* }` block.
// Each variant is  `Name;`  or  `Name = IntLit;`.
// The optional explicit value is stored in SDL_Variant.value as a Maybe(i64);
// absent values are nil, meaning the emitter should let the target language
// assign the next sequential integer.
@(private="file")
parse_enum :: proc(parser: ^Parser) -> ^types.SDL_Enum {
    loc := peek(parser).loc
    expect(parser, .Kw_Enum)

    name_token, _ := expect(parser, .Identifier)
    expect(parser, .LBrace)

    sdl_enum := new(types.SDL_Enum, parser.alloc)
    sdl_enum.loc      = loc
    sdl_enum.name     = name_token.text
    sdl_enum.variants = make([dynamic]types.SDL_Variant, parser.alloc)

    for peek(parser).kind != .RBrace && peek(parser).kind != .EOF {
        variant: types.SDL_Variant
        variant.loc = peek(parser).loc

        identifier_token, _ := expect(parser, .Identifier)
        variant.name  = identifier_token.text

        if peek(parser).kind == .Equals {
            advance(parser)
            value_token, _ := expect(parser, .Integer_Literal)
            parsed, _ := strconv.parse_int(value_token.text)
            variant.value = i64(parsed)
        }
        expect(parser, .Semicolon)
        append(&sdl_enum.variants, variant)
    }
    expect(parser, .RBrace)
    return sdl_enum
}

// ---------------------------------------------------------------------------
// Proc declaration
// ---------------------------------------------------------------------------

// parse_proc parses one `proc Name(param, ...) -> RetType;` declaration.
// Parameters are comma-separated  `name: Type`  pairs inside parentheses.
// The trailing comma after the last parameter is optional — the loop stops
// when ')' or EOF is encountered.
// The return type after '->' is optional; its absence means void / no return.
@(private="file")
parse_proc :: proc(parser: ^Parser) -> ^types.SDL_Proc {
    loc := peek(parser).loc
    expect(parser, .Kw_Proc)

    name_token, _ := expect(parser, .Identifier)
    expect(parser, .LParen)

    sdl_proc := new(types.SDL_Proc, parser.alloc)
    sdl_proc.loc    = loc
    sdl_proc.name   = name_token.text
    sdl_proc.params = make([dynamic]types.SDL_Param, parser.alloc)

    for peek(parser).kind != .RParen && peek(parser).kind != .EOF {
        param: types.SDL_Param
        param.loc = peek(parser).loc
        identifier_token, _ := expect(parser, .Identifier)
        param.name = identifier_token.text
        expect(parser, .Colon)
        param.type = parse_type(parser)
        append(&sdl_proc.params, param)

        if peek(parser).kind == .Comma do advance(parser)
    }
    expect(parser, .RParen)

    if peek(parser).kind == .Arrow {
        advance(parser)
        sdl_proc.ret = parse_type(parser)
    }
    expect(parser, .Semicolon)
    return sdl_proc
}

// ---------------------------------------------------------------------------
// File block declaration
// ---------------------------------------------------------------------------

// parse_file_block parses one `file "Name" { (struct|enum|proc)* }` block.
// The quoted string literal following 'file' becomes the output file name for
// this block.  All declarations inside the block are parsed using the same
// parse_struct, parse_enum, and parse_proc helpers used elsewhere.
// Unknown keywords inside the body record an error and consume one token
// (panic-mode error recovery) before attempting to continue.
@(private = "file")
parse_file_block :: proc(parser: ^Parser) -> ^types.SDL_File_Block {
    loc := peek(parser).loc
    expect(parser, .Kw_File)

    name_token, _ := expect(parser, .String_Literal)
    expect(parser, .LBrace)

    file_block := new(types.SDL_File_Block, parser.alloc)
    file_block.loc     = loc
    file_block.name    = name_token.text
    file_block.structs = make([dynamic]^types.SDL_Struct, parser.alloc)
    file_block.enums   = make([dynamic]^types.SDL_Enum,   parser.alloc)
    file_block.procs   = make([dynamic]^types.SDL_Proc,   parser.alloc)

    for peek(parser).kind != .RBrace && peek(parser).kind != .EOF {
        #partial switch peek(parser).kind {
        case .Kw_Struct: append(&file_block.structs, parse_struct(parser))
        case .Kw_Enum:   append(&file_block.enums,   parse_enum(parser))
        case .Kw_Proc:   append(&file_block.procs,   parse_proc(parser))
        case:
            append(&parser.errors, fmt.aprintf(
                "%s:%d:%d: unexpected token '%s' inside file block",
                peek(parser).loc.file, peek(parser).loc.line, peek(parser).loc.col, peek(parser).text,
                allocator = parser.alloc,
            ))
            advance(parser)
        }
    }
    expect(parser, .RBrace)
    return file_block
}

// ---------------------------------------------------------------------------
// Module declaration
// ---------------------------------------------------------------------------

// parse_odin_import parses one `odin_import Alias "path"` directive.
// The alias is the Odin import alias (e.g. "Vulkan"), and the path is the
// Odin package path (e.g. "vendor:vulkan").
@(private = "file")
parse_odin_import :: proc(parser: ^Parser) -> types.SDL_Odin_Import {
    imp: types.SDL_Odin_Import
    imp.loc = peek(parser).loc
    expect(parser, .Kw_Odin_Import)

    alias_token, _ := expect(parser, .Identifier)
    imp.alias = alias_token.text

    path_token, _ := expect(parser, .String_Literal)
    imp.path = path_token.text

    return imp
}

// parse_cpp_include parses one `cpp_include "path"` directive.
// The path will be emitted as `#include "path"` in generated .hpp files.
@(private = "file")
parse_cpp_include :: proc(parser: ^Parser) -> types.SDL_Cpp_Include {
    inc: types.SDL_Cpp_Include
    inc.loc = peek(parser).loc
    expect(parser, .Kw_Cpp_Include)

    path_token, _ := expect(parser, .String_Literal)
    inc.path = path_token.text

    return inc
}

// parse_extern_type parses one `extern SdlName odin "OdinSpelling" cpp "CppSpelling"` directive.
// SdlName is the type name used throughout this SDL file.  The two quoted strings
// are the language-specific spellings substituted by each emitter.
@(private = "file")
parse_extern_type :: proc(parser: ^Parser) -> types.SDL_Extern_Type {
    ext: types.SDL_Extern_Type
    ext.loc = peek(parser).loc
    expect(parser, .Kw_Extern)

    name_token, _ := expect(parser, .Identifier)
    ext.sdl_name = name_token.text

    expect(parser, .Kw_Odin)
    odin_token, _ := expect(parser, .String_Literal)
    ext.odin_spelling = odin_token.text

    expect(parser, .Kw_Cpp)
    cpp_token, _ := expect(parser, .String_Literal)
    ext.cpp_spelling = cpp_token.text

    return ext
}

// parse_module parses one `module Name "lib_path" { ... }` block.
// The optional quoted string literal after the module name becomes the
// foreign library path used by the Odin emitter for `foreign import`
// declarations.  When absent, `lib_path` is left as an empty string.
// Module bodies may contain odin_import, cpp_include, extern, and file
// directives in any order.
// Unknown tokens record an error and consume one token (panic-mode error
// recovery) so the parser can attempt to continue.
@(private = "file")
parse_module :: proc(parser: ^Parser) -> ^types.SDL_Module {
    loc := peek(parser).loc
    expect(parser, .Kw_Module)

    name_token, _ := expect(parser, .Identifier)

    lib_path := ""
    if peek(parser).kind == .String_Literal {
        lib_token := advance(parser)
        lib_path   = lib_token.text
    }

    expect(parser, .LBrace)

    sdl_module := new(types.SDL_Module, parser.alloc)
    sdl_module.loc          = loc
    sdl_module.name         = name_token.text
    sdl_module.lib_path     = lib_path
    sdl_module.odin_imports = make([dynamic]types.SDL_Odin_Import,  parser.alloc)
    sdl_module.cpp_includes = make([dynamic]types.SDL_Cpp_Include,  parser.alloc)
    sdl_module.extern_types = make([dynamic]types.SDL_Extern_Type,  parser.alloc)
    sdl_module.file_blocks  = make([dynamic]^types.SDL_File_Block,  parser.alloc)

    for peek(parser).kind != .RBrace && peek(parser).kind != .EOF {
        #partial switch peek(parser).kind {
        case .Kw_Odin_Import: append(&sdl_module.odin_imports, parse_odin_import(parser))
        case .Kw_Cpp_Include: append(&sdl_module.cpp_includes, parse_cpp_include(parser))
        case .Kw_Extern:      append(&sdl_module.extern_types, parse_extern_type(parser))
        case .Kw_File:        append(&sdl_module.file_blocks,  parse_file_block(parser))
        case:
            append(&parser.errors, fmt.aprintf(
                "%s:%d:%d: unexpected token '%s' inside module",
                peek(parser).loc.file, peek(parser).loc.line, peek(parser).loc.col, peek(parser).text,
                allocator = parser.alloc,
            ))
            advance(parser)
        }
    }
    expect(parser, .RBrace)
    return sdl_module
}

// ---------------------------------------------------------------------------
// Entry point
// ---------------------------------------------------------------------------

// parse_file is the top-level entry point for the parser.
// It expects the token stream to consist of zero or more `module` declarations
// followed by .EOF.  Any token that is not `module` is treated as an error;
// the offending token is consumed and parsing resumes, collecting as many
// errors as possible in one pass.
//
// The returned *SDL_File and all nodes reachable from it are owned by the
// arena allocator stored in `parser`.  Do not call `free` on individual nodes;
// instead call `free_all(parser.alloc)` to release everything at once.
parse_file :: proc(parser: ^Parser, path: string) -> ^types.SDL_File {
    sdl_file := new(types.SDL_File, parser.alloc)
    sdl_file.path    = path
    sdl_file.modules = make([dynamic]^types.SDL_Module, parser.alloc)

    for peek(parser).kind != .EOF {
        if peek(parser).kind == .Kw_Module {
            append(&sdl_file.modules, parse_module(parser))
        } else {
            append(&parser.errors, fmt.aprintf(
                "%s:%d:%d: expected 'module', got '%s'",
                peek(parser).loc.file, peek(parser).loc.line, peek(parser).loc.col, peek(parser).text,
                allocator = parser.alloc,
            ))
            advance(parser)
        }
    }
    return sdl_file
}
