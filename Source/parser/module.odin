// module.odin
// Top-level SDL grammar rules: files, modules, module directives, and file blocks.
package parser

import "../ast"

// parse_file is the entry point for parsing an entire SDL source file.
// It expects zero or more `module` declarations followed by .EOF.
// Any unexpected top-level token records an error and is skipped so the
// parser can keep scanning for additional modules and diagnostics.
parse_file :: proc(parser: ^Parser, path: string) -> ^ast.SDL_File {
	sdl_file := new(ast.SDL_File, parser.allocator)
	sdl_file.path    = path
	sdl_file.modules = make([dynamic]^ast.SDL_Module, parser.allocator)

	for peek(parser).kind != .EOF {
		if peek(parser).kind == .Kw_Module {
			append(&sdl_file.modules, parse_module(parser))
		} else {
			bad_token := peek(parser)
			record_error(parser, bad_token.loc, "expected 'module', got '%s'", bad_token.text)
			advance(parser)
		}
	}
	return sdl_file
}

// ---------------------------------------------------------------------------
// Module and directive rules
// ---------------------------------------------------------------------------

// parse_module parses `module Name ["lib_path"] { directive* file_block* }`.
// The optional quoted library path is used by the Odin emitter for
// `foreign import` blocks. Directives (`odin_import`, `cpp_include`, `extern`)
// and `file` blocks may appear in any order inside the module body.
@(private = "file")
parse_module :: proc(parser: ^Parser) -> ^ast.SDL_Module {
	loc := peek(parser).loc
	expect(parser, .Kw_Module)

	name_token, _ := expect(parser, .Identifier)

	lib_path := ""
	if peek(parser).kind == .String_Literal {
		lib_token := advance(parser)
		lib_path   = lib_token.text
	}

	expect(parser, .LBrace)

	sdl_module := new(ast.SDL_Module, parser.allocator)
	sdl_module.loc          = loc
	sdl_module.name         = name_token.text
	sdl_module.lib_path     = lib_path
	sdl_module.odin_imports = make([dynamic]ast.SDL_Odin_Import,  parser.allocator)
	sdl_module.cpp_includes = make([dynamic]ast.SDL_Cpp_Include,  parser.allocator)
	sdl_module.extern_types = make([dynamic]ast.SDL_Extern_Type,  parser.allocator)
	sdl_module.file_blocks  = make([dynamic]^ast.SDL_File_Block,  parser.allocator)

	for peek(parser).kind != .RBrace && peek(parser).kind != .EOF {
		#partial switch peek(parser).kind {
		case .Kw_Odin_Import: append(&sdl_module.odin_imports, parse_odin_import(parser))
		case .Kw_Cpp_Include: append(&sdl_module.cpp_includes, parse_cpp_include(parser))
		case .Kw_Extern:      append(&sdl_module.extern_types, parse_extern_type(parser))
		case .Kw_File:        append(&sdl_module.file_blocks,  parse_file_block(parser))
		case:
			bad_token := peek(parser)
			record_error(parser, bad_token.loc, "unexpected token '%s' inside module", bad_token.text)
			advance(parser)
		}
	}
	expect(parser, .RBrace)
	validate_module_uses(parser, sdl_module)
	return sdl_module
}

// validate_module_uses verifies that every `use "BlockName";` inside a file
// block refers to a distinct `file "BlockName"` declared in the same module,
// and rejects self-includes and duplicate `use` directives.
@(private = "file")
validate_module_uses :: proc(parser: ^Parser, sdl_module: ^ast.SDL_Module) {
	for file_block in sdl_module.file_blocks {
		for use_decl, use_index in file_block.uses {
			if use_decl.block_name == file_block.name {
				record_error(
					parser,
					use_decl.loc,
					"file block '%s' cannot use itself",
					file_block.name,
				)
				continue
			}

			is_duplicate := false
			for prev_index := 0; prev_index < use_index; prev_index += 1 {
				if file_block.uses[prev_index].block_name == use_decl.block_name {
					record_error(
						parser,
						use_decl.loc,
						"duplicate use directive for '%s' in file block '%s'",
						use_decl.block_name,
						file_block.name,
					)
					is_duplicate = true
					break
				}
			}
			if is_duplicate do continue

			found := false
			for candidate in sdl_module.file_blocks {
				if candidate.name == use_decl.block_name {
					found = true
					break
				}
			}
			if !found {
				record_error(
					parser,
					use_decl.loc,
					"unknown file block '%s' in use directive (not found in module '%s')",
					use_decl.block_name,
					sdl_module.name,
				)
			}
		}
	}
}

