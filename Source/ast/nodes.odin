// nodes.odin
// Abstract Syntax Tree (AST) node definitions for Bifrost's Service Definition
// Language (SDL).
//
// Grammar overview:
//   file       = module*
//   module     = 'module' IDENT STRING_LIT? '{' directive* file_block* '}'
//   directive  = 'odin_import' IDENT? STRING_LIT | 'cpp_include' STRING_LIT
//              | 'extern' IDENT 'odin' STRING_LIT 'cpp' STRING_LIT
//   file_block = 'file' STRING_LIT '{' (use | opaque | handle | callback | struct | enum | proc)* '}'
//   use        = 'use' STRING_LIT ';'
//   opaque     = 'opaque' IDENT ';'
//   handle     = 'handle' IDENT ';'
//   callback   = 'callback' IDENT '(' params? ')' ('->' type)? ';'
//   struct     = 'struct' IDENT '{' field* '}'
//   enum       = 'enum'   IDENT '{' (IDENT ('=' INT)? ';')* '}'
//   proc       = 'proc'   IDENT '(' params? ')' ('->' type)? ';'
//   type       = IDENT | '^' type | '[' INT ']' type | '[' ']' type
//
// Ownership model:
//   All node pointers and dynamic arrays are allocated from a single arena
//   created in main(). Nothing is freed individually during parsing or codegen.
package ast

// SDL_File is the root AST node produced by parsing a single .sdl file.
// It holds the source path (for diagnostics) and every top-level module found.
SDL_File :: struct {
	path:    string,
	modules: [dynamic]^SDL_Module,
}

// SDL_Module represents `module Name "lib_path" { ... }`.
// A module groups one or more `file` blocks under a shared foreign library
// (`lib_path`), shared Odin imports / C++ includes, and shared extern type
// mappings. All file blocks in the same module share the lower-cased module
// name as their Odin package name.
SDL_Module :: struct {
	loc:          Source_Loc,
	name:         string,                  // Module name (e.g., "RenderCore")
	lib_path:     string,                  // Foreign library specifier (e.g., "system:Core.lib")
	odin_imports: [dynamic]SDL_Odin_Import,
	cpp_includes: [dynamic]SDL_Cpp_Include,
	extern_types: [dynamic]SDL_Extern_Type,
	file_blocks:  [dynamic]^SDL_File_Block,
}

// SDL_Odin_Import represents `odin_import Alias "path"` inside a module.
// Emitted as `import Alias "path"` at the top of every generated .odin file
// in that module. `alias` is empty when no alias was specified.
SDL_Odin_Import :: struct {
	loc:   Source_Loc,
	alias: string, // Optional local package alias (e.g., "Vulkan")
	path:  string, // Import path (e.g., "vendor:vulkan" or "../Types")
}

// SDL_Cpp_Include represents `cpp_include "path"` inside a module.
// Emitted as `#include "path"` at the top of every generated .hpp file
// in that module.
SDL_Cpp_Include :: struct {
	loc:  Source_Loc,
	path: string, // Header path (e.g., "vulkan/vulkan.h")
}

// SDL_Extern_Type represents `extern SdlName odin "OdinType" cpp "CppType"`.
// Allows an SDL file to use a single type name (such as `VkSurfaceKHR`) that
// translates to different spellings in Odin (`Vulkan.SurfaceKHR`) and C++
// (`VkSurfaceKHR`).
SDL_Extern_Type :: struct {
	loc:           Source_Loc,
	sdl_name:      string, // Type name written inside the .sdl file
	odin_spelling: string, // Type spelling emitted in generated .odin files
	cpp_spelling:  string, // Type spelling emitted in generated .hpp files
}

