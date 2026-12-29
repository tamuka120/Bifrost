// location.odin
// Source location tracking used across the lexer, parser, and code generators
// so every diagnostic and error message can point back to an exact file, line,
// and column in the original .sdl input.
package ast

import "core:fmt"

// Source_Loc records where a token or AST node appeared in an SDL file.
// Line and column numbers are 1-based to match text editors and compiler output.
Source_Loc :: struct {
	file: string, // Path to the SDL source file (as passed on the CLI)
	line: int,    // 1-based line number
	col:  int,    // 1-based column number (counted in UTF-8 runes)
}

// format_loc formats a Source_Loc into the standard "file:line:col" string.
// Allocates from `allocator` (defaults to Odin's temporary allocator so callers
// can print diagnostics without manual cleanup).
format_loc :: proc(loc: Source_Loc, allocator := context.temp_allocator) -> string {
	return fmt.aprintf("%s:%d:%d", loc.file, loc.line, loc.col, allocator = allocator)
}