// parse_odin_import parses `odin_import [Alias] "path"`, recording an Odin
// import directive to emit at the top of every file in the module.
@(private = "file")
parse_odin_import :: proc(parser: ^Parser) -> ast.SDL_Odin_Import {
	import_decl: ast.SDL_Odin_Import
	import_decl.loc = peek(parser).loc
	expect(parser, .Kw_Odin_Import)

	if peek(parser).kind == .Identifier {
		alias_token := advance(parser)
		import_decl.alias = alias_token.text
	}

	path_token, _ := expect(parser, .String_Literal)
	import_decl.path = path_token.text

	return import_decl
}

// parse_cpp_include parses `cpp_include "path"`, recording a C++ `#include`
// directive to emit at the top of every generated header in the module.
@(private = "file")
parse_cpp_include :: proc(parser: ^Parser) -> ast.SDL_Cpp_Include {
	include_decl: ast.SDL_Cpp_Include
	include_decl.loc = peek(parser).loc
	expect(parser, .Kw_Cpp_Include)

	path_token, _ := expect(parser, .String_Literal)
	include_decl.path = path_token.text

	return include_decl
}

// parse_extern_type parses `extern SdlName odin "OdinType" cpp "CppType"`,
// mapping an SDL type identifier to its language-specific spellings.
@(private = "file")
parse_extern_type :: proc(parser: ^Parser) -> ast.SDL_Extern_Type {
	extern_decl: ast.SDL_Extern_Type
	extern_decl.loc = peek(parser).loc
	expect(parser, .Kw_Extern)

	name_token, _ := expect(parser, .Identifier)
	extern_decl.sdl_name = name_token.text

	expect(parser, .Kw_Odin)
	odin_token, _ := expect(parser, .String_Literal)
	extern_decl.odin_spelling = odin_token.text

	expect(parser, .Kw_Cpp)
	cpp_token, _ := expect(parser, .String_Literal)
	extern_decl.cpp_spelling = cpp_token.text

	return extern_decl
}

// parse_file_block parses `file "Name" { (use | opaque | handle | callback | struct | enum | proc)* }`.
// The quoted name determines the generated output file's base name.
// Unknown tokens inside the block record an error and are skipped.
@(private = "file")
parse_file_block :: proc(parser: ^Parser) -> ^ast.SDL_File_Block {
	loc := peek(parser).loc
	expect(parser, .Kw_File)

	name_token, _ := expect(parser, .String_Literal)
	expect(parser, .LBrace)

	file_block := new(ast.SDL_File_Block, parser.allocator)
	file_block.loc       = loc
	file_block.name      = name_token.text
	file_block.uses      = make([dynamic]ast.SDL_Use,       parser.allocator)
	file_block.opaques   = make([dynamic]^ast.SDL_Opaque,   parser.allocator)
	file_block.handles   = make([dynamic]^ast.SDL_Handle,   parser.allocator)
	file_block.callbacks = make([dynamic]^ast.SDL_Callback, parser.allocator)
	file_block.structs   = make([dynamic]^ast.SDL_Struct,   parser.allocator)
	file_block.enums     = make([dynamic]^ast.SDL_Enum,     parser.allocator)
	file_block.procs     = make([dynamic]^ast.SDL_Proc,     parser.allocator)

	for peek(parser).kind != .RBrace && peek(parser).kind != .EOF {
		#partial switch peek(parser).kind {
		case .Kw_Use:      append(&file_block.uses,      parse_use(parser))
		case .Kw_Opaque:   append(&file_block.opaques,   parse_opaque(parser))
		case .Kw_Handle:   append(&file_block.handles,   parse_handle(parser))
		case .Kw_Callback: append(&file_block.callbacks, parse_callback(parser))
		case .Kw_Struct:   append(&file_block.structs,   parse_struct(parser))
		case .Kw_Enum:     append(&file_block.enums,     parse_enum(parser))
		case .Kw_Proc:     append(&file_block.procs,     parse_proc(parser))
		case:
			bad_token := peek(parser)
			record_error(parser, bad_token.loc, "unexpected token '%s' inside file block", bad_token.text)
			advance(parser)
		}
	}
	expect(parser, .RBrace)
	return file_block
}
