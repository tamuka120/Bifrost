// ast.odin
// All Abstract Syntax Tree (AST) node types for the Bifrost SDL format.
//
// The SDL grammar is:
//   file       = module*
//   module     = 'module' IDENT '{' file_block* '}'
//   file_block = 'file'   STRING_LIT '{' (struct | enum | proc)* '}'
//   struct     = 'struct' IDENT '{' field* '}'
//   field      = IDENT ':' type ';'
//   enum       = 'enum'   IDENT '{' variant* '}'
//   variant    = IDENT ('=' INT_LIT)? ';'
//   proc       = 'proc'   IDENT '(' param (',' param)* ')' ('->' type)? ';'
//   type       = IDENT | '^' type | '[' INT_LIT ']' type | '[' ']' type
//
// Every node stores a Source_Loc so that error messages can be attributed
// back to an exact position in the original SDL source file.

package types

// ---------------------------------------------------------------------------
// SDL source location
// ---------------------------------------------------------------------------

// Source_Loc records where in the original SDL file a token or node was found.
// Used to produce human-readable error messages in the format  file:line:col.
Source_Loc :: struct {
    file: string, // absolute or relative path of the SDL source file
    line: int,    // 1-based line number
    col:  int,    // 1-based column number
}

// ---------------------------------------------------------------------------
// Top-level SDL document
// ---------------------------------------------------------------------------

// SDL_File is the root AST node produced by parse_file.
// It represents the entire contents of one .sdl source file and holds
// all of the top-level module declarations found inside it.
SDL_File :: struct {
    path:    string,              // path of the source file, passed through for diagnostics
    modules: [dynamic]^SDL_Module,
}

// SDL_Odin_Import corresponds to one `odin_import Alias "path"` directive inside a module.
// Each import is emitted as `import Alias "path"` at the top of every generated .odin file
// in the module.  `alias` may be empty for unaliased imports.
SDL_Odin_Import :: struct {
    loc:   Source_Loc,
    alias: string, // the identifier between odin_import and the path, e.g. "Vulkan"
    path:  string, // the quoted path string, e.g. "vendor:vulkan"
}

// SDL_Cpp_Include corresponds to one `cpp_include "path"` directive inside a module.
// Each include is emitted as `#include "path"` at the top of every generated .hpp file
// in the module.
SDL_Cpp_Include :: struct {
    loc:  Source_Loc,
    path: string, // the quoted path string, e.g. "vulkan/vulkan.h"
}

// SDL_Extern_Type maps an SDL-level type name used in the .sdl file to its
// language-specific spellings.  This handles cases where the Odin and C++
// names differ — either because of package qualifiers (core_types.Foo vs Foo)
// or because the libraries use different naming conventions (Vulkan.SurfaceKHR
// vs VkSurfaceKHR).
SDL_Extern_Type :: struct {
    loc:          Source_Loc,
    sdl_name:     string, // the name used throughout this SDL file, e.g. "VkSurface"
    odin_spelling: string, // the Odin spelling, e.g. "Vulkan.SurfaceKHR"
    cpp_spelling:  string, // the C++ spelling, e.g. "VkSurfaceKHR"
}

// SDL_Module corresponds to one  `module Foo "system:Foo.lib" { ... }`  block in the SDL source.
// A module is subdivided into named file blocks; each block becomes its own
// output file written directly into the output directory.
// `lib_path` is the foreign library specifier used in the emitted
// `foreign import` declaration (e.g. "system:Core.lib").
SDL_Module :: struct {
    loc:          Source_Loc,
    name:         string,                    // the identifier after the 'module' keyword
    lib_path:     string,                    // the quoted library path after the module name
    odin_imports: [dynamic]SDL_Odin_Import,  // odin_import directives for generated .odin files
    cpp_includes: [dynamic]SDL_Cpp_Include,  // cpp_include directives for generated .hpp files
    extern_types: [dynamic]SDL_Extern_Type,  // per-language type name mappings
    file_blocks:  [dynamic]^SDL_File_Block,  // ordered list of file blocks inside the module
}

// ---------------------------------------------------------------------------
// File block
// ---------------------------------------------------------------------------

