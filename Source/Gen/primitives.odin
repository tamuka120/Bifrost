// primitives.odin
// Central registry of built-in SDL primitive mappings and shared C-ABI types
// emitted into `bifrost_types.hpp`.
//
// Adding a new built-in ABI type (such as a slice or version header) only
// requires adding one entry here rather than editing multiple switch blocks.
package gen

// Builtin_Primitive maps one SDL primitive keyword to its Odin and C++ spellings.
@(private = "package")
Builtin_Primitive :: struct {
	sdl_name:      string,
	odin_spelling: string,
	cpp_spelling:  string,
}

// Shared_Cpp_Type describes one C-ABI helper struct emitted into `bifrost_types.hpp`.
@(private = "package")
Shared_Cpp_Type :: struct {
	cpp_name:     string,   // Struct name in C++ (e.g., "BifrostStringView")
	cpp_includes: []string, // Optional C++ headers required by this type (e.g., "<string_view>")
	docstring:    string,   // Doxygen comment explaining why this ABI type exists
	cpp_body:     string,   // Exact member/operator lines inside `struct <cpp_name> { ... };`
	size_assert:  string,   // Optional extra `sizeof` expression (e.g., "sizeof(void*) * 2")
}

// BUILTIN_PRIMITIVES is the single source of truth for built-in SDL types
// across both the Odin and C++ generators.
@(private = "package")
BUILTIN_PRIMITIVES :: [?]Builtin_Primitive{
	{sdl_name = "bool",       odin_spelling = "bool",       cpp_spelling = "bool"},
	{sdl_name = "i8",         odin_spelling = "i8",         cpp_spelling = "int8_t"},
	{sdl_name = "i16",        odin_spelling = "i16",        cpp_spelling = "int16_t"},
	{sdl_name = "i32",        odin_spelling = "i32",        cpp_spelling = "int32_t"},
	{sdl_name = "i64",        odin_spelling = "i64",        cpp_spelling = "int64_t"},
	{sdl_name = "u8",         odin_spelling = "u8",         cpp_spelling = "uint8_t"},
	{sdl_name = "u16",        odin_spelling = "u16",        cpp_spelling = "uint16_t"},
	{sdl_name = "u32",        odin_spelling = "u32",        cpp_spelling = "uint32_t"},
	{sdl_name = "u64",        odin_spelling = "u64",        cpp_spelling = "uint64_t"},
	{sdl_name = "f32",        odin_spelling = "f32",        cpp_spelling = "float"},
	{sdl_name = "f64",        odin_spelling = "f64",        cpp_spelling = "double"},
	{sdl_name = "cstring",    odin_spelling = "cstring",    cpp_spelling = "const char*"},
	{sdl_name = "stringview", odin_spelling = "string",     cpp_spelling = "BifrostStringView"},
	{sdl_name = "rawptr",     odin_spelling = "rawptr",     cpp_spelling = "void*"},
	{sdl_name = "void",       odin_spelling = "",           cpp_spelling = "void"},
}

// SHARED_CPP_TYPES lists every helper struct emitted once into `bifrost_types.hpp`.
// `emit_cpp_shared_types` loops over this table and automatically generates the
// include, docstring, struct body, and standard-layout / trivial-copyability checks.
@(private = "package")
SHARED_CPP_TYPES :: [?]Shared_Cpp_Type{
	{
		cpp_name     = "BifrostStringView",
		cpp_includes = {"<cstddef>", "<string_view>"},
		docstring    = "/// C-ABI string slice matching Odin's `string` layout ({ptr, len}, 16 bytes on 64-bit).\n" +
		               "/// Exists instead of `std::string_view` because `std::string_view` field order is\n" +
		               "/// implementation-defined across STLs and non-aggregate C++ types in `extern \"C\"`\n" +
		               "/// can cause ABI mismatches. Implicitly converts to `std::string_view` in C++.\n",
		cpp_body     = "    const char* data;\n" +
		               "    intptr_t len;\n" +
		               "    operator std::string_view() const { return {data, static_cast<size_t>(len)}; }\n",
		size_assert  = "sizeof(void*) * 2",
	},
}

// lookup_primitive resolves an SDL built-in type name to its Odin or C++ spelling.
@(private = "package")
lookup_primitive :: proc(type_name: string, language: Target_Language) -> (spelling: string, found: bool) {
	for entry in BUILTIN_PRIMITIVES {
		if entry.sdl_name == type_name {
			switch language {
			case .Odin: return entry.odin_spelling, true
			case .Cpp:  return entry.cpp_spelling,  true
			}
		}
	}
	return "", false
}
