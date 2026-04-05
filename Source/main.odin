// main.odin
// Bifrost \u2014 SDL-to-Odin/C++ code generator entry point.
//
// Bifrost reads a single SDL (Service Definition Language) source file and
// emits two sets of generated files:
//   1. One .odin file per module  (written to --odin <dir>)
//   2. One .hpp  file per module  (written to --cpp  <dir>)
//
// Pipeline:
//   CLI args -> os.read_entire_file -> tokenize -> parse_file -> gen_odin / gen_cpp
//
// Memory model:
//   A single 1 MB arena is allocated upfront from the OS.  Every operation
//   that needs heap memory (token slice, AST nodes, error strings, generated
//   source text) draws from this arena.  Nothing is freed individually \u2014
//   free_all(allocator) at the end of main releases everything in one call.
//   This is safe here because all output has already been flushed to disk.
//
// Exit codes:
//   0  success
//   1  any error (bad CLI args, unreadable file, parse errors, write failure)

package main

import "core:flags"
import "core:fmt"
import "core:mem"
import "core:os"
import gen "Gen"

// Options is parsed from the command-line by core:flags.
Options :: struct {
    src:     string `args:"pos=0,required" usage:"Source SDL file"`,
    odin_dir: string `args:"name=odin"      usage:"Output directory for Odin modules"`,
    cpp_dir:  string `args:"name=cpp"       usage:"Output directory for C++ thunks"`,
}
    
main :: proc() {
    opt: Options
    flags.parse_or_exit(&opt, os.args, .Unix)

    backing_buffer := make([]byte, 1 * mem.Megabyte)
    defer delete(backing_buffer)

    arena: mem.Arena
    mem.arena_init(&arena, backing_buffer)
    allocator := mem.arena_allocator(&arena)
    defer free_all(allocator)

    // Read the SDL source file into memory.
    src_bytes, read_err := os.read_entire_file(opt.src, allocator)
    if read_err != nil {
        fmt.eprintfln("bifrost: cannot read '%s'", opt.src)
        os.exit(1)
    }

    // -------------------------------------------------------------------------
    // Lex.
    // tokenize converts the raw UTF-8 string into a flat []Token slice.
    // Token.text values are zero-copy slices of `src`.
    // -------------------------------------------------------------------------
    tokens := tokenize(string(src_bytes), opt.src, allocator)

    // -------------------------------------------------------------------------
    // Parse.
    // parse_file builds the full AST.  All node pointers are allocated from the
    // arena via `new(T, allocator)` inside the parser.
    // -------------------------------------------------------------------------
    parser: Parser
    parser_init(&parser, tokens, allocator)
    ast := parse_file(&parser, opt.src)

    // Report all parse errors and abort before attempting any code generation.
    if len(parser.errors) > 0 {
        for err in parser.errors do fmt.eprintln(err)
        os.exit(1)
    }

    // -------------------------------------------------------------------------
    // Emit.
    // Both generators are optional; if the corresponding output directory was
    // not provided on the command line, that stage is simply skipped.
    // -------------------------------------------------------------------------
    if opt.odin_dir != "" {
        if !gen.gen_odin(ast, opt.odin_dir) do os.exit(1)
    }

    if opt.cpp_dir != "" {
        if !gen.gen_cpp(ast, opt.cpp_dir) do os.exit(1)
    }
}