// SDL_File_Block represents `file "Name" { ... }` inside a module.
// Each file block produces a separate `<Name>.odin` / `<Name>.hpp` output file,
// letting large modules split structs, enums, opaque types, handles, callbacks,
// and procs across multiple files.
SDL_File_Block :: struct {
	loc:       Source_Loc,
	name:      string, // Output base name (e.g., "Types" or "API")
	uses:      [dynamic]SDL_Use,
	opaques:   [dynamic]^SDL_Opaque,
	handles:   [dynamic]^SDL_Handle,
	callbacks: [dynamic]^SDL_Callback,
	structs:   [dynamic]^SDL_Struct,
	enums:     [dynamic]^SDL_Enum,
	procs:     [dynamic]^SDL_Proc,
}

// SDL_Use represents `use "BlockName";` inside a file block.
// Declares an explicit dependency on another `file` block in the same module,
// causing C++ output to `#include "<lowercase(BlockName)>.hpp"`.
SDL_Use :: struct {
	loc:        Source_Loc,
	block_name: string,
}

// SDL_Opaque represents `opaque Name;`, declaring an incomplete C-ABI struct
// (`struct Name;` in C++, `Name :: distinct rawptr` in Odin).
SDL_Opaque :: struct {
	loc:  Source_Loc,
	name: string,
}

// SDL_Handle represents `handle Name;`, declaring a strongly-typed 64-bit
// value handle (`enum class Name : uint64_t` in C++, `Name :: distinct u64`
// in Odin) for pooled or generation-checked resources.
SDL_Handle :: struct {
	loc:  Source_Loc,
	name: string,
}

// SDL_Callback represents `callback Name(params) [-> RetType];`, emitting a
// C-ABI function pointer type (`extern "C" typedef` in C++, `#type proc "c"` in Odin).
SDL_Callback :: struct {
	loc:    Source_Loc,
	name:   string,
	params: [dynamic]SDL_Param,
	ret:    Maybe(^SDL_Type),
}

// Type_Kind distinguishes the four syntactic forms an SDL type can take.
Type_Kind :: enum {
	Named,   // Built-in primitive (e.g., i32, bool) or named/extern type
	Pointer, // ^T — pointer to inner type `elem`
	Array,   // [N]T — fixed-size array of `array_len` elements of `elem`
	Slice,   // []T — slice of `elem` (emitted as pointer + count in C++)
}

// SDL_Type is a recursive type reference node.
// Which fields are active depends on `kind`:
//   .Named   -> `name` is set (`elem` is nil)
//   .Pointer -> `elem` points to the target type
//   .Slice   -> `elem` points to the element type
//   .Array   -> `elem` points to the element type and `array_len` is N
SDL_Type :: struct {
	loc:       Source_Loc,
	kind:      Type_Kind,
	name:      string,
	elem:      ^SDL_Type,
	array_len: int,
}

// SDL_Struct represents `struct Name { field* }` with fields kept in source order.
SDL_Struct :: struct {
	loc:    Source_Loc,
	name:   string,
	fields: [dynamic]SDL_Field,
}

// SDL_Field represents a single `name: Type;` member inside an SDL_Struct.
SDL_Field :: struct {
	loc:  Source_Loc,
	name: string,
	type: ^SDL_Type,
}

// SDL_Enum represents `enum Name { variant* }`, emitted as an Odin `enum`
// and a C++ `enum class : int32_t`.
SDL_Enum :: struct {
	loc:      Source_Loc,
	name:     string,
	variants: [dynamic]SDL_Variant,
}

// SDL_Variant represents `Name;` or `Name = 42;` inside an SDL_Enum.
// When `value` is nil, each target language assigns the next sequential value.
SDL_Variant :: struct {
	loc:   Source_Loc,
	name:  string,
	value: Maybe(i64),
}

// SDL_Proc represents `proc name(params) -> RetType;` inside a file block.
// Emitted as a foreign procedure declaration in Odin and an `extern "C"`
// function declaration in C++.
SDL_Proc :: struct {
	loc:    Source_Loc,
	name:   string,
	params: [dynamic]SDL_Param,
	ret:    Maybe(^SDL_Type), // nil indicates a void return
}

// SDL_Param represents a single `name: Type` parameter in an SDL_Proc.
SDL_Param :: struct {
	loc:  Source_Loc,
	name: string,
	type: ^SDL_Type,
}
