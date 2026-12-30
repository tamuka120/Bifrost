// common.odin
// Shared utilities used by both the Odin and C++ code generators in package gen:
// extern-type lookup construction and output file writing.
package gen

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "../ast"

// Target_Language selects which language-specific spelling to pull from an
// SDL_Extern_Type entry when building an extern lookup table.
@(private = "package")
Target_Language :: enum {
	Odin,
	Cpp,
}

// build_extern_map constructs a lookup table mapping SDL type names (e.g.,
// "VkSurfaceKHR") to their target-language spellings (e.g., "Vulkan.SurfaceKHR"
// for Odin or "VkSurfaceKHR" for C++).
// Allocates from `allocator` (defaults to `context.temp_allocator`).
@(private = "package")
build_extern_map :: proc(
	extern_types: []ast.SDL_Extern_Type,
	language:     Target_Language,
	allocator := context.temp_allocator,
) -> map[string]string {
	extern_map := make(map[string]string, len(extern_types), allocator)
	for extern_type in extern_types {
		switch language {
		case .Odin:
			extern_map[extern_type.sdl_name] = extern_type.odin_spelling
		case .Cpp:
			extern_map[extern_type.sdl_name] = extern_type.cpp_spelling
		}
	}
	return extern_map
}

// write_output_file writes `contents` to `<out_dir>/<base_name>.<extension>`,
// preserving the casing of `base_name`. Creates `out_dir` (and any missing
// parent directories) if needed.
// On failure, prints the underlying OS error tagged with `generator_name` to
// stderr and returns false.
@(private = "package")
write_output_file :: proc(
	out_dir:        string,
	base_name:      string,
	extension:      string,
	contents:       string,
	generator_name: string,
) -> bool {
	if !os.exists(out_dir) {
		mkdir_err := os.make_directory_all(out_dir)
		if mkdir_err != nil {
			fmt.eprintfln("%s: failed to create directory '%s': %v", generator_name, out_dir, mkdir_err)
			return false
		}
	}

	file_name := fmt.tprintf("%s.%s", base_name, extension)
	out_path, join_err := filepath.join({out_dir, file_name}, context.temp_allocator)
	if join_err != nil {
		fmt.eprintfln("%s: failed to build output path for '%s': %v", generator_name, file_name, join_err)
		return false
	}

	write_err := os.write_entire_file(out_path, transmute([]byte)contents)
	if write_err != nil {
		fmt.eprintfln("%s: failed to write '%s': %v", generator_name, out_path, write_err)
		return false
	}
	return true
}
