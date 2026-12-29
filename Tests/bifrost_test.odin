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

// @(test) verifies basic tokenization, line comments, string literals,
// and unterminated string handling.
@(test)
test_lexer_tokens_and_unterminated_string :: proc(test_ctx: ^testing.T) {
	source := `
		// Comment line
		module RenderCore "system:Core.lib" {
			proc init() -> bool;
		}
	`
	tokens := lexer.tokenize(source, "test.sdl", context.temp_allocator)
	testing.expect(test_ctx, len(tokens) > 0, "expected non-empty token slice")
	testing.expect_value(test_ctx, tokens[0].kind, lexer.Token_Kind.Kw_Module)
	testing.expect_value(test_ctx, tokens[1].kind, lexer.Token_Kind.Identifier)
	testing.expect_value(test_ctx, tokens[2].kind, lexer.Token_Kind.String_Literal)
	testing.expect_value(test_ctx, tokens[2].text, "system:Core.lib")
	testing.expect_value(test_ctx, tokens[len(tokens) - 1].kind, lexer.Token_Kind.EOF)

	bad_tokens := lexer.tokenize(`"unterminated`, "bad.sdl", context.temp_allocator)
	testing.expect_value(test_ctx, bad_tokens[0].kind, lexer.Token_Kind.Invalid)
}

// @(test) verifies that malformed struct, enum, and proc bodies record errors
// and terminate cleanly without hanging in an infinite recovery loop.
@(test)
test_parser_malformed_recovery_terminates :: proc(test_ctx: ^testing.T) {
	bad_source := `
		module Broken {
			file "Bad" {
				struct BadStruct { 123 }
				enum BadEnum { 456 }
				proc bad_proc(789);
				struct BadArray { items: [0]i32; }
			}
		}
	`
	tokens := lexer.tokenize(bad_source, "broken.sdl", context.temp_allocator)
	parse_state: parser.Parser
	parser.init(&parse_state, tokens, context.temp_allocator)
	ast_file := parser.parse_file(&parse_state, "broken.sdl")

	testing.expect(test_ctx, len(ast_file.modules) == 1, "expected 1 module")
	testing.expect(test_ctx, len(parse_state.errors) >= 4, "expected multiple parse errors recorded")
}

// @(test) verifies that emit_odin and emit_cpp produce expected DLL macros,
// enum size assertions, and struct layout assertions.
@(test)
test_generators_emit_abi_contracts :: proc(test_ctx: ^testing.T) {
	sdl_source := `
		module RenderCore "system:DaggerCore.lib" {
			file "Bridge" {
				enum Status {
					Ok = 0;
					InvalidArgument = 1;
				}
				struct FrameInfo {
					frame_index: u32;
					data: [4]f32;
				}
				proc submit(info: ^FrameInfo) -> Status;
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
	os.make_directory(temp_dir)

	testing.expect(test_ctx, gen.emit_odin(ast_file, temp_dir), "emit_odin should succeed")
	testing.expect(test_ctx, gen.emit_cpp(ast_file, temp_dir), "emit_cpp should succeed")

	odin_path, _ := filepath.join({temp_dir, "bridge.odin"}, context.temp_allocator)
	odin_bytes, odin_err := os.read_entire_file(odin_path, context.temp_allocator)
	testing.expect(test_ctx, odin_err == nil, "should read generated bridge.odin")
	odin_text := string(odin_bytes)
	testing.expect(test_ctx, strings.contains(odin_text, "Status :: enum i32"), "Odin enum should be i32")
	testing.expect(test_ctx, strings.contains(odin_text, "#assert(size_of(Status) == 4)"), "Odin enum size_of assert missing")

	cpp_path, _ := filepath.join({temp_dir, "bridge.hpp"}, context.temp_allocator)
	cpp_bytes, cpp_err := os.read_entire_file(cpp_path, context.temp_allocator)
	testing.expect(test_ctx, cpp_err == nil, "should read generated bridge.hpp")
	cpp_text := string(cpp_bytes)
	testing.expect(test_ctx, strings.contains(cpp_text, "RENDERCORE_API"), "C++ DLL API macro missing")
	testing.expect(test_ctx, strings.contains(cpp_text, "static_assert(sizeof(Status) == 4"), "C++ enum sizeof assert missing")
	testing.expect(test_ctx, strings.contains(cpp_text, "std::is_standard_layout_v<FrameInfo>"), "C++ standard_layout assert missing")
	testing.expect(test_ctx, strings.contains(cpp_text, "float data[4];"), "C++ array field syntax missing")
}