// SDL_File_Block corresponds to one  `file "Name" { ... }`  entry inside a module.
// Each block is emitted as its own output file — `Name.odin` and `Name.hpp` —
// within the module's output subdirectory.  All file blocks in the same module
// share the same Odin package name (the lower-cased module name), so they are
// automatically visible to each other without requiring an import.
SDL_File_Block :: struct {
    loc:     Source_Loc,
    name:    string,              // the string literal between 'file' and '{'
    structs: [dynamic]^SDL_Struct,
    enums:   [dynamic]^SDL_Enum,
    procs:   [dynamic]^SDL_Proc,
}

// ---------------------------------------------------------------------------
// Type references
// ---------------------------------------------------------------------------

// Type_Kind distinguishes the four forms a type expression can take.
// The parser fills in the correct variant when it encounters the leading token.
Type_Kind :: enum {
    Named,   // a bare identifier: a user-defined type or a built-in primitive (e.g. i32)
    Pointer, // prefix caret  ^T  —  pointer to T
    Array,   // [N]T  —  fixed-size array of N elements of type T
    Slice,   // []T   —  variable-length slice (pointer + length pair at the ABI level)
}

// SDL_Type is a recursive type reference node.
// The active fields depend on `kind`:
//   .Named   -> `name` holds the identifier, `elem` and `array_len` are unused
//   .Pointer -> `elem` points to the pointee type, `name` and `array_len` unused
//   .Array   -> `elem` is the element type, `array_len` holds N
//   .Slice   -> `elem` is the element type, `name` and `array_len` unused
SDL_Type :: struct {
    loc:       Source_Loc,
    kind:      Type_Kind,
    name:      string,    // valid for .Named — the type identifier
    elem:      ^SDL_Type, // valid for .Pointer / .Array / .Slice — the inner type
    array_len: int,       // valid for .Array — the compile-time element count
}

// ---------------------------------------------------------------------------
// Struct / field
// ---------------------------------------------------------------------------

// SDL_Struct corresponds to one  `struct Foo { ... }`  declaration.
// Fields are parsed in source order and preserved in that order for output.
SDL_Struct :: struct {
    loc:    Source_Loc,
    name:   string,
    fields: [dynamic]SDL_Field, // ordered list of member declarations
}

// SDL_Field is one  `name: Type;`  line inside a struct body.
SDL_Field :: struct {
    loc:  Source_Loc,
    name: string,    // member identifier
    type: ^SDL_Type, // heap-allocated type node owned by the arena allocator
}

// ---------------------------------------------------------------------------
// Enum / variant
// ---------------------------------------------------------------------------

// SDL_Enum corresponds to one  `enum Foo { ... }`  declaration.
// Emitted as an Odin enum and a C++ enum class (backed by int32_t).
SDL_Enum :: struct {
    loc:      Source_Loc,
    name:     string,
    variants: [dynamic]SDL_Variant,
}

// SDL_Variant is one entry inside an enum body, e.g.  `Red;`  or  `Green = 2;`.
// `value` is absent (nil) when no explicit integer value was given by the user;
// in that case both emitters let the host language assign the next value.
SDL_Variant :: struct {
    loc:   Source_Loc,
    name:  string,
    value: Maybe(i64), // Some(n) if the SDL source wrote  `Name = n;`, nil otherwise
}

// ---------------------------------------------------------------------------
// Procedure / parameter
// ---------------------------------------------------------------------------

// SDL_Proc is one  `proc Name(params) -> RetType;`  declaration.
// In the Odin output it becomes a proc-type alias suitable for callbacks or
// foreign bindings.  In the C++ output it becomes an extern "C" forward
// declaration prefixed with the module namespace (e.g. foo_draw(...)).
SDL_Proc :: struct {
    loc:    Source_Loc,
    name:   string,
    params: [dynamic]SDL_Param,
    ret:    Maybe(^SDL_Type), // nil means void / no return value
}

// SDL_Param is one  `name: Type`  entry in a proc's parameter list.
SDL_Param :: struct {
    loc:  Source_Loc,
    name: string,
    type: ^SDL_Type,
}

// ---------------------------------------------------------------------------
// Generic AST node (union over all top-level node kinds)
// ---------------------------------------------------------------------------

// My_AST_Node is a tagged-union wrapper used when code needs to store or pass
// around an arbitrary AST node without knowing its concrete type at compile
// time.  The type tag is implicit in Odin's union semantics — use a type
// switch to dispatch on the active variant.
My_AST_Node :: union {
    ^SDL_File,
    ^SDL_Module,
    ^SDL_Struct,
    ^SDL_Enum,
    ^SDL_Proc,
}
