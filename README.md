# Bifrost

Bifrost is a command-line code generator that reads **SDL** (Service Definition Language) files and generates matching **Odin** bindings (`.odin`) and **C++** headers (`.hpp`) from a single source of truth.

It exists to keep FFI boundaries in Dagger safe and consistent: instead of maintaining `.odin` structs and C++ headers by hand (where sizes, enum widths, or calling conventions can silently drift), you define the contract once in `.sdl` and generate both sides.

---

## Build & Test Commands

Run from the **Dagger repository root** with the `odin` compiler on `PATH` (and MSVC / Windows SDK environment available for linking on Windows):

```powershell
# Build Bifrost
odin build Internal/Bifrost/Source -build-mode:exe -out:Internal/Bifrost/Bifrost.exe

# Run the unit test suite
odin test Internal/Bifrost/Tests -collection:bifrost=Internal/Bifrost/Source
```

---

## Usage

```text
Bifrost.exe <source.sdl> [--odin <out_dir>] [--cpp <out_dir>]
```

| Flag | Description |
| :--- | :--- |
| *(positional)* | Path to the `.sdl` source file (required). |
| `--odin <dir>` | Output directory where `.odin` files are written. |
| `--cpp <dir>` | Output directory where `.hpp` files are written. |

Both `--odin` and `--cpp` are optional; omitting a flag skips generating that language.

**Where files are written:**
Bifrost writes `<BlockName>.odin` directly into `--odin <dir>` (preserving the casing from `file "BlockName"`), and writes `<BlockName>.hpp` plus one shared `BifrostTypes.hpp` (containing shared C-ABI helper structs like `BifrostStringView`) directly into `--cpp <dir>`. It creates the target output directory (and any missing parent directories) if needed, and does **not** create nested `<module>/` subdirectories.

---

## SDL Language Reference

An `.sdl` file contains one or more `module` blocks. Inside a `module`, you declare:
1. Optional module-wide directives (`odin_import`, `cpp_include`, `extern`).
2. One or more `file "BlockName" { ... }` blocks, each representing one output file pair (`<BlockName>.odin` and `<BlockName>.hpp`).

See [Example/example.sdl](Example/example.sdl) for a complete runnable example.

### 1. Module & File Directives

- **`module Name ["lib_path"] { ... }`**
  Groups one or more `file` blocks under a shared Odin `package Name` and C++ `namespace Name` (preserving `Name` casing).
  - If `"lib_path"` is provided (e.g., `"system:DaggerCore.lib"`), `proc` declarations in Odin are emitted inside a `foreign import` / `@(link_prefix="<lowercase(module)>_") foreign` block so they link directly to C++'s `<lowercase(module)>_<proc>` symbols.
  - If `"lib_path"` is omitted, `proc` declarations in Odin are emitted as `#type proc(...)` procedure-type aliases.

- **`odin_import [Alias] "path"`**
  Emits `import Alias "path"` (or `import "path"` if `Alias` is omitted) at the top of every `.odin` file in the module.

- **`cpp_include "path"`**
  Emits `#include "path"` at the top of every `.hpp` file in the module.

- **`extern SdlName odin "OdinType" cpp "CppType"`**
  Maps an external type that Bifrost does not generate (such as `VkSurfaceKHR`) to its spelling in Odin (`Vulkan.SurfaceKHR`) and C++ (`VkSurfaceKHR`).

- **`file "BlockName" { ... }`**
  Groups declarations into `<BlockName>.odin` and `<BlockName>.hpp` (preserving `BlockName` casing).

- **`use "OtherBlockName";`** *(inside a `file` block)*
  Declares an explicit dependency on another `file` block in the same `module` (for example, `use "Types";` inside `file "API"`).
  - **In C++:** Emits `#include "<OtherBlockName>.hpp"` in the generated header.
  - **In Odin:** Requires no import because all `.odin` files in the same module share one `package`.
  - **Validation:** Bifrost checks that `"OtherBlockName"` exists in the same module, and rejects self-includes (`use "Types";` inside `file "Types"`) and duplicate `use` directives.

---

### 2. Declarations Inside a `file` Block

- **`opaque Name;`** *(Pointer-based opaque object)*
  Use this when C++ allocates and owns an object on the heap (such as `DaggerRuntime`) and Odin holds an opaque handle to it.
  - **In Odin:** Emits `Name :: distinct rawptr` and `#assert(size_of(Name) == size_of(rawptr))`. Pass `runtime: Name` directly (or `out: ^Name` for out-parameters).
  - **In C++:** Emits `struct Name;` in the header, and Bifrost automatically emits `Name*` wherever `Name` is used (and `Name**` for `^Name`). The real `struct Name { ... };` stays private in your `.cpp` file.

- **`handle Name;`** *(Strongly-typed 64-bit value handle)*
  Use this for pooled or generation-checked IDs (such as `BufferHandle` or `ImageHandle`) passed by value.
  - **In Odin:** Emits `Name :: distinct u64` and `#assert(size_of(Name) == 8)`.
  - **In C++:** Emits `enum class Name : uint64_t { Invalid = 0 };` and `static_assert(sizeof(Name) == 8, ...)`.

