// declarations.odin
// Declaration and type-expression grammar rules for SDL file blocks:
// structs, struct fields, enums, procedures, and recursive types.
package parser

import "core:strconv"
import "../ast"

// parse_use parses `use "BlockName";`, declaring an explicit dependency on
// another file block in the same module.
@(private = "package")
parse_use :: proc(parser: ^Parser) -> ast.SDL_Use {
	use_decl: ast.SDL_Use
	use_decl.loc = peek(parser).loc
	expect(parser, .Kw_Use)

	name_token, _ := expect(parser, .String_Literal)
	use_decl.block_name = name_token.text
	expect(parser, .Semicolon)
	return use_decl
}

// parse_opaque parses `opaque Name;`, declaring an incomplete C-ABI struct
// passed only by pointer.
@(private = "package")
parse_opaque :: proc(parser: ^Parser) -> ^ast.SDL_Opaque {
	loc := peek(parser).loc
	expect(parser, .Kw_Opaque)

	name_token, _ := expect(parser, .Identifier)
	expect(parser, .Semicolon)

	opaque_decl := new(ast.SDL_Opaque, parser.allocator)
	opaque_decl.loc  = loc
	opaque_decl.name = name_token.text
	return opaque_decl
}

// parse_handle parses `handle Name;`, declaring a strongly-typed 64-bit
// value handle.
@(private = "package")
parse_handle :: proc(parser: ^Parser) -> ^ast.SDL_Handle {
	loc := peek(parser).loc
	expect(parser, .Kw_Handle)

	name_token, _ := expect(parser, .Identifier)
	expect(parser, .Semicolon)

	handle_decl := new(ast.SDL_Handle, parser.allocator)
	handle_decl.loc  = loc
	handle_decl.name = name_token.text
	return handle_decl
}

// parse_callback parses `callback Name(param, ...) [-> RetType];`, defining a
// C-ABI function pointer type usable in structs and procedures.
@(private = "package")
parse_callback :: proc(parser: ^Parser) -> ^ast.SDL_Callback {
	loc := peek(parser).loc
	expect(parser, .Kw_Callback)

	name_token, _ := expect(parser, .Identifier)
	expect(parser, .LParen)

	callback_decl := new(ast.SDL_Callback, parser.allocator)
	callback_decl.loc    = loc
	callback_decl.name   = name_token.text
	callback_decl.params = make([dynamic]ast.SDL_Param, parser.allocator)

	for peek(parser).kind != .RParen && peek(parser).kind != .EOF {
		loop_start := parser.cursor

		param: ast.SDL_Param
		param.loc = peek(parser).loc

		identifier_token, _ := expect(parser, .Identifier)
		param.name = identifier_token.text
		expect(parser, .Colon)
		param.type = parse_type(parser)
		if param.type.kind == .Named && param.type.name == "void" {
			record_error(parser, param.type.loc, "'void' is only valid as a return type")
		}
		if param.type.kind == .Array {
			record_error(parser, param.type.loc, "fixed-size arrays [N]T are only valid in struct fields")
		}
		append(&callback_decl.params, param)

		if peek(parser).kind != .RParen {
			expect(parser, .Comma)
		}

		ensure_progress(parser, loop_start)
	}
	expect(parser, .RParen)

	if peek(parser).kind == .Arrow {
		advance(parser)
		ret_type := parse_type(parser)
		if ret_type.kind == .Array {
			record_error(parser, ret_type.loc, "fixed-size arrays [N]T cannot be returned from callbacks")
		}
		callback_decl.ret = ret_type
	}
	expect(parser, .Semicolon)
	return callback_decl
}

// parse_struct parses `struct Name { field* }`, keeping fields in source order.
// Guarantees forward progress on malformed fields so recovery cannot loop.
@(private = "package")
parse_struct :: proc(parser: ^Parser) -> ^ast.SDL_Struct {
	loc := peek(parser).loc
	expect(parser, .Kw_Struct)

	name_token, _ := expect(parser, .Identifier)
	expect(parser, .LBrace)

	sdl_struct := new(ast.SDL_Struct, parser.allocator)
	sdl_struct.loc    = loc
	sdl_struct.name   = name_token.text
	sdl_struct.fields = make([dynamic]ast.SDL_Field, parser.allocator)

	for peek(parser).kind != .RBrace && peek(parser).kind != .EOF {
		loop_start := parser.cursor
		append(&sdl_struct.fields, parse_field(parser))
		ensure_progress(parser, loop_start)
	}
	expect(parser, .RBrace)
	return sdl_struct
}

// parse_enum parses `enum Name { variant* }`, where each variant is either
// `Name;` or `Name = IntLit;`. Guarantees forward progress on malformed input.
@(private = "package")
parse_enum :: proc(parser: ^Parser) -> ^ast.SDL_Enum {
	loc := peek(parser).loc
	expect(parser, .Kw_Enum)

	name_token, _ := expect(parser, .Identifier)
	expect(parser, .LBrace)

	sdl_enum := new(ast.SDL_Enum, parser.allocator)
	sdl_enum.loc      = loc
	sdl_enum.name     = name_token.text
	sdl_enum.variants = make([dynamic]ast.SDL_Variant, parser.allocator)

	for peek(parser).kind != .RBrace && peek(parser).kind != .EOF {
		loop_start := parser.cursor

		variant: ast.SDL_Variant
		variant.loc = peek(parser).loc

		identifier_token, _ := expect(parser, .Identifier)
		variant.name = identifier_token.text

		if peek(parser).kind == .Equals {
			advance(parser)
			value_token, matched := expect(parser, .Integer_Literal)
			if matched {
				parsed_value, parsed_ok := strconv.parse_int(value_token.text)
				if !parsed_ok {
					record_error(parser, value_token.loc, "invalid integer literal '%s'", value_token.text)
				} else if parsed_value < int(min(i32)) || parsed_value > int(max(i32)) {
					record_error(parser, value_token.loc, "enum value '%s' exceeds 32-bit signed range", value_token.text)
				} else {
					variant.value = i64(parsed_value)
				}
			}
		}
		expect(parser, .Semicolon)
		append(&sdl_enum.variants, variant)

		ensure_progress(parser, loop_start)
	}
	expect(parser, .RBrace)
	return sdl_enum
}

