// main.odin
// Bifrost — SDL-to-Odin/C++ code generator entry point.
//
// Bifrost reads one SDL (Service Definition Language) source file and emits:
//   1. One .odin file per file block (written to --odin <dir>)
//   2. One .hpp  file per file block (written to --cpp  <dir>)
//
// Pipeline:
//   CLI args -> os.read_entire_file -> lexer.tokenize -> parser.parse_file -> gen.emit_odin / gen.emit_cpp
//
// Memory model:
//   A single 1 MB arena is allocated upfront. Tokens, AST nodes, and parse
//   diagnostics all draw from this arena and are released together at exit.
package main

import "core:flags"
import "core:fmt"
import "core:mem"
import "core:os"

import gen "Gen"
import "lexer"
import "parser"

// Options holds the command-line arguments parsed by `core:flags`.
Options :: struct {
	src:      string `args:"pos=0,required" usage:"Source SDL file"`,
	odin_dir: string `args:"name=odin"      usage:"Output directory for Odin bindings"`,
	cpp_dir:  string `args:"name=cpp"       usage:"Output directory for C++ headers"`,
}

// main parses CLI options, runs the lex -> parse -> emit pipeline, and exits
// with code 0 on success or 1 on any I/O, parse, or emission failure.
main :: proc() {
	options: Options
	flags.parse_or_exit(&options, os.args, .Unix)

	backing_buffer := make([]byte, 1 * mem.Megabyte)
	defer delete(backing_buffer)

	arena: mem.Arena
	mem.arena_init(&arena, backing_buffer)
	arena_allocator := mem.arena_allocator(&arena)
	defer free_all(arena_allocator)

	source_bytes, read_err := os.read_entire_file(options.src, arena_allocator)
	if read_err != nil {
		fmt.eprintfln("bifrost: cannot read '%s': %v", options.src, read_err)
		os.exit(1)
	}

	// 1. Lex into a flat token slice (zero-copy slices into `source_bytes`).
	tokens := lexer.tokenize(string(source_bytes), options.src, arena_allocator)

	// 2. Parse into an arena-backed AST and report all syntax errors before codegen.
	parse_state: parser.Parser
	parser.init(&parse_state, tokens, arena_allocator)
	ast_file := parser.parse_file(&parse_state, options.src)

	if len(parse_state.errors) > 0 {
		for parse_error in parse_state.errors {
			fmt.eprintln(parse_error)
		}
		os.exit(1)
	}

	// 3. Emit requested target languages.
	if options.odin_dir != "" {
		if !gen.emit_odin(ast_file, options.odin_dir) {
			os.exit(1)
		}
	}

	if options.cpp_dir != "" {
		if !gen.emit_cpp(ast_file, options.cpp_dir) {
			os.exit(1)
		}
	}
}