- **`enum Name { Variant; Variant2 = 10; }`**
  Explicitly sized to 32 bits in both languages so enum widths never differ across compilers.
  - **In Odin:** Emits `Name :: enum i32 { ... }` and `#assert(size_of(Name) == 4)`.
  - **In C++:** Emits `enum class Name : int32_t { ... };` and `static_assert(sizeof(Name) == 4, ...)`.

- **`callback Name(param: Type, ...) [-> RetType];`**
  Use this to define a C-ABI function pointer type that can be stored inside a `struct` (such as a host logging callback in `HostApi`).
  - **In Odin:** Emits `Name :: #type proc "c" (param: Type, ...) [-> RetType]`.
  - **In C++:** Emits `extern "C" typedef RetType (*Name)(Type param, ...);`.

- **`struct Name { field: Type; ... }`**
  Fields are emitted in source order. Forward declarations (`struct Name;`) are emitted before callbacks in C++ so callbacks can reference structs in the same `file` block.
  - **In Odin:** Emits `Name :: struct { ... }`.
  - **In C++:** Emits `struct Name { ... };` along with `static_assert(std::is_standard_layout_v<Name>)` and `static_assert(std::is_trivially_copyable_v<Name>)` to guarantee safe C-ABI layout.

- **`proc name(param: Type, ...) [-> RetType];`**
  Declares an exported function in the module's library.
  - **In Odin:** Emits inside `@(link_prefix="<lowercase(module)>_") foreign <Module> { ... }` (when `"lib_path"` is set) with `---`, or as `name :: #type proc(...)` when `"lib_path"` is omitted.
  - **In C++:** Emits inside `extern "C" { ... }` prefixed with `<MODULE>_API` and `<lowercase(module)>_<name>(...)` to avoid link-time symbol collisions across modules.

---

### 3. Type Expressions & Built-in Primitives

| SDL Syntax | Odin Output | C++ Output | Notes |
| :--- | :--- | :--- | :--- |
| `Name` | `Name` (or mapped) | `Name` (or mapped) | Checks `extern` map, then primitives, then verbatim |
| `^T` | `^T` | `T*` | Pointer to `T` (recursive, so `^^T` -> `^^T` / `T**`) |
| `[N]T` | `[N]T` | `T field[N]` (in structs) | Fixed-size array (`N > 0`); valid in struct fields only |
| `[]T` | `[]T` | `T*` | **Not ABI-compatible across C**: Odin `[]T` is 16 bytes (`{ptr, len}`), while C++ `T*` is 8 bytes (no count parameter is generated) |

| SDL Primitive                | Odin                         | C++                                              | C ABI Notes                                                                                                                                                                                        |
| :--------------------------- | :--------------------------- | :----------------------------------------------- | :------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `bool`                       | `bool`                       | `bool`                                           | 1 byte                                                                                                                                                                                             |
| `i8` / `i16` / `i32` / `i64` | `i8` / `i16` / `i32` / `i64` | `int8_t` / `int16_t` / `int32_t` / `int64_t`     | Fixed-width signed integers                                                                                                                                                                        |
| `u8` / `u16` / `u32` / `u64` | `u8` / `u16` / `u32` / `u64` | `uint8_t` / `uint16_t` / `uint32_t` / `uint64_t` | Fixed-width unsigned integers                                                                                                                                                                      |
| `f32` / `f64`                | `f32` / `f64`                | `float` / `double`                               | IEEE-754 floats                                                                                                                                                                                    |
| `cstring`                    | `cstring`                    | `const char*`                                    | Non-owning null-terminated C string (8 bytes on 64-bit); caller keeps buffer alive for call duration                                                                                               |
| `stringview`                 | `string`                     | `BifrostStringView`                              | Non-owning 16-byte `{const char* data, intptr_t len}` C POD slice defined once in `BifrostTypes.hpp` (implicitly converts to `std::string_view` in C++); raw `string` is rejected as a parse error |
| `rawptr`                     | `rawptr`                     | `void*`                                          | Untyped C pointer                                                                                                                                                                                  |
| `void`                       | *(omitted on return)*        | `void`                                           | Return type only                                                                                                                                                                                   |

---

## C++ DLL Export Macro (`<MODULE>_API`)

Every generated `.hpp` file emits an export/import macro derived from the upper-cased module name (even when `"lib_path"` is omitted in SDL), so the same header works both when building `DaggerCore.dll` and when external C++ code calls into it alongside Odin's `foreign` bindings:

```cpp
#ifndef DAGGERCORE_API
  #if defined(_WIN32)
    #ifdef DAGGERCORE_EXPORTS
      #define DAGGERCORE_API __declspec(dllexport)
    #else
      #define DAGGERCORE_API __declspec(dllimport)
    #endif
  #else
    #define DAGGERCORE_API
  #endif
#endif
```

- When compiling `DaggerCore.dll` in C++, define `<MODULE>_EXPORTS` (e.g., `DAGGERCORE_EXPORTS`) so functions are exported.
- When compiling external C++ consumers, leave it undefined so functions are imported.

---

## Generated Output Preview

