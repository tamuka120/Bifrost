// bifrost_test.odin
// Unit tests for the Bifrost lexer, parser, and Odin/C++ code generators.
//
// Run with:
//   odin test Internal/Bifrost/Tests -collection:bifrost=Internal/Bifrost/Source
package bifrost_tests

import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"

import gen "bifrost:Gen"
import "bifrost:lexer"
import "bifrost:parser"

// @(test) verifies basic tokenization, line comments, escaped string literals,
// negative integers, new SDL keywords, and unterminated string handling.
@(test)
test_lexer_tokens_and_unterminated_string :: proc(test_ctx: ^testing.T) {
	source := `
		// Comment line
		module RenderCore "system:Core.lib" {
			file "Types" {
				opaque DaggerRuntime;
				handle BufferHandle;
				enum Err { Fail = -1; }
				cpp_include "path\"with\"quotes.h"
			}
		}
	`
	tokens := lexer.tokenize(source, "test.sdl", context.temp_allocator)
	testing.expect(test_ctx, len(tokens) > 0, "expected non-empty token slice")
	testing.expect_value(test_ctx, tokens[0].kind, lexer.Token_Kind.Kw_Module)
	testing.expect_value(test_ctx, tokens[1].kind, lexer.Token_Kind.Identifier)
	testing.expect_value(test_ctx, tokens[2].kind, lexer.Token_Kind.String_Literal)
	testing.expect_value(test_ctx, tokens[2].text, "system:Core.lib")
	testing.expect_value(test_ctx, tokens[len(tokens) - 1].kind, lexer.Token_Kind.EOF)

	found_neg := false
	found_esc := false
	for token in tokens {
		if token.kind == .Integer_Literal && token.text == "-1" do found_neg = true
		if token.kind == .String_Literal && token.text == `path\"with\"quotes.h` do found_esc = true
	}
	testing.expect(test_ctx, found_neg, "expected negative integer literal '-1'")
	testing.expect(test_ctx, found_esc, "expected escaped string literal")

	bad_tokens := lexer.tokenize(`"unterminated`, "bad.sdl", context.temp_allocator)
	testing.expect_value(test_ctx, bad_tokens[0].kind, lexer.Token_Kind.Invalid)
}

// @(test) verifies that malformed struct, enum, proc, invalid `use`, void-field,
// and missing-comma parameter lists record errors and terminate cleanly.
@(test)
test_parser_malformed_recovery_terminates :: proc(test_ctx: ^testing.T) {
	bad_source := `
		module Broken {
			file "Bad" {
				use "Bad";
				use "DoesNotExist";
				struct BadStruct { 123 }
				enum BadEnum { 456 }
				proc bad_proc(789);
				proc missing_comma(first: i32 second: i32);
				struct BadArray { items: [0]i32; bad_void: void; }
				proc array_param(arr: [4]f32);
			}
		}
	`
	tokens := lexer.tokenize(bad_source, "broken.sdl", context.temp_allocator)
	parse_state: parser.Parser
	parser.init(&parse_state, tokens, context.temp_allocator)
	ast_file := parser.parse_file(&parse_state, "broken.sdl")

	testing.expect(test_ctx, len(ast_file.modules) == 1, "expected 1 module")
	testing.expect(test_ctx, len(parse_state.errors) >= 8, "expected multiple parse errors recorded")
}