// parse_proc parses `proc Name(param, ...) [-> RetType];`.
// A trailing comma before ')' is permitted; omitting `-> RetType` means void.
// Guarantees forward progress on malformed parameter lists.
@(private = "package")
parse_proc :: proc(parser: ^Parser) -> ^ast.SDL_Proc {
	loc := peek(parser).loc
	expect(parser, .Kw_Proc)

	name_token, _ := expect(parser, .Identifier)
	expect(parser, .LParen)

	sdl_proc := new(ast.SDL_Proc, parser.allocator)
	sdl_proc.loc    = loc
	sdl_proc.name   = name_token.text
	sdl_proc.params = make([dynamic]ast.SDL_Param, parser.allocator)

	for peek(parser).kind != .RParen && peek(parser).kind != .EOF {
		loop_start := parser.cursor

		param: ast.SDL_Param
		param.loc = peek(parser).loc

		identifier_token, _ := expect(parser, .Identifier)
		param.name = identifier_token.text
		expect(parser, .Colon)
		param.type = parse_type(parser)
		if param.type.kind == .Named && param.type.name == "void" {
			record_error(parser, param.type.loc, "'void' is only valid as a return type")
		}
		if param.type.kind == .Array {
			record_error(parser, param.type.loc, "fixed-size arrays [N]T are only valid in struct fields")
		}
		append(&sdl_proc.params, param)

		if peek(parser).kind != .RParen {
			expect(parser, .Comma)
		}

		ensure_progress(parser, loop_start)
	}
	expect(parser, .RParen)

	if peek(parser).kind == .Arrow {
		advance(parser)
		ret_type := parse_type(parser)
		if ret_type.kind == .Array {
			record_error(parser, ret_type.loc, "fixed-size arrays [N]T cannot be returned from procs")
		}
		sdl_proc.ret = ret_type
	}
	expect(parser, .Semicolon)
	return sdl_proc
}

// ---------------------------------------------------------------------------
// Internal field, type, and recovery helpers
// ---------------------------------------------------------------------------

// ensure_progress advances by one token if `parser.cursor` did not move since
// `loop_start`, preventing infinite loops when error recovery fails to consume.
@(private = "file")
ensure_progress :: proc(parser: ^Parser, loop_start: int) {
	if parser.cursor == loop_start && peek(parser).kind != .EOF {
		advance(parser)
	}
}

// parse_field parses a single `name: Type;` member inside a struct body.
@(private = "file")
parse_field :: proc(parser: ^Parser) -> ast.SDL_Field {
	field: ast.SDL_Field
	field.loc = peek(parser).loc

	name_token, _ := expect(parser, .Identifier)
	field.name = name_token.text

	expect(parser, .Colon)
	field.type = parse_type(parser)
	if field.type.kind == .Named && field.type.name == "void" {
		record_error(parser, field.type.loc, "'void' is not valid as a struct field type")
	}
	expect(parser, .Semicolon)

	return field
}

// parse_type recursively parses one SDL type expression:
//   ^T       -> .Pointer
//   []T      -> .Slice
//   [N]T     -> .Array (N must be a positive integer)
//   Ident    -> .Named
// On an unrecognized token, records an error and returns a placeholder "<error>"
// node so parsing can continue.
@(private = "file")
parse_type :: proc(parser: ^Parser) -> ^ast.SDL_Type {
	type_node := new(ast.SDL_Type, parser.allocator)
	type_node.loc = peek(parser).loc

	#partial switch peek(parser).kind {
	case .Caret:
		advance(parser)
		type_node.kind = .Pointer
		type_node.elem = parse_type(parser)
		if type_node.elem.kind == .Named && type_node.elem.name == "void" {
			record_error(parser, type_node.elem.loc, "'void' cannot be used as a pointer element type (use 'rawptr')")
		}

	case .LBracket:
		advance(parser)
		if peek(parser).kind == .Integer_Literal {
			literal_token := advance(parser)
			type_node.kind = .Array
			parsed_len, parsed_ok := strconv.parse_int(literal_token.text)
			if !parsed_ok || parsed_len <= 0 {
				record_error(parser, literal_token.loc, "array length '%s' must be a positive integer", literal_token.text)
				type_node.array_len = 1
			} else {
				type_node.array_len = parsed_len
			}
		} else {
			type_node.kind = .Slice
		}
		expect(parser, .RBracket)
		type_node.elem = parse_type(parser)
		if type_node.elem.kind == .Named && type_node.elem.name == "void" {
			record_error(parser, type_node.elem.loc, "'void' cannot be an array or slice element type")
		}

	case .Identifier:
		identifier_token := advance(parser)
		if identifier_token.text == "string" {
			record_error(parser, identifier_token.loc, "'string' is not ABI-safe; use 'cstring' or 'stringview'")
		}
		type_node.kind = .Named
		type_node.name = identifier_token.text

	case:
		bad_token := peek(parser)
		record_error(parser, bad_token.loc, "expected type, got '%s'", bad_token.text)
		type_node.kind = .Named
		type_node.name = "<error>"
	}

	return type_node
}