From [Example/example.sdl](Example/example.sdl), Bifrost generates `Types.odin` + `API.odin` (for Odin) and `BifrostTypes.hpp` + `Types.hpp` + `API.hpp` (for C++):

**Odin (`Types.odin` & `API.odin` — both in `package DaggerCore`):**

```odin
// Types.odin
package DaggerCore
DaggerRuntime :: distinct rawptr
#assert(size_of(DaggerRuntime) == size_of(rawptr))

BufferHandle :: distinct u64
#assert(size_of(BufferHandle) == 8)

DaggerStatus :: enum i32 {
    Ok = 0,
    InvalidArgument = 1,
    UnsupportedVersion = 2,
}
#assert(size_of(DaggerStatus) == 4)

LogFn :: #type proc "c" (level: i32, message: cstring, user_data: rawptr)

// API.odin
foreign import DaggerCore "system:DaggerCore.lib"

@(link_prefix="daggercore_")
foreign DaggerCore {
    create_runtime :: proc(config: ^RuntimeConfig, host: ^HostApi, out_runtime: ^DaggerRuntime) -> DaggerStatus ---
    destroy_runtime :: proc(runtime: DaggerRuntime) ---
    destroy_buffer :: proc(runtime: DaggerRuntime, buffer: BufferHandle) -> DaggerStatus ---
}
```

**C++ (`BifrostTypes.hpp`, `Types.hpp` & `API.hpp`):**

```cpp
// BifrostTypes.hpp (generated once into --cpp <dir> for all modules)
struct BifrostStringView {
    const char* data;
    intptr_t len;
    operator std::string_view() const { return {data, static_cast<size_t>(len)}; }
};
static_assert(sizeof(BifrostStringView) == sizeof(void*) * 2, "BifrostStringView must be 2 pointers");
static_assert(std::is_standard_layout_v<BifrostStringView>, "BifrostStringView must be standard-layout");
static_assert(std::is_trivially_copyable_v<BifrostStringView>, "BifrostStringView must be trivially copyable");

// Types.hpp (namespace DaggerCore)
#include "BifrostTypes.hpp"

struct DaggerRuntime;
struct HostApi;
struct RuntimeConfig;

enum class BufferHandle : uint64_t { Invalid = 0 };
static_assert(sizeof(BufferHandle) == 8, "BufferHandle must be 8 bytes");

enum class DaggerStatus : int32_t { Ok = 0, InvalidArgument = 1, UnsupportedVersion = 2 };
static_assert(sizeof(DaggerStatus) == 4, "DaggerStatus must be 4 bytes");

extern "C" typedef void (*LogFn)(int32_t level, const char* message, void* user_data);

// API.hpp (includes Types.hpp via `use "Types";`)
#include "Types.hpp"

extern "C" {
DAGGERCORE_API DaggerStatus daggercore_create_runtime(RuntimeConfig* config, HostApi* host, DaggerRuntime** out_runtime);
DAGGERCORE_API void daggercore_destroy_runtime(DaggerRuntime* runtime);
DAGGERCORE_API DaggerStatus daggercore_destroy_buffer(DaggerRuntime* runtime, BufferHandle buffer);
}
```

---

## Project Structure

```text
Internal/Bifrost/
├── README.md
├── Example/
│   └── example.sdl             # Complete sample covering all SDL features
├── Tests/
│   └── bifrost_test.odin       # Unit tests for lexer, parser, and Gen
└── Source/
    ├── main.odin               # (package main) CLI flags, 1 MB arena, pipeline
    ├── ast/                    # (package ast)
    │   ├── location.odin       # Source_Loc and file:line:col formatting
    │   └── nodes.odin          # AST nodes (SDL_Module, SDL_File_Block, etc.)
    ├── lexer/                  # (package lexer)
    │   ├── token.odin          # Token_Kind, Token, keyword lookup
    │   └── lexer.odin          # Single-pass UTF-8 scanner (zero-copy slices)
    ├── parser/                 # (package parser)
    │   ├── parser.odin         # Parser state, cursor, expect(), record_error()
    │   ├── module.odin         # File, module, directive, file-block, and `use` validation
    │   └── declarations.odin   # opaque, handle, callback, struct, enum, proc, type rules
    └── Gen/                    # (package gen)
        ├── common.odin         # Extern type map builder and file writer
        ├── primitives.odin     # Built-in primitive table and shared C-ABI types
        ├── odin.odin           # Odin binding emitter
        └── cpp.odin            # C++ header emitter
```

---

## Memory Model & Error Handling

- **Single 1 MB Arena (`Source/main.odin`):** Tokens, AST nodes, and error diagnostics all allocate from one `mem.Arena` and are freed together at exit via `free_all`. `Token.text` values are zero-copy slices into the loaded source buffer.
- **Multi-Error Recovery (`Source/parser/`):** Parse errors are non-fatal—`expect()` records a `file:line:col: ...` diagnostic without consuming the mismatched token, and `ensure_progress()` guarantees recovery loops always advance on malformed input.
- **No Partial Output:** If `len(parse_state.errors) > 0`, Bifrost prints every diagnostic to `stderr` and exits with code `1` before writing any `.odin` or `.hpp` files.