// @(test) verifies that emit_odin and emit_cpp emit opaque types, handles,
// callbacks, link_prefix, explicit `use` includes, #type aliases, and ABI assertions.
@(test)
test_generators_emit_abi_contracts :: proc(test_ctx: ^testing.T) {
	sdl_source := `
		module RenderCore "system:DaggerCore.lib" {
			odin_import "core:c"

			file "Types" {
				opaque DaggerRuntime;
				handle BufferHandle;

				enum Status {
					Ok = 0;
					Fail = -1;
				}

				callback LogFn(message: cstring, user_data: rawptr);

				struct FrameInfo {
					frame_index: u32;
					data: [4]f32;
					log: LogFn;
				}
			}

			file "API" {
				use "Types";
				proc create_runtime(out_runtime: ^DaggerRuntime) -> Status;
				proc destroy_runtime(runtime: DaggerRuntime);
				proc destroy_buffer(buf: BufferHandle);
			}
		}

		module Aliases {
			file "Defs" {
				proc tick(dt: f32) -> bool;
			}
		}
	`
	tokens := lexer.tokenize(sdl_source, "core.sdl", context.temp_allocator)
	parse_state: parser.Parser
	parser.init(&parse_state, tokens, context.temp_allocator)
	ast_file := parser.parse_file(&parse_state, "core.sdl")
	testing.expect_value(test_ctx, len(parse_state.errors), 0)

	temp_root, temp_err := os.temp_dir(context.temp_allocator)
	testing.expect(test_ctx, temp_err == nil, "should get temp dir")
	temp_dir, join_err := filepath.join({temp_root, "bifrost_unit_test_out"}, context.temp_allocator)
	testing.expect(test_ctx, join_err == nil, "should join temp dir")

	testing.expect(test_ctx, gen.emit_odin(ast_file, temp_dir), "emit_odin should succeed")
	testing.expect(test_ctx, gen.emit_cpp(ast_file, temp_dir), "emit_cpp should succeed")

	types_odin_path, _ := filepath.join({temp_dir, "types.odin"}, context.temp_allocator)
	types_odin_bytes, odin_err := os.read_entire_file(types_odin_path, context.temp_allocator)
	testing.expect(test_ctx, odin_err == nil, "should read generated types.odin")
	types_odin_text := string(types_odin_bytes)
	testing.expect(test_ctx, strings.contains(types_odin_text, `import "core:c"`), "unaliased odin_import missing")
	testing.expect(test_ctx, strings.contains(types_odin_text, "DaggerRuntime :: distinct rawptr"), "Odin opaque distinct rawptr missing")
	testing.expect(test_ctx, strings.contains(types_odin_text, "#assert(size_of(DaggerRuntime) == size_of(rawptr))"), "Odin opaque size assert missing")
	testing.expect(test_ctx, strings.contains(types_odin_text, "BufferHandle :: distinct u64"), "Odin handle distinct u64 missing")
	testing.expect(test_ctx, strings.contains(types_odin_text, "#assert(size_of(BufferHandle) == 8)"), "Odin handle size assert missing")
	testing.expect(test_ctx, strings.contains(types_odin_text, `LogFn :: #type proc "c" (message: cstring, user_data: rawptr)`), "Odin callback missing")
	testing.expect(test_ctx, strings.contains(types_odin_text, "Status :: enum i32"), "Odin enum should be i32")
	testing.expect(test_ctx, strings.contains(types_odin_text, "Fail = -1,"), "negative enum value missing")
	testing.expect(test_ctx, strings.contains(types_odin_text, "#assert(size_of(Status) == 4)"), "Odin enum size_of assert missing")

	api_odin_path, _ := filepath.join({temp_dir, "api.odin"}, context.temp_allocator)
	api_odin_bytes, api_odin_err := os.read_entire_file(api_odin_path, context.temp_allocator)
	testing.expect(test_ctx, api_odin_err == nil, "should read generated api.odin")
	api_odin_text := string(api_odin_bytes)
	testing.expect(test_ctx, strings.contains(api_odin_text, `@(link_prefix="rendercore_")`), "Odin link_prefix missing")
	testing.expect(test_ctx, strings.contains(api_odin_text, "create_runtime :: proc(out_runtime: ^DaggerRuntime) -> Status ---"), "Odin foreign proc missing")
	testing.expect(test_ctx, strings.contains(api_odin_text, "destroy_runtime :: proc(runtime: DaggerRuntime) ---"), "Odin opaque param proc missing")

	defs_odin_path, _ := filepath.join({temp_dir, "defs.odin"}, context.temp_allocator)
	defs_odin_bytes, defs_odin_err := os.read_entire_file(defs_odin_path, context.temp_allocator)
	testing.expect(test_ctx, defs_odin_err == nil, "should read generated defs.odin")
	testing.expect(test_ctx, strings.contains(string(defs_odin_bytes), "tick :: #type proc(dt: f32) -> bool"), "Odin #type proc alias missing")

	api_cpp_path, _ := filepath.join({temp_dir, "api.hpp"}, context.temp_allocator)
	api_cpp_bytes, api_cpp_err := os.read_entire_file(api_cpp_path, context.temp_allocator)
	testing.expect(test_ctx, api_cpp_err == nil, "should read generated api.hpp")
	api_cpp_text := string(api_cpp_bytes)
	testing.expect(test_ctx, strings.contains(api_cpp_text, `#include "types.hpp"`), "C++ explicit use include missing")
	testing.expect(test_ctx, strings.contains(api_cpp_text, "RENDERCORE_API Status rendercore_create_runtime(DaggerRuntime** out_runtime);"), "C++ opaque out-param proc signature missing")
	testing.expect(test_ctx, strings.contains(api_cpp_text, "RENDERCORE_API void rendercore_destroy_runtime(DaggerRuntime* runtime);"), "C++ opaque param proc signature missing")

	types_cpp_path, _ := filepath.join({temp_dir, "types.hpp"}, context.temp_allocator)
	types_cpp_bytes, types_cpp_err := os.read_entire_file(types_cpp_path, context.temp_allocator)
	testing.expect(test_ctx, types_cpp_err == nil, "should read generated types.hpp")
	types_cpp_text := string(types_cpp_bytes)
	testing.expect(test_ctx, strings.contains(types_cpp_text, "struct DaggerRuntime;"), "C++ opaque forward decl missing")
	testing.expect(test_ctx, strings.contains(types_cpp_text, "struct FrameInfo;"), "C++ struct forward decl before callbacks missing")
	testing.expect(test_ctx, strings.contains(types_cpp_text, "enum class BufferHandle : uint64_t { Invalid = 0 };"), "C++ handle enum missing")
	testing.expect(test_ctx, strings.contains(types_cpp_text, `extern "C" typedef void (*LogFn)(const char* message, void* user_data);`), "C++ extern C callback typedef missing")
	testing.expect(test_ctx, strings.contains(types_cpp_text, "std::is_standard_layout_v<FrameInfo>"), "C++ standard_layout assert missing")
	testing.expect(test_ctx, strings.contains(types_cpp_text, "float data[4];"), "C++ array field syntax missing")
}
