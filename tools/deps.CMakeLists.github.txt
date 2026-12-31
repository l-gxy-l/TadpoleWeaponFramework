# Portable UE4SS dependency configuration for source distributions.
# Set TWF_DEPS_ROOT to a local UE4SS dependency tree, or export it as an
# environment variable before configuring CMake.
if(NOT TWF_DEPS_ROOT AND DEFINED ENV{TWF_DEPS_ROOT})
    set(TWF_DEPS_ROOT "$ENV{TWF_DEPS_ROOT}")
endif()
if(NOT TWF_DEPS_ROOT)
    message(FATAL_ERROR "Set -DTWF_DEPS_ROOT=<path> to the directory containing RE-UE4SS, UE4SS_lib and third_fetch")
endif()

set(DEPS_ROOT "${TWF_DEPS_ROOT}")
set(UE4SS_ROOT "${DEPS_ROOT}/RE-UE4SS")
file(GLOB UE4SS_FIRST_INCLUDE_DIRS "${UE4SS_ROOT}/deps/first/*/include")

add_library(TadpoleWeaponFrameworkDeps INTERFACE)
target_include_directories(TadpoleWeaponFrameworkDeps INTERFACE
    ${UE4SS_FIRST_INCLUDE_DIRS}
    "${UE4SS_ROOT}/UE4SS/include"
    "${UE4SS_ROOT}/deps/first/Unreal/include/Unreal"
    "${UE4SS_ROOT}/deps/first/Unreal/include/Unreal/Core"
    "${UE4SS_ROOT}/deps/first/Unreal/generated_include"
    "${DEPS_ROOT}/third_fetch/fmt/include"
    "${DEPS_ROOT}/third_fetch/zydis/include"
    "${DEPS_ROOT}/third_fetch/zydis/dependencies/zycore/include"
    "${DEPS_ROOT}/third_fetch/imgui"
    "${DEPS_ROOT}/third_fetch/ImGuiColorTextEdit"
    "${DEPS_ROOT}/third_fetch/IconFontCppHeaders"
    "${DEPS_ROOT}/third_fetch/PolyHook_2"
    "${DEPS_ROOT}/third_fetch/raw_pdb/src"
)
target_compile_definitions(TadpoleWeaponFrameworkDeps INTERFACE
    UE_BUILD_SHIPPING=1 UE_GAME=1 PLATFORM_WINDOWS=1 PLATFORM_MICROSOFT=1
    OVERRIDE_PLATFORM_HEADER_NAME=Windows UBT_COMPILED_PLATFORM=Win64
    _WIN32_WINNT=0x0A00 WINVER=0x0A00 UNICODE=1 _UNICODE=1
    _DISABLE_CONSTEXPR_MUTEX_CONSTRUCTOR FMT_USE_CONSTEVAL=0 FMT_HEADER_ONLY=1
)
if(MSVC)
    target_compile_options(TadpoleWeaponFrameworkDeps INTERFACE /utf-8 /EHsc /Zc:preprocessor /wd4582 /wd4583)
endif()
add_library(UE4SS SHARED IMPORTED)
set_target_properties(UE4SS PROPERTIES IMPORTED_IMPLIB "${DEPS_ROOT}/UE4SS_lib/UE4SS.lib")
target_link_libraries(TadpoleWeaponFrameworkDeps INTERFACE UE4SS)
