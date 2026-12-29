// declarations.odin
// Declaration and type-expression grammar rules for SDL file blocks:
// structs, struct fields, enums, procedures, and recursive types.
package parser

import "core:strconv"
import "../ast"

// parse_struct parses `struct Name { field* }`, keeping fields in source order.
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
		append(&sdl_struct.fields, parse_field(parser))
	}
	expect(parser, .RBrace)
	return sdl_struct
}

// parse_enum parses `enum Name { variant* }`, where each variant is either
// `Name;` or `Name = IntLit;`.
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
		variant: ast.SDL_Variant
		variant.loc = peek(parser).loc

		identifier_token, _ := expect(parser, .Identifier)
		variant.name = identifier_token.text

		if peek(parser).kind == .Equals {
			advance(parser)
			value_token, _ := expect(parser, .Integer_Literal)
			parsed_value, _ := strconv.parse_int(value_token.text)
			variant.value = i64(parsed_value)
		}
		expect(parser, .Semicolon)
		append(&sdl_enum.variants, variant)
	}
	expect(parser, .RBrace)
	return sdl_enum
}

// parse_proc parses `proc Name(param, ...) [-> RetType];`.
// A trailing comma before ')' is permitted; omitting `-> RetType` means void.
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
		param: ast.SDL_Param
		param.loc = peek(parser).loc

		identifier_token, _ := expect(parser, .Identifier)
		param.name = identifier_token.text
		expect(parser, .Colon)
		param.type = parse_type(parser)
		append(&sdl_proc.params, param)

		if peek(parser).kind == .Comma {
			advance(parser)
		}
	}
	expect(parser, .RParen)

	if peek(parser).kind == .Arrow {
		advance(parser)
		sdl_proc.ret = parse_type(parser)
	}
	expect(parser, .Semicolon)
	return sdl_proc
}

// ---------------------------------------------------------------------------
// Internal field and type helpers
// ---------------------------------------------------------------------------

// parse_field parses a single `name: Type;` member inside a struct body.
@(private = "file")
parse_field :: proc(parser: ^Parser) -> ast.SDL_Field {
	field: ast.SDL_Field
	field.loc = peek(parser).loc

	name_token, _ := expect(parser, .Identifier)
	field.name = name_token.text

	expect(parser, .Colon)
	field.type = parse_type(parser)
	expect(parser, .Semicolon)

	return field
}

// parse_type recursively parses one SDL type expression:
//   ^T       -> .Pointer
//   []T      -> .Slice
//   [N]T     -> .Array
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

	case .LBracket:
		advance(parser)
		if peek(parser).kind == .Integer_Literal {
			literal_token := advance(parser)
			type_node.kind = .Array
			parsed_len, _ := strconv.parse_int(literal_token.text)
			type_node.array_len = parsed_len
		} else {
			type_node.kind = .Slice
		}
		expect(parser, .RBracket)
		type_node.elem = parse_type(parser)

	case .Identifier:
		identifier_token := advance(parser)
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